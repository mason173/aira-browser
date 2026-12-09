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

export const PAGE_CHROME_THEME_SIGNAL_SCRIPT: string = `
(function () {
  if (window.__airaPageChromeThemeSignalInstalled === true) {
    return;
  }
  window.__airaPageChromeThemeSignalInstalled = true;
  var lastSignature = '';
  var signalTimer = -1;
  var trailingSignalTimer = -1;
  var bridgeRetryTimer = -1;
  var bridgeRetryCount = 0;
  var followupTimers = [];

${PAGE_CHROME_THEME_SNAPSHOT_SCRIPT}

  function readAttribute(node, name) {
    try {
      return node ? String(node.getAttribute(name) || '') : '';
    } catch (_error) {
      return '';
    }
  }

  function readMetaSignature() {
    try {
      return Array.from(document.querySelectorAll('meta[name="theme-color"], meta[name="color-scheme"]'))
        .map(function (node) {
          return [
            readAttribute(node, 'name'),
            readAttribute(node, 'media'),
            readAttribute(node, 'content')
          ].join('=');
        })
        .join('|');
    } catch (_error) {
      return '';
    }
  }

  function buildSignature(snapshot) {
    var root = document.documentElement;
    var body = document.body;
    return [
      readAttribute(root, 'class'),
      readAttribute(root, 'style'),
      readAttribute(root, 'data-theme'),
      readAttribute(root, 'data-color-mode'),
      readAttribute(root, 'data-color-scheme'),
      readAttribute(body, 'class'),
      readAttribute(body, 'style'),
      readAttribute(body, 'data-theme'),
      readAttribute(body, 'data-color-mode'),
      readAttribute(body, 'data-color-scheme'),
      readMetaSignature(),
      snapshot.themeColor,
      snapshot.pageBackgroundColor,
      snapshot.prefersDarkScheme ? 'prefersDark' : 'prefersLight',
      snapshot.supportsDarkAppearance ? 'supportsDark' : 'noDark'
    ].join('\\n');
  }

  function notify(reason) {
    try {
      var snapshot = buildSnapshot();
      var signature = buildSignature(snapshot);
      if (signature === lastSignature) {
        return;
      }
      var bridge = window.__airaPageChromeThemeNativeBridge;
      if (bridge && typeof bridge.onSignal === 'function') {
        bridge.onSignal(JSON.stringify({
          reason: String(reason || ''),
          timestamp: Date.now(),
          themeColor: snapshot.themeColor,
          pageBackgroundColor: snapshot.pageBackgroundColor,
          prefersDarkScheme: snapshot.prefersDarkScheme,
          supportsDarkAppearance: snapshot.supportsDarkAppearance
        }));
        lastSignature = signature;
        bridgeRetryCount = 0;
        if (bridgeRetryTimer >= 0) {
          clearTimeout(bridgeRetryTimer);
          bridgeRetryTimer = -1;
        }
        return;
      }
      if (bridgeRetryTimer < 0 && bridgeRetryCount < 12) {
        bridgeRetryCount += 1;
        bridgeRetryTimer = setTimeout(function () {
          bridgeRetryTimer = -1;
          notify(reason);
        }, 160);
      }
    } catch (_error) {
    }
  }

  function sampleAfterFrame(reason) {
    try {
      window.requestAnimationFrame(function () {
        notify(reason);
      });
    } catch (_error) {
      notify(reason);
    }
  }

  function schedule(reason, delayMs) {
    var delay = typeof delayMs === 'number' ? delayMs : 80;
    if (delay <= 0) {
      sampleAfterFrame(reason);
      return;
    }
    if (signalTimer < 0) {
      signalTimer = setTimeout(function () {
        signalTimer = -1;
        sampleAfterFrame(reason);
      }, delay);
      return;
    }
    if (trailingSignalTimer >= 0) {
      clearTimeout(trailingSignalTimer);
    }
    trailingSignalTimer = setTimeout(function () {
      trailingSignalTimer = -1;
      sampleAfterFrame(reason);
    }, Math.min(160, delay));
  }

  function scheduleFollowups(reason) {
    followupTimers.forEach(function (timer) {
      clearTimeout(timer);
    });
    followupTimers = [80, 240, 720, 1500].map(function (delay) {
      return setTimeout(function () {
        notify(reason);
      }, delay);
    });
  }

  function observeAttributes(node, reason) {
    try {
      if (!node || typeof MutationObserver !== 'function') {
        return;
      }
      var observer = new MutationObserver(function () {
        schedule(reason);
      });
      observer.observe(node, {
        attributes: true,
        attributeFilter: ['class', 'style', 'data-theme', 'data-color-mode', 'data-color-scheme']
      });
    } catch (_error) {
    }
  }

  function observeHead() {
    try {
      if (!document.head || typeof MutationObserver !== 'function') {
        return;
      }
      var observer = new MutationObserver(function () {
        schedule('meta');
      });
      observer.observe(document.head, {
        childList: true,
        subtree: true,
        attributes: true,
        attributeFilter: ['name', 'content', 'media']
      });
    } catch (_error) {
    }
  }

  function observeBodyWhenReady() {
    if (document.body) {
      observeAttributes(document.body, 'body');
      schedule('body-ready');
      return;
    }
    document.addEventListener('DOMContentLoaded', function () {
      observeAttributes(document.body, 'body');
      schedule('body-ready');
    }, { once: true });
  }

  observeAttributes(document.documentElement, 'root');
  observeBodyWhenReady();
  observeHead();
  schedule('install', 180);
  scheduleFollowups('install');
  document.addEventListener('DOMContentLoaded', function () {
    schedule('dom-ready');
    scheduleFollowups('dom-ready');
  }, { once: true });
  window.addEventListener('load', function () {
    schedule('load');
    scheduleFollowups('load');
  }, { once: true });
  window.addEventListener('pageshow', function () {
    schedule('pageshow');
    scheduleFollowups('pageshow');
  }, true);
  try {
    if (window.matchMedia) {
      var query = window.matchMedia('(prefers-color-scheme: dark)');
      if (query && typeof query.addEventListener === 'function') {
        query.addEventListener('change', function () {
          schedule('color-scheme');
          scheduleFollowups('color-scheme');
        });
      }
    }
  } catch (_error) {
  }
})();
`;
