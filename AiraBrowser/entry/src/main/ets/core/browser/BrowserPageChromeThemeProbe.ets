import { PAGE_CHROME_THEME_SNAPSHOT_SCRIPT } from '../../services/web/WebPageChromeThemeScript';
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
    if (tab === undefined || controller === undefined || tab.isHome || tab.runtimeState === 'cold' ||
      tab.runtimeState === 'discarded' || tab.runtimeState === 'suspended') {
      return;
    }
    try {
      controller.runJavaScript(this.buildProbeScript())
        .then((rawResult: string) => {
          const result = this.parseProbeResult(rawResult);
          host.applyPageChromeTheme(tabId, {
            themeColor: result.themeColor,
            pageBackgroundColor: result.pageBackgroundColor,
            prefersDarkScheme: result.prefersDarkScheme,
            supportsDarkAppearance: result.supportsDarkAppearance
          });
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
    return `
(() => {
  try {
${PAGE_CHROME_THEME_SNAPSHOT_SCRIPT}
    return JSON.stringify(buildSnapshot());
  } catch (error) {
    return '';
  }
})()
`;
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
