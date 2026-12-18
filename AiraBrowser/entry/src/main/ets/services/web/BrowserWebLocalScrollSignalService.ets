import { WEB_DOCUMENT_RESTRICTED_EXPRESSION } from './WebDocumentInjectionPolicy';

import { webview } from '@kit.ArkWeb';

export const BROWSER_WEB_LOCAL_SCROLL_NATIVE_BRIDGE_NAME: string = '__airaWebLocalScrollNativeBridge';

export interface BrowserWebLocalScrollSignal {
  sourceId: string;
  scrollTop: number;
  deltaY: number;
  timestamp: number;
}

interface BrowserWebLocalScrollRawSignal {
  sourceId?: string;
  scrollTop?: number;
  deltaY?: number;
  timestamp?: number;
}

const LOCAL_SCROLL_SOURCE_ID_MAX_LENGTH: number = 96;
const LOCAL_SCROLL_MAX_TOP_PX: number = 100000000;
const LOCAL_SCROLL_MAX_DELTA_PX: number = 4096;
const LOCAL_SCROLL_SOURCE_ID_PATTERN: RegExp = /^[A-Za-z0-9:_-]+$/;
const LOCAL_SCROLL_NATIVE_BRIDGE_NAME_LITERAL: string =
  JSON.stringify(BROWSER_WEB_LOCAL_SCROLL_NATIVE_BRIDGE_NAME);
const LOCAL_SCROLL_NATIVE_BRIDGE_METHODS: string[] = ['onScroll'];

const BROWSER_WEB_LOCAL_SCROLL_DOCUMENT_START_SCRIPT: string = `
(function () {
  if (${WEB_DOCUMENT_RESTRICTED_EXPRESSION}) return;
  if (window.__airaWebLocalScrollSignalInstalled === true) {
    return;
  }
  window.__airaWebLocalScrollSignalInstalled = true;

  var sources = new WeakMap();
  var nextSourceId = 1;
  var pending = new Map();
  var timer = -1;
  var urgent = false;
  var lastSentAt = 0;
  var documentId = Date.now().toString(36) + '-' + Math.random().toString(36).slice(2, 10);

  function readScrollTop(source) {
    var value = Number(source && source.scrollTop || 0);
    return Number.isFinite(value) ? Math.max(0, value) : 0;
  }

  function isLocalVerticalScroller(source) {
    try {
      if (!source || source === document || source === document.documentElement ||
        source === document.body || source === document.scrollingElement || source.nodeType !== 1) {
        return false;
      }
      var scrollHeight = Number(source.scrollHeight || 0);
      var clientHeight = Number(source.clientHeight || 0);
      if (!Number.isFinite(scrollHeight) || !Number.isFinite(clientHeight) ||
        clientHeight <= 0 || scrollHeight <= clientHeight + 1) {
        return false;
      }
      var style = window.getComputedStyle(source);
      var overflowY = String(style && style.overflowY || '').toLowerCase();
      return overflowY === 'auto' || overflowY === 'scroll' || overflowY === 'overlay';
    } catch (_error) {
      return false;
    }
  }

  function sendSignal(signal) {
    try {
      var bridge = window[${LOCAL_SCROLL_NATIVE_BRIDGE_NAME_LITERAL}];
      if (bridge && typeof bridge.onScroll === 'function') {
        bridge.onScroll(JSON.stringify({
          sourceId: signal.sourceId,
          scrollTop: signal.scrollTop,
          deltaY: signal.deltaY,
          timestamp: Date.now()
        }));
      }
    } catch (_error) {
    }
  }

  function flush() {
    timer = -1;
    urgent = false;
    lastSentAt = Date.now();
    pending.forEach(sendSignal);
    pending.clear();
  }

  function scheduleSignal(state, scrollTop, deltaY) {
    if (!state.id) state.id = documentId + ':' + String(nextSourceId++);
    var turn = state.direction !== Math.sign(deltaY);
    state.direction = Math.sign(deltaY);
    var signal = pending.get(state.id);
    // Keep the turning point and never create an aggregate that the receiver would clamp.
    if (signal && (turn || Math.abs(signal.deltaY + deltaY) > ${LOCAL_SCROLL_MAX_DELTA_PX})) {
      sendSignal(signal);
      signal = null;
    }
    if (signal) {
      signal.scrollTop = scrollTop;
      signal.deltaY += deltaY;
    } else {
      pending.set(state.id, { sourceId: state.id, scrollTop: scrollTop, deltaY: deltaY });
    }
    // First movement and reversals go out next task. A shared trailing timer keeps
    // continuous scroll traffic independent of display refresh rate.
    if (timer >= 0) {
      if (!turn || urgent) return;
      window.clearTimeout(timer);
    }
    urgent = turn;
    var elapsed = Math.max(0, Date.now() - lastSentAt);
    timer = window.setTimeout(flush, turn ? 0 : Math.max(0, 40 - elapsed));
  }

  function primeScrollSources(event) {
    try {
      if (timer >= 0) {
        window.clearTimeout(timer);
        flush();
      }
      var path = typeof event.composedPath === 'function' ? event.composedPath() : [];
      if (!path || path.length <= 0) {
        var current = event.target;
        path = [];
        while (current && path.length < 32) {
          path.push(current);
          current = current.parentNode || current.host || null;
        }
      }
      for (var index = 0; index < path.length && index < 32; index += 1) {
        var candidate = path[index];
        if (!candidate || candidate.nodeType !== 1 || candidate === document.documentElement ||
          candidate === document.body) continue;
        var state = sources.get(candidate) || {};
        state.top = readScrollTop(candidate);
        state.direction = 0;
        state.valid = false;
        sources.set(candidate, state);
      }
    } catch (_error) {
    }
  }

  function handleLocalScroll(event) {
    try {
      var source = event && event.target;
      var state = sources.get(source);
      if (!state || !state.valid) {
        if (!isLocalVerticalScroller(source)) return;
        if (!state) {
          sources.set(source, { top: readScrollTop(source), valid: true });
          return;
        }
        state.valid = true;
      }
      var scrollTop = readScrollTop(source);
      var deltaY = scrollTop - state.top;
      state.top = scrollTop;
      if (!Number.isFinite(deltaY) || Math.abs(deltaY) < 0.5) {
        return;
      }
      scheduleSignal(state, scrollTop, deltaY);
    } catch (_error) {
    }
  }

  document.addEventListener(window.PointerEvent ? 'pointerdown' : 'touchstart',
    primeScrollSources, { capture: true, passive: true });
  document.addEventListener('scroll', handleLocalScroll, true);
  window.addEventListener('pagehide', function () {
    if (timer >= 0) window.clearTimeout(timer);
    timer = -1;
    pending.clear();
    sources = new WeakMap();
  });
})();
`;

export class BrowserWebLocalScrollSignalService {
  buildDocumentStartScriptItem(): ScriptItem {
    return {
      script: BROWSER_WEB_LOCAL_SCROLL_DOCUMENT_START_SCRIPT,
      scriptRules: ['*']
    };
  }

  registerBridge(
    controller: webview.WebviewController,
    signalHandler: (payloadJson: string) => void
  ): void {
    try {
      controller.deleteJavaScriptRegister(BROWSER_WEB_LOCAL_SCROLL_NATIVE_BRIDGE_NAME);
    } catch (_error) {
    }
    try {
      controller.registerJavaScriptProxy(
        new BrowserWebLocalScrollNativeBridge(signalHandler),
        BROWSER_WEB_LOCAL_SCROLL_NATIVE_BRIDGE_NAME,
        LOCAL_SCROLL_NATIVE_BRIDGE_METHODS
      );
    } catch (_error) {
    }
  }

  parseSignal(payloadJson: string): BrowserWebLocalScrollSignal | undefined {
    let raw: BrowserWebLocalScrollRawSignal;
    try {
      raw = JSON.parse(payloadJson) as BrowserWebLocalScrollRawSignal;
    } catch (_error) {
      return undefined;
    }
    if (raw === undefined || raw === null) {
      return undefined;
    }
    const sourceId = String(raw.sourceId ?? '').trim();
    if (sourceId.length <= 0 || sourceId.length > LOCAL_SCROLL_SOURCE_ID_MAX_LENGTH ||
      !LOCAL_SCROLL_SOURCE_ID_PATTERN.test(sourceId)) {
      return undefined;
    }
    if (typeof raw.scrollTop !== 'number' || !Number.isFinite(raw.scrollTop) ||
      typeof raw.deltaY !== 'number' || !Number.isFinite(raw.deltaY) || Math.abs(raw.deltaY) < 0.5) {
      return undefined;
    }
    const scrollTop = Math.min(LOCAL_SCROLL_MAX_TOP_PX, Math.max(0, raw.scrollTop));
    const deltaY = Math.min(LOCAL_SCROLL_MAX_DELTA_PX, Math.max(-LOCAL_SCROLL_MAX_DELTA_PX, raw.deltaY));
    const rawTimestamp = raw.timestamp;
    const timestamp = typeof rawTimestamp === 'number' && Number.isFinite(rawTimestamp) && rawTimestamp > 0 ?
      Math.floor(rawTimestamp) : Date.now();
    return {
      sourceId: sourceId,
      scrollTop: scrollTop,
      deltaY: deltaY,
      timestamp: timestamp
    };
  }
}

class BrowserWebLocalScrollNativeBridge {
  private readonly signalHandler: (payloadJson: string) => void;

  constructor(signalHandler: (payloadJson: string) => void) {
    this.signalHandler = signalHandler;
  }

  onScroll(payloadJson: string): void {
    this.signalHandler(payloadJson);
  }
}
