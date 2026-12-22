import { BusinessError } from '@kit.BasicServicesKit';
import { fileIo } from '@kit.CoreFileKit';
import { sharedBrowsingActivitySignal } from '../../common/activity/BrowsingActivitySignal';
import { BROWSER_PREVIEW_BUDGET_BYTES } from './BrowserCacheBudget';

const DAY_MS: number = 24 * 60 * 60 * 1000;
const ORPHAN_EXPIRY_MS: number = 7 * DAY_MS;
const MISSING_FILE: number = 13900002;
const BATCH_SIZE: number = 32;
const SCOPE_NAME: RegExp = /^[a-zA-Z0-9._-]+$/;
const PREVIEW_NAME: RegExp = /^([a-zA-Z0-9._-]+?)(?:-shared-meta\.json|(?:-shared)?-([0-9]+)\.jpg)(?:\.part)?$/;

interface PreviewFile {
  path: string;
  info: fileIo.Stat;
}

interface PreviewGroup {
  tabId: string;
  modifiedAt: number;
  images: PreviewFile[];
  metadata?: PreviewFile;
}

export function previewTabKey(tabId: string): string {
  return tabId.trim().replace(/[^a-zA-Z0-9._-]/g, '_');
}

async function listDirectory(path: string): Promise<string[]> {
  try {
    return (await fileIo.lstat(path)).isDirectory() ? await fileIo.listFile(path) : [];
  } catch (error) {
    if ((error as BusinessError).code === MISSING_FILE) {
      return [];
    }
    throw error as Error;
  }
}

function yieldBatch(): Promise<void> {
  return new Promise<void>((resolve: () => void) => {
    setTimeout(resolve, sharedBrowsingActivitySignal.isInteracting() ? 32 : 0);
  });
}

// Cache stores are short-lived and per window. Only share the leases for ongoing
// I/O and each sweep's own set of tab IDs, never browsing state or image bytes.
class BrowserTabPreviewCacheMaintenance {
  private readonly busy: Map<string, number> = new Map();
  private protectedIds?: Set<string>;
  private running?: Promise<number>;
  private unlinkingId: string = '';
  private unlinking?: Promise<void>;

  async use<T>(ids: string[], operation: () => Promise<T>): Promise<T> {
    const keys = ids.map(previewTabKey);
    for (const key of keys) {
      this.busy.set(key, (this.busy.get(key) ?? 0) + 1);
      this.protectedIds?.add(key);
    }
    try {
      // An already issued unlink must finish before a new writer can reuse
      // the same metadata path. Other tabs never wait for maintenance.
      if (this.unlinking !== undefined && keys.includes(this.unlinkingId)) {
        await this.unlinking.catch((_error: Error): void => {});
      }
      return await operation();
    } finally {
      for (const key of keys) {
        const count = (this.busy.get(key) ?? 1) - 1;
        if (count > 0) {
          this.busy.set(key, count);
        } else {
          this.busy.delete(key);
        }
      }
    }
  }

  async prune(root: string, loadRetainedIds: () => Promise<string[]>): Promise<number> {
    if (this.running !== undefined) {
      return this.running;
    }
    const protectedIds = new Set<string>(Array.from(this.busy.keys()));
    this.protectedIds = protectedIds;
    this.running = this.sweep(root, protectedIds, loadRetainedIds);
    try {
      return await this.running;
    } finally {
      this.protectedIds = undefined;
      this.running = undefined;
    }
  }

  private async sweep(root: string, protectedIds: Set<string>, loadRetainedIds: () => Promise<string[]>): Promise<number> {
    const now = Date.now();
    const groups: Map<string, PreviewGroup> = new Map();
    let bytes = 0;
    let count = 0;
    if (sharedBrowsingActivitySignal.isInteracting()) {
      await yieldBatch();
    }
    for (const scope of await listDirectory(root)) {
      if (++count % BATCH_SIZE === 0) {
        await yieldBatch();
      }
      if (!SCOPE_NAME.test(scope) || scope === '.' || scope === '..') {
        continue;
      }
      const dir = `${root}/${scope}`;
      for (const name of await listDirectory(dir)) {
        if (++count % BATCH_SIZE === 0) {
          await yieldBatch();
        }
        const match = PREVIEW_NAME.exec(name);
        if (match === null) {
          continue;
        }
        const path = `${dir}/${name}`;
        let info: fileIo.Stat;
        try {
          info = await fileIo.lstat(path);
        } catch (error) {
          if ((error as BusinessError).code === MISSING_FILE) {
            continue;
          }
          throw error as Error;
        }
        if (!info.isFile()) {
          continue;
        }
        const tabId = match[1];
        const key = `${dir}/${tabId}`;
        let group = groups.get(key);
        if (group === undefined) {
          group = { tabId: tabId, modifiedAt: 0, images: [] };
          groups.set(key, group);
        }
        const file: PreviewFile = { path: path, info: info };
        if (name.endsWith('-shared-meta.json')) {
          group.metadata = file;
        } else {
          group.images.push(file);
        }
        group.modifiedAt = Math.max(group.modifiedAt, info.mtime > 0 ? info.mtime * 1000 : now, Number(match[2] ?? 0));
        bytes += info.size;
      }
    }
    const cutoff = now - (bytes > BROWSER_PREVIEW_BUDGET_BYTES ? DAY_MS : ORPHAN_EXPIRY_MS);
    const candidates = Array.from(groups.values()).filter((group: PreviewGroup) => group.modifiedAt < cutoff);
    if (candidates.length === 0) {
      return 0;
    }
    // Resolve all windows after enumeration, including sessions not yet
    // hydrated on cold start. Any lookup failure aborts before the first unlink.
    for (const id of await loadRetainedIds()) {
      protectedIds.add(previewTabKey(id));
    }
    candidates.sort((left, right) => left.modifiedAt - right.modifiedAt);
    let released = 0;
    let failure: Error | undefined = undefined;
    for (const group of candidates) {
      if (bytes <= BROWSER_PREVIEW_BUDGET_BYTES && group.modifiedAt >= now - ORPHAN_EXPIRY_MS) {
        break;
      }
      // Preserve the whole group when any writer or reader touches it. In
      // particular, metadata might describe an older, successfully written JPEG.
      if (group.metadata !== undefined) {
        group.images.push(group.metadata);
      }
      for (const file of group.images) {
        if (++count % BATCH_SIZE === 0) {
          await yieldBatch();
        }
        if (protectedIds.has(group.tabId)) {
          break;
        }
        try {
          const latest = await fileIo.lstat(file.path);
          if (protectedIds.has(group.tabId) || !latest.isFile() || latest.ino !== file.info.ino ||
            latest.mtime !== file.info.mtime || latest.size !== file.info.size) {
            break;
          }
          this.unlinkingId = group.tabId;
          this.unlinking = fileIo.unlink(file.path);
          await this.unlinking;
          released += file.info.size;
          bytes -= file.info.size;
        } catch (error) {
          if ((error as BusinessError).code !== MISSING_FILE) {
            failure = error as Error;
            break;
          }
          bytes -= file.info.size;
        } finally {
          this.unlinking = undefined;
          this.unlinkingId = '';
        }
      }
    }
    if (failure !== undefined) {
      throw failure;
    }
    return released;
  }
}

export const sharedPreviewCacheMaintenance = new BrowserTabPreviewCacheMaintenance();
