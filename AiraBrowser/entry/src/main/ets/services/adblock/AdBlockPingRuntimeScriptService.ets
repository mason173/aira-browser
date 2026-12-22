// Installed by discovery only after the native policy confirms the calling document.
export const AD_BLOCK_PING_INSTALLER: string = `
  function installPing(allowed) {
    var active = true;
    var mark = function(rawUrl) {
      try {
        // Leave arbitrary URL coercion (including getters) to the original method.
        if (!active || !allowed()) return;
        var href = typeof rawUrl === 'string' ? rawUrl :
          Object.getOwnPropertyDescriptor(URL.prototype, 'href').get.call(rawUrl);
        var url = new URL(href, document.baseURI || location.href);
        if (url.protocol !== 'http:' && url.protocol !== 'https:') {
          return;
        }
        var bridge = window.__airaAdBlockPingNativeBridge;
        if (bridge && typeof bridge.mark === 'function') {
          bridge.mark(url.href);
        }
      } catch (_error) {}
    };
    try {
      var prototype = typeof Navigator === 'function' && Navigator.prototype
        ? Navigator.prototype
        : Object.getPrototypeOf(navigator);
      var descriptor = Object.getOwnPropertyDescriptor(prototype, 'sendBeacon');
      if (descriptor && typeof descriptor.value === 'function') {
        var wrapped = function(url) {
          mark(url);
          return descriptor.value.apply(this, arguments);
        };
        Object.defineProperty(prototype, 'sendBeacon', { value: wrapped });
      }
    } catch (_error) {}
    var markAnchorPings = function(event) {
      try {
        var path = typeof event.composedPath === 'function' ? event.composedPath() : [];
        var anchor = null;
        for (var index = 0; index < path.length; index += 1) {
          var candidate = path[index];
          if (candidate && String(candidate.localName || '').toLowerCase() === 'a' && candidate.hasAttribute('ping')) {
            anchor = candidate;
            break;
          }
        }
        if (!anchor) {
          return;
        }
        String(anchor.getAttribute('ping') || '').trim().split(/\\s+/).forEach(mark);
      } catch (_error) {}
    };
    try {
      document.addEventListener('click', markAnchorPings, true);
      document.addEventListener('auxclick', markAnchorPings, true);
    } catch (_error) {}
    return function () {
      active = false;
      try {
        if (wrapped && Object.getOwnPropertyDescriptor(prototype, 'sendBeacon').value === wrapped) {
          Object.defineProperty(prototype, 'sendBeacon', descriptor);
        }
      } catch (_) {}
      document.removeEventListener('click', markAnchorPings, true);
      document.removeEventListener('auxclick', markAnchorPings, true);
    };
  }
`;
