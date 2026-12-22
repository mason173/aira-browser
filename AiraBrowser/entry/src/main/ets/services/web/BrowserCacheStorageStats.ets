import { taskpool } from '@kit.ArkTS';
import { BusinessError } from '@kit.BasicServicesKit';
import { fileIo, storageStatistics } from '@kit.CoreFileKit';
import { AppRuntimeContext } from '../../app/runtime/AppRuntimeContext';

// System accounting spans more than these directories. Directory sizes are logical
// file bytes, not estimates of what a particular cleanup operation will reclaim.
export interface BrowserCacheStorageStats {
  systemBytes?: number;
  webBytes?: number;
  webResourceBytes?: number; // Included in webBytes.
  previewBytes?: number;
  snapshotBytes?: number;
  iconBytes?: number;
  platformImageBytes?: number;
}

export async function readSystemCacheBytes(): Promise<number | undefined> {
  try {
    const bytes = (await storageStatistics.getCurrentBundleStats()).cacheSize;
    return Number.isSafeInteger(bytes) && bytes >= 0 ? bytes : undefined;
  } catch (_error) {
    return undefined;
  }
}

// FileIO has no recursive byte-count operation. Keep all names and per-file
// metadata on one low-priority worker and transfer only the totals back.
@Concurrent
function measureCacheDirectories(appRoot: string, moduleRoot: string): BrowserCacheStorageStats {
  const stats: BrowserCacheStorageStats = {};
  const metadata = (path: string): fileIo.Stat | undefined => {
    try {
      return fileIo.lstatSync(path);
    } catch (error) {
      // Never populated or evicted between listing and measurement.
      if ((error as BusinessError).code === 13900002) {
        return undefined;
      }
      throw error as Error;
    }
  };
  const validRoot = (path: string): boolean => {
    try {
      const info = path.length > 0 ? metadata(path) : undefined;
      return info !== undefined && info.isDirectory() && !info.isSymbolicLink();
    } catch (_error) {
      return false;
    }
  };
  const measure = (root: string, exclude: string = ''): number | undefined => {
    try {
      const directories: string[] = [root];
      let bytes = 0;
      while (directories.length > 0) {
        const dir = directories.pop() as string;
        const info = metadata(dir);
        if (info === undefined) {
          continue;
        }
        if (info.isSymbolicLink() || !info.isDirectory()) {
          return undefined;
        }
        for (const name of fileIo.listFileSync(dir)) {
          const path = `${dir}/${name}`;
          if (path === exclude) {
            continue;
          }
          const entry = metadata(path);
          if (entry === undefined || entry.isSymbolicLink()) {
            continue;
          }
          if (entry.isDirectory()) {
            directories.push(path);
          } else if (entry.isFile()) {
            if (entry.size < 0 || !Number.isSafeInteger(entry.size)) {
              return undefined;
            }
            bytes += entry.size;
          }
        }
      }
      return bytes;
    } catch (_error) {
      return undefined;
    }
  };

  if (validRoot(appRoot)) {
    const web = `${appRoot}/web`;
    const resources = `${web}/Cache`;
    // Only descend into Cache after checking its parent. Retain its subtotal
    // even if a different part of the engine directory is unreadable.
    try {
      const info = metadata(web);
      if (info === undefined) {
        stats.webBytes = 0;
        stats.webResourceBytes = 0;
      } else if (info.isDirectory() && !info.isSymbolicLink()) {
        const resourceBytes = measure(resources);
        if (resourceBytes !== undefined) {
          stats.webResourceBytes = resourceBytes;
          const otherBytes = measure(web, resources);
          if (otherBytes !== undefined) {
            stats.webBytes = otherBytes + resourceBytes;
          }
        }
      }
    } catch (_error) {
      // A failed web directory lookup does not affect the other owners.
    }
    stats.previewBytes = measure(`${appRoot}/tab-preview-images`);
    stats.snapshotBytes = measure(`${appRoot}/web-tab-snapshots`);
    stats.iconBytes = measure(`${appRoot}/site-icons`);
  }
  if (validRoot(moduleRoot)) {
    stats.platformImageBytes = measure(`${moduleRoot}/image_file_cache`);
  }
  return stats;
}

function cacheRoot(moduleScope: boolean): string {
  try {
    return moduleScope ? AppRuntimeContext.getUIAbilityContext().cacheDir :
      AppRuntimeContext.getApplicationContext().cacheDir;
  } catch (_error) {
    return '';
  }
}

export async function readBrowserCacheStorageStats(): Promise<BrowserCacheStorageStats> {
  const system = readSystemCacheBytes();
  let stats: BrowserCacheStorageStats = {};
  try {
    const task = new taskpool.Task('aira-cache-storage-stats', measureCacheDirectories, cacheRoot(false), cacheRoot(true));
    stats = await taskpool.execute(task, taskpool.Priority.LOW) as BrowserCacheStorageStats;
  } catch (_error) {
    // Never fall back to a directory walk on the UI thread.
  }
  stats.systemBytes = await system;
  return stats;
}
