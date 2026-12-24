import { url } from '@kit.ArkTS';
import { normalizeUrl } from '../../common/utils/UrlUtils';
import { WebAppLaunchTarget } from '../../data/webapps/WebAppInstallModels';
import { WebAppScopeService } from './WebAppScopeService';

export interface WebAppLaunchAddress {
  launchUrl: string;
  origin: string;
}

// Accept a complete web address, never a search query or a link extracted from prose.
export function parseWebAppLaunchAddress(input: string): WebAppLaunchAddress | undefined {
  const text = input.trim();
  if (text.length === 0 || /[\s\\\x00-\x1f\x7f]/.test(text)) {
    return undefined;
  }
  try {
    const candidate = normalizeUrl(text);
    const authority = /^https?:\/\/([^/?#]+)/i.exec(candidate);
    if (authority === null || authority[1].includes('@') || authority[1].endsWith(':')) {
      return undefined;
    }
    const parsed = url.URL.parseURL(candidate);
    const host = parsed.hostname;
    if (host.length === 0 || host.startsWith('.') || host.includes('..') ||
      (parsed.protocol !== 'http:' && parsed.protocol !== 'https:') ||
      parsed.username.length > 0 || parsed.password.length > 0) {
      return undefined;
    }
    // Preserve path, query and fragment verbatim, including signed URLs and hash routes.
    return { launchUrl: parsed.origin + candidate.substring(authority[0].length), origin: parsed.origin };
  } catch (_error) {
    return undefined;
  }
}

export function resolveWebAppLaunchTarget(previous: WebAppLaunchTarget, address: WebAppLaunchAddress): WebAppLaunchTarget {
  const scope = new WebAppScopeService();
  const keepManifest = scope.isInScope(address.launchUrl, previous.scope, previous.origin).inScope;
  return {
    launchUrl: address.launchUrl,
    origin: address.origin,
    scope: keepManifest ? previous.scope : '',
    manifestUrl: keepManifest ? previous.manifestUrl : '',
    display: keepManifest ? previous.display : '',
    themeColor: keepManifest ? previous.themeColor : '',
    backgroundColor: keepManifest ? previous.backgroundColor : ''
  };
}
