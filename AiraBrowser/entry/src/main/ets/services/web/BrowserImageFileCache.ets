import { BROWSER_READER_BUDGET_BYTES, BROWSER_ACTION_BUDGET_BYTES } from './BrowserCacheBudget';
import { BusinessError } from '@kit.BasicServicesKit';
import { fileIo } from '@kit.CoreFileKit';
import { AppRuntimeContext } from '../../app/runtime/AppRuntimeContext';

interface CachedImageFile {
  path: string;
  size: number;
  modifiedAt: number;
}

export interface BrowserImageCacheUsage {
  bytes: number;
  inUseBytes: number;
}

export interface BrowserImageCacheBreakdown {
  reader: BrowserImageCacheUsage;
  actions: BrowserImageCacheUsage;
}

const MISSING_FILE: number = 13900002;

class BrowserImageFileCache {
  private queue: Promise<void> = Promise.resolve();
  // Oldest first. A reader hit moves the file to the end without writing to disk.
  private entries: Map<string, CachedImageFile> = new Map();
  private indexed: boolean = false;
  private pinned: Set<string> = new Set();
  private revision: number = 0;

  private readonly directoryName: string;
  private readonly maxBytes: number;
  private readonly maxFiles: number;
  private readonly maxAgeMs: number;

  constructor(directoryName: string, maxBytes: number, maxFiles: number, maxAgeMs: number = 0) {
    this.directoryName = directoryName;
    this.maxBytes = maxBytes;
    this.maxFiles = maxFiles;
    this.maxAgeMs = maxAgeMs;
  }

  get generation(): number {
    return this.revision;
  }

  private directory(): string {
    return `${AppRuntimeContext.getApplicationContext().cacheDir}/${this.directoryName}`;
  }

  pathFor(fileName: string): string {
    return `${this.directory()}/${fileName}`;
  }

  private run<T>(operation: () => Promise<T>): Promise<T> {
    const task = this.queue.then(operation);
    this.queue = task.then((): void => {}, (): void => {});
    return task;
  }

  private async readFiles(): Promise<CachedImageFile[]> {
    let names: string[] = [];
    try {
      names = await fileIo.listFile(this.directory());
    } catch (error) {
      if ((error as BusinessError).code !== MISSING_FILE) {
        throw error as Error;
      }
    }
    const files: CachedImageFile[] = [];
    for (const name of names) {
      const path = this.pathFor(name);
      try {
        const stat = await fileIo.stat(path);
        if (stat.isFile()) {
          files.push({ path: path, size: stat.size, modifiedAt: stat.mtime * 1000 });
        }
      } catch (error) {
        if ((error as BusinessError).code !== MISSING_FILE) {
          throw error as Error;
        }
      }
    }
    return files;
  }

  usage(): Promise<BrowserImageCacheUsage> {
    // Inspect the directory without pruning or changing the reader's eviction order.
    return this.run(async (): Promise<BrowserImageCacheUsage> => {
      const usage: BrowserImageCacheUsage = { bytes: 0, inUseBytes: 0 };
      for (const file of await this.readFiles()) {
        usage.bytes += file.size;
        if (this.pinned.has(file.path)) {
          usage.inUseBytes += file.size;
        }
      }
      return usage;
    });
  }

  private async indexDirectory(refresh: boolean = false): Promise<void> {
    if (this.indexed && !refresh) {
      return;
    }
    const files = await this.readFiles();
    files.sort((left, right) => left.modifiedAt - right.modifiedAt);
    this.entries.clear();
    files.forEach((file) => { this.entries.set(file.path, file); });
    this.indexed = true;
    if (!refresh) {
      // Reclaim oversized legacy caches before the first new write needs free space.
      await this.prune();
    }
  }

  private async exists(path: string): Promise<boolean> {
    try {
      return await fileIo.access(path);
    } catch (error) {
      if ((error as BusinessError).code === MISSING_FILE) {
        return false;
      }
      throw error as Error;
    }
  }

  private async remove(path: string): Promise<boolean> {
    let removed = true;
    try {
      await fileIo.unlink(path);
    } catch (error) {
      if ((error as BusinessError).code !== MISSING_FILE) {
        throw error as Error;
      }
      removed = false;
    }
    this.entries.delete(path);
    return removed;
  }

  private async prune(clearAll: boolean = false): Promise<number> {
    let releasedBytes = 0;
    let bytes = 0;
    this.entries.forEach((file) => { bytes += file.size; });
    const cutoff = Date.now() - this.maxAgeMs;
    let failure: Error | undefined = undefined;
    for (const file of this.entries.values()) {
      if (this.pinned.has(file.path)) {
        continue;
      }
      const expired = this.maxAgeMs > 0 && file.modifiedAt <= cutoff;
      if (clearAll || expired || file.path.endsWith('.part') || bytes > this.maxBytes ||
        this.entries.size > this.maxFiles) {
        try {
          if (await this.remove(file.path)) {
            releasedBytes += file.size;
          }
          bytes -= file.size;
        } catch (error) {
          failure = error as Error;
        }
      }
    }
    if (failure !== undefined) {
      throw failure;
    }
    return releasedBytes;
  }

  maintain(): Promise<void> {
    return this.run(async (): Promise<void> => {
      await this.indexDirectory();
      await this.prune();
    });
  }

  clear(): Promise<number> {
    this.revision++;
    return this.run(async (): Promise<number> => {
      await this.indexDirectory(true);
      return this.prune(true);
    });
  }

  hasUsableFile(path: string, maxBytes: number): Promise<boolean> {
    return this.run(async (): Promise<boolean> => {
      await this.indexDirectory();
      const file = this.entries.get(path);
      if (file === undefined || file.size <= 0 || file.size > maxBytes) {
        return false;
      }
      if (!await this.exists(path)) {
        this.entries.delete(path);
        return false;
      }
      this.entries.delete(path);
      this.entries.set(path, file);
      return true;
    });
  }

  store(path: string, size: number, generation: number, pin: boolean,
    write: (temporaryPath: string) => Promise<void>): Promise<boolean> {
    return this.run(async (): Promise<boolean> => {
      if (generation !== this.revision) {
        return false;
      }
      await this.indexDirectory();
      if (!await this.exists(this.directory())) {
        await fileIo.mkdir(this.directory(), true);
      }
      const temporaryPath = `${path}.part`;
      try {
        await write(temporaryPath);
        await fileIo.rename(temporaryPath, path);
      } catch (error) {
        await this.remove(temporaryPath);
        throw error as Error;
      }
      this.entries.delete(temporaryPath);
      this.entries.delete(path);
      this.entries.set(path, { path: path, size: size, modifiedAt: Date.now() });
      if (pin) {
        this.pinned.add(path);
      }
      try {
        await this.prune();
      } catch (error) {
        if (pin) {
          this.pinned.delete(path);
          await this.remove(path);
        }
        throw error as Error;
      }
      return true;
    });
  }

  release(path: string): Promise<void> {
    return this.run(async (): Promise<void> => {
      this.pinned.delete(path);
      await this.remove(path);
    });
  }
}

export const readerImageFiles = new BrowserImageFileCache('reader-mode-images', BROWSER_READER_BUDGET_BYTES, 1024);
export const imageActionFiles = new BrowserImageFileCache('web-image-context-actions', BROWSER_ACTION_BUDGET_BYTES, 128,
  24 * 60 * 60 * 1000);

export async function maintainBrowserImageCaches(): Promise<void> {
  try {
    await readerImageFiles.maintain();
  } finally {
    await imageActionFiles.maintain();
  }
}

export async function readBrowserImageCacheUsage(): Promise<BrowserImageCacheBreakdown> {
  const results = await Promise.all([readerImageFiles.usage(), imageActionFiles.usage()]);
  return { reader: results[0], actions: results[1] };
}

export async function clearBrowserImageCaches(): Promise<number> {
  // Start both invalidations immediately and finish both directories before reporting a failure.
  const failures: Error[] = [];
  const onError = (error: Error): number => {
    failures.push(error);
    return 0;
  };
  const released = await Promise.all([readerImageFiles.clear().catch(onError), imageActionFiles.clear().catch(onError)]);
  if (failures.length > 0) {
    throw failures[0];
  }
  return released[0] + released[1];
}
