import {
  isRestrictedWebDocument,
  PROTECTED_HOST,
  PROTECTED_PATH,
  PROTECTED_FIELDS
} from '../../services/web/WebDocumentInjectionPolicy';

export function isSensitiveMediaPage(url: string): boolean {
  return !/^https?:[/][/](?:[^/?#@]*@)?[^/?#:@]+(?=[:/?#]|$)/i.test(url.trim()) ||
    isRestrictedWebDocument(url);
}

// Recheck after redirects and for each accessible child document. A form may be
// rendered without a navigation, or hosted on an otherwise ordinary media page.
export const MEDIA_DOCUMENT_POLICY_SCRIPT: string = `
  function isSignInDocument(doc) {
    try {
      var target = doc || document;
      var loc = target.location || (target === document ? location : null);
      if (!loc || ${PROTECTED_HOST.toString()}.test(loc.hostname || '') ||
        ${PROTECTED_PATH.toString()}.test(loc.pathname || '')) {
        return true;
      }
      return !!target.querySelector('${PROTECTED_FIELDS}');
    } catch (_) {
      return true;
    }
  }

  // An inherited about:blank document has no sign-in URL of its own. Skip opaque
  // documents but keep walking: the next ancestor may be accessible again.
  function isVideoTakeoverAllowed() {
    try {
      var frame = window;
      for (var depth = 0; depth <= 32; depth++) {
        var doc = null;
        try { doc = frame.document; } catch (_) {}
        if (doc || frame === window) {
          if (frame.__airaVideoTakeoverDisabled || isSignInDocument(doc)) return false;
          var bridge = frame.__airaPageBehaviorNativeBridge;
          if (bridge && typeof bridge.isVideoTakeoverEnabled === 'function' &&
            !bridge.isVideoTakeoverEnabled()) return false;
        }
        var ancestor = frame.parent;
        if (!ancestor || ancestor === frame) return true;
        frame = ancestor;
      }
    } catch (_) {}
    return false;
  }
`;
