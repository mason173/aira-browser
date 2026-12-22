import { rememberRegularWebController } from '../../services/web/BrowserWebResourceCache';
import { BuilderNode, FrameNode, NodeController, UIContext } from '@kit.ArkUI';
import { webview } from '@kit.ArkWeb';
import { AIRA_VIDEO_TAKEOVER_ENABLED } from '../../common/config/BuildVariantFlags';
import { isRestrictedWebDocument } from '../../services/web/WebDocumentInjectionPolicy';
import { buildPlaybackActivationScript, WEB_DOCUMENT_EDITS_SCRIPT } from '../../services/web/WebDocumentActivityScript';
import { buildWebDocumentStartPlan } from './WebDocumentScriptPlan';
import { WEB_VIDEO_PLAYBACK_HEALTH_SCRIPT } from '../../services/video/WebVideoPlaybackDiagnosticsService';
import { isSensitiveMediaPage, MEDIA_DOCUMENT_POLICY_SCRIPT } from '../../features/mediaDiscovery/MediaDocumentPolicyScript';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { resolveWebAppearancePolicy, WebAppearancePolicy } from './WebAppearancePolicy';
import { BrowserWebAttributeModifier } from './WebDefaultContextMenuModifier';
import { WebTextSelectionMenuController } from './WebTextSelectionMenuController';
import { documentViewerHtmlFileTransport } from '../../services/viewer/DocumentViewerHtmlFileTransport';
import { WebBackForwardCacheCoordinator } from './WebBackForwardCacheCoordinator';
import { BrowserWebRuntimeSecurityPolicy } from '../../common/models/BrowserWebSecurityModels';
import { USER_SCRIPT_NATIVE_BRIDGE_NAME } from '../../features/userscripts/UserScriptNativeBridgeModels';
import {
  sharedBrowserSafeBrowsingThreatPresentationService
} from '../../services/web/BrowserSafeBrowsingThreatPresentationService';
import {
  WEB_VIDEO_PICTURE_IN_PICTURE_ENTER_SOURCE,
  WEB_VIDEO_PICTURE_IN_PICTURE_LEAVE_SOURCE,
  WEB_VIDEO_PICTURE_IN_PICTURE_PAGEHIDE_SOURCE,
  WEB_VIDEO_PICTURE_IN_PICTURE_WEBKIT_ENTER_SOURCE,
  WEB_VIDEO_PICTURE_IN_PICTURE_WEBKIT_LEAVE_SOURCE
} from '../../services/video/WebVideoPictureInPictureBackgroundPolicy';
import {
  WEB_VIDEO_FULLSCREEN_REQUEST_RESULT_EVENT,
  WEB_VIDEO_RUNTIME_ID_PROPERTY
} from '../../services/video/WebVideoRuntimeProtocol';
// Temporary [DEBUG-load-scroll-jank-7c4d] probe: brackets our own synchronous work in the Web
// callbacks so a blocked frame can name the handler responsible instead of inferring it.
import { AiraLoadScrollJankProbe } from '../../common/debug/AiraLoadScrollJankProbe';

const HOSTED_WEB_NODE_LOG_DOMAIN: number = 0x0000;
const HOSTED_WEB_NODE_LOG_TAG: string = 'HostedWebNode';
const HOSTED_WEB_DOCUMENT_SCRIPT_KEY_VERSION: string = 'hosted-web-document-start-v12';
const HOSTED_WEB_VIDEO_RUNTIME_ID_PROPERTY_LITERAL: string = JSON.stringify(WEB_VIDEO_RUNTIME_ID_PROPERTY);
const HOSTED_WEB_VIDEO_FULLSCREEN_REQUEST_RESULT_EVENT_LITERAL: string =
  JSON.stringify(WEB_VIDEO_FULLSCREEN_REQUEST_RESULT_EVENT);
const HOSTED_WEB_PICTURE_IN_PICTURE_ENTER_SOURCE_LITERAL: string =
  JSON.stringify(WEB_VIDEO_PICTURE_IN_PICTURE_ENTER_SOURCE);
const HOSTED_WEB_PICTURE_IN_PICTURE_LEAVE_SOURCE_LITERAL: string =
  JSON.stringify(WEB_VIDEO_PICTURE_IN_PICTURE_LEAVE_SOURCE);
const HOSTED_WEB_PICTURE_IN_PICTURE_WEBKIT_ENTER_SOURCE_LITERAL: string =
  JSON.stringify(WEB_VIDEO_PICTURE_IN_PICTURE_WEBKIT_ENTER_SOURCE);
const HOSTED_WEB_PICTURE_IN_PICTURE_WEBKIT_LEAVE_SOURCE_LITERAL: string =
  JSON.stringify(WEB_VIDEO_PICTURE_IN_PICTURE_WEBKIT_LEAVE_SOURCE);
const HOSTED_WEB_PICTURE_IN_PICTURE_PAGEHIDE_SOURCE_LITERAL: string =
  JSON.stringify(WEB_VIDEO_PICTURE_IN_PICTURE_PAGEHIDE_SOURCE);

export interface HostedWebNodeCallbacks {
  onControllerAttached: (tabId: string) => void;
  onRenderExited?: (tabId: string, event: OnRenderExitedEvent, controller: webview.WebviewController) => void;
  onBeforeWebBuild?: (tabId: string) => void;
  onPageVisible: (tabId: string, event: OnPageVisibleEvent) => void;
  onPageBegin: (tabId: string, event: OnPageBeginEvent) => void;
  onPageEnd: (tabId: string, event: OnPageEndEvent) => void;
  onNativeMediaPlayerObserved?: (tabId: string, mediaInfo: webview.MediaInfo) => void;
  onAudioStateChanged?: (tabId: string, playing: boolean) => void;
  onLoadFinished: (tabId: string) => void;
  onProgressChange: (tabId: string, event: OnProgressChangeEvent) => void;
  onScroll: (tabId: string, event: OnScrollEvent) => void;
  onTouch: (tabId: string, event: TouchEvent) => void;
  onScaleChange?: (tabId: string, event: OnScaleChangeEvent) => void;
  onNavigationEntryCommitted: (tabId: string, details: LoadCommittedDetails) => void;
  onTitleReceive: (tabId: string, event: OnTitleReceiveEvent) => void;
  onFaviconReceived: (tabId: string, event: OnFaviconReceivedEvent) => void;
  onSearchResultReceive: (tabId: string, event: OnSearchResultReceiveEvent) => void;
  onSearchSelectedText?: (tabId: string, selectionText: string) => void;
  onErrorReceive: (tabId: string, event: OnErrorReceiveEvent) => void;
  onPermissionRequest: (tabId: string, request: PermissionRequest) => void;
  onGeolocationShow: (tabId: string, event: OnGeolocationShowEvent) => void;
  onWindowNew: (tabId: string, event: OnWindowNewEvent) => void;
  onWindowExit: (tabId: string) => void;
  onActivateContent: (tabId: string) => void;
  onShowFileSelector: (tabId: string, event: OnShowFileSelectorEvent) => boolean;
  onPrompt: (tabId: string, event: OnPromptEvent) => boolean;
  onConfirm: (tabId: string, event: OnConfirmEvent) => boolean;
  onAlert: (tabId: string, event: OnAlertEvent) => boolean;
  onHttpAuthRequest: (tabId: string, event: OnHttpAuthRequestEvent) => boolean;
  onSslErrorEvent: (tabId: string, event: SslErrorEvent) => void;
  onLoadIntercept: (tabId: string, event: OnLoadInterceptEvent) => boolean;
  onInterceptRequest: (tabId: string, event: OnInterceptRequestEvent) => WebResourceResponse | null;
  onOverrideUrlLoading: (tabId: string, request: WebResourceRequest) => boolean;
  onDownloadStart: (tabId: string, event: OnDownloadStartEvent) => void;
  onUserScriptInstallRequest: (tabId: string, url: string) => void;
  onHistoryApiUrlChange: (tabId: string, payloadJson: string) => void;
  onPageChromeThemeSignal: (tabId: string, payloadJson: string) => void;
  onPageBehaviorSignal: (tabId: string, payloadJson: string) => void;
  onAdBlockCosmeticQuery?: (tabId: string, frameUrl: string, payloadJson: string) => string;
  onAdBlockCosmeticHidden: (tabId: string, payloadJson: string) => void;
  onAdBlockManualHidden: (tabId: string, payloadJson: string) => void;
  onContextMenuShow: (tabId: string, event: OnContextMenuShowEvent, controller: webview.WebviewController) => boolean;
  onContextMenuHide: (tabId: string) => void;
  onLinkTextSelectionChanged?: (tabId: string, payloadJson: string) => void;
  onFullScreenEnter: (tabId: string, event: FullScreenEnterEvent) => void;
  onFullScreenExit: (tabId: string) => void;
}

export interface HostedWebVideoControllerBridge {
  enterFullscreen(tabId: string, payloadJson: string): void;
  exitFullscreen(tabId: string): void;
  cast(tabId: string, payloadJson: string): void;
  readSystemControl(tabId: string, kind: string): string;
  setSystemControl(tabId: string, payloadJson: string): string;
  close(tabId: string): void;
}

export interface HostedWebNodeConfig {
  tabId: string;
  componentSnapshotId: string;
  webComponentSnapshotId?: string;
  controller: webview.WebviewController;
  uiContext: UIContext;
  pageUrl: string;
  pageTitle: string;
  initialSrc?: string;
  incognitoMode?: boolean;
  appearancePolicy?: WebAppearancePolicy;
  runtimeSecurityPolicy?: BrowserWebRuntimeSecurityPolicy;
  documentStartScripts?: ScriptItem[];
  documentStartScriptKey?: string;
  documentEndScripts?: ScriptItem[];
  documentEndScriptKey?: string;
  userScriptNativeBridge?: Object;
  hostedNativeBridge?: Object;
  textSelectionMenu?: WebTextSelectionMenuController;
  videoTakeoverEnabled?: boolean;
  webVideoControllerBridge?: HostedWebVideoControllerBridge;
  forceEnableWebZoom?: boolean;
  textZoomRatio?: number;
  pullRefreshNestedScrollEnabled?: boolean;
  /** When false, only local HTML transport requests reach the interception callback. */
  networkInterceptEnabled?: boolean;
  callbacks: HostedWebNodeCallbacks;
}

const HOSTED_WEB_NODE_IDEAL_WIDTH: number = 390;
const HOSTED_WEB_NODE_IDEAL_HEIGHT: number = 844;
const HOSTED_WEB_BFCACHE_COORDINATOR: WebBackForwardCacheCoordinator = new WebBackForwardCacheCoordinator();
const HOSTED_WEB_NATIVE_BRIDGE_NAME: string = USER_SCRIPT_NATIVE_BRIDGE_NAME;
const PAGE_BEHAVIOR_NATIVE_BRIDGE_NAME: string = '__airaPageBehaviorNativeBridge';
const PAGE_BEHAVIOR_NATIVE_BRIDGE_METHODS: string[] = ['onSignal', 'isVideoTakeoverEnabled', 'requestPlayback'];
const HOSTED_WEB_NATIVE_BRIDGE_METHODS: string[] = [
  'request',
  'readValue',
  'openInTab',
  'abort',
  'installUserScript',
  'historyApiUrlChange',
  'pageChromeThemeSignal',
  'adBlockCosmeticQuery',
  'adBlockCosmeticHidden',
  'adBlockManualHidden',
  'linkTextSelectionChanged'
];
const HOSTED_WEB_VIDEO_NATIVE_BRIDGE_METHODS: string[] = HOSTED_WEB_NATIVE_BRIDGE_METHODS.concat([
  'webVideoEnterFullscreen',
  'webVideoExitFullscreen',
  'webVideoCast',
  'webVideoReadSystemControl',
  'webVideoSetSystemControl',
  'webVideoClose'
]);
const WEB_LINK_DRAG_SUPPRESSION_SCRIPT: string = `
(function () {
  document.addEventListener('dragstart', function (event) {
    var target = event.target;
    while (target && target !== document) {
      if (target.tagName === 'A' && target.href) {
        event.preventDefault();
        event.stopPropagation();
        return false;
      }
      target = target.parentNode;
    }
    return true;
  }, true);
})();
`;
const USER_SCRIPT_INSTALL_LINK_CAPTURE_SCRIPT: string = `
(function () {
  var installUrlPattern = /\\.user\\.js(?:[?#]|$)/i;
  function isGreasyForkHost() {
    var host = String(location.hostname || '').toLowerCase();
    return host === 'greasyfork.org' || host.endsWith('.greasyfork.org') ||
      host === 'sleazyfork.org' || host.endsWith('.sleazyfork.org');
  }
  function isUserScriptInstallUrl(value) {
    return installUrlPattern.test(String(value || ''));
  }
  function resolveHref(anchor) {
    if (!anchor) {
      return '';
    }
    return String(anchor.href || anchor.getAttribute('href') || '');
  }
  function findInstallLink(target) {
    while (target && target !== document) {
      if (target.tagName === 'A' && target.href) {
        var href = resolveHref(target);
        if (isUserScriptInstallUrl(href)) {
          return href;
        }
      }
      target = target.parentNode;
    }
    return '';
  }
  function openInstallUrl(href) {
    if (!href) {
      return false;
    }
    try {
      var bridge = window.__airaUserScriptNativeBridge;
      if (bridge && typeof bridge.installUserScript === 'function') {
        bridge.installUserScript(String(href));
        return true;
      }
    } catch (_error) {
    }
    window.location.href = href;
    return true;
  }
  function buildAiraManagerBridge() {
    return {
      isInstalled: function (_name, _namespace, callback) {
        if (typeof callback === 'function') {
          callback({ installed: false, version: null });
        }
      }
    };
  }
  function installGreasyForkManagerBridge() {
    if (!isGreasyForkHost()) {
      return;
    }
    try {
      var external = window.external || {};
      if (typeof external.Tampermonkey !== 'function') {
        external.Tampermonkey = function () {
          return buildAiraManagerBridge();
        };
      }
      window.external = external;
      return;
    } catch (_error) {
    }
    try {
      Object.defineProperty(window, 'external', {
        configurable: true,
        value: {
          Tampermonkey: function () {
            return buildAiraManagerBridge();
          }
        }
      });
    } catch (_error) {
    }
  }
  installGreasyForkManagerBridge();
  document.addEventListener('click', function (event) {
    var href = findInstallLink(event.target);
    if (!href) {
      return;
    }
    event.preventDefault();
    event.stopImmediatePropagation();
    openInstallUrl(href);
  }, true);
  document.addEventListener('submit', function (event) {
    var action = String(event.target && event.target.action || '');
    if (!isUserScriptInstallUrl(action)) {
      return;
    }
    event.preventDefault();
    event.stopImmediatePropagation();
    openInstallUrl(action);
  }, true);
})();
`;

// Constructed only when requested by a playing top document.
function buildPageBehaviorSignalScript(videoTakeoverEnabled: boolean): string {
  return `
(function () {
${videoTakeoverEnabled ? WEB_VIDEO_PLAYBACK_HEALTH_SCRIPT : ''}
${videoTakeoverEnabled ? MEDIA_DOCUMENT_POLICY_SCRIPT : ''}
  if (window.__airaPageBehaviorSignalInstalled === true) {
    try {
      if (typeof window.__airaPageBehaviorSignalForceSample === 'function') {
        window.__airaPageBehaviorSignalForceSample('reinjected');
      }
    } catch (_error) {
    }
    return;
  }
  window.__airaPageBehaviorSignalInstalled = true;
  var lastSignature = '';
  var notifyTimer = -1;
  var heartbeatTimer = -1;
  var bridgeRetryTimer = -1;
  var bridgeRetryCount = 0;
  var activation = typeof initialPlayback === 'undefined' ? null : initialPlayback;
  ${WEB_DOCUMENT_EDITS_SCRIPT}
  var editedFields = activation && activation.fields || [];
  var trackedMediaElements = [];
  var pageHidden = false;
${videoTakeoverEnabled ? `
  var videoGeometryTimer = -1;
  var videoDocumentEpoch = Date.now().toString(36);
  var nextVideoRuntimeSequence = 1;
  var videoRuntimeIdProperty = ${HOSTED_WEB_VIDEO_RUNTIME_ID_PROPERTY_LITERAL};
  var videoFullscreenRequestResultEvent = ${HOSTED_WEB_VIDEO_FULLSCREEN_REQUEST_RESULT_EVENT_LITERAL};
  var videoTimeUpdateSentAt = new WeakMap();
  var playedVideos = new WeakSet();
  var videoAllowed = false;
  var videoRoute = '';
  function refreshVideoPolicy() {
    videoAllowed = false;
    try {
      videoRoute = location.pathname;
      videoAllowed = window === window.top && isVideoTakeoverAllowed();
    } catch (_error) {}
  }

  function canReportVideo() {
    if (pageHidden || window.__airaVideoTakeoverDisabled) return false;
    if (videoRoute !== location.pathname) refreshVideoPolicy();
    return videoAllowed;
  }
` : ''}

${videoTakeoverEnabled ? `
  function resolveVideoRuntimeId(node) {
    try {
      if (!node || String(node.tagName || '').toLowerCase() !== 'video') {
        return '';
      }
      var existing = String(node[videoRuntimeIdProperty] || '');
      if (existing.length > 0) {
        return existing;
      }
      var runtimeId = videoDocumentEpoch + ':' + String(nextVideoRuntimeSequence++);
      node[videoRuntimeIdProperty] = runtimeId;
      return runtimeId;
    } catch (_error) {
      return '';
    }
  }

  function resolveVideoFullscreenCapability(node) {
    try {
      if (!node || String(node.tagName || '').toLowerCase() !== 'video') {
        return 'none';
      }
      if (typeof node.requestFullscreen === 'function' ||
          typeof node.webkitRequestFullscreen === 'function' ||
          typeof node.mozRequestFullScreen === 'function' ||
          typeof node.msRequestFullscreen === 'function') {
        return 'standard';
      }
      if (typeof node.webkitEnterFullscreen === 'function' ||
          typeof node.webkitEnterFullScreen === 'function') {
        return 'webkit';
      }
    } catch (_error) {
    }
    return 'none';
  }

  function isVideoFullscreenActive(node) {
    try {
      if (!node || String(node.tagName || '').toLowerCase() !== 'video') {
        return false;
      }
      var ownerDocument = node.ownerDocument || document;
      var fullscreenElement = ownerDocument.fullscreenElement || ownerDocument.webkitFullscreenElement || null;
      return fullscreenElement === node || node.webkitDisplayingFullscreen === true;
    } catch (_error) {
      return false;
    }
  }

` : ''}
  function rememberMediaElement(node) {
    if (trackedMediaElements.indexOf(node) < 0) {
      if (trackedMediaElements.length >= 120) trackedMediaElements.shift();
      trackedMediaElements.push(node);
    }
  }

  function isMediaElementPlaying(node) {
    try {
      return !!node && node.paused === false && node.ended !== true && Number(node.readyState || 0) > 0;
    } catch (_error) {
      return false;
    }
  }

  function hasTrackedMediaElementPlaying() {
    trackedMediaElements = trackedMediaElements.filter(isMediaElementPlaying);
    return trackedMediaElements.length > 0;
  }

  function hasTrackedVideoElementPlaying() {
    try {
      for (var index = 0; index < trackedMediaElements.length; index += 1) {
        var node = trackedMediaElements[index];
        if (String(node && node.tagName || '').toLowerCase() === 'video' && isMediaElementPlaying(node)) {
          return true;
        }
      }
    } catch (_error) {
    }
    return false;
  }

  function buildSnapshot(reason) {
    var editing = hasEdits(editedFields);
    return {
      source: String(reason || 'sample'),
      timestamp: Date.now(),
      isScreenCapture: false,
      isMediaPlaying: hasTrackedMediaElementPlaying(),
      isVideoPlaying: hasTrackedVideoElementPlaying(),
      isUserEditing: editing
    };
  }

${videoTakeoverEnabled ? `
  function buildVideoPlaybackEvent(node, eventName, sourceEvent) {
    try {
      if (String(node && node.tagName || '').toLowerCase() !== 'video') {
        return null;
      }
      var rect = readVideoViewportRect(node);
      var requestDetail = sourceEvent && sourceEvent.detail && typeof sourceEvent.detail === 'object' ?
        sourceEvent.detail : null;
      return {
        eventName: String(eventName || ''),
        playbackHealth: readAiraVideoPlaybackHealth(node),
        runtimeId: resolveVideoRuntimeId(node),
        elementId: String(node.id || ''),
        source: String(node.currentSrc || node.src || ''),
        fullscreenCapability: resolveVideoFullscreenCapability(node),
        fullscreenActive: isVideoFullscreenActive(node),
        fullscreenAttemptId: requestDetail && Number.isFinite(Number(requestDetail.attemptId)) ?
          Number(requestDetail.attemptId) : 0,
        fullscreenRequestStatus: requestDetail ? String(requestDetail.status || '') : '',
        muted: node.muted === true || Number(node.volume || 0) <= 0,
        paused: node.paused !== false,
        ended: node.ended === true,
        seeking: node.seeking === true,
        readyState: Number.isFinite(Number(node.readyState)) ? Math.max(0, Number(node.readyState)) : 0,
        networkState: Number.isFinite(Number(node.networkState)) ? Math.max(0, Number(node.networkState)) : 0,
        visible: isVideoVisible(node, rect),
        rect: rect,
        viewportWidth: Math.max(1, Number(window.innerWidth || document.documentElement.clientWidth || 1)),
        viewportHeight: Math.max(1, Number(window.innerHeight || document.documentElement.clientHeight || 1)),
        videoWidth: Number.isFinite(Number(node.videoWidth)) ? Math.max(0, Number(node.videoWidth)) : 0,
        videoHeight: Number.isFinite(Number(node.videoHeight)) ? Math.max(0, Number(node.videoHeight)) : 0,
        currentTime: Number.isFinite(Number(node.currentTime)) ? Number(node.currentTime) : 0,
        duration: Number.isFinite(Number(node.duration)) ? Number(node.duration) : 0
      };
    } catch (_error) {
      return null;
    }
  }

  function readVideoViewportRect(node) {
    try {
      var sourceRect = node.getBoundingClientRect();
      var left = Number(sourceRect.left || 0);
      var top = Number(sourceRect.top || 0);
      var width = Math.max(0, Number(sourceRect.width || 0));
      var height = Math.max(0, Number(sourceRect.height || 0));
      var ownerView = node.ownerDocument && node.ownerDocument.defaultView;
      var depth = 0;
      while (ownerView && ownerView !== window && depth < 4) {
        var frame = ownerView.frameElement;
        if (!frame || typeof frame.getBoundingClientRect !== 'function') {
          break;
        }
        var frameRect = frame.getBoundingClientRect();
        if (Number(frameRect.width || 0) < 2 || Number(frameRect.height || 0) < 2) {
          return { x: 0, y: 0, width: 0, height: 0 };
        }
        var layoutWidth = Math.max(1, Number(frame.offsetWidth || frame.clientWidth || frameRect.width || 1));
        var layoutHeight = Math.max(1, Number(frame.offsetHeight || frame.clientHeight || frameRect.height || 1));
        var frameScaleX = Math.max(0.01, Number(frameRect.width || 0) / layoutWidth);
        var frameScaleY = Math.max(0.01, Number(frameRect.height || 0) / layoutHeight);
        left = Number(frameRect.left || 0) + Number(frame.clientLeft || 0) * frameScaleX + left * frameScaleX;
        top = Number(frameRect.top || 0) + Number(frame.clientTop || 0) * frameScaleY + top * frameScaleY;
        width *= frameScaleX;
        height *= frameScaleY;
        ownerView = frame.ownerDocument && frame.ownerDocument.defaultView;
        depth += 1;
      }
      return {
        x: Number.isFinite(left) ? left : 0,
        y: Number.isFinite(top) ? top : 0,
        width: Number.isFinite(width) ? width : 0,
        height: Number.isFinite(height) ? height : 0
      };
    } catch (_error) {
      return { x: 0, y: 0, width: 0, height: 0 };
    }
  }

  function isVideoVisible(node, rect) {
    try {
      if (!rect || rect.width < 2 || rect.height < 2) {
        return false;
      }
      var viewportWidth = Math.max(1, Number(window.innerWidth || document.documentElement.clientWidth || 1));
      var viewportHeight = Math.max(1, Number(window.innerHeight || document.documentElement.clientHeight || 1));
      if (rect.x + rect.width <= 0 || rect.y + rect.height <= 0 ||
          rect.x >= viewportWidth || rect.y >= viewportHeight) {
        return false;
      }
      var ownerView = node.ownerDocument && node.ownerDocument.defaultView;
      var style = ownerView && typeof ownerView.getComputedStyle === 'function' ? ownerView.getComputedStyle(node) : null;
      if (style && (style.display === 'none' || style.visibility === 'hidden' ||
          Number.parseFloat(style.opacity || '1') <= 0.02)) {
        return false;
      }
      return true;
    } catch (_error) {
      return false;
    }
  }

  function sendVideoPlaybackEvent(node, eventName, sourceEvent) {
    try {
      // A login form can appear without a URL change. Check only on a report,
      // after frequent timeupdate notifications have been throttled.
      if (!canReportVideo() || !isVideoTakeoverAllowed()) return;
      var videoEvent = buildVideoPlaybackEvent(node, eventName, sourceEvent);
      if (!videoEvent) {
        return;
      }
      var snapshot = buildSnapshot('video_' + String(eventName || 'event'));
      snapshot.videoEvent = videoEvent;
      sendSnapshot(snapshot, true);
    } catch (_error) {
    }
  }

  function sendVideoTimeUpdateIfDue(node) {
    try {
      if (!isMediaElementPlaying(node)) {
        return;
      }
      var now = Date.now();
      var lastSentAt = Number(videoTimeUpdateSentAt.get(node) || 0);
      if (now - lastSentAt < 500) {
        return;
      }
      videoTimeUpdateSentAt.set(node, now);
      sendVideoPlaybackEvent(node, 'timeupdate');
    } catch (_error) {
    }
  }

  function sendPlayingVideoGeometry(reason) {
    var sent = 0;
    try {
      trackedMediaElements.forEach(function (node) {
        if (sent >= 8 || String(node && node.tagName || '').toLowerCase() !== 'video' ||
            !isMediaElementPlaying(node)) {
          return;
        }
        sendVideoPlaybackEvent(node, reason || 'geometry');
        sent += 1;
      });
    } catch (_error) {
    }
  }

  function scheduleVideoGeometryRefresh(reason) {
    if (!canReportVideo() || !hasTrackedVideoElementPlaying()) return;
    if (videoGeometryTimer >= 0) {
      clearTimeout(videoGeometryTimer);
    }
    videoGeometryTimer = setTimeout(function () {
      videoGeometryTimer = -1;
      try {
        window.requestAnimationFrame(function () {
          sendPlayingVideoGeometry(reason);
        });
      } catch (_error) {
        sendPlayingVideoGeometry(reason);
      }
    }, 80);
  }

  function installVideoGeometryListeners(doc) {
    if (!doc) {
      return;
    }
    try {
      if (doc.__airaPageBehaviorVideoGeometryTracked === true) {
        return;
      }
      doc.__airaPageBehaviorVideoGeometryTracked = true;
      doc.addEventListener('scroll', function () {
        scheduleVideoGeometryRefresh('geometry_scroll');
      }, true);
      ['fullscreenchange', 'webkitfullscreenchange'].forEach(function (eventName) {
        doc.addEventListener(eventName, function () {
          try {
            var fullscreenElement = doc.fullscreenElement || doc.webkitFullscreenElement || null;
            if (String(fullscreenElement && fullscreenElement.tagName || '').toLowerCase() === 'video') {
              sendVideoPlaybackEvent(fullscreenElement, eventName);
            }
          } catch (_fullscreenError) {
          }
        }, true);
      });
      var view = doc.defaultView;
      if (!view || typeof view.addEventListener !== 'function') {
        return;
      }
      view.addEventListener('resize', function () {
        scheduleVideoGeometryRefresh('geometry_resize');
      }, true);
      view.addEventListener('orientationchange', function () {
        scheduleVideoGeometryRefresh('geometry_orientation');
      }, true);
    } catch (_error) {
    }
  }

` : ''}
  function buildSignature(snapshot) {
    return [
      snapshot.isScreenCapture ? 'screen' : 'noScreen',
      snapshot.isMediaPlaying ? 'media' : 'noMedia',
      snapshot.isVideoPlaying ? 'video' : 'noVideo',
      snapshot.isUserEditing ? 'editing' : 'noEditing'
    ].join('|');
  }

  function sendSnapshot(snapshot, force) {
    try {
${videoTakeoverEnabled ? `
      if (snapshot.videoEvent && !canReportVideo()) return;
` : ''}
      var signature = buildSignature(snapshot);
      if (force !== true && signature === lastSignature) {
        syncHeartbeat(snapshot);
        return;
      }
      var bridge = window.__airaPageBehaviorNativeBridge;
      if (bridge && typeof bridge.onSignal === 'function') {
        bridge.onSignal(JSON.stringify(snapshot));
        lastSignature = signature;
        bridgeRetryCount = 0;
        if (bridgeRetryTimer >= 0) {
          clearTimeout(bridgeRetryTimer);
          bridgeRetryTimer = -1;
        }
        syncHeartbeat(snapshot);
        return;
      }
      if (bridgeRetryTimer < 0 && bridgeRetryCount < 12) {
        bridgeRetryCount += 1;
        bridgeRetryTimer = setTimeout(function () {
          bridgeRetryTimer = -1;
          sendSnapshot(snapshot, force);
        }, 160);
      }
    } catch (_error) {
    }
  }

${videoTakeoverEnabled ? `
  function shouldRecoverPlayingVideoIdentity(reason) {
    var source = String(reason || '');
    return source === 'heartbeat' || source === 'reinjected' || source === 'install' || source === 'pageshow' ||
      source === 'visibility' || source === 'dom_ready';
  }

` : ''}
  function notify(reason, force) {
    if (pageHidden) return;
    var snapshot = buildSnapshot(reason);
${videoTakeoverEnabled ? `
    if (snapshot.isVideoPlaying && canReportVideo() && shouldRecoverPlayingVideoIdentity(reason)) {
      sendPlayingVideoGeometry('playing');
    }
` : ''}
    sendSnapshot(snapshot, force === true);
  }

  window.__airaPageBehaviorSignalForceSample = function (reason) {
    notify(String(reason || 'external'), true);
  };

  function schedule(reason, delayMs) {
    var delay = typeof delayMs === 'number' ? delayMs : 80;
    if (notifyTimer >= 0) {
      clearTimeout(notifyTimer);
    }
    notifyTimer = setTimeout(function () {
      notifyTimer = -1;
      notify(reason, false);
    }, delay);
  }

  function syncHeartbeat(snapshot) {
    var active = snapshot.isScreenCapture || snapshot.isMediaPlaying || snapshot.isUserEditing;
    if (typeof snapshot.isPictureInPicture === 'boolean') return;
    if (!active) {
      if (heartbeatTimer >= 0) {
        clearTimeout(heartbeatTimer);
        heartbeatTimer = -1;
      }
      return;
    }
    if (heartbeatTimer >= 0) {
      return;
    }
    heartbeatTimer = setTimeout(function () {
      heartbeatTimer = -1;
      notify('heartbeat', true);
    }, 5000);
  }

  var pictureInPictureActive = false;
  var pictureInPictureEnterSource = ${HOSTED_WEB_PICTURE_IN_PICTURE_ENTER_SOURCE_LITERAL};
  var pictureInPictureLeaveSource = ${HOSTED_WEB_PICTURE_IN_PICTURE_LEAVE_SOURCE_LITERAL};
  var pictureInPictureWebkitEnterSource = ${HOSTED_WEB_PICTURE_IN_PICTURE_WEBKIT_ENTER_SOURCE_LITERAL};
  var pictureInPictureWebkitLeaveSource = ${HOSTED_WEB_PICTURE_IN_PICTURE_WEBKIT_LEAVE_SOURCE_LITERAL};
  var pictureInPicturePageHideSource = ${HOSTED_WEB_PICTURE_IN_PICTURE_PAGEHIDE_SOURCE_LITERAL};

  function readPictureInPictureElement() {
    try {
      return document.pictureInPictureElement || document.webkitPictureInPictureElement || null;
    } catch (_error) {
      return null;
    }
  }

  function reportPictureInPicture(active, reason) {
    var next = active === true;
    if (pictureInPictureActive === next) {
      return;
    }
    pictureInPictureActive = next;
    sendSnapshot({
      source: String(reason || (next ? pictureInPictureEnterSource : pictureInPictureLeaveSource)),
      timestamp: Date.now(),
      isPictureInPicture: next
    }, true);
  }

  function bindPictureInPictureSignal(doc) {
    if (!doc || doc.__airaPictureInPictureSignalBound === true) {
      return;
    }
    try {
      doc.__airaPictureInPictureSignalBound = true;
      doc.addEventListener('enterpictureinpicture', function () {
        reportPictureInPicture(true, pictureInPictureEnterSource);
      }, true);
      doc.addEventListener('leavepictureinpicture', function () {
        reportPictureInPicture(false, pictureInPictureLeaveSource);
      }, true);
      doc.addEventListener('webkitpresentationmodechanged', function (event) {
        var node = event && event.target;
        var mode = String(node && node.webkitPresentationMode || '');
        if (mode === 'picture-in-picture') {
          reportPictureInPicture(true, pictureInPictureWebkitEnterSource);
          return;
        }
        if (pictureInPictureActive && !readPictureInPictureElement()) {
          reportPictureInPicture(false, pictureInPictureWebkitLeaveSource);
        }
      }, true);
    } catch (_error) {
    }
  }

  function notifyPageHide() {
    pageHidden = true;
    if (pictureInPictureActive && !readPictureInPictureElement()) {
      reportPictureInPicture(false, pictureInPicturePageHideSource);
    }
    if (notifyTimer >= 0) clearTimeout(notifyTimer);
    if (bridgeRetryTimer >= 0) clearTimeout(bridgeRetryTimer);
    if (heartbeatTimer >= 0) clearTimeout(heartbeatTimer);
    notifyTimer = bridgeRetryTimer = heartbeatTimer = -1;
${videoTakeoverEnabled ? `
    if (videoGeometryTimer >= 0) clearTimeout(videoGeometryTimer);
    videoGeometryTimer = -1;
` : ''}
    sendSnapshot({
      source: 'pagehide',
      timestamp: Date.now(),
      isScreenCapture: false,
      isMediaPlaying: false,
      isVideoPlaying: false,
      isUserEditing: false
    }, true);
  }

  // Capture reaches dynamically inserted media before its first play listener. One listener
  // per event replaces the subtree observer and per-element listeners.
  var mediaEvents = ['play', 'playing', 'pause', 'ended', 'emptied', 'abort', 'error'];
${videoTakeoverEnabled ? `
  if (window === window.top && isVideoTakeoverAllowed()) {
    mediaEvents.push('timeupdate', 'waiting', 'stalled', 'seeking', 'seeked', 'volumechange', 'ratechange',
      'fullscreenerror', 'webkitfullscreenerror', videoFullscreenRequestResultEvent,
      'webkitbeginfullscreen', 'webkitendfullscreen');
  }
` : ''}
  mediaEvents.forEach(function (eventName) {
    document.addEventListener(eventName, function (event) {
      var node = event.target;
      var tag = String(node && node.tagName || '').toLowerCase();
      if (pageHidden || (tag !== 'audio' && tag !== 'video')) return;
      var start = eventName === 'play' || eventName === 'playing';
      var stop = eventName === 'pause' || eventName === 'ended' || eventName === 'emptied' ||
        eventName === 'abort' || eventName === 'error';
      if (start) rememberMediaElement(node);
      else if (trackedMediaElements.indexOf(node) < 0${videoTakeoverEnabled ? ' && !playedVideos.has(node)' : ''}) return;
      if (start || stop) schedule('media_' + eventName, 40);
${videoTakeoverEnabled ? `
      if (tag !== 'video') return;
      if (start) refreshVideoPolicy();
      if (!canReportVideo()) return;
      if (start) {
        playedVideos.add(node);
        installVideoGeometryListeners(document);
      }
      if (eventName === 'timeupdate') sendVideoTimeUpdateIfDue(node);
      else sendVideoPlaybackEvent(node, eventName, event);
` : ''}
    }, true);
  });

  // A fallback injection may arrive after play. Check only the two native tag collections
  // once in that case. Normal document-start installs need no initial DOM walk.
  function recoverExistingPlayback() {
    ['audio', 'video'].forEach(function (tag) {
      var elements = document.getElementsByTagName(tag);
      var limit = Math.min(elements.length, 120);
      for (var index = 0; index < limit; index++) {
        if (isMediaElementPlaying(elements[index])) rememberMediaElement(elements[index]);
      }
    });
${videoTakeoverEnabled ? `
    if (hasTrackedVideoElementPlaying()) {
      refreshVideoPolicy();
      if (canReportVideo()) installVideoGeometryListeners(document);
    }
` : ''}
  }
  if (document.readyState !== 'loading') recoverExistingPlayback();

  function updateEdits(event) {
    var previous = editedFields.length > 0;
    if (previous !== hasEdits(editedFields, event)) schedule('editing_' + event.type, 40);
  }
  document.addEventListener('input', updateEdits, true);
  document.addEventListener('reset', updateEdits, true);
  document.addEventListener('visibilitychange', function () {
    schedule('visibility', 80);
  }, true);
  window.addEventListener('pageshow', function (event) {
    pageHidden = false;
    if (event && event.persisted) recoverExistingPlayback();
    schedule('pageshow', 80);
  }, true);
  window.addEventListener('pagehide', notifyPageHide, true);
  bindPictureInPictureSignal(document);
  if (activation && activation.media) {
    rememberMediaElement(activation.media);
${videoTakeoverEnabled ? `
    if (String(activation.media.tagName).toLowerCase() === 'video') {
      refreshVideoPolicy();
      if (canReportVideo()) {
        playedVideos.add(activation.media);
        installVideoGeometryListeners(document);
        sendVideoPlaybackEvent(activation.media, 'playing', null);
      }
    }
` : ''}
    if (readPictureInPictureElement()) reportPictureInPicture(true, pictureInPictureEnterSource);
    activation = null;
  }
  schedule('install', 160);
  document.addEventListener('DOMContentLoaded', function () {
    schedule('dom_ready', 80);
  }, { once: true });
})();
`;
}

let basicPlaybackScript: string = '';
let videoPlaybackScript: string = '';

function playbackRuntime(video: boolean): string {
  if (video && AIRA_VIDEO_TAKEOVER_ENABLED) {
    if (videoPlaybackScript.length === 0) videoPlaybackScript = buildPageBehaviorSignalScript(true);
    return videoPlaybackScript;
  }
  if (basicPlaybackScript.length === 0) basicPlaybackScript = buildPageBehaviorSignalScript(false);
  return basicPlaybackScript;
}

class HostedWebNodeNoopUserScriptBridge {
  request(_payloadJson: string): void {
  }

  readValue(_payloadJson: string): string {
    return '{"success":false,"error":"userscript-bridge-unavailable"}';
  }

  openInTab(_payloadJson: string): void {
  }

  abort(_requestId: string): void {
  }

  installUserScript(_url: string): void {
  }
}

const HOSTED_WEB_NODE_NOOP_USER_SCRIPT_BRIDGE: HostedWebNodeNoopUserScriptBridge =
  new HostedWebNodeNoopUserScriptBridge();

class HostedWebNodePageBehaviorBridge {
  videoTakeoverEnabled: boolean = false;

  isVideoTakeoverEnabled(): boolean {
    return this.videoTakeoverEnabled;
  }

  private signalHandler: ((payloadJson: string) => void) | undefined;
  private playbackHandler?: (ticket: string) => void;

  requestPlayback(ticket: string): void {
    if (typeof ticket === 'string' && /^[a-z0-9]{1,16}-[a-z0-9]{1,20}$/.test(ticket)) {
      this.playbackHandler?.(ticket);
    }
  }

  bind(signalHandler: (payloadJson: string) => void, playbackHandler: (ticket: string) => void): void {
    this.signalHandler = signalHandler;
    this.playbackHandler = playbackHandler;
  }

  unbind(): void {
    this.signalHandler = undefined;
    this.playbackHandler = undefined;
    this.videoTakeoverEnabled = false;
  }

  onSignal(payloadJson: string): void {
    this.signalHandler?.(payloadJson);
  }
}

class HostedWebNodeNativeBridge {
  private tabId: string = '';
  private controller: webview.WebviewController | undefined;
  private userScriptRuntimeBridge: Object = HOSTED_WEB_NODE_NOOP_USER_SCRIPT_BRIDGE;
  private callbacks: HostedWebNodeCallbacks | undefined;
  private webVideoRuntimeBridge: HostedWebVideoControllerBridge | undefined;

  bind(config: HostedWebNodeConfig, videoEnabled: boolean = false): void {
    this.tabId = config.tabId;
    this.controller = config.controller;
    this.userScriptRuntimeBridge = config.userScriptNativeBridge ?? HOSTED_WEB_NODE_NOOP_USER_SCRIPT_BRIDGE;
    this.callbacks = config.callbacks;
    this.webVideoRuntimeBridge = videoEnabled ? config.webVideoControllerBridge : undefined;
  }

  disableVideoTakeover(): void {
    this.webVideoRuntimeBridge = undefined;
  }

  unbind(): void {
    this.tabId = '';
    this.controller = undefined;
    this.userScriptRuntimeBridge = HOSTED_WEB_NODE_NOOP_USER_SCRIPT_BRIDGE;
    this.callbacks = undefined;
    this.webVideoRuntimeBridge = undefined;
  }

  request(payloadJson: string): void {
    const bridge = this.userScriptRuntimeBridge as HostedWebNodeNoopUserScriptBridge;
    bridge.request(payloadJson);
  }

  readValue(payloadJson: string): string {
    const bridge = this.userScriptRuntimeBridge as HostedWebNodeNoopUserScriptBridge;
    return bridge.readValue(payloadJson);
  }

  openInTab(payloadJson: string): void {
    const bridge = this.userScriptRuntimeBridge as HostedWebNodeNoopUserScriptBridge;
    bridge.openInTab(payloadJson);
  }

  abort(payloadJson: string): void {
    const bridge = this.userScriptRuntimeBridge as HostedWebNodeNoopUserScriptBridge;
    bridge.abort(payloadJson);
  }

  installUserScript(url: string): void {
    this.callbacks?.onUserScriptInstallRequest(this.tabId, url);
  }

  historyApiUrlChange(payloadJson: string): void {
    this.callbacks?.onHistoryApiUrlChange(this.tabId, payloadJson);
  }

  pageChromeThemeSignal(payloadJson: string): void {
    this.callbacks?.onPageChromeThemeSignal(this.tabId, payloadJson);
  }

  adBlockCosmeticQuery(payloadJson: string): string {
    const controller = this.controller;
    if (controller === undefined || this.tabId.length === 0 ||
      this.callbacks?.onAdBlockCosmeticQuery === undefined) {
      return '';
    }
    try {
      // Read the calling frame synchronously: tab state can still name the URL before a redirect.
      // Page-provided URLs are never authority for native rule selection.
      const frameUrl = controller.getLastJavascriptProxyCallingFrameUrl().trim();
      if (frameUrl.length === 0) {
        return '';
      }
      return this.callbacks.onAdBlockCosmeticQuery(this.tabId, frameUrl, payloadJson);
    } catch (_error) {
      return '';
    }
  }

  adBlockCosmeticHidden(payloadJson: string): void {
    this.callbacks?.onAdBlockCosmeticHidden(this.tabId, payloadJson);
  }

  adBlockManualHidden(payloadJson: string): void {
    this.callbacks?.onAdBlockManualHidden(this.tabId, payloadJson);
  }

  linkTextSelectionChanged(payloadJson: string): void {
    this.callbacks?.onLinkTextSelectionChanged?.(this.tabId, payloadJson);
  }

  webVideoEnterFullscreen(payloadJson: string = '{}'): void {
    hilog.info(
      HOSTED_WEB_NODE_LOG_DOMAIN,
      HOSTED_WEB_NODE_LOG_TAG,
      'web_video_fullscreen_bridge tab=%{public}s payloadLength=%{public}d',
      this.tabId,
      payloadJson.length
    );
    this.webVideoRuntimeBridge?.enterFullscreen(this.tabId, payloadJson);
  }

  webVideoExitFullscreen(): void {
    this.webVideoRuntimeBridge?.exitFullscreen(this.tabId);
  }

  webVideoCast(payloadJson: string): void {
    hilog.info(
      HOSTED_WEB_NODE_LOG_DOMAIN,
      HOSTED_WEB_NODE_LOG_TAG,
      'web_video_cast_bridge tab=%{public}s payloadLength=%{public}d',
      this.tabId,
      payloadJson.length
    );
    this.webVideoRuntimeBridge?.cast(this.tabId, payloadJson);
  }

  webVideoReadSystemControl(kind: string): string {
    return this.webVideoRuntimeBridge?.readSystemControl(this.tabId, kind) ?? '{}';
  }

  webVideoSetSystemControl(payloadJson: string): string {
    return this.webVideoRuntimeBridge?.setSystemControl(this.tabId, payloadJson) ?? '{}';
  }

  webVideoClose(): void {
    this.webVideoRuntimeBridge?.close(this.tabId);
  }
}

const HOSTED_WEB_NODE_NOOP_NATIVE_BRIDGE: HostedWebNodeNativeBridge = new HostedWebNodeNativeBridge();

function enableWholeWebPageDrawingForPreviews(): void {
  try {
    webview.WebviewController.enableWholeWebPageDrawing();
  } catch (_error) {
  }
}

enableWholeWebPageDrawingForPreviews();

function resolveHostedWebAppearancePolicy(config: HostedWebNodeConfig): WebAppearancePolicy {
  return resolveWebAppearancePolicy(config.appearancePolicy);
}

function buildHostedWebDocumentStartScripts(config: HostedWebNodeConfig): ScriptItem[] {
  // Leave the site's color-scheme intact. Declaring dark support on its
  // behalf makes ArkWeb skip the forced conversion requested by the Web node.
  return buildWebDocumentStartPlan({
    interaction: WEB_LINK_DRAG_SUPPRESSION_SCRIPT,
    installLinks: USER_SCRIPT_INSTALL_LINK_CAPTURE_SCRIPT,
    supplied: config.documentStartScripts ?? []
  });
}

function buildHostedWebDocumentEndScripts(config: HostedWebNodeConfig): ScriptItem[] {
  return config.documentEndScripts ?? [];
}

function buildHostedWebDocumentScriptSignature(config: HostedWebNodeConfig): string {
  const startSignature = buildHostedWebDocumentStartScripts(config)
    .map((item: ScriptItem): string => {
      const rules = (item.scriptRules ?? []).join('|');
      const script = String(item.script ?? '')
        .replace(/var __airaNativeBridgeToken = "(?:\\.|[^"\\])*";/g, 'var __airaNativeBridgeToken = "";');
      return `${rules}\n${script}`;
    })
    .join('\n---aira-document-start-item---\n');
  const endSignature = buildHostedWebDocumentEndScripts(config)
    .map((item: ScriptItem): string => {
      const rules = (item.scriptRules ?? []).join('|');
      const script = String(item.script ?? '')
        .replace(/var __airaNativeBridgeToken = "(?:\\.|[^"\\])*";/g, 'var __airaNativeBridgeToken = "";');
      return `${rules}\n${script}`;
    })
    .join('\n---aira-document-end-item---\n');
  return `${startSignature}\n---aira-document-lifecycle---\n${endSignature}`;
}

function buildHostedWebDocumentScriptKey(config: HostedWebNodeConfig): string | undefined {
  if (config.documentStartScriptKey === undefined || config.documentEndScriptKey === undefined) {
    return undefined;
  }
  return [
    HOSTED_WEB_DOCUMENT_SCRIPT_KEY_VERSION,
    config.videoTakeoverEnabled === true ? 'video' : 'basic',
    config.documentStartScriptKey,
    config.documentEndScriptKey
  ].join('|');
}

function registerHostedWebNativeMediaObservation(config: HostedWebNodeConfig): void {
  const observationHandler = config.callbacks.onNativeMediaPlayerObserved;
  if (observationHandler === undefined) {
    return;
  }
  try {
    config.controller.onCreateNativeMediaPlayer((
      _handler: webview.NativeMediaPlayerHandler,
      mediaInfo: webview.MediaInfo
    ) => {
      observationHandler(config.tabId, mediaInfo);
      // Huawei's official example returns null when the app only observes the media
      // and ArkWeb should continue using its own player. The SDK declaration is non-null,
      // so keep the explicit cast until the declaration matches the documented contract.
      return null;
    });
  } catch (error) {
    hilog.warn(
      HOSTED_WEB_NODE_LOG_DOMAIN,
      HOSTED_WEB_NODE_LOG_TAG,
      'ArkWeb native media observation registration failed tab=%{public}s error=%{public}s',
      config.tabId,
      `${error}`
    );
  }
}

function configureHostedWebBackForwardCache(
  tabId: string,
  controller: webview.WebviewController,
  source: string,
  force: boolean = false
): void {
  const result = HOSTED_WEB_BFCACHE_COORDINATOR.applyControllerOptionsForTab(tabId, controller, source, force);
  hilog.info(
    HOSTED_WEB_NODE_LOG_DOMAIN,
    HOSTED_WEB_NODE_LOG_TAG,
    'ArkWeb BFCache %{public}s: %{public}s',
    result.configured ? 'configured' : 'skipped',
    result.message
  );
}

function applyHostedWebSafeBrowsing(config: HostedWebNodeConfig): void {
  try {
    config.controller.enableSafeBrowsing(config.runtimeSecurityPolicy?.safeBrowsingEnabled !== false);
  } catch (error) {
    hilog.warn(
      HOSTED_WEB_NODE_LOG_DOMAIN,
      HOSTED_WEB_NODE_LOG_TAG,
      'ArkWeb safe browsing configuration failed tab=%{public}s error=%{public}s',
      config.tabId,
      `${error}`
    );
  }
}

@Builder
function HostedWebNodeBuilder(config: HostedWebNodeConfig) {
  Stack() {
    Web({
      src: config.initialSrc ?? '',
      controller: config.controller,
      incognitoMode: config.incognitoMode === true
    })
      .id(config.webComponentSnapshotId ?? `${config.componentSnapshotId}-web`)
      .width('100%')
      .height('100%')
      .backgroundColor(resolveHostedWebAppearancePolicy(config).backgroundColor)
      .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
      .darkMode(resolveHostedWebAppearancePolicy(config).darkMode)
      .forceDarkAccess(resolveHostedWebAppearancePolicy(config).forceDarkAccess)
      .zoomAccess(true)
      .textZoomRatio(config.textZoomRatio ?? 100)
      .attributeModifier(new BrowserWebAttributeModifier({
        forceEnableWebZoom: config.forceEnableWebZoom
      }))
      .editMenuOptions({
        onCreateMenu: (menuItems: TextMenuItem[]): TextMenuItem[] => menuItems,
        onMenuItemClick: (menuItem: TextMenuItem, _textRange: TextRange): boolean =>
          config.textSelectionMenu?.handleMenuItemClick(menuItem) ?? false
      })
      .onTextSelectionChange((selectionText: string): void => {
        config.textSelectionMenu?.updateSelection(selectionText);
      })
      .onInterceptRequest((event: OnInterceptRequestEvent) => {
        // Bind directly: the attribute-modifier bridge reads a plain response object,
        // losing native WebResourceResponse fields and asynchronous readiness updates.
        if (config.networkInterceptEnabled === false &&
          !documentViewerHtmlFileTransport.isTransportUrl(event.request.getRequestUrl())) {
          return null;
        }
        return config.callbacks.onInterceptRequest(config.tabId, event);
      })
      .overScrollMode(OverScrollMode.NEVER)
      .nestedScroll(resolveHostedWebNestedScrollOptions(config.pullRefreshNestedScrollEnabled === true))
      .databaseAccess(true)
      .domStorageAccess(true)
      .javaScriptAccess(config.runtimeSecurityPolicy?.javaScriptEnabled !== false)
      .enableNativeMediaPlayer({
        enable: config.callbacks.onNativeMediaPlayerObserved !== undefined,
        shouldOverlay: true
      })
      .javaScriptProxy({
        object: config.hostedNativeBridge ?? HOSTED_WEB_NODE_NOOP_NATIVE_BRIDGE,
        name: HOSTED_WEB_NATIVE_BRIDGE_NAME,
        methodList: config.videoTakeoverEnabled === true ?
          HOSTED_WEB_VIDEO_NATIVE_BRIDGE_METHODS : HOSTED_WEB_NATIVE_BRIDGE_METHODS,
        controller: config.controller
      })
      .runJavaScriptOnDocumentStart(buildHostedWebDocumentStartScripts(config))
      .runJavaScriptOnDocumentEnd(buildHostedWebDocumentEndScripts(config))
      .multiWindowAccess(true)
      .allowWindowOpenMethod(true)
      .geolocationAccess(true)
      .onSafeBrowsingCheckResult((threatType: ThreatType) => {
        sharedBrowserSafeBrowsingThreatPresentationService.presentIfNeeded(
          config.uiContext,
          config.tabId,
          threatType
        );
      })
      .onControllerAttached(() => {
        const probeStartedAt = AiraLoadScrollJankProbe.beginUiTask('web_controller_attached');
        rememberRegularWebController(config.controller, config.incognitoMode === true);
        applyHostedWebSafeBrowsing(config);
        configureHostedWebBackForwardCache(config.tabId, config.controller, 'hosted_web_controller_attached', true);
        config.callbacks.onControllerAttached(config.tabId);
        AiraLoadScrollJankProbe.endUiTask('web_controller_attached', probeStartedAt);
      })
      .onRenderExited((event: OnRenderExitedEvent) => {
        config.callbacks.onRenderExited?.(config.tabId, event, config.controller);
      })
      .onPageVisible((event: OnPageVisibleEvent) => {
        const probeStartedAt = AiraLoadScrollJankProbe.beginUiTask('web_page_visible');
        configureHostedWebBackForwardCache(config.tabId, config.controller, 'hosted_web_page_visible');
        config.callbacks.onPageVisible(config.tabId, event);
        AiraLoadScrollJankProbe.endUiTask('web_page_visible', probeStartedAt);
      })
      .onPageBegin((event: OnPageBeginEvent) => {
        const probeStartedAt = AiraLoadScrollJankProbe.beginUiTask('web_page_begin');
        config.textSelectionMenu?.clearSelection();
        if (config.videoTakeoverEnabled === true && !isSensitiveMediaPage(event.url)) {
          registerHostedWebNativeMediaObservation(config);
        }
        config.callbacks.onPageBegin(config.tabId, event);
        AiraLoadScrollJankProbe.endUiTask('web_page_begin', probeStartedAt);
      })
      .onPageEnd((event: OnPageEndEvent) => {
        const probeStartedAt = AiraLoadScrollJankProbe.beginUiTask('web_page_end');
        hilog.info(
          HOSTED_WEB_NODE_LOG_DOMAIN,
          HOSTED_WEB_NODE_LOG_TAG,
          '[DEBUG-desktop-zoom-20260726] scale-probe page-end tab=%{public}s',
          config.tabId
        );
        config.callbacks.onPageEnd(config.tabId, event);
        AiraLoadScrollJankProbe.endUiTask('web_page_end', probeStartedAt);
      })
      .onLoadFinished(() => {
        const probeStartedAt = AiraLoadScrollJankProbe.beginUiTask('web_load_finished');
        config.callbacks.onLoadFinished(config.tabId);
        AiraLoadScrollJankProbe.endUiTask('web_load_finished', probeStartedAt);
      })
      .onProgressChange((event: OnProgressChangeEvent) => {
        config.callbacks.onProgressChange(config.tabId, event);
      })
      .onAudioStateChanged((event: OnAudioStateChangedEvent) => {
        config.callbacks.onAudioStateChanged?.(config.tabId, event.playing);
      })
      .onScaleChange((event: OnScaleChangeEvent) => {
        config.callbacks.onScaleChange?.(config.tabId, event);
      })
      .onScroll((event: OnScrollEvent) => {
        config.callbacks.onScroll(config.tabId, event);
      })
      .onTouch((event: TouchEvent) => {
        config.callbacks.onTouch(config.tabId, event);
      })
      .onNavigationEntryCommitted((details: LoadCommittedDetails) => {
        config.callbacks.onNavigationEntryCommitted(config.tabId, details);
      })
      .onTitleReceive((event: OnTitleReceiveEvent) => {
        config.callbacks.onTitleReceive(config.tabId, event);
      })
      .onFaviconReceived((event: OnFaviconReceivedEvent) => {
        config.callbacks.onFaviconReceived(config.tabId, event);
      })
      .onSearchResultReceive((event: OnSearchResultReceiveEvent) => {
        config.callbacks.onSearchResultReceive(config.tabId, event);
      })
      .onErrorReceive((event: OnErrorReceiveEvent) => {
        config.callbacks.onErrorReceive(config.tabId, event);
      })
      .onPermissionRequest((event: OnPermissionRequestEvent) => {
        config.callbacks.onPermissionRequest(config.tabId, event.request);
      })
      .onGeolocationShow((event: OnGeolocationShowEvent) => {
        config.callbacks.onGeolocationShow(config.tabId, event);
      })
      .onWindowNew((event: OnWindowNewEvent) => {
        config.callbacks.onWindowNew(config.tabId, event);
      })
      .onWindowExit(() => {
        config.callbacks.onWindowExit(config.tabId);
      })
      .onActivateContent(() => {
        config.callbacks.onActivateContent(config.tabId);
      })
      .onShowFileSelector((event: OnShowFileSelectorEvent) => {
        return config.callbacks.onShowFileSelector(config.tabId, event);
      })
      .onPrompt((event: OnPromptEvent) => {
        return config.callbacks.onPrompt(config.tabId, event);
      })
      .onConfirm((event: OnConfirmEvent) => {
        return config.callbacks.onConfirm(config.tabId, event);
      })
      .onAlert((event: OnAlertEvent) => {
        return config.callbacks.onAlert(config.tabId, event);
      })
      .onHttpAuthRequest((event: OnHttpAuthRequestEvent) => {
        return config.callbacks.onHttpAuthRequest(config.tabId, event);
      })
      .onSslErrorEvent((event: SslErrorEvent) => {
        config.callbacks.onSslErrorEvent(config.tabId, event);
      })
      .onLoadIntercept((event: OnLoadInterceptEvent) => {
        return config.callbacks.onLoadIntercept(config.tabId, event);
      })
      .onOverrideUrlLoading((request: WebResourceRequest) => {
        return config.callbacks.onOverrideUrlLoading(config.tabId, request);
      })
      .onDownloadStart((event: OnDownloadStartEvent) => {
        config.callbacks.onDownloadStart(config.tabId, event);
      })
      .onContextMenuShow((event: OnContextMenuShowEvent) => {
        return config.callbacks.onContextMenuShow(config.tabId, event, config.controller);
      })
      .onContextMenuHide(() => {
        config.callbacks.onContextMenuHide(config.tabId);
      })
      .onFullScreenEnter((event: FullScreenEnterEvent) => {
        config.callbacks.onFullScreenEnter(config.tabId, event);
      })
      .onFullScreenExit(() => {
        config.callbacks.onFullScreenExit(config.tabId);
      })
  }
    .id(config.componentSnapshotId)
    .width('100%')
    .height('100%')
    .backgroundColor(resolveHostedWebAppearancePolicy(config).backgroundColor)
}

const DISABLE_HOSTED_WEB_VIDEO_TAKEOVER_SCRIPT: string = `
(function () {
  window.__airaVideoTakeoverDisabled = true;
  delete window.__airaWebVideoControllerBridge;
  if (typeof window.__airaDisableMediaFrameProbe === 'function') window.__airaDisableMediaFrameProbe();
})();
`;

export function disableHostedWebVideoTakeover(controller: webview.WebviewController): void {
  try {
    void controller.runJavaScript(DISABLE_HOSTED_WEB_VIDEO_TAKEOVER_SCRIPT).catch((_error: Error) => {});
  } catch (_error) {
    // The native bridge is already disabled if the renderer is no longer attached.
  }
}

export class HostedWebNodeController extends NodeController {
  private readonly tabId: string;
  private readonly hostedNativeBridge: HostedWebNodeNativeBridge = new HostedWebNodeNativeBridge();
  private readonly textSelectionMenu: WebTextSelectionMenuController = new WebTextSelectionMenuController();
  private readonly pageBehaviorNativeBridge: HostedWebNodePageBehaviorBridge =
    new HostedWebNodePageBehaviorBridge();
  private builderNode: BuilderNode<[HostedWebNodeConfig]> | undefined;
  private rootNode: FrameNode | null = null;
  private webControllerAttached: boolean = false;
  private sensitiveDocument: boolean = false;
  private playbackTimer: number = -1;
  private playbackBlocked: boolean = false;
  private webController: webview.WebviewController | undefined;
  private pageBehaviorBridgeController: webview.WebviewController | undefined;
  private documentScriptSignature: string = '';
  private documentScriptIdentityUsesKey: boolean = false;
  private appearancePolicySignature: string = '';
  private runtimeSecurityPolicySignature: string = '';

  constructor(tabId: string, builderNode: BuilderNode<[HostedWebNodeConfig]> | undefined) {
    super();
    this.tabId = tabId;
    this.builderNode = builderNode;
  }

  makeNode(_uiContext: UIContext): FrameNode | null {
    return this.rootNode;
  }

  attachWeb(): boolean {
    if (this.builderNode === undefined) {
      return false;
    }
    const frameNode = this.builderNode.getFrameNode();
    if (frameNode === null || frameNode === undefined) {
      return false;
    }
    if (frameNode.getParent() !== null) {
      return false;
    }
    this.rootNode = frameNode;
    return true;
  }

  isAttached(): boolean {
    return this.rootNode !== null;
  }

  isWebControllerAttached(): boolean {
    return this.webControllerAttached;
  }

  ownsController(controller: webview.WebviewController): boolean {
    return this.webController === controller;
  }

  markWebControllerAttached(): void {
    this.webControllerAttached = true;
  }

  rememberWebController(controller: webview.WebviewController): void {
    if (this.webController === controller) {
      return;
    }
    this.releasePageBehaviorBridge();
    this.textSelectionMenu.clearSelection();
    this.webController = controller;
    this.webControllerAttached = false;
    this.sensitiveDocument = false;
    this.cancelPlaybackRequest();
    this.playbackBlocked = false;
  }

  bindTextSelectionMenu(config: HostedWebNodeConfig): WebTextSelectionMenuController {
    this.textSelectionMenu.bindSearch(config.callbacks.onSearchSelectedText === undefined ? undefined :
      (selectionText: string): void => {
        config.callbacks.onSearchSelectedText?.(config.tabId, selectionText);
      });
    return this.textSelectionMenu;
  }

  private revokeVideoBridge(): void {
    this.hostedNativeBridge.disableVideoTakeover();
    this.pageBehaviorNativeBridge.videoTakeoverEnabled = false;
  }

  // PageBegin can precede the tab model update. Revoke old native callbacks
  // before forwarding navigation, without injecting cleanup into a new document.
  beginDocument(url: string): void {
    this.playbackBlocked = isRestrictedWebDocument(url);
    if (this.playbackBlocked) this.cancelPlaybackRequest();
    this.sensitiveDocument = isSensitiveMediaPage(url);
    if (this.sensitiveDocument) {
      this.revokeVideoBridge();
    }
  }

  private cancelPlaybackRequest(): void {
    if (this.playbackTimer >= 0) clearTimeout(this.playbackTimer);
    this.playbackTimer = -1;
  }

  private requestPlayback(controller: webview.WebviewController, ticket: string): void {
    if (!this.ownsController(controller) || this.playbackBlocked || this.playbackTimer >= 0) return;
    // Leave the synchronous JS bridge before entering ArkWeb. The document ticket
    // fences late results even on a same-URL reload that kept the controller.
    this.playbackTimer = setTimeout((): void => {
      this.playbackTimer = -1;
      if (!this.ownsController(controller) || this.playbackBlocked) return;
      try {
        const source = buildPlaybackActivationScript(ticket, playbackRuntime(this.isVideoTakeoverEnabled()));
        void controller.runJavaScript(source).catch((): void => {});
      } catch (_) {}
    }, 0);
  }

  allowsVideoDocument(): boolean {
    return !this.sensitiveDocument;
  }

  disableVideoTakeover(): void {
    this.revokeVideoBridge();
    if (this.webController !== undefined && this.webControllerAttached) {
      disableHostedWebVideoTakeover(this.webController);
    }
  }

  isVideoTakeoverEnabled(): boolean {
    return this.pageBehaviorNativeBridge.videoTakeoverEnabled;
  }

  bindHostedNativeBridge(config: HostedWebNodeConfig, enabled: boolean): HostedWebNodeNativeBridge {
    if (!enabled && this.isVideoTakeoverEnabled()) {
      if (isSensitiveMediaPage(config.pageUrl)) {
        this.revokeVideoBridge();
      } else {
        this.disableVideoTakeover();
      }
    }
    this.pageBehaviorNativeBridge.videoTakeoverEnabled = enabled;
    this.hostedNativeBridge.bind(config, enabled);
    this.pageBehaviorNativeBridge.bind((payloadJson: string): void => {
      config.callbacks.onPageBehaviorSignal(config.tabId, payloadJson);
    }, (ticket: string): void => this.requestPlayback(config.controller, ticket));
    return this.hostedNativeBridge;
  }

  registerPageBehaviorBridge(controller: webview.WebviewController): void {
    if (this.pageBehaviorBridgeController === controller) {
      return;
    }
    this.releasePageBehaviorBridge();
    try {
      controller.deleteJavaScriptRegister(PAGE_BEHAVIOR_NATIVE_BRIDGE_NAME);
    } catch (_error) {
    }
    try {
      controller.registerJavaScriptProxy(
        this.pageBehaviorNativeBridge,
        PAGE_BEHAVIOR_NATIVE_BRIDGE_NAME,
        PAGE_BEHAVIOR_NATIVE_BRIDGE_METHODS
      );
      this.pageBehaviorBridgeController = controller;
    } catch (error) {
      hilog.warn(
        HOSTED_WEB_NODE_LOG_DOMAIN,
        HOSTED_WEB_NODE_LOG_TAG,
        'register page behavior native bridge failed tab=%{public}s message=%{public}s',
        this.tabId,
        String((error as Error)?.message ?? error ?? '')
      );
    }
  }

  private releasePageBehaviorBridge(): void {
    const controller = this.pageBehaviorBridgeController;
    this.pageBehaviorBridgeController = undefined;
    if (controller === undefined) {
      return;
    }
    try {
      controller.deleteJavaScriptRegister(PAGE_BEHAVIOR_NATIVE_BRIDGE_NAME);
    } catch (_error) {
    }
  }

  detachWeb(): void {
    this.rootNode = null;
  }

  setBuilderNode(builderNode: BuilderNode<[HostedWebNodeConfig]> | undefined): void {
    this.builderNode = builderNode;
    this.webControllerAttached = false;
  }

  needsDocumentStartScriptRebuild(config: HostedWebNodeConfig): boolean {
    const nextKey = buildHostedWebDocumentScriptKey(config);
    if (nextKey !== undefined) {
      return this.documentScriptSignature.length > 0 &&
        (!this.documentScriptIdentityUsesKey || this.documentScriptSignature !== nextKey);
    }
    if (this.documentScriptIdentityUsesKey) {
      return this.documentScriptSignature.length > 0;
    }
    const nextSignature = buildHostedWebDocumentScriptSignature(config);
    return this.documentScriptSignature.length > 0 && this.documentScriptSignature !== nextSignature;
  }

  rememberDocumentScripts(config: HostedWebNodeConfig): void {
    const nextKey = buildHostedWebDocumentScriptKey(config);
    this.documentScriptIdentityUsesKey = nextKey !== undefined;
    this.documentScriptSignature = nextKey ?? buildHostedWebDocumentScriptSignature(config);
  }

  rememberAppearancePolicy(config: HostedWebNodeConfig): void {
    this.appearancePolicySignature = buildHostedWebAppearancePolicySignature(config);
  }

  rememberRuntimeSecurityPolicy(config: HostedWebNodeConfig): void {
    this.runtimeSecurityPolicySignature = buildHostedWebRuntimeSecurityPolicySignature(config);
  }

  needsAppearancePolicyRebuild(config: HostedWebNodeConfig): boolean {
    const nextSignature = buildHostedWebAppearancePolicySignature(config);
    return this.appearancePolicySignature.length > 0 && this.appearancePolicySignature !== nextSignature;
  }

  needsRuntimeSecurityPolicyRebuild(config: HostedWebNodeConfig): boolean {
    const nextSignature = buildHostedWebRuntimeSecurityPolicySignature(config);
    return this.runtimeSecurityPolicySignature.length > 0 && this.runtimeSecurityPolicySignature !== nextSignature;
  }

  update(config: HostedWebNodeConfig): void {
    try {
      this.rememberWebController(config.controller);
      const shouldRebuild = this.needsAppearancePolicyRebuild(config) ||
        this.needsRuntimeSecurityPolicyRebuild(config);
      applyHostedWebSafeBrowsing(config);
      this.builderNode?.update(buildTrackedHostedWebNodeConfig(config, this));
      if (shouldRebuild) {
        this.rebuild();
      }
    } catch (_error) {
    }
  }

  dispose(): void {
    HOSTED_WEB_BFCACHE_COORDINATOR.removeTabId(this.tabId, this.webController);
    this.releasePageBehaviorBridge();
    this.cancelPlaybackRequest();
    this.pageBehaviorNativeBridge.unbind();
    this.hostedNativeBridge.unbind();
    this.textSelectionMenu.unbind();
    this.rootNode = null;
    this.webControllerAttached = false;
    this.webController = undefined;
    this.documentScriptSignature = '';
    this.documentScriptIdentityUsesKey = false;
    this.appearancePolicySignature = '';
    this.runtimeSecurityPolicySignature = '';
    this.builderNode?.dispose();
    this.builderNode = undefined;
  }
}

function buildHostedWebAppearancePolicySignature(config: HostedWebNodeConfig): string {
  const policy = resolveHostedWebAppearancePolicy(config);
  return [
    String(policy.darkMode),
    policy.forceDarkAccess ? 'forceDark' : 'noForceDark',
    policy.backgroundColor,
    policy.prefersDarkColorScheme ? 'prefersDark' : 'prefersLight'
  ].join('|');
}

function buildHostedWebRuntimeSecurityPolicySignature(config: HostedWebNodeConfig): string {
  const policy = config.runtimeSecurityPolicy;
  return policy?.javaScriptEnabled !== false ? 'javaScript' : 'noJavaScript';
}

function buildTrackedHostedWebNodeConfig(
  config: HostedWebNodeConfig,
  hostedController: HostedWebNodeController
): HostedWebNodeConfig {
  hostedController.rememberWebController(config.controller);
  hostedController.rememberDocumentScripts(config);
  hostedController.rememberAppearancePolicy(config);
  hostedController.rememberRuntimeSecurityPolicy(config);
  const videoEnabled = AIRA_VIDEO_TAKEOVER_ENABLED && config.videoTakeoverEnabled === true &&
    !isSensitiveMediaPage(config.pageUrl) && hostedController.allowsVideoDocument();
  const hostedNativeBridge = hostedController.bindHostedNativeBridge(config, videoEnabled);
  return {
    tabId: config.tabId,
    componentSnapshotId: config.componentSnapshotId,
    webComponentSnapshotId: config.webComponentSnapshotId,
    controller: config.controller,
    uiContext: config.uiContext,
    pageUrl: config.pageUrl,
    pageTitle: config.pageTitle,
    initialSrc: config.initialSrc,
    incognitoMode: config.incognitoMode === true,
    appearancePolicy: config.appearancePolicy,
    runtimeSecurityPolicy: config.runtimeSecurityPolicy,
    documentStartScripts: config.documentStartScripts,
    documentStartScriptKey: config.documentStartScriptKey,
    documentEndScripts: config.documentEndScripts,
    documentEndScriptKey: config.documentEndScriptKey,
    userScriptNativeBridge: config.userScriptNativeBridge,
    hostedNativeBridge: hostedNativeBridge,
    textSelectionMenu: hostedController.bindTextSelectionMenu(config),
    videoTakeoverEnabled: videoEnabled,
    webVideoControllerBridge: videoEnabled ? config.webVideoControllerBridge : undefined,
    forceEnableWebZoom: config.forceEnableWebZoom,
    textZoomRatio: config.textZoomRatio,
    pullRefreshNestedScrollEnabled: config.pullRefreshNestedScrollEnabled === true,
    networkInterceptEnabled: config.networkInterceptEnabled !== false,
    callbacks: {
      onControllerAttached: (tabId: string): void => {
        hostedController.markWebControllerAttached();
        hostedController.registerPageBehaviorBridge(config.controller);
        config.callbacks.onControllerAttached(tabId);
      },
      onPageVisible: config.callbacks.onPageVisible,
      onRenderExited: config.callbacks.onRenderExited,
      onPageBegin: (tabId: string, event: OnPageBeginEvent): void => {
        if (hostedController.ownsController(config.controller)) {
          hostedController.beginDocument(event.url);
        }
        config.callbacks.onPageBegin(tabId, event);
      },
      onPageEnd: config.callbacks.onPageEnd,
      onNativeMediaPlayerObserved: videoEnabled && config.callbacks.onNativeMediaPlayerObserved !== undefined ?
        (tabId: string, info: webview.MediaInfo): void => {
          if (hostedController.ownsController(config.controller) && hostedController.isVideoTakeoverEnabled()) {
            config.callbacks.onNativeMediaPlayerObserved?.(tabId, info);
          }
        } : undefined,
      onLoadFinished: config.callbacks.onLoadFinished,
      onProgressChange: config.callbacks.onProgressChange,
      onScroll: config.callbacks.onScroll,
      onTouch: config.callbacks.onTouch,
      onScaleChange: config.callbacks.onScaleChange,
      onNavigationEntryCommitted: (tabId: string, details: LoadCommittedDetails): void => {
        if (details.isMainFrame && hostedController.ownsController(config.controller)) {
          hostedController.beginDocument(details.url);
        }
        config.callbacks.onNavigationEntryCommitted(tabId, details);
      },
      onTitleReceive: config.callbacks.onTitleReceive,
      onFaviconReceived: config.callbacks.onFaviconReceived,
      onSearchResultReceive: config.callbacks.onSearchResultReceive,
      onSearchSelectedText: config.callbacks.onSearchSelectedText,
      onErrorReceive: config.callbacks.onErrorReceive,
      onPermissionRequest: config.callbacks.onPermissionRequest,
      onGeolocationShow: config.callbacks.onGeolocationShow,
      onWindowNew: config.callbacks.onWindowNew,
      onWindowExit: config.callbacks.onWindowExit,
      onActivateContent: config.callbacks.onActivateContent,
      onShowFileSelector: config.callbacks.onShowFileSelector,
      onPrompt: config.callbacks.onPrompt,
      onConfirm: config.callbacks.onConfirm,
      onAlert: config.callbacks.onAlert,
      onHttpAuthRequest: config.callbacks.onHttpAuthRequest,
      onSslErrorEvent: config.callbacks.onSslErrorEvent,
      onLoadIntercept: config.callbacks.onLoadIntercept,
      onInterceptRequest: config.callbacks.onInterceptRequest,
      onOverrideUrlLoading: config.callbacks.onOverrideUrlLoading,
      onDownloadStart: config.callbacks.onDownloadStart,
      onUserScriptInstallRequest: config.callbacks.onUserScriptInstallRequest,
      onHistoryApiUrlChange: config.callbacks.onHistoryApiUrlChange,
      onPageChromeThemeSignal: config.callbacks.onPageChromeThemeSignal,
      onPageBehaviorSignal: config.callbacks.onPageBehaviorSignal,
      onAdBlockCosmeticQuery: config.callbacks.onAdBlockCosmeticQuery,
      onAdBlockCosmeticHidden: config.callbacks.onAdBlockCosmeticHidden,
      onAdBlockManualHidden: config.callbacks.onAdBlockManualHidden,
      onContextMenuShow: config.callbacks.onContextMenuShow,
      onContextMenuHide: config.callbacks.onContextMenuHide,
      onLinkTextSelectionChanged: config.callbacks.onLinkTextSelectionChanged,
      onFullScreenEnter: config.callbacks.onFullScreenEnter,
      onFullScreenExit: config.callbacks.onFullScreenExit
    }
  };
}

function resolveHostedWebNestedScrollOptions(enabled: boolean): NestedScrollOptionsExt {
  if (!enabled) {
    return {
      scrollUp: NestedScrollMode.SELF_ONLY,
      scrollDown: NestedScrollMode.SELF_ONLY,
      scrollLeft: NestedScrollMode.SELF_ONLY,
      scrollRight: NestedScrollMode.SELF_ONLY
    };
  }
  return {
    scrollUp: NestedScrollMode.SELF_FIRST,
    scrollDown: NestedScrollMode.SELF_FIRST,
    scrollLeft: NestedScrollMode.SELF_ONLY,
    scrollRight: NestedScrollMode.SELF_ONLY
  };
}

export function createHostedWebNodeController(
  uiContext: UIContext,
  config: HostedWebNodeConfig
): HostedWebNodeController {
  enableWholeWebPageDrawingForPreviews();
  config.callbacks.onBeforeWebBuild?.(config.tabId);
  const hostedController = new HostedWebNodeController(config.tabId, undefined);
  const builderNode: BuilderNode<[HostedWebNodeConfig]> = new BuilderNode(uiContext, {
    selfIdealSize: {
      width: HOSTED_WEB_NODE_IDEAL_WIDTH,
      height: HOSTED_WEB_NODE_IDEAL_HEIGHT
    }
  });
  const trackedConfig = buildTrackedHostedWebNodeConfig(config, hostedController);
  builderNode.build(wrapBuilder<[HostedWebNodeConfig]>(HostedWebNodeBuilder), trackedConfig);
  hostedController.setBuilderNode(builderNode);
  return hostedController;
}
