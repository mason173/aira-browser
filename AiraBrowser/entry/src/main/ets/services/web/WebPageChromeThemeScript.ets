import { PROTECTED_FIELDS, PROTECTED_HOST, PROTECTED_PATH } from './WebDocumentInjectionPolicy';

export const PAGE_CHROME_THEME_SNAPSHOT_SCRIPT: string = `
  function metaColorToHex(value) {
    var normalized = String(value || '').trim();
    if (!normalized) {
      return '';
    }
    var probe = document.createElement('span');
    probe.style.color = normalized;
    if (!probe.style.color) {
      return '';
    }
    if (/^rgba?\\(/i.test(probe.style.color)) {
      return computedColorToHex(probe.style.color, 0.96);
    }
    (document.body || document.documentElement).appendChild(probe);
    try {
      return computedColorToHex(window.getComputedStyle(probe).color || '', 0.96);
    } finally {
      probe.remove();
    }
  }

  function computedColorToHex(resolved, alphaFloor) {
    var match = resolved.match(/rgba?\\(([^)]+)\\)/i);
    if (!match) {
      return '';
    }
    var parts = match[1].split(',').map(function (part) {
      return part.trim();
    });
    var red = Number.parseInt(parts[0], 10);
    var green = Number.parseInt(parts[1], 10);
    var blue = Number.parseInt(parts[2], 10);
    var alpha = parts.length > 3 ? Number.parseFloat(parts[3]) : 1;
    if ([red, green, blue].some(function (item) {
      return Number.isNaN(item);
    }) || Number.isNaN(alpha) || alpha < alphaFloor) {
      return '';
    }
    var channelToHex = function (channel) {
      return Math.max(0, Math.min(255, channel)).toString(16).padStart(2, '0');
    };
    return '#' + channelToHex(red) + channelToHex(green) + channelToHex(blue);
  }

  function readMetaThemeColor() {
    try {
      var metaNodes = Array.from(document.querySelectorAll('meta[name="theme-color"]'));
      var fallback = '';
      for (var index = metaNodes.length - 1; index >= 0; index -= 1) {
        var node = metaNodes[index];
        var content = String(node.getAttribute('content') || '').trim();
        if (!content) {
          continue;
        }
        var media = String(node.getAttribute('media') || '').trim();
        if (!media) {
          if (!fallback) {
            fallback = content;
          }
          continue;
        }
        try {
          if (window.matchMedia(media).matches) {
            return content;
          }
        } catch (_error) {
        }
      }
      return fallback;
    } catch (_error) {
      return '';
    }
  }

  function hasDarkToken(value) {
    return String(value || '').toLowerCase().split(/\\s+/).indexOf('dark') >= 0;
  }

  function resolveSupportsDarkAppearance() {
    try {
      var meta = document.querySelector('meta[name="color-scheme"]');
      if (meta && hasDarkToken(meta.getAttribute('content') || '')) {
        return true;
      }
      var rootScheme = window.getComputedStyle(document.documentElement).colorScheme || '';
      if (hasDarkToken(rootScheme)) {
        return true;
      }
      if (document.body) {
        var bodyScheme = window.getComputedStyle(document.body).colorScheme || '';
        if (hasDarkToken(bodyScheme)) {
          return true;
        }
      }
    } catch (_error) {
    }
    return false;
  }

  function resolveNodeBackgroundColor(node, backgrounds) {
    var path = [];
    var color = '';
    for (var current = node; current && current !== document; current = current.parentElement) {
      if (backgrounds.has(current)) {
        color = backgrounds.get(current);
        break;
      }
      path.push(current);
      color = computedColorToHex(window.getComputedStyle(current).backgroundColor || '', 0.8);
      if (color) break;
    }
    for (var index = 0; index < path.length; index++) {
      backgrounds.set(path[index], color);
    }
    return color;
  }

  function resolveDeclaredPageBackgroundColor() {
    var nodes = [document.documentElement, document.body];
    for (var index = 0; index < nodes.length; index += 1) {
      var node = nodes[index];
      if (!node) {
        continue;
      }
      var backgroundColor = window.getComputedStyle(node).backgroundColor || '';
      var hex = computedColorToHex(backgroundColor, 0.8);
      if (hex) {
        return hex;
      }
    }
    return '';
  }

  function resolveViewportBackgroundColor() {
    var width = Math.max(1, window.innerWidth || document.documentElement.clientWidth || 1);
    var height = Math.max(1, window.innerHeight || document.documentElement.clientHeight || 1);
    var sampleXFactors = [0.2, 0.5, 0.8];
    var sampleYFactors = [0.08, 0.24, 0.48];
    var backgrounds = new WeakMap();
    var counts = {};
    var bestColor = '';
    var bestCount = 0;
    for (var yIndex = 0; yIndex < sampleYFactors.length; yIndex += 1) {
      var sampleY = Math.max(1, Math.min(height - 1, Math.floor(height * sampleYFactors[yIndex])));
      for (var xIndex = 0; xIndex < sampleXFactors.length; xIndex += 1) {
        var sampleX = Math.max(0, Math.min(width - 1, Math.floor(width * sampleXFactors[xIndex])));
        var color = resolveNodeBackgroundColor(document.elementFromPoint(sampleX, sampleY), backgrounds);
        if (!color) {
          continue;
        }
        counts[color] = (counts[color] || 0) + 1;
        // Five matches are an absolute majority of the nine samples.
        if (counts[color] >= 5) return color;
        if (counts[color] > bestCount) {
          bestCount = counts[color];
          bestColor = color;
        }
      }
    }
    return bestCount >= 2 ? bestColor : '';
  }

  function resolvePageBackgroundColor() {
    return resolveViewportBackgroundColor() || resolveDeclaredPageBackgroundColor();
  }

  function buildSnapshot() {
    return {
      themeColor: metaColorToHex(readMetaThemeColor()),
      pageBackgroundColor: resolvePageBackgroundColor(),
      prefersDarkScheme: !!(window.matchMedia && window.matchMedia('(prefers-color-scheme: dark)').matches),
      supportsDarkAppearance: resolveSupportsDarkAppearance()
    };
  }
`;

// A native quiet sample acknowledges the previous mutation. Send no colors from
// the observer so the sampling coordinator can defer layout reads while scrolling.
export const PAGE_CHROME_THEME_PROBE_SCRIPT: string = `
(function () {
  if (window.top !== window) return '';
  // Only this top document can be sampled. Reuse a positive match while it
  // still belongs to this document. Never cache the absence of a field.
  var protectedSelector = '${PROTECTED_FIELDS}';
  var fieldRef = null;
  var fieldIndex = -1;
  function restricted() {
    try {
      if (${PROTECTED_HOST.toString()}.test(location.hostname) ||
          ${PROTECTED_PATH.toString()}.test(location.pathname)) return true;
      var field = fieldRef ? fieldRef.deref() :
        fieldIndex >= 0 ? document.getElementsByTagName('input')[fieldIndex] : null;
      if (field && document.contains(field) && field.matches(protectedSelector)) return true;
      field = document.querySelector(protectedSelector);
      // Older engines can retain an index in the live collection instead of
      // holding a detached form element alive after a dialog is dismissed.
      fieldRef = field && typeof WeakRef === 'function' ? new WeakRef(field) : null;
      fieldIndex = field && !fieldRef ? Array.prototype.indexOf.call(document.getElementsByTagName('input'), field) : -1;
      return !!field;
    } catch (_) { return true; }
  }
  if (restricted()) return '';

${PAGE_CHROME_THEME_SNAPSHOT_SCRIPT}

  function watchTheme() {
    var state = window.__airaPageChromeThemeSignalInstalled;
    if (state) {
      state.pendingUntil = 0;
      return;
    }
    if (typeof MutationObserver !== 'function') return;
    state = { pendingUntil: 0, hiddenChange: false };
    var failedBridge = null;
    var retryAfter = 0;

    function changed() {
      if (document.visibilityState === 'hidden') {
        state.hiddenChange = true;
        return;
      }
      var now = Date.now();
      if (state.pendingUntil > now) return;
      try {
        var bridge = window.__airaUserScriptNativeBridge;
        if (!bridge || (bridge === failedBridge && now < retryAfter) ||
            typeof bridge.pageChromeThemeSignal !== 'function' || restricted()) return;
        // A tab switch can cancel the pending native sample. A later mutation
        // may then signal again without a timer or a periodic retry.
        state.pendingUntil = now + 2000;
        bridge.pageChromeThemeSignal('{"reason":"theme-change"}');
        failedBridge = null;
      } catch (_) {
        // A replacement bridge can signal immediately. Retry the failed one
        // only on a later change, using the same cooldown as a pending signal.
        state.pendingUntil = 0;
        failedBridge = bridge;
        retryAfter = now + 2000;
      }
    }

    function themeNode(node) {
      return node.tagName === 'STYLE' || (node.tagName === 'LINK' && node.rel === 'stylesheet') ||
        (node.tagName === 'META' && (node.name === 'theme-color' || node.name === 'color-scheme'));
    }

    function themeList(nodes) {
      for (var i = 0; i < nodes.length; i++) if (themeNode(nodes[i])) return true;
      return false;
    }

    var observer = new MutationObserver(function (records) {
      if (!window.document || state.pendingUntil > Date.now()) return;
      for (var i = 0; i < records.length; i++) {
        var record = records[i];
        if (record.target === document.documentElement || record.target === document.body ||
          themeNode(record.target) || record.attributeName === 'name' ||
          themeList(record.addedNodes) || themeList(record.removedNodes)) {
          changed();
          return;
        }
      }
    });
    var attributes = {
      attributes: true, attributeFilter: ['class', 'style', 'data-theme', 'data-color-mode', 'data-color-scheme']
    };
    observer.observe(document.documentElement, attributes);
    if (document.body) observer.observe(document.body, attributes);
    if (document.head) observer.observe(document.head, {
      childList: true, subtree: true, attributes: true, attributeFilter: ['name', 'content', 'media']
    });
    window.__airaPageChromeThemeSignalInstalled = state;
    document.addEventListener('visibilitychange', function () {
      if (document.visibilityState === 'visible' && state.hiddenChange) {
        state.hiddenChange = false;
        state.pendingUntil = 0;
        changed();
      }
    });
    window.addEventListener('pageshow', function (event) {
      if (event.persisted) changed();
    });
    var query = window.matchMedia && window.matchMedia('(prefers-color-scheme: dark)');
    if (query && query.addEventListener) query.addEventListener('change', changed);
  }

  try { watchTheme(); } catch (_) {}
  try { return JSON.stringify(buildSnapshot()); } catch (_) { return ''; }
})();
`;
