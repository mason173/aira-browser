import { sharedBrowsingActivitySignal } from '../../common/activity/BrowsingActivitySignal';
import { SiteIconService } from '../../services/siteicons/SiteIconService';
import { maintainBrowserImageCaches } from '../../services/web/BrowserImageFileCache';
import { BrowserTabPreviewCacheStore } from '../../services/web/BrowserTabPreviewCacheStore';
import { WebStateSnapshotStore } from '../web/WebStateSnapshotStore';

const START_DELAY_MS: number = 12000;
const RESUME_DELAY_MS: number = 2500;
const STAGE_GAP_MS: number = 750;
const MAINTENANCE_INTERVAL_MS: number = 6 * 60 * 60 * 1000;

type CacheStage = 'images' | 'snapshots' | 'previews' | 'icons';
const STAGES: CacheStage[] = ['images', 'snapshots', 'previews', 'icons'];

// Every stage delegates deletion to the owner of the files. There is no
// generic directory wipe, ArkWeb call or network request on the idle path.
export class BrowserCacheMaintenanceCoordinator {
  private readonly loadRetainedIds: () => Promise<string[]>;
  private readonly loadSnapshotPaths: () => Promise<string[]>;
  private readonly running: Map<CacheStage, Promise<void>> = new Map();
  private manual?: Promise<void>;
  private timer: number = -1;
  private foreground: boolean = false;
  private idleRunning: boolean = false;
  private nextStage: number = 0;
  private lastCompletedAt: number = 0;

  constructor(loadRetainedIds: () => Promise<string[]>, loadSnapshotPaths: () => Promise<string[]>) {
    this.loadRetainedIds = loadRetainedIds;
    this.loadSnapshotPaths = loadSnapshotPaths;
  }

  notifyForeground(): void {
    this.foreground = true;
    this.schedule(START_DELAY_MS);
  }

  notifyBackground(): void {
    this.foreground = false;
    if (this.timer >= 0) {
      clearTimeout(this.timer);
      this.timer = -1;
    }
  }

  private schedule(delay: number): void {
    const elapsed = Date.now() - this.lastCompletedAt;
    if (!this.foreground || this.timer >= 0 || this.idleRunning ||
      (this.lastCompletedAt > 0 && elapsed >= 0 && elapsed < MAINTENANCE_INTERVAL_MS)) {
      return;
    }
    this.timer = setTimeout(() => {
      this.timer = -1;
      void this.runIdleStage();
    }, delay);
  }

  private async runIdleStage(): Promise<void> {
    if (!this.foreground) {
      return;
    }
    if (this.manual !== undefined || sharedBrowsingActivitySignal.isBrowsingRecently()) {
      this.schedule(RESUME_DELAY_MS);
      return;
    }
    this.idleRunning = true;
    try {
      await this.runStage(STAGES[this.nextStage]);
    } catch (_error) {
      // Leave inaccessible files for the next pass. Independent stages still run.
    } finally {
      this.idleRunning = false;
      this.nextStage++;
      if (this.nextStage === STAGES.length) {
        this.nextStage = 0;
        this.lastCompletedAt = Date.now();
      } else {
        this.schedule(STAGE_GAP_MS);
      }
    }
  }

  // The explicit image clear is serialized by BrowserImageFileCache itself.
  async reclaimObsoleteFiles(): Promise<void> {
    if (this.manual !== undefined) {
      return this.manual;
    }
    this.manual = this.runManualStages();
    try {
      await this.manual;
    } finally {
      this.manual = undefined;
    }
  }

  private async runManualStages(): Promise<void> {
    let failure: Error | undefined = undefined;
    for (const stage of STAGES) {
      if (stage === 'images') {
        continue;
      }
      try {
        await this.runStage(stage);
      } catch (error) {
        failure = error as Error;
      }
    }
    if (failure !== undefined) {
      throw failure;
    }
  }

  private async runStage(stage: CacheStage): Promise<void> {
    const current = this.running.get(stage);
    if (current !== undefined) {
      return current;
    }
    const task = this.perform(stage);
    this.running.set(stage, task);
    try {
      await task;
    } finally {
      this.running.delete(stage);
    }
  }

  private async perform(stage: CacheStage): Promise<void> {
    switch (stage) {
      case 'images':
        return maintainBrowserImageCaches();
      case 'snapshots':
        await new WebStateSnapshotStore().pruneOrphans(this.loadSnapshotPaths);
        return;
      case 'previews':
        await BrowserTabPreviewCacheStore.pruneOrphans(this.loadRetainedIds);
        return;
      case 'icons':
        await new SiteIconService().prune();
        return;
    }
  }
}
