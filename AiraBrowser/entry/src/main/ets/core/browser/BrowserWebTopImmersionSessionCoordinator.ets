import { hilog } from '@kit.PerformanceAnalysisKit';
import { BrowserTopImmersionScrollCoordinator } from './BrowserTopImmersionScrollCoordinator';
import { BrowserWindowWebTopGeometryInsets } from './BrowserWindowAvoidAreaCoordinator';

const TOP_IMMERSION_LOG_DOMAIN: number = 0x0000;
// Keep the established device-log filter channel stable after moving ownership out of BrowserShellPage.
const TOP_IMMERSION_DEVICE_LOG_TAG: string = 'BrowserShellPage';
const TOP_IMMERSION_SCROLL_TRANSITION_MS: number = 180;
const COVERED_PAGE_STATUS_BAR_HOLD_MS: number = 450;

type BrowserWebTopImmersionForcedReason =
  'none' |
  'always' |
  'fullscreen' |
  'webapp' |
  'assistant';

export interface BrowserWebTopImmersionFacts {
  activeTabId: string;
  browserShellVisible: boolean;
  webPageVisible: boolean;
  homePageVisible: boolean;
  tabsSheetVisible: boolean;
  scrollTopImmersionEnabled: boolean;
  alwaysTopImmersionEnabled: boolean;
  fullScreenModeEnabled: boolean;
  webAppTopSafeAreaHidden: boolean;
  assistantVideoTakeoverActive: boolean;
  scrollOffsetY: number;
  addressFocused: boolean;
  bottomPanelInteractive: boolean;
  bottomToolbarPinnedBySafeArea?: boolean;
  statusBarVisible: boolean;
}

interface BrowserWebTopImmersionVisibilityRequest {
  respectForcedImmersion?: boolean;
  activeSurfaceReady?: boolean;
  resetScrollBaseline?: boolean;
  animate?: boolean;
}

export interface BrowserWebTopImmersionSessionHost {
  applyPresentation: (visible: boolean, source: string, animationDurationMs: number) => void;
  applyWindowVisibility: (
    visible: boolean,
    source: string,
    shouldApply: () => boolean
  ) => Promise<boolean>;
  scheduleSafeInsetSettle: (source: string) => void;
}

export interface BrowserWebTopImmersionSessionDependencies {
  resolveFacts: () => BrowserWebTopImmersionFacts;
  host: BrowserWebTopImmersionSessionHost;
}

interface BrowserWebTopImmersionPendingHide {
  tabId: string;
  runtimeGeneration: number;
  source: string;
}

interface BrowserWebTopImmersionDeferredHide extends BrowserWebTopImmersionPendingHide {
  animate: boolean;
}

interface BrowserWebTopImmersionVisibilityOverride {
  ownerId: string;
  visible: boolean;
}

export class BrowserWebTopImmersionSessionCoordinator {
  private readonly dependencies: BrowserWebTopImmersionSessionDependencies;
  private readonly scrollCoordinator: BrowserTopImmersionScrollCoordinator;
  private activeTabId: string = '';
  private activeRuntimeGeneration: number = 0;
  private attachedRuntimeGeneration: number = -1;
  private activeWebSurfaceReady: boolean = false;
  private pendingHide: BrowserWebTopImmersionPendingHide | undefined = undefined;
  private visibilityOverride?: BrowserWebTopImmersionVisibilityOverride = undefined;
  private desiredVisible: boolean = true;
  private appliedVisible: boolean = true;
  private appliedVisibilityInitialized: boolean = false;
  private visibilityRequestGeneration: number = 0;
  private scrollReusableHideGeneration: number = -1;
  private pendingWindowOperationCount: number = 0;
  private coveredPagePendingRestore: boolean = false;
  private coveredPageHide?: BrowserWebTopImmersionDeferredHide = undefined;
  private coveredStatusBarHoldTimer: number = -1;
  private visibilityTask: Promise<void> = Promise.resolve();

  constructor(
    dependencies: BrowserWebTopImmersionSessionDependencies,
    scrollCoordinator: BrowserTopImmersionScrollCoordinator = new BrowserTopImmersionScrollCoordinator()
  ) {
    this.dependencies = dependencies;
    this.scrollCoordinator = scrollCoordinator;
  }

  resolveWebTopSystemInsetVp(geometryInsets: BrowserWindowWebTopGeometryInsets): number {
    const facts = this.dependencies.resolveFacts();
    if (facts.alwaysTopImmersionEnabled) {
      return 0;
    }
    const systemTopInsetVp = Math.max(0, Math.ceil(geometryInsets.systemTopInsetVp));
    const cutoutTopInsetVp = Math.max(0, Math.ceil(geometryInsets.cutoutTopInsetVp));
    if (facts.statusBarVisible) {
      return cutoutTopInsetVp;
    }
    return Math.max(systemTopInsetVp, cutoutTopInsetVp);
  }

  syncPolicy(source: string): void {
    this.applyCurrentPolicy(source, this.dependencies.resolveFacts());
  }

  /** Returns false only when the current page leaves visibility to scrolling. */
  private applyCurrentPolicy(source: string, facts: BrowserWebTopImmersionFacts): boolean {
    this.syncActiveSurface(facts);
    const forcedReason = this.resolveForcedReason(facts);
    if (forcedReason === 'none' && this.visibilityOverride === undefined &&
      this.isEligibleWebSurface(facts) && facts.scrollTopImmersionEnabled) {
      return false;
    }
    this.requestVisibility(true, facts, source, this.dependencies.host, {
      respectForcedImmersion: true,
      activeSurfaceReady: forcedReason === 'assistant',
      resetScrollBaseline: true
    });
    return true;
  }

  handleBeforeWebBuild(tabId: string): void {
    const facts = this.dependencies.resolveFacts();
    this.syncActiveSurface(facts);
    if (tabId.length <= 0 || tabId !== facts.activeTabId) {
      return;
    }
    this.activeRuntimeGeneration += 1;
    this.scrollReusableHideGeneration = -1;
    this.coveredPageHide = undefined;
    this.attachedRuntimeGeneration = -1;
    this.activeWebSurfaceReady = false;
    this.syncPolicy('before-web-build');
  }

  handleControllerAttached(tabId: string): void {
    const facts = this.dependencies.resolveFacts();
    this.syncActiveSurface(facts);
    if (tabId.length <= 0 || tabId !== facts.activeTabId) {
      return;
    }
    if (this.activeRuntimeGeneration <= 0) {
      this.activeRuntimeGeneration = 1;
    }
    this.scrollReusableHideGeneration = -1;
    this.attachedRuntimeGeneration = this.activeRuntimeGeneration;
    this.activeWebSurfaceReady = false;
    this.syncPolicy('controller-attached');
  }

  handlePageVisible(tabId: string): void {
    const facts = this.dependencies.resolveFacts();
    this.syncActiveSurface(facts);
    if (tabId.length <= 0 || tabId !== facts.activeTabId || !this.isEligibleWebSurface(facts) ||
      this.activeRuntimeGeneration <= 0 ||
      this.attachedRuntimeGeneration !== this.activeRuntimeGeneration) {
      return;
    }
    this.activeWebSurfaceReady = true;
    const source = this.resolvePendingHideSource(tabId);
    this.syncPolicy(source);
  }

  handleScroll(tabId: string, scrollOffsetY: number, bottomChromeRestoredByScroll: boolean = false): void {
    const facts = this.dependencies.resolveFacts();
    const host = this.dependencies.host;
    this.syncActiveSurface(facts);
    if (!facts.browserShellVisible || tabId !== facts.activeTabId) {
      return;
    }
    const forcedReason = this.resolveForcedReason(facts);
    if (forcedReason !== 'none') {
      const scrollProvesForcedSurfaceReady = forcedReason === 'fullscreen' || forcedReason === 'assistant';
      if (scrollProvesForcedSurfaceReady && tabId === facts.activeTabId && this.isEligibleWebSurface(facts)) {
        this.activeWebSurfaceReady = true;
      }
      // Keep a queued, in-flight or applied hide current across the fling. A new window
      // intent invalidates the generation, and a failed hide restores desiredVisible.
      if (this.scrollReusableHideGeneration === this.visibilityRequestGeneration &&
        !this.desiredVisible && !facts.statusBarVisible && this.coveredStatusBarHoldTimer < 0 &&
        this.canApplyHidden(facts, forcedReason)) {
        this.scrollCoordinator.reset(tabId, facts.scrollOffsetY);
        return;
      }
      this.requestVisibility(false, facts, 'web-scroll-forced', host, {
        respectForcedImmersion: true,
        activeSurfaceReady: scrollProvesForcedSurfaceReady,
        resetScrollBaseline: true
      });
      return;
    }
    if (tabId === facts.activeTabId && this.isEligibleWebSurface(facts)) {
      this.activeWebSurfaceReady = true;
    }
    const decision = this.scrollCoordinator.handleScroll({
      tabId: tabId,
      scrollOffsetY: scrollOffsetY,
      webPageVisible: facts.webPageVisible,
      addressFocused: facts.addressFocused,
      bottomPanelInteractive: facts.bottomPanelInteractive && facts.bottomToolbarPinnedBySafeArea !== true,
      bottomChromeRestoredByScroll: bottomChromeRestoredByScroll,
      showTabsSheet: facts.tabsSheetVisible,
      scrollImmersionEnabled: facts.scrollTopImmersionEnabled,
      // Let a reverse swipe cancel a deferred hide even while the window
      // and the web viewport are still showing the status bar.
      currentStatusBarVisible: facts.statusBarVisible && this.coveredPageHide === undefined
    });
    if (!decision.changed) {
      return;
    }
    this.requestVisibility(decision.statusBarVisible, facts, 'web-scroll', host, {
      respectForcedImmersion: true,
      activeSurfaceReady: true,
      // Bottom chrome applies first and is already interactive when an upward
      // scroll restores it. Preserve that scroll intent instead of treating the
      // fresh interactive fact as a manual panel reveal. Focus/sheets still snap.
      animate: this.isEligibleWebSurface(facts) && facts.scrollTopImmersionEnabled &&
        !facts.addressFocused && (!facts.bottomPanelInteractive ||
          facts.bottomToolbarPinnedBySafeArea === true || bottomChromeRestoredByScroll)
    });
  }

  resetScrollBaseline(tabId: string, scrollOffsetY: number): void {
    this.scrollCoordinator.reset(tabId, scrollOffsetY);
  }

  reassertVisibleWindow(
    source: string
  ): Promise<void> {
    const host = this.dependencies.host;
    const facts = this.dependencies.resolveFacts();
    if (!this.desiredVisible || !facts.statusBarVisible) {
      return Promise.resolve();
    }
    this.pendingHide = undefined;
    const requestGeneration = ++this.visibilityRequestGeneration;
    // The pending safe-area measurement requested this refresh. Scheduling a
    // new settle here would cancel that measurement before it can run.
    this.enqueueWindowVisibility(true, source, host, requestGeneration, true, true);
    return this.visibilityTask;
  }

  requestVisible(source: string): void {
    const facts = this.dependencies.resolveFacts();
    this.requestVisibility(true, facts, source, this.dependencies.host, {
      resetScrollBaseline: true
    });
  }

  releaseVisible(source: string): void {
    this.clearCoveredStatusBarHold();
    this.coveredPagePendingRestore = false;
    const facts = this.dependencies.resolveFacts();
    this.requestVisibility(true, facts, source, this.dependencies.host, {
      respectForcedImmersion: false,
      resetScrollBaseline: true
    });
  }

  /**
   * Another page is covering the browser. Show the status bar for that page, but
   * leave the web viewport where it is. Resizing it during the transition stutters
   * the animation.
   */
  releaseCoveredPage(source: string): void {
    this.clearCoveredStatusBarHold();
    const facts = this.dependencies.resolveFacts();
    this.scrollCoordinator.reset(facts.activeTabId, facts.scrollOffsetY);
    this.pendingHide = undefined;
    this.desiredVisible = true;
    this.coveredPagePendingRestore = true;
    const requestGeneration = ++this.visibilityRequestGeneration;
    this.enqueueWindowVisibility(true, source, this.dependencies.host, requestGeneration, true, true);
  }

  /**
   * The browser page is back, but the page that covered it is still leaving.
   * Keep the status bar up until that transition ends, then match the web page again.
   */
  holdCoveredStatusBarForPageReturn(): void {
    if (!this.coveredPagePendingRestore) {
      return;
    }
    this.coveredPagePendingRestore = false;
    this.clearCoveredStatusBarHold();
    this.coveredStatusBarHoldTimer = setTimeout((): void => {
      this.coveredStatusBarHoldTimer = -1;
      const deferred = this.coveredPageHide;
      this.coveredPageHide = undefined;
      const facts = this.dependencies.resolveFacts();
      if (!facts.browserShellVisible || this.applyCurrentPolicy('page-show', facts)) {
        return;
      }
      if (deferred !== undefined && deferred.tabId === facts.activeTabId &&
        deferred.runtimeGeneration === this.activeRuntimeGeneration &&
        this.activeWebSurfaceReady && !facts.addressFocused &&
        (!facts.bottomPanelInteractive || facts.bottomToolbarPinnedBySafeArea === true)) {
        this.requestVisibility(false, facts, deferred.source, this.dependencies.host, {
          animate: deferred.animate
        });
      } else {
        this.restoreCoveredPage('page-show');
      }
    }, COVERED_PAGE_STATUS_BAR_HOLD_MS);
  }

  cancelCoveredStatusBarHold(): void {
    this.clearCoveredStatusBarHold();
  }

  private clearCoveredStatusBarHold(): void {
    if (this.coveredStatusBarHoldTimer >= 0) {
      clearTimeout(this.coveredStatusBarHoldTimer);
      this.coveredStatusBarHoldTimer = -1;
    }
    this.coveredPageHide = undefined;
  }

  /**
   * The browser is visible again. Put the status bar back in line with the web
   * page, still without resizing it. The following policy sync applies the real mode.
   */
  restoreCoveredPage(source: string): void {
    const facts = this.dependencies.resolveFacts();
    if (this.desiredVisible === facts.statusBarVisible &&
      this.appliedVisibilityInitialized && this.appliedVisible === facts.statusBarVisible) {
      return;
    }
    this.desiredVisible = facts.statusBarVisible;
    this.pendingHide = undefined;
    const requestGeneration = ++this.visibilityRequestGeneration;
    this.enqueueWindowVisibility(
      facts.statusBarVisible, source, this.dependencies.host, requestGeneration, true, true
    );
  }

  requestVisibilityIntent(
    visible: boolean,
    source: string
  ): void {
    const facts = this.dependencies.resolveFacts();
    this.requestVisibility(visible, facts, source, this.dependencies.host, {
      respectForcedImmersion: true
    });
  }

  setVisibilityOverride(ownerId: string, visible: boolean, source: string): void {
    const normalizedOwnerId: string = ownerId.trim();
    if (normalizedOwnerId.length <= 0) {
      return;
    }
    this.visibilityOverride = {
      ownerId: normalizedOwnerId,
      visible: visible
    };
    const facts = this.dependencies.resolveFacts();
    this.requestVisibility(visible, facts, source, this.dependencies.host, {
      respectForcedImmersion: true
    });
  }

  releaseVisibilityOverride(ownerId: string, source: string): void {
    const visibilityOverride = this.visibilityOverride;
    if (visibilityOverride === undefined || visibilityOverride.ownerId !== ownerId.trim()) {
      return;
    }
    this.visibilityOverride = undefined;
    this.syncPolicy(source);
  }

  requestFullscreenHidden(): void {
    const facts = this.dependencies.resolveFacts();
    this.requestVisibility(false, facts, 'fullscreen-mode', this.dependencies.host, {
      respectForcedImmersion: true,
      activeSurfaceReady: true
    });
  }

  refreshVisibleInset(source: string): void {
    const facts = this.dependencies.resolveFacts();
    this.syncActiveSurface(facts);
    if (!this.desiredVisible || !facts.statusBarVisible || this.resolveForcedReason(facts) !== 'none') {
      return;
    }
    this.dependencies.host.applyPresentation(true, source, 0);
  }

  private requestVisibility(
    requestedVisible: boolean,
    facts: BrowserWebTopImmersionFacts,
    source: string,
    host: BrowserWebTopImmersionSessionHost,
    options: BrowserWebTopImmersionVisibilityRequest = {}
  ): void {
    this.syncActiveSurface(facts);
    if (options.resetScrollBaseline === true) {
      this.scrollCoordinator.reset(facts.activeTabId, facts.scrollOffsetY);
    }
    if (options.activeSurfaceReady === true && facts.activeTabId === this.activeTabId) {
      this.activeWebSurfaceReady = true;
    }
    const respectForcedImmersion = options.respectForcedImmersion !== false;
    const forcedReason = respectForcedImmersion ? this.resolveForcedReason(facts) : 'none';
    const overrideVisible = this.visibilityOverride?.visible;
    const nextVisible = forcedReason !== 'none'
      ? false
      : (overrideVisible !== undefined ? overrideVisible : requestedVisible);
    this.coveredPageHide = undefined;
    // A protected return must keep both the clearance and the native bar.
    // Leave the previous page's in-flight show intact until the hold expires.
    if (!nextVisible && this.coveredStatusBarHoldTimer >= 0) {
      // Forced modes and reader overrides are read afresh on return.
      if (forcedReason === 'none' && overrideVisible === undefined) {
        this.coveredPageHide = {
          tabId: this.activeTabId,
          runtimeGeneration: this.activeRuntimeGeneration,
          source: source,
          animate: options.animate === true
        };
      }
      return;
    }
    this.desiredVisible = nextVisible;
    const requestGeneration = ++this.visibilityRequestGeneration;
    if (!nextVisible && !this.canApplyHidden(facts, forcedReason)) {
      this.pendingHide = {
        tabId: this.activeTabId,
        runtimeGeneration: this.activeRuntimeGeneration,
        source: source
      };
      return;
    }
    this.pendingHide = undefined;
    const animationDurationMs = options.animate === true && forcedReason === 'none' &&
      overrideVisible === undefined ? TOP_IMMERSION_SCROLL_TRANSITION_MS : 0;
    if (facts.statusBarVisible !== nextVisible) {
      host.applyPresentation(nextVisible, source, animationDurationMs);
    }
    if (!nextVisible) {
      this.scrollReusableHideGeneration = requestGeneration;
    }
    this.enqueueWindowVisibility(nextVisible, source, host, requestGeneration, false);
  }

  private resolveForcedReason(facts: BrowserWebTopImmersionFacts): BrowserWebTopImmersionForcedReason {
    if (facts.assistantVideoTakeoverActive) {
      return 'assistant';
    }
    if (!this.isEligibleWebSurface(facts)) {
      return 'none';
    }
    if (facts.fullScreenModeEnabled) {
      return 'fullscreen';
    }
    if (facts.webAppTopSafeAreaHidden) {
      return 'webapp';
    }
    if (facts.alwaysTopImmersionEnabled) {
      return 'always';
    }
    return 'none';
  }

  private isEligibleWebSurface(facts: BrowserWebTopImmersionFacts): boolean {
    return facts.browserShellVisible &&
      facts.webPageVisible &&
      !facts.homePageVisible &&
      !facts.tabsSheetVisible &&
      facts.activeTabId.length > 0;
  }

  private canApplyHidden(
    facts: BrowserWebTopImmersionFacts,
    forcedReason: BrowserWebTopImmersionForcedReason
  ): boolean {
    if (forcedReason === 'assistant') {
      return true;
    }
    return this.isEligibleWebSurface(facts) && this.activeWebSurfaceReady;
  }

  private syncActiveSurface(facts: BrowserWebTopImmersionFacts): void {
    const nextActiveTabId = facts.activeTabId.trim();
    if (nextActiveTabId !== this.activeTabId) {
      this.activeTabId = nextActiveTabId;
      this.scrollReusableHideGeneration = -1;
      this.activeRuntimeGeneration = 0;
      this.attachedRuntimeGeneration = -1;
      this.activeWebSurfaceReady = false;
      this.pendingHide = undefined;
      this.coveredPageHide = undefined;
    }
    if (facts.homePageVisible || nextActiveTabId.length <= 0) {
      this.activeWebSurfaceReady = false;
      this.pendingHide = undefined;
      this.coveredPageHide = undefined;
    }
  }

  private resolvePendingHideSource(tabId: string): string {
    const pendingHide = this.pendingHide;
    if (pendingHide === undefined || pendingHide.tabId !== tabId ||
      pendingHide.runtimeGeneration !== this.activeRuntimeGeneration) {
      return 'page-visible';
    }
    return pendingHide.source;
  }

  private enqueueWindowVisibility(
    visible: boolean,
    source: string,
    host: BrowserWebTopImmersionSessionHost,
    requestGeneration: number,
    forceApply: boolean,
    skipSafeInsetSettle: boolean = false
  ): void {
    if (!forceApply && this.pendingWindowOperationCount <= 0 &&
      this.appliedVisibilityInitialized && this.appliedVisible === visible) {
      return;
    }
    const isCurrent = (): boolean => {
      return requestGeneration === this.visibilityRequestGeneration && this.desiredVisible === visible;
    };
    const apply = async (): Promise<void> => {
      const applied = await host.applyWindowVisibility(visible, source, isCurrent);
      if (!applied && isCurrent()) {
        throw new Error('Window did not apply status bar visibility.');
      }
    };
    this.pendingWindowOperationCount += 1;
    this.visibilityTask = this.visibilityTask
      .catch((_error: Error) => {
      })
      .then(() => {
        if (!isCurrent()) {
          return;
        }
        return apply()
          .catch((error: Error): Promise<void> => {
            // Showing is the safe fallback. Retry it once, within the same
            // serialized operation, never by scheduling a fresh settle cycle.
            if (visible && isCurrent()) {
              return apply();
            }
            throw error;
          })
          .then(() => {
            if (!isCurrent()) {
              this.appliedVisibilityInitialized = false;
              return;
            }
            this.appliedVisible = visible;
            this.appliedVisibilityInitialized = true;
            if (!skipSafeInsetSettle) {
              host.scheduleSafeInsetSettle(source);
            }
          });
      })
      .catch((error: Error) => {
        this.appliedVisibilityInitialized = false;
        if (!isCurrent()) {
          return;
        }
        if (!visible) {
          this.desiredVisible = true;
          this.pendingHide = {
            tabId: this.activeTabId,
            runtimeGeneration: this.activeRuntimeGeneration,
            source: source
          };
          host.applyPresentation(true, `${source}-fallback`, 0);
        }
        hilog.warn(
          TOP_IMMERSION_LOG_DOMAIN,
          TOP_IMMERSION_DEVICE_LOG_TAG,
          'Failed to set status bar visible=%{public}s on %{public}s: %{public}s',
          visible ? 'true' : 'false',
          source,
          error.message
        );
      })
      .then(() => {
        this.pendingWindowOperationCount = Math.max(0, this.pendingWindowOperationCount - 1);
      });
  }

}
