import { util } from '@kit.ArkTS';
import { AiraSyncBookmarkOrder, AiraSyncSnapshot } from '../../common/models/AiraSyncModels';
import { AiraSyncCooperativeThrottle } from './AiraSyncWorkThrottleService';

// Private to one TaskPool call. Each frame is a length-prefixed UTF-8 JSON value. Lists end
// with an empty page. Only a small header and one page at a time enter the JSON runtime.
// The worker consumes the same format synchronously. No cloud or on-disk format uses it.
const PAGE_ROWS: number = 8;
const ORDER_IDS: number = 64;

// A long URL may fill a page on its own. Stop adding rows as soon as this
// soft limit is reached, even when fewer than PAGE_ROWS have been encoded.
const PAGE_CHARACTERS: number = 4096;
const COPY_SLICE_BYTES: number = 64 * 1024;

export class BookmarkFrameWriter {
  private readonly encoder: util.TextEncoder = util.TextEncoder.create('utf-8');
  private readonly sources: Array<() => string | undefined> = [];
  private sourceIndex: number = 0;
  private readonly parts: Uint8Array[] = [];
  private length: number = 0;
  private readonly byteBudget: number;

  constructor(byteBudget: number = Number.MAX_SAFE_INTEGER) {
    this.byteBudget = byteBudget;
  }

  header(value: Object): void {
    this.append(JSON.stringify(value));
  }

  list<T>(rows: T[], size: number = PAGE_ROWS): void {
    if (!Array.isArray(rows)) {
      throw new Error('Invalid bookmark transfer list.');
    }
    let index = 0;
    this.pages((): string | undefined => {
      if (index >= rows.length) {
        return undefined;
      }
      const row = JSON.stringify(rows[index++]);
      if (row === undefined) {
        throw new Error('Missing bookmark transfer row.');
      }
      return row;
    }, size);
  }

  private pages(nextRow: () => string | undefined, size: number): void {
    let ended = false;
    this.sources.push((): string | undefined => {
      if (ended) {
        return undefined;
      }
      const rows: string[] = [];
      let characters = 0;
      while (rows.length < size && characters < PAGE_CHARACTERS) {
        const row = nextRow();
        if (row === undefined) {
          break;
        }
        rows.push(row);
        characters += row.length;
      }
      ended = rows.length === 0;
      return '[' + rows.join(',') + ']';
    });
  }

  snapshot(snapshot: AiraSyncSnapshot): void {
    const header: AiraSyncSnapshot = {
      meta: snapshot.meta, bookmarkFolders: [], bookmarkItems: [], bookmarkOrders: [], tombstones: []
    };
    const extra = snapshot.appPrivateBookmarks;
    if (extra !== undefined) {
      header.appPrivateBookmarks = { bookmarkFolders: [], bookmarkItems: [], bookmarkOrders: [], tombstones: [] };
    }
    this.header(header);
    this.list(snapshot.bookmarkFolders);
    this.list(snapshot.bookmarkItems);
    this.orders(snapshot.bookmarkOrders);
    this.list(snapshot.tombstones);
    if (extra !== undefined) {
      this.list(extra.bookmarkFolders);
      this.list(extra.bookmarkItems);
      this.orders(extra.bookmarkOrders);
      this.list(extra.tombstones);
    }
  }

  // Small orders travel together. For a large folder the first row is the
  // normal order object, followed by plain arrays containing just the remaining IDs.
  private orders(orders: AiraSyncBookmarkOrder[]): void {
    if (!Array.isArray(orders)) {
      throw new Error('Invalid bookmark transfer orders.');
    }
    let index = 0;
    let offset = 0;
    this.pages((): string | undefined => {
      if (index >= orders.length) {
        return undefined;
      }
      const order = orders[index];
      if (!Array.isArray(order.ids)) {
        throw new Error('Invalid bookmark transfer order IDs.');
      }
      if (order.ids.length <= ORDER_IDS) {
        index++;
        return JSON.stringify(order);
      }
      const ids = order.ids.slice(offset, offset + ORDER_IDS);
      const first = offset === 0;
      offset += ids.length;
      if (offset >= order.ids.length) {
        index++;
        offset = 0;
      }
      if (!first) {
        return JSON.stringify(ids);
      }
      const head: AiraSyncBookmarkOrder = {
        type: order.type, parentId: order.parentId, ids,
        updatedAt: order.updatedAt, updatedBy: order.updatedBy, revision: order.revision
      };
      return JSON.stringify(head);
    }, PAGE_ROWS);
  }

  private append(text: string): void {
    // Reserve this frame's length prefix. UTF-8 never takes fewer bytes than
    // UTF-16 code units, so reject an obviously oversized row before encoding.
    const available = this.byteBudget - this.length - 4;
    if (text.length > available) {
      throw new Error('Bookmark transfer exceeds byte budget.');
    }
    const bytes = this.encoder.encodeInto(text);
    if (bytes.byteLength > available) {
      throw new Error('Bookmark transfer exceeds byte budget.');
    }
    this.length += 4 + bytes.byteLength;
    this.parts.push(bytes);
  }

  private next(): boolean {
    while (this.sourceIndex < this.sources.length) {
      const text = this.sources[this.sourceIndex]();
      if (text !== undefined) {
        this.append(text);
        return true;
      }
      this.sourceIndex++;
    }
    return false;
  }

  private copy(view: DataView, offset: number, part: Uint8Array): number {
    view.setUint32(offset, part.byteLength);
    new Uint8Array(view.buffer, offset + 4, part.byteLength).set(part);
    return offset + 4 + part.byteLength;
  }

  pack(): ArrayBuffer {
    while (this.next()) {
      // Worker-side packing runs to completion.
    }
    const view = new DataView(new ArrayBuffer(this.length));
    let offset = 0;
    for (const part of this.parts) {
      offset = this.copy(view, offset, part);
    }
    return view.buffer;
  }

  async packCooperatively(throttle: AiraSyncCooperativeThrottle): Promise<ArrayBuffer> {
    while (this.next()) {
      await throttle.afterBatchItem(this.parts.length);
    }
    const view = new DataView(new ArrayBuffer(this.length));
    let offset = 0;
    let checkedAt = 0;
    for (let i = 0; i < this.parts.length; i++) {
      offset = this.copy(view, offset, this.parts[i]);
      if (offset - checkedAt >= COPY_SLICE_BYTES || (i + 1) % 32 === 0) {
        await throttle.afterBatchItem(i + 1);
        checkedAt = offset;
      }
    }
    return view.buffer;
  }
}

export class BookmarkFrameReader {
  private readonly decoder: util.TextDecoder = util.TextDecoder.create('utf-8');
  private readonly view: DataView;
  private offset: number = 0;
  private readonly sections: Array<() => boolean> = [];

  constructor(buffer: ArrayBuffer) {
    this.view = new DataView(buffer);
  }

  read<T>(): T {
    const length = this.view.getUint32(this.offset);
    this.offset += 4;
    const bytes = new Uint8Array(this.view.buffer, this.offset, length);
    this.offset += length;
    return JSON.parse(this.decoder.decodeToString(bytes)) as T;
  }

  private page<T>(): T[] {
    const rows = this.read<T[]>();
    if (!Array.isArray(rows)) {
      throw new Error('Invalid bookmark transfer page.');
    }
    return rows;
  }

  list<T>(target: T[]): void {
    if (!Array.isArray(target) || target.length !== 0) {
      throw new Error('Invalid bookmark transfer list header.');
    }
    this.sections.push((): boolean => {
      const page = this.page<T>();
      for (const row of page) {
        target.push(row);
      }
      return page.length > 0;
    });
  }

  snapshot(): AiraSyncSnapshot {
    const snapshot = this.read<AiraSyncSnapshot>();
    this.list(snapshot.bookmarkFolders);
    this.list(snapshot.bookmarkItems);
    this.orders(snapshot.bookmarkOrders);
    this.list(snapshot.tombstones);
    const extra = snapshot.appPrivateBookmarks;
    if (extra !== undefined) {
      this.list(extra.bookmarkFolders);
      this.list(extra.bookmarkItems);
      this.orders(extra.bookmarkOrders);
      this.list(extra.tombstones);
    }
    return snapshot;
  }

  private orders(target: AiraSyncBookmarkOrder[]): void {
    if (!Array.isArray(target) || target.length !== 0) {
      throw new Error('Invalid bookmark order header.');
    }
    this.sections.push((): boolean => {
      const page = this.page<AiraSyncBookmarkOrder | string[]>();
      for (const row of page) {
        if (Array.isArray(row)) {
          const order = target[target.length - 1];
          if (order === undefined || row.length === 0 || row.length > ORDER_IDS ||
            order.ids.length === 0 || order.ids.length % ORDER_IDS !== 0) {
            throw new Error('Invalid bookmark order continuation.');
          }
          for (const id of row) {
            order.ids.push(id);
          }
        } else {
          if (!Array.isArray(row.ids) || row.ids.length > ORDER_IDS) {
            throw new Error('Invalid bookmark order row.');
          }
          target.push(row);
        }
      }
      return page.length > 0;
    });
  }

  private finish(): void {
    if (this.offset !== this.view.byteLength) {
      throw new Error('Unexpected trailing bookmark transfer data.');
    }
  }

  unpack(): void {
    for (const readPage of this.sections) {
      while (readPage()) {
        // Worker-side decoding runs to completion.
      }
    }
    this.finish();
  }

  async unpackCooperatively(throttle: AiraSyncCooperativeThrottle): Promise<void> {
    let count = 0;
    for (const readPage of this.sections) {
      let more = true;
      while (more) {
        more = readPage();
        await throttle.afterBatchItem(++count);
      }
    }
    this.finish();
  }
}
