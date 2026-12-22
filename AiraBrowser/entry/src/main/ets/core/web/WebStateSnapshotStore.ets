import { fileIo } from '@kit.CoreFileKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { AppRuntimeContext } from '../../app/runtime/AppRuntimeContext';
import { sharedBrowsingActivitySignal } from '../../common/activity/BrowsingActivitySignal';

export interface WebStateSnapshotRecord {
  path: string;
  updatedAt: number;
  size: number;
}

const SNAPSHOT_DIR_NAME = 'web-tab-snapshots';
const SNAPSHOT_CHUNK_SIZE = 64 * 1024;
const ORPHAN_GRACE_MS: number = 24 * 60 * 60 * 1000;
const MISSING_FILE: number = 13900002;
// TabManager.createScopedTabId, legacy IDs and BrowserRecentlyClosedTabsService.buildRestoredTabId.
const SNAPSHOT_FILE_NAME: RegExp = /^([a-zA-Z0-9._-]+-)?tab-[0-9]+(-[0-9]+)?(-restored(-[0-9]+)?)*\.bin$/;

// Window stores share one directory. A cold start deliberately reloads URLs and
// discards persisted state paths. Never infer membership from just one window.
const liveSnapshots: Set<string> = new Set();
const snapshotOperations: Map<string, Promise<void>> = new Map();

export class WebStateSnapshotStore {
  async saveSnapshot(tabId: string, payload: Uint8Array): Promise<WebStateSnapshotRecord | undefined> {
    if (tabId.trim().length === 0 || payload.byteLength === 0) {
      return undefined;
    }

    const path = this.buildSnapshotPath(tabId);
    return this.enqueue(path, () => this.writeSnapshot(path, payload));
  }

  private async writeSnapshot(path: string, payload: Uint8Array): Promise<WebStateSnapshotRecord> {
    await this.ensureSnapshotDir();
    const file = await fileIo.open(path, fileIo.OpenMode.WRITE_ONLY | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC);
    try {
      const content = payload.byteOffset === 0 && payload.byteLength === payload.buffer.byteLength
        ? payload.buffer
        : payload.buffer.slice(payload.byteOffset, payload.byteOffset + payload.byteLength);
      await fileIo.write(file.fd, content);
    } finally {
      await fileIo.close(file);
    }

    liveSnapshots.add(path);
    return {
      path: path,
      updatedAt: Date.now(),
      size: payload.byteLength
    };
  }

  async loadSnapshot(path: string): Promise<Uint8Array | undefined> {
    if (!this.isSnapshotPath(path)) {
      return undefined;
    }
    return this.enqueue(path, () => this.readSnapshot(path));
  }

  private async readSnapshot(path: string): Promise<Uint8Array | undefined> {
    if (!await this.exists(path)) {
      return undefined;
    }

    const file = await fileIo.open(path, fileIo.OpenMode.READ_ONLY);
    const chunks: Uint8Array[] = [];
    let totalSize = 0;
    try {
      let bytesRead = 0;
      do {
        const data = new ArrayBuffer(SNAPSHOT_CHUNK_SIZE);
        bytesRead = await fileIo.read(file.fd, data);
        if (bytesRead > 0) {
          const source = new Uint8Array(data, 0, bytesRead);
          const bytes = new Uint8Array(bytesRead);
          bytes.set(source);
          chunks.push(bytes);
          totalSize += bytesRead;
        }
      } while (bytesRead === SNAPSHOT_CHUNK_SIZE);
    } finally {
      await fileIo.close(file);
    }

    if (totalSize === 0) {
      return undefined;
    }

    const merged = new Uint8Array(totalSize);
    let offset = 0;
    chunks.forEach((chunk: Uint8Array) => {
      merged.set(chunk, offset);
      offset += chunk.byteLength;
    });
    liveSnapshots.add(path);
    return merged;
  }

  async deleteSnapshot(path: string): Promise<void> {
    await this.deleteSnapshotIfExists(path);
  }

  async deleteSnapshotIfExists(path: string): Promise<boolean> {
    if (!this.isSnapshotPath(path)) {
      return false;
    }
    return this.enqueue(path, async (): Promise<boolean> => {
      try {
        await fileIo.unlink(path);
        return true;
      } catch (_error) {
        return false;
      } finally {
        liveSnapshots.delete(path);
      }
    });
  }

  // Serialize only operations on the same file. A scan or a slow write in a
  // background window must never block restoration of an unrelated tab.
  private async enqueue<T>(path: string, operation: () => Promise<T>): Promise<T> {
    const previous = snapshotOperations.get(path) ?? Promise.resolve();
    const task = previous.then(operation);
    const settled = task.then(() => undefined, () => undefined);
    snapshotOperations.set(path, settled);
    try {
      return await task;
    } finally {
      if (snapshotOperations.get(path) === settled) {
        snapshotOperations.delete(path);
      }
    }
  }

  protectPendingRestore(path: string): void {
    if (this.isSnapshotPath(path)) {
      liveSnapshots.add(path);
    }
  }

  async pruneOrphans(listPersistedPaths: () => Promise<string[]>): Promise<number> {
    const dir = this.getSnapshotDir();
    const cutoff = Date.now() - ORPHAN_GRACE_MS;
    let names: string[];
    try {
      if (!(await fileIo.lstat(dir)).isDirectory()) {
        return 0;
      }
      names = await fileIo.listFile(dir);
    } catch (error) {
      if ((error as BusinessError).code === MISSING_FILE) {
        return 0;
      }
      throw error as Error;
    }
    if (names.length === 0) {
      return 0;
    }
    // Query all windows before unlinking anything. Do not retain the result
    // across sweeps: a cold restore drops old paths on the next session commit.
    const persisted = new Set<string>(await listPersistedPaths());
    let released = 0;
    let failure: Error | undefined = undefined;
    for (let index = 0; index < names.length; index++) {
      if (index > 0 && index % 32 === 0) {
        await new Promise<void>((resolve: () => void) => {
          setTimeout(resolve, sharedBrowsingActivitySignal.isInteracting() ? 32 : 0);
        });
      }
      const name = names[index];
      if (!SNAPSHOT_FILE_NAME.test(name)) {
        continue;
      }
      const path = `${dir}/${name}`;
      if (persisted.has(path) || liveSnapshots.has(path) || snapshotOperations.has(path)) {
        continue;
      }
      try {
        const stat = await fileIo.lstat(path);
        // Reading metadata can yield to a save, restore or explicit close.
        if (!stat.isFile() || !(stat.mtime > 0 && stat.mtime * 1000 < cutoff) ||
          liveSnapshots.has(path) || snapshotOperations.has(path)) {
          continue;
        }
        released += await this.enqueue(path, async (): Promise<number> => {
          if (liveSnapshots.has(path)) {
            return 0;
          }
          await fileIo.unlink(path);
          return stat.size;
        });
      } catch (error) {
        if ((error as BusinessError).code !== MISSING_FILE) {
          failure = error as Error;
        }
      }
    }
    if (failure !== undefined) {
      throw failure;
    }
    return released;
  }

  private isSnapshotPath(path: string): boolean {
    const prefix = `${this.getSnapshotDir()}/`;
    return path.startsWith(prefix) && /^[a-zA-Z0-9._-]+\.bin$/.test(path.slice(prefix.length));
  }

  private async ensureSnapshotDir(): Promise<void> {
    const dir = this.getSnapshotDir();
    if (await this.exists(dir)) {
      return;
    }

    try {
      await fileIo.mkdir(dir, true);
    } catch (_error) {
    }
  }

  private async exists(path: string): Promise<boolean> {
    try {
      return await fileIo.access(path);
    } catch (_error) {
      return false;
    }
  }

  private buildSnapshotPath(tabId: string): string {
    return `${this.getSnapshotDir()}/${this.sanitizeTabId(tabId)}.bin`;
  }

  private getSnapshotDir(): string {
    return `${AppRuntimeContext.getApplicationContext().cacheDir}/${SNAPSHOT_DIR_NAME}`;
  }

  private sanitizeTabId(tabId: string): string {
    return tabId.trim().replace(/[^a-zA-Z0-9._-]/g, '_');
  }
}
