import { WebAppearancePolicy } from '../web/WebAppearancePolicy';

// Only prepared, locally imported home documents need a CSS bootstrap. Use the
// same style for a cold start and a live theme change without reloading Home.
export function buildImportedHomepageAppearanceScript(policy: WebAppearancePolicy): string {
  return `
(function airaWebAppearanceBootstrap() {
  if (window.top !== window || location.protocol !== 'file:') return;
  var background = ${JSON.stringify(policy.backgroundColor)};
  var colorScheme = ${JSON.stringify(policy.prefersDarkColorScheme ? 'dark' : 'light')};
  function apply() {
    var root = document.documentElement;
    if (!root) return;
    var styleId = '__airaWebAppearanceBootstrapStyle';
    var style = document.getElementById(styleId);
    if (!style) {
      style = document.createElement('style');
      style.id = styleId;
      (document.head || root).appendChild(style);
    }
    root.style.colorScheme = colorScheme;
    style.textContent = 'html, body { background-color: ' + background + '; color-scheme: ' + colorScheme + '; }';
  }
  if (document.documentElement) apply();
  else document.addEventListener('DOMContentLoaded', apply, { once: true });
})();
`;
}

export function buildHomepageDocumentScripts(
  bridge: ScriptItem,
  appearance: WebAppearancePolicy,
  isRemoteUrlHomepage: boolean
): ScriptItem[] {
  if (isRemoteUrlHomepage) {
    return [bridge];
  }
  const local: ScriptItem = {
    script: buildImportedHomepageAppearanceScript(appearance),
    scriptRules: ['file://']
  };
  return [local, bridge];
}

/**
 * Resolves the `scriptRules` entry for a document URL.
 *
 * ArkWeb does not accept a `.*` wildcard outside HTTP(S) and `data:`, and for a
 * custom protocol it requires the rule to be the `scheme://` form (Huawei documents
 * `resource://` as the example). A full `file:///...` path is rejected too, which is
 * why an exact-URL rule still injected nothing. Returning the bare scheme prefix is
 * therefore the only form that both parses and matches the imported home document.
 *
 * HTTP(S) and `data:` keep the wildcard: it already matched correctly there, and
 * narrowing it would silently drop injection on parent/child frames.
 */
export function resolveDocumentStartScriptRule(documentUrl: string): string {
  const normalizedUrl = documentUrl.trim();
  if (normalizedUrl.length <= 0) {
    return '';
  }
  const separatorIndex = normalizedUrl.indexOf('://');
  if (separatorIndex <= 0) {
    return '';
  }
  const scheme = normalizedUrl.substring(0, separatorIndex).toLowerCase();
  if (scheme === 'http' || scheme === 'https' || scheme === 'data' || scheme === 'about') {
    return '.*';
  }
  return `${scheme}://`;
}
