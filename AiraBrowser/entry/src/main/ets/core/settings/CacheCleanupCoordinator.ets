import { buildBrowserDataBoundary, BrowserDataBoundaryInput } from '../../common/models/BrowserModels';
import { PreferencesRepository } from '../../data/preferences/PreferencesRepository';
import { BrowserImageCacheBreakdown, readBrowserImageCacheUsage } from '../../services/web/BrowserImageFileCache';
import { SiteDataClearResult, SiteDataControlService } from '../../services/web/SiteDataControlService';
import {
  BrowserCacheStorageStats,
  readBrowserCacheStorageStats,
  readSystemCacheBytes
} from '../../services/web/BrowserCacheStorageStats';

export interface CacheCleanupState {
  storage?: BrowserCacheStorageStats;
  appBytes?: number;
  otherBytes?: number;
  beforeBytes?: number;
  phase: 'loading' | 'ready' | 'clearing' | 'private';
  usage?: BrowserImageCacheBreakdown;
  result?: SiteDataClearResult;
}

export function formatCacheSize(bytes: number): string {
  const units = ['B', 'KB', 'MB', 'GB', 'TB'];
  let value = Math.max(0, bytes);
  let unit = 0;
  while (value >= 1024 && unit < units.length - 1) {
    value /= 1024;
    unit++;
  }
  return `${Number(value.toFixed(value >= 10 ? 1 : 2))} ${units[unit]}`;
}

export class CacheCleanupCoordinator {
  private readonly siteData: SiteDataControlService;
  private version: number = 0;
  private state: CacheCleanupState = { phase: 'loading' };
  private listener?: (state: CacheCleanupState) => void;

  private readonly reclaimObsoleteFiles: () => Promise<void>;

  constructor(preferences: PreferencesRepository, reclaimObsoleteFiles: () => Promise<void> = () => Promise.resolve()) {
    this.reclaimObsoleteFiles = reclaimObsoleteFiles;
    this.siteData = new SiteDataControlService(preferences);
  }

  async open(boundary: BrowserDataBoundaryInput, listener: (state: CacheCleanupState) => void): Promise<void> {
    const version = ++this.version;
    this.listener = listener;
    if (buildBrowserDataBoundary(boundary).dataScope !== 'profile_persistent') {
      this.publish({ phase: 'private' });
      return;
    }
    this.publish({ phase: 'loading' });
    await this.measure(version);
  }

  close(): void {
    this.version++;
    this.listener = undefined;
  }

  async clear(): Promise<void> {
    if (this.listener === undefined || this.state.phase !== 'ready') {
      return;
    }
    const version = this.version;
    this.publish({
      phase: 'clearing', storage: this.state.storage, usage: this.state.usage,
      appBytes: this.state.appBytes, otherBytes: this.state.otherBytes
    });
    // The total may have changed since opening Settings. Never infer reclaimed
    // space from logical file sizes or from the return value of an ArkWeb call.
    const beforeBytes = await readSystemCacheBytes();
    if (version !== this.version) {
      return;
    }
    let result: SiteDataClearResult;
    try {
      result = await this.siteData.clearSelectedSiteData({
        clearCache: true, clearCookies: false, clearWebStorage: false, clearProfilePermissions: false
      }, false);
    } catch (_error) {
      result = { hasError: true, message: '' };
    }
    try {
      await this.reclaimObsoleteFiles();
    } catch (_error) {
      result.hasError = true;
    }
    if (version === this.version) {
      await this.measure(version, result, beforeBytes);
    }
  }

  private async measure(version: number, result?: SiteDataClearResult, beforeBytes?: number): Promise<void> {
    const pendingStorage = readBrowserCacheStorageStats().catch((): BrowserCacheStorageStats => ({}));
    const usage = await readBrowserImageCacheUsage().catch(() => undefined);
    const storage = await pendingStorage;
    if (version !== this.version) {
      return;
    }
    let appBytes: number | undefined = undefined;
    let otherBytes: number | undefined = undefined;
    if (usage !== undefined && storage.iconBytes !== undefined && storage.previewBytes !== undefined &&
      storage.snapshotBytes !== undefined) {
      appBytes = usage.reader.bytes + usage.actions.bytes + storage.iconBytes +
        storage.previewBytes + storage.snapshotBytes;
      if (storage.systemBytes !== undefined && storage.webBytes !== undefined &&
        storage.platformImageBytes !== undefined) {
        // webResourceBytes is already part of webBytes. Filesystem and system
        // measurements are not atomic and may differ in block accounting.
        const remaining = storage.systemBytes - storage.webBytes - appBytes - storage.platformImageBytes;
        if (remaining >= 0) {
          otherBytes = remaining;
        }
      }
    }
    this.publish({
      phase: 'ready', usage: usage, storage: storage, appBytes: appBytes, otherBytes: otherBytes,
      beforeBytes: beforeBytes, result: result
    });
  }

  private publish(state: CacheCleanupState): void {
    this.state = state;
    this.listener?.(state);
  }
}
