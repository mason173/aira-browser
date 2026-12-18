import { webview } from '@kit.ArkWeb';
import { MediaEvidenceGraph } from '../../../services/media/MediaEvidenceGraph';
import {
  MediaEvidenceGenerationCloseReason,
  MediaEvidenceGenerationIngress,
  MediaEvidenceProducerKind,
  MediaPlaybackObservationEvent,
  MediaPlaybackTargetObservation,
  MediaEvidenceSemanticObservation,
  MediaWebLiveReachabilityObservation,
  MediaEvidenceScope,
  MediaSessionEvidenceProjection
} from '../../../features/mediaDiscovery/MediaEvidenceGraphModels';
import { MediaArkWebMediaInfoEvidenceAdapter } from '../../../services/media/MediaArkWebMediaInfoEvidenceAdapter';
import {
  MediaPageBehaviorEvidenceAdaptResult,
  MediaPageBehaviorEvidenceAdapter
} from '../../../services/media/MediaPageBehaviorEvidenceAdapter';

export interface BrowserMediaEvidenceCapture {
  readonly tabId: string;
  readonly ingress: MediaEvidenceGenerationIngress;
  readonly scope: MediaEvidenceScope;
  readonly capturedAt: number;
}

export interface BrowserMediaSemanticRouteAdvanceInput {
  capture: BrowserMediaEvidenceCapture;
  pageUrl: string;
  pageTitle: string;
  transitionKey: string;
  observedAt: number;
}

export type BrowserActivePlaybackCastMediaReason =
  'ready' |
  'missing_target' |
  'missing_locator' |
  'missing_resource' |
  'ambiguous_resource' |
  'web_context_required' |
  'unsupported_resource';

export interface BrowserActivePlaybackCastMediaResolution {
  reason: BrowserActivePlaybackCastMediaReason;
  mediaUri?: string;
  mediaFormat: string;
  requestHeaderCount: number;
}

/** One document and route identity for resource snapshots and playback events.
 * This owner has no controller, scan, network or player command capability. */
export class BrowserMediaEvidenceCoordinator {
  private mediaEvidenceGraph: MediaEvidenceGraph = new MediaEvidenceGraph();
  private mediaEvidenceIngressByTab: Map<string, MediaEvidenceGenerationIngress> = new Map();
  private readonly blockedDocuments: Set<string> = new Set();
  private arkWebMediaInfoEvidenceAdapter: MediaArkWebMediaInfoEvidenceAdapter =
    new MediaArkWebMediaInfoEvidenceAdapter();
  private pageBehaviorEvidenceAdapter: MediaPageBehaviorEvidenceAdapter = new MediaPageBehaviorEvidenceAdapter();

  private onRouteAdvanced?: (tabId: string) => void;

  bindRouteInvalidation(listener: (tabId: string) => void): void {
    this.onRouteAdvanced = listener;
  }

  isCurrent(capture: BrowserMediaEvidenceCapture): boolean {
    if (this.mediaEvidenceIngressByTab.get(capture.tabId) !== capture.ingress) {
      return false;
    }
    const scope = capture.ingress.currentScope();
    return scope.tabId === capture.scope.tabId && scope.generationId === capture.scope.generationId &&
      scope.routeEpochId === capture.scope.routeEpochId;
  }

  clearTabForNavigation(tabId: string): void {
    this.closeMediaEvidenceGeneration(tabId, 'superseded_navigation');
  }

  // Keep only the admission decision. A redirect can reach the renderer before
  // the tab URL changes, so both media consumers must respect the same decision.
  setDocumentBlocked(tabId: string, blocked: boolean): void {
    if (!blocked) {
      this.blockedDocuments.delete(tabId);
      return;
    }
    this.blockedDocuments.add(tabId);
    this.clearTabForNavigation(tabId);
    this.onRouteAdvanced?.(tabId);
  }

  isDocumentBlocked(tabId: string): boolean {
    return this.blockedDocuments.has(tabId);
  }

  clearTab(tabId: string): void {
    this.blockedDocuments.delete(tabId);
    this.closeMediaEvidenceGeneration(tabId, 'tab_closed');
    this.mediaEvidenceGraph.closeTab(tabId);
  }

  captureSemanticEvidence(tabId: string): BrowserMediaEvidenceCapture | undefined {
    const normalizedTabId = tabId.trim();
    if (normalizedTabId.length <= 0 || this.isDocumentBlocked(normalizedTabId)) {
      return undefined;
    }
    return this.captureMediaEvidence(normalizedTabId);
  }

  advanceSemanticEvidenceRoute(
    input: BrowserMediaSemanticRouteAdvanceInput
  ): BrowserMediaEvidenceCapture | undefined {
    if (this.mediaEvidenceIngressByTab.get(input.capture.tabId) !== input.capture.ingress) {
      return undefined;
    }
    const nextScope = input.capture.ingress.advanceRouteEpoch({
      currentScope: input.capture.scope,
      routeTransitionKey: input.transitionKey,
      pageUrl: input.pageUrl,
      pageTitle: input.pageTitle,
      observedAt: input.observedAt
    });
    if (nextScope.routeEpochId === input.capture.scope.routeEpochId) {
      return undefined;
    }
    this.onRouteAdvanced?.(input.capture.tabId);
    const capture: BrowserMediaEvidenceCapture = {
      tabId: input.capture.tabId,
      ingress: input.capture.ingress,
      scope: nextScope,
      capturedAt: input.observedAt > 0 ? input.observedAt : Date.now()
    };
    return capture;
  }

  observePageBehaviorEvidence(capture: BrowserMediaEvidenceCapture, payloadJson: string): boolean {
    const result: MediaPageBehaviorEvidenceAdaptResult = this.pageBehaviorEvidenceAdapter.adapt(
      payloadJson,
      Date.now()
    );
    if (result.observedAt < capture.capturedAt) {
      return false;
    }
    return this.ingestSemanticEvidence(capture, 'playback_event', result.observedAt, result.observations);
  }

  observeArkWebMediaInfoEvidence(capture: BrowserMediaEvidenceCapture, mediaInfo: webview.MediaInfo): boolean {
    return this.ingestSemanticEvidence(
      capture,
      'arkweb_media_info',
      Date.now(),
      this.arkWebMediaInfoEvidenceAdapter.adapt(mediaInfo)
    );
  }

  observeFrameRuntimeEvidence(
    capture: BrowserMediaEvidenceCapture,
    observedAt: number,
    observations: MediaEvidenceSemanticObservation[]
  ): boolean {
    if (observedAt < capture.capturedAt) {
      return false;
    }
    return this.ingestSemanticEvidence(capture, 'dom_runtime', observedAt, observations);
  }

  observeWebLiveReachabilityEvidence(
    capture: BrowserMediaEvidenceCapture,
    targetKey: string,
    state: 'reachable' | 'unreachable',
    observedAt: number,
    expiresAt: number
  ): boolean {
    if (observedAt < capture.capturedAt) {
      return false;
    }
    const observation: MediaWebLiveReachabilityObservation = {
      kind: 'web_live_reachability',
      targetKey: targetKey,
      state: state,
      expiresAt: expiresAt,
      commandProtocolVersion: 1,
      restoreProtocolVersion: 1,
      quality: 'direct'
    };
    return this.ingestSemanticEvidence(
      capture,
      'web_live_reachability',
      observedAt,
      [observation]
    );
  }

  observeWebLivePlaybackEvidence(
    capture: BrowserMediaEvidenceCapture,
    targetKey: string,
    event: MediaPlaybackObservationEvent,
    observedAt: number,
    currentTimeSeconds: number,
    durationSeconds: number
  ): boolean {
    if (observedAt < capture.capturedAt) {
      return false;
    }
    const observation: MediaPlaybackTargetObservation = {
      kind: 'playback_target',
      targetKey: targetKey,
      targetIdentityQuality: 'stable',
      event: event,
      sourceLocators: [],
      currentTimeSeconds: this.nonNegativeFinite(currentTimeSeconds),
      durationSeconds: this.nonNegativeFinite(durationSeconds),
      quality: 'direct'
    };
    return this.ingestSemanticEvidence(
      capture,
      'playback_event',
      observedAt,
      [observation]
    );
  }

  projectSessionEvidence(tabId: string, now: number): MediaSessionEvidenceProjection | undefined {
    if (tabId.trim().length <= 0) {
      return undefined;
    }
    const ingress = this.mediaEvidenceIngressByTab.get(tabId);
    if (ingress === undefined) {
      return undefined;
    }
    return ingress.compatibilityReader().projectSessionEvidence(now);
  }

  private ingestSemanticEvidence(
    evidenceCapture: BrowserMediaEvidenceCapture,
    producer: MediaEvidenceProducerKind,
    observedAt: number,
    observations: MediaEvidenceSemanticObservation[]
  ): boolean {
    if (evidenceCapture.tabId.length <= 0 || observations.length <= 0 ||
      this.mediaEvidenceIngressByTab.get(evidenceCapture.tabId) !== evidenceCapture.ingress) {
      return false;
    }
    const receipt = evidenceCapture.ingress.observe({
      scope: evidenceCapture.scope,
      producer: producer,
      observedAt: observedAt,
      signals: [],
      observations: observations
    });
    return receipt.disposition === 'committed' && receipt.changes.sessionEvidence &&
      this.mediaEvidenceIngressByTab.get(evidenceCapture.tabId) === evidenceCapture.ingress;
  }

  private nonNegativeFinite(value: number): number {
    return Number.isFinite(value) ? Math.max(0, value) : 0;
  }

  private ensureMediaEvidenceIngress(tabId: string): MediaEvidenceGenerationIngress {
    const existing = this.mediaEvidenceIngressByTab.get(tabId);
    if (existing !== undefined) {
      return existing;
    }
    const now = Date.now();
    const ingress = this.mediaEvidenceGraph.beginGeneration({
      tabId: tabId,
      navigationKey: 'lazy:' + tabId + ':' + now.toString(),
      pageUrl: '',
      pageTitle: '',
      privacyMode: 'regular',
      startedAt: now
    });
    this.mediaEvidenceIngressByTab.set(tabId, ingress);
    return ingress;
  }

  captureMediaEvidence(tabId: string): BrowserMediaEvidenceCapture {
    const ingress = this.ensureMediaEvidenceIngress(tabId);
    const capture: BrowserMediaEvidenceCapture = {
      tabId: tabId,
      ingress: ingress,
      scope: ingress.currentScope(),
      capturedAt: Date.now()
    };
    return capture;
  }

  private closeMediaEvidenceGeneration(
    tabId: string,
    reason: MediaEvidenceGenerationCloseReason
  ): void {
    const ingress = this.mediaEvidenceIngressByTab.get(tabId);
    if (ingress !== undefined) {
      ingress.close({
        reason: reason,
        closedAt: Date.now()
      });
      this.mediaEvidenceIngressByTab.delete(tabId);
    }
  }
}
