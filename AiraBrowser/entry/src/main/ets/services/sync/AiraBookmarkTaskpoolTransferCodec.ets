import { BookmarkNode } from '../../common/models/BrowserModels';
import { AiraSyncSnapshot } from '../../common/models/AiraSyncModels';
import { BookmarkFrameReader, BookmarkFrameWriter } from './AiraBookmarkTransferFrames';
import { AiraSyncCooperativeThrottle } from './AiraSyncWorkThrottleService';
import { AiraBookmarkMergeResult } from './AiraBookmarkMergeService';

interface MergeHeader {
  hasConflicts: boolean;
  conflictCount: number;
  localChangeCount: number;
  remoteChangeCount: number;
  localApplyRequired: boolean;
  remoteWriteRequired: boolean;
  summary: string;
}

export class AiraBookmarkTaskpoolTransferCodec {
  static encodeSnapshot(snapshot: AiraSyncSnapshot): ArrayBuffer {
    const writer = new BookmarkFrameWriter();
    writer.snapshot(snapshot);
    return writer.pack();
  }

  static decodeSnapshot(snapshotBuffer: ArrayBuffer): AiraSyncSnapshot {
    const reader = new BookmarkFrameReader(snapshotBuffer);
    const snapshot = reader.snapshot();
    reader.unpack();
    return snapshot;
  }

  static async encodeSnapshotCooperatively(snapshot: AiraSyncSnapshot | null,
    throttle: AiraSyncCooperativeThrottle, byteBudget?: number): Promise<ArrayBuffer> {
    if (snapshot === null) {
      return new ArrayBuffer(0);
    }
    const writer = new BookmarkFrameWriter(byteBudget);
    writer.snapshot(snapshot);
    return writer.packCooperatively(throttle);
  }

  static async decodeSnapshotCooperatively(snapshotBuffer: ArrayBuffer,
    throttle: AiraSyncCooperativeThrottle): Promise<AiraSyncSnapshot> {
    const reader = new BookmarkFrameReader(snapshotBuffer);
    const snapshot = reader.snapshot();
    await reader.unpackCooperatively(throttle);
    return snapshot;
  }

  static encodeOptionalSnapshot(snapshot: AiraSyncSnapshot | null): ArrayBuffer {
    return snapshot === null ? new ArrayBuffer(0) : AiraBookmarkTaskpoolTransferCodec.encodeSnapshot(snapshot);
  }

  static decodeOptionalSnapshot(snapshotBuffer: ArrayBuffer): AiraSyncSnapshot | null {
    return snapshotBuffer.byteLength === 0 ? null : AiraBookmarkTaskpoolTransferCodec.decodeSnapshot(snapshotBuffer);
  }

  static async encodeNodesCooperatively(nodes: BookmarkNode[],
    throttle: AiraSyncCooperativeThrottle): Promise<ArrayBuffer> {
    const writer = new BookmarkFrameWriter();
    writer.list(nodes);
    return writer.packCooperatively(throttle);
  }

  static decodeNodes(nodeBuffer: ArrayBuffer): BookmarkNode[] {
    const reader = new BookmarkFrameReader(nodeBuffer);
    const nodes: BookmarkNode[] = [];
    reader.list(nodes);
    reader.unpack();
    return nodes;
  }

  static encodeMergeResult(result: AiraBookmarkMergeResult): ArrayBuffer {
    const writer = new BookmarkFrameWriter();
    const header: MergeHeader = {
      hasConflicts: result.hasConflicts, conflictCount: result.conflictCount,
      localChangeCount: result.localChangeCount, remoteChangeCount: result.remoteChangeCount,
      localApplyRequired: result.localApplyRequired, remoteWriteRequired: result.remoteWriteRequired,
      summary: result.summary
    };
    writer.header(header);
    writer.snapshot(result.snapshot);
    writer.list(result.conflictDetails);
    return writer.pack();
  }

  static async decodeMergeResult(resultBuffer: ArrayBuffer,
    throttle: AiraSyncCooperativeThrottle): Promise<AiraBookmarkMergeResult> {
    const reader = new BookmarkFrameReader(resultBuffer);
    const result = reader.read<AiraBookmarkMergeResult>();
    result.snapshot = reader.snapshot();
    result.conflictDetails = [];
    reader.list(result.conflictDetails);
    await reader.unpackCooperatively(throttle);
    return result;
  }

  static encodeOriginRepairs(nodes: BookmarkNode[]): ArrayBuffer {
    const writer = new BookmarkFrameWriter();
    writer.list(nodes);
    return writer.pack();
  }

  static async decodeOriginRepairs(nodeBuffer: ArrayBuffer,
    throttle: AiraSyncCooperativeThrottle): Promise<BookmarkNode[]> {
    const nodes: BookmarkNode[] = [];
    if (nodeBuffer.byteLength > 0) {
      const reader = new BookmarkFrameReader(nodeBuffer);
      reader.list(nodes);
      await reader.unpackCooperatively(throttle);
    }
    return nodes;
  }
}

export function estimateTransferStringBytes(value: string | undefined): number {
  if (value === undefined || value.length === 0) {
    return 0;
  }
  return value.length * 3 + 8;
}

export async function estimateBookmarkSnapshotTransferBytes(snapshot: AiraSyncSnapshot | null,
  throttle: AiraSyncCooperativeThrottle): Promise<number> {
  let count = 0;
  if (snapshot === null) {
    return 0;
  }
  let total = 256 + estimateTransferStringBytes(snapshot.meta.deviceId) +
    estimateTransferStringBytes(snapshot.meta.generatedAt);
  for (const folder of snapshot.bookmarkFolders) {
    if (++count % 64 === 0) {
      await throttle.afterBatchItem(count);
    }
    total += 96 + estimateTransferStringBytes(folder.id) + estimateTransferStringBytes(folder.title) +
      estimateTransferStringBytes(folder.parentId ?? '') + estimateTransferStringBytes(folder.updatedBy);
  }
  for (const item of snapshot.bookmarkItems) {
    if (++count % 64 === 0) {
      await throttle.afterBatchItem(count);
    }
    total += 128 + estimateTransferStringBytes(item.id) + estimateTransferStringBytes(item.title) +
      estimateTransferStringBytes(item.url) + estimateTransferStringBytes(item.parentId ?? '') +
      estimateTransferStringBytes(item.updatedBy);
  }
  for (const order of snapshot.bookmarkOrders) {
    if (++count % 64 === 0) {
      await throttle.afterBatchItem(count);
    }
    total += 64 + estimateTransferStringBytes(order.parentId ?? '') + estimateTransferStringBytes(order.updatedBy);
    for (const id of order.ids) {
      if (++count % 64 === 0) {
        await throttle.afterBatchItem(count);
      }
      total += estimateTransferStringBytes(id);
    }
  }
  for (const tombstone of snapshot.tombstones) {
    if (++count % 64 === 0) {
      await throttle.afterBatchItem(count);
    }
    total += 64 + estimateTransferStringBytes(tombstone.id) + estimateTransferStringBytes(tombstone.deletedBy);
  }
  if (snapshot.appPrivateBookmarks !== undefined) {
    total += await estimateBookmarkSnapshotTransferBytes({
      meta: snapshot.meta,
      bookmarkFolders: snapshot.appPrivateBookmarks.bookmarkFolders,
      bookmarkItems: snapshot.appPrivateBookmarks.bookmarkItems,
      bookmarkOrders: snapshot.appPrivateBookmarks.bookmarkOrders,
      tombstones: snapshot.appPrivateBookmarks.tombstones
    }, throttle);
  }
  return total;
}

export async function estimateBookmarkNodesTransferBytes(nodes: BookmarkNode[],
  throttle: AiraSyncCooperativeThrottle): Promise<number> {
  let count = 0;
  let total = 64;
  for (const node of nodes) {
    if (++count % 64 === 0) {
      await throttle.afterBatchItem(count);
    }
    total += 160 +
      estimateTransferStringBytes(node.id) +
      estimateTransferStringBytes(node.title) +
      estimateTransferStringBytes(node.url) +
      estimateTransferStringBytes(node.parentId) +
      estimateTransferStringBytes(node.scope) +
      estimateTransferStringBytes(node.sync.lastModifiedBy) +
      estimateTransferStringBytes(node.sync.deviceId) +
      estimateTransferStringBytes(node.sync.originId) +
      estimateTransferStringBytes(node.sync.source) +
      estimateTransferStringBytes(node.sync.state);
  }
  return total;
}
