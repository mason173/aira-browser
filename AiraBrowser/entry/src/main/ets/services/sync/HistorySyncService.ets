import { hilog } from '@kit.PerformanceAnalysisKit';
import {
  HISTORY_SYNC_BOOTSTRAP_PAGE_SIZE,
  HISTORY_SYNC_EXCHANGE_BATCH_SIZE,
  HistorySyncBootstrapResponse,
  HistorySyncExchangeResponse,
  HistorySyncLocalState,
  HistorySyncMutation,
  HistorySyncProviderKind,
  HistorySyncRunResult,
  normalizeHistorySyncMutationForTransport
} from '../../common/models/HistorySyncModels';
import {
  AiraSyncRemoteKind,
  AiraSyncSettings,
  resolveAiraHuaweiAccountIdentity
} from '../../common/models/AiraSyncModels';
import { BrowserDatabase } from '../../data/database/BrowserDatabase';
import { AiraSyncConfigStore } from './AiraSyncConfigStore';
import { sharedSyncRecoveryJournal, SyncRecoveryTask } from './SyncRecoveryJournal';
import {
  AiraCloudHistoryRemoteStore,
  createAiraCloudHistoryRemoteStore,
  HistorySyncRemoteError
} from './AiraCloudHistoryRemoteStore';
import {
  HuaweiSpaceHistorySyncIdentity,
  HuaweiSpaceHistorySyncRunner
} from './HuaweiSpaceHistorySyncRunner';
import { AIRA_DISTRIBUTION_CAPABILITY_OWNER } from '../../common/config/AiraDistributionCapabilityOwner';
import { AIRA_PERSONAL_SERVER_INSTANCE_SERVICE } from './AiraPersonalServerInstanceService';
import { AiraSyncJankProbe } from '../../common/debug/AiraSyncJankProbe';

const DOMAIN: number = 0x0000;
const TAG: string = 'HistorySyncService';
// Space hosted batches across the service's rate-limit window, including consecutive runs.
const HOSTED_HISTORY_REQUEST_INTERVAL_MS: number = 750;
const HOSTED_HISTORY_RATE_LIMIT_WINDOW_MS: number = 60000;
const HOSTED_HISTORY_MAX_INLINE_WAIT_MS: number = 120000;
const HOSTED_HISTORY_MAX_RATE_LIMIT_RETRIES: number = 2;
const HISTORY_ENROLLMENT_BATCH_SIZE: number = 500;
// Absolute ceiling on exchange rounds (200 mutations per round), a guard against a malformed
// provider that never signals completion.
const HISTORY_SYNC_MAX_NETWORK_ROUNDS: number = 200;
// Consecutive rounds that apply and upload nothing before the run is treated as stuck. This is the
// bound that actually matters: forward progress may legitimately take many rounds, while a truly
// stuck run stops here instead of spinning to the absolute ceiling.
const HISTORY_SYNC_MAX_STAGNANT_ROUNDS: number = 12;

export interface HistorySyncIdentity {
  accountUid: string;
  clientId: string;
  deviceName: string;
  provider: HistorySyncProviderKind;
}

export type HistorySyncRemoteStoreFactory = (uid: string) => AiraCloudHistoryRemoteStore;
export type HistorySyncProjectionRefreshHandler = () => Promise<void>;
export type HistorySyncProviderResolver = () => HistorySyncProviderKind | undefined;
export type HistorySyncProviderRunMode = 'ordinary' | 'source_transition' | 'target_transition';

export function resolveHistorySyncProviderKind(
  remoteKind: AiraSyncRemoteKind
): HistorySyncProviderKind | undefined {
  if (remoteKind === 'aira_cloud' && AIRA_DISTRIBUTION_CAPABILITY_OWNER.isAvailable('aira_cloud')) {
    return remoteKind;
  }
  if (remoteKind === 'huawei_space' && AIRA_DISTRIBUTION_CAPABILITY_OWNER.isAvailable('huawei_space')) {
    return remoteKind;
  }
  if (remoteKind === 'self_hosted') {
    return remoteKind;
  }
  return undefined;
}

export class HistorySyncService {
  private database: BrowserDatabase;
  private syncConfigStore: AiraSyncConfigStore;
  private remoteStoreFactory: HistorySyncRemoteStoreFactory;
  private huaweiSpaceRunner: HuaweiSpaceHistorySyncRunner;
  private providerResolver: HistorySyncProviderResolver;
  private projectionRefreshHandler?: HistorySyncProjectionRefreshHandler;
  private runPromise?: Promise<HistorySyncRunResult>;
  private runIdentityKey: string = '';
  private runAccountUid: string = '';
  private identityGeneration: number = 0;
  private hostedHistoryRequestNotBefore: number = 0;
  private interruptHostedHistoryWait?: () => void;

  constructor(
    database: BrowserDatabase,
    syncConfigStore: AiraSyncConfigStore,
    remoteStoreFactory?: HistorySyncRemoteStoreFactory,
    projectionRefreshHandler?: HistorySyncProjectionRefreshHandler,
    huaweiSpaceRunner?: HuaweiSpaceHistorySyncRunner,
    providerResolver?: HistorySyncProviderResolver
  ) {
    this.database = database;
    this.syncConfigStore = syncConfigStore;
    this.remoteStoreFactory = remoteStoreFactory ?? createAiraCloudHistoryRemoteStore;
    this.projectionRefreshHandler = projectionRefreshHandler;
    this.huaweiSpaceRunner = huaweiSpaceRunner ?? new HuaweiSpaceHistorySyncRunner(database);
    this.providerResolver = providerResolver ?? ((): HistorySyncProviderKind | undefined => {
      return resolveHistorySyncProviderKind(this.syncConfigStore.getSettings().remoteKind);
    });
  }

  runNow(): Promise<HistorySyncRunResult> {
    return this.resolveAndRun()
      .catch((error: Error): HistorySyncRunResult => {
        return this.buildFailureResult(error);
      });
  }

  runForProvider(
    provider: HistorySyncProviderKind,
    runMode: HistorySyncProviderRunMode = 'ordinary'
  ): Promise<HistorySyncRunResult> {
    return this.resolveAndRun(provider, runMode)
      .catch((error: Error): HistorySyncRunResult => this.buildFailureResult(error));
  }

  resolveCurrentIdentity(): HistorySyncIdentity | undefined {
    const settings = this.syncConfigStore.getSettings();
    return this.resolveIdentity(settings, this.providerResolver());
  }

  async cancelForIdentityChange(nextAccountUid: string): Promise<void> {
    const activeRun = this.runPromise;
    if (activeRun === undefined) {
      return;
    }
    const cancelActiveRun = this.runAccountUid !== nextAccountUid.trim();
    if (cancelActiveRun) {
      this.identityGeneration += 1;
      this.interruptHostedHistoryWait?.();
    }
    await activeRun;
  }

  async detachRemoteProjectionsExcept(accountUid: string): Promise<void> {
    const detachedCount = await this.database.detachHistorySyncRemoteProjectionsExcept(accountUid);
    await this.refreshProjectionIfNeeded(detachedCount);
  }

  private async resolveAndRun(
    providerOverride?: HistorySyncProviderKind,
    runMode: HistorySyncProviderRunMode = 'ordinary'
  ): Promise<HistorySyncRunResult> {
    const settings = await this.syncConfigStore.initialize();
    const identity = this.resolveIdentity(settings, providerOverride ?? this.providerResolver());
    if (identity === undefined) {
      if (settings.remoteKind === 'webdav' && providerOverride === undefined) {
        throw new Error('当前 WebDAV 同步方式不支持历史记录同步。');
      }
      throw new Error('请先登录华为账号再同步历史记录。');
    }
    const identityKey = this.buildIdentityKey(identity, runMode);
    if (this.runPromise !== undefined) {
      if (this.runIdentityKey === identityKey) {
        return this.runPromise;
      }
      await this.runPromise;
      return this.resolveAndRun(providerOverride, runMode);
    }
    const generation = this.identityGeneration;
    const run = this.runTracked(settings, identity, generation, runMode)
      .catch((error: Error): HistorySyncRunResult => {
        return this.buildFailureResult(error);
      })
      .finally(() => {
        if (this.runPromise === run) {
          this.runPromise = undefined;
          this.runIdentityKey = '';
          this.runAccountUid = '';
        }
      });
    this.runIdentityKey = identityKey;
    this.runAccountUid = identity.accountUid;
    this.runPromise = run;
    return run;
  }

  // Store a single in-flight marker. HTTP page positions and their acknowledgements
  // already commit with the history rows, so the journal must not duplicate them.
  private async runTracked(
    settings: AiraSyncSettings,
    identity: HistorySyncIdentity,
    generation: number,
    runMode: HistorySyncProviderRunMode
  ): Promise<HistorySyncRunResult> {
    const task = await sharedSyncRecoveryJournal.open(settings, identity.provider, 'history');
    this.assertRunIdentity(identity, generation);
    const result = await this.runInternal(identity, generation, runMode, task);
    this.assertRunIdentity(identity, generation);
    if (result.ok) {
      await task.complete();
    }
    return result;
  }

  private async runInternal(
    identity: HistorySyncIdentity,
    generation: number,
    runMode: HistorySyncProviderRunMode,
    task: SyncRecoveryTask
  ): Promise<HistorySyncRunResult> {
    const startedAt = Date.now();
    AiraSyncJankProbe.markExtra('history_run_start', `provider=${identity.provider} mode=${runMode}`);
    if (identity.provider === 'huawei_space' &&
      !AIRA_DISTRIBUTION_CAPABILITY_OWNER.isAvailable('huawei_space')) {
      throw new Error(AIRA_DISTRIBUTION_CAPABILITY_OWNER.resolveUnavailableReason('huawei_space'));
    }
    if (identity.provider === 'huawei_space') {
      this.assertRunIdentity(identity, generation);
      const huaweiIdentity: HuaweiSpaceHistorySyncIdentity = {
        accountUid: identity.accountUid,
        clientId: identity.clientId,
        deviceName: identity.deviceName
      };
      const result = await this.huaweiSpaceRunner.run(huaweiIdentity, runMode === 'ordinary', task);
      this.assertRunIdentity(identity, generation);
      await this.refreshProjectionIfNeeded(result.appliedChangeCount);
      AiraSyncJankProbe.endExtra(
        'history_run',
        startedAt,
        `provider=huawei_space applied=${result.appliedChangeCount} uploaded=${result.uploadedMutationCount}`
      );
      return result;
    }
    const cloudResult = await this.runAiraCloud(identity, generation, runMode);
    AiraSyncJankProbe.endExtra(
      'history_run',
      startedAt,
      `provider=${identity.provider} applied=${cloudResult.appliedChangeCount} uploaded=${cloudResult.uploadedMutationCount}`
    );
    return cloudResult;
  }

  private async runAiraCloud(
    identity: HistorySyncIdentity,
    generation: number,
    runMode: HistorySyncProviderRunMode
  ): Promise<HistorySyncRunResult> {
    if (identity.provider === 'aira_cloud' && !AIRA_DISTRIBUTION_CAPABILITY_OWNER.isAvailable('aira_cloud')) {
      throw new Error(AIRA_DISTRIBUTION_CAPABILITY_OWNER.resolveUnavailableReason('aira_cloud'));
    }
    const targetTransition = runMode === 'target_transition';
    const retainAcknowledgedOutbox = runMode === 'source_transition';
    this.assertRunIdentity(identity, generation);
    await this.database.initialize();
    this.assertRunIdentity(identity, generation);
    const remoteStore = identity.provider === 'self_hosted'
      ? AIRA_PERSONAL_SERVER_INSTANCE_SERVICE.createHistoryStore(this.syncConfigStore.getSettings())
      : this.remoteStoreFactory(identity.accountUid);
    let state = await this.database.getHistorySyncLocalState(identity.accountUid, identity.clientId);
    const hostedEnrollment = targetTransition && identity.provider === 'aira_cloud';
    const enrollmentStartedAt = Date.now();
    let providerEnrollmentUpdatedAfter = state.initialized && state.bootstrapHead <= 0 ? state.updatedAt : 0;
    if (hostedEnrollment && state.initialized && state.bootstrapHead <= 0) {
      // A page cursor can survive a failed switch while older local visits still await upload.
      providerEnrollmentUpdatedAfter = await this.database.readAiraHistoryEnrollmentBoundary(
        identity.accountUid, identity.clientId
      );
    }
    let appliedChangeCount = await this.database.pruneHistorySyncProjection(identity.accountUid);
    let uploadedMutationCount = 0;
    this.assertRunIdentity(identity, generation);
    if (!state.initialized || state.bootstrapHead > 0) {
      const bootstrapped = await this.runBootstrap(remoteStore, identity, state, generation);
      appliedChangeCount += bootstrapped;
      state = await this.database.getHistorySyncLocalState(identity.accountUid, identity.clientId);
    }
    if (targetTransition) {
      await this.database.prepareAiraHistorySyncProviderEnrollment(
        identity.accountUid,
        identity.clientId,
        providerEnrollmentUpdatedAfter
      );
    }

    let resetAttempted = false;
    const acknowledgedMutationIds: Set<string> = new Set<string>();
    // The round bound is progress-based, not a fixed count. A large Provider switch legitimately
    // needs many exchange rounds (200 mutations each), so a fixed cap fails a switch that is still
    // making forward progress. Instead, keep going while each round moves the applied/uploaded
    // counters and give up only after this many consecutive rounds that move nothing — which is the
    // real "stuck" condition and, unlike a fixed cap, ends in seconds rather than minutes.
    let stagnantRounds = 0;
    let previousProgressSize = -1;
    for (let round = 0; round < HISTORY_SYNC_MAX_NETWORK_ROUNDS; round += 1) {
      // `state.cursor` is the durable remote cursor left by the previous round, so it advances even
      // when a pulled change is a no-op for the local projection (applied stays flat). Counting it
      // keeps a long-but-progressing feed alive instead of misreading it as a stall.
      const progressSize = appliedChangeCount + uploadedMutationCount + state.cursor;
      if (progressSize <= previousProgressSize) {
        stagnantRounds += 1;
        if (stagnantRounds >= HISTORY_SYNC_MAX_STAGNANT_ROUNDS) {
          break;
        }
      } else {
        stagnantRounds = 0;
      }
      previousProgressSize = progressSize;
      this.assertRunIdentity(identity, generation);
      const pendingBeforeEnrollment = await this.listAiraCloudMutationsForRun(
        identity.accountUid,
        acknowledgedMutationIds
      );
      if (pendingBeforeEnrollment.length <= 0) {
        this.assertRunIdentity(identity, generation);
        await this.database.prepareHistorySyncEnrollment(
          identity.accountUid,
          identity.clientId,
          identity.deviceName,
          HISTORY_ENROLLMENT_BATCH_SIZE
        );
      }
      const mutations = await this.listAiraCloudMutationsForRun(
        identity.accountUid,
        acknowledgedMutationIds
      );
      state = await this.database.getHistorySyncLocalState(identity.accountUid, identity.clientId);
      try {
        this.assertRunIdentity(identity, generation);
        const response = await this.runHistoryRequest<HistorySyncExchangeResponse>(identity, generation, () =>
          remoteStore.exchange({
            clientId: identity.clientId,
            cursor: state.cursor,
            mutations: mutations,
            pullLimit: HISTORY_SYNC_EXCHANGE_BATCH_SIZE
          })
        );
        this.assertRunIdentity(identity, generation);
        const roundApplied = await this.database.applyHistorySyncExchange(
          identity.accountUid,
          identity.clientId,
          response,
          !retainAcknowledgedOutbox
        );
        appliedChangeCount += roundApplied;
        if (retainAcknowledgedOutbox) {
          response.acknowledgements.forEach((acknowledgement): void => {
            acknowledgedMutationIds.add(acknowledgement.mutationId);
          });
        }
        this.assertRunIdentity(identity, generation);
        const roundPruned = await this.database.pruneHistorySyncProjection(identity.accountUid);
        appliedChangeCount += roundPruned;
        uploadedMutationCount += response.acknowledgements.length;
        if (response.hasMore) {
          continue;
        }
        const remaining = await this.listAiraCloudMutationsForRun(identity.accountUid, acknowledgedMutationIds);
        if (remaining.length > 0) {
          continue;
        }
        const enrolled = await this.database.prepareHistorySyncEnrollment(
          identity.accountUid,
          identity.clientId,
          identity.deviceName,
          HISTORY_ENROLLMENT_BATCH_SIZE
        );
        if (enrolled > 0) {
          continue;
        }
        this.assertRunIdentity(identity, generation);
        if (hostedEnrollment) {
          await this.database.confirmAiraHistoryEnrollment(identity.accountUid, identity.clientId, enrollmentStartedAt);
        }
        await this.refreshProjectionIfNeeded(appliedChangeCount);
        return {
          ok: true,
          appliedChangeCount: appliedChangeCount,
          uploadedMutationCount: uploadedMutationCount,
          message: appliedChangeCount > 0 || uploadedMutationCount > 0
            ? '历史记录已完成增量同步。'
            : '历史记录已经是最新。'
        };
      } catch (error) {
        const normalizedError = error instanceof Error ? error : new Error(JSON.stringify(error));
        if (resetAttempted || !this.requiresBootstrap(normalizedError)) {
          throw normalizedError;
        }
        resetAttempted = true;
        const current = await this.database.getHistorySyncLocalState(identity.accountUid, identity.clientId);
        const bootstrapped = await this.runBootstrap(remoteStore, identity, current, generation, true);
        appliedChangeCount += bootstrapped;
      }
    }
    throw new Error('历史记录增量过多，本轮未能在安全上限内完成，请稍后继续同步。');
  }

  /**
   * Selects the next outbox batch and caps it to what the remote accepts.
   *
   * The outbox is shared with Huawei Space, which has no field limits, so the payload is normalized
   * here rather than at write time: a record that reached the queue with an over-long title still
   * syncs, with the title capped. The exchange is rejected as a whole and the queue drains oldest
   * first, so a record the remote would refuse does not merely fail once — it fails every later run
   * too. A record whose identity cannot survive normalization is dropped from the queue for that
   * reason; leaving it would stop all History sync indefinitely.
   */
  private async listAiraCloudMutationsForRun(
    accountUid: string,
    acknowledgedMutationIds: Set<string>
  ): Promise<HistorySyncMutation[]> {
    const candidates = await this.database.listHistorySyncOutbox(
      accountUid,
      acknowledgedMutationIds.size + HISTORY_SYNC_EXCHANGE_BATCH_SIZE
    );
    const batch = candidates.filter((mutation: HistorySyncMutation): boolean => {
      return !acknowledgedMutationIds.has(mutation.mutationId);
    }).slice(0, HISTORY_SYNC_EXCHANGE_BATCH_SIZE);
    const submittable: HistorySyncMutation[] = [];
    const refusedMutationIds: string[] = [];
    batch.forEach((mutation: HistorySyncMutation): void => {
      const normalized = normalizeHistorySyncMutationForTransport(mutation);
      if (normalized === undefined) {
        refusedMutationIds.push(mutation.mutationId);
        return;
      }
      submittable.push(normalized);
    });
    if (refusedMutationIds.length > 0) {
      await this.database.deleteHistorySyncOutboxMutations(accountUid, refusedMutationIds);
      hilog.warn(
        DOMAIN,
        TAG,
        'dropped %{public}d history mutations the remote transport cannot accept',
        refusedMutationIds.length
      );
    }
    return submittable;
  }

  private async runHistoryRequest<T>(
    identity: HistorySyncIdentity,
    generation: number,
    send: () => Promise<T>
  ): Promise<T> {
    if (identity.provider !== 'aira_cloud') {
      return send();
    }
    for (let attempt = 0; ; attempt += 1) {
      const delayMs = this.hostedHistoryRequestNotBefore - Date.now();
      if (delayMs > HOSTED_HISTORY_MAX_INLINE_WAIT_MS) {
        throw new Error('Aira 云历史记录同步请求过于频繁，请稍后再试。');
      }
      if (delayMs > 0) {
        await new Promise<void>((resolve: () => void): void => {
          const timer = setTimeout(resolve, delayMs);
          this.interruptHostedHistoryWait = (): void => {
            clearTimeout(timer);
            resolve();
          };
        });
        this.interruptHostedHistoryWait = undefined;
      }
      this.assertRunIdentity(identity, generation);
      this.hostedHistoryRequestNotBefore = Date.now() + HOSTED_HISTORY_REQUEST_INTERVAL_MS;
      try {
        return await send();
      } catch (error) {
        if (!(error instanceof HistorySyncRemoteError) || (error.status !== 429 && error.code !== 'rate_limited')) {
          throw error as Error;
        }
        const cooldown = error.retryAfterMs > 0
          ? error.retryAfterMs : HOSTED_HISTORY_RATE_LIMIT_WINDOW_MS * (attempt + 1);
        this.hostedHistoryRequestNotBefore = Math.max(this.hostedHistoryRequestNotBefore, Date.now() + cooldown);
        if (attempt >= HOSTED_HISTORY_MAX_RATE_LIMIT_RETRIES || cooldown > HOSTED_HISTORY_MAX_INLINE_WAIT_MS) {
          throw error as HistorySyncRemoteError;
        }
        hilog.warn(DOMAIN, TAG, 'hosted history rate limited, retrying batch after %{public}d ms', cooldown);
      }
    }
  }

  private async runBootstrap(
    remoteStore: AiraCloudHistoryRemoteStore,
    identity: HistorySyncIdentity,
    initialState: HistorySyncLocalState,
    generation: number,
    forceRestart: boolean = false
  ): Promise<number> {
    let state = initialState;
    let applied = 0;
    let firstPage = forceRestart || (state.bootstrapHead <= 0 && state.bootstrapAfterVisitId.length <= 0);
    let restarted = forceRestart;
    for (let page = 0; page < HISTORY_SYNC_MAX_NETWORK_ROUNDS; page += 1) {
      this.assertRunIdentity(identity, generation);
      let response: HistorySyncBootstrapResponse;
      try {
        response = await this.runHistoryRequest<HistorySyncBootstrapResponse>(identity, generation, () =>
          remoteStore.bootstrap({
            clientId: identity.clientId,
            bootstrapHead: !firstPage && state.bootstrapHead > 0 ? state.bootstrapHead : undefined,
            afterUpdatedSeq: !firstPage && state.bootstrapAfterUpdatedSeq > 0 ? state.bootstrapAfterUpdatedSeq : undefined,
            afterVisitId: !firstPage && state.bootstrapAfterVisitId.length > 0 ? state.bootstrapAfterVisitId : undefined,
            pageLimit: HISTORY_SYNC_BOOTSTRAP_PAGE_SIZE
          })
        );
      } catch (error) {
        // A restored server can explicitly reject an old page position. Keep the
        // durable cursor, projection and outbox until a fresh first page commits.
        if (firstPage || restarted || state.bootstrapHead <= 0 ||
          !(error instanceof HistorySyncRemoteError) || error.code !== 'invalid_bootstrap_head' ||
          error.status === 401 || error.status === 403 || error.status === 429) {
          throw error as Error;
        }
        restarted = true;
        firstPage = true;
        continue;
      }
      this.assertRunIdentity(identity, generation);
      applied += await this.database.applyHistorySyncBootstrap(
        identity.accountUid,
        identity.clientId,
        response,
        firstPage
      );
      this.assertRunIdentity(identity, generation);
      applied += await this.database.pruneHistorySyncProjection(identity.accountUid);
      firstPage = false;
      if (!response.hasMore) {
        return applied;
      }
      state = await this.database.getHistorySyncLocalState(identity.accountUid, identity.clientId);
    }
    throw new Error('历史记录初始化页数超过安全上限，请稍后继续。');
  }

  private resolveIdentity(
    settings: AiraSyncSettings,
    provider: HistorySyncProviderKind | undefined
  ): HistorySyncIdentity | undefined {
    const account = resolveAiraHuaweiAccountIdentity(settings.huaweiCloud, settings.huaweiSpace);
    let accountUid = account.uid.trim();
    if (provider === 'self_hosted') {
      try {
        accountUid = AIRA_PERSONAL_SERVER_INSTANCE_SERVICE.requireConfigured(settings).instanceId.trim();
      } catch (_error) {
        return undefined;
      }
    }
    const clientId = settings.sourceId.trim();
    if (provider === undefined || accountUid.length <= 0 || clientId.length <= 0) {
      return undefined;
    }
    return {
      accountUid: accountUid,
      clientId: clientId,
      deviceName: 'Aira HarmonyOS',
      provider
    };
  }

  private buildIdentityKey(identity: HistorySyncIdentity, runMode: HistorySyncProviderRunMode): string {
    return identity.accountUid + '\n' + identity.clientId + '\n' + identity.provider + '\n' + runMode;
  }

  private assertRunIdentity(identity: HistorySyncIdentity, generation: number): void {
    const current = this.resolveIdentity(this.syncConfigStore.getSettings(), identity.provider);
    if (generation !== this.identityGeneration || current === undefined ||
      current.accountUid !== identity.accountUid || current.clientId !== identity.clientId) {
      throw new Error('账号已切换，本轮历史记录同步已停止。');
    }
  }

  private requiresBootstrap(error: Error): boolean {
    return error instanceof HistorySyncRemoteError &&
      (error.code === 'history_cursor_expired' || error.code === 'history_cursor_ahead');
  }

  private async refreshProjectionIfNeeded(appliedChangeCount: number): Promise<void> {
    if (appliedChangeCount <= 0 || this.projectionRefreshHandler === undefined) {
      return;
    }
    const refreshSpan = AiraSyncJankProbe.beginStage('history_ui_refresh');
    try {
      await this.projectionRefreshHandler();
    } finally {
      AiraSyncJankProbe.endStage(refreshSpan);
    }
  }

  private stringifyError(error: Error): string {
    return error.message !== undefined && error.message.length > 0 ? error.message : JSON.stringify(error);
  }

  private buildFailureResult(error: Error): HistorySyncRunResult {
    const message = this.stringifyError(error);
    hilog.warn(DOMAIN, TAG, 'history sync failed error=%{public}s', message);
    return {
      ok: false,
      appliedChangeCount: 0,
      uploadedMutationCount: 0,
      message: message
    };
  }
}
