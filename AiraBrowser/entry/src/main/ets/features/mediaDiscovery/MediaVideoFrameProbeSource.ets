import { MEDIA_DOCUMENT_POLICY_SCRIPT } from './MediaDocumentPolicyScript';
import { WEB_VIDEO_PLAYBACK_HEALTH_SCRIPT } from '../../services/video/WebVideoPlaybackDiagnosticsService';

// This source is compiled at build time. Keep the localization placeholder as an identifier.
export const MEDIA_VIDEO_FRAME_PROBE_SCRIPT: string = `
(function airaMediaVideoFrameProbeBootstrap() {
${MEDIA_DOCUMENT_POLICY_SCRIPT}
  if (!isVideoTakeoverAllowed()) return;
  if (window.__airaMediaVideoFrameProbeInstalled === true) {
    return;
  }
  window.__airaMediaVideoFrameProbeInstalled = true;
  var protocol = 'aira.media_frame_probe.v1';
  var sourceName = 'aira_frame_probe_v1';
  var channelKind = 'aira_media_frame_probe_v1';
  var frameHostProtocol = 'aira.media_frame_host.v1';
  var frameHostBridgeProperty = '__airaMediaVideoFrameHostBridgeV1';
  var maxFrameHostRelayDepth = 32;
  var mainFrame = isMainFrame();
  var suspended = false;
  var playback = null;
  var frameHost = null;
  var pendingChildren = null;

  function isMainFrame() {
    try {
      return window.top === window;
    } catch (_frameError) {
      return false;
    }
  }

  function refreshFramePolicy() {
    if (isVideoTakeoverAllowed()) return true;
    if (pendingChildren) pendingChildren.clear();
    if (playback) playback.clear();
    return false;
  }

  function readChannelSnapshot() {
    if (!window.__airaPageBehaviorNativeBridge) return null;
    var bridge = window.__airaUserScriptNativeBridge;
    var raw = bridge && typeof bridge.webVideoReadSystemControl === 'function'
      ? bridge.webVideoReadSystemControl(channelKind) : '';
    return raw ? JSON.parse(String(raw)) : null;
  }

  function directChild(source) {
    try {
      var limit = Math.min(window.frames.length, 128);
      for (var i = 0; i < limit; i++) if (window.frames[i] === source) return true;
    } catch (_) {}
    return false;
  }

  function validId(id) {
    return typeof id === 'string' && id.length <= 256 && id.trim().length > 0;
  }

  function validCommandNotice(id, channel, request) {
    return validId(id) && validId(channel) && validId(request) &&
      /^media-frame-command:[a-z0-9]+:[a-z0-9]+$/.test(request);
  }

  function validSignal(json) {
    if (typeof json !== 'string' || json.length > 131072) return false;
    try {
      var signal = JSON.parse(json);
      return signal && signal.protocol === protocol && signal.source === sourceName &&
        validId(signal.frameRuntimeId) && validId(signal.channelId) && validId(signal.frameControlKey) &&
        (signal.kind === 'ready' || signal.kind === 'video_event' || signal.kind === 'frame_ended');
    } catch (_) { return false; }
  }

  // A relay never starts playback. Only the immediate parent can reply to a
  // pending request, and only a registered frame can receive a host command.
  function onFrameMessage(event) {
    var payload = event.data;
    var source = event.source;
    if (!payload || !source || source === window || window.__airaVideoTakeoverDisabled ||
      (payload.protocol !== protocol && payload.protocol !== frameHostProtocol)) return;
    var id = payload.frameRuntimeId;
    if (!mainFrame && source === window.parent) {
      if (payload.protocol === protocol && payload.kind === 'disable') {
        disableFrameProbe();
        return;
      }
      if (suspended) return;
      if (payload.protocol === frameHostProtocol && payload.kind === 'command_available') {
        // A notice only identifies work held by the native queue. Never accept
        // commands, control keys or script text through a page message.
        if (!validCommandNotice(id, payload.channelId, payload.requestId) ||
          payload.script !== undefined || payload.frameControlKey !== undefined || payload.action !== undefined) return;
        if (playback && playback.notify(id, payload.channelId, payload.requestId)) return;
        if (frameHost) frameHost.notify(id, payload.channelId, payload.requestId);
        return;
      }
      if (payload.protocol === frameHostProtocol && payload.kind === 'execute_frame_host') {
        if (frameHost) frameHost.execute(payload);
        return;
      }
      if (payload.protocol !== protocol || payload.kind !== 'channel_response' ||
        !validId(id) || !validId(payload.channelId) || !refreshFramePolicy()) return;
      if (pendingChildren && pendingChildren.has(id)) {
        var child = pendingChildren.get(id);
        pendingChildren.delete(id);
        if (directChild(child)) {
          try { child.postMessage(payload, '*'); } catch (_) {}
        }
      } else if (playback) {
        playback.reply(id, payload.channelId);
      }
      return;
    }
    if (suspended || !directChild(source)) return;
    if (payload.protocol === frameHostProtocol) {
      if (payload.kind !== 'register_frame_host' || !validId(id) || !validId(payload.channelId) ||
        !Number.isInteger(payload.relayDepth) || payload.relayDepth < 0 ||
        payload.relayDepth >= maxFrameHostRelayDepth || !refreshFramePolicy()) return;
      if (!frameHost) frameHost = installFrameHostBridge();
      if (frameHost) frameHost.register(event);
      return;
    }
    if (payload.kind === 'channel_request') {
      if (!validId(id)) return;
    } else if (payload.kind !== 'signal_relay' || !validSignal(payload.payloadJson)) {
      return;
    }
    if (!refreshFramePolicy()) return;
    try {
      if (!mainFrame) {
        if (payload.kind === 'channel_request') {
          if (!pendingChildren) pendingChildren = new Map();
          if (pendingChildren.has(id) && pendingChildren.get(id) !== source) return;
          if (pendingChildren.size >= 64) pendingChildren.delete(pendingChildren.keys().next().value);
          pendingChildren.set(id, source);
        }
        window.parent.postMessage(payload, '*');
      } else if (payload.kind === 'signal_relay') {
        var signalBridge = window.__airaPageBehaviorNativeBridge;
        if (signalBridge && typeof signalBridge.onSignal === 'function') signalBridge.onSignal(payload.payloadJson);
      } else {
        var snapshot = readChannelSnapshot();
        if (!snapshot || !validId(snapshot.channelId)) return;
        source.postMessage({
          protocol: protocol, kind: 'channel_response', frameRuntimeId: id, channelId: snapshot.channelId
        }, '*');
      }
    } catch (_relayError) {}
  }

  function videoPlaying(video) {
    return video && video.tagName === 'VIDEO' && video.paused === false &&
      video.ended !== true && video.isConnected !== false;
  }

  function onFirstPlayback(event) {
    if (suspended || !videoPlaying(event.target)) return;
    if (!playback) {
      if (!refreshFramePolicy()) return;
      playback = createPlayback();
    }
    playback.handle(event);
  }

  function recoverPlayback(reason) {
    var videos = document.getElementsByTagName('video');
    for (var i = 0; i < 24 && videos[i]; i++) {
      if (!videoPlaying(videos[i])) continue;
      if (!playback) playback = createPlayback();
      playback.remember(videos[i]);
    }
    if (playback) playback.activate(reason, false);
  }

  function onPageShow(event) {
    if (!event.persisted) return;
    if (!isVideoTakeoverAllowed()) {
      disableFrameProbe();
      return;
    }
    suspended = false;
    if (!mainFrame) recoverPlayback('pageshow');
  }

  function onPageHide(event) {
    suspended = true;
    if (pendingChildren) pendingChildren.clear();
    if (playback) playback.hide(event);
  }

  function disableFrameProbe() {
    suspended = true;
    window.__airaVideoTakeoverDisabled = true;
    window.removeEventListener('message', onFrameMessage, false);
    window.removeEventListener('pageshow', onPageShow, true);
    window.removeEventListener('pagehide', onPageHide, true);
    document.removeEventListener('play', onFirstPlayback, true);
    document.removeEventListener('playing', onFirstPlayback, true);
    if (pendingChildren) pendingChildren.clear();
    if (playback) playback.dispose();
    if (frameHost) frameHost.dispose();
    frameHost = playback = null;
  }

  window.__airaDisableMediaFrameProbe = disableFrameProbe;
  window.addEventListener('message', onFrameMessage, false);
  window.addEventListener('pageshow', onPageShow, true);
  window.addEventListener('pagehide', onPageHide, true);
  if (!mainFrame) {
    document.addEventListener('play', onFirstPlayback, true);
    document.addEventListener('playing', onFirstPlayback, true);
    recoverPlayback('document_start_0');
  }

  function installFrameHostBridge() {
    var existingBridge = window[frameHostBridgeProperty];
    if (existingBridge && existingBridge.protocol === frameHostProtocol &&
      typeof existingBridge.execute === 'function') {
      return;
    }
    var maxRegisteredFrames = 64;
    var maxScannedFrames = 128;
    var maxAncestorDepth = 32;
    var records = [];

    function hostResult(ok, reason, detail) {
      return JSON.stringify({
        ok: ok === true,
        reason: String(reason || ''),
        detail: String(detail || '').slice(0, 512)
      });
    }

    function normalizeFrameRuntimeId(value) {
      var normalized = String(value || '').trim();
      return normalized.length > 0 && normalized.length <= 256 ? normalized : '';
    }

    function restoreElementStyle(snapshot) {
      if (!snapshot || !snapshot.element) {
        return;
      }
      try {
        if (snapshot.hadStyleAttribute === true) {
          snapshot.element.setAttribute('style', snapshot.styleAttribute);
        } else {
          snapshot.element.removeAttribute('style');
        }
      } catch (_restoreStyleError) {
      }
    }

    function unbindPresentation(state) {
      var bindings = state && state.bindings ? state.bindings : [];
      for (var index = bindings.length - 1; index >= 0; index -= 1) {
        var binding = bindings[index];
        try {
          binding.target.removeEventListener(binding.eventName, binding.listener, false);
        } catch (_unbindError) {
        }
      }
      if (state) {
        state.bindings = [];
        if (state.refreshId !== null) {
          try { window.cancelAnimationFrame(state.refreshId); } catch (_) {}
          state.refreshId = null;
        }
      }
    }

    function restorePresentation(record) {
      var state = record && record.presentationState;
      if (!state || state.active !== true) {
        return true;
      }
      state.active = false;
      unbindPresentation(state);
      try {
        if (state.backdrop && typeof state.backdrop.remove === 'function') {
          state.backdrop.remove();
        } else if (state.backdrop && state.backdrop.parentElement) {
          state.backdrop.parentElement.removeChild(state.backdrop);
        }
      } catch (_removeBackdropError) {
      }
      var snapshots = state.snapshots || [];
      for (var index = snapshots.length - 1; index >= 0; index -= 1) {
        restoreElementStyle(snapshots[index]);
      }
      record.presentationState = null;
      return true;
    }

    function pruneRecords() {
      var retained = [];
      for (var index = 0; index < records.length; index += 1) {
        var record = records[index];
        var frame = record && record.frameElement;
        var stillMapped = false;
        try {
          stillMapped = !!frame && frame.isConnected !== false && frame.contentWindow === record.sourceWindow;
        } catch (_mappingError) {
        }
        if (stillMapped) {
          retained.push(record);
        } else {
          restorePresentation(record);
        }
      }
      records = retained;
    }

    function findDirectFrame(sourceWindow) {
      var frames = [];
      try {
        frames = document.querySelectorAll('iframe,frame');
      } catch (_queryError) {
        return null;
      }
      var match = null;
      var matchCount = 0;
      var limit = Math.min(frames.length, maxScannedFrames);
      for (var index = 0; index < limit; index += 1) {
        try {
          if (frames[index] && frames[index].contentWindow === sourceWindow) {
            match = frames[index];
            matchCount += 1;
          }
        } catch (_frameAccessError) {
        }
      }
      return matchCount === 1 ? match : null;
    }

    function findUniqueRecord(frameRuntimeId) {
      pruneRecords();
      var match = null;
      var matchCount = 0;
      for (var index = 0; index < records.length; index += 1) {
        if (records[index].frameRuntimeId === frameRuntimeId) {
          match = records[index];
          matchCount += 1;
        }
      }
      return matchCount === 1 ? match : null;
    }

    function rememberStyle(element) {
      return {
        element: element,
        hadStyleAttribute: element.hasAttribute('style'),
        styleAttribute: String(element.getAttribute('style') || '')
      };
    }

    function collectPresentationElements(frameElement) {
      var elements = [frameElement];
      var current = frameElement.parentElement;
      var depth = 0;
      while (current && depth < maxAncestorDepth) {
        elements.push(current);
        if (current === document.documentElement) {
          break;
        }
        current = current.parentElement;
        depth += 1;
      }
      if (document.body && elements.indexOf(document.body) < 0) {
        elements.push(document.body);
      }
      if (document.documentElement && elements.indexOf(document.documentElement) < 0) {
        elements.push(document.documentElement);
      }
      return elements;
    }

    function applyImportantStyle(element, name, value) {
      try {
        element.style.setProperty(name, value, 'important');
      } catch (_styleError) {
      }
    }

    function resolvePresentationViewportGeometry() {
      var visualViewport = window.visualViewport || null;
      var documentElement = document.documentElement || null;
      var layoutWidth = Math.max(
        0,
        Number(window.innerWidth || 0),
        Number(documentElement && documentElement.clientWidth || 0)
      );
      var layoutHeight = Math.max(
        0,
        Number(window.innerHeight || 0),
        Number(documentElement && documentElement.clientHeight || 0)
      );
      var visualWidth = visualViewport && Number(visualViewport.width) > 0 ?
        Number(visualViewport.width) : layoutWidth;
      var visualHeight = visualViewport && Number(visualViewport.height) > 0 ?
        Number(visualViewport.height) : layoutHeight;
      var visualLeft = visualViewport ? Number(visualViewport.offsetLeft || 0) : 0;
      var visualTop = visualViewport ? Number(visualViewport.offsetTop || 0) : 0;
      if (!Number.isFinite(visualLeft)) {
        visualLeft = 0;
      }
      if (!Number.isFinite(visualTop)) {
        visualTop = 0;
      }
      var left = Math.min(0, visualLeft);
      var top = Math.min(0, visualTop);
      var right = Math.max(layoutWidth, visualLeft + Math.max(0, visualWidth));
      var bottom = Math.max(layoutHeight, visualTop + Math.max(0, visualHeight));
      return {
        left: left,
        top: top,
        width: Math.max(0, right - left),
        height: Math.max(0, bottom - top)
      };
    }

    function describeHostState(record) {
      var viewport = resolvePresentationViewportGeometry();
      var frame = record && record.frameElement;
      var connected = false;
      var rectWidth = 0;
      var rectHeight = 0;
      try {
        connected = !!frame && frame.isConnected !== false;
        if (frame && typeof frame.getBoundingClientRect === 'function') {
          var rect = frame.getBoundingClientRect();
          rectWidth = Number(rect && rect.width || 0);
          rectHeight = Number(rect && rect.height || 0);
        }
      } catch (_frameStateError) {
      }
      return 'viewport=' + String(Math.round(viewport.width)) + 'x' + String(Math.round(viewport.height)) +
        ',frameRect=' + String(Math.round(rectWidth)) + 'x' + String(Math.round(rectHeight)) +
        ',connected=' + (connected ? 'yes' : 'no') + ',records=' + String(records.length);
    }

    function refreshPresentationGeometry(state) {
      if (!state || state.active !== true || !state.frameElement) {
        return false;
      }
      var frameElement = state.frameElement;
      try {
        if (frameElement.isConnected === false) {
          return false;
        }
      } catch (_connectedError) {
      }
      var viewportGeometry = resolvePresentationViewportGeometry();
      var viewportWidth = viewportGeometry.width;
      var viewportHeight = viewportGeometry.height;
      var viewportLeft = viewportGeometry.left;
      var viewportTop = viewportGeometry.top;
      var ancestors = state.ancestors || [];
      for (var index = 0; index < ancestors.length; index += 1) {
        var ancestor = ancestors[index];
        applyImportantStyle(ancestor, 'position', 'relative');
        applyImportantStyle(ancestor, 'z-index', '2147483646');
        applyImportantStyle(ancestor, 'visibility', 'visible');
        applyImportantStyle(ancestor, 'opacity', '1');
        applyImportantStyle(ancestor, 'transform', 'none');
        applyImportantStyle(ancestor, 'filter', 'none');
        applyImportantStyle(ancestor, 'perspective', 'none');
        applyImportantStyle(ancestor, 'clip', 'auto');
        applyImportantStyle(ancestor, 'clip-path', 'none');
        applyImportantStyle(ancestor, 'contain', 'none');
        applyImportantStyle(ancestor, 'isolation', 'auto');
        applyImportantStyle(ancestor, 'overflow', 'visible');
        applyImportantStyle(ancestor, 'overflow-x', 'visible');
        applyImportantStyle(ancestor, 'overflow-y', 'visible');
      }
      if (document.documentElement) {
        applyImportantStyle(document.documentElement, 'overflow', 'hidden');
      }
      if (document.body) {
        applyImportantStyle(document.body, 'overflow', 'hidden');
      }
      applyImportantStyle(frameElement, 'position', 'fixed');
      applyImportantStyle(frameElement, 'top', String(viewportTop) + 'px');
      applyImportantStyle(frameElement, 'left', String(viewportLeft) + 'px');
      applyImportantStyle(frameElement, 'right', 'auto');
      applyImportantStyle(frameElement, 'bottom', 'auto');
      applyImportantStyle(frameElement, 'width', String(viewportWidth) + 'px');
      applyImportantStyle(frameElement, 'height', String(viewportHeight) + 'px');
      applyImportantStyle(frameElement, 'min-width', String(viewportWidth) + 'px');
      applyImportantStyle(frameElement, 'min-height', String(viewportHeight) + 'px');
      applyImportantStyle(frameElement, 'max-width', 'none');
      applyImportantStyle(frameElement, 'max-height', 'none');
      applyImportantStyle(frameElement, 'margin', '0');
      applyImportantStyle(frameElement, 'padding', '0');
      applyImportantStyle(frameElement, 'border', '0');
      applyImportantStyle(frameElement, 'z-index', '2147483647');
      applyImportantStyle(frameElement, 'display', 'block');
      applyImportantStyle(frameElement, 'visibility', 'visible');
      applyImportantStyle(frameElement, 'opacity', '1');
      applyImportantStyle(frameElement, 'transform', 'none');
      applyImportantStyle(frameElement, 'clip', 'auto');
      applyImportantStyle(frameElement, 'clip-path', 'none');
      applyImportantStyle(frameElement, 'contain', 'none');
      applyImportantStyle(frameElement, 'overflow', 'hidden');
      applyImportantStyle(frameElement, 'pointer-events', 'auto');
      applyImportantStyle(frameElement, 'box-sizing', 'border-box');
      applyImportantStyle(frameElement, 'background-color', 'black');
      if (state.backdrop) {
        applyImportantStyle(state.backdrop, 'position', 'fixed');
        applyImportantStyle(state.backdrop, 'top', String(viewportTop) + 'px');
        applyImportantStyle(state.backdrop, 'left', String(viewportLeft) + 'px');
        applyImportantStyle(state.backdrop, 'width', String(viewportWidth) + 'px');
        applyImportantStyle(state.backdrop, 'height', String(viewportHeight) + 'px');
        applyImportantStyle(state.backdrop, 'margin', '0');
        applyImportantStyle(state.backdrop, 'padding', '0');
        applyImportantStyle(state.backdrop, 'border', '0');
        applyImportantStyle(state.backdrop, 'z-index', '2147483645');
        applyImportantStyle(state.backdrop, 'display', 'block');
        applyImportantStyle(state.backdrop, 'background-color', 'black');
        applyImportantStyle(state.backdrop, 'pointer-events', 'none');
      }
      return viewportWidth > 0 && viewportHeight > 0;
    }

    function bindPresentation(state) {
      // Layout and visual viewport can both fire while a single frame is
      // being resized. Apply the most recent geometry once before painting.
      var refresh = function () {
        if (!state.active || state.refreshId !== null) return;
        if (typeof window.requestAnimationFrame !== 'function') {
          refreshPresentationGeometry(state);
          return;
        }
        state.refreshId = window.requestAnimationFrame(function () {
          state.refreshId = null;
          refreshPresentationGeometry(state);
        });
      };
      var bindings = [];
      function bind(target, eventName) {
        if (!target || typeof target.addEventListener !== 'function') {
          return;
        }
        try {
          target.addEventListener(eventName, refresh, false);
          bindings.push({ target: target, eventName: eventName, listener: refresh });
        } catch (_bindError) {
        }
      }
      bind(window, 'resize');
      bind(window, 'scroll');
      bind(window, 'orientationchange');
      bind(window.visualViewport, 'resize');
      bind(window.visualViewport, 'scroll');
      state.bindings = bindings;
    }

    function enterPresentation(record) {
      if (record.presentationState && record.presentationState.active === true) {
        return refreshPresentationGeometry(record.presentationState);
      }
      var frameElement = record.frameElement;
      var elements = collectPresentationElements(frameElement);
      var snapshots = [];
      for (var index = 0; index < elements.length; index += 1) {
        snapshots.push(rememberStyle(elements[index]));
      }
      var backdrop = null;
      try {
        backdrop = document.createElement('div');
        backdrop.setAttribute('data-aira-media-frame-host-backdrop', 'true');
        (document.documentElement || document.body).appendChild(backdrop);
      } catch (_backdropError) {
        backdrop = null;
      }
      var state = {
        active: true,
        frameElement: frameElement,
        ancestors: elements.slice(1),
        snapshots: snapshots,
        backdrop: backdrop,
        refreshId: null,
        bindings: []
      };
      record.presentationState = state;
      bindPresentation(state);
      if (refreshPresentationGeometry(state)) {
        return true;
      }
      restorePresentation(record);
      return false;
    }

    function acceptRegistration(event) {
      var payload = event.data;
      var frameRuntimeId = normalizeFrameRuntimeId(payload.frameRuntimeId);
      var frameElement = findDirectFrame(event.source);
      if (!frameElement) {
        return;
      }
      var relayDepth = payload.relayDepth;
      pruneRecords();
      var existingRecord = null;
      for (var index = records.length - 1; index >= 0; index -= 1) {
        var record = records[index];
        if (record.frameRuntimeId === frameRuntimeId) {
          existingRecord = record;
          break;
        }
      }
      if (existingRecord) {
        // A sibling cannot take over an existing route. Detached frames
        // have already been removed by pruneRecords above.
        if (existingRecord.sourceWindow !== event.source || existingRecord.frameElement !== frameElement) return;
        existingRecord.channelId = payload.channelId;
        existingRecord.registeredAt = Date.now();
      } else {
        if (records.length >= maxRegisteredFrames) {
          records.sort(function (left, right) {
            return Number(left.registeredAt || 0) - Number(right.registeredAt || 0);
          });
          while (records.length >= maxRegisteredFrames) {
            restorePresentation(records[0]);
            records.shift();
          }
        }
        records.push({
          frameRuntimeId: frameRuntimeId,
          channelId: payload.channelId,
          frameElement: frameElement,
          sourceWindow: event.source,
          registeredAt: Date.now(),
          presentationState: null
        });
      }
      forwardFrameHostRegistration(payload, relayDepth);
    }

    function forwardFrameHostRegistration(payload, relayDepth) {
      try {
        if (mainFrame || !window.parent || window.parent === window ||
          typeof window.parent.postMessage !== 'function') {
          return;
        }
        window.parent.postMessage({
          protocol: frameHostProtocol,
          kind: 'register_frame_host',
          frameRuntimeId: String(payload.frameRuntimeId || ''),
          channelId: String(payload.channelId || ''),
          relayDepth: relayDepth + 1
        }, '*');
      } catch (_relayError) {
      }
    }

    function forwardFrameHostCommand(record, payload) {
      try {
        if (!record || !record.sourceWindow || typeof record.sourceWindow.postMessage !== 'function') {
          return;
        }
        record.sourceWindow.postMessage({
          protocol: frameHostProtocol,
          kind: 'execute_frame_host',
          action: String(payload.action || ''),
          frameRuntimeId: String(payload.frameRuntimeId || '')
        }, '*');
      } catch (_relayError) {
      }
    }

    function notifyChild(id, channel, request) {
      if (suspended || !validCommandNotice(id, channel, request)) return false;
      var record = findUniqueRecord(id);
      if (!record || record.channelId !== channel || !refreshFramePolicy()) return false;
      try {
        record.sourceWindow.postMessage({
          protocol: frameHostProtocol, kind: 'command_available',
          frameRuntimeId: id, channelId: channel, requestId: request
        }, '*');
        return true;
      } catch (_) { return false; }
    }

    function executeHostCommand(payloadJson) {
      var payload = null;
      try {
        payload = typeof payloadJson === 'string' ? JSON.parse(payloadJson) : payloadJson;
      } catch (_parseError) {
        return hostResult(false, 'invalid_frame_host_command');
      }
      if (!payload || payload.protocol !== frameHostProtocol || typeof payload.action !== 'string') {
        return hostResult(false, 'invalid_frame_host_command');
      }
      if (payload.action !== 'restore_frame_host_presentation' && !refreshFramePolicy()) {
        return hostResult(false, 'frame_host_unreachable');
      }
      var frameRuntimeId = normalizeFrameRuntimeId(payload.frameRuntimeId);
      if (frameRuntimeId.length <= 0) {
        return hostResult(false, 'invalid_frame_host_command');
      }
      var record = findUniqueRecord(frameRuntimeId);
      if (!record) {
        return hostResult(false, 'frame_host_unreachable', 'records=' + String(records.length));
      }
      if (payload.action === 'probe_frame_host') {
        return hostResult(true, 'frame_host_reachable');
      }
      if (payload.action === 'enter_frame_host_presentation') {
        if (!enterPresentation(record)) {
          return hostResult(false, 'frame_host_presentation_failed', describeHostState(record));
        }
        forwardFrameHostCommand(record, payload);
        return hostResult(true, 'frame_host_presentation_entered', describeHostState(record));
      }
      if (payload.action === 'restore_frame_host_presentation') {
        restorePresentation(record);
        forwardFrameHostCommand(record, payload);
        return hostResult(true, 'frame_host_presentation_restored');
      }
      return hostResult(false, 'unsupported_frame_host_command');
    }

    function dispose() {
      var notified = new Set();
      records.forEach(function (record) {
        restorePresentation(record);
        if (notified.has(record.sourceWindow)) return;
        notified.add(record.sourceWindow);
        try {
          record.sourceWindow.postMessage({ protocol: protocol, kind: 'disable' }, '*');
        } catch (_disableError) {}
      });
      records = [];
      delete window[frameHostBridgeProperty];
    }
    window[frameHostBridgeProperty] = {
      protocol: frameHostProtocol,
      execute: executeHostCommand,
      notify: notifyChild
    };
    return { register: acceptRegistration, execute: executeHostCommand, notify: notifyChild, dispose: dispose };
  }

  function createPlayback() {
${WEB_VIDEO_PLAYBACK_HEALTH_SCRIPT}
    var commandProtocol = 'aira.media_frame_command.v1';
    var commandKindPrefix = 'aira_media_frame_command_v1:';
    var runtimeIdProperty = '__airaPageBehaviorVideoRuntimeId';
    var frameRuntimeId = '';
    var frameControlKey = '';
    var geometryListenersInstalled = false;
    var currentChannelId = '';
    var channelRequestTimer = 0;
    var playingVideos = [];
    var bootstrapReported = false;
    var startupTimers = [];
    var nextVideoSequence = 1;
    var lastCommandId = '';
    var commandInFlight = false;
    var commandCapabilityActive = false;
    var lastPlaybackHeartbeatAt = 0;
    var geometryRevalidationTimer = 0;
    var geometryRevalidationGeneration = 0;

    var listeners = [];

    function listen(target, name, handler) {
      target.addEventListener(name, handler, true);
      listeners.push(function () { target.removeEventListener(name, handler, true); });
    }

    function createRuntimeId(prefix) {
      var randomPart = '';
      try {
        var values = new Uint32Array(2);
        window.crypto.getRandomValues(values);
        randomPart = values[0].toString(36) + values[1].toString(36);
      } catch (_randomError) {
        randomPart = Math.random().toString(36).slice(2);
      }
      return prefix + ':' + Date.now().toString(36) + ':' + randomPart;
    }

    function createControlKey() {
      var value = createRuntimeId('control');
      return value.replace(/[^a-zA-Z0-9_-]/g, '');
    }

    function reportFrameHostRegistration() {
      try {
        if (!window.parent || window.parent === window || typeof window.parent.postMessage !== 'function') {
          return false;
        }
        window.parent.postMessage({
          protocol: frameHostProtocol,
          kind: 'register_frame_host',
          frameRuntimeId: frameRuntimeId,
          channelId: currentChannelId,
          relayDepth: 0
        }, '*');
        return true;
      } catch (_registrationError) {
        return false;
      }
    }

    function readCurrentChannel() {
      try {
        var snapshot = readChannelSnapshot();
        if (!snapshot || snapshot.protocol !== protocol || !validId(snapshot.channelId)) {
          requestChannelFromParent();
          return false;
        }
        currentChannelId = snapshot.channelId;
        return true;
      } catch (_bridgeError) {
        requestChannelFromParent();
        return false;
      }
    }

    function requestChannelFromParent() {
      if (channelRequestTimer || !window.parent || window.parent === window ||
        typeof window.parent.postMessage !== 'function') {
        return;
      }
      try {
        window.parent.postMessage({
          protocol: protocol,
          kind: 'channel_request',
          frameRuntimeId: frameRuntimeId
        }, '*');
        channelRequestTimer = setTimeout(function () {
          channelRequestTimer = 0;
        }, 250);
      } catch (_channelRequestError) {
        channelRequestTimer = 0;
      }
    }

    function acceptChannel(id, channelId) {
      if (id !== frameRuntimeId || currentChannelId || !startupTimers.length || !hasPlayingVideo()) return;
      currentChannelId = channelId;
      completeHandshake('channel_response', false);
    }

    function resolveFrameUrl() {
      try {
        return String(window.location && window.location.href || '');
      } catch (_locationError) {
        return '';
      }
    }

    function reportBootstrapBoundary(reason) {
      if (bootstrapReported) {
        return true;
      }
      try {
        var bridge = window.__airaPageBehaviorNativeBridge;
        if (!bridge || typeof bridge.onSignal !== 'function') {
          return false;
        }
        bridge.onSignal(JSON.stringify({
          source: sourceName,
          protocol: protocol,
          kind: 'bootstrap',
          reason: String(reason || ''),
          timestamp: Date.now(),
          frameRuntimeId: frameRuntimeId,
          isMainFrame: isMainFrame()
        }));
        bootstrapReported = true;
        return true;
      } catch (_bootstrapError) {
        return false;
      }
    }

    function resolveVideoRuntimeId(video) {
      try {
        var existing = String(video[runtimeIdProperty] || '');
        if (existing.length > 0) {
          return existing;
        }
        var runtimeId = frameRuntimeId + ':video:' + String(nextVideoSequence++);
        video[runtimeIdProperty] = runtimeId;
        return runtimeId;
      } catch (_runtimeError) {
        return frameRuntimeId + ':video:fallback:' + String(nextVideoSequence++);
      }
    }

    function resolveVideoSource(video) {
      try {
        return String(video.currentSrc || video.src || '');
      } catch (_sourceError) {
        return '';
      }
    }

    function isVideoVisible(video, rect) {
      try {
        if (!rect || rect.width < 2 || rect.height < 2) {
          return false;
        }
        var viewportWidth = Math.max(1, Number(window.innerWidth || document.documentElement.clientWidth || 1));
        var viewportHeight = Math.max(1, Number(window.innerHeight || document.documentElement.clientHeight || 1));
        if (rect.right <= 0 || rect.bottom <= 0 || rect.left >= viewportWidth || rect.top >= viewportHeight) {
          return false;
        }
        var style = typeof window.getComputedStyle === 'function' ? window.getComputedStyle(video) : null;
        return !style || (style.display !== 'none' && style.visibility !== 'hidden' &&
          Number.parseFloat(style.opacity || '1') > 0.02);
      } catch (_visibilityError) {
        return false;
      }
    }

    function buildVideoEvent(video, eventName) {
      var rect = null;
      try {
        rect = video.getBoundingClientRect();
      } catch (_rectError) {
      }
      return {
        eventName: String(eventName || 'snapshot'),
        playbackHealth: readAiraVideoPlaybackHealth(video),
        runtimeId: resolveVideoRuntimeId(video),
        elementId: String(video.id || ''),
        source: resolveVideoSource(video),
        muted: video.muted === true,
        paused: video.paused === true,
        ended: video.ended === true,
        seeking: video.seeking === true,
        readyState: Number.isFinite(Number(video.readyState)) ? Math.max(0, Number(video.readyState)) : 0,
        networkState: Number.isFinite(Number(video.networkState)) ? Math.max(0, Number(video.networkState)) : 0,
        visible: isVideoVisible(video, rect),
        rect: {
          x: rect ? Number(rect.x || 0) : 0,
          y: rect ? Number(rect.y || 0) : 0,
          width: rect ? Math.max(0, Number(rect.width || 0)) : 0,
          height: rect ? Math.max(0, Number(rect.height || 0)) : 0
        },
        viewportWidth: Math.max(0, Number(window.innerWidth || 0)),
        viewportHeight: Math.max(0, Number(window.innerHeight || 0)),
        videoWidth: Math.max(0, Number(video.videoWidth || 0)),
        videoHeight: Math.max(0, Number(video.videoHeight || 0)),
        currentTime: Math.max(0, Number(video.currentTime || 0)),
        duration: Number.isFinite(Number(video.duration)) ? Math.max(0, Number(video.duration)) : 0
      };
    }

    function emit(kind, reason, videoEvent) {
      if (currentChannelId.length <= 0) {
        return false;
      }
      try {
        var bridge = window.__airaPageBehaviorNativeBridge;
        var payload = {
          source: sourceName,
          protocol: protocol,
          kind: kind,
          reason: String(reason || ''),
          timestamp: Date.now(),
          channelId: currentChannelId,
          frameRuntimeId: frameRuntimeId,
          frameControlKey: frameControlKey,
          frameUrl: resolveFrameUrl(),
          isMainFrame: isMainFrame()
        };
        if (videoEvent) {
          payload.videoEvent = videoEvent;
        }
        var payloadJson = JSON.stringify(payload);
        if (bridge && typeof bridge.onSignal === 'function') {
          bridge.onSignal(payloadJson);
        } else if (window.parent && window.parent !== window &&
          typeof window.parent.postMessage === 'function') {
          window.parent.postMessage({
            protocol: protocol,
            kind: 'signal_relay',
            payloadJson: payloadJson
          }, '*');
        } else {
          return false;
        }
        return true;
      } catch (_signalError) {
        return false;
      }
    }

    function reportFrameCommandResult(bridge, command, rawResult) {
      try {
        bridge.webVideoSetSystemControl(JSON.stringify({
          protocol: commandProtocol,
          channelId: currentChannelId,
          requestId: String(command.requestId || ''),
          frameRuntimeId: frameRuntimeId,
          frameControlKey: frameControlKey,
          action: String(command.action || ''),
          result: String(rawResult == null ? '' : rawResult)
        }));
      } catch (_resultError) {
      }
    }

    // A paused player must still receive resume and restore commands. Only
    // read when notified, and check the returned native envelope again.
    function receiveCommand(id, channel, request) {
      if (id !== frameRuntimeId) return false;
      if (channel !== currentChannelId || commandInFlight || request === lastCommandId ||
          !isDocumentVisible() || !refreshFramePolicy()) return true;
      var bridge = window.__airaUserScriptNativeBridge;
      if (!bridge || typeof bridge.webVideoReadSystemControl !== 'function' ||
        typeof bridge.webVideoSetSystemControl !== 'function') return true;
      commandInFlight = true;
      try {
        var rawCommand = bridge.webVideoReadSystemControl(commandKindPrefix + frameControlKey + ':' + request);
        var command = JSON.parse(String(rawCommand || '{}'));
        if (command.protocol !== commandProtocol || command.channelId !== currentChannelId ||
          command.frameRuntimeId !== frameRuntimeId || command.frameControlKey !== frameControlKey ||
          command.requestId !== request ||
          typeof command.action !== 'string' || command.action.length <= 0 || command.action.length > 64 ||
          typeof command.script !== 'string' || command.script.length <= 0 || command.script.length > 131072) {
          return true;
        }
        lastCommandId = request;
        commandCapabilityActive = true;
        var rawResult = '';
        try {
          rawResult = (0, eval)(command.script);
        } catch (commandError) {
          rawResult = JSON.stringify({
            ok: false,
            reason: String(commandError && commandError.message || commandError || 'frame_command_failed'),
            userVisibleMessage: __AIRA_VIDEO_CONTROL_FAILED__,
            currentTime: 0,
            duration: 0,
            paused: true,
            ended: false,
            playbackRate: 1,
            fullscreenActive: false
          });
        }
        reportFrameCommandResult(bridge, command, rawResult);
      } catch (_commandError) {
      } finally {
        commandInFlight = false;
      }
      return true;
    }

    function isDocumentVisible() {
      try {
        return document.visibilityState !== 'hidden';
      } catch (_visibilityError) {
        return true;
      }
    }

    function rememberPlayingVideo(video) {
      if (playingVideos.indexOf(video) < 0) {
        if (playingVideos.length >= 24) playingVideos.shift();
        playingVideos.push(video);
      }
    }

    function hasPlayingVideo() {
      for (var index = playingVideos.length - 1; index >= 0; index--) {
        var video = playingVideos[index];
        if (video.paused !== false || video.ended === true || video.isConnected === false) {
          playingVideos.splice(index, 1);
        }
      }
      return playingVideos.length > 0;
    }

    function reportVisiblePlayingVideos(reason) {
      if (suspended || !currentChannelId || !hasPlayingVideo() || !refreshFramePolicy()) return;
      lastPlaybackHeartbeatAt = Date.now();
      playingVideos.forEach(function (video) {
        emit('video_event', reason, buildVideoEvent(video, 'playing'));
      });
    }

    function cancelGeometryRevalidation() {
      geometryRevalidationGeneration += 1;
      if (geometryRevalidationTimer !== 0) {
        clearTimeout(geometryRevalidationTimer);
        geometryRevalidationTimer = 0;
      }
    }

    function scheduleGeometryRevalidation(reason) {
      if (suspended || !currentChannelId || !hasPlayingVideo()) return;
      cancelGeometryRevalidation();
      var generation = geometryRevalidationGeneration;
      var eventName = String(reason || 'geometry_layout');
      geometryRevalidationTimer = setTimeout(function () {
        if (generation !== geometryRevalidationGeneration) {
          return;
        }
        geometryRevalidationTimer = 0;
        reportVisiblePlayingVideos(eventName);
        if (generation !== geometryRevalidationGeneration) return;
        geometryRevalidationTimer = setTimeout(function () {
          if (generation !== geometryRevalidationGeneration) {
            return;
          }
          geometryRevalidationTimer = 0;
          reportVisiblePlayingVideos(eventName + '_settled');
        }, 200);
      }, 80);
    }

    function installGeometryRevalidationListeners() {
      try {
        listen(document, 'scroll', function () {
          scheduleGeometryRevalidation('geometry_scroll');
        });
        listen(window, 'resize', function () {
          scheduleGeometryRevalidation('geometry_resize');
        });
        listen(window, 'orientationchange', function () {
          scheduleGeometryRevalidation('geometry_orientation');
        });
        if (window.visualViewport) {
          listen(window.visualViewport, 'resize', function () {
            scheduleGeometryRevalidation('geometry_visual_resize');
          });
          listen(window.visualViewport, 'scroll', function () {
            scheduleGeometryRevalidation('geometry_visual_scroll');
          });
        }
      } catch (_geometryListenerError) {
      }
    }

    function cancelHandshake() {
      startupTimers.forEach(clearTimeout);
      startupTimers = [];
      if (channelRequestTimer) clearTimeout(channelRequestTimer);
      channelRequestTimer = 0;
    }

    function completeHandshake(reason, fromVideoEvent) {
      cancelHandshake();
      if (!geometryListenersInstalled) {
        geometryListenersInstalled = true;
        installGeometryRevalidationListeners();
      }
      reportFrameHostRegistration();
      emit('ready', reason, null);
      if (!fromVideoEvent) reportVisiblePlayingVideos(reason);
    }

    // One handshake for each active document. Retry only while playback outpaces the bridge.
    function activateVideoProbe(reason, fromVideoEvent) {
      if (suspended || currentChannelId || !hasPlayingVideo() || !refreshFramePolicy()) return;
      if (!frameRuntimeId) {
        frameRuntimeId = createRuntimeId('frame');
        frameControlKey = createControlKey();
      }
      reportBootstrapBoundary(reason);
      if (readCurrentChannel()) {
        completeHandshake(reason, fromVideoEvent);
        return;
      }
      if (!startupTimers.length) {
        startupTimers = [50, 250, 1000, 2500].map(function (delay) {
          return setTimeout(function () {
            activateVideoProbe('document_start_' + String(delay), false);
          }, delay);
        });
      }
    }

    function clearPlayback() {
      cancelHandshake();
      cancelGeometryRevalidation();
      commandCapabilityActive = false;
      lastCommandId = '';
      currentChannelId = '';
      playingVideos = [];
    }

    function handlePlayback(event) {
      var eventName = event.type;
      var video = event && event.target;
      if (suspended || !video || String(video.tagName || '').toLowerCase() !== 'video') {
        return;
      }
      var start = eventName === 'play' || eventName === 'playing';
      if (start) {
        rememberPlayingVideo(video);
        lastPlaybackHeartbeatAt = Date.now();
        if (!currentChannelId) activateVideoProbe(eventName, true);
      } else if (playingVideos.indexOf(video) < 0 && !commandCapabilityActive) {
        return;
      }
      // Reuse media events for a low-frequency takeover heartbeat; no new timer.
      if (eventName === 'timeupdate') {
        var state = video.__airaVideoAssistantLivePresentation;
        var now = Date.now();
        if (now - lastPlaybackHeartbeatAt >= 8000 && isDocumentVisible()) {
          reportVisiblePlayingVideos('frame_control_heartbeat');
        }
        if (!state || state.active !== true || now - Number(state.diagnosticSampleAt || 0) < 5000) {
          return;
        }
        state.diagnosticSampleAt = now;
      }
      if (currentChannelId && refreshFramePolicy()) emit('video_event', eventName, buildVideoEvent(video, eventName));
      if (!hasPlayingVideo()) {
        cancelHandshake();
        cancelGeometryRevalidation();
        if (eventName === 'ended' || eventName === 'emptied' || eventName === 'abort' || eventName === 'error') {
          commandCapabilityActive = false;
        }
      }
    }

    ['waiting', 'stalled', 'seeking', 'seeked', 'pause', 'ended', 'emptied',
      'abort', 'error', 'resize', 'ratechange', 'timeupdate'].forEach(function (kind) {
      listen(document, kind, handlePlayback);
    });
    listen(document, 'visibilitychange', function () {
      if (suspended || document.visibilityState !== 'visible' || !hasPlayingVideo()) return;
      if (!currentChannelId) activateVideoProbe('visible', false);
      else reportVisiblePlayingVideos('visible');
    });

    function hide(event) {
      if (!event.persisted && currentChannelId && refreshFramePolicy()) emit('frame_ended', 'pagehide', null);
      clearPlayback();
    }

    function dispose() {
      clearPlayback();
      listeners.forEach(function (remove) { remove(); });
    }

    return { handle: handlePlayback, remember: rememberPlayingVideo, activate: activateVideoProbe,
      reply: acceptChannel, notify: receiveCommand, clear: clearPlayback, hide: hide, dispose: dispose };
  }
})();
`;
