import { HomeSearchPanelDetent } from './HomeSearchPanelDetentViewModel';

export interface BrowserTopImmersionScrollConfig {
  hideDeltaPx: number;
  revealDeltaPx: number;
  visibilitySwitchCooldownMs: number;
}

/**
 * Whether the bottom panel is engaged enough that scroll immersion must keep the status bar visible.
 *
 * Only an expanded panel counts: the address input session and a raised action surface both sit at
 * `middle`. A resting (`low`) or collapsed (`peek`) toolbar does not, because the user is not
 * interacting with it.
 *
 * The resting toolbar must not count. It is the normal state during any scroll, and with the
 * "always show" scroll behavior it never leaves `resting`, so treating "the toolbar is not
 * scroll-collapsed" as engaged would pin the status bar visible and disable immersion entirely.
 */
export function isBottomPanelEngagedForTopImmersion(detent: HomeSearchPanelDetent): boolean {
  return detent === 'middle';
}

export interface BrowserTopImmersionScrollInput {
  tabId: string;
  scrollOffsetY: number;
  webPageVisible: boolean;
  addressFocused: boolean;
  bottomPanelInteractive: boolean;
  bottomChromeRestoredByScroll?: boolean;
  showTabsSheet: boolean;
  scrollImmersionEnabled: boolean;
  currentStatusBarVisible: boolean;
}

export interface BrowserTopImmersionScrollDecision {
  statusBarVisible: boolean;
  changed: boolean;
}

interface BrowserTopImmersionScrollState {
  tabId: string;
  lastScrollOffsetY: number;
  downwardDelta: number;
  upwardDelta: number;
  lastVisibilitySwitchAt: number;
}

const TOP_ROW_SCROLL_CONFIG: BrowserTopImmersionScrollConfig = {
  hideDeltaPx: 24,
  revealDeltaPx: 32,
  visibilitySwitchCooldownMs: 0
};

const DEFAULT_SCROLL_CONFIG: BrowserTopImmersionScrollConfig = {
  hideDeltaPx: TOP_ROW_SCROLL_CONFIG.hideDeltaPx,
  revealDeltaPx: TOP_ROW_SCROLL_CONFIG.revealDeltaPx,
  visibilitySwitchCooldownMs: 360
};

/** The system bar and the split address row follow the same motion, but only the system bar
 * needs a cooldown between window operations. Keep independent baselines for their visibility. */
export class BrowserTopChromeScrollTracker {
  private state: BrowserTopImmersionScrollState = {
    tabId: '',
    lastScrollOffsetY: 0,
    downwardDelta: 0,
    upwardDelta: 0,
    lastVisibilitySwitchAt: 0
  };
  private readonly config: BrowserTopImmersionScrollConfig;

  constructor(config: BrowserTopImmersionScrollConfig = TOP_ROW_SCROLL_CONFIG) {
    this.config = config;
  }

  resolveVisible(tabId: string, scrollOffsetY: number, visible: boolean, track: boolean,
    now: number = Date.now()): boolean {
    const normalizedY = Math.max(0, Math.floor(scrollOffsetY));
    const tabChanged = this.state.tabId !== tabId;
    if (tabChanged || !track) {
      this.reset(tabId, normalizedY);
      return tabChanged || visible;
    }
    const delta = normalizedY - this.state.lastScrollOffsetY;
    this.state.lastScrollOffsetY = normalizedY;
    if (delta > 0) {
      this.state.downwardDelta += delta;
      this.state.upwardDelta = 0;
    } else if (delta < 0) {
      this.state.upwardDelta += Math.abs(delta);
      this.state.downwardDelta = 0;
    }
    // A short page can run out of scroll range before the normal reveal threshold. A correction
    // to zero takes the untracked branch above and never counts as a gesture back to the top.
    const returnedToTop = !visible && normalizedY === 0 && delta < 0;
    if (!returnedToTop && this.isVisibilitySwitchCoolingDown(now)) {
      return visible;
    }
    if (visible && normalizedY > 0 && this.state.downwardDelta >= this.config.hideDeltaPx) {
      this.state.downwardDelta = 0;
      this.state.lastVisibilitySwitchAt = Math.max(0, Math.floor(now));
      return false;
    }
    if (returnedToTop || (!visible && this.state.upwardDelta >= this.config.revealDeltaPx)) {
      this.state.upwardDelta = 0;
      this.state.lastVisibilitySwitchAt = Math.max(0, Math.floor(now));
      return true;
    }
    return visible;
  }

  private isVisibilitySwitchCoolingDown(now: number): boolean {
    const cooldownMs = Math.max(0, Math.floor(this.config.visibilitySwitchCooldownMs));
    if (cooldownMs <= 0 || this.state.lastVisibilitySwitchAt <= 0) {
      return false;
    }
    return Math.max(0, Math.floor(now)) - this.state.lastVisibilitySwitchAt < cooldownMs;
  }

  reset(tabId: string = '', scrollOffsetY: number = 0): void {
    this.state = {
      tabId: tabId,
      lastScrollOffsetY: Math.max(0, Math.floor(scrollOffsetY)),
      downwardDelta: 0,
      upwardDelta: 0,
      lastVisibilitySwitchAt: tabId === this.state.tabId ? this.state.lastVisibilitySwitchAt : 0
    };
  }
}

export class BrowserTopImmersionScrollCoordinator {
  private readonly tracker: BrowserTopChromeScrollTracker;

  constructor(config: BrowserTopImmersionScrollConfig = DEFAULT_SCROLL_CONFIG) {
    this.tracker = new BrowserTopChromeScrollTracker(config);
  }

  handleScroll(input: BrowserTopImmersionScrollInput, now: number = Date.now()): BrowserTopImmersionScrollDecision {
    const forceVisible = this.shouldForceVisible(input);
    const visible = this.tracker.resolveVisible(input.tabId, input.scrollOffsetY,
      forceVisible || input.currentStatusBarVisible, !forceVisible, now);
    return {
      statusBarVisible: visible,
      changed: visible !== input.currentStatusBarVisible
    };
  }

  reset(tabId: string = '', scrollOffsetY: number = 0): void {
    this.tracker.reset(tabId, scrollOffsetY);
  }

  private shouldForceVisible(input: BrowserTopImmersionScrollInput): boolean {
    // `bottomChromeRestoredByScroll` is the upward scroll that just brought the toolbar back. Both
    // chromes restore together, so the status bar returns on that same event even when the upward
    // movement alone is below `revealDeltaPx`. It must be an event, not the ambient resting state:
    // a toolbar that is resting because it never scroll-collapses ("always show") would otherwise
    // force the status bar visible on every scroll and cancel immersion.
    return !input.scrollImmersionEnabled ||
      !input.webPageVisible ||
      input.showTabsSheet ||
      input.addressFocused ||
      input.bottomPanelInteractive ||
      input.bottomChromeRestoredByScroll === true;
  }
}
