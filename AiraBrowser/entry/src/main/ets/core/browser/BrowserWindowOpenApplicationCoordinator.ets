import { webview } from '@kit.ArkWeb';
import { BrowserCreateTabOptions, BrowserTabState, TabManager } from '../tabs/TabManager';
import { WebRuntimeBridge } from '../web/WebRuntimeBridge';
import { BrowserPopupPermissionCoordinator } from './BrowserPopupPermissionCoordinator';
import { BrowserWindowOpenCoordinator } from './BrowserWindowOpenCoordinator';
import { BrowserNewWindowPlan } from './BrowserNewWindowCoordinator';
import { BrowserDeviceFormFactorInputService } from '../../services/browser/BrowserDeviceFormFactorInputService';

export interface BrowserWindowOpenApplicationHost {
  getWebRuntimeBridge: () => WebRuntimeBridge;
  findTabById: (tabId: string) => BrowserTabState | undefined;
  buildCreateOptions: (tabId: string) => BrowserCreateTabOptions;
  hasRecentAction: (now: number) => boolean;
  popupPermissions?: BrowserPopupPermissionCoordinator;
  shouldBlockAdPopup?: (tabId: string, targetUrl: string) => boolean;
  setHelperMessage: (message: string) => void;
  recordRuntimeEvent: (type: string, message: string, tabId: string) => void;
  showManualDownloadConfirmSheet: (tabId: string, url: string) => void;
  getTabs: () => BrowserTabState[];
  setTabs: (tabs: BrowserTabState[]) => void;
  getTabSequence: () => number;
  setTabSequence: (tabSequence: number) => void;
  getHomeUrl: () => string;
  getActiveTabId: () => string;
  setActiveTabId: (tabId: string) => void;
  captureOpenerPreviewBeforeManagedTabOpen: (
    openerTabId: string,
    targetTabId: string,
    source: 'window_open'
  ) => Promise<void>;
  retainWindowOpenOpener: (openerTabId: string, targetTabId: string) => void;
  switchToTab: (tabId: string) => Promise<void>;
  closeTab: (tabId: string) => Promise<void>;
  closeActiveTabBackToLastTabOrHome: (reason: string) => Promise<void>;
  syncTabPreviewCacheWithTabs: () => void;
  requestCloseTabsOverview: () => void;
  syncActiveTabToView: () => void;
  resolveManagedTabController: (tab: BrowserTabState) => webview.WebviewController | undefined;
  recordRecentCreate: (now: number) => void;
  persistTabs: () => void;
  syncPrivateModeLockForCurrentBoundary: () => void;
}

export class BrowserWindowOpenApplicationCoordinator {
  private readonly tabManager: TabManager;
  private readonly host: BrowserWindowOpenApplicationHost;
  private readonly deviceFormFactorInputService: BrowserDeviceFormFactorInputService;
  private windowOpenCoordinator: BrowserWindowOpenCoordinator;
  private latestManagedTabId: string = '';

  constructor(
    tabManager: TabManager,
    host: BrowserWindowOpenApplicationHost,
    windowOpenCoordinator: BrowserWindowOpenCoordinator = new BrowserWindowOpenCoordinator(),
    deviceFormFactorInputService: BrowserDeviceFormFactorInputService = new BrowserDeviceFormFactorInputService()
  ) {
    this.tabManager = tabManager;
    this.host = host;
    this.windowOpenCoordinator = windowOpenCoordinator;
    this.deviceFormFactorInputService = deviceFormFactorInputService;
  }

  takeStoredEventForPageController(tabId: string): OnWindowNewEvent | undefined {
    return this.windowOpenCoordinator.takeStoredEvent(tabId);
  }

  hasStoredEventForPageController(tabId: string): boolean {
    return this.windowOpenCoordinator.hasStoredEvent(tabId);
  }

  wasStoredEventClaimed(tabId: string): boolean {
    return this.windowOpenCoordinator.wasStoredEventClaimed(tabId);
  }

  rejectImmediateEvent(event: OnWindowNewEvent): boolean {
    return this.windowOpenCoordinator.rejectImmediateEvent(event);
  }

  async handle(tabId: string, event: OnWindowNewEvent): Promise<void> {
    const host = this.host;
    let rejected = false;
    try {
      const targetLabel = this.targetLabel(event.targetUrl);
      host.recordRuntimeEvent(
        'window_new_received',
        `target=${targetLabel} userTrigger=${event.isUserTrigger} isAlert=${event.isAlert}`,
        tabId
      );
      // This is an explicit ArkWeb window-open event. Evaluate the popup type before any
      // download presentation, child creation or controller handoff, using the existing owner
      // to reject the event. Ordinary navigation never enters this rule-only gate.
      if (host.shouldBlockAdPopup?.(tabId, event.targetUrl) === true) {
        host.recordRuntimeEvent('window_open_adblock_blocked', `target=${targetLabel}`, tabId);
        this.windowOpenCoordinator.rejectImmediateEvent(event);
        return;
      }
      const now = Date.now();
      const deviceFormFactorInput = this.deviceFormFactorInputService.resolveWindowOpenInputSync();
      const popupRule = host.popupPermissions?.ruleForRequest(tabId, event.targetUrl, now) ?? 'ask';
      const plan = this.windowOpenCoordinator.buildPlan({
        popupRule: popupRule,
        openerTab: host.findTabById(tabId),
        targetUrl: event.targetUrl,
        isAlert: event.isAlert,
        isUserTrigger: event.isUserTrigger,
        hasRecentAction: host.getActiveTabId() === tabId && host.hasRecentAction(now),
        createOptions: host.buildCreateOptions(tabId),
        deviceFormFactorInput: deviceFormFactorInput
      }, host.getWebRuntimeBridge());
      host.recordRuntimeEvent(
        'window_open_policy',
        `type=${plan.type} target=${targetLabel} userTrigger=${event.isUserTrigger} ` +
          `form=${plan.deviceFormFactor} ui=${plan.deviceUiMode} surface=${plan.windowOpenSurface} ` +
          plan.deviceFormFactorSummary,
        tabId
      );
      if (plan.type === 'blocked_popup') {
        this.windowOpenCoordinator.rejectImmediateEvent(event);
        rejected = true;
        host.recordRuntimeEvent(plan.runtimeEventType, plan.helperMessage, tabId);
        host.setHelperMessage(plan.helperMessage);
        if (popupRule === 'ask') {
          host.popupPermissions?.didBlock(tabId, event.targetUrl);
        }
        return;
      }
      await this.applyPlan(tabId, event, plan, host);
    } catch (error) {
      host.recordRuntimeEvent('window_open_handler_failed', `新窗口处理异常 ${JSON.stringify(error)}`, tabId);
      if (!rejected) {
        this.windowOpenCoordinator.rejectImmediateEvent(event);
      }
    }
  }

  // Keep preview tickets, inline PDF data and URL credentials out of popup diagnostics.
  private targetLabel(url: string): string {
    const match = /^(https?:\/\/)([^/\\?#\s]+)/i.exec(url);
    if (match !== null) {
      return match[1] + match[2].substring(match[2].lastIndexOf('@') + 1);
    }
    return /^([a-z][a-z0-9+.-]*:)/i.exec(url)?.[1] ?? 'blank';
  }

  handleChildExit(tabId: string): void {
    const host = this.host;
    const tab = host.findTabById(tabId);
    if (tab === undefined) {
      return;
    }
    host.recordRuntimeEvent('window_open_child_exit', `tab=${tabId}`, tabId);
    if (tabId === host.getActiveTabId() && tab.openedByNewWindow && tab.openerTabId.length > 0) {
      void host.closeActiveTabBackToLastTabOrHome('window_open_child_exit');
      return;
    }
    void host.closeTab(tabId);
  }

  handleChildActivate(tabId: string): void {
    const host = this.host;
    if (host.findTabById(tabId) === undefined) {
      return;
    }
    host.recordRuntimeEvent('window_open_child_activate', `tab=${tabId}`, tabId);
    void host.switchToTab(tabId);
  }

  handleActiveChildTerminalBack(reason: string): boolean {
    const host = this.host;
    const activeTabId = host.getActiveTabId();
    const tab = host.findTabById(activeTabId);
    if (tab === undefined || !tab.openedByNewWindow || tab.openerTabId.length <= 0) {
      return false;
    }
    host.recordRuntimeEvent(
      'window_open_child_terminal_back',
      `tab=${activeTabId} opener=${tab.openerTabId} reason=${reason}`,
      activeTabId
    );
    void host.closeActiveTabBackToLastTabOrHome(`window_open_child_terminal_back:${reason}`);
    return true;
  }

  private async applyPlan(
    openerTabId: string,
    event: OnWindowNewEvent,
    plan: BrowserNewWindowPlan,
    host: BrowserWindowOpenApplicationHost
  ): Promise<void> {
    host.recordRuntimeEvent(plan.runtimeEventType, plan.runtimeEventMessage, openerTabId);
    if (plan.type === 'ignore') {
      host.setHelperMessage(plan.helperMessage);
      this.windowOpenCoordinator.rejectImmediateEvent(event);
      return;
    }
    if (plan.type === 'download') {
      host.setHelperMessage(plan.helperMessage);
      host.showManualDownloadConfirmSheet(openerTabId, plan.targetUrl);
      this.windowOpenCoordinator.rejectImmediateEvent(event);
      return;
    }
    host.setHelperMessage(plan.helperMessage);
    await this.openManagedTab(openerTabId, event, plan, host);
  }

  private async openManagedTab(
    openerTabId: string,
    event: OnWindowNewEvent,
    plan: BrowserNewWindowPlan,
    host: BrowserWindowOpenApplicationHost
  ): Promise<void> {
    let claimed = false;
    try {
      if (host.findTabById(openerTabId) === undefined) {
        this.windowOpenCoordinator.rejectImmediateEvent(event);
        return;
      }
      const activeTabId = host.getActiveTabId();
      const targetLabel = this.targetLabel(plan.targetUrl);
      const openPlan = this.windowOpenCoordinator.openManagedTab({
        tabManager: this.tabManager,
        tabs: host.getTabs(),
        tabSequence: host.getTabSequence(),
        openerTabId: openerTabId,
        event: event,
        plan: plan,
        homeUrl: host.getHomeUrl()
      });
      const transition = openPlan.transition;
      const targetTabId = openPlan.targetTabId;
      host.recordRuntimeEvent(
        'target_tab_created',
        `targetTab=${targetTabId} opener=${openerTabId} target=${targetLabel}`,
        targetTabId
      );

      if (openPlan.eventDisposition === 'failed') {
        host.recordRuntimeEvent(
          'window_open_event_completion_failed',
          `targetTab=${openPlan.eventTargetTabId} target=${targetLabel} plan=${plan.type}`,
          openerTabId
        );
        this.windowOpenCoordinator.rejectImmediateEvent(event);
        return;
      }
      host.recordRuntimeEvent(
        'window_new_event_stored',
        `targetTab=${targetTabId} target=${targetLabel} plan=${plan.type}`,
        targetTabId
      );
      // Reserve the id before ArkWeb can deliver another window.open in the same millisecond.
      host.setTabSequence(transition.tabSequence);
      // ArkWeb on PC opens a chromeless page window if this callback returns before
      // setWebController. Claim the child controller before the preview await.
      const preparedTab = this.findTransitionTab(transition.tabs, targetTabId);
      const controller = preparedTab === undefined ? undefined : host.resolveManagedTabController(preparedTab);
      if (preparedTab === undefined || controller === undefined ||
        !this.windowOpenCoordinator.claimStoredEvent(targetTabId, controller)) {
        host.recordRuntimeEvent(
          'window_open_controller_claim_failed',
          `targetTab=${targetTabId} target=${targetLabel} plan=${plan.type}`,
          targetTabId
        );
        this.windowOpenCoordinator.rejectStoredEvent(targetTabId, 'controller_claim_failed');
        return;
      }
      claimed = true;
      host.recordRuntimeEvent(
        'window_open_controller_claimed',
        `targetTab=${targetTabId} target=${targetLabel} plan=${plan.type}`,
        targetTabId
      );
      // Publish only the child. The opener stays active and mounted until its preview is saved.
      this.latestManagedTabId = targetTabId;
      host.setTabs(this.tabManager.insertCreatedTab(host.getTabs(), preparedTab, openerTabId));
      host.syncTabPreviewCacheWithTabs();
      try {
        const previewPromise = host.captureOpenerPreviewBeforeManagedTabOpen(openerTabId, targetTabId, 'window_open');
        await previewPromise;
      } catch (_error) {
        // The preview is optional. ArkWeb already owns the child controller.
        host.recordRuntimeEvent('window_open_preview_failed', `targetTab=${targetTabId}`, openerTabId);
      }
      if (host.findTabById(targetTabId) === undefined) {
        // The tab was closed during capture. The handler has already been answered.
        this.windowOpenCoordinator.takeStoredEvent(targetTabId);
        return;
      }
      // A later open or a user switch takes priority. Never restore a pre-preview tab list.
      if (this.latestManagedTabId !== targetTabId || host.getActiveTabId() !== activeTabId ||
        host.findTabById(openerTabId) === undefined) {
        host.persistTabs();
        return;
      }
      host.retainWindowOpenOpener(openerTabId, targetTabId);
      host.setTabs(this.tabManager.switchToTab(host.getTabs(), activeTabId, targetTabId).tabs);
      host.setActiveTabId(targetTabId);
      host.requestCloseTabsOverview();

      host.syncActiveTabToView();
      host.recordRuntimeEvent(
        'normal_runtime_controller_created_or_resolved',
        `targetTab=${targetTabId} source=sync_active_tab_to_view`,
        targetTabId
      );
      host.recordRecentCreate(Date.now());
      host.persistTabs();
      host.setHelperMessage(transition.helperMessage);
      host.recordRuntimeEvent('window_open_managed_tab_created',
        `target=${targetLabel} opener=${openerTabId}`, targetTabId);
      host.recordRuntimeEvent(
        'window_open_controller_handoff_pending',
        `targetTab=${targetTabId} reason=managed_${plan.type} target=${targetLabel}`,
        openerTabId
      );
      host.syncPrivateModeLockForCurrentBoundary();
    } catch (error) {
      host.recordRuntimeEvent('window_open_managed_tab_failed',
        `新窗口 managed tab 创建失败 ${JSON.stringify(error)}`, openerTabId);
      if (!claimed) {
        this.windowOpenCoordinator.rejectImmediateEvent(event);
      }
    }
  }

  private findTransitionTab(tabs: BrowserTabState[], tabId: string): BrowserTabState | undefined {
    for (let index = 0; index < tabs.length; index += 1) {
      if (tabs[index].id === tabId) {
        return tabs[index];
      }
    }
    return undefined;
  }
}
