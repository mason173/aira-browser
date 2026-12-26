import { hilog } from '@kit.PerformanceAnalysisKit';
import { BrowserTabPreviewState } from '../BrowserTabPreviewCoordinator';

const LOG_DOMAIN = 0x0000;
const LOG_TAG = 'TabsOverviewThumbnail';

export interface BrowserTabsOverviewThumbnailState {
  tabId: string;
  version: number;
  imageUri: string;
  imageWidth: number;
  imageHeight: number;
  capturedAt: number;
}

export class BrowserTabsOverviewThumbnailStore {
  private readonly thumbnailsByTabId: Map<string, BrowserTabsOverviewThumbnailState> = new Map();
  private version: number = 0;

  getVersion(): number {
    return this.version;
  }

  getThumbnail(tabId: string): BrowserTabsOverviewThumbnailState | undefined {
    return this.thumbnailsByTabId.get(tabId);
  }

  rememberUri(
    tabId: string,
    imageUri: string,
    imageWidth: number,
    imageHeight: number,
    capturedAt: number
  ): number {
    const normalizedTabId = tabId.trim();
    const normalizedImageUri = imageUri.trim();
    if (normalizedTabId.length <= 0 || normalizedImageUri.length <= 0) {
      return this.version;
    }
    const existing = this.thumbnailsByTabId.get(normalizedTabId);
    const normalizedCapturedAt = Math.max(0, Math.floor(capturedAt));
    // Single-source invariant: an older capture must never overwrite a newer one.
    // Reject strictly-stale writes; equal timestamps are treated as idempotent updates
    // (e.g. the same capture re-published with a refreshed uri).
    if (existing !== undefined &&
      normalizedCapturedAt < existing.capturedAt &&
      existing.imageUri.trim().length > 0) {
      hilog.info(LOG_DOMAIN, LOG_TAG,
        'thumbnail uri stale rejected tab=%{public}s incomingAt=%{public}d existingAt=%{public}d',
        normalizedTabId, normalizedCapturedAt, existing.capturedAt);
      return this.version;
    }
    if (existing !== undefined &&
      existing.imageUri === normalizedImageUri &&
      existing.capturedAt === normalizedCapturedAt &&
      existing.imageWidth === Math.max(1, Math.floor(imageWidth)) &&
      existing.imageHeight === Math.max(1, Math.floor(imageHeight))) {
      return this.version;
    }
    this.version += 1;
    this.thumbnailsByTabId.set(normalizedTabId, {
      tabId: normalizedTabId,
      version: this.version,
      imageUri: normalizedImageUri,
      imageWidth: Math.max(1, Math.floor(imageWidth)),
      imageHeight: Math.max(1, Math.floor(imageHeight)),
      capturedAt: normalizedCapturedAt
    });
    // Watchers can read the new version synchronously. Publish after its URI is available.
    AppStorage.setOrCreate('tabsOverviewThumbnailVersion', this.version);
    return this.version;
  }

  rememberPreviewState(previewState: BrowserTabPreviewState | undefined): number {
    const imageUri = previewState?.sharedSnapshotImageUri?.trim() ?? '';
    if (previewState === undefined || imageUri.length <= 0) {
      return this.version;
    }
    return this.rememberUri(
      previewState.tabId,
      imageUri,
      previewState.sharedSnapshotImageWidth ?? 1,
      previewState.sharedSnapshotImageHeight ?? 1,
      previewState.transitionCapturedAt ?? previewState.capturedAt
    );
  }

  clearTab(tabId: string): boolean {
    const normalizedTabId = tabId.trim();
    if (!this.thumbnailsByTabId.delete(normalizedTabId)) {
      return false;
    }
    this.version += 1;
    hilog.info(LOG_DOMAIN, LOG_TAG, 'thumbnail cleared tab=%{public}s version=%{public}d',
      normalizedTabId, this.version);
    return true;
  }

  publishMemoryCard(tabId: string): void {
    if (!this.clearTab(tabId)) {
      this.version += 1;
    }
    AppStorage.setOrCreate('tabsOverviewThumbnailVersion', this.version);
  }

  clearMissingTabs(activeTabIds: string[]): boolean {
    const activeLookup = new Set<string>();
    activeTabIds.forEach((tabId: string) => {
      const normalizedTabId = tabId.trim();
      if (normalizedTabId.length > 0) {
        activeLookup.add(normalizedTabId);
      }
    });
    let changed = false;
    this.thumbnailsByTabId.forEach((_state: BrowserTabsOverviewThumbnailState, tabId: string) => {
      if (activeLookup.has(tabId)) {
        return;
      }
      changed = true;
      this.thumbnailsByTabId.delete(tabId);
    });
    if (changed) {
      this.version += 1;
      hilog.info(LOG_DOMAIN, LOG_TAG, 'thumbnail missing-tabs cleanup version=%{public}d', this.version);
    }
    return changed;
  }

}

export const sharedBrowserTabsOverviewThumbnailStore: BrowserTabsOverviewThumbnailStore =
  new BrowserTabsOverviewThumbnailStore();
