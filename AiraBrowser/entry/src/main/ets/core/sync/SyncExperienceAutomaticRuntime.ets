import { hilog } from '@kit.PerformanceAnalysisKit';
import {
  AiraSyncProviderKind,
  AiraSyncRemoteKind,
  AiraSyncSettings,
  isAiraSyncProviderEnabled,
  resolveAiraHuaweiAccountIdentity,
  resolveAiraPersonalServerConfig,
  resolveAiraSyncDomainRuntimeState
} from '../../common/models/AiraSyncModels';
import {
  BrowserPreferencesChangeOrigin,
  PreferencesRepository
} from '../../data/preferences/PreferencesRepository';
import { SyncExperiencePersistedState, SyncExperienceStateStore } from '../../data/sync/SyncExperienceStateStore';
import { MembershipFeature } from '../../features/membership/MembershipFeature';
import {
  HistorySyncRunResult
} from '../../common/models/HistorySyncModels';
import { AiraAccountUnionLinkFunctionService } from '../../services/account/AiraAccountUnionLinkFunctionService';
import { AiraSyncConfigStore } from '../../services/sync/AiraSyncConfigStore';
import {
  HistorySyncService,
  resolveHistorySyncProviderKind
} from '../../services/sync/HistorySyncService';
import { PersonalizationSyncService } from '../../services/sync/PersonalizationSyncService';
import { SyncService } from '../../services/sync/SyncService';
import { sharedSyncRecoveryJournal } from '../../services/sync/SyncRecoveryJournal';
import {
  WebNetworkAvailabilityService,
  WebNetworkAvailabilitySnapshot
} from '../../services/web/WebNetworkAvailabilityService';
import {
  SyncBookmarkDomain,
  SyncBookmarkDomainRunOutcome
} from './SyncBookmarkDomain';
import {
  SyncPersonalizationDomain,
  SyncPersonalizationDomainRunOutcome
} from './SyncPersonalizationDomain';
import { SyncSettingsRefreshSignal } from './SyncSettingsRefreshSignal';
import { AiraSyncJankProbe } from '../../common/debug/AiraSyncJankProbe';
import { sharedBrowsingActivitySignal } from '../../common/activity/BrowsingActivitySignal';

const DOMAIN = 0x0000;
const TAG = 'SyncExperienceAuto';

const BOOKMARK_AUTO_SYNC_DELAY_MS: number = 20000;
const HUAWEI_BOOKMARK_INITIALIZATION_RETRY_DELAYS_MS: number[] = [10000, 30000, 60000, 120000, 300000];
const BOOKMARK_AUTO_SYNC_FOREGROUND_DELAY_MS: number = 30000;
const BOOKMARK_NETWORK_RECOVERY_DELAY_MS: number = 1000;
const INTERRUPTED_SYNC_DELAY_MS: number = 3000;
const BOOKMARK_PERIODIC_SYNC_STARTUP_DELAY_MS: number = 30000;
const BOOKMARK_PERIODIC_SYNC_INTERVAL_MS: number = 180000;
// A periodic run with no local change only needs to discover REMOTE changes. Reading and merging a
// full remote snapshot (measured ~100 KB plus a full compare/commit round trip) every 3 minutes
// costs network, RDB writes and cross-thread marshaling even when nothing changed. Widen the
// interval for that case; a local change keeps the 3-minute cadence.
const BOOKMARK_PERIODIC_IDLE_INTERVAL_MS: number = 15 * 60 * 1000;
export const HUAWEI_SPACE_TRANSPORT_WARMUP_DELAY_MS: number = 2000;
export const AUTOMATIC_DRAIN_YIELD_MS: number = 16;
// Deferral while the user is actively browsing: retry cadence and the cap after which the burst
// runs regardless, so a long continuous scroll cannot starve automatic sync. The cap is
// deliberately generous — this is background maintenance, and running it during a long scroll
// would reintroduce exactly the contention it exists to avoid.
const SYNC_BROWSING_DEFER_RETRY_MS: number = 1200;
const SYNC_BROWSING_DEFER_CAP_MS: number = 30000;
const BOOKMARK_WEBDAV_PERIODIC_SYNC_INTERVAL_MS: number = 15 * 60 * 1000;
const BOOKMARK_RETRY_MAX_DELAY_MS: number = 30 * 60 * 1000;

const PERSONALIZATION_HOME_SHORTCUT_CHANGE_DEBOUNCE_MS: number = 800;
const PERSONALIZATION_LOCAL_CHANGE_DEBOUNCE_MS: number = 5000;
const PERSONALIZATION_ACCOUNT_DELAY_MS: number = 5000;
const PERSONALIZATION_FOREGROUND_RECOVERY_DELAY_MS: number = 5000;
const PERSONALIZATION_NETWORK_RECOVERY_DELAY_MS: number = 1000;
const PERSONALIZATION_MIN_SYNC_GAP_MS: number = 5 * 60 * 1000;
const PERSONALIZATION_PERIODIC_SYNC_STARTUP_DELAY_MS: number = 30000;
const PERSONALIZATION_PERIODIC_SYNC_INTERVAL_MS: number = 15 * 60 * 1000;
const PERSONALIZATION_RETRY_START_DELAY_MS: number = 20000;
const PERSONALIZATION_RETRY_MAX_DELAY_MS: number = 30 * 60 * 1000;

const HISTORY_LOCAL_CHANGE_DEBOUNCE_MS: number = 5000;
const HISTORY_FOREGROUND_DELAY_MS: number = 5000;
export const HISTORY_STARTUP_QUIET_MS: number = 30000;

export function resolveHistoryStartupQuietDelayMs(
  reason: string,
  delayMs: number,
  quietUntil: number,
  now: number
): number {
  if (reason !== 'account' && reason !== 'foreground' && reason !== 'membership') {
    return delayMs;
  }
  return Math.max(delayMs, Math.max(0, quietUntil - now));
}
const HISTORY_NETWORK_RECOVERY_DELAY_MS: number = 1000;
const HISTORY_PERIODIC_STARTUP_DELAY_MS: number = 30000;
const HISTORY_PERIODIC_INTERVAL_MS: number = 3 * 60 * 1000;
// Idle cadence for history when no local change has happened since the last completed run; the
// periodic pass still runs (it discovers remote changes), just less often.
const HISTORY_PERIODIC_IDLE_INTERVAL_MS: number = 15 * 60 * 1000;
const HISTORY_RETRY_START_DELAY_MS: number = 20000;
const HISTORY_RETRY_MAX_DELAY_MS: number = 30 * 60 * 1000;
const MANUAL_RECENT_SUCCESS_WINDOW_MS: number = 30 * 1000;

type SyncExperienceRunMode = 'sync' | 'backup';

type SyncExperienceBookmarkAutomaticReason =
  | 'delayed'
  | 'foreground'
  | 'local_change'
  | 'network_recovery'
  | 'periodic'
  | 'retry';

type SyncExperiencePersonalizationAutomaticReason =
  | 'account'
  | 'home_shortcuts'
  | 'foreground'
  | 'membership'
  | 'network_recovery'
  | 'periodic'
  | 'retry'
  | 'local_change';

type SyncExperienceHistoryAutomaticReason =
  | 'account'
  | 'foreground'
  | 'membership'
  | 'network_recovery'
  | 'periodic'
  | 'retry'
  | 'local_change';

export interface SyncExperienceRuntimeRunResult {
  bookmark?: SyncBookmarkDomainRunOutcome;
  personalization?: SyncPersonalizationDomainRunOutcome;
  history?: HistorySyncRunResult;
}

export interface SyncExperienceAutomaticDomainSelection {
  runBookmarks: boolean;
  runPersonalization: boolean;
  runHistory: boolean;
}

export function isHuaweiSpaceTransportWarmupBeforePeriodicFreshness(): boolean {
  return HUAWEI_SPACE_TRANSPORT_WARMUP_DELAY_MS > 0 &&
    HUAWEI_SPACE_TRANSPORT_WARMUP_DELAY_MS < BOOKMARK_PERIODIC_SYNC_STARTUP_DELAY_MS;
}

export function resolveSyncExperienceAutomaticDomainSelection(
  requested: SyncExperienceAutomaticDomainSelection,
  bookmarkAutomaticAllowed: boolean
): SyncExperienceAutomaticDomainSelection {
  return {
    runBookmarks: requested.runBookmarks && bookmarkAutomaticAllowed,
    runPersonalization: requested.runPersonalization,
    runHistory: requested.runHistory
  };
}

export interface SyncExperienceAutomaticDomainTurn {
  current: SyncExperienceAutomaticDomainSelection;
  remainder: SyncExperienceAutomaticDomainSelection;
}

export function splitAutomaticDomainTurn(
  requested: SyncExperienceAutomaticDomainSelection
): SyncExperienceAutomaticDomainTurn {
  if (requested.runBookmarks) {
    return {
      current: { runBookmarks: true, runPersonalization: false, runHistory: false },
      remainder: {
        runBookmarks: false,
        runPersonalization: requested.runPersonalization,
        runHistory: requested.runHistory
      }
    };
  }
  if (requested.runPersonalization) {
    return {
      current: { runBookmarks: false, runPersonalization: true, runHistory: false },
      remainder: {
        runBookmarks: false,
        runPersonalization: false,
        runHistory: requested.runHistory
      }
    };
  }
  return {
    current: {
      runBookmarks: false,
      runPersonalization: false,
      runHistory: requested.runHistory
    },
    remainder: { runBookmarks: false, runPersonalization: false, runHistory: false }
  };
}

export function hasAutomaticDomainRemainder(selection: SyncExperienceAutomaticDomainSelection): boolean {
  return selection.runBookmarks || selection.runPersonalization || selection.runHistory;
}

interface SyncExperienceAutomaticClock {
  now(): number;
  setTimeout(callback: () => void, delayMs: number): number;
  clearTimeout(timerId: number): void;
}

type SyncExperienceRuntimeRequestKind = 'manual' | 'automatic';
type SyncExperienceBookmarkExecutionScope = 'enabled-domain' | 'configured-provider';

interface SyncExperienceRuntimeRequest {
  kind: SyncExperienceRuntimeRequestKind;
  automaticGeneration: number;
  enqueuedAt?: number;
  mode: SyncExperienceRunMode;
  runBookmarks: boolean;
  runPersonalization: boolean;
  runHistory: boolean;
  bookmarkExecutionScope: SyncExperienceBookmarkExecutionScope;
  bookmarkReason: SyncExperienceBookmarkAutomaticReason;
  personalizationReason: SyncExperiencePersonalizationAutomaticReason;
  historyReason: SyncExperienceHistoryAutomaticReason;
  bookmarkCompletionSequenceAtEnqueue: number;
  personalizationCompletionSequenceAtEnqueue: number;
  historyCompletionSequenceAtEnqueue: number;
}

class DefaultSyncExperienceAutomaticClock implements SyncExperienceAutomaticClock {
  now(): number {
    return Date.now();
  }

  setTimeout(callback: () => void, delayMs: number): number {
    return setTimeout(callback, delayMs);
  }

  clearTimeout(timerId: number): void {
    clearTimeout(timerId);
  }
}

export class SyncExperienceAutomaticRuntime {
  private syncService: SyncService;
  private personalizationSyncService: PersonalizationSyncService;
  private syncConfigStore: AiraSyncConfigStore;
  private membershipFeature: MembershipFeature;
  private accountUnionLinkService: AiraAccountUnionLinkFunctionService = new AiraAccountUnionLinkFunctionService();
  private bookmarkDomain: SyncBookmarkDomain;
  private personalizationDomain: SyncPersonalizationDomain;
  private historySyncService: HistorySyncService;
  private experienceStateStore: SyncExperienceStateStore;
  private clock: SyncExperienceAutomaticClock;
  private networkAvailabilityService: WebNetworkAvailabilityService;
  private syncSettingsRefreshSignal: SyncSettingsRefreshSignal;
  private bookmarkAutomaticAllowPredicate: () => boolean;

  private executionTail: Promise<void> = Promise.resolve();
  private executionRunning: boolean = false;
  private manualBookmarkCoverageCount: number = 0;
  private manualPersonalizationCoverageCount: number = 0;
  private manualHistoryCoverageCount: number = 0;
  private bookmarkAutomaticNotBefore: number = 0;
  private personalizationAutomaticNotBefore: number = 0;
  private historyAutomaticNotBefore: number = 0;
  private automaticDrainQueued: boolean = false;
  private automaticDrainTimerId: number = -1;
  // First moment we started holding automatic sync back for foreground browsing; 0 when not held.
  private automaticBrowsingDeferSinceMs: number = 0;
  private automaticGeneration: number = 0;
  private recoveryScanStarted: boolean = false;
  private huaweiTransportWarmupTimerId: number = -1;
  private huaweiTransportWarmupScheduled: boolean = false;
  private pendingBookmarkAutomaticRun: boolean = false;
  private pendingPersonalizationAutomaticRun: boolean = false;
  private pendingHistoryAutomaticRun: boolean = false;
  private pendingBookmarkReason: SyncExperienceBookmarkAutomaticReason = 'delayed';
  private pendingPersonalizationReason: SyncExperiencePersonalizationAutomaticReason = 'local_change';
  private pendingHistoryReason: SyncExperienceHistoryAutomaticReason = 'local_change';

  private appForeground: boolean = true;
  private bookmarkTimerId: number = -1;
  private bookmarkPeriodicTimerId: number = -1;
  private bookmarkHasPendingChanges: boolean = false;
  private bookmarkChangeRevision: number = 0;
  private bookmarkConsecutiveFailureCount: number = 0;
  private bookmarkFailureProviderIdentity: string = '';
  private bookmarkCompletionSequence: number = 0;
  private bookmarkCompletionCoveredRevision: number = -1;
  private bookmarkCompletionProviderIdentity: string = '';
  private bookmarkCompletionResult: SyncBookmarkDomainRunOutcome | undefined = undefined;
  private bookmarkCompletionAt: number = 0;

  private personalizationTimerId: number = -1;
  private personalizationPeriodicTimerId: number = -1;
  private personalizationScheduledAt: number = 0;
  private personalizationScheduledReason: SyncExperiencePersonalizationAutomaticReason = 'local_change';
  private personalizationRepositoriesReady: boolean = false;
  private networkRecoveryStarted: boolean = false;
  private personalizationPendingAccountSync: boolean = false;
  private personalizationLastAttemptAt: number = 0;
  private personalizationConsecutiveFailureCount: number = 0;
  private personalizationAttemptProviderIdentity: string = '';
  private personalizationChangeRevision: number = 0;
  private personalizationCompletionSequence: number = 0;
  private personalizationCompletionCoveredRevision: number = -1;
  private personalizationCompletionProviderIdentity: string = '';
  private personalizationCompletionResult: SyncPersonalizationDomainRunOutcome | undefined = undefined;
  private personalizationCompletionAt: number = 0;
  private personalizationLastObservedPlan: string = '';
  private preferencesSubscriptionKey: string = '';
  private corePreferencesFingerprint: string = '';
  private historyTimerId: number = -1;
  private historyPeriodicTimerId: number = -1;
  private historyStartupQuietUntil: number = 0;
  private historyConsecutiveFailureCount: number = 0;
  private historyFailureProviderIdentity: string = '';
  private historyChangeRevision: number = 0;
  private historyCompletionSequence: number = 0;
  private historyCompletionCoveredRevision: number = -1;
  private historyCompletionProviderIdentity: string = '';
  private historyCompletionResult: HistorySyncRunResult | undefined = undefined;
  private historyCompletionAt: number = 0;

  constructor(
    syncService: SyncService,
    personalizationSyncService: PersonalizationSyncService,
    syncConfigStore: AiraSyncConfigStore,
    membershipFeature: MembershipFeature,
    bookmarkDomain: SyncBookmarkDomain,
    personalizationDomain: SyncPersonalizationDomain,
    historySyncService: HistorySyncService,
    experienceStateStore: SyncExperienceStateStore,
    clock?: SyncExperienceAutomaticClock,
    networkAvailabilityService: WebNetworkAvailabilityService = new WebNetworkAvailabilityService(),
    syncSettingsRefreshSignal: SyncSettingsRefreshSignal = new SyncSettingsRefreshSignal(),
    bookmarkAutomaticAllowPredicate: () => boolean = (): boolean => true
  ) {
    this.syncService = syncService;
    this.personalizationSyncService = personalizationSyncService;
    this.syncConfigStore = syncConfigStore;
    this.membershipFeature = membershipFeature;
    this.bookmarkDomain = bookmarkDomain;
    this.personalizationDomain = personalizationDomain;
    this.historySyncService = historySyncService;
    this.experienceStateStore = experienceStateStore;
    this.clock = clock ?? new DefaultSyncExperienceAutomaticClock();
    this.networkAvailabilityService = networkAvailabilityService;
    this.syncSettingsRefreshSignal = syncSettingsRefreshSignal;
    this.bookmarkAutomaticAllowPredicate = bookmarkAutomaticAllowPredicate;
  }

  isRunning(): boolean {
    return this.executionRunning;
  }

  runManual(mode: SyncExperienceRunMode): Promise<SyncExperienceRuntimeRunResult> {
    return this.runManualDomains(mode, true, true, mode === 'sync', 'enabled-domain');
  }

  runManualBookmarkMaintenance(): Promise<SyncExperienceRuntimeRunResult> {
    return this.runManualDomains('sync', true, false, false, 'configured-provider');
  }

  runHistoryNow(): Promise<HistorySyncRunResult> {
    return this.enqueueSerializedOperation((): Promise<HistorySyncRunResult> => this.historySyncService.runNow());
  }

  loadProviderTransitionSelection(settings: AiraSyncSettings): Promise<SyncExperiencePersistedState> {
    return this.experienceStateStore.initialize(
      settings.bookmarkSyncEnabled, settings.personalizationSyncEnabled, settings.remoteKind !== 'none'
    );
  }

  async runHistoryProviderTransitionWithinCurrentOperation(
    provider: AiraSyncProviderKind,
    currentProvider: AiraSyncRemoteKind
  ): Promise<HistorySyncRunResult | undefined> {
    const selection = this.experienceStateStore.getState();
    if (selection.historySelected !== true) {
      return undefined;
    }
    const target = resolveHistorySyncProviderKind(provider);
    if (target === undefined) {
      return undefined;
    }
    const source = resolveHistorySyncProviderKind(currentProvider);
    if (source === target) {
      return undefined;
    }
    // A paused device may change the selected destination, but must not
    // exchange visits with either provider until the user resumes sync.
    if (selection.suspended) {
      if (target === 'self_hosted' || source === 'self_hosted') {
        await this.stageHistoryTarget(target);
      }
      return { ok: true, appliedChangeCount: 0, uploadedMutationCount: 0, message: '' };
    }
    let sourceResult: HistorySyncRunResult | undefined = undefined;
    if (source !== undefined) {
      // Refresh the old source when possible, but its availability must not trap
      // the user there. The target still merges and confirms the durable local
      // state (including deletion frontiers) before the Provider can change.
      try {
        sourceResult = await this.historySyncService.runForProvider(source, 'source_transition');
      } catch (error) {
        sourceResult = {
          ok: false,
          appliedChangeCount: 0,
          uploadedMutationCount: 0,
          message: error instanceof Error ? error.message : '原同步方式的历史记录暂时无法取回。'
        };
      }
      if (!sourceResult.ok) {
        hilog.warn(DOMAIN, TAG,
          'History Provider transition continues with local state source=%{public}s target=%{public}s reason=%{public}s',
          source, target, sourceResult.message);
      }
    }
    const targetResult = await this.historySyncService.runForProvider(target, 'target_transition');
    if (targetResult.ok) {
      if (target === 'self_hosted' || source === 'self_hosted') {
        await this.stageHistoryTarget(target);
      } else {
        const settings = this.syncConfigStore.getSettings();
        const account = resolveAiraHuaweiAccountIdentity(settings.huaweiCloud, settings.huaweiSpace);
        await this.experienceStateStore.setHistorySelected(true, account.uid);
      }
    }
    return {
      ok: targetResult.ok,
      appliedChangeCount: (sourceResult?.appliedChangeCount ?? 0) + targetResult.appliedChangeCount,
      uploadedMutationCount: (sourceResult?.uploadedMutationCount ?? 0) + targetResult.uploadedMutationCount,
      message: targetResult.ok && sourceResult?.ok === false
        ? `${targetResult.message}\n原同步方式的历史记录未能完整取回，已使用本机已有记录与目标合并。` +
          '未取回的记录仍保留在原同步方式。'
        : targetResult.message
    };
  }

  private async stageHistoryTarget(target: AiraSyncProviderKind): Promise<void> {
    const settings = this.syncConfigStore.getSettings();
    const uid = target === 'self_hosted'
      ? resolveAiraPersonalServerConfig(settings).instanceId.trim()
      : resolveAiraHuaweiAccountIdentity(settings.huaweiCloud, settings.huaweiSpace).uid;
    await this.experienceStateStore.stageHistoryBinding(target, uid);
  }

  async finishHistoryProviderTransition(): Promise<void> {
    const settings = this.syncConfigStore.getSettings();
    const identity = this.historySyncService.resolveCurrentIdentity();
    await this.experienceStateStore.finishHistoryBinding(settings.remoteKind, identity?.accountUid ?? '');
  }

  runProviderTransition<T>(operation: () => Promise<T>): Promise<T> {
    this.invalidateQueuedAutomaticDrain();
    return this.enqueueSerializedOperation(async (): Promise<T> => {
      try {
        return await operation();
      } finally {
        this.schedulePendingAutomaticDrain();
      }
    });
  }

  private runManualDomains(
    mode: SyncExperienceRunMode,
    runBookmarks: boolean,
    runPersonalization: boolean,
    runHistory: boolean,
    bookmarkExecutionScope: SyncExperienceBookmarkExecutionScope
  ): Promise<SyncExperienceRuntimeRunResult> {
    const coversAutomaticFreshness = mode === 'sync';
    if (coversAutomaticFreshness) {
      this.beginManualCoverage(runBookmarks, runPersonalization, runHistory);
    }
    const enqueuedAt = this.clock.now();
    let completedResult: SyncExperienceRuntimeRunResult | undefined = undefined;
    return this.enqueueExecution({
      kind: 'manual',
      automaticGeneration: this.automaticGeneration,
      enqueuedAt,
      mode: mode,
      runBookmarks: runBookmarks,
      runPersonalization: runPersonalization,
      runHistory: runHistory,
      bookmarkExecutionScope: bookmarkExecutionScope,
      bookmarkReason: 'delayed',
      personalizationReason: 'local_change',
      historyReason: 'local_change',
      bookmarkCompletionSequenceAtEnqueue: this.bookmarkCompletionSequence,
      personalizationCompletionSequenceAtEnqueue: this.personalizationCompletionSequence,
      historyCompletionSequenceAtEnqueue: this.historyCompletionSequence
    }).then((result: SyncExperienceRuntimeRunResult): SyncExperienceRuntimeRunResult => {
      completedResult = result;
      return result;
    }).finally((): void => {
      if (!coversAutomaticFreshness) {
        return;
      }
      this.endManualCoverage(runBookmarks, runPersonalization, runHistory);
      this.resumeAutomaticSchedulesAfterManual(
        bookmarkExecutionScope,
        runBookmarks,
        runPersonalization,
        runHistory,
        completedResult
      );
    });
  }

  private beginManualCoverage(
    runBookmarks: boolean,
    runPersonalization: boolean,
    runHistory: boolean
  ): void {
    if (runBookmarks) {
      this.manualBookmarkCoverageCount += 1;
      this.pendingBookmarkAutomaticRun = false;
      this.cancelBookmarkTimer();
      this.cancelBookmarkPeriodicSync();
    }
    if (runPersonalization) {
      this.manualPersonalizationCoverageCount += 1;
      this.pendingPersonalizationAutomaticRun = false;
      this.cancelPersonalizationTimer();
      this.cancelPersonalizationPeriodicSync();
    }
    if (runHistory) {
      this.manualHistoryCoverageCount += 1;
      this.pendingHistoryAutomaticRun = false;
      this.cancelHistoryTimer();
      this.cancelHistoryPeriodicSync();
    }
  }

  private endManualCoverage(
    runBookmarks: boolean,
    runPersonalization: boolean,
    runHistory: boolean
  ): void {
    if (runBookmarks) {
      this.manualBookmarkCoverageCount = Math.max(0, this.manualBookmarkCoverageCount - 1);
    }
    if (runPersonalization) {
      this.manualPersonalizationCoverageCount = Math.max(0, this.manualPersonalizationCoverageCount - 1);
    }
    if (runHistory) {
      this.manualHistoryCoverageCount = Math.max(0, this.manualHistoryCoverageCount - 1);
    }
  }

  private resumeAutomaticSchedulesAfterManual(
    bookmarkExecutionScope: SyncExperienceBookmarkExecutionScope,
    runBookmarks: boolean,
    runPersonalization: boolean,
    runHistory: boolean,
    result: SyncExperienceRuntimeRunResult | undefined
  ): void {
    const now = this.clock.now();
    const bookmarkDelay = this.getActiveProviderKind() === 'webdav'
      ? BOOKMARK_WEBDAV_PERIODIC_SYNC_INTERVAL_MS
      : BOOKMARK_PERIODIC_SYNC_INTERVAL_MS;
    const bookmarkSucceeded = bookmarkExecutionScope === 'enabled-domain' && result?.bookmark?.type === 'completed';
    const personalizationSucceeded = result?.personalization?.type === 'sync-completed';
    const historySucceeded = result?.history?.ok === true;
    if (runBookmarks && bookmarkSucceeded && this.manualBookmarkCoverageCount <= 0) {
      this.bookmarkAutomaticNotBefore = now + bookmarkDelay;
    }
    if (runPersonalization && personalizationSucceeded && this.manualPersonalizationCoverageCount <= 0) {
      this.personalizationAutomaticNotBefore = now + PERSONALIZATION_PERIODIC_SYNC_INTERVAL_MS;
    }
    if (runHistory && historySucceeded && this.manualHistoryCoverageCount <= 0) {
      this.historyAutomaticNotBefore = now + HISTORY_PERIODIC_INTERVAL_MS;
    }
    if (!this.appForeground) {
      return;
    }
    if (runBookmarks && this.manualBookmarkCoverageCount <= 0 && this.isBookmarkAutomaticSyncActive()) {
      if (bookmarkSucceeded) {
        this.scheduleBookmarkPeriodicRun(bookmarkDelay);
      } else if (result?.bookmark?.type !== 'blocked') {
        this.scheduleBookmarkAutomaticRun('retry', this.resolveBookmarkDelayedRunDelayMs());
      }
    }
    if (runPersonalization && this.manualPersonalizationCoverageCount <= 0 &&
      this.personalizationRepositoriesReady && this.isPersonalizationAutomaticSyncActive()) {
      if (personalizationSucceeded) {
        this.schedulePersonalizationPeriodicRun(PERSONALIZATION_PERIODIC_SYNC_INTERVAL_MS);
      } else {
        this.schedulePersonalizationIfActive('retry', this.resolvePersonalizationRetryDelayMs());
      }
    }
    if (runHistory && this.manualHistoryCoverageCount <= 0 && this.isHistoryAutomaticSyncActive()) {
      if (historySucceeded) {
        this.scheduleHistoryPeriodicRun(HISTORY_PERIODIC_INTERVAL_MS);
      } else {
        this.scheduleHistoryIfActive('retry', this.resolveHistoryRetryDelayMs());
      }
    }
  }

  bindPreferenceChanges(preferencesRepository: PreferencesRepository): void {
    if (this.preferencesSubscriptionKey.length > 0) {
      return;
    }
    this.corePreferencesFingerprint = this.personalizationSyncService.buildCorePreferencesFingerprint();
    this.preferencesSubscriptionKey = preferencesRepository.subscribe((_preferences, _scope, origin) => {
      this.handlePreferenceChange(origin);
    });
  }

  markRepositoriesReady(): void {
    if (this.personalizationRepositoriesReady) {
      return;
    }
    this.personalizationRepositoriesReady = true;
    this.startNetworkRecovery();
    if (this.appForeground) {
      this.notifyPersonalizationForeground();
      this.schedulePersonalizationPeriodicSync();
    }
    if (this.personalizationPendingAccountSync) {
      this.personalizationPendingAccountSync = false;
      this.schedulePersonalizationIfActive('account', PERSONALIZATION_ACCOUNT_DELAY_MS);
    }
  }

  notifyAppContentReady(): void {
    AiraSyncJankProbe.startCapture('cold_start');
    AiraSyncJankProbe.mark('content_ready');
    this.appForeground = true;
    if (this.historyStartupQuietUntil <= 0) {
      this.historyStartupQuietUntil = this.clock.now() + HISTORY_STARTUP_QUIET_MS;
    }
    this.startNetworkRecovery();
    this.scheduleHuaweiSpaceTransportWarmup();
    this.runPendingBookmarksOnForeground();
    this.scheduleBookmarkPeriodicSync();
    this.notifyPersonalizationForeground();
    this.schedulePersonalizationPeriodicSync();
    this.scheduleHistoryIfActive('foreground', HISTORY_FOREGROUND_DELAY_MS);
    this.scheduleHistoryPeriodicSync();
    this.ensureAccountUnionLink();
  }

  // A returning installation may still have only its old account UID. The
  // session service binds it silently, once, using a verified Huawei code.
  private ensureAccountUnionLink(): void {
    const settings = this.syncConfigStore.getSettings();
    const identity = resolveAiraHuaweiAccountIdentity(settings.huaweiCloud, settings.huaweiSpace);
    if (identity.uid.length <= 0) {
      return;
    }
    this.accountUnionLinkService.linkUnionId(identity.uid)
      .catch((_error: Error): void => {
      });
  }

  notifyAppForeground(): void {
    AiraSyncJankProbe.startCapture('foreground');
    AiraSyncJankProbe.mark('app_foreground');
    this.appForeground = true;
    this.startNetworkRecovery();
    this.scheduleHuaweiSpaceTransportWarmup();
    this.runPendingBookmarksOnForeground();
    this.scheduleBookmarkPeriodicSync();
    this.notifyPersonalizationForeground();
    this.schedulePersonalizationPeriodicSync();
    this.scheduleHistoryIfActive('foreground', HISTORY_FOREGROUND_DELAY_MS);
    this.scheduleHistoryPeriodicSync();
    this.ensureAccountUnionLink();
  }

  notifyAppBackground(): void {
    AiraSyncJankProbe.stopCapture('background');
    this.appForeground = false;
    this.cancelHuaweiSpaceTransportWarmupTimer();
    this.cancelAutomaticDrainTimer();
    this.automaticDrainQueued = false;
    this.cancelBookmarkAutomaticSync();
    this.cancelPersonalizationAutomaticSync();
    this.cancelHistoryAutomaticSync();
  }

  async recordBookmarkMutation(changedAt: number): Promise<void> {
    this.bookmarkHasPendingChanges = true;
    this.bookmarkChangeRevision += 1;
    await this.syncService.initializeAiraSyncSettings();
    await this.syncService.markBookmarkSyncPending(changedAt > 0 ? changedAt : this.clock.now());
    if (this.isBookmarkAutomaticSyncActive()) {
      this.scheduleBookmarkLocalChangeRun();
    }
  }

  runPendingBookmarksOnForeground(): void {
    this.appForeground = true;
    void this.runPendingBookmarksOnForegroundAsync();
  }

  scheduleBookmarkPeriodicSync(): void {
    if (!this.isBookmarkAutomaticSyncActive()) {
      this.cancelBookmarkPeriodicSync();
      return;
    }
    if (this.bookmarkPeriodicTimerId >= 0) {
      return;
    }
    this.scheduleBookmarkPeriodicRun(Math.max(
      BOOKMARK_PERIODIC_SYNC_STARTUP_DELAY_MS,
      this.remainingBookmarkDelay()
    ));
  }

  schedulePendingBookmarkSync(): void {
    this.bookmarkHasPendingChanges = true;
    this.startNetworkRecovery();
    if (!this.isBookmarkAutomaticSyncActive()) {
      return;
    }
    this.scheduleBookmarkAutomaticRun('delayed', BOOKMARK_NETWORK_RECOVERY_DELAY_MS);
  }

  cancelBookmarkAutomaticSync(): void {
    this.cancelBookmarkTimer();
    this.cancelBookmarkPeriodicSync();
    this.pendingBookmarkAutomaticRun = false;
    this.stopNetworkRecoveryIfInactive();
  }

  notifyAccountChanged(): Promise<void> {
    this.startNetworkRecovery();
    this.scheduleHistoryIfActive('account', HISTORY_FOREGROUND_DELAY_MS);
    if (!this.personalizationRepositoriesReady) {
      this.personalizationPendingAccountSync = true;
      return Promise.resolve();
    }
    this.schedulePersonalizationIfActive('account', PERSONALIZATION_ACCOUNT_DELAY_MS);
    return Promise.resolve();
  }

  notifyPersonalizationLocalSettingsChanged(): void {
    if (!this.personalizationRepositoriesReady) {
      return;
    }
    this.personalizationChangeRevision += 1;
    this.startNetworkRecovery();
    this.schedulePersonalizationIfActive('local_change', PERSONALIZATION_LOCAL_CHANGE_DEBOUNCE_MS);
  }

  notifyHomeShortcutsChanged(): void {
    if (!this.personalizationRepositoriesReady) {
      return;
    }
    this.personalizationChangeRevision += 1;
    this.startNetworkRecovery();
    this.schedulePersonalizationIfActive(
      'home_shortcuts',
      PERSONALIZATION_HOME_SHORTCUT_CHANGE_DEBOUNCE_MS
    );
  }

  notifyHistoryLocalChanged(): void {
    this.historyChangeRevision += 1;
    this.startNetworkRecovery();
    this.scheduleHistoryIfActive('local_change', HISTORY_LOCAL_CHANGE_DEBOUNCE_MS);
  }

  notifyHistoryProviderChanged(): void {
    if (!this.isHistoryAutomaticSyncActive()) {
      this.cancelHistoryAutomaticSync();
      return;
    }
    this.startNetworkRecovery();
    this.scheduleHistoryPeriodicSync();
  }

  scheduleEnabledHistorySync(): void {
    this.startNetworkRecovery();
    this.scheduleHistoryIfActive('network_recovery', HISTORY_NETWORK_RECOVERY_DELAY_MS);
    this.scheduleHistoryPeriodicSync();
  }

  notifyMembershipStateChanged(): void {
    const plan = this.membershipFeature.getState().plan;
    const becamePro = plan === 'pro' && this.personalizationLastObservedPlan !== 'pro';
    this.personalizationLastObservedPlan = plan;
    if (this.isHistoryAutomaticSyncActive()) {
      this.startNetworkRecovery();
      this.scheduleHistoryIfActive('membership', HISTORY_FOREGROUND_DELAY_MS);
    } else {
      this.cancelHistoryAutomaticSync();
    }
    if (!this.isPersonalizationAutomaticSyncActive()) {
      this.cancelPersonalizationTimer();
      this.personalizationPendingAccountSync = false;
      return;
    }
    if (!this.personalizationRepositoriesReady) {
      this.personalizationPendingAccountSync = becamePro;
      return;
    }
    this.startNetworkRecovery();
    if (becamePro) {
      this.schedulePersonalizationIfActive('membership', PERSONALIZATION_ACCOUNT_DELAY_MS);
    }
  }

  cancelPersonalizationAutomaticSync(): void {
    this.cancelPersonalizationTimer();
    this.cancelPersonalizationPeriodicSync();
    this.personalizationPendingAccountSync = false;
    this.pendingPersonalizationAutomaticRun = false;
    this.stopNetworkRecoveryIfInactive();
  }

  cancelHistoryAutomaticSync(): void {
    this.cancelHistoryTimer();
    this.cancelHistoryPeriodicSync();
    this.pendingHistoryAutomaticRun = false;
    this.stopNetworkRecoveryIfInactive();
  }

  async clearHistorySelectionForWebdav(): Promise<void> {
    if (this.experienceStateStore.getState().historySelected) {
      await this.experienceStateStore.setHistorySelected(false);
    }
    this.cancelHistoryAutomaticSync();
  }

  private enqueueExecution(
    request: SyncExperienceRuntimeRequest
  ): Promise<SyncExperienceRuntimeRunResult> {
    return this.enqueueSerializedOperation(
      (): Promise<SyncExperienceRuntimeRunResult> => this.executeRequest(request)
    );
  }

  private enqueueSerializedOperation<T>(operation: () => Promise<T>): Promise<T> {
    const queued = this.executionTail.then(async (): Promise<T> => {
      this.executionRunning = true;
      try {
        return await operation();
      } finally {
        this.executionRunning = false;
        try {
          this.syncSettingsRefreshSignal.bump();
        } catch (_error) {
        }
      }
    });
    this.executionTail = queued.then(
      (): void => {},
      (_error: Error): void => {}
    );
    return queued;
  }

  private async executeRequest(
    request: SyncExperienceRuntimeRequest
  ): Promise<SyncExperienceRuntimeRunResult> {
    if (request.kind === 'automatic' && request.automaticGeneration !== this.automaticGeneration) {
      return {};
    }
    const diagnosticRun = AiraSyncJankProbe.beginRun(
      request.kind, this.getActiveProviderKind(), request.mode
    );
    const executeStartedAt = Date.now();
    let remainderPersonalization = false;
    let remainderHistory = false;
    let remainderPersonalizationReason: SyncExperiencePersonalizationAutomaticReason = request.personalizationReason;
    let remainderHistoryReason: SyncExperienceHistoryAutomaticReason = request.historyReason;
    try {
    let runBookmarks = request.runBookmarks;
    let runPersonalization = request.runPersonalization;
    let runHistory = request.runHistory;
    let bookmarkReason = request.bookmarkReason;
    let personalizationReason = request.personalizationReason;
    let historyReason = request.historyReason;
    if (request.kind === 'automatic') {
      this.automaticDrainQueued = false;
      runBookmarks = this.pendingBookmarkAutomaticRun;
      runPersonalization = this.pendingPersonalizationAutomaticRun;
      runHistory = this.pendingHistoryAutomaticRun;
      bookmarkReason = this.pendingBookmarkReason;
      personalizationReason = this.pendingPersonalizationReason;
      historyReason = this.pendingHistoryReason;
      this.pendingBookmarkAutomaticRun = false;
      this.pendingPersonalizationAutomaticRun = false;
      this.pendingHistoryAutomaticRun = false;
      const selection = resolveSyncExperienceAutomaticDomainSelection({
        runBookmarks: runBookmarks,
        runPersonalization: runPersonalization,
        runHistory: runHistory
      }, this.isAutomaticBookmarkGateOpen());
      runBookmarks = selection.runBookmarks;
      runPersonalization = selection.runPersonalization;
      runHistory = selection.runHistory;
    }

    const settings = await this.syncService.initializeAiraSyncSettings();
    AiraSyncJankProbe.markExtra(
      'execute_request_domains',
      `kind=${request.kind} bookmarks=${runBookmarks ? 1 : 0} personalization=${runPersonalization ? 1 : 0} history=${runHistory ? 1 : 0} bookmarkReason=${bookmarkReason} personalizationReason=${personalizationReason} historyReason=${historyReason}`
    );
    const result: SyncExperienceRuntimeRunResult = {};
    if (this.yieldStaleAutomaticRemainder(
      request,
      runBookmarks,
      runPersonalization,
      runHistory,
      bookmarkReason,
      personalizationReason,
      historyReason
    )) {
      return result;
    }
    if (request.kind === 'automatic') {
      // A timer can fire while a slow request still owns the serial queue. Its
      // retry deadline only becomes known when that request finishes. Leave
      // the failed domain to its retry timer and let other domains run now.
      const turn = splitAutomaticDomainTurn({
        runBookmarks: runBookmarks && this.remainingBookmarkDelay(true) === 0,
        runPersonalization: runPersonalization && this.remainingPersonalizationDelay(true) === 0,
        runHistory: runHistory && this.remainingHistoryDelay(true) === 0
      });
      runBookmarks = turn.current.runBookmarks;
      runPersonalization = turn.current.runPersonalization;
      runHistory = turn.current.runHistory;
      remainderPersonalization = turn.remainder.runPersonalization;
      remainderHistory = turn.remainder.runHistory;
      remainderPersonalizationReason = personalizationReason;
      remainderHistoryReason = historyReason;
      if (hasAutomaticDomainRemainder(turn.remainder)) {
        AiraSyncJankProbe.markExtra(
          'automatic_domain_split',
          `keep_bookmarks=${runBookmarks ? 1 : 0} keep_personalization=${runPersonalization ? 1 : 0} keep_history=${runHistory ? 1 : 0} remainder_personalization=${remainderPersonalization ? 1 : 0} remainder_history=${remainderHistory ? 1 : 0}`
        );
      }
    }
    const bookmarkReady = settings.bookmarkSyncEnabled === true ||
      request.bookmarkExecutionScope === 'configured-provider';
    if (runBookmarks && bookmarkReady && settings.remoteKind !== 'none') {
      this.consumeAutomaticIntentBeforeManualDomain(request, 'bookmark');
      const adoptedBookmark = this.resolveAdoptedBookmarkCompletion(request);
      const bookmarkOutcome = adoptedBookmark ?? await this.executeBookmarkDomain(
          request.mode,
          request.kind === 'automatic',
          bookmarkReason,
          request.bookmarkExecutionScope
        );
      if (bookmarkOutcome !== undefined) {
        result.bookmark = bookmarkOutcome;
      }
    }
    runBookmarks = false;
    if (this.yieldStaleAutomaticRemainder(
      request,
      runBookmarks,
      runPersonalization,
      runHistory,
      bookmarkReason,
      personalizationReason,
      historyReason
    )) {
      return result;
    }
    const refreshedSettings = this.syncConfigStore.getSettings();
    if (runPersonalization && refreshedSettings.personalizationSyncEnabled === true &&
      refreshedSettings.remoteKind !== 'none') {
      this.consumeAutomaticIntentBeforeManualDomain(request, 'personalization');
      result.personalization = this.resolveAdoptedPersonalizationCompletion(request) ??
        await this.executePersonalizationDomain(
          request.mode,
          request.kind === 'automatic',
          personalizationReason
        );
    }
    runPersonalization = false;
    if (this.yieldStaleAutomaticRemainder(
      request,
      runBookmarks,
      runPersonalization,
      runHistory,
      bookmarkReason,
      personalizationReason,
      historyReason
    )) {
      return result;
    }
    if (runHistory && request.mode === 'sync' && this.isHistoryDomainEnabled()) {
      this.consumeAutomaticIntentBeforeManualDomain(request, 'history');
      result.history = this.resolveAdoptedHistoryCompletion(request) ??
        await this.executeHistoryDomain(request.kind === 'automatic', historyReason);
    }
    return result;
    } finally {
      if (request.kind === 'automatic' && (remainderPersonalization || remainderHistory)) {
        this.requestAutomaticRun(
          false,
          remainderPersonalization,
          request.bookmarkReason,
          remainderPersonalizationReason,
          remainderHistory,
          remainderHistoryReason
        );
      }
      AiraSyncJankProbe.endExtra('execute_request', executeStartedAt, `kind=${request.kind}`);
      AiraSyncJankProbe.endRun(diagnosticRun);
    }
  }

  private resolveAdoptedBookmarkCompletion(
    request: SyncExperienceRuntimeRequest
  ): SyncBookmarkDomainRunOutcome | undefined {
    const completedAfterRequest = this.bookmarkCompletionSequence > request.bookmarkCompletionSequenceAtEnqueue;
    const recentlyCompletedBeforeRequest = this.isRecentCompletionAvailable(request, this.bookmarkCompletionAt);
    if (request.kind !== 'manual' || request.mode !== 'sync' ||
      request.bookmarkExecutionScope !== 'enabled-domain' ||
      (!completedAfterRequest && !recentlyCompletedBeforeRequest) ||
      this.bookmarkCompletionCoveredRevision !== this.bookmarkChangeRevision ||
      this.bookmarkCompletionProviderIdentity !== this.resolveDomainProviderIdentity('bookmark') ||
      this.bookmarkCompletionResult?.type !== 'completed') {
      return undefined;
    }
    return this.bookmarkCompletionResult;
  }

  private resolveAdoptedPersonalizationCompletion(
    request: SyncExperienceRuntimeRequest
  ): SyncPersonalizationDomainRunOutcome | undefined {
    const completedAfterRequest =
      this.personalizationCompletionSequence > request.personalizationCompletionSequenceAtEnqueue;
    const recentlyCompletedBeforeRequest = this.isRecentCompletionAvailable(request, this.personalizationCompletionAt);
    if (request.kind !== 'manual' || request.mode !== 'sync' ||
      (!completedAfterRequest && !recentlyCompletedBeforeRequest) ||
      this.personalizationCompletionCoveredRevision !== this.personalizationChangeRevision ||
      this.personalizationCompletionProviderIdentity !== this.resolveDomainProviderIdentity('personalization') ||
      this.personalizationCompletionResult?.type !== 'sync-completed') {
      return undefined;
    }
    return this.personalizationCompletionResult;
  }

  private resolveAdoptedHistoryCompletion(
    request: SyncExperienceRuntimeRequest
  ): HistorySyncRunResult | undefined {
    const completedAfterRequest = this.historyCompletionSequence > request.historyCompletionSequenceAtEnqueue;
    const recentlyCompletedBeforeRequest = this.isRecentCompletionAvailable(request, this.historyCompletionAt);
    if (request.kind !== 'manual' || request.mode !== 'sync' ||
      (!completedAfterRequest && !recentlyCompletedBeforeRequest) ||
      this.historyCompletionCoveredRevision !== this.historyChangeRevision ||
      this.historyCompletionProviderIdentity !== this.resolveHistoryProviderIdentity() ||
      this.historyCompletionResult?.ok !== true) {
      return undefined;
    }
    return this.historyCompletionResult;
  }

  private isRecentCompletionAvailable(request: SyncExperienceRuntimeRequest, completedAt: number): boolean {
    const requestedAt = request.enqueuedAt ?? 0;
    return requestedAt > 0 && completedAt > 0 && requestedAt >= completedAt &&
      requestedAt - completedAt <= MANUAL_RECENT_SUCCESS_WINDOW_MS;
  }

  private consumeAutomaticIntentBeforeManualDomain(
    request: SyncExperienceRuntimeRequest,
    domain: 'bookmark' | 'personalization' | 'history'
  ): void {
    if (request.kind !== 'manual' || request.mode !== 'sync') {
      return;
    }
    if (domain === 'bookmark') {
      this.pendingBookmarkAutomaticRun = false;
      this.cancelBookmarkTimer();
      return;
    }
    if (domain === 'personalization') {
      this.pendingPersonalizationAutomaticRun = false;
      this.cancelPersonalizationTimer();
      return;
    }
    this.pendingHistoryAutomaticRun = false;
    this.cancelHistoryTimer();
  }

  private async executeBookmarkDomain(
    mode: SyncExperienceRunMode,
    automatic: boolean,
    reason: SyncExperienceBookmarkAutomaticReason,
    executionScope: SyncExperienceBookmarkExecutionScope
  ): Promise<SyncBookmarkDomainRunOutcome | undefined> {
    const diagnosticStage = AiraSyncJankProbe.beginStage('bookmark_domain_scope');
    try {
    if (automatic && reason !== 'periodic' && !await this.hasBookmarkPendingChanges()) {
      this.stopNetworkRecoveryIfInactive();
      return undefined;
    }
    const startRevision = this.bookmarkChangeRevision;
    const providerIdentity = this.resolveDomainProviderIdentity('bookmark');
    const domainStartedAt = Date.now();
    AiraSyncJankProbe.markExtra('bookmark_domain_start', `automatic=${automatic ? 1 : 0} reason=${reason}`);
    const outcome = await this.bookmarkDomain.runImmediateSync(
      undefined,
      mode === 'backup',
      executionScope === 'configured-provider' ? 'configured-provider-maintenance' : 'enabled-domain',
      automatic
    );
    AiraSyncJankProbe.endExtra('bookmark_domain', domainStartedAt, `type=${outcome.type} reason=${reason}`);
    if (outcome.type === 'completed') {
      this.bookmarkConsecutiveFailureCount = 0;
      if (mode === 'sync' && executionScope === 'enabled-domain') {
        this.bookmarkCompletionSequence += 1;
        this.bookmarkCompletionCoveredRevision = startRevision;
        this.bookmarkCompletionProviderIdentity = providerIdentity;
        this.bookmarkCompletionResult = outcome;
        this.bookmarkCompletionAt = this.clock.now();
      }
      this.bookmarkHasPendingChanges = this.bookmarkChangeRevision !== startRevision;
      if (this.bookmarkHasPendingChanges && this.appForeground) {
        this.scheduleBookmarkLocalChangeRun();
      } else if (automatic && mode === 'sync' && executionScope === 'enabled-domain') {
        this.pendingBookmarkAutomaticRun = false;
        this.cancelBookmarkTimer();
        if (this.manualBookmarkCoverageCount <= 0 && this.isBookmarkAutomaticSyncActive()) {
          const interval = this.getActiveProviderKind() === 'webdav'
            ? BOOKMARK_WEBDAV_PERIODIC_SYNC_INTERVAL_MS
            : BOOKMARK_PERIODIC_SYNC_INTERVAL_MS;
          this.bookmarkAutomaticNotBefore = this.bookmarkCompletionAt + interval;
          this.scheduleBookmarkPeriodicRun(interval);
        }
      }
      this.stopNetworkRecoveryIfInactive();
      return outcome;
    }
    if (providerIdentity !== this.resolveDomainProviderIdentity('bookmark')) {
      return outcome;
    }
    this.bookmarkHasPendingChanges = true;
    this.bookmarkCompletionResult = undefined;
    if (outcome.type === 'blocked') {
      this.stopNetworkRecoveryIfInactive();
      return outcome;
    }
    this.bookmarkConsecutiveFailureCount = providerIdentity === this.bookmarkFailureProviderIdentity
      ? this.bookmarkConsecutiveFailureCount + 1 : 1;
    this.bookmarkFailureProviderIdentity = providerIdentity;
    this.bookmarkAutomaticNotBefore = this.clock.now() + this.resolveBookmarkDelayedRunDelayMs();
    // A manual backup does not consume automatic edits or resume their timers.
    const pendingDuringBackup = mode === 'backup' && (this.bookmarkTimerId >= 0 || this.pendingBookmarkAutomaticRun);
    if ((automatic || pendingDuringBackup) && this.manualBookmarkCoverageCount <= 0 && this.appForeground &&
      this.isBookmarkAutomaticSyncActive()) {
      this.scheduleBookmarkRetryRun();
    }
    hilog.warn(
      DOMAIN,
      TAG,
      'bookmark sync failed reason=%{public}s error=%{public}s',
      reason,
      outcome.message
    );
    this.stopNetworkRecoveryIfInactive();
    return outcome;
    } finally {
      AiraSyncJankProbe.endStage(diagnosticStage);
    }
  }

  private async executePersonalizationDomain(
    mode: SyncExperienceRunMode,
    automatic: boolean,
    reason: SyncExperiencePersonalizationAutomaticReason
  ): Promise<SyncPersonalizationDomainRunOutcome> {
    const diagnosticStage = AiraSyncJankProbe.beginStage('personalization_domain_scope');
    try {
    const startRevision = this.personalizationChangeRevision;
    const providerIdentity = this.resolveDomainProviderIdentity('personalization');
    if (this.personalizationAttemptProviderIdentity !== providerIdentity) {
      this.personalizationConsecutiveFailureCount = 0;
    }
    this.personalizationAttemptProviderIdentity = providerIdentity;
    this.personalizationLastAttemptAt = this.clock.now();
    const domainStartedAt = Date.now();
    AiraSyncJankProbe.markExtra('personalization_domain_start', `automatic=${automatic ? 1 : 0} reason=${reason}`);
    const outcome = await this.personalizationDomain.syncDomainNow(mode === 'backup');
    AiraSyncJankProbe.endExtra('personalization_domain', domainStartedAt, `type=${outcome.type} reason=${reason}`);
    if (outcome.type === 'sync-completed') {
      this.personalizationConsecutiveFailureCount = 0;
      if (mode === 'sync') {
        this.personalizationCompletionSequence += 1;
        this.personalizationCompletionCoveredRevision = startRevision;
        this.personalizationCompletionProviderIdentity = providerIdentity;
        this.personalizationCompletionResult = outcome;
        this.personalizationCompletionAt = this.clock.now();
      }
      if (automatic && mode === 'sync' && this.personalizationChangeRevision === startRevision) {
        this.pendingPersonalizationAutomaticRun = false;
        this.cancelPersonalizationTimer();
        if (this.manualPersonalizationCoverageCount <= 0 && this.personalizationRepositoriesReady &&
          this.isPersonalizationAutomaticSyncActive()) {
          this.personalizationAutomaticNotBefore =
            this.personalizationCompletionAt + PERSONALIZATION_PERIODIC_SYNC_INTERVAL_MS;
          this.schedulePersonalizationPeriodicRun(PERSONALIZATION_PERIODIC_SYNC_INTERVAL_MS);
        }
      }
      return outcome;
    }
    if (providerIdentity !== this.resolveDomainProviderIdentity('personalization')) {
      return outcome;
    }
    this.personalizationCompletionResult = undefined;
    this.personalizationConsecutiveFailureCount += 1;
    this.personalizationAutomaticNotBefore = this.clock.now() + this.resolvePersonalizationRetryDelayMs();
    // A pre-existing short local-change debounce must not win over this retry.
    const pendingDuringBackup = mode === 'backup' &&
      (this.personalizationTimerId >= 0 || this.pendingPersonalizationAutomaticRun);
    this.cancelPersonalizationTimer();
    if ((automatic || pendingDuringBackup) && this.manualPersonalizationCoverageCount <= 0 &&
      this.isPersonalizationAutomaticSyncActive()) {
      this.schedulePersonalizationIfActive('retry', this.resolvePersonalizationRetryDelayMs());
    }
    if (automatic) {
      hilog.warn(
        DOMAIN,
        TAG,
        'personalization sync failed reason=%{public}s error=%{public}s',
        reason,
        outcome.message
      );
    }
    return outcome;
    } finally {
      AiraSyncJankProbe.endStage(diagnosticStage);
    }
  }

  private async executeHistoryDomain(
    automatic: boolean,
    reason: SyncExperienceHistoryAutomaticReason
  ): Promise<HistorySyncRunResult> {
    const diagnosticStage = AiraSyncJankProbe.beginStage('history_domain_scope');
    try {
    const startRevision = this.historyChangeRevision;
    const providerIdentity = this.resolveHistoryProviderIdentity();
    const domainStartedAt = Date.now();
    AiraSyncJankProbe.markExtra('history_domain_start', `automatic=${automatic ? 1 : 0} reason=${reason}`);
    const result = await this.historySyncService.runNow();
    AiraSyncJankProbe.endExtra(
      'history_domain',
      domainStartedAt,
      `ok=${result.ok ? 1 : 0} applied=${result.appliedChangeCount} uploaded=${result.uploadedMutationCount} reason=${reason}`
    );
    if (result.ok) {
      const idleCheck = reason === 'periodic' && this.historyCompletionProviderIdentity === providerIdentity &&
        this.historyCompletionCoveredRevision === startRevision &&
        result.appliedChangeCount === 0 && result.uploadedMutationCount === 0;
      this.historyConsecutiveFailureCount = 0;
      this.historyCompletionSequence += 1;
      this.historyCompletionCoveredRevision = startRevision;
      this.historyCompletionProviderIdentity = providerIdentity;
      this.historyCompletionResult = result;
      this.historyCompletionAt = this.clock.now();
      if (automatic && providerIdentity === this.resolveHistoryProviderIdentity() &&
        this.manualHistoryCoverageCount <= 0 && this.isHistoryAutomaticSyncActive()) {
        // A visit can arrive while the previous worker owns the serial queue. A
        // timer that already fired must not start a second burst immediately.
        // Keep the revision uncovered and let subsequent edits join this batch.
        this.pendingHistoryAutomaticRun = false;
        if (this.historyChangeRevision !== startRevision) {
          this.scheduleHistoryIfActive('local_change', HISTORY_LOCAL_CHANGE_DEBOUNCE_MS);
          this.scheduleHistoryPeriodicRun(HISTORY_PERIODIC_INTERVAL_MS);
        } else {
          this.cancelHistoryTimer();
          this.historyAutomaticNotBefore = this.historyCompletionAt + HISTORY_PERIODIC_INTERVAL_MS;
          this.scheduleHistoryPeriodicRun(idleCheck ? HISTORY_PERIODIC_IDLE_INTERVAL_MS : HISTORY_PERIODIC_INTERVAL_MS);
        }
      }
      this.stopNetworkRecoveryIfInactive();
      return result;
    }
    if (providerIdentity !== this.resolveHistoryProviderIdentity()) {
      return result;
    }
    this.historyCompletionResult = undefined;
    this.historyConsecutiveFailureCount = providerIdentity === this.historyFailureProviderIdentity
      ? this.historyConsecutiveFailureCount + 1 : 1;
    this.historyFailureProviderIdentity = providerIdentity;
    // Keep the retry deadline when membership/foreground notifications replace the timer.
    // Clearing it lets frequent state refreshes turn every validation failure into a 5 s loop.
    this.historyAutomaticNotBefore = this.clock.now() + this.resolveHistoryRetryDelayMs();
    if (automatic) {
      if (this.manualHistoryCoverageCount <= 0) {
        this.scheduleHistoryIfActive('retry', this.resolveHistoryRetryDelayMs());
      }
      hilog.warn(
        DOMAIN,
        TAG,
        'history sync failed reason=%{public}s error=%{public}s',
        reason,
        result.message
      );
    }
    this.stopNetworkRecoveryIfInactive();
    return result;
    } finally {
      AiraSyncJankProbe.endStage(diagnosticStage);
    }
  }

  private resolveDomainProviderIdentity(domain: 'bookmark' | 'personalization'): string {
    const remoteKind = this.syncConfigStore.getSettings().remoteKind;
    if (remoteKind === 'none') {
      return '';
    }
    return this.syncConfigStore.getProviderRuntimeIdentity(remoteKind, domain);
  }

  private resolveHistoryProviderIdentity(): string {
    const identity = this.historySyncService.resolveCurrentIdentity();
    if (identity === undefined) {
      return '';
    }
    return identity.provider + '\n' + identity.accountUid + '\n' + identity.clientId;
  }

  private requestAutomaticRun(
    runBookmarks: boolean,
    runPersonalization: boolean,
    bookmarkReason: SyncExperienceBookmarkAutomaticReason,
    personalizationReason: SyncExperiencePersonalizationAutomaticReason,
    runHistory: boolean = false,
    historyReason: SyncExperienceHistoryAutomaticReason = 'local_change'
  ): void {
    if (runBookmarks) {
      this.pendingBookmarkAutomaticRun = true;
      this.pendingBookmarkReason = bookmarkReason;
    }
    if (runPersonalization) {
      this.pendingPersonalizationAutomaticRun = true;
      this.pendingPersonalizationReason = personalizationReason;
    }
    if (runHistory) {
      this.pendingHistoryAutomaticRun = true;
      this.pendingHistoryReason = historyReason;
    }
    this.schedulePendingAutomaticDrain();
  }

  private yieldStaleAutomaticRemainder(
    request: SyncExperienceRuntimeRequest,
    runBookmarks: boolean,
    runPersonalization: boolean,
    runHistory: boolean,
    bookmarkReason: SyncExperienceBookmarkAutomaticReason,
    personalizationReason: SyncExperiencePersonalizationAutomaticReason,
    historyReason: SyncExperienceHistoryAutomaticReason
  ): boolean {
    if (request.kind !== 'automatic' || request.automaticGeneration === this.automaticGeneration) {
      return false;
    }
    if (runBookmarks && !this.pendingBookmarkAutomaticRun) {
      this.pendingBookmarkAutomaticRun = true;
      this.pendingBookmarkReason = bookmarkReason;
    }
    if (runPersonalization && !this.pendingPersonalizationAutomaticRun) {
      this.pendingPersonalizationAutomaticRun = true;
      this.pendingPersonalizationReason = personalizationReason;
    }
    if (runHistory && !this.pendingHistoryAutomaticRun) {
      this.pendingHistoryAutomaticRun = true;
      this.pendingHistoryReason = historyReason;
    }
    this.schedulePendingAutomaticDrain();
    return true;
  }

  private invalidateQueuedAutomaticDrain(): void {
    this.automaticGeneration += 1;
    this.automaticDrainQueued = false;
    this.cancelAutomaticDrainTimer();
  }

  private schedulePendingAutomaticDrain(): void {
    if (this.automaticDrainQueued || (!this.pendingBookmarkAutomaticRun &&
      !this.pendingPersonalizationAutomaticRun && !this.pendingHistoryAutomaticRun)) {
      return;
    }
    // Automatic sync runs an RDB- and marshaling-heavy burst that, measured on device, lands
    // about 22 s / 30 s / 31 s after content is ready. When that overlaps the user actively
    // scrolling a heavy page the two compete for the ArkTS main thread. Hold the burst back while
    // the user is browsing and retry shortly; the pending flags above keep the work queued, so
    // nothing is dropped. The cap guarantees it still runs during a long continuous scroll.
    if (this.shouldDeferAutomaticDrainForBrowsing()) {
      if (this.automaticBrowsingDeferSinceMs <= 0) {
        this.automaticBrowsingDeferSinceMs = this.clock.now();
      }
      if (this.clock.now() - this.automaticBrowsingDeferSinceMs < SYNC_BROWSING_DEFER_CAP_MS) {
        this.automaticDrainQueued = true;
        this.automaticDrainTimerId = this.clock.setTimeout((): void => {
          this.automaticDrainTimerId = -1;
          this.automaticDrainQueued = false;
          this.schedulePendingAutomaticDrain();
        }, SYNC_BROWSING_DEFER_RETRY_MS);
        return;
      }
    }
    this.automaticBrowsingDeferSinceMs = 0;
    this.automaticDrainQueued = true;
    this.automaticDrainTimerId = this.clock.setTimeout((): void => {
      this.automaticDrainTimerId = -1;
      void this.enqueueExecution({
        kind: 'automatic',
        automaticGeneration: this.automaticGeneration,
        mode: 'sync',
        runBookmarks: false,
        runPersonalization: false,
        runHistory: false,
        bookmarkExecutionScope: 'enabled-domain',
        bookmarkReason: this.pendingBookmarkReason,
        personalizationReason: this.pendingPersonalizationReason,
        historyReason: this.pendingHistoryReason,
        bookmarkCompletionSequenceAtEnqueue: this.bookmarkCompletionSequence,
        personalizationCompletionSequenceAtEnqueue: this.personalizationCompletionSequence,
        historyCompletionSequenceAtEnqueue: this.historyCompletionSequence
      }).catch((error: Error): void => {
        hilog.warn(DOMAIN, TAG, 'automatic sync queue failed: %{public}s', JSON.stringify(error));
      });
    }, AUTOMATIC_DRAIN_YIELD_MS);
  }

  private shouldDeferAutomaticDrainForBrowsing(): boolean {
    try {
      return sharedBrowsingActivitySignal.isBrowsingRecently(this.clock.now());
    } catch (_error) {
      return false;
    }
  }

  private cancelAutomaticDrainTimer(): void {
    if (this.automaticDrainTimerId < 0) {
      return;
    }
    this.clock.clearTimeout(this.automaticDrainTimerId);
    this.automaticDrainTimerId = -1;
  }

  private scheduleHuaweiSpaceTransportWarmup(): void {
    if (this.huaweiTransportWarmupScheduled || this.huaweiTransportWarmupTimerId >= 0) {
      return;
    }
    this.huaweiTransportWarmupTimerId = this.clock.setTimeout((): void => {
      this.huaweiTransportWarmupTimerId = -1;
      this.huaweiTransportWarmupScheduled = true;
      AiraSyncJankProbe.mark('warmup_timer_fire');
      void this.syncService.warmupHuaweiSpaceTransport();
    }, HUAWEI_SPACE_TRANSPORT_WARMUP_DELAY_MS);
  }

  private cancelHuaweiSpaceTransportWarmupTimer(): void {
    if (this.huaweiTransportWarmupTimerId < 0) {
      return;
    }
    this.clock.clearTimeout(this.huaweiTransportWarmupTimerId);
    this.huaweiTransportWarmupTimerId = -1;
  }

  private async runPendingBookmarksOnForegroundAsync(): Promise<void> {
    try {
      await this.syncService.initializeAiraSyncSettings();
    } catch (error) {
      hilog.warn(DOMAIN, TAG, 'bookmark foreground recovery failed: %{public}s', this.stringifyError(error as Error));
      return;
    }
    const interruptedBookmark = await this.scheduleInterruptedSync();
    this.startNetworkRecovery();
    if (!this.isBookmarkAutomaticSyncActive()) {
      this.cancelBookmarkTimer();
      return;
    }
    if (interruptedBookmark) {
      this.bookmarkHasPendingChanges = true;
      this.scheduleBookmarkAutomaticRun('retry', INTERRUPTED_SYNC_DELAY_MS);
      return;
    }
    if (!await this.hasBookmarkPendingChanges()) {
      return;
    }
    this.bookmarkHasPendingChanges = true;
    this.scheduleBookmarkForegroundRun();
  }

  // One lightweight scan per startup. Domains still reopen their own record
  // on every run, including manual runs and providers enabled later.
  private async scheduleInterruptedSync(): Promise<boolean> {
    if (this.recoveryScanStarted || !this.appForeground || this.isRunning() ||
      this.syncService.getAiraSyncSettings().remoteKind === 'none' ||
      this.experienceStateStore.getState().suspended) {
      return false;
    }
    this.recoveryScanStarted = true;
    const generation = this.automaticGeneration;
    try {
      const scopes = await sharedSyncRecoveryJournal.pendingScopes();
      if (scopes.size > 0) {
        const settings = this.syncService.getAiraSyncSettings();
        await this.experienceStateStore.initialize(
          settings.bookmarkSyncEnabled, settings.personalizationSyncEnabled, settings.remoteKind !== 'none'
        );
      }
      if (!this.appForeground || generation !== this.automaticGeneration || this.isRunning() ||
        this.experienceStateStore.getState().suspended) {
        this.recoveryScanStarted = false;
        return false;
      }
      const plan = sharedSyncRecoveryJournal.plan(this.syncService.getAiraSyncSettings(), scopes);
      // If repositories are still loading, markRepositoriesReady will schedule
      // the foreground run. History keeps its cold-start quiet window.
      if (plan.personalization && this.personalizationRepositoriesReady) {
        this.schedulePersonalizationIfActive('retry', INTERRUPTED_SYNC_DELAY_MS);
      }
      if (plan.history) {
        this.scheduleHistoryIfActive('foreground', INTERRUPTED_SYNC_DELAY_MS);
      }
      return plan.bookmark;
    } catch (_error) {
      this.recoveryScanStarted = false;
      hilog.warn(DOMAIN, TAG, 'Unable to load pending sync recovery scopes');
      return false;
    }
  }

  private scheduleBookmarkLocalChangeRun(): void {
    this.scheduleBookmarkAutomaticRun('local_change', BOOKMARK_AUTO_SYNC_DELAY_MS);
  }

  private scheduleBookmarkRetryRun(): void {
    this.scheduleBookmarkAutomaticRun('retry', this.resolveBookmarkDelayedRunDelayMs());
  }

  private scheduleBookmarkForegroundRun(): void {
    this.scheduleBookmarkAutomaticRun('foreground', BOOKMARK_AUTO_SYNC_FOREGROUND_DELAY_MS);
  }

  private scheduleBookmarkAutomaticRun(
    reason: SyncExperienceBookmarkAutomaticReason,
    delayMs: number
  ): void {
    if (this.manualBookmarkCoverageCount > 0 && reason !== 'local_change') {
      return;
    }
    const effectiveDelay = Math.max(delayMs, this.remainingBookmarkDelay(reason === 'local_change'));
    this.cancelBookmarkTimer();
    this.bookmarkTimerId = this.clock.setTimeout(() => {
      this.bookmarkTimerId = -1;
      this.requestAutomaticRun(true, false, reason, 'local_change');
    }, effectiveDelay);
  }

  private async hasBookmarkPendingChanges(): Promise<boolean> {
    if (this.bookmarkHasPendingChanges) {
      return true;
    }
    return (this.syncService.getAiraSyncSettings().pendingBookmarkSyncAt ?? 0) > 0;
  }

  private isBookmarkAutomaticSyncActive(): boolean {
    if (!this.isAutomaticBookmarkGateOpen()) {
      return false;
    }
    const settings = this.syncService.getAiraSyncSettings();
    if (settings.remoteKind === 'huawei_space' &&
      resolveAiraSyncDomainRuntimeState(settings, 'huawei_space', 'bookmark').blocked) {
      return false;
    }
    return this.appForeground && settings.bookmarkSyncEnabled === true &&
      this.countEnabledProviders(settings) > 0;
  }

  private isAutomaticBookmarkGateOpen(): boolean {
    try {
      return this.bookmarkAutomaticAllowPredicate();
    } catch (_error) {
      return false;
    }
  }

  private countEnabledProviders(settings: AiraSyncSettings): number {
    let count = 0;
    if (isAiraSyncProviderEnabled(settings, 'aira_cloud') && settings.huaweiCloud.uid.trim().length > 0) {
      count += 1;
    }
    if (isAiraSyncProviderEnabled(settings, 'webdav') && settings.webdav.endpoint.trim().length > 0) {
      count += 1;
    }
    if (isAiraSyncProviderEnabled(settings, 'huawei_space') && settings.huaweiSpace.uid.trim().length > 0) {
      count += 1;
    }
    const selfHosted = settings.selfHosted;
    if (isAiraSyncProviderEnabled(settings, 'self_hosted') && selfHosted !== undefined &&
      selfHosted.instanceId.trim().length > 0 && selfHosted.deviceToken.trim().length > 0) {
      count += 1;
    }
    return count;
  }

  private resolveBookmarkDelayedRunDelayMs(): number {
    if (this.isHuaweiBookmarkInitializationPending()) {
      const retryIndex = Math.min(
        Math.max(0, this.bookmarkConsecutiveFailureCount - 1),
        HUAWEI_BOOKMARK_INITIALIZATION_RETRY_DELAYS_MS.length - 1
      );
      return HUAWEI_BOOKMARK_INITIALIZATION_RETRY_DELAYS_MS[retryIndex];
    }
    if (this.bookmarkConsecutiveFailureCount <= 0) {
      return BOOKMARK_AUTO_SYNC_DELAY_MS;
    }
    const exponent = Math.min(6, this.bookmarkConsecutiveFailureCount);
    return Math.min(
      BOOKMARK_RETRY_MAX_DELAY_MS,
      BOOKMARK_AUTO_SYNC_DELAY_MS * Math.pow(2, exponent)
    );
  }

  private getActiveProviderKind(): AiraSyncRemoteKind {
    return this.syncService.getAiraSyncSettings().remoteKind;
  }

  private scheduleBookmarkPeriodicRun(delayMs: number): void {
    this.cancelBookmarkPeriodicSync();
    this.bookmarkPeriodicTimerId = this.clock.setTimeout(() => {
      this.bookmarkPeriodicTimerId = -1;
      this.runBookmarkPeriodicSyncNow();
    }, delayMs);
  }

  private runBookmarkPeriodicSyncNow(): void {
    if (!this.isBookmarkAutomaticSyncActive()) {
      this.cancelBookmarkPeriodicSync();
      return;
    }
    const waitMs = this.remainingBookmarkDelay();
    if (waitMs > 0) {
      this.scheduleBookmarkPeriodicRun(waitMs);
      return;
    }
    // With no local change there is nothing of ours to push, but the run must still happen: the
    // periodic pass is what discovers REMOTE changes. Lengthen the interval instead of skipping,
    // so an idle browser stops paying for a full remote read/compare every 3 minutes. A local
    // change keeps the short cadence via schedulePendingBookmarkSync.
    const hasLocalChanges = this.bookmarkHasPendingChanges;
    this.requestAutomaticRun(true, false, 'periodic', 'periodic', false, 'periodic');
    if (!hasLocalChanges) {
      this.scheduleBookmarkPeriodicRun(BOOKMARK_PERIODIC_IDLE_INTERVAL_MS);
      return;
    }
    const nextDelay = this.getActiveProviderKind() === 'webdav'
      ? BOOKMARK_WEBDAV_PERIODIC_SYNC_INTERVAL_MS
      : BOOKMARK_PERIODIC_SYNC_INTERVAL_MS;
    this.scheduleBookmarkPeriodicRun(nextDelay);
  }

  private cancelBookmarkTimer(): void {
    if (this.bookmarkTimerId < 0) {
      return;
    }
    this.clock.clearTimeout(this.bookmarkTimerId);
    this.bookmarkTimerId = -1;
  }

  private cancelBookmarkPeriodicSync(): void {
    if (this.bookmarkPeriodicTimerId < 0) {
      return;
    }
    this.clock.clearTimeout(this.bookmarkPeriodicTimerId);
    this.bookmarkPeriodicTimerId = -1;
  }

  private notifyPersonalizationForeground(): void {
    this.startNetworkRecovery();
    if (this.personalizationRepositoriesReady) {
      this.schedulePersonalizationIfActive(
        'foreground',
        PERSONALIZATION_FOREGROUND_RECOVERY_DELAY_MS
      );
    }
  }

  private startNetworkRecovery(): void {
    if (this.networkRecoveryStarted ||
      (!this.personalizationRepositoriesReady && !this.hasPendingBookmarkSync() &&
        !this.isHistoryAutomaticSyncActive())) {
      return;
    }
    this.networkRecoveryStarted = true;
    this.networkAvailabilityService.start((snapshot: WebNetworkAvailabilitySnapshot): void => {
      if (!snapshot.reliable || !snapshot.available) {
        return;
      }
      AiraSyncJankProbe.markExtra(
        'network_recovery',
        `available=${snapshot.available ? 1 : 0} reliable=${snapshot.reliable ? 1 : 0}`
      );
      this.scheduleBookmarkNetworkRecovery();
      if (this.personalizationRepositoriesReady) {
        this.schedulePersonalizationIfActive('network_recovery', PERSONALIZATION_NETWORK_RECOVERY_DELAY_MS);
      }
      this.scheduleHistoryIfActive('network_recovery', HISTORY_NETWORK_RECOVERY_DELAY_MS);
    });
  }

  private scheduleBookmarkNetworkRecovery(): void {
    if (!this.isBookmarkAutomaticSyncActive()) {
      return;
    }
    void this.hasBookmarkPendingChanges().then((pending: boolean): void => {
      if (!pending || !this.isBookmarkAutomaticSyncActive()) {
        return;
      }
      this.bookmarkHasPendingChanges = true;
      this.scheduleBookmarkAutomaticRun('network_recovery', BOOKMARK_NETWORK_RECOVERY_DELAY_MS);
    });
  }

  private hasPendingBookmarkSync(): boolean {
    return (this.syncService.getAiraSyncSettings().pendingBookmarkSyncAt ?? 0) > 0;
  }

  private hasPendingHuaweiBookmarkSync(): boolean {
    const settings = this.syncService.getAiraSyncSettings();
    return settings.remoteKind === 'huawei_space' && (settings.pendingBookmarkSyncAt ?? 0) > 0;
  }

  private isHuaweiBookmarkInitializationPending(): boolean {
    const settings = this.syncService.getAiraSyncSettings();
    if (settings.remoteKind !== 'huawei_space' || settings.bookmarkSyncEnabled !== true ||
      (settings.pendingBookmarkSyncAt ?? 0) <= 0) {
      return false;
    }
    return resolveAiraSyncDomainRuntimeState(settings, 'huawei_space', 'bookmark').lastSuccessAt <= 0;
  }

  private stopNetworkRecoveryIfInactive(): void {
    if (!this.networkRecoveryStarted) {
      return;
    }
    const personalizationActive = this.personalizationRepositoriesReady &&
      this.isPersonalizationAutomaticSyncActive();
    const bookmarkRecoveryActive = this.hasPendingBookmarkSync() &&
      this.isBookmarkAutomaticSyncActive();
    if (personalizationActive || bookmarkRecoveryActive || this.isHistoryAutomaticSyncActive()) {
      return;
    }
    this.networkAvailabilityService.stop();
    this.networkRecoveryStarted = false;
  }

  private handlePreferenceChange(origin: BrowserPreferencesChangeOrigin): void {
    const nextFingerprint = this.personalizationSyncService.buildCorePreferencesFingerprint();
    if (nextFingerprint === this.corePreferencesFingerprint) {
      return;
    }
    this.corePreferencesFingerprint = nextFingerprint;
    if (origin === 'local') {
      this.notifyPersonalizationLocalSettingsChanged();
    }
  }

  private schedulePersonalizationIfActive(
    reason: SyncExperiencePersonalizationAutomaticReason,
    delayMs: number
  ): void {
    if (!this.isPersonalizationAutomaticSyncActive()) {
      return;
    }
    if (this.manualPersonalizationCoverageCount > 0 &&
      reason !== 'local_change' && reason !== 'home_shortcuts') {
      return;
    }
    const waitMs = this.remainingPersonalizationDelay(reason === 'local_change' || reason === 'home_shortcuts');
    const scheduledAt = this.resolvePersonalizationDeadline(reason, Math.max(delayMs, waitMs));
    this.schedulePersonalizationAt(reason, scheduledAt);
  }

  private schedulePersonalizationPeriodicSync(): void {
    if (!this.personalizationRepositoriesReady || !this.isPersonalizationAutomaticSyncActive()) {
      this.cancelPersonalizationPeriodicSync();
      return;
    }
    if (this.personalizationPeriodicTimerId >= 0) {
      return;
    }
    this.schedulePersonalizationPeriodicRun(Math.max(
      PERSONALIZATION_PERIODIC_SYNC_STARTUP_DELAY_MS,
      this.remainingPersonalizationDelay()
    ));
  }

  private schedulePersonalizationPeriodicRun(delayMs: number): void {
    this.cancelPersonalizationPeriodicSync();
    this.personalizationPeriodicTimerId = this.clock.setTimeout(() => {
      this.personalizationPeriodicTimerId = -1;
      this.runPersonalizationPeriodicSyncNow();
    }, delayMs);
  }

  private runPersonalizationPeriodicSyncNow(): void {
    if (!this.personalizationRepositoriesReady || !this.isPersonalizationAutomaticSyncActive()) {
      this.cancelPersonalizationPeriodicSync();
      return;
    }
    const waitMs = this.remainingPersonalizationDelay();
    if (waitMs > 0) {
      this.schedulePersonalizationPeriodicRun(waitMs);
      return;
    }
    this.requestAutomaticRun(false, true, 'periodic', 'periodic', false, 'periodic');
    this.schedulePersonalizationPeriodicRun(PERSONALIZATION_PERIODIC_SYNC_INTERVAL_MS);
  }

  private resolvePersonalizationRetryDelayMs(): number {
    const exponent = Math.min(6, Math.max(0, this.personalizationConsecutiveFailureCount - 1));
    return Math.min(
      PERSONALIZATION_RETRY_MAX_DELAY_MS,
      PERSONALIZATION_RETRY_START_DELAY_MS * Math.pow(2, exponent)
    );
  }

  private resolvePersonalizationDeadline(
    reason: SyncExperiencePersonalizationAutomaticReason,
    delayMs: number
  ): number {
    const now = this.clock.now();
    const remainingGap = this.isPersonalizationLocalContentReason(reason)
      ? 0
      : Math.max(0, PERSONALIZATION_MIN_SYNC_GAP_MS - (now - this.personalizationLastAttemptAt));
    return now + Math.max(delayMs, remainingGap);
  }

  private schedulePersonalizationAt(
    reason: SyncExperiencePersonalizationAutomaticReason,
    scheduledAt: number
  ): void {
    if (this.personalizationTimerId >= 0) {
      const sameReason = reason === this.personalizationScheduledReason;
      if (!sameReason && this.personalizationScheduledAt <= scheduledAt) {
        return;
      }
    }
    this.cancelPersonalizationTimer();
    this.personalizationScheduledAt = scheduledAt;
    this.personalizationScheduledReason = reason;
    this.personalizationTimerId = this.clock.setTimeout(() => {
      this.personalizationTimerId = -1;
      this.personalizationScheduledAt = 0;
      this.personalizationScheduledReason = 'local_change';
      this.requestAutomaticRun(false, true, 'delayed', reason);
    }, Math.max(0, scheduledAt - this.clock.now()));
  }

  private isPersonalizationLocalContentReason(
    reason: SyncExperiencePersonalizationAutomaticReason
  ): boolean {
    return reason === 'local_change' || reason === 'home_shortcuts' || reason === 'network_recovery' ||
      reason === 'retry';
  }

  private isPersonalizationAutomaticSyncActive(): boolean {
    const settings = this.syncConfigStore.getSettings();
    return this.appForeground && settings.personalizationSyncEnabled === true && settings.remoteKind !== 'none';
  }

  private cancelPersonalizationTimer(): void {
    if (this.personalizationTimerId < 0) {
      return;
    }
    this.clock.clearTimeout(this.personalizationTimerId);
    this.personalizationTimerId = -1;
    this.personalizationScheduledAt = 0;
    this.personalizationScheduledReason = 'local_change';
  }

  private cancelPersonalizationPeriodicSync(): void {
    if (this.personalizationPeriodicTimerId < 0) {
      return;
    }
    this.clock.clearTimeout(this.personalizationPeriodicTimerId);
    this.personalizationPeriodicTimerId = -1;
  }

  private scheduleHistoryIfActive(reason: SyncExperienceHistoryAutomaticReason, delayMs: number): void {
    if (!this.isHistoryAutomaticSyncActive()) {
      return;
    }
    if (this.manualHistoryCoverageCount > 0 && reason !== 'local_change') {
      return;
    }
    const quietDelay = resolveHistoryStartupQuietDelayMs(
      reason,
      delayMs,
      this.historyStartupQuietUntil,
      this.clock.now()
    );
    const effectiveDelay = Math.max(quietDelay, this.remainingHistoryDelay(reason === 'local_change'));
    this.cancelHistoryTimer();
    this.historyTimerId = this.clock.setTimeout(() => {
      this.historyTimerId = -1;
      this.requestAutomaticRun(false, false, 'delayed', 'local_change', true, reason);
    }, effectiveDelay);
  }

  private scheduleHistoryPeriodicSync(): void {
    if (!this.isHistoryAutomaticSyncActive()) {
      this.cancelHistoryPeriodicSync();
      return;
    }
    if (this.historyPeriodicTimerId >= 0) {
      return;
    }
    this.scheduleHistoryPeriodicRun(Math.max(
      HISTORY_PERIODIC_STARTUP_DELAY_MS,
      this.remainingHistoryDelay()
    ));
  }

  private scheduleHistoryPeriodicRun(delayMs: number): void {
    this.cancelHistoryPeriodicSync();
    this.historyPeriodicTimerId = this.clock.setTimeout(() => {
      this.historyPeriodicTimerId = -1;
      if (!this.isHistoryAutomaticSyncActive()) {
        return;
      }
      const waitMs = this.remainingHistoryDelay();
      if (waitMs > 0) {
        this.scheduleHistoryPeriodicRun(waitMs);
        return;
      }
      // Same reasoning as bookmarks: the periodic pass is also what discovers REMOTE history
      // changes, so it must keep running, but a browser with no local history change should not
      // pay for a full remote exchange every 3 minutes.
      const changedSinceLastRun = this.historyChangeRevision !== this.historyCompletionCoveredRevision;
      this.requestAutomaticRun(false, false, 'periodic', 'periodic', true, 'periodic');
      this.scheduleHistoryPeriodicRun(
        changedSinceLastRun ? HISTORY_PERIODIC_INTERVAL_MS : HISTORY_PERIODIC_IDLE_INTERVAL_MS
      );
    }, delayMs);
  }

  private resolveHistoryRetryDelayMs(): number {
    const exponent = Math.min(6, Math.max(0, this.historyConsecutiveFailureCount - 1));
    return Math.min(HISTORY_RETRY_MAX_DELAY_MS, HISTORY_RETRY_START_DELAY_MS * Math.pow(2, exponent));
  }

  private isHistoryDomainEnabled(): boolean {
    const experienceState = this.experienceStateStore.getState();
    const provider = resolveHistorySyncProviderKind(this.syncConfigStore.getSettings().remoteKind);
    if (experienceState.historySelected !== true || provider === undefined ||
      (provider === 'aira_cloud' && this.membershipFeature.getState().plan !== 'pro')) {
      return false;
    }
    const identity = this.historySyncService.resolveCurrentIdentity();
    return identity !== undefined && identity.accountUid === experienceState.historyAccountUid;
  }

  private isHistoryAutomaticSyncActive(): boolean {
    return this.appForeground && !this.experienceStateStore.getState().suspended &&
      this.isHistoryDomainEnabled();
  }

  private cancelHistoryTimer(): void {
    if (this.historyTimerId < 0) {
      return;
    }
    this.clock.clearTimeout(this.historyTimerId);
    this.historyTimerId = -1;
  }

  private cancelHistoryPeriodicSync(): void {
    if (this.historyPeriodicTimerId < 0) {
      return;
    }
    this.clock.clearTimeout(this.historyPeriodicTimerId);
    this.historyPeriodicTimerId = -1;
  }

  // Local edits bypass healthy freshness intervals, never a failure deadline.
  // An old account's failure must not slow down the newly selected provider.
  private remainingBookmarkDelay(failuresOnly: boolean = false): number {
    if (this.bookmarkConsecutiveFailureCount > 0 &&
      this.bookmarkFailureProviderIdentity !== this.resolveDomainProviderIdentity('bookmark')) {
      this.bookmarkConsecutiveFailureCount = 0;
      this.bookmarkAutomaticNotBefore = 0;
    }
    return failuresOnly && this.bookmarkConsecutiveFailureCount === 0
      ? 0 : Math.max(0, this.bookmarkAutomaticNotBefore - this.clock.now());
  }

  private remainingPersonalizationDelay(failuresOnly: boolean = false): number {
    if ((this.personalizationConsecutiveFailureCount > 0 || this.personalizationLastAttemptAt > 0) &&
      this.personalizationAttemptProviderIdentity !== this.resolveDomainProviderIdentity('personalization')) {
      this.personalizationConsecutiveFailureCount = 0;
      this.personalizationAutomaticNotBefore = 0;
      this.personalizationLastAttemptAt = 0;
    }
    return failuresOnly && this.personalizationConsecutiveFailureCount === 0
      ? 0 : Math.max(0, this.personalizationAutomaticNotBefore - this.clock.now());
  }

  private remainingHistoryDelay(failuresOnly: boolean = false): number {
    if (this.historyConsecutiveFailureCount > 0 &&
      this.historyFailureProviderIdentity !== this.resolveHistoryProviderIdentity()) {
      this.historyConsecutiveFailureCount = 0;
      this.historyAutomaticNotBefore = 0;
    }
    return failuresOnly && this.historyConsecutiveFailureCount === 0
      ? 0 : Math.max(0, this.historyAutomaticNotBefore - this.clock.now());
  }

  private stringifyError(error: Error): string {
    return error.message !== undefined && error.message.length > 0 ? error.message : JSON.stringify(error);
  }
}
