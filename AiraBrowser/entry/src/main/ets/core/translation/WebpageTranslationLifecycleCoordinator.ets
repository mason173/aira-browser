import { webview } from '@kit.ArkWeb';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { WebpageTranslationRuntimeBridge } from '../../services/web/WebpageTranslationRuntimeBridge';

const WEBPAGE_TRANSLATION_DYNAMIC_POLL_INTERVAL_MS: number = 1400;
const WEBPAGE_TRANSLATION_LIFECYCLE_LOG_DOMAIN: number = 0x0000;
const WEBPAGE_TRANSLATION_LIFECYCLE_LOG_TAG: string = 'QFWebTranslateLife';

export interface WebpageTranslationRuntimeSignalChange {
  routeChanged: boolean;
  pageChanged: boolean;
}

export type WebpageTranslationLifecycleEvent =
  'page_begin' |
  'page_end' |
  'first_contentful_paint' |
  'first_meaningful_paint' |
  'refresh_or_history' |
  'spa_route_changed' |
  'tab_activated' |
  'tab_deactivated' |
  'runtime_detached' |
  'tab_destroyed';

export interface WebpageTranslationLifecycleSnapshot {
  event: WebpageTranslationLifecycleEvent;
  url: string;
  dynamicTrackingPaused: boolean;
  pollingActive: boolean;
  pageSignalVersion: string;
  routeSignalVersion: string;
  at: number;
}

export class WebpageTranslationLifecycleCoordinator {
  private dynamicPollingTimer: number = 0;
  private pageSignalVersion: string = '0';
  private routeSignalVersion: string = '0';
  private dynamicTrackingPaused: boolean = false;
  private pollingEpoch: number = 0;
  private trackingController?: WeakRef<webview.WebviewController>;
  private trackingBridge?: WebpageTranslationRuntimeBridge;
  private currentUrl: string = '';

  pauseDynamicTranslation(): void {
    this.dynamicTrackingPaused = true;
    this.stopDynamicTranslationPolling();
  }

  resumeDynamicTranslation(): void {
    this.dynamicTrackingPaused = false;
  }

  isDynamicTrackingPaused(): boolean {
    return this.dynamicTrackingPaused;
  }

  stopDynamicTranslationPolling(): void {
    if (this.dynamicPollingTimer !== 0) {
      clearInterval(this.dynamicPollingTimer);
      this.dynamicPollingTimer = 0;
    }
    this.pollingEpoch++;
    const controller = this.trackingController?.deref();
    const bridge = this.trackingBridge;
    this.trackingController = undefined;
    this.trackingBridge = undefined;
    if (controller !== undefined && bridge !== undefined) {
      // Dispatch before a replacement observer can start. A detached document may already be gone.
      void bridge.stopDynamicTracking(controller).catch(() => {});
    }
  }

  handlePageBegin(url: string): WebpageTranslationLifecycleSnapshot {
    this.stopDynamicTranslationPolling();
    this.resetSignalVersions();
    return this.recordLifecycleEvent('page_begin', url);
  }

  handlePageEnd(url: string): WebpageTranslationLifecycleSnapshot {
    return this.recordLifecycleEvent('page_end', url);
  }

  handleFirstContentfulPaint(url: string): WebpageTranslationLifecycleSnapshot {
    return this.recordLifecycleEvent('first_contentful_paint', url);
  }

  handleFirstMeaningfulPaint(url: string): WebpageTranslationLifecycleSnapshot {
    return this.recordLifecycleEvent('first_meaningful_paint', url);
  }

  handleRefreshOrBackForward(url: string): WebpageTranslationLifecycleSnapshot {
    this.stopDynamicTranslationPolling();
    this.resetSignalVersions();
    return this.recordLifecycleEvent('refresh_or_history', url);
  }

  handleSpaRouteChanged(url: string): WebpageTranslationLifecycleSnapshot {
    this.stopDynamicTranslationPolling();
    this.resetSignalVersions();
    return this.recordLifecycleEvent('spa_route_changed', url);
  }

  handleTabActivated(url: string): WebpageTranslationLifecycleSnapshot {
    this.resetSignalVersions();
    return this.recordLifecycleEvent('tab_activated', url);
  }

  handleTabDeactivated(): WebpageTranslationLifecycleSnapshot {
    this.stopDynamicTranslationPolling();
    this.resetSignalVersions();
    return this.recordLifecycleEvent('tab_deactivated', this.currentUrl);
  }

  handleRuntimeDetached(): WebpageTranslationLifecycleSnapshot {
    this.stopDynamicTranslationPolling();
    this.resetSignalVersions();
    return this.recordLifecycleEvent('runtime_detached', this.currentUrl);
  }

  handleTabDestroyed(): WebpageTranslationLifecycleSnapshot {
    this.stopDynamicTranslationPolling();
    this.resetSignalVersions();
    return this.recordLifecycleEvent('tab_destroyed', this.currentUrl);
  }

  async startDynamicTranslationPolling(
    controller: webview.WebviewController,
    runtimeBridge: WebpageTranslationRuntimeBridge,
    onPoll: () => Promise<void>
  ): Promise<void> {
    this.stopDynamicTranslationPolling();
    if (this.dynamicTrackingPaused) {
      return;
    }
    const epoch = this.pollingEpoch;
    this.trackingController = new WeakRef(controller);
    this.trackingBridge = runtimeBridge;
    try {
      const signals = await runtimeBridge.startDynamicTracking(controller);
      if (this.pollingEpoch !== epoch) {
        return;
      }
      if (signals === undefined) {
        this.stopDynamicTranslationPolling();
        return;
      }
      this.pageSignalVersion = signals.page;
      this.routeSignalVersion = signals.route;
    } catch (_error) {
      if (this.pollingEpoch === epoch) {
        this.stopDynamicTranslationPolling();
      }
      return;
    }
    // Keep the in-flight flag local to this interval. A late completion must not unblock a newer poll.
    let inFlight = false;
    this.dynamicPollingTimer = setInterval(() => {
      if (this.pollingEpoch !== epoch || inFlight) {
        return;
      }
      inFlight = true;
      void this.runDynamicPoll(onPoll).then(() => {
        inFlight = false;
      });
    }, WEBPAGE_TRANSLATION_DYNAMIC_POLL_INTERVAL_MS);
  }

  async readSignalChange(
    controller: webview.WebviewController,
    runtimeBridge: WebpageTranslationRuntimeBridge
  ): Promise<WebpageTranslationRuntimeSignalChange> {
    const epoch = this.pollingEpoch;
    const signals = await runtimeBridge.getSignalVersions(controller);
    if (this.pollingEpoch !== epoch) {
      return { routeChanged: false, pageChanged: false };
    }
    if (signals === undefined) {
      this.stopDynamicTranslationPolling();
      return { routeChanged: false, pageChanged: false };
    }
    const routeChanged = signals.route !== this.routeSignalVersion;
    const pageChanged = routeChanged || signals.page !== this.pageSignalVersion;
    this.routeSignalVersion = signals.route;
    this.pageSignalVersion = signals.page;
    return { routeChanged: routeChanged, pageChanged: pageChanged };
  }

  private async runDynamicPoll(onPoll: () => Promise<void>): Promise<void> {
    try {
      await onPoll();
    } catch (_error) {
      // A single failed read must not permanently stall the observer.
    }
  }

  private resetSignalVersions(): void {
    this.pageSignalVersion = '0';
    this.routeSignalVersion = '0';
  }

  private recordLifecycleEvent(
    event: WebpageTranslationLifecycleEvent,
    url: string
  ): WebpageTranslationLifecycleSnapshot {
    this.currentUrl = url;
    const snapshot: WebpageTranslationLifecycleSnapshot = {
      event: event,
      url: url,
      dynamicTrackingPaused: this.dynamicTrackingPaused,
      pollingActive: this.dynamicPollingTimer !== 0,
      pageSignalVersion: this.pageSignalVersion,
      routeSignalVersion: this.routeSignalVersion,
      at: Date.now()
    };
    hilog.info(
      WEBPAGE_TRANSLATION_LIFECYCLE_LOG_DOMAIN,
      WEBPAGE_TRANSLATION_LIFECYCLE_LOG_TAG,
      'lifecycle event=%{public}s url=%{public}s paused=%{public}s polling=%{public}s pageSignal=%{public}s routeSignal=%{public}s',
      snapshot.event,
      snapshot.url,
      snapshot.dynamicTrackingPaused ? 'true' : 'false',
      snapshot.pollingActive ? 'true' : 'false',
      snapshot.pageSignalVersion,
      snapshot.routeSignalVersion
    );
    return snapshot;
  }
}
