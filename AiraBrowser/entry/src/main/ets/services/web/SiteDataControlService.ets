import { clearWebResourceCache } from './BrowserWebResourceCache';
import { clearBrowserImageCaches } from './BrowserImageFileCache';
import { webview } from '@kit.ArkWeb';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { BrowserFingerprintPrivacyPolicyService } from '../privacy/BrowserFingerprintPrivacyPolicyService';
import { BrowserPrivacyRuntimeAdapter } from '../privacy/BrowserPrivacyRuntimeAdapter';
import {
  BrowserDataScope,
  BrowserProfileId,
  BrowserSessionPrivacyMode,
  BrowserCookiePolicySettings,
  DEFAULT_BROWSER_PROFILE_ID,
  SitePermissionRule,
  SitePermissionSettings,
  normalizeBrowserDataScope,
  normalizeBrowserProfileId,
  normalizeBrowserSessionPrivacyMode,
  resolveBrowserDataScopeForPrivacyMode
} from '../../common/models/BrowserModels';
import { CookieSnapshotRecord } from '../../data/browser/CookieSnapshotStorage';
import { PrivateModeCookieSnapshotRepository } from '../../data/browser/PrivateModeCookieSnapshotRepository';
import { RegularSessionCookieSnapshotRepository } from '../../data/browser/RegularSessionCookieSnapshotRepository';
import { PreferencesRepository } from '../../data/preferences/PreferencesRepository';
import { sharedBrowserSslDecisionCacheRuntime } from './BrowserSslDecisionCacheRuntime';
import { resolveAppResourceText } from '../../core/resources/AppResourceText';

const SITE_DATA_LOG_DOMAIN: number = 0x0000;
const SITE_DATA_LOG_TAG: string = 'SiteDataControl';
const COOKIE_CHECKPOINT_INTERVAL_MS: number = 2000;

export interface CurrentSiteDataSummary {
  cookieCount: number;
  storageUsageBytes: number;
  storageOrigin: string;
}

export interface SiteDataPolicySnapshot {
  acceptCookies: boolean;
  acceptThirdPartyCookies: boolean;
  savedPermissionCount: number;
}

export interface SiteDataBoundarySnapshot extends SiteDataPolicySnapshot {
  profileId: BrowserProfileId;
  privacyMode: BrowserSessionPrivacyMode;
  dataScope: BrowserDataScope;
  sessionPermissionCount: number;
  fullDataClearRequiresBrowserRuntime: boolean;
}

export interface SiteDataPolicySummary {
  profileId: BrowserProfileId;
  privacyMode: BrowserSessionPrivacyMode;
  dataScope: BrowserDataScope;
  summaryLine: string;
  permissionSummaryLine: string;
  canExposeProfilePermissionRules: boolean;
}

export interface SitePermissionBoundarySummary {
  profileId: BrowserProfileId;
  privacyMode: BrowserSessionPrivacyMode;
  dataScope: BrowserDataScope;
  allowCount: number;
  blockCount: number;
  summaryLine: string;
}

interface CacheRemovalResult {
  imageBytes: number;
  webCleared: boolean;
}

export interface SiteDataClearResult {
  clearedImageBytes?: number;
  webCacheUnavailable?: boolean;
  hasError: boolean;
  message: string;
  failureMessages?: string[];
}

type PrivateCookieSnapshotAction = 'capture' | 'retain' | 'discard';

export interface SiteDataClearDialogState {
  title: ResourceStr;
  message: ResourceStr;
  confirmLabel: ResourceStr;
}

export interface SiteDataClearCurrentPlan {
  profileId: BrowserProfileId;
  privacyMode: BrowserSessionPrivacyMode;
  dataScope: BrowserDataScope;
  storageOrigin: string;
  clearOriginStorage: boolean;
  summaryLine: string;
}

export interface SiteDataClearOnClosePlan {
  profileId: BrowserProfileId;
  privacyMode: BrowserSessionPrivacyMode;
  dataScope: BrowserDataScope;
  storageOrigin: string;
  clearOriginStorage: boolean;
  clearCookiesSupported: boolean;
  summaryLine: string;
}

export interface SiteDataClearAllPlan {
  profileId: BrowserProfileId;
  privacyMode: BrowserSessionPrivacyMode;
  dataScope: BrowserDataScope;
  clearWebStorage: boolean;
  clearCookies: boolean;
  clearCache: boolean;
  clearProfilePermissions: boolean;
  clearSessionPermissions: boolean;
  summaryLine: string;
}

export interface SiteDataClearSelection {
  clearWebStorage: boolean;
  clearCookies: boolean;
  clearCache: boolean;
  clearProfilePermissions: boolean;
}

interface SiteDataErasureContext {
  dataScope: BrowserDataScope;
  isSessionEphemeral: boolean;
}

export interface BrowserCookiePolicyApplyResult {
  acceptCookies: boolean;
  acceptThirdPartyCookies: boolean;
}

export interface PrivateModeCookiePreservationResult {
  hasError: boolean;
  savedCookieCount: number;
  restoredCookieCount: number;
  failedCookieCount: number;
  message: string;
}

class PrivateModeCookiePreservationResultRecord implements PrivateModeCookiePreservationResult {
  hasError: boolean;
  savedCookieCount: number;
  restoredCookieCount: number;
  failedCookieCount: number;
  message: string;

  constructor(
    hasError: boolean,
    savedCookieCount: number,
    restoredCookieCount: number,
    failedCookieCount: number,
    message: string
  ) {
    this.hasError = hasError;
    this.savedCookieCount = savedCookieCount;
    this.restoredCookieCount = restoredCookieCount;
    this.failedCookieCount = failedCookieCount;
    this.message = message;
  }
}

export class SiteDataControlService {
  // ArkWeb's regular jar is shared by all windows. A warm window must never
  // replay a cookie the user has removed since the first window opened.
  private static regularRestore?: Promise<number>;
  private static regularRestoreComplete: boolean = false;
  private static regularRestoreFailed: boolean = false;
  private static regularCaptures: Set<Promise<number>> = new Set<Promise<number>>();
  private static checkpointTimer: number = -1;
  private static nextCheckpointAt: number = 0;
  private static checkpointGeneration: number = 0;
  private privacyRuntimeAdapter: BrowserPrivacyRuntimeAdapter = new BrowserPrivacyRuntimeAdapter();
  private preferencesRepository: PreferencesRepository;
  private privateCookieSnapshotRepository?: PrivateModeCookieSnapshotRepository;
  private regularSessionCookieSnapshotRepository?: RegularSessionCookieSnapshotRepository;

  constructor(
    preferencesRepository: PreferencesRepository,
    privateCookieSnapshotRepository?: PrivateModeCookieSnapshotRepository,
    regularSessionCookieSnapshotRepository?: RegularSessionCookieSnapshotRepository
  ) {
    this.preferencesRepository = preferencesRepository;
    this.privateCookieSnapshotRepository = privateCookieSnapshotRepository;
    this.regularSessionCookieSnapshotRepository = regularSessionCookieSnapshotRepository;
  }

  async loadCurrentSiteData(
    url: string,
    origin: string,
    profileId: BrowserProfileId = DEFAULT_BROWSER_PROFILE_ID,
    privacyMode: BrowserSessionPrivacyMode = 'regular',
    dataScope?: BrowserDataScope
  ): Promise<CurrentSiteDataSummary> {
    const normalizedUrl = url.trim();
    const normalizedOrigin = this.normalizeOrigin(origin);
    const normalizedDataScope = normalizeBrowserDataScope(dataScope, normalizeBrowserSessionPrivacyMode(privacyMode));
    if (normalizedUrl.length === 0 || normalizedOrigin.length === 0 || normalizedDataScope === 'session_ephemeral') {
      return this.buildEmptyCurrentSiteDataSummary();
    }

    const origins = await webview.WebStorage.getOrigins();
    const matchedOrigin = origins.find((item: webview.WebStorageOrigin) => {
      return this.normalizeOrigin(item.origin) === normalizedOrigin;
    });
    return {
      cookieCount: this.readCookieCount(normalizedUrl),
      storageUsageBytes: matchedOrigin?.usage ?? 0,
      storageOrigin: matchedOrigin?.origin ?? ''
    };
  }

  buildEmptyCurrentSiteDataSummary(): CurrentSiteDataSummary {
    return {
      cookieCount: 0,
      storageUsageBytes: 0,
      storageOrigin: ''
    };
  }

  getBoundarySnapshot(
    profileId: BrowserProfileId = DEFAULT_BROWSER_PROFILE_ID,
    privacyMode: BrowserSessionPrivacyMode = 'regular',
    dataScope?: BrowserDataScope,
    sessionPermissionCount: number = 0
  ): SiteDataBoundarySnapshot {
    const normalizedProfileId = normalizeBrowserProfileId(profileId);
    const normalizedPrivacyMode = normalizeBrowserSessionPrivacyMode(privacyMode);
    const normalizedDataScope = normalizeBrowserDataScope(dataScope, normalizedPrivacyMode);
    return {
      acceptCookies: this.readCookieAcceptance(),
      acceptThirdPartyCookies: this.readThirdPartyCookieAcceptance(),
      savedPermissionCount: normalizedDataScope === 'session_ephemeral'
        ? 0
        : this.preferencesRepository.listSitePermissionSettings(normalizedProfileId).length,
      profileId: normalizedProfileId,
      privacyMode: normalizedPrivacyMode,
      dataScope: normalizedDataScope,
      sessionPermissionCount: normalizedDataScope === 'session_ephemeral' ? Math.max(0, sessionPermissionCount) : 0,
      fullDataClearRequiresBrowserRuntime: true
    };
  }

  buildPolicySummary(snapshot: SiteDataBoundarySnapshot): SiteDataPolicySummary {
    const cookieLabel = snapshot.acceptCookies
      ? resolveAppResourceText($r('app.string.site_data_cookies_allowed'))
      : resolveAppResourceText($r('app.string.site_data_cookies_blocked'));
    const thirdPartyLabel = snapshot.acceptThirdPartyCookies
      ? resolveAppResourceText($r('app.string.site_data_third_party_allowed'))
      : resolveAppResourceText($r('app.string.site_data_third_party_blocked'));
    const profileLabel = snapshot.profileId === DEFAULT_BROWSER_PROFILE_ID
      ? resolveAppResourceText($r('app.string.site_data_profile_regular'))
      : resolveAppResourceText($r('app.string.site_data_profile_named', snapshot.profileId));
    const privacyLabel = snapshot.privacyMode === 'private'
      ? resolveAppResourceText($r('app.string.site_data_session_private'))
      : resolveAppResourceText($r('app.string.site_data_session_regular'));
    if (snapshot.dataScope === 'session_ephemeral') {
      return {
        profileId: snapshot.profileId,
        privacyMode: snapshot.privacyMode,
        dataScope: snapshot.dataScope,
        summaryLine: resolveAppResourceText($r(
          'app.string.site_data_summary_private',
          profileLabel,
          cookieLabel,
          thirdPartyLabel,
          privacyLabel
        )),
        permissionSummaryLine: resolveAppResourceText($r(
          'app.string.site_data_permissions_private',
          snapshot.sessionPermissionCount
        )),
        canExposeProfilePermissionRules: false
      };
    }
    return {
      profileId: snapshot.profileId,
      privacyMode: snapshot.privacyMode,
      dataScope: snapshot.dataScope,
      summaryLine: resolveAppResourceText($r(
        'app.string.site_data_summary_regular',
        profileLabel,
        cookieLabel,
        thirdPartyLabel,
        privacyLabel
      )),
      permissionSummaryLine: resolveAppResourceText($r(
        'app.string.site_data_permissions_saved',
        snapshot.savedPermissionCount
      )),
      canExposeProfilePermissionRules: true
    };
  }

  buildPolicySummaryForBoundary(
    profileId: BrowserProfileId = DEFAULT_BROWSER_PROFILE_ID,
    privacyMode: BrowserSessionPrivacyMode = 'regular',
    dataScope?: BrowserDataScope,
    sessionPermissionCount: number = 0
  ): SiteDataPolicySummary {
    return this.buildPolicySummary(
      this.getBoundarySnapshot(profileId, privacyMode, dataScope, sessionPermissionCount)
    );
  }

  buildPermissionSummaryForBoundary(
    profileId: BrowserProfileId = DEFAULT_BROWSER_PROFILE_ID,
    privacyMode: BrowserSessionPrivacyMode = 'regular',
    dataScope?: BrowserDataScope,
    permissionRules: SitePermissionSettings[] = [],
    sessionPermissionCount: number = 0
  ): SitePermissionBoundarySummary {
    const summary = this.buildPolicySummaryForBoundary(profileId, privacyMode, dataScope, sessionPermissionCount);
    if (summary.dataScope === 'session_ephemeral') {
      return {
        profileId: summary.profileId,
        privacyMode: summary.privacyMode,
        dataScope: summary.dataScope,
        allowCount: 0,
        blockCount: 0,
        summaryLine: summary.permissionSummaryLine
      };
    }
    let allowCount = 0;
    let blockCount = 0;
    permissionRules.forEach((settings: SitePermissionSettings) => {
      const rules: SitePermissionRule[] = settings.inheritDeviceDefaults ? [settings.popup] :
        [settings.camera, settings.microphone, settings.location, settings.sensor, settings.clipboard, settings.popup];
      rules.forEach((rule: SitePermissionRule) => {
        if (rule === 'allow') {
          allowCount += 1;
        } else if (rule === 'block') {
          blockCount += 1;
        }
      });
    });
    return {
      profileId: summary.profileId,
      privacyMode: summary.privacyMode,
      dataScope: summary.dataScope,
      allowCount: allowCount,
      blockCount: blockCount,
      summaryLine: resolveAppResourceText($r(
        'app.string.site_data_permission_counts',
        summary.permissionSummaryLine,
        allowCount,
        blockCount
      ))
    };
  }

  async setCookiePolicyEnabledState(
    acceptCookies: boolean,
    acceptThirdPartyCookies: boolean
  ): Promise<void> {
    webview.WebCookieManager.putAcceptCookieEnabled(acceptCookies);
    webview.WebCookieManager.saveCookieSync();
    await this.preferencesRepository.updateCookiePolicySettings({
      acceptCookies: acceptCookies,
      acceptThirdPartyCookies: acceptThirdPartyCookies
    });
    this.applyBrowserCompatibleCookiePolicy();
  }

  applyBrowserCompatibleCookiePolicy(settings?: BrowserCookiePolicySettings): BrowserCookiePolicyApplyResult {
    const policy = settings ?? this.preferencesRepository.getPreferences().cookiePolicy;
    const runtimeApplied = this.privacyRuntimeAdapter.applyCookiePolicy(
      policy.acceptCookies,
      BrowserFingerprintPrivacyPolicyService.resolveEffectiveThirdPartyCookiesAllowed(
        policy.acceptThirdPartyCookies
      )
    );
    BrowserFingerprintPrivacyPolicyService.reportCookiePolicyRuntimeApplied(runtimeApplied);
    return {
      acceptCookies: this.readCookieAcceptance(),
      acceptThirdPartyCookies: this.readThirdPartyCookieAcceptance()
    };
  }

  /**
   * ArkWeb keeps newly accepted cookies in memory and writes them about every 30 seconds.
   * Force-stopping after background does not run onDestroy, so callers on the way to process
   * death must flush here. Session cookies on PC, 2-in-1, and tablet are still not persisted
   * by the engine; those are copied separately before the process can die.
   */
  persistMemoryCookies(): boolean {
    try {
      webview.WebCookieManager.saveCookieSync();
      return true;
    } catch (_error) {
      return false;
    }
  }

  // Page end and progress 100 often arrive together. Save the first change
  // immediately and coalesce subsequent redirects into a trailing capture.
  checkpointRegularCookies(): void {
    if (!this.regularSessionCookieSnapshotRepository) {
      return;
    }
    const delay = SiteDataControlService.nextCheckpointAt - Date.now();
    if (delay > 0 && delay <= COOKIE_CHECKPOINT_INTERVAL_MS) {
      // A logout can remove the last cookie before a trailing timer fires.
      // Only the live page can confirm it, so check an empty jar immediately.
      let hasCookies = true;
      try {
        hasCookies = webview.WebCookieManager.existCookie(false);
      } catch (_error) {
        // The scheduled capture will retry.
      }
      if (hasCookies) {
        if (SiteDataControlService.checkpointTimer === -1) {
          SiteDataControlService.checkpointTimer = setTimeout(() => {
            SiteDataControlService.checkpointTimer = -1;
            this.checkpointRegularCookies();
          }, delay);
        }
        return;
      }
      this.cancelRegularCheckpoint();
    }
    SiteDataControlService.nextCheckpointAt = Date.now() + COOKIE_CHECKPOINT_INTERVAL_MS;
    void this.flushEngineCookiesInForeground();
    this.preserveRegularSessionCookies(true).catch(() => {
      hilog.warn(SITE_DATA_LOG_DOMAIN, SITE_DATA_LOG_TAG, 'Regular session cookie checkpoint failed.');
    });
  }

  private async flushEngineCookiesInForeground(): Promise<void> {
    try {
      await webview.WebCookieManager.saveCookieAsync();
    } catch (_error) {
      hilog.warn(SITE_DATA_LOG_DOMAIN, SITE_DATA_LOG_TAG, 'ArkWeb cookie checkpoint failed.');
    }
  }

  private cancelRegularCheckpoint(): void {
    SiteDataControlService.checkpointGeneration++;
    if (SiteDataControlService.checkpointTimer !== -1) {
      clearTimeout(SiteDataControlService.checkpointTimer);
      SiteDataControlService.checkpointTimer = -1;
    }
    SiteDataControlService.nextCheckpointAt = 0;
  }

  async preserveRegularSessionCookies(foreground: boolean = false): Promise<number> {
    const task = this.captureRegularSessionCookies(foreground);
    SiteDataControlService.regularCaptures.add(task);
    try {
      return await task;
    } finally {
      SiteDataControlService.regularCaptures.delete(task);
    }
  }

  async finishRegularCookieSaves(): Promise<void> {
    // A final empty read cannot stand in for a valid page/background save that
    // is still waiting on the engine or an asynchronous Preferences flush.
    const pending = Array.from(SiteDataControlService.regularCaptures);
    await Promise.all(pending.map((task: Promise<number>) => task.catch(() => 0)));
  }

  private async captureRegularSessionCookies(foreground: boolean): Promise<number> {
    const repository = this.regularSessionCookieSnapshotRepository;
    if (repository === undefined) {
      return 0;
    }
    if (!foreground) {
      this.cancelRegularCheckpoint();
    }
    const generation = SiteDataControlService.checkpointGeneration;
    const capture = repository.beginCapture();
    if (SiteDataControlService.regularRestoreFailed) {
      // A first, unrelated page must not replace a snapshot we failed to read.
      await this.restoreRegularSessionCookies();
    } else if (SiteDataControlService.regularRestore !== undefined) {
      await SiteDataControlService.regularRestore;
    }
    const now = Date.now();
    const cookies = await webview.WebCookieManager.fetchAllCookies(false);
    if (cookies.length <= 0) {
      // Only a live page can confirm the last cookie was removed. A foreground
      // read which finished during teardown is no longer such a confirmation.
      if (foreground && generation === SiteDataControlService.checkpointGeneration &&
        !webview.WebCookieManager.existCookie(false)) {
        return repository.saveSnapshot([], capture, foreground);
      }
      // Teardown can read the jar before the engine has anything to report. Writing that empty result
      // would discard the cookies the next cold start depends on, while an intentional site-data clear
      // drops the snapshot on its own path.
      hilog.warn(
        SITE_DATA_LOG_DOMAIN,
        SITE_DATA_LOG_TAG,
        'Skipped the regular session cookie snapshot: the engine reported an empty cookie jar.'
      );
      return 0;
    }
    const sessionCookies: CookieSnapshotRecord[] = [];
    cookies.forEach((cookie: webview.WebHttpCookie) => {
      if (!cookie.isSessionCookie) {
        return;
      }
      const record = this.toCookieSnapshotRecord(cookie, now);
      if (record !== undefined) {
        sessionCookies.push(record);
      }
    });
    return repository.saveSnapshot(sessionCookies, capture, foreground);
  }

  /**
   * Put the saved session cookies back before the first page loads. A cookie the
   * engine already kept is left alone, so a second launch cannot duplicate it.
   */
  async restoreRegularSessionCookies(): Promise<number> {
    const repository = this.regularSessionCookieSnapshotRepository;
    if (repository === undefined || SiteDataControlService.regularRestoreComplete) {
      return 0;
    }
    if (SiteDataControlService.regularRestore === undefined) {
      SiteDataControlService.regularRestore = this.restoreRegularSessionCookieSnapshot(repository)
        .then((count: number) => {
          SiteDataControlService.regularRestoreComplete = true;
          SiteDataControlService.regularRestoreFailed = false;
          return count;
        })
        .catch((error: Error) => {
          SiteDataControlService.regularRestoreFailed = true;
          throw error;
        })
        .finally(() => {
          SiteDataControlService.regularRestore = undefined;
        });
    }
    return SiteDataControlService.regularRestore;
  }

  private async restoreRegularSessionCookieSnapshot(
    repository: RegularSessionCookieSnapshotRepository
  ): Promise<number> {
    const snapshot = await repository.readSnapshot();
    if (snapshot.cookies.length <= 0) {
      hilog.info(
        SITE_DATA_LOG_DOMAIN,
        SITE_DATA_LOG_TAG,
        'The regular session cookie snapshot is empty, so this launch has nothing to restore.'
      );
      return 0;
    }
    const liveCookies = await webview.WebCookieManager.fetchAllCookies(false);
    // An explicit clear in another window cancels even a restore already in flight.
    if (SiteDataControlService.regularRestoreComplete) {
      return 0;
    }
    const present = new Set<string>();
    liveCookies.forEach((cookie: webview.WebHttpCookie) => {
      present.add(this.cookieIdentity(cookie));
    });
    let restoredCookieCount = 0;
    let skippedCookieCount = 0;
    let presentCookieCount = 0;
    snapshot.cookies.forEach((cookie: CookieSnapshotRecord) => {
      const identity = this.cookieIdentity(cookie);
      if (present.has(identity)) {
        presentCookieCount += 1;
        return;
      }
      // A cookie the engine refuses (an invalid value, an attribute it will not accept) must not abort
      // the restore of every cookie behind it in the snapshot.
      try {
        const url = this.buildCookieUrl(cookie);
        const value = this.buildSetCookieValue(cookie);
        webview.WebCookieManager.configCookieSync(url, value, false, cookie.isHttpOnly);
        present.add(identity);
        restoredCookieCount += 1;
      } catch (_error) {
        skippedCookieCount += 1;
      }
    });
    if (restoredCookieCount > 0) {
      try {
        webview.WebCookieManager.saveCookieSync();
      } catch (_error) {
        hilog.warn(SITE_DATA_LOG_DOMAIN, SITE_DATA_LOG_TAG, 'Failed to flush the restored session cookies.');
      }
    }
    if (skippedCookieCount > 0) {
      hilog.warn(
        SITE_DATA_LOG_DOMAIN,
        SITE_DATA_LOG_TAG,
        'Restored %{public}d regular session cookies and skipped %{public}d.',
        restoredCookieCount,
        skippedCookieCount
      );
    }
    // One line per launch: a saved count of zero means the snapshot was empty, a restored count above
    // zero means the engine had dropped cookies this launch depended on, and present counts the cookies
    // the engine kept by itself. Whoever reports a sign-in that did not survive a restart hands us this
    // line, and it says which of those three happened.
    hilog.info(
      SITE_DATA_LOG_DOMAIN,
      SITE_DATA_LOG_TAG,
      'Regular session cookie snapshot: saved=%{public}d restored=%{public}d present=%{public}d skipped=%{public}d',
      snapshot.cookies.length,
      restoredCookieCount,
      presentCookieCount,
      skippedCookieCount
    );
    return restoredCookieCount;
  }

  private cookieIdentity(cookie: webview.WebHttpCookie | CookieSnapshotRecord): string {
    return `${cookie.domain}\n${cookie.path.trim() || '/'}\n${cookie.name}`;
  }

  buildClearCurrentSiteDataDialogState(
    profileId: BrowserProfileId = DEFAULT_BROWSER_PROFILE_ID,
    privacyMode: BrowserSessionPrivacyMode = 'regular',
    dataScope?: BrowserDataScope
  ): SiteDataClearDialogState {
    const plan = this.buildClearCurrentSiteDataPlan('', profileId, privacyMode, dataScope);
    if (plan.dataScope === 'session_ephemeral') {
      return {
        title: $r('app.string.settings_site_info_clear_dialog_private_title'),
        message: $r('app.string.settings_site_info_clear_dialog_private_message'),
        confirmLabel: $r('app.string.settings_site_info_clear_dialog_private_confirm')
      };
    }
    return {
      title: $r('app.string.settings_site_info_clear_dialog_title'),
      message: $r('app.string.settings_site_info_clear_dialog_message'),
      confirmLabel: $r('app.string.settings_site_info_clear_dialog_confirm')
    };
  }

  async restorePreservedPrivateModeCookies(): Promise<PrivateModeCookiePreservationResult> {
    const repository = this.privateCookieSnapshotRepository;
    if (repository === undefined) {
      return new PrivateModeCookiePreservationResultRecord(false, 0, 0, 0, resolveAppResourceText($r('app.string.site_data_cookie_snapshot_off')));
    }
    try {
      const revision = repository.snapshotRevision();
      const snapshot = await repository.readSnapshot();
      // Entering a second private tab must not roll an active session back to its last snapshot.
      if (snapshot.cookies.length <= 0 || revision !== repository.snapshotRevision() ||
        webview.WebCookieManager.existCookie(true)) {
        return new PrivateModeCookiePreservationResultRecord(false, 0, 0, 0, resolveAppResourceText($r('app.string.site_data_cookie_nothing_to_restore')));
      }
      let restoredCookieCount = 0;
      let failedCookieCount = 0;
      snapshot.cookies.forEach((cookie: CookieSnapshotRecord) => {
        try {
          const url = this.buildCookieUrl(cookie);
          const value = this.buildSetCookieValue(cookie);
          webview.WebCookieManager.configCookieSync(url, value, true, cookie.isHttpOnly);
          restoredCookieCount += 1;
        } catch (_error) {
          failedCookieCount += 1;
        }
      });
      webview.WebCookieManager.saveCookieSync();
      return new PrivateModeCookiePreservationResultRecord(
        failedCookieCount > 0,
        snapshot.cookies.length,
        restoredCookieCount,
        failedCookieCount,
        resolveAppResourceText($r('app.string.site_data_cookie_restored', restoredCookieCount, failedCookieCount))
      );
    } catch (error) {
      return new PrivateModeCookiePreservationResultRecord(
        true,
        0,
        0,
        0,
        resolveAppResourceText($r('app.string.site_data_cookie_restore_failed', JSON.stringify(error)))
      );
    }
  }

  async savePreservedPrivateModeCookies(): Promise<PrivateModeCookiePreservationResult> {
    try {
      const savedCookieCount = await this.savePrivateCookieSnapshot();
      return new PrivateModeCookiePreservationResultRecord(
        false,
        savedCookieCount,
        0,
        0,
        resolveAppResourceText($r('app.string.site_data_cookie_saved', savedCookieCount))
      );
    } catch (error) {
      return new PrivateModeCookiePreservationResultRecord(
        true,
        0,
        0,
        0,
        resolveAppResourceText($r('app.string.site_data_cookie_save_failed', JSON.stringify(error)))
      );
    }
  }

  clearPrivateSessionOnStartup(preserveCookiesOnClose: boolean): Promise<SiteDataClearResult> {
    // At startup the incognito jar is empty. The previous session already captured its cookies.
    return this.clearArkWebIncognitoRuntimeData(preserveCookiesOnClose ? 'retain' : 'discard');
  }

  clearPrivateSessionData(preserveCookiesOnClose: boolean = false): Promise<SiteDataClearResult> {
    return this.clearArkWebIncognitoRuntimeData(preserveCookiesOnClose ? 'capture' : 'discard');
  }

  private async clearArkWebIncognitoRuntimeData(action: PrivateCookieSnapshotAction): Promise<SiteDataClearResult> {
    try {
      let savedCookieCount = 0;
      try {
        if (action === 'capture') {
          savedCookieCount = await this.savePrivateCookieSnapshot(true);
        }
      } finally {
        // A snapshot failure must not prevent incognito teardown.
        await this.clearIncognitoRuntime(action === 'discard');
      }
      return {
        hasError: false,
        message: action === 'capture'
          ? resolveAppResourceText($r('app.string.site_data_private_cleared_kept', savedCookieCount))
          : resolveAppResourceText($r('app.string.site_data_private_cleared'))
      };
    } catch (error) {
      return {
        hasError: true,
        message: resolveAppResourceText($r('app.string.site_data_private_clear_failed', JSON.stringify(error)))
      };
    }
  }

  private async clearIncognitoRuntime(discardSnapshot: boolean): Promise<void> {
    try {
      webview.WebCookieManager.clearAllCookiesSync(true);
      webview.WebStorage.deleteAllData(true);
      webview.GeolocationPermissions.deleteAllGeolocation(true);
      webview.WebCookieManager.saveCookieSync();
    } finally {
      if (discardSnapshot) {
        await (this.privateCookieSnapshotRepository ?? new PrivateModeCookieSnapshotRepository()).clearSnapshot();
      }
    }
  }

  clearCurrentSiteData(
    storageOrigin: string,
    profileId: BrowserProfileId = DEFAULT_BROWSER_PROFILE_ID,
    privacyMode: BrowserSessionPrivacyMode = 'regular',
    dataScope?: BrowserDataScope
  ): SiteDataClearResult {
    const context = this.resolveErasureContext(privacyMode, dataScope);
    if (context === undefined) {
      return {
        hasError: true,
        message: resolveAppResourceText($r('app.string.settings_site_info_erasure_scope_mismatch'))
      };
    }
    const plan = this.buildClearCurrentSiteDataPlan(
      storageOrigin,
      profileId,
      privacyMode,
      dataScope
    );
    if (!plan.clearOriginStorage || context.isSessionEphemeral) {
      return {
        hasError: true,
        message: plan.dataScope === 'session_ephemeral'
          ? resolveAppResourceText($r('app.string.settings_site_info_private_clear_unsupported'))
          : resolveAppResourceText($r('app.string.settings_site_info_no_clearable_storage'))
      };
    }
    try {
      webview.WebStorage.deleteOrigin(plan.storageOrigin);
    } catch (error) {
      return {
        hasError: true,
        message: resolveAppResourceText(
          $r('app.string.settings_site_info_clear_failed_detail'),
          JSON.stringify(error)
        )
      };
    }
    return {
      hasError: false,
      message: resolveAppResourceText($r('app.string.settings_site_info_cleared'))
    };
  }

  clearSiteDataOnClose(
    origin: string,
    _url: string,
    profileId: BrowserProfileId = DEFAULT_BROWSER_PROFILE_ID,
    privacyMode: BrowserSessionPrivacyMode = 'regular',
    dataScope?: BrowserDataScope
  ): SiteDataClearResult {
    const context = this.resolveErasureContext(privacyMode, dataScope);
    if (context === undefined) {
      return {
        hasError: true,
        message: resolveAppResourceText($r('app.string.settings_site_info_erasure_scope_mismatch'))
      };
    }
    const normalizedOrigin = this.normalizeOrigin(origin);
    if (normalizedOrigin.length === 0) {
      return {
        hasError: true,
        message: resolveAppResourceText($r('app.string.site_data_origin_unavailable'))
      };
    }
    const plan = this.buildSiteDataClearOnClosePlan(
      normalizedOrigin,
      profileId,
      privacyMode,
      dataScope
    );
    if (!plan.clearOriginStorage || context.isSessionEphemeral) {
      return {
        hasError: false,
        message: plan.dataScope === 'session_ephemeral'
          ? resolveAppResourceText($r('app.string.site_data_private_not_per_site'))
          : resolveAppResourceText($r('app.string.settings_site_info_no_clearable_storage'))
      };
    }
    try {
      webview.WebStorage.deleteOrigin(plan.storageOrigin);
    } catch (error) {
      return {
        hasError: true,
        message: resolveAppResourceText($r('app.string.site_data_storage_clear_failed', JSON.stringify(error)))
      };
    }
    return {
      hasError: false,
      message: resolveAppResourceText($r('app.string.site_data_storage_cleared_kept'))
    };
  }

  async clearAllSiteData(
    controllerAttached: boolean,
    controller?: webview.WebviewController,
    profileId: BrowserProfileId = DEFAULT_BROWSER_PROFILE_ID,
    privacyMode: BrowserSessionPrivacyMode = 'regular',
    dataScope?: BrowserDataScope
  ): Promise<SiteDataClearResult> {
    const context = this.resolveErasureContext(privacyMode, dataScope);
    if (context === undefined) {
      return {
        hasError: true,
        message: resolveAppResourceText($r('app.string.settings_site_info_erasure_scope_mismatch'))
      };
    }
    const plan = this.buildClearAllSiteDataPlan(profileId, privacyMode, dataScope);
    const isSessionEphemeral = context.isSessionEphemeral;
    const failureMessages: string[] = [];

    if (plan.clearWebStorage) {
      try {
        webview.WebStorage.deleteAllData(isSessionEphemeral);
      } catch (error) {
        failureMessages.push(resolveAppResourceText($r('app.string.site_data_failure_storage', JSON.stringify(error))));
      }
    }

    if (plan.clearCookies) {
      try {
        await this.clearAllCookiesForContext(isSessionEphemeral);
      } catch (error) {
        failureMessages.push(resolveAppResourceText($r('app.string.site_data_failure_cookies', JSON.stringify(error))));
      }
    }

    if (plan.clearCache) {
      try {
        await this.clearCache(controllerAttached, controller, plan.clearCookies);
      } catch (error) {
        failureMessages.push(resolveAppResourceText($r('app.string.site_data_failure_cache', JSON.stringify(error))));
      }
    }

    if (plan.clearProfilePermissions) {
      try {
        await this.preferencesRepository.clearAllSitePermissionSettings(plan.profileId);
        webview.GeolocationPermissions.deleteAllGeolocation(false);
        sharedBrowserSslDecisionCacheRuntime.requestClear();
      } catch (error) {
        failureMessages.push(resolveAppResourceText($r('app.string.site_data_failure_permissions', JSON.stringify(error))));
      }
    }

    if (failureMessages.length > 0) {
      return {
        hasError: true,
        message: resolveAppResourceText($r('app.string.site_data_partial_clear_failed', failureMessages.join(resolveAppResourceText($r('app.string.site_data_detail_separator'))))),
        failureMessages: failureMessages.slice()
      };
    }
    return {
      hasError: false,
      message: isSessionEphemeral
        ? resolveAppResourceText($r('app.string.site_data_private_all_cleared'))
        : resolveAppResourceText($r('app.string.site_data_all_cleared'))
    };
  }

  async clearSelectedSiteData(
    selection: SiteDataClearSelection,
    controllerAttached: boolean,
    controller?: webview.WebviewController,
    profileId: BrowserProfileId = DEFAULT_BROWSER_PROFILE_ID,
    privacyMode: BrowserSessionPrivacyMode = 'regular',
    dataScope?: BrowserDataScope
  ): Promise<SiteDataClearResult> {
    const context = this.resolveErasureContext(privacyMode, dataScope);
    if (context === undefined) {
      return {
        hasError: true,
        message: resolveAppResourceText($r('app.string.settings_site_info_erasure_scope_mismatch'))
      };
    }
    const failureMessages: string[] = [];
    let clearedImageBytes: number | undefined = undefined;
    let webCacheUnavailable = false;
    const normalizedProfileId = normalizeBrowserProfileId(profileId);
    const normalizedDataScope = context.dataScope;
    const isSessionEphemeral = context.isSessionEphemeral;

    if (selection.clearWebStorage) {
      try {
        webview.WebStorage.deleteAllData(isSessionEphemeral);
      } catch (error) {
        failureMessages.push(resolveAppResourceText($r('app.string.site_data_failure_storage', JSON.stringify(error))));
      }
    }

    if (selection.clearCookies) {
      try {
        await this.clearAllCookiesForContext(isSessionEphemeral);
      } catch (error) {
        failureMessages.push(resolveAppResourceText($r('app.string.site_data_failure_cookies', JSON.stringify(error))));
      }
    }

    if (!isSessionEphemeral && selection.clearCache) {
      try {
        const cleared = await this.clearCache(controllerAttached, controller, selection.clearCookies);
        clearedImageBytes = cleared.imageBytes;
        webCacheUnavailable = !cleared.webCleared;
        if (webCacheUnavailable) {
          failureMessages.push(resolveAppResourceText($r('app.string.settings_cache_cleanup_web_unavailable')));
        }
      } catch (error) {
        failureMessages.push(resolveAppResourceText($r('app.string.site_data_failure_cache', JSON.stringify(error))));
      }
    }

    if (!isSessionEphemeral && selection.clearProfilePermissions) {
      try {
        await this.preferencesRepository.clearAllSitePermissionSettings(normalizedProfileId);
        webview.GeolocationPermissions.deleteAllGeolocation(false);
        sharedBrowserSslDecisionCacheRuntime.requestClear();
      } catch (error) {
        failureMessages.push(resolveAppResourceText($r('app.string.site_data_failure_permissions', JSON.stringify(error))));
      }
    }

    if (failureMessages.length > 0) {
      return {
        hasError: true,
        webCacheUnavailable: webCacheUnavailable,
        clearedImageBytes: clearedImageBytes,
        message: resolveAppResourceText($r('app.string.site_data_partial_clear_failed', failureMessages.join(resolveAppResourceText($r('app.string.site_data_detail_separator'))))),
        failureMessages: failureMessages.slice()
      };
    }
    return {
      hasError: false,
      clearedImageBytes: clearedImageBytes,
      message: resolveAppResourceText($r('app.string.site_data_selected_cleared'))
    };
  }

  buildClearAllSiteDataPlan(
    profileId: BrowserProfileId = DEFAULT_BROWSER_PROFILE_ID,
    privacyMode: BrowserSessionPrivacyMode = 'regular',
    dataScope?: BrowserDataScope
  ): SiteDataClearAllPlan {
    const normalizedProfileId = normalizeBrowserProfileId(profileId);
    const normalizedPrivacyMode = normalizeBrowserSessionPrivacyMode(privacyMode);
    const normalizedDataScope = normalizeBrowserDataScope(dataScope, normalizedPrivacyMode);
    const context = this.resolveErasureContext(privacyMode, dataScope);
    if (context === undefined) {
      return {
        profileId: normalizedProfileId,
        privacyMode: normalizedPrivacyMode,
        dataScope: normalizedDataScope,
        clearWebStorage: false,
        clearCookies: false,
        clearCache: false,
        clearProfilePermissions: false,
        clearSessionPermissions: false,
        summaryLine: `siteDataClearAllPlan profile=${normalizedProfileId} privacy=${normalizedPrivacyMode} dataScope=${normalizedDataScope} capability=invalid-context`
      };
    }
    if (normalizedDataScope === 'session_ephemeral') {
      return {
        profileId: normalizedProfileId,
        privacyMode: normalizedPrivacyMode,
        dataScope: normalizedDataScope,
        clearWebStorage: true,
        clearCookies: true,
        clearCache: false,
        clearProfilePermissions: false,
        clearSessionPermissions: true,
      summaryLine: `siteDataClearAllPlan profile=${normalizedProfileId} privacy=${normalizedPrivacyMode} dataScope=${normalizedDataScope} webStorage=true cookies=true cookieContext=incognito cache=false profilePermissions=false sessionPermissions=true`
      };
    }
    return {
      profileId: normalizedProfileId,
      privacyMode: normalizedPrivacyMode,
      dataScope: normalizedDataScope,
      clearWebStorage: true,
      clearCookies: true,
      clearCache: true,
      clearProfilePermissions: true,
      clearSessionPermissions: false,
      summaryLine: `siteDataClearAllPlan profile=${normalizedProfileId} privacy=${normalizedPrivacyMode} dataScope=${normalizedDataScope} webStorage=true cookies=true cookieContext=regular cache=true profilePermissions=true sessionPermissions=false`
    };
  }

  buildClearCurrentSiteDataPlan(
    storageOrigin: string,
    profileId: BrowserProfileId = DEFAULT_BROWSER_PROFILE_ID,
    privacyMode: BrowserSessionPrivacyMode = 'regular',
    dataScope?: BrowserDataScope
  ): SiteDataClearCurrentPlan {
    const normalizedProfileId = normalizeBrowserProfileId(profileId);
    const normalizedPrivacyMode = normalizeBrowserSessionPrivacyMode(privacyMode);
    const normalizedDataScope = normalizeBrowserDataScope(dataScope, normalizedPrivacyMode);
    const normalizedStorageOrigin = storageOrigin.trim();
    const context = this.resolveErasureContext(privacyMode, dataScope);
    if (context === undefined) {
      return {
        profileId: normalizedProfileId,
        privacyMode: normalizedPrivacyMode,
        dataScope: normalizedDataScope,
        storageOrigin: normalizedStorageOrigin,
        clearOriginStorage: false,
        summaryLine: `siteDataClearCurrentPlan profile=${normalizedProfileId} privacy=${normalizedPrivacyMode} dataScope=${normalizedDataScope} storageOrigin=${normalizedStorageOrigin} capability=invalid-context`
      };
    }
    if (normalizedDataScope === 'session_ephemeral') {
      return {
        profileId: normalizedProfileId,
        privacyMode: normalizedPrivacyMode,
        dataScope: normalizedDataScope,
        storageOrigin: normalizedStorageOrigin,
        clearOriginStorage: false,
        summaryLine: `siteDataClearCurrentPlan profile=${normalizedProfileId} privacy=${normalizedPrivacyMode} dataScope=${normalizedDataScope} storageOrigin=${normalizedStorageOrigin} originStorage=false cookies=false cache=false capability=private-origin-unavailable`
      };
    }
    return {
      profileId: normalizedProfileId,
      privacyMode: normalizedPrivacyMode,
      dataScope: normalizedDataScope,
      storageOrigin: normalizedStorageOrigin,
      clearOriginStorage: normalizedStorageOrigin.length > 0,
      summaryLine: `siteDataClearCurrentPlan profile=${normalizedProfileId} privacy=${normalizedPrivacyMode} dataScope=${normalizedDataScope} storageOrigin=${normalizedStorageOrigin} originStorage=${normalizedStorageOrigin.length > 0} cookies=false cache=false capability=origin-storage-only`
    };
  }

  buildSiteDataClearOnClosePlan(
    storageOrigin: string,
    profileId: BrowserProfileId = DEFAULT_BROWSER_PROFILE_ID,
    privacyMode: BrowserSessionPrivacyMode = 'regular',
    dataScope?: BrowserDataScope
  ): SiteDataClearOnClosePlan {
    const normalizedProfileId = normalizeBrowserProfileId(profileId);
    const normalizedPrivacyMode = normalizeBrowserSessionPrivacyMode(privacyMode);
    const normalizedDataScope = normalizeBrowserDataScope(dataScope, normalizedPrivacyMode);
    const normalizedStorageOrigin = storageOrigin.trim();
    const context = this.resolveErasureContext(privacyMode, dataScope);
    if (context === undefined) {
      return {
        profileId: normalizedProfileId,
        privacyMode: normalizedPrivacyMode,
        dataScope: normalizedDataScope,
        storageOrigin: normalizedStorageOrigin,
        clearOriginStorage: false,
        clearCookiesSupported: false,
        summaryLine: `siteDataClearOnClosePlan profile=${normalizedProfileId} privacy=${normalizedPrivacyMode} dataScope=${normalizedDataScope} storageOrigin=${normalizedStorageOrigin} capability=invalid-context`
      };
    }
    if (normalizedDataScope === 'session_ephemeral') {
      return {
        profileId: normalizedProfileId,
        privacyMode: normalizedPrivacyMode,
        dataScope: normalizedDataScope,
        storageOrigin: normalizedStorageOrigin,
        clearOriginStorage: false,
        clearCookiesSupported: false,
        summaryLine: `siteDataClearOnClosePlan profile=${normalizedProfileId} privacy=${normalizedPrivacyMode} dataScope=${normalizedDataScope} storageOrigin=${normalizedStorageOrigin} originStorage=false cookies=false cache=false capability=private-origin-unavailable`
      };
    }
    return {
      profileId: normalizedProfileId,
      privacyMode: normalizedPrivacyMode,
      dataScope: normalizedDataScope,
      storageOrigin: normalizedStorageOrigin,
      clearOriginStorage: normalizedStorageOrigin.length > 0,
      clearCookiesSupported: false,
      summaryLine: `siteDataClearOnClosePlan profile=${normalizedProfileId} privacy=${normalizedPrivacyMode} dataScope=${normalizedDataScope} storageOrigin=${normalizedStorageOrigin} originStorage=${normalizedStorageOrigin.length > 0} cookies=false cache=false capability=origin-storage-only`
    };
  }

  private async clearCache(
    controllerAttached: boolean,
    controller: webview.WebviewController | undefined,
    clearCookies: boolean
  ): Promise<CacheRemovalResult> {
    let imageBytes = 0;
    let webCleared = false;
    try {
      webCleared = await clearWebResourceCache(controllerAttached ? controller : undefined, clearCookies);
    } finally {
      imageBytes = await clearBrowserImageCaches();
    }
    return { imageBytes: imageBytes, webCleared: webCleared };
  }

  private async clearAllCookiesForContext(isSessionEphemeral: boolean): Promise<void> {
    if (!isSessionEphemeral) {
      this.cancelRegularCheckpoint();
      SiteDataControlService.regularRestoreComplete = true;
    }
    // Persist ArkWeb's deletion immediately. Always invalidate pending captures
    // and wait for the matching snapshot deletion, even if the engine flush fails.
    try {
      webview.WebCookieManager.clearAllCookiesSync(isSessionEphemeral);
      webview.WebCookieManager.saveCookieSync();
    } finally {
      if (isSessionEphemeral) {
        await (this.privateCookieSnapshotRepository ?? new PrivateModeCookieSnapshotRepository()).clearSnapshot();
      } else {
        await (this.regularSessionCookieSnapshotRepository ?? new RegularSessionCookieSnapshotRepository()).clearSnapshot();
      }
    }
  }

  private resolveErasureContext(
    privacyMode: BrowserSessionPrivacyMode,
    dataScope?: BrowserDataScope
  ): SiteDataErasureContext | undefined {
    const normalizedPrivacyMode = normalizeBrowserSessionPrivacyMode(privacyMode);
    const normalizedDataScope = normalizeBrowserDataScope(dataScope, normalizedPrivacyMode);
    const expectedDataScope = resolveBrowserDataScopeForPrivacyMode(normalizedPrivacyMode);
    if (normalizedDataScope !== expectedDataScope) {
      return undefined;
    }
    return {
      dataScope: normalizedDataScope,
      isSessionEphemeral: normalizedDataScope === 'session_ephemeral'
    };
  }

  private readCookieAcceptance(): boolean {
    try {
      return webview.WebCookieManager.isCookieAllowed();
    } catch (_error) {
      return true;
    }
  }

  private readThirdPartyCookieAcceptance(): boolean {
    try {
      return webview.WebCookieManager.isThirdPartyCookieAllowed();
    } catch (_error) {
      return true;
    }
  }

  private readCookieCount(url: string): number {
    try {
      return this.countCookiePairs(webview.WebCookieManager.fetchCookieSync(url, false));
    } catch (_error) {
      return 0;
    }
  }

  private countCookiePairs(cookieHeader: string): number {
    const trimmed = cookieHeader.trim();
    if (trimmed.length === 0) {
      return 0;
    }
    return trimmed.split(';')
      .map((item: string) => item.trim())
      .filter((item: string) => item.length > 0 && item.indexOf('=') > 0)
      .length;
  }

  private normalizeOrigin(origin: string): string {
    return origin.trim().toLowerCase();
  }

  private async savePrivateCookieSnapshot(closing: boolean = false): Promise<number> {
    const repository = this.privateCookieSnapshotRepository;
    if (repository === undefined) {
      return 0;
    }
    const capture = repository.beginCapture();
    const now = Date.now();
    const cookies = await webview.WebCookieManager.fetchAllCookies(true);
    // The final private Web can already have been destroyed. A live page can still save a logout.
    if (closing && cookies.length === 0) {
      return 0;
    }
    const snapshotCookies = cookies
      .map((cookie: webview.WebHttpCookie): CookieSnapshotRecord | undefined => {
        return this.toCookieSnapshotRecord(cookie, now);
      })
      .filter((cookie: CookieSnapshotRecord | undefined) => cookie !== undefined) as CookieSnapshotRecord[];
    return repository.saveSnapshot(snapshotCookies, capture, !closing);
  }

  private toCookieSnapshotRecord(
    cookie: webview.WebHttpCookie,
    updatedAt: number
  ): CookieSnapshotRecord | undefined {
    const name = cookie.name.trim();
    const domain = cookie.domain.trim();
    if (name.length <= 0 || domain.length <= 0) {
      return undefined;
    }
    return {
      name: name,
      value: cookie.value,
      domain: domain,
      path: cookie.path.trim().length > 0 ? cookie.path.trim() : '/',
      expiresDate: cookie.expiresDate,
      isSessionCookie: cookie.isSessionCookie,
      isHttpOnly: cookie.isHttpOnly,
      isSecure: cookie.isSecure,
      samesitePolicy: cookie.samesitePolicy,
      updatedAt: updatedAt
    };
  }

  private buildCookieUrl(cookie: CookieSnapshotRecord): string {
    const host = cookie.domain.trim().replace(/^\./, '');
    const scheme = cookie.isSecure ? 'https://' : 'http://';
    return `${scheme}${host}${cookie.path.startsWith('/') ? cookie.path : `/${cookie.path}`}`;
  }

  private buildSetCookieValue(cookie: CookieSnapshotRecord): string {
    const parts: string[] = [`${cookie.name}=${cookie.value}`];
    const domain = cookie.domain.trim();
    const isHostPrefixCookie = cookie.name.startsWith('__Host-');
    // The engine reports a host-only cookie without a leading dot and a domain cookie with one. A
    // Domain attribute on a host-only cookie would widen it, and a __Host- prefixed cookie is rejected
    // outright when it carries one, so only real domain cookies keep the attribute.
    if (domain.startsWith('.') && !isHostPrefixCookie) {
      parts.push(`Domain=${domain}`);
    }
    const path = cookie.path.trim();
    parts.push(`Path=${isHostPrefixCookie || path.length <= 0 ? '/' : path}`);
    if (!cookie.isSessionCookie && cookie.expiresDate.trim().length > 0) {
      parts.push(`Expires=${cookie.expiresDate.trim()}`);
    }
    const isSecure = cookie.isSecure || isHostPrefixCookie || cookie.name.startsWith('__Secure-');
    if (isSecure) {
      parts.push('Secure');
    }
    if (cookie.isHttpOnly) {
      parts.push('HttpOnly');
    }
    const sameSite = this.resolveSameSiteLabel(cookie.samesitePolicy, isSecure);
    if (sameSite.length > 0) {
      parts.push(`SameSite=${sameSite}`);
    }
    return parts.join('; ');
  }

  private resolveSameSiteLabel(policy: number, isSecure: boolean): string {
    if (policy === webview.WebHttpCookieSameSitePolicy.NONE) {
      // SameSite=None is only valid together with Secure; without it the engine rejects the cookie.
      return isSecure ? 'None' : '';
    }
    if (policy === webview.WebHttpCookieSameSitePolicy.LAX) {
      return 'Lax';
    }
    if (policy === webview.WebHttpCookieSameSitePolicy.STRICT) {
      return 'Strict';
    }
    return '';
  }
}
