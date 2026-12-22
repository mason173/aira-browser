import {
  BrowserResolvedThemeMode,
  BrowserThemePaletteId
} from '../../common/models/BrowserModels';
import { BrowserTabState } from '../tabs/TabManager';
import { SavedSiteSettingRepository } from '../../data/browser/SavedSiteSettingRepository';
import { BrowserThemePaletteService } from '../../services/theme/BrowserThemePaletteService';

export interface WebAppearancePolicy {
  readonly darkMode: WebDarkMode;
  readonly forceDarkAccess: boolean;
  readonly backgroundColor: string;
  readonly prefersDarkColorScheme: boolean;
}

// Without an explicit surface policy follow the system, never force conversion.
const DEFAULT_WEB_APPEARANCE_POLICY: WebAppearancePolicy = {
  darkMode: WebDarkMode.Auto,
  forceDarkAccess: false,
  backgroundColor: '#FFFFFF',
  prefersDarkColorScheme: false
};

export interface WebAppearancePolicyThemeRequest {
  paletteId: BrowserThemePaletteId;
  resolvedThemeMode: BrowserResolvedThemeMode;
  forceDarkWebContentEnabled?: boolean;
}

export function resolveWebAppearancePolicy(
  policy?: WebAppearancePolicy
): WebAppearancePolicy {
  if (policy === undefined) {
    return DEFAULT_WEB_APPEARANCE_POLICY;
  }
  // A hosted node reads this for several attributes and its update signature.
  // Policies are immutable, so these reads can share the cached value.
  return policy;
}

// Only On can request native conversion. A site may opt out of conversion while
// still receiving its own prefers-color-scheme: dark styles.
export function createWebAppearancePolicy(
  darkMode: WebDarkMode,
  allowConversion: boolean,
  backgroundColor: string,
  darkWhenAuto: boolean = false
): WebAppearancePolicy {
  return {
    darkMode: darkMode,
    forceDarkAccess: darkMode === WebDarkMode.On && allowConversion,
    backgroundColor: backgroundColor,
    prefersDarkColorScheme: darkMode === WebDarkMode.On || (darkMode === WebDarkMode.Auto && darkWhenAuto)
  };
}

export function resolveWebContentAppearance(
  mode: BrowserResolvedThemeMode,
  forceDarkEnabled: boolean,
  backgroundColor: string,
  siteDisabled: boolean = false
): WebAppearancePolicy {
  const preferDark = mode === 'dark' && forceDarkEnabled;
  return createWebAppearancePolicy(
    preferDark ? WebDarkMode.On : WebDarkMode.Off, !siteDisabled, backgroundColor
  );
}

export function resolveWebAppearancePolicyForTheme(
  request: WebAppearancePolicyThemeRequest,
  paletteService: BrowserThemePaletteService = new BrowserThemePaletteService()
): WebAppearancePolicy {
  return resolveWebContentAppearance(
    request.resolvedThemeMode,
    request.forceDarkWebContentEnabled !== false,
    paletteService.resolvePageBackground(request.paletteId, request.resolvedThemeMode)
  );
}

// One cache per browser window. Preview config reads must never move the active
// navigation baseline. Only store policy values, not URLs or tab references.
export class BrowserWebAppearanceCoordinator {
  private paletteService: BrowserThemePaletteService;
  private siteSettings: SavedSiteSettingRepository;
  private paletteId?: BrowserThemePaletteId;
  private mode?: BrowserResolvedThemeMode;
  private enabled: boolean = false;
  private standard?: WebAppearancePolicy;
  private excepted?: WebAppearancePolicy;
  private activeTabId: string = '';
  private activeUsesException: boolean = false;

  constructor(paletteService: BrowserThemePaletteService, siteSettings: SavedSiteSettingRepository) {
    this.paletteService = paletteService;
    this.siteSettings = siteSettings;
  }

  resolve(request: WebAppearancePolicyThemeRequest, tab: BrowserTabState | undefined, active: boolean): WebAppearancePolicy {
    const enabled = request.forceDarkWebContentEnabled !== false;
    if (this.standard === undefined || this.paletteId !== request.paletteId ||
      this.mode !== request.resolvedThemeMode) {
      this.standard = resolveWebAppearancePolicyForTheme(request, this.paletteService);
      this.excepted = undefined;
      this.paletteId = request.paletteId;
      this.mode = request.resolvedThemeMode;
      this.enabled = enabled;
    } else if (this.enabled !== enabled) {
      this.standard = resolveWebContentAppearance(request.resolvedThemeMode, enabled, this.standard.backgroundColor);
      this.enabled = enabled;
    }
    const disabled = this.standard.forceDarkAccess && tab !== undefined && this.usesException(tab);
    if (active) {
      this.activeTabId = tab?.id ?? '';
      this.activeUsesException = disabled;
    }
    if (!disabled) {
      return this.standard;
    }
    if (this.excepted === undefined) {
      this.excepted = resolveWebContentAppearance(request.resolvedThemeMode, enabled, this.standard.backgroundColor, true);
    }
    return this.excepted;
  }

  tracksSiteAppearance(): boolean {
    return this.standard?.forceDarkAccess === true &&
      (this.activeUsesException || this.siteSettings.hasForceDarkExceptions());
  }

  needsNavigationRefresh(tab: BrowserTabState): boolean {
    return this.activeTabId === tab.id && this.standard?.forceDarkAccess === true &&
      this.activeUsesException !== this.usesException(tab);
  }

  private usesException(tab: BrowserTabState): boolean {
    if (!this.siteSettings.hasForceDarkExceptions()) {
      return false;
    }
    const pending = tab.pendingUrl.trim();
    return this.siteSettings.isForceDarkDisabled(pending.length > 0 ? pending : tab.url, tab.profileId);
  }
}
