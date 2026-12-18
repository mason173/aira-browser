import { webview } from '@kit.ArkWeb';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { AIRA_MEDIA_DISCOVERY_ENABLED } from '../../../common/config/BuildVariantFlags';
import {
  BrowserMediaProbeBridge
} from './BrowserMediaProbeBridge';
import {
  MediaProbePolicyService,
  MediaProbeUserIntent
} from '../../../services/media/MediaProbePolicyService';
import {
  BrowserActivePlaybackCastMediaReason,
  BrowserActivePlaybackCastMediaResolution,
  BrowserMediaEvidenceCapture,
  BrowserMediaEvidenceCoordinator
} from './BrowserMediaEvidenceCoordinator';
import {
  MediaEvidenceScope,
  MediaCompatibilitySelectorEvidenceObservation,
  MediaSessionPlaybackTargetEvidence,
  MediaSessionEvidenceProjection
} from '../../../features/mediaDiscovery/MediaEvidenceGraphModels';
import { MediaDiscoveryTabSnapshot } from '../../../services/media/MediaDiscoveryStore';
import {
  BrowserMediaDiscoveryHost,
  BrowserMediaDiscoveryInterceptInput,
  BrowserMediaDiscoveryPageInput,
  BrowserMediaDiscoverySurfaceInput
} from './BrowserMediaDiscoveryModels';
import {
  BrowserMediaDiscoveryDownloadActionCandidateResolution,
  BrowserMediaDiscoveryHlsManifestTargetResolution,
  BrowserMediaDiscoverySurfaceBuildInput,
  BrowserMediaDiscoverySurfaceCoordinator
} from './BrowserMediaDiscoverySurfaceCoordinator';
import { BrowserMediaDiscoverySurfaceState } from './BrowserMediaDiscoveryModels';
import { MediaSignal } from '../../../features/mediaDiscovery/MediaSignalModels';
import { MediaHlsManifestTarget } from '../../../features/mediaDiscovery/MediaHlsProjectionModels';
import { MediaDownloadCandidate } from '../../../features/mediaDiscovery/MediaDownloadProjectionModels';
import { MediaCandidateValidationResult } from '../../../features/mediaDiscovery/MediaCandidateValidationModels';
import {
  MediaActionHint,
  MediaCandidate
} from '../../../features/mediaDiscovery/MediaCandidateModels';
import { ManualDownloadRequestInput } from '../../../services/download/DownloadRuntimeService';
import { AiraHttpRequestCancelledError, sharedAiraHttpRequestGate } from '../../../services/network/AiraHttpRequestGate';
import { MediaCandidateValidationService } from '../../../services/media/MediaCandidateValidationService';
import { MediaEvidenceLocatorIdentityService } from '../../../services/media/MediaEvidenceLocatorIdentityService';
import { BrowserRuntimeLifecyclePort } from '../../../services/web/BrowserRuntimeLifecyclePort';
import {
  MediaCastRequestContextPolicy
} from '../../../services/media/MediaCastRequestContextPolicy';
import {
  sharedVideoCompatibilityProfileCatalog,
  VideoCompatibilityHeuristicSource,
  VideoCompatibilityProfileCatalog
} from '../../../services/media/VideoCompatibilityProfileCatalog';
import {
  VideoCompatibilityProfileAcquisitionLease,
  VideoCompatibilityAcquisitionReport,
  VideoCompatibilityReplacedGenericDeepProbeStrategyId
} from '../../../services/media/VideoCompatibilityProfileAcquisitionRecipeService';
import { resolveAppResourceText } from '../../resources/AppResourceText';

const MEDIA_DISCOVERY_LOG_DOMAIN: number = 0xA1A0;
const MEDIA_DISCOVERY_LOG_TAG: string = 'MediaDiscovery';
const MEDIA_DISCOVERY_SURFACE_REFRESH_COALESCE_MS: number = 48;

interface BrowserMediaDiscoveryProjectionSummary {
  mediaCandidateCount: number;
  projectedVideoCount: number;
  projectedResourceCount: number;
}

interface BrowserMediaResourceDomScanState {
  inProgress: boolean;
  tabId: string;
  pageUrl: string;
  documentAllowed: boolean;
  deep: boolean;
}

export interface BrowserMediaDiscoveryHlsManifestTargetResolveResult {
  state: BrowserMediaDiscoverySurfaceState;
  target?: MediaHlsManifestTarget;
  candidateSummary: string;
}

export interface BrowserMediaDiscoveryDownloadCandidateResolveResult {
  state: BrowserMediaDiscoverySurfaceState;
  candidate?: MediaDownloadCandidate;
  candidateSummary: string;
}

export type BrowserMediaResourceActionResolutionKind =
  | 'none'
  | 'parse_manifest'
  | 'download'
  | 'copy';

export interface BrowserMediaResourceActionResolution {
  kind: BrowserMediaResourceActionResolutionKind;
  state?: BrowserMediaDiscoverySurfaceState;
  hlsTarget?: MediaHlsManifestTarget;
  downloadRequest?: ManualDownloadRequestInput;
  copyUrl?: string;
  candidateSummary: string;
}

export type BrowserActivePlaybackDownloadReason =
  | 'ready'
  | 'missing_target'
  | 'missing_locator'
  | 'missing_resource'
  | 'ambiguous_resource'
  | 'unsupported_resource';

export interface BrowserActivePlaybackDownloadResolution {
  reason: BrowserActivePlaybackDownloadReason;
  state?: BrowserMediaDiscoverySurfaceState;
  downloadRequest?: ManualDownloadRequestInput;
  message: string;
}

export class BrowserMediaDiscoveryCoordinator {
  private readonly evidence: BrowserMediaEvidenceCoordinator;
  private mediaProbeBridge: BrowserMediaProbeBridge;
  private probePolicy: MediaProbePolicyService = new MediaProbePolicyService();
  private surfaceCoordinator: BrowserMediaDiscoverySurfaceCoordinator = new BrowserMediaDiscoverySurfaceCoordinator();
  private validationService: MediaCandidateValidationService = new MediaCandidateValidationService();
  private validationJobsByTab: Map<string, Set<string>> = new Map();
  private visibleValidationTabId?: string;
  private surfaceRefreshTimerByTab: Map<string, number> = new Map();
  private publishedSurfaceTabId: string = '';
  private publishedSurfaceSignature: string = '';
  private locatorIdentityService: MediaEvidenceLocatorIdentityService = new MediaEvidenceLocatorIdentityService();
  private castRequestContextPolicy: MediaCastRequestContextPolicy = new MediaCastRequestContextPolicy();
  private readonly videoCompatibilityProfileCatalog: VideoCompatibilityProfileCatalog;
  private runtimeLifecyclePort: BrowserRuntimeLifecyclePort;
  private resourceDomScanState?: BrowserMediaResourceDomScanState;

  constructor(
    mediaProbeBridge: BrowserMediaProbeBridge,
    runtimeLifecyclePort: BrowserRuntimeLifecyclePort,
    evidence: BrowserMediaEvidenceCoordinator,
    videoCompatibilityProfileCatalog: VideoCompatibilityProfileCatalog = sharedVideoCompatibilityProfileCatalog
  ) {
    this.evidence = evidence;
    this.evidence.bindRouteInvalidation((tabId: string): void => this.clearResourceWork(tabId));
    this.mediaProbeBridge = mediaProbeBridge;
    this.runtimeLifecyclePort = runtimeLifecyclePort;
    this.videoCompatibilityProfileCatalog = videoCompatibilityProfileCatalog;
  }

  clearTabForNavigation(tabId: string): void {
    this.clearResourceWork(tabId);
    this.evidence.clearTabForNavigation(tabId);
  }

  clearTab(tabId: string): void {
    this.clearResourceWork(tabId);
    this.evidence.clearTab(tabId);
  }

  private clearResourceWork(tabId: string): void {
    this.discardQueuedValidations(tabId);
    this.clearSurfacePublicationForTab(tabId);
    this.clearResourceDomScanStateForTab(tabId);
  }

  handleInterceptRequest(input: BrowserMediaDiscoveryInterceptInput, host: BrowserMediaDiscoveryHost): void {
    const scan = this.resourceDomScanState;
    if (!AIRA_MEDIA_DISCOVERY_ENABLED || !scan?.documentAllowed ||
      scan.tabId !== input.tabId || scan.pageUrl !== input.pageUrl ||
      !this.probePolicy.allows(input.runtime, input.pageUrl, host.isActiveTab(input.tabId), 'resource_panel')) {
      return;
    }
    const signal = this.mediaProbeBridge.observeVideoIntercept(input) ??
      this.mediaProbeBridge.observeResourceIntercept(input);
    if (signal !== undefined) {
      this.ingestSignals(input.tabId, [signal], host);
    }
  }

  runUserScriptMediaScanForTab(
    tabId: string,
    sourcePageUrl: string,
    host: BrowserMediaDiscoveryHost
  ): void {
    // A script cannot open the panel, change the document being scanned or request a deep scan.
    if (!host.isActiveTab(tabId) || (sourcePageUrl.length > 0 && sourcePageUrl !== host.resolvePageUrlForTab(tabId))) {
      return;
    }
    void this.runResourceScan(tabId, host, 'userscript');
  }

  async runManualResourceScanForActiveTab(host: BrowserMediaDiscoveryHost, deep: boolean = false): Promise<void> {
    await this.runResourceScan(host.resolveActiveTabId(), host, deep ? 'deep_scan' : 'resource_panel');
  }

  cancelResourceScan(host?: BrowserMediaDiscoveryHost): void {
    const previous = this.resourceDomScanState;
    this.resourceDomScanState = undefined;
    if (previous !== undefined) {
      this.discardQueuedValidations(previous.tabId);
      this.cancelSurfaceRefresh(previous.tabId);
      if (previous.inProgress && host !== undefined && host.isActiveTab(previous.tabId)) {
        this.refreshActiveMediaDiscoverySurface(host);
      }
    }
  }

  private canScan(tabId: string, pageUrl: string, host: BrowserMediaDiscoveryHost, intent: MediaProbeUserIntent): boolean {
    return AIRA_MEDIA_DISCOVERY_ENABLED && tabId.length > 0 && !this.evidence.isDocumentBlocked(tabId) &&
      host.isActiveTab(tabId) &&
      host.resolvePageUrlForTab(tabId) === pageUrl &&
      this.probePolicy.allows(host.buildRuntimeContext(), pageUrl, true, intent,
        host.resolvePrivacyModeForTab(tabId) === 'private');
  }

  private async runResourceScan(
    tabId: string,
    host: BrowserMediaDiscoveryHost,
    intent: MediaProbeUserIntent
  ): Promise<void> {
    const pageUrl = host.resolvePageUrlForTab(tabId);
    const deep = intent === 'deep_scan';
    if (!this.canScan(tabId, pageUrl, host, intent)) {
      if (deep && host.buildRuntimeContext().mediaResourcesPanelOpen && host.isActiveTab(tabId)) {
        host.showToast(resolveAppResourceText($r('app.string.media_deep_scan_unavailable')));
      }
      return;
    }
    const previous = this.resourceDomScanState;
    if (previous !== undefined && (previous.tabId !== tabId || previous.pageUrl !== pageUrl)) {
      this.cancelResourceScan();
    } else if (previous?.inProgress) {
      return;
    } else if (previous?.deep) {
      this.discardQueuedValidations(tabId);
    }
    const controller = this.resolveControllerForTab(tabId);
    if (controller === undefined) {
      if (deep) {
        host.showToast(resolveAppResourceText($r('app.string.media_deep_scan_unavailable')));
      }
      return;
    }
    const input: BrowserMediaDiscoveryPageInput = {
      tabId: tabId,
      pageUrl: pageUrl,
      pageTitle: host.resolvePageTitleForTab(tabId),
      privacyMode: host.resolvePrivacyModeForTab(tabId),
      controller: controller
    };
    const capture = this.evidence.captureMediaEvidence(tabId);
    const scan: BrowserMediaResourceDomScanState = {
      tabId: tabId, pageUrl: pageUrl, inProgress: true, documentAllowed: false, deep: deep
    };
    this.resourceDomScanState = scan;
    const isCurrent = (): boolean => this.resourceDomScanState === scan &&
      this.canScan(tabId, pageUrl, host, intent) && this.evidence.isCurrent(capture);
    try {
      this.refreshActiveMediaDiscoverySurface(host);
      if (deep) {
        const report = await this.mediaProbeBridge.runDeepProbe({
          tabId: tabId,
          pageUrl: pageUrl,
          pageTitle: input.pageTitle,
          privacyMode: input.privacyMode,
          controller: controller,
          intent: 'user_intent',
          replacedGenericDeepProbeStrategyIds: this.resolveReplacedGenericDeepProbeStrategyIds(capture, pageUrl)
        });
        if (!isCurrent()) {
          return;
        }
        if (!report.ok || report.sensitiveDocument) {
          host.showToast(resolveAppResourceText($r('app.string.media_deep_scan_unavailable')));
          return;
        }
        scan.documentAllowed = true;
        this.ingestSignals(tabId, report.signals, host, capture);
        await this.runProfileSelectorProbe(input, host, isCurrent);
        if (isCurrent()) {
          await this.runProfileAcquisition(tabId, pageUrl, controller, capture, host, isCurrent);
        }
      } else {
        const report = await this.mediaProbeBridge.runResourceDomScan({
          tabId: tabId, pageUrl: pageUrl, pageTitle: input.pageTitle, privacyMode: input.privacyMode,
          controller: controller, signalKind: intent === 'userscript' ? 'userscript_request' : 'dom_probe'
        });
        if (!isCurrent() || !report.ok || report.sensitiveDocument) {
          return;
        }
        scan.documentAllowed = true;
        this.ingestSignals(tabId, report.signals, host, capture);
        if (intent === 'userscript') {
          host.showToast(resolveAppResourceText($r('app.string.media_resource_toast_scan_done')));
        }
      }
    } catch (_error) {
      if (deep && isCurrent()) {
        host.showToast(resolveAppResourceText($r('app.string.media_deep_scan_unavailable')));
      }
    } finally {
      if (this.resourceDomScanState === scan) {
        scan.inProgress = false;
        if (isCurrent()) {
          this.refreshActiveMediaDiscoverySurface(host);
          // Validate one batch of known candidates, never an open-ended stream of future requests.
          if (deep && scan.documentAllowed) {
            this.scheduleValidationForTab(tabId, host);
          }
        } else {
          this.cancelResourceScan();
        }
      }
    }
  }

  // A download explicitly requested from the player may read its current source once.
  // This never opens a resource session and never starts a site or deep scan.
  async runPlaybackDownloadScanForTab(tabId: string, host: BrowserMediaDiscoveryHost): Promise<void> {
    const pageUrl = host.resolvePageUrlForTab(tabId);
    if (!this.canScan(tabId, pageUrl, host, 'playback_download')) {
      return;
    }
    const controller = this.resolveControllerForTab(tabId);
    if (controller === undefined) {
      return;
    }
    const capture = this.evidence.captureMediaEvidence(tabId);
    try {
      const report = await this.mediaProbeBridge.runVideoDomScan({
        tabId: tabId, pageUrl: pageUrl, pageTitle: host.resolvePageTitleForTab(tabId),
        privacyMode: host.resolvePrivacyModeForTab(tabId), controller: controller
      });
      if (report.ok && !report.sensitiveDocument && this.canScan(tabId, pageUrl, host, 'playback_download') &&
        this.evidence.isCurrent(capture)) {
        this.ingestSignals(tabId, report.signals, host, capture);
      }
    } catch (_error) {
      // The download resolver presents its normal missing-resource explanation.
    }
  }

  refreshMediaDiscoverySurface(input: BrowserMediaDiscoverySurfaceInput, host: BrowserMediaDiscoveryHost): void {
    this.cancelSurfaceRefresh(input.tabId);
    const surfaceInput = this.buildSurfaceInput(input);
    const snapshot = surfaceInput.resourcePanelOpen ? this.projectLegacyMediaSnapshot(surfaceInput.tabId) : undefined;
    const resolution = this.surfaceCoordinator.build(surfaceInput, snapshot);
    const signature = JSON.stringify(resolution.state) ?? '';
    if (this.publishedSurfaceTabId === surfaceInput.tabId && this.publishedSurfaceSignature === signature) {
      if (resolution.clearDomScanState) {
        this.cancelResourceScan();
      }
      return;
    }
    this.publishedSurfaceTabId = surfaceInput.tabId;
    this.publishedSurfaceSignature = signature;
    host.applyMediaDiscoverySurfaceState(resolution.state);
    if (snapshot !== undefined) {
      this.logMediaSurface(input, resolution.state.videoMediaCount,
        resolution.state.resourceTabCounts.all, this.buildProjectionSummary(snapshot));
    }
    if (resolution.clearDomScanState) {
      this.cancelResourceScan();
    }
  }

  setVisibleValidationTab(tabId: string, host: BrowserMediaDiscoveryHost): void {
    if (this.visibleValidationTabId === tabId) {
      return;
    }
    this.visibleValidationTabId = tabId;
    this.validationJobsByTab.forEach((_jobs: Set<string>, ownerTab: string): void => {
      if (ownerTab !== tabId) {
        this.discardQueuedValidations(ownerTab);
      }
    });
    if (this.resourceDomScanState !== undefined && this.resourceDomScanState.tabId !== tabId) {
      this.cancelResourceScan(host);
    }
  }

  refreshActiveMediaDiscoverySurface(host: BrowserMediaDiscoveryHost): void {
    this.refreshMediaDiscoverySurface({
      tabId: host.resolveActiveTabId(),
      runtime: host.buildRuntimeContext()
    }, host);
  }

  private requestMediaDiscoverySurfaceRefresh(tabId: string, host: BrowserMediaDiscoveryHost): void {
    if (!host.isActiveTab(tabId) || !host.buildRuntimeContext().mediaResourcesPanelOpen ||
      this.surfaceRefreshTimerByTab.has(tabId)) {
      return;
    }
    const delayMs = Math.max(
      0,
      Math.floor(host.resolveInteractionQuietDelayMs(MEDIA_DISCOVERY_SURFACE_REFRESH_COALESCE_MS))
    );
    if (delayMs <= 0) {
      this.refreshMediaDiscoverySurface({
        tabId: tabId,
        runtime: host.buildRuntimeContext()
      }, host);
      return;
    }
    const timerId = setTimeout(() => {
      this.surfaceRefreshTimerByTab.delete(tabId);
      if (!host.isActiveTab(tabId)) {
        return;
      }
      const remainingQuietDelayMs = Math.max(0, Math.floor(host.resolveInteractionQuietDelayMs(0)));
      if (remainingQuietDelayMs > 0) {
        this.requestMediaDiscoverySurfaceRefresh(tabId, host);
        return;
      }
      this.refreshMediaDiscoverySurface({
        tabId: tabId,
        runtime: host.buildRuntimeContext()
      }, host);
    }, delayMs);
    this.surfaceRefreshTimerByTab.set(tabId, timerId);
  }

  private cancelSurfaceRefresh(tabId: string): void {
    const timerId = this.surfaceRefreshTimerByTab.get(tabId);
    if (timerId !== undefined) {
      clearTimeout(timerId);
      this.surfaceRefreshTimerByTab.delete(tabId);
    }
  }

  private clearSurfacePublicationForTab(tabId: string): void {
    this.cancelSurfaceRefresh(tabId);
    if (this.publishedSurfaceTabId === tabId) {
      this.publishedSurfaceTabId = '';
      this.publishedSurfaceSignature = '';
    }
  }

  resolveMediaResourceAction(
    input: BrowserMediaDiscoverySurfaceInput,
    candidateId: string,
    action: MediaActionHint
  ): BrowserMediaResourceActionResolution {
    const normalizedCandidateId = candidateId.trim();
    if (normalizedCandidateId.length <= 0) {
      return {
        kind: 'none',
        candidateSummary: 'missing'
      };
    }
    if (action === 'parse_manifest') {
      const resolution = this.resolveHlsManifestTarget(input, normalizedCandidateId);
      return {
        kind: 'parse_manifest',
        state: resolution.state,
        hlsTarget: resolution.target,
        candidateSummary: resolution.candidateSummary
      };
    }
    if (action === 'download') {
      const resolution = this.resolveDownloadCandidate(input, normalizedCandidateId);
      return {
        kind: 'download',
        state: resolution.state,
        downloadRequest: this.buildResourceDownloadPromptRequest(resolution.candidate),
        candidateSummary: resolution.candidateSummary
      };
    }
    if (action === 'copy') {
      return this.resolveMediaResourceCopyAction(input, normalizedCandidateId);
    }
    return {
      kind: 'none',
      candidateSummary: 'unsupported'
    };
  }

  resolveActivePlaybackDownload(
    input: BrowserMediaDiscoverySurfaceInput,
    playbackTargetId: string
  ): BrowserActivePlaybackDownloadResolution {
    const normalizedTargetId = playbackTargetId.trim();
    const sessionEvidence = this.evidence.projectSessionEvidence(input.tabId, Date.now());
    const target = this.findPlaybackTarget(sessionEvidence, normalizedTargetId);
    if (target === undefined || !target.currentRoute) {
      return this.rejectActivePlaybackDownload(
        'missing_target',
        resolveAppResourceText($r('app.string.media_resource_toast_session_expired'))
      );
    }
    const locatorIdentities = this.collectLatestPlaybackLocatorIdentities(target);
    if (locatorIdentities.length <= 0) {
      return this.rejectActivePlaybackDownload(
        'missing_locator',
        resolveAppResourceText($r('app.string.media_resource_download_blob_no_address'))
      );
    }
    const candidates = this.findCandidatesByLocatorIdentities(input.tabId, locatorIdentities);
    if (candidates.length <= 0) {
      return this.rejectActivePlaybackDownload(
        'missing_resource',
        resolveAppResourceText($r('app.string.media_resource_download_blob_not_sniffed'))
      );
    }
    const supportedCandidates: MediaCandidate[] = [];
    for (let i = 0; i < candidates.length; i += 1) {
      if (this.isSupportedActivePlaybackDownloadCandidate(candidates[i])) {
        supportedCandidates.push(candidates[i]);
      }
    }
    if (supportedCandidates.length <= 0) {
      return this.rejectActivePlaybackDownload(
        'unsupported_resource',
        this.resolveUnsupportedActivePlaybackMessage(candidates)
      );
    }
    if (supportedCandidates.length > 1) {
      return this.rejectActivePlaybackDownload(
        'ambiguous_resource',
        resolveAppResourceText($r('app.string.media_resource_download_ambiguous'))
      );
    }
    // The playback action resolves exactly one candidate. It neither builds the panel nor grants observation.
    const candidate = input.runtime.fullAppServiceMode && input.runtime.webPageVisible ?
      this.surfaceCoordinator.projectPlaybackDownload(this.projectLegacyMediaSnapshot(input.tabId), supportedCandidates[0].id) :
      undefined;
    const downloadRequest = this.buildResourceDownloadPromptRequest(candidate);
    if (downloadRequest === undefined) {
      return this.rejectActivePlaybackDownload(
        'unsupported_resource',
        resolveAppResourceText($r('app.string.media_resource_download_cannot_create_task'))
      );
    }
    return {
      reason: 'ready',
      downloadRequest: downloadRequest,
      message: ''
    };
  }

  resolveActivePlaybackCastMedia(
    tabId: string,
    playbackTargetId: string
  ): BrowserActivePlaybackCastMediaResolution {
    const normalizedTabId = tabId.trim();
    const normalizedTargetId = playbackTargetId.trim();
    const sessionEvidence = this.evidence.projectSessionEvidence(normalizedTabId, Date.now());
    const target = this.findPlaybackTarget(sessionEvidence, normalizedTargetId);
    if (target === undefined || !target.currentRoute) {
      return this.rejectActivePlaybackCastMedia('missing_target');
    }
    const locatorIdentities = this.collectLatestPlaybackLocatorIdentities(target);
    if (locatorIdentities.length <= 0) {
      return this.rejectActivePlaybackCastMedia('missing_locator');
    }
    const candidates = this.findCandidatesByLocatorIdentities(normalizedTabId, locatorIdentities);
    if (candidates.length <= 0) {
      return this.rejectActivePlaybackCastMedia('missing_resource');
    }
    const supportedCandidates: MediaCandidate[] = [];
    let webContextBlockedCandidateCount = 0;
    for (let i: number = 0; i < candidates.length; i += 1) {
      const candidate = candidates[i];
      if (!this.isSupportedActivePlaybackCastResource(candidate)) {
        continue;
      }
      const requestContext = this.castRequestContextPolicy.assess(candidate.authContext?.requestHeaders);
      if (requestContext.requiresWebRequestContext) {
        webContextBlockedCandidateCount += 1;
      } else {
        supportedCandidates.push(candidate);
      }
    }
    if (supportedCandidates.length <= 0) {
      const reason: BrowserActivePlaybackCastMediaReason = webContextBlockedCandidateCount > 0 ?
        'web_context_required' : 'unsupported_resource';
      hilog.info(
        MEDIA_DISCOVERY_LOG_DOMAIN,
        MEDIA_DISCOVERY_LOG_TAG,
        'cast_media_rejected reason=%{public}s candidates=%{public}d context_blocked=%{public}d',
        reason,
        candidates.length,
        webContextBlockedCandidateCount
      );
      return this.rejectActivePlaybackCastMedia(reason);
    }
    if (supportedCandidates.length > 1) {
      return this.rejectActivePlaybackCastMedia('ambiguous_resource');
    }
    const candidate = supportedCandidates[0];
    const requestContext = this.castRequestContextPolicy.assess(candidate.authContext?.requestHeaders);
    return {
      reason: 'ready',
      mediaUri: candidate.url.trim(),
      mediaFormat: candidate.playbackMetadata?.mimeType?.trim() ?? candidate.kind,
      requestHeaderCount: requestContext.requestHeaderCount
    };
  }

  resolveHlsManifestTarget(
    input: BrowserMediaDiscoverySurfaceInput,
    candidateId: string
  ): BrowserMediaDiscoveryHlsManifestTargetResolveResult {
    const surfaceInput = this.buildSurfaceInput(input);
    const targetResolution: BrowserMediaDiscoveryHlsManifestTargetResolution =
      this.surfaceCoordinator.buildHlsManifestTarget(
        surfaceInput,
        this.projectLegacyMediaSnapshot(surfaceInput.tabId),
        candidateId
      );
    if (targetResolution.clearDomScanState) {
      this.cancelResourceScan();
    }
    return {
      state: targetResolution.state,
      target: targetResolution.target,
      candidateSummary: targetResolution.summary
    };
  }

  resolveDownloadCandidate(
    input: BrowserMediaDiscoverySurfaceInput,
    candidateId: string
  ): BrowserMediaDiscoveryDownloadCandidateResolveResult {
    const surfaceInput = this.buildSurfaceInput(input);
    const candidateResolution: BrowserMediaDiscoveryDownloadActionCandidateResolution =
      this.surfaceCoordinator.buildDownloadActionCandidate(
        surfaceInput,
        this.projectLegacyMediaSnapshot(surfaceInput.tabId),
        candidateId
      );
    if (candidateResolution.clearDomScanState) {
      this.cancelResourceScan();
    }
    return {
      state: candidateResolution.state,
      candidate: candidateResolution.candidate,
      candidateSummary: candidateResolution.summary
    };
  }

  private findPlaybackTarget(
    evidence: MediaSessionEvidenceProjection | undefined,
    playbackTargetId: string
  ): MediaSessionPlaybackTargetEvidence | undefined {
    if (evidence === undefined || playbackTargetId.length <= 0) {
      return undefined;
    }
    for (let i = 0; i < evidence.targets.length; i += 1) {
      if (evidence.targets[i].playbackTargetId === playbackTargetId) {
        return evidence.targets[i];
      }
    }
    return undefined;
  }

  private collectLatestPlaybackLocatorIdentities(target: MediaSessionPlaybackTargetEvidence): string[] {
    let latestObservedAt = 0;
    for (let i = 0; i < target.occurrences.length; i += 1) {
      const occurrence = target.occurrences[i];
      if (occurrence.currentRoute && occurrence.sourceLocators.length > 0) {
        latestObservedAt = Math.max(latestObservedAt, occurrence.observedAt);
      }
    }
    const identities: string[] = [];
    for (let i = 0; i < target.occurrences.length; i += 1) {
      const occurrence = target.occurrences[i];
      if (!occurrence.currentRoute || occurrence.observedAt !== latestObservedAt) {
        continue;
      }
      for (let locatorIndex = 0; locatorIndex < occurrence.sourceLocators.length; locatorIndex += 1) {
        const identity = occurrence.sourceLocators[locatorIndex].identity;
        if (identity.length > 0 && identities.indexOf(identity) < 0) {
          identities.push(identity);
        }
      }
    }
    return identities;
  }

  private findCandidatesByLocatorIdentities(tabId: string, locatorIdentities: string[]): MediaCandidate[] {
    const snapshot = this.projectLegacyMediaSnapshot(tabId);
    const candidates: MediaCandidate[] = [];
    for (let i = 0; i < snapshot.records.length; i += 1) {
      const candidate = snapshot.records[i].candidate;
      const locator = this.locatorIdentityService.resolve(candidate.url);
      if (candidate.tabId === tabId && locator !== undefined &&
        locatorIdentities.indexOf(locator.identity) >= 0) {
        candidates.push(candidate);
      }
    }
    return candidates;
  }

  private isSupportedActivePlaybackDownloadCandidate(candidate: MediaCandidate): boolean {
    if (!this.isHttpOrHttpsUrl(candidate.url) || this.hasPairedAdaptiveAcquisition(candidate) ||
      candidate.kind === 'dash' ||
      candidate.playabilityState === 'protected' || candidate.playabilityState === 'expired' ||
      candidate.playabilityState === 'requires_po_token' || candidate.playabilityState === 'signature_failed' ||
      candidate.playabilityState === 'format_unavailable' || candidate.downloadabilityState === 'copy_only' ||
      candidate.downloadabilityState === 'unsupported' || candidate.downloadabilityState === 'expired') {
      return false;
    }
    if (this.isHlsDownloadCandidate(candidate)) {
      return true;
    }
    return candidate.family === 'video';
  }

  private isSupportedActivePlaybackCastResource(candidate: MediaCandidate): boolean {
    if (!this.isHttpOrHttpsUrl(candidate.url) || this.hasPairedAdaptiveAcquisition(candidate) ||
      candidate.kind === 'dash' ||
      candidate.playabilityState === 'protected' || candidate.playabilityState === 'expired' ||
      candidate.playabilityState === 'requires_po_token' || candidate.playabilityState === 'signature_failed' ||
      candidate.playabilityState === 'format_unavailable' || candidate.downloadabilityState === 'unsupported' ||
      candidate.downloadabilityState === 'expired') {
      return false;
    }
    return candidate.kind === 'hls' || candidate.family === 'video';
  }

  private rejectActivePlaybackCastMedia(
    reason: BrowserActivePlaybackCastMediaReason
  ): BrowserActivePlaybackCastMediaResolution {
    return {
      reason: reason,
      mediaFormat: '',
      requestHeaderCount: 0
    };
  }

  private isHlsDownloadCandidate(candidate: MediaCandidate): boolean {
    const normalizedUrl = candidate.url.trim().toLowerCase();
    const mimeType = candidate.playbackMetadata?.mimeType?.trim().toLowerCase() ?? '';
    return candidate.kind === 'hls' || normalizedUrl.indexOf('.m3u8') >= 0 ||
      normalizedUrl.indexOf('/m3u8/') >= 0 || normalizedUrl.endsWith('.m3u') ||
      mimeType.indexOf('mpegurl') >= 0 || mimeType.indexOf('m3u8') >= 0;
  }

  private isHttpOrHttpsUrl(url: string): boolean {
    const normalized = url.trim().toLowerCase();
    return normalized.startsWith('http://') || normalized.startsWith('https://');
  }

  private resolveUnsupportedActivePlaybackMessage(candidates: MediaCandidate[]): string {
    for (let i = 0; i < candidates.length; i += 1) {
      if (candidates[i].playabilityState === 'protected') {
        return resolveAppResourceText($r('app.string.media_resource_download_drm_protected'));
      }
    }
    for (let i = 0; i < candidates.length; i += 1) {
      if (this.hasPairedAdaptiveAcquisition(candidates[i])) {
        return resolveAppResourceText($r('app.string.media_resource_download_separate_streams'));
      }
      if (candidates[i].kind === 'dash') {
        return resolveAppResourceText($r('app.string.media_resource_download_dash_segments'));
      }
    }
    return resolveAppResourceText($r('app.string.media_resource_download_unsupported'));
  }

  private rejectActivePlaybackDownload(
    reason: BrowserActivePlaybackDownloadReason,
    message: string
  ): BrowserActivePlaybackDownloadResolution {
    return {
      reason: reason,
      message: message
    };
  }

  private resolveMediaResourceCopyAction(
    input: BrowserMediaDiscoverySurfaceInput,
    candidateId: string
  ): BrowserMediaResourceActionResolution {
    const surfaceInput = this.buildSurfaceInput(input);
    const resolution = this.surfaceCoordinator.build(
      surfaceInput,
      this.projectLegacyMediaSnapshot(surfaceInput.tabId)
    );
    if (resolution.clearDomScanState) {
      this.cancelResourceScan();
    }
    const items = resolution.state.resourceListItems;
    for (let index = 0; index < items.length; index += 1) {
      if (items[index].id === candidateId) {
        return {
          kind: 'copy',
          state: resolution.state,
          copyUrl: items[index].url,
          candidateSummary: items[index].kind + '/' + items[index].family + '/' + items[index].sourceHost
        };
      }
    }
    return {
      kind: 'copy',
      state: resolution.state,
      candidateSummary: 'missing'
    };
  }

  private buildResourceDownloadPromptRequest(
    candidate: MediaDownloadCandidate | undefined
  ): ManualDownloadRequestInput | undefined {
    if (candidate === undefined) {
      return undefined;
    }
    const trimmedUrl = candidate.url.trim();
    if (trimmedUrl.length <= 0) {
      return undefined;
    }
    return {
      url: trimmedUrl,
      sourceHost: candidate.sourceHost.length > 0 ? candidate.sourceHost : undefined,
      suggestedFileName: candidate.displayName.length > 0 ? candidate.displayName : undefined,
      totalBytes: candidate.kind === 'hls' ? candidate.estimatedTotalBytes : candidate.totalBytes,
      userAgent: candidate.userAgent,
      referer: candidate.referer ?? candidate.pageUrl,
      // Discovery can identify HLS from captured manifest evidence even when the URL has
      // no .m3u8 suffix or the server reports text/plain. Preserve that format at the
      // download boundary, where the native adapter selects its HLS transfer path.
      mimeType: candidate.kind === 'hls' ? 'application/vnd.apple.mpegurl' : candidate.mimeType,
      contentDisposition: candidate.contentDisposition,
      headers: this.buildResourceDownloadHeaders(candidate)
    };
  }

  private buildResourceDownloadHeaders(candidate: MediaDownloadCandidate): Record<string, string> | undefined {
    const headers: Record<string, string> = {};
    const sourceHeaders = candidate.requestHeaders;
    if (sourceHeaders !== undefined) {
      Object.keys(sourceHeaders).forEach((key: string) => {
        const normalizedKey = key.trim();
        const normalizedValue = sourceHeaders[key]?.trim() ?? '';
        if (normalizedKey.length > 0 && normalizedValue.length > 0) {
          headers[normalizedKey] = normalizedValue;
        }
      });
    }
    this.putResourceDownloadHeader(headers, 'Referer', candidate.referer ?? candidate.pageUrl);
    this.putResourceDownloadHeader(headers, 'User-Agent', candidate.userAgent);
    this.putResourceDownloadHeader(headers, 'Origin', candidate.originUrl);
    return Object.keys(headers).length > 0 ? headers : undefined;
  }

  private putResourceDownloadHeader(headers: Record<string, string>, name: string, value: string | undefined): void {
    const normalizedValue = value?.trim() ?? '';
    if (normalizedValue.length <= 0 || this.hasResourceDownloadHeader(headers, name)) {
      return;
    }
    headers[name] = normalizedValue;
  }

  private hasResourceDownloadHeader(headers: Record<string, string>, name: string): boolean {
    const target = name.trim().toLowerCase();
    return Object.keys(headers).some((key: string) => key.trim().toLowerCase() === target);
  }

  private buildSurfaceInput(input: BrowserMediaDiscoverySurfaceInput): BrowserMediaDiscoverySurfaceBuildInput {
    const tabId = input.tabId;
    return {
      fullAppServiceMode: input.runtime.fullAppServiceMode,
      tabId: tabId,
      resourcePanelOpen: input.resourcePanelOpen ?? (input.runtime.mediaResourcesPanelOpen === true),
      resourceScanInProgress: this.resourceDomScanState?.inProgress === true && this.resourceDomScanState.tabId === tabId
    };
  }

  private logMediaSurface(
    input: BrowserMediaDiscoverySurfaceInput,
    videoCount: number,
    resourceCount: number,
    projectionSummary: BrowserMediaDiscoveryProjectionSummary
  ): void {
    if (input.runtime.privateMode) {
      return;
    }
    const resourcePanelOpen = input.resourcePanelOpen ?? (input.runtime.mediaResourcesPanelOpen === true);
    if (resourceCount <= 0 && videoCount <= 0 && !resourcePanelOpen) {
      return;
    }
    hilog.info(
      MEDIA_DISCOVERY_LOG_DOMAIN,
      MEDIA_DISCOVERY_LOG_TAG,
      'media surface tab=%{public}s enabled=%{public}s panel=%{public}s video=%{public}d resource=%{public}d mediaCandidates=%{public}d mediaVideo=%{public}d mediaResource=%{public}d',
      input.tabId,
      input.runtime.fullAppServiceMode ? 'true' : 'false',
      resourcePanelOpen ? 'true' : 'false',
      videoCount,
      resourceCount,
      projectionSummary.mediaCandidateCount,
      projectionSummary.projectedVideoCount,
      projectionSummary.projectedResourceCount
    );
  }

  private buildProjectionSummary(snapshot: MediaDiscoveryTabSnapshot): BrowserMediaDiscoveryProjectionSummary {
    let projectedVideoCount = 0;
    let projectedResourceCount = 0;
    for (let i = 0; i < snapshot.records.length; i++) {
      const candidate = snapshot.records[i].candidate;
      if (this.isVideoMediaForPolicy(candidate)) {
        projectedVideoCount += 1;
      }
      if (this.isProjectedMediaResourceForSummary(candidate)) {
        projectedResourceCount += 1;
      }
    }
    return {
      mediaCandidateCount: snapshot.records.length,
      projectedVideoCount: projectedVideoCount,
      projectedResourceCount: projectedResourceCount
    };
  }

  private isProjectedMediaResourceForSummary(candidate: MediaCandidate): boolean {
    if (candidate.url.trim().length <= 0) {
      return false;
    }
    return candidate.family !== 'unknown' || candidate.kind !== 'unknown' || candidate.actionHints.length > 0;
  }

  private ingestSignals(
    tabId: string,
    signals: MediaSignal[],
    host?: BrowserMediaDiscoveryHost,
    capturedEvidence?: BrowserMediaEvidenceCapture
  ): void {
    if (tabId.length <= 0) {
      return;
    }
    if (signals.length <= 0) {
      return;
    }
    const evidenceCapture = capturedEvidence ?? this.evidence.captureMediaEvidence(tabId);
    const effectiveSignals = this.filterSuppressedHeuristicSignals(signals, evidenceCapture);
    if (effectiveSignals.length <= 0) {
      return;
    }
    const receipt = evidenceCapture.ingress.observe({
      scope: evidenceCapture.scope,
      producer: 'legacy_signal_adapter',
      observedAt: Date.now(),
      signals: effectiveSignals
    });
    if (receipt.disposition !== 'committed' ||
      !this.evidence.isCurrent(evidenceCapture)) {
      return;
    }
    if (host !== undefined && receipt.changes.resourceSurface && !this.resourceDomScanState?.inProgress) {
      this.requestMediaDiscoverySurfaceRefresh(tabId, host);
    }
  }

  private async runProfileSelectorProbe(
    input: BrowserMediaDiscoveryPageInput,
    host: BrowserMediaDiscoveryHost,
    isCurrent: () => boolean
  ): Promise<void> {
    if (input.controller === undefined) {
      return;
    }
    const evidenceCapture = this.evidence.captureMediaEvidence(input.tabId);
    const resolution = this.videoCompatibilityProfileCatalog.getCurrentResolution(input.tabId);
    if (resolution === undefined || !resolution.isProfileApplied() ||
      !this.sameMediaEvidenceScope(resolution.getScope(), evidenceCapture.scope) ||
      host.resolvePageUrlForTab(input.tabId) !== input.pageUrl) {
      return;
    }
    const profileAttribution = resolution.getDiagnosticAttribution()?.profileKey ?? '';
    const plans = resolution.getSelectorPlans();
    if (profileAttribution.length <= 0 || plans.length <= 0) {
      return;
    }
    await this.mediaProbeBridge.runVideoCompatibilitySelectorProbe(
      input.controller,
      input.pageUrl,
      profileAttribution,
      plans
    ).then((observations: MediaCompatibilitySelectorEvidenceObservation[]): void => {
      if (!isCurrent() || host.resolvePageUrlForTab(input.tabId) !== input.pageUrl ||
        !this.evidence.isCurrent(evidenceCapture)) {
        return;
      }
      this.ingestProfileSelectorEvidence(evidenceCapture, observations);
    }).catch((_error: Error): void => {});
  }

  private ingestProfileSelectorEvidence(
    evidenceCapture: BrowserMediaEvidenceCapture,
    observations: MediaCompatibilitySelectorEvidenceObservation[]
  ): void {
    if (observations.length <= 0 || !this.evidence.isCurrent(evidenceCapture)) {
      return;
    }
    evidenceCapture.ingress.observe({
      scope: evidenceCapture.scope,
      producer: 'profile_selector',
      observedAt: Date.now(),
      signals: [],
      selectorEvidence: observations
    });
  }

  /**
   * A Profile-selected Acquisition Recipe adds only attributed resource observations. The generic engine still
   * owns the fallback path and all Session, Route, Reachability, and Entry Eligibility authority.
   */
  private async runProfileAcquisition(
    tabId: string,
    pageUrl: string,
    controller: webview.WebviewController,
    evidenceCapture: BrowserMediaEvidenceCapture,
    host: BrowserMediaDiscoveryHost,
    isScanCurrent: () => boolean
  ): Promise<void> {
    const resolution = this.videoCompatibilityProfileCatalog.getCurrentResolution(tabId);
    const capability = resolution?.getAcquisitionCapability();
    if (resolution === undefined || !resolution.isProfileApplied() ||
      capability === undefined ||
      !this.sameMediaEvidenceScope(resolution.getScope(), evidenceCapture.scope) ||
      host.resolvePageUrlForTab(tabId) !== pageUrl) {
      return;
    }
    const profileAttribution = resolution.getDiagnosticAttribution()?.profileKey ?? '';
    if (profileAttribution.length <= 0) {
      return;
    }
    const lease = new VideoCompatibilityProfileAcquisitionLease(
      evidenceCapture.scope,
      pageUrl,
      profileAttribution
    );
    await capability.acquire(
      controller,
      pageUrl,
      Date.now(),
      host.resolvePrivacyModeForTab(tabId)
    ).then((report: VideoCompatibilityAcquisitionReport | undefined): void => {
      if (report === undefined || !this.isCurrentProfileAcquisition(
        tabId,
        evidenceCapture,
        lease,
        host,
        isScanCurrent
      )) {
        return;
      }
      const projected = this.mediaProbeBridge.projectProfileAcquisitionReport({
        tabId: tabId,
        pageUrl: pageUrl,
        pageTitle: host.resolvePageTitleForTab(tabId),
        privacyMode: host.resolvePrivacyModeForTab(tabId),
        controller: controller,
        report: report,
        profileAttribution: profileAttribution
      });
      this.ingestSignals(tabId, projected.signals, host, evidenceCapture);
    }).catch((_error: Error): void => {});
  }

  private isCurrentProfileAcquisition(
    tabId: string,
    evidenceCapture: BrowserMediaEvidenceCapture,
    lease: VideoCompatibilityProfileAcquisitionLease,
    host: BrowserMediaDiscoveryHost,
    isScanCurrent: () => boolean
  ): boolean {
    if (!isScanCurrent() ||
      !this.evidence.isCurrent(evidenceCapture)) {
      return false;
    }
    const resolution = this.videoCompatibilityProfileCatalog.getCurrentResolution(tabId);
    return resolution !== undefined && resolution.isProfileApplied() &&
      resolution.getAcquisitionCapability() !== undefined &&
      this.sameMediaEvidenceScope(resolution.getScope(), evidenceCapture.scope) &&
      lease.isCurrent(
        resolution.getScope(),
        host.resolvePageUrlForTab(tabId),
        resolution.getDiagnosticAttribution()?.profileKey ?? ''
      );
  }

  private resolveReplacedGenericDeepProbeStrategyIds(
    evidenceCapture: BrowserMediaEvidenceCapture,
    pageUrl: string
  ): VideoCompatibilityReplacedGenericDeepProbeStrategyId[] {
    const resolution = this.videoCompatibilityProfileCatalog.resolve({
      scope: evidenceCapture.scope,
      pageUrl: pageUrl
    });
    if (!resolution.isProfileApplied() ||
      !this.sameMediaEvidenceScope(resolution.getScope(), evidenceCapture.scope)) {
      return [];
    }
    return resolution.getAcquisitionCapability()?.getReplacedGenericDeepProbeStrategyIds() ?? [];
  }

  private filterSuppressedHeuristicSignals(
    signals: MediaSignal[],
    evidenceCapture: BrowserMediaEvidenceCapture
  ): MediaSignal[] {
    if (signals.length <= 0) {
      return [];
    }
    const resolution = this.videoCompatibilityProfileCatalog.resolve({
      scope: evidenceCapture.scope,
      pageUrl: signals[0].pageUrl
    });
    if (!resolution.isProfileApplied()) {
      return signals;
    }
    const filtered: MediaSignal[] = [];
    for (let index = 0; index < signals.length; index += 1) {
      const signal = signals[index];
      const suppressionSource = this.resolveSuppressionSource(signal);
      if (suppressionSource !== undefined && resolution.isHeuristicSuppressed(suppressionSource)) {
        continue;
      }
      filtered.push(signal);
    }
    return filtered;
  }

  private resolveSuppressionSource(signal: MediaSignal): VideoCompatibilityHeuristicSource | undefined {
    if (signal.signalKind === 'dom_probe' && this.hasWeakHeuristicEvidence(signal)) {
      return 'generic_dom_probe';
    }
    if (signal.signalKind === 'deep_probe' && this.hasWeakHeuristicEvidence(signal)) {
      return 'generic_deep_probe';
    }
    return undefined;
  }

  private hasWeakHeuristicEvidence(signal: MediaSignal): boolean {
    for (let index = 0; index < signal.evidence.length; index += 1) {
      const evidence = signal.evidence[index];
      if ((evidence.kind === 'resource_evidence' && evidence.value === 'weak_text_match') ||
        (evidence.kind === 'dom_signal' &&
          (evidence.value === 'script_text' || evidence.value === 'location' || evidence.value === 'text_match'))) {
        return true;
      }
    }
    return false;
  }

  private sameMediaEvidenceScope(
    left: MediaEvidenceScope,
    right: MediaEvidenceScope
  ): boolean {
    return left.tabId === right.tabId && left.generationId === right.generationId &&
      left.routeEpochId === right.routeEpochId;
  }

  private canValidate(tabId: string, host?: BrowserMediaDiscoveryHost): boolean {
    const scan = this.resourceDomScanState;
    return host !== undefined && scan?.documentAllowed === true && scan.deep && !scan.inProgress &&
      scan.tabId === tabId && this.canScan(tabId, scan.pageUrl, host, 'deep_scan');
  }

  private scheduleValidationForTab(tabId: string, host?: BrowserMediaDiscoveryHost): void {
    if ((this.visibleValidationTabId !== undefined && this.visibleValidationTabId !== tabId) ||
      !this.canValidate(tabId, host) || !sharedAiraHttpRequestGate.isBackgroundWorkAllowed()) {
      return;
    }
    const now = Date.now();
    const capture = this.evidence.captureMediaEvidence(tabId);
    const targets = capture.ingress.compatibilityReader().listValidationTargets(now);
    for (const candidate of targets) {
      if (!this.validationService.shouldValidate(candidate, now)) {
        continue;
      }
      const fingerprint = this.validationService.buildFingerprint(candidate);
      const key = candidate.id + ':' + fingerprint;
      let jobs = this.validationJobsByTab.get(tabId);
      if (jobs === undefined) {
        jobs = new Set<string>();
        this.validationJobsByTab.set(tabId, jobs);
      }
      if (!jobs.has(key)) {
        jobs.add(key);
        void this.validateCandidate(capture, candidate, fingerprint, jobs, key, host);
      }
    }
  }

  private async validateCandidate(
    capture: BrowserMediaEvidenceCapture,
    candidate: MediaCandidate,
    fingerprint: string,
    jobs: Set<string>,
    key: string,
    host?: BrowserMediaDiscoveryHost
  ): Promise<void> {
    const tabId = capture.tabId;
    try {
      await sharedAiraHttpRequestGate.run<void>('media_validation', 'background', async (): Promise<void> => {
        // Recheck at grant time: navigation or a tab switch may race the queued promise.
        if (this.validationJobsByTab.get(tabId) !== jobs || !this.canValidate(tabId, host) ||
          !capture.ingress.markValidationInProgress(capture.scope, candidate.id, fingerprint, Date.now())) {
          return;
        }
        let result: MediaCandidateValidationResult;
        try {
          result = await this.validationService.validate(candidate);
        } catch (error) {
          result = this.validationService.buildUnexpectedFailure(candidate, fingerprint,
            this.stringifyValidationError(error as Error));
        }
        if (capture.ingress.applyValidationResult(capture.scope, result) && host !== undefined) {
          this.requestMediaDiscoverySurfaceRefresh(tabId, host);
        }
      }, jobs);
    } catch (error) {
      if (!(error instanceof AiraHttpRequestCancelledError)) {
        hilog.warn(MEDIA_DISCOVERY_LOG_DOMAIN, MEDIA_DISCOVERY_LOG_TAG, 'Media validation scheduling failed');
      }
    } finally {
      jobs.delete(key);
      if (jobs.size === 0 && this.validationJobsByTab.get(tabId) === jobs) {
        this.validationJobsByTab.delete(tabId);
      }
    }
  }

  private discardQueuedValidations(tabId: string): void {
    const jobs = this.validationJobsByTab.get(tabId);
    if (jobs !== undefined) {
      this.validationJobsByTab.delete(tabId);
      sharedAiraHttpRequestGate.cancelPendingFor(jobs);
    }
  }

  private projectLegacyMediaSnapshot(tabId: string): MediaDiscoveryTabSnapshot {
    if (!AIRA_MEDIA_DISCOVERY_ENABLED || tabId.trim().length <= 0 || this.evidence.isDocumentBlocked(tabId)) {
      const emptySnapshot: MediaDiscoveryTabSnapshot = {
        tabId: tabId,
        records: []
      };
      return emptySnapshot;
    }
    return this.evidence.captureMediaEvidence(tabId).ingress.compatibilityReader().projectResourceSnapshot();
  }

  private stringifyValidationError(error: Error): string {
    if (error.message !== undefined && error.message.length > 0) {
      return error.message;
    }
    try {
      const serialized = JSON.stringify(error);
      return serialized.length > 0
        ? serialized
        : resolveAppResourceText($r('app.string.media_resource_unknown_error'));
    } catch (_stringifyError) {
      return resolveAppResourceText($r('app.string.media_resource_unknown_error'));
    }
  }

  private clearResourceDomScanStateForTab(tabId: string): void {
    if (this.resourceDomScanState?.tabId === tabId) {
      this.cancelResourceScan();
    }
  }

  private resolveControllerForTab(tabId: string): webview.WebviewController | undefined {
    return this.runtimeLifecyclePort.resolveController(tabId);
  }

  private isVideoMediaForPolicy(candidate: MediaCandidate): boolean {
    return candidate.family === 'video' ||
      candidate.family === 'manifest' ||
      candidate.kind === 'hls' ||
      candidate.kind === 'dash' ||
      candidate.kind === 'mp4' ||
      candidate.kind === 'webm' ||
      this.hasVideoAcquisition(candidate);
  }

  private hasPairedAdaptiveAcquisition(candidate: MediaCandidate): boolean {
    return candidate.acquisition?.mode === 'paired_adaptive';
  }

  private hasVideoAcquisition(candidate: MediaCandidate): boolean {
    const acquisition = candidate.acquisition;
    return acquisition !== undefined &&
      (acquisition.primaryTrack.role === 'combined' || acquisition.primaryTrack.role === 'video');
  }
}
