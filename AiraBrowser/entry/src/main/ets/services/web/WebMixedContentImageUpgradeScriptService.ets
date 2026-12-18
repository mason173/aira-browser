import { WEB_DOCUMENT_RESTRICTED_EXPRESSION } from './WebDocumentInjectionPolicy';

// Keep ArkWeb's mixed-content policy. Resource errors do not expose a cause,
// so only retry a browser-selected HTTP resource on the failing element.
const MIXED_CONTENT_IMAGE_UPGRADE_SCRIPT: string = `
(function () {
  function restricted() { return ${WEB_DOCUMENT_RESTRICTED_EXPRESSION}; }
  if (location.protocol !== 'https:' || restricted()) return;
  var retried = new WeakSet();

  function matches(raw, selected) {
    if (!/^http:[/][/]/i.test(raw)) return false;
    try {
      var url = new URL(raw);
      return !url.username && !url.password && (!selected || url.href === selected);
    } catch (_) { return false; }
  }

  function upgrade(node, attribute, value, offset) {
    if (retried.has(node) || restricted()) return false;
    retried.add(node);
    node.setAttribute(attribute, value.slice(0, offset) + 'https' + value.slice(offset + 4));
    return true;
  }

  function upgradeSource(node, selected) {
    var value = node.getAttribute('src') || '';
    var raw = value.trimStart();
    return matches(raw, selected) && upgrade(node, 'src', value, value.length - raw.length);
  }

  function upgradeCandidate(node, selected) {
    var value = node.getAttribute('srcset');
    if (!value || !/http:[/][/]/i.test(value)) return false;
    // A URL can contain commas (data URLs and signed query strings). Read the
    // whole URL token, then skip the descriptor up to the next separator.
    var tokens = /[^,\\t\\n\\f\\r ][^\\t\\n\\f\\r ]*/g;
    var match;
    while ((match = tokens.exec(value))) {
      var raw = match[0];
      var end = raw.length;
      while (end > 0 && raw[end - 1] === ',') end--;
      if (matches(raw.slice(0, end), selected)) return upgrade(node, 'srcset', value, match.index);
      if (end !== raw.length) continue;
      var comma = value.indexOf(',', tokens.lastIndex);
      if (comma < 0) break;
      tokens.lastIndex = comma + 1;
    }
    return false;
  }

  function retryImage(image) {
    var selected = image.currentSrc;
    var picture = image.parentElement && image.parentElement.tagName === 'PICTURE';
    if (!selected && (picture || image.hasAttribute('srcset'))) return;
    if (selected && !/^http:[/][/]/i.test(selected)) return;
    // A picture reports the error on its img, even when a source supplied the URL.
    if (picture) {
      for (var source = image.previousElementSibling; source; source = source.previousElementSibling) {
        if (source.tagName === 'SOURCE' && upgradeCandidate(source, selected)) {
          retried.add(image);
          return;
        }
      }
    }
    if (!upgradeCandidate(image, selected)) upgradeSource(image, selected);
  }

  document.addEventListener('error', function (event) {
    var node = event.target;
    if (!event.isTrusted || !node || node.ownerDocument !== document || !node.isConnected || retried.has(node)) return;
    if (node.tagName === 'IMG') {
      retryImage(node);
      return;
    }
    var media = node.tagName === 'SOURCE' ? node.parentElement : node;
    if (!media || (media.tagName !== 'VIDEO' && media.tagName !== 'AUDIO') ||
      media.srcObject || media.readyState !== media.HAVE_NOTHING) return;
    if (media === node) {
      upgradeSource(media, media.currentSrc);
      return;
    }
    // Changing a child source needs a new selection. Never interrupt a
    // working fallback or reselect the same media element repeatedly.
    if (media.networkState !== media.NETWORK_NO_SOURCE || media.hasAttribute('src') ||
      retried.has(media) || !upgradeSource(node, media.currentSrc)) return;
    retried.add(media);
    media.load();
  }, true);
})();
`;

export class WebMixedContentImageUpgradeScriptService {
  buildDocumentStartScriptItem(): ScriptItem {
    return {
      script: MIXED_CONTENT_IMAGE_UPGRADE_SCRIPT,
      scriptRules: ['*']
    };
  }
}
