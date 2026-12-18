import { isRestrictedWebDocument } from '../../services/web/WebDocumentInjectionPolicy';
import { PAGE_CHROME_THEME_PROBE_SCRIPT } from '../../services/web/WebPageChromeThemeScript';
import { webview } from '@kit.ArkWeb';
import { BrowserTabState } from '../tabs/TabManager';

export interface BrowserPageChromeThemeSnapshot {
  themeColor: string;
  pageBackgroundColor: string;
  prefersDarkScheme: boolean;
  supportsDarkAppearance: boolean;
}

export interface BrowserPageChromeThemeProbeHost {
  applyPageChromeTheme: (tabId: string, snapshot: BrowserPageChromeThemeSnapshot) => void;
}

export interface BrowserPageChromeThemeProbeDispatchHost extends BrowserPageChromeThemeProbeHost {
  resolveTab: (tabId: string) => BrowserTabState | undefined;
  resolveController: (tabId: string) => webview.WebviewController | undefined;
}

export type BrowserPageChromeThemeProbeResult = BrowserPageChromeThemeSnapshot;

export class BrowserPageChromeThemeProbe {
  runPageChromeThemeProbe(
    tabId: string,
    host: BrowserPageChromeThemeProbeDispatchHost
  ): void {
    const tab = host.resolveTab(tabId);
    const controller = host.resolveController(tabId);
    if (tab === undefined || controller === undefined || tab.isHome || isRestrictedWebDocument(tab.url) ||
      isRestrictedWebDocument(tab.pendingUrl) || tab.runtimeState === 'cold' ||
      tab.runtimeState === 'discarded' || tab.runtimeState === 'suspended') {
      return;
    }
    const url: string = tab.url;
    const pendingUrl: string = tab.pendingUrl;
    try {
      controller.runJavaScript(this.buildProbeScript())
        .then((rawResult: string) => {
          const current = host.resolveTab(tabId);
          if (!current || current.isHome || current.url !== url || current.pendingUrl !== pendingUrl ||
            controller !== host.resolveController(tabId)) {
            return;
          }
          const normalized = this.normalizeRawResult(rawResult);
          if (normalized.length > 0) {
            host.applyPageChromeTheme(tabId, this.parseProbeResult(normalized));
          }
        })
        .catch((_error: Error) => {});
    } catch (_error) {
    }
  }

  parseProbeResult(rawResult: string): BrowserPageChromeThemeProbeResult {
    const normalized = this.normalizeRawResult(rawResult);
    if (normalized.length === 0) {
      return this.buildEmptyResult();
    }
    try {
      const parsed = JSON.parse(normalized) as Record<string, string | boolean>;
      const themeColor = this.normalizeColorValue(parsed['themeColor']);
      const pageBackgroundColor = this.normalizeColorValue(parsed['pageBackgroundColor']);
      const prefersDarkScheme = parsed['prefersDarkScheme'] === true;
      const supportsDarkAppearance = parsed['supportsDarkAppearance'] === true;
      return {
        themeColor: themeColor,
        pageBackgroundColor: pageBackgroundColor,
        prefersDarkScheme: prefersDarkScheme,
        supportsDarkAppearance: supportsDarkAppearance
      };
    } catch (_error) {
      return this.buildEmptyResult();
    }
  }

  buildProbeScript(): string {
    return PAGE_CHROME_THEME_PROBE_SCRIPT;
  }

  private normalizeRawResult(rawResult: string): string {
    const trimmed = rawResult.trim();
    if (trimmed.length === 0 || trimmed === 'null' || trimmed === 'undefined') {
      return '';
    }
    if ((trimmed.startsWith('"') && trimmed.endsWith('"')) || (trimmed.startsWith("'") && trimmed.endsWith("'"))) {
      try {
        const parsed = JSON.parse(trimmed) as string;
        if (typeof parsed === 'string') {
          return parsed.trim();
        }
      } catch (_error) {
        return trimmed.substring(1, trimmed.length - 1).trim();
      }
    }
    return trimmed;
  }

  private normalizeColorValue(value: string | boolean | undefined): string {
    if (typeof value !== 'string') {
      return '';
    }
    const normalized = value.trim().toUpperCase();
    return /^#[0-9A-F]{6}$/.test(normalized) ? normalized : '';
  }

  private buildEmptyResult(): BrowserPageChromeThemeProbeResult {
    return {
      themeColor: '',
      pageBackgroundColor: '',
      prefersDarkScheme: false,
      supportsDarkAppearance: false
    };
  }
}
