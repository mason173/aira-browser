import { buildBrowserDataBoundary, BrowserDataBoundaryInput } from '../../common/models/BrowserModels';
import { PreferencesRepository } from '../../data/preferences/PreferencesRepository';
import { BrowserImageCacheBreakdown, readBrowserImageCacheUsage } from '../../services/web/BrowserImageFileCache';
import { SiteDataClearResult, SiteDataControlService } from '../../services/web/SiteDataControlService';

export interface CacheCleanupState {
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

  constructor(preferences: PreferencesRepository) {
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
    this.publish({ phase: 'clearing', usage: this.state.usage });
    let result: SiteDataClearResult;
    try {
      result = await this.siteData.clearSelectedSiteData({
        clearCache: true, clearCookies: false, clearWebStorage: false, clearProfilePermissions: false
      }, false);
    } catch (_error) {
      result = { hasError: true, message: '' };
    }
    if (version === this.version) {
      await this.measure(version, result);
    }
  }

  private async measure(version: number, result?: SiteDataClearResult): Promise<void> {
    let usage: BrowserImageCacheBreakdown | undefined = undefined;
    try {
      usage = await readBrowserImageCacheUsage();
    } catch (_error) {
      // An unavailable measurement is distinct from an empty cache. Clearing is still available.
    }
    if (version === this.version) {
      this.publish({ phase: 'ready', usage: usage, result: result });
    }
  }

  private publish(state: CacheCleanupState): void {
    this.state = state;
    this.listener?.(state);
  }
}
