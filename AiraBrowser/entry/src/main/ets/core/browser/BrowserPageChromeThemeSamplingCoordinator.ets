import { AIRA_ENABLE_SCROLL_DIAGNOSTICS } from '../../common/config/AiraScrollDiagnostics';
import { webview } from '@kit.ArkWeb';
import { BrowserResolvedThemeMode } from '../../common/models/BrowserModels';
import { UIContext } from '@kit.ArkUI';
import {
  BrowserPageChromeThemeProbe,
  BrowserPageChromeThemeProbeDispatchHost,
  BrowserPageChromeThemeSnapshot,
  canSamplePageChromeTheme
} from './BrowserPageChromeThemeProbe';
import { BrowserTabState, BrowserTabManagerPort } from '../tabs/TabManager';
import { BrowserRuntimeLifecyclePort } from '../../services/web/BrowserRuntimeLifecyclePort';
import {
  BrowserChromeRuntimeCoordinator,
  BrowserChromeRuntimeState
} from './BrowserChromeRuntimeCoordinator';
import { BrowserWebScrollInteractionCoordinator } from './BrowserWebScrollInteractionCoordinator';
import {
  BrowserWebTopSafeAreaColorSampler,
  BrowserWebTopSafeAreaColorSampleResult
} from '../../services/browser/BrowserWebTopSafeAreaColorSampler';
import { buildBrowserTabPreviewComponentSnapshotId } from '../../services/web/BrowserTabPreviewCaptureService';
import { AiraLoadScrollJankProbe } from '../../common/debug/AiraLoadScrollJankProbe';

export interface BrowserPageChromeThemeVisualSamplingContext {
  uiContext: UIContext;
  systemTopInsetPx: number;
  contentGapPx: number;
}

export interface BrowserPageChromeThemeSamplingFacts {
  tabs: BrowserTabState[];
  activeTabId: string;
  webPageVisible: boolean;
  showTabsSheet: boolean;
  chromeRuntimeState: BrowserChromeRuntimeState;
  visualSamplingSuppressed: boolean;
}

export interface BrowserPageChromeThemeSamplingHost {
  readFacts: () => BrowserPageChromeThemeSamplingFacts;
  resolveVisualSamplingContext: () => BrowserPageChromeThemeVisualSamplingContext;
  publishChromeRuntimeState: (state: BrowserChromeRuntimeState) => void;
  syncBottomPanelStatusBarStyle: () => void;
}

interface BrowserPageChromeThemeSamplingDependencies {
  runtimeLifecyclePort: BrowserRuntimeLifecyclePort;
  tabManager: BrowserTabManagerPort;
  chromeRuntimeCoordinator: BrowserChromeRuntimeCoordinator;
  resolveWebScrollInteractionCoordinator: () => BrowserWebScrollInteractionCoordinator;
  colorSampler: BrowserWebTopSafeAreaColorSampler;
}

// Each new object is a separate epoch, even for a reload of the same URL.
interface BrowserPageChromeThemeTask {
  tabId: string;
  url: string;
  pendingUrl: string;
  controller: webview.WebviewController;
  baseDelayMs: number;
  themeChanged: boolean;
  replaceOnMiss: boolean;
}

interface BrowserPageChromeThemeTaskState {
  timer: number;
  lastRunAt: number;
  task?: BrowserPageChromeThemeTask;
}

const MIN_SCRIPT_PROBE_INTERVAL_MS: number = 900;
const MIN_VISUAL_SAMPLE_INTERVAL_MS: number = 1200;
const DEFERRED_SCRIPT_PROBE_DELAY_MS: number = 1600;
const THEME_SIGNAL_FALLBACK_DELAY_MS: number = 180;
const VISUAL_SAMPLE_DELAY_MS: number = 120;

export class BrowserPageChromeThemeSamplingCoordinator {
  private readonly probe: BrowserPageChromeThemeProbe = new BrowserPageChromeThemeProbe();
  private readonly dependencies: BrowserPageChromeThemeSamplingDependencies;
  private readonly host: BrowserPageChromeThemeSamplingHost;
  // A route or appearance change can arrive while a tab is hidden. Never keep a
  // controller or URL alive just to remember that its colors need refreshing.
  private browserMode?: BrowserResolvedThemeMode;
  private forceDark: boolean = false;
  private drawsUnderStrip: boolean = false;
  private readonly pendingProbes: Set<string> = new Set<string>();
  private readonly pendingVisuals: Set<string> = new Set<string>();
  private readonly scriptProbeState: BrowserPageChromeThemeTaskState = { timer: -1, lastRunAt: 0 };
  private readonly visualSampleState: BrowserPageChromeThemeTaskState = { timer: -1, lastRunAt: 0 };

  constructor(
    dependencies: BrowserPageChromeThemeSamplingDependencies,
    host: BrowserPageChromeThemeSamplingHost
  ) {
    this.dependencies = dependencies;
    this.host = host;
  }

  scheduleScriptProbe(tabId: string): void {
    this.schedule(this.scriptProbeState, tabId, DEFERRED_SCRIPT_PROBE_DELAY_MS);
    // Temporary [DEBUG-load-scroll-jank-7c4d] probe: this is the load-finished / page-end entry
    // point, so it is where the "page appeared, then the first swipe stutters" window opens.
    if (AIRA_ENABLE_SCROLL_DIAGNOSTICS) {
      this.startLoadScrollJankWindow();
    }
  }

  private startLoadScrollJankWindow(): void {
    try {
      AiraLoadScrollJankProbe.markLoadFinished();
      AiraLoadScrollJankProbe.startFrameCadence(this.host.resolveVisualSamplingContext().uiContext);
    } catch (_error) {
    }
  }

  scheduleVisualSample(tabId: string): void {
    this.schedule(this.visualSampleState, tabId, VISUAL_SAMPLE_DELAY_MS);
  }

  handleThemeSignal(tabId: string, payloadJson: string): void {
    const probeStartedAt = AiraLoadScrollJankProbe.beginUiTask('handle_theme_signal');
    const facts = this.host.readFacts();
    if (this.resolveEligibleTab(tabId, facts) === undefined) {
      if (facts.chromeRuntimeState.pageChromeThemes?.[tabId]?.hasThemeProbe) {
        this.pendingProbes.add(tabId);
      }
      AiraLoadScrollJankProbe.endUiTask('handle_theme_signal', probeStartedAt);
      return;
    }
    const snapshot = this.probe.parseProbeResult(payloadJson);
    const hasColorSignal = snapshot.themeColor.length > 0 || snapshot.pageBackgroundColor.length > 0;
    if (hasColorSignal) {
      this.applyPageChromeTheme(tabId, snapshot);
      AiraLoadScrollJankProbe.endUiTask('handle_theme_signal', probeStartedAt);
      return;
    }
    this.pendingProbes.add(tabId);
    this.schedule(this.scriptProbeState, tabId, THEME_SIGNAL_FALLBACK_DELAY_MS);
    AiraLoadScrollJankProbe.endUiTask('handle_theme_signal', probeStartedAt);
  }

  syncAppearance(mode: BrowserResolvedThemeMode, forceDark: boolean, drawsUnderStrip: boolean): void {
    if (this.browserMode === mode && this.forceDark === forceDark && this.drawsUnderStrip === drawsUnderStrip) {
      return;
    }
    const changed = this.browserMode !== undefined;
    this.browserMode = mode;
    this.forceDark = forceDark;
    this.drawsUnderStrip = drawsUnderStrip;
    if (!changed) {
      return;
    }
    const facts = this.host.readFacts();
    // Background tabs will update only when shown, even if the system theme
    // changes several times while they are parked.
    Object.keys(facts.chromeRuntimeState.pageChromeThemes).forEach((tabId: string) => {
      if (tabId !== facts.activeTabId) {
        this.pendingProbes.add(tabId);
        this.pendingVisuals.add(tabId);
      }
    });
    if (facts.webPageVisible && !drawsUnderStrip) {
      this.refreshDocument(facts.activeTabId);
    } else if (facts.activeTabId.length > 0 && !drawsUnderStrip) {
      this.pendingProbes.add(facts.activeTabId);
      this.pendingVisuals.add(facts.activeTabId);
    }
  }

  refreshDocument(tabId: string): void {
    const facts = this.host.readFacts();
    const tab = this.dependencies.tabManager.getTab(facts.tabs, tabId);
    if (tab === undefined || tab.isHome || !canSamplePageChromeTheme(tab)) {
      this.clearTab(tabId);
      return;
    }
    // Keep the old strip while the same document repaints. A completion from
    // before the change (even for the same URL) cannot represent the new theme.
    this.clearTask(this.scriptProbeState, tabId);
    this.pendingProbes.add(tabId);
    this.pendingVisuals.add(tabId);
    this.schedule(this.scriptProbeState, tabId, THEME_SIGNAL_FALLBACK_DELAY_MS);
    this.schedule(this.visualSampleState, tabId, VISUAL_SAMPLE_DELAY_MS, true);
  }

  resumeTab(tabId: string): void {
    const facts = this.host.readFacts();
    const tab = this.resolveEligibleTab(tabId, facts);
    // A committed tab keeps its URL in both fields. Only a different pending
    // destination or an unfinished load should delay a return to that document.
    if (tab === undefined || tab.url.length === 0 || (tab.pendingUrl.length > 0 && tab.pendingUrl !== tab.url) ||
      tab.runtimeState === 'loading' || tab.runtimeState === 'restoring' || tab.lastLoadedAt === 0) {
      return;
    }
    const theme = facts.chromeRuntimeState.pageChromeThemes[tabId];
    if (this.pendingProbes.has(tabId) || !theme?.hasThemeProbe) {
      this.schedule(this.scriptProbeState, tabId, DEFERRED_SCRIPT_PROBE_DELAY_MS);
    }
    if (this.pendingVisuals.has(tabId) || theme === undefined) {
      this.schedule(this.visualSampleState, tabId, VISUAL_SAMPLE_DELAY_MS);
    }
  }

  clearTab(tabId: string): void {
    this.pendingProbes.delete(tabId);
    this.pendingVisuals.delete(tabId);
    const facts = this.host.readFacts();
    const isActiveTab = tabId === facts.activeTabId;
    this.clearTask(this.scriptProbeState, tabId);
    this.clearTask(this.visualSampleState, tabId);
    if (isActiveTab) {
      // A completed read no longer has a task, but its cooldown still belongs to the old page.
      this.visualSampleState.lastRunAt = 0;
    }
    const nextState = this.dependencies.chromeRuntimeCoordinator.clearPageChromeTheme(
      facts.chromeRuntimeState,
      tabId
    );
    if (nextState === facts.chromeRuntimeState) {
      return;
    }
    this.host.publishChromeRuntimeState(nextState);
    if (isActiveTab) {
      this.host.syncBottomPanelStatusBarStyle();
    }
  }

  private clearTask(state: BrowserPageChromeThemeTaskState, tabId: string): void {
    if (state.task?.tabId !== tabId) {
      return;
    }
    if (state.timer >= 0) {
      clearTimeout(state.timer);
      state.timer = -1;
    }
    state.task = undefined;
  }

  private resolveEligibleTab(
    tabId: string,
    facts: BrowserPageChromeThemeSamplingFacts
  ): BrowserTabState | undefined {
    if (tabId.length === 0 || tabId !== facts.activeTabId || !facts.webPageVisible || facts.showTabsSheet) {
      return undefined;
    }
    const tab = this.dependencies.tabManager.getTab(facts.tabs, tabId);
    return tab !== undefined && canSamplePageChromeTheme(tab) ? tab : undefined;
  }

  private isCurrent(state: BrowserPageChromeThemeTaskState, task: BrowserPageChromeThemeTask): boolean {
    if (state.task !== task) {
      return false;
    }
    const facts = this.host.readFacts();
    if (state === this.visualSampleState && facts.visualSamplingSuppressed) {
      return false;
    }
    const tab = this.resolveEligibleTab(task.tabId, facts);
    return tab !== undefined && tab.url === task.url && tab.pendingUrl === task.pendingUrl &&
      this.dependencies.runtimeLifecyclePort.resolveController(task.tabId) === task.controller;
  }

  private schedule(
    state: BrowserPageChromeThemeTaskState,
    tabId: string,
    baseDelayMs: number,
    themeChanged: boolean = false
  ): void {
    const facts = this.host.readFacts();
    const visual = state === this.visualSampleState;
    if (visual && facts.visualSamplingSuppressed) {
      return;
    }
    const tab = this.resolveEligibleTab(tabId, facts);
    if (tab === undefined) {
      return;
    }
    const controller = this.dependencies.runtimeLifecyclePort.resolveController(tabId);
    if (controller === undefined) {
      return;
    }
    const existing = state.task;
    if (existing !== undefined && existing.tabId === tabId && existing.controller === controller &&
      existing.url === tab.url && existing.pendingUrl === tab.pendingUrl) {
      if (visual) {
        // A queued read sees the latest paint. Only a real theme change during
        // readback needs one more sample after the current one releases its pixels.
        if (themeChanged) {
          existing.replaceOnMiss = true;
          if (state.timer < 0) {
            existing.themeChanged = true;
          }
        }
        return;
      }
      if ((state.timer >= 0 && existing.baseDelayMs <= baseDelayMs) ||
        (state.timer < 0 && baseDelayMs === DEFERRED_SCRIPT_PROBE_DELAY_MS)) {
        return;
      }
    }
    if (state.timer >= 0) {
      clearTimeout(state.timer);
    }
    const task: BrowserPageChromeThemeTask = {
      tabId: tabId,
      url: tab.url,
      pendingUrl: tab.pendingUrl,
      controller: controller,
      baseDelayMs: baseDelayMs,
      themeChanged: false,
      replaceOnMiss: visual && (themeChanged || this.pendingVisuals.has(tabId))
    };
    state.task = task;
    this.waitForQuiet(state, task);
  }

  private waitForQuiet(state: BrowserPageChromeThemeTaskState, task: BrowserPageChromeThemeTask): void {
    const scroll = this.dependencies.resolveWebScrollInteractionCoordinator();
    const visual = state === this.visualSampleState;
    const interval = visual ? MIN_VISUAL_SAMPLE_INTERVAL_MS : MIN_SCRIPT_PROBE_INTERVAL_MS;
    const remaining = interval - Math.max(0, Date.now() - state.lastRunAt);
    const delay = Math.ceil(Math.max(0, scroll.getQuietDelayMs(task.baseDelayMs), remaining));
    state.timer = setTimeout(() => {
      if (state.task !== task) {
        return;
      }
      state.timer = -1;
      if (!this.isCurrent(state, task)) {
        state.task = undefined;
        return;
      }
      if (this.dependencies.resolveWebScrollInteractionCoordinator().shouldDeferTask('page_chrome_theme_probe')) {
        this.waitForQuiet(state, task);
        return;
      }
      state.lastRunAt = Date.now();
      if (visual) {
        this.samplePageChromeVisualTopColor(task);
      } else {
        this.dispatchScriptProbe(task);
      }
    }, delay);
  }

  private dispatchScriptProbe(task: BrowserPageChromeThemeTask): void {
    const started = AiraLoadScrollJankProbe.beginUiTask('theme_script_probe_dispatch');
    void this.probe.runPageChromeThemeProbe(task.tabId, this.buildProbeDispatchHost(task)).finally(() => {
      if (this.scriptProbeState.task === task) {
        this.scriptProbeState.task = undefined;
      }
    });
    AiraLoadScrollJankProbe.endUiTask('theme_script_probe_dispatch', started);
  }

  private samplePageChromeVisualTopColor(task: BrowserPageChromeThemeTask): void {
    const started = AiraLoadScrollJankProbe.beginUiTask('visual_sample_dispatch');
    try {
      const context = this.host.resolveVisualSamplingContext();
      void this.dependencies.colorSampler.sample({
        uiContext: context.uiContext,
        componentSnapshotId: buildBrowserTabPreviewComponentSnapshotId(task.tabId),
        systemTopInsetPx: context.systemTopInsetPx,
        contentGapPx: context.contentGapPx,
        canRetry: (): boolean => !task.themeChanged && this.isCurrent(this.visualSampleState, task) &&
          !this.dependencies.resolveWebScrollInteractionCoordinator().shouldDeferTask('page_chrome_theme_probe')
      }).then((result: BrowserWebTopSafeAreaColorSampleResult) => {
        this.handleVisualSampleResult(task, result.color);
      }).catch((_error: Error) => {
        this.handleVisualSampleResult(task, '');
      });
    } catch (_error) {
      this.handleVisualSampleResult(task, '');
    } finally {
      AiraLoadScrollJankProbe.endUiTask('visual_sample_dispatch', started);
    }
  }

  private handleVisualSampleResult(task: BrowserPageChromeThemeTask, color: string): void {
    if (this.visualSampleState.task !== task) {
      return;
    }
    const started = AiraLoadScrollJankProbe.beginUiTask('visual_sample_result');
    try {
      const current = this.isCurrent(this.visualSampleState, task);
      this.visualSampleState.task = undefined;
      if (!current) {
        return;
      }
      if (task.themeChanged || this.dependencies.resolveWebScrollInteractionCoordinator()
        .shouldDeferTask('page_chrome_theme_probe')) {
        this.schedule(this.visualSampleState, task.tabId, VISUAL_SAMPLE_DELAY_MS, task.replaceOnMiss);
        return;
      }
      this.pendingVisuals.delete(task.tabId);
      // A failed ordinary refresh keeps a known good sample. After a real
      // theme/route change an old sample must no longer mask the new CSS.
      if (color.length > 0 || task.replaceOnMiss) {
        this.applyPageChromeVisualTopColor(task.tabId, color);
      }
    } finally {
      AiraLoadScrollJankProbe.endUiTask('visual_sample_result', started);
    }
  }

  private applyPageChromeTheme(tabId: string, snapshot: BrowserPageChromeThemeSnapshot): boolean {
    const probeStartedAt = AiraLoadScrollJankProbe.beginUiTask('apply_page_chrome_theme');
    const facts = this.host.readFacts();
    this.pendingProbes.delete(tabId);
    const nextState = this.dependencies.chromeRuntimeCoordinator.applyPageChromeTheme(
      facts.chromeRuntimeState,
      tabId,
      {
        themeColor: snapshot.themeColor,
        pageBackgroundColor: snapshot.pageBackgroundColor,
        prefersDarkScheme: snapshot.prefersDarkScheme,
        supportsDarkAppearance: snapshot.supportsDarkAppearance
      }
    );
    if (nextState === facts.chromeRuntimeState) {
      AiraLoadScrollJankProbe.endUiTask('apply_page_chrome_theme', probeStartedAt);
      return false;
    }
    const previous = facts.chromeRuntimeState.pageChromeThemes?.[tabId];
    const visual = previous?.visualTopColor ?? '';
    // First CSS evidence confirms a header already measured in this document.
    // A mismatch still needs a second look, but losing that read must not erase
    // the only reliable header. Later theme changes supersede the old pixels.
    const firstConfirmation = previous?.hasThemeProbe !== true && visual.length > 0;
    const matchingFirstProbe = firstConfirmation &&
      visual === snapshot.pageBackgroundColor && visual === snapshot.themeColor;
    this.host.publishChromeRuntimeState(nextState);
    if (tabId === facts.activeTabId) {
      this.host.syncBottomPanelStatusBarStyle();
      if (!matchingFirstProbe) {
        if (!firstConfirmation) {
          this.pendingVisuals.add(tabId);
        }
        this.schedule(this.visualSampleState, tabId, VISUAL_SAMPLE_DELAY_MS, !firstConfirmation);
      }
    }
    AiraLoadScrollJankProbe.endUiTask('apply_page_chrome_theme', probeStartedAt);
    return true;
  }

  private applyPageChromeVisualTopColor(tabId: string, color: string): boolean {
    const facts = this.host.readFacts();
    const nextState = this.dependencies.chromeRuntimeCoordinator.applyPageChromeVisualTopColor(
      facts.chromeRuntimeState,
      tabId,
      color
    );
    if (nextState === facts.chromeRuntimeState) {
      return false;
    }
    this.host.publishChromeRuntimeState(nextState);
    if (tabId === facts.activeTabId) {
      this.host.syncBottomPanelStatusBarStyle();
    }
    return true;
  }

  private buildProbeDispatchHost(task: BrowserPageChromeThemeTask): BrowserPageChromeThemeProbeDispatchHost {
    return {
      resolveTab: (tabId: string): BrowserTabState | undefined => {
        return this.scriptProbeState.task === task ? this.resolveEligibleTab(tabId, this.host.readFacts()) : undefined;
      },
      resolveController: (tabId: string) => this.dependencies.runtimeLifecyclePort.resolveController(tabId),
      applyPageChromeTheme: (tabId: string, snapshot: BrowserPageChromeThemeSnapshot): void => {
        this.applyPageChromeTheme(tabId, snapshot);
      }
    };
  }
}
