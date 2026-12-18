import { common } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { relationalStore } from '@kit.ArkData';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { AppRuntimeContext } from '../../app/runtime/AppRuntimeContext';
import {
  AiraBookmarkHistoryDescriptor,
  AiraSyncRemoteHead,
  AiraSyncRemoteState,
  AiraSyncRemoteStore,
  AiraSyncSnapshot,
  AiraSyncWriteStateParams,
  AiraSyncWriteStateResult
} from '../../common/models/AiraSyncModels';
import { AIRA_HUAWEI_SPACE_BOOKMARK_DATABASE_NAME } from '../../services/sync/AiraSyncConfigStore';
import {
  HUAWEI_SPACE_PERMISSION_DENIED_MESSAGE,
  HUAWEI_SPACE_UNAVAILABLE_MESSAGE,
  HuaweiBookmarkFailureMessage
} from '../../services/sync/HuaweiCloudSyncErrorMessageService';
import { AiraBookmarkMergeService } from '../../services/sync/AiraBookmarkMergeService';
import { AiraBookmarkSnapshotValidationService } from '../../services/sync/AiraBookmarkSnapshotValidationService';
import { AiraBookmarkTombstoneLifecycleService } from '../../services/sync/AiraBookmarkTombstoneLifecycleService';
import {
  HuaweiSpaceBookmarkChunkGeneration,
  HuaweiSpaceBookmarkChunkHeadReadResult,
  HuaweiSpaceBookmarkHeadSummary,
  HuaweiSpaceBookmarkChunkRepository
} from './HuaweiSpaceBookmarkChunkRepository';
import { AiraSyncJankProbe } from '../../common/debug/AiraSyncJankProbe';
import { AiraHuaweiSpaceBookmarkComputeExecutor } from '../../services/sync/AiraHuaweiSpaceBookmarkComputeExecutor';
import { HuaweiSpaceCloudSyncCoordinator } from './HuaweiSpaceCloudSyncCoordinator';
import { HuaweiSpaceRdbStoreOwner } from './HuaweiSpaceRdbStoreOwner';

const HUAWEI_SPACE_LOG_DOMAIN: number = 0x0000;
const HUAWEI_SPACE_LOG_TAG: string = 'AiraHuaweiSpace';
const HUAWEI_SPACE_CLOUD_SYNC_TIMEOUT_MS: number = 300000;

interface HuaweiSpaceBookmarkAggregate {
  snapshot: AiraSyncSnapshot | null;
  commitId: string | null;
  history: AiraBookmarkHistoryDescriptor | null;
  headCommitIds: string[];
  updatedAt: number;
}

interface HuaweiSpaceBookmarkWriteParents {
  commitId: string | null;
  headCommitIds: string[];
}

// A platform UNKNOWN_ERROR (progress code 1) has been observed on a Block push whose records all
// transferred (up=10/10 down=10/10) and which then succeeded on the next run with a byte-identical
// payload (requestBytes=104228, chunks=95 both times). So it is a transient platform hiccup, not a
// data problem. Content-addressed Blocks and the replaceable Head slot make re-running the push
// idempotent, so a bounded retry here turns that hiccup into a success instead of a user-facing
// "部分内容需要处理" that asks the user to retry by hand.
const HUAWEI_SPACE_TRANSIENT_SYNC_ATTEMPTS: number = 2;
const HUAWEI_SPACE_TRANSIENT_SYNC_RETRY_DELAY_MS: number = 400;

type HuaweiBookmarkWriteStep = 'PREPARE' | 'READ-HEAD' | 'SAVE-BLOCKS' | 'BLOCKS' | 'CHECK-BLOCKS' |
  'SAVE-HEAD' | 'HEAD' | 'CHECK-HEAD' | 'CHECK-SNAPSHOT';

export class HuaweiSpaceBookmarkSyncError extends Error {
  readonly retryable: boolean;
  readonly progressCode?: number;
  readonly code?: number;
  writeStep?: HuaweiBookmarkWriteStep;

  constructor(message: string, retryable: boolean, progressCode?: number, nativeCode?: number) {
    super(message);
    this.retryable = retryable;
    this.progressCode = progressCode;
    this.code = nativeCode;
  }
}

export function isRetryableHuaweiSpaceBookmarkSyncError(error: Error): boolean {
  return error instanceof HuaweiSpaceBookmarkSyncError && error.retryable;
}

export class AiraHuaweiSpaceRemoteStore implements AiraSyncRemoteStore {
  private uid: string;
  private databaseName: string;
  private context?: common.ApplicationContext | common.UIAbilityContext;
  private store?: relationalStore.RdbStore;
  private storePromise?: Promise<relationalStore.RdbStore>;
  private mergeService: AiraBookmarkMergeService = new AiraBookmarkMergeService();
  private historyService: AiraBookmarkTombstoneLifecycleService =
    new AiraBookmarkTombstoneLifecycleService();
  private snapshotValidationService: AiraBookmarkSnapshotValidationService =
    new AiraBookmarkSnapshotValidationService();
  private chunkRepository: HuaweiSpaceBookmarkChunkRepository;
  private lastHeadParents?: HuaweiSpaceBookmarkWriteParents;
  private gcTimer: number = -1;

  constructor(
    uid: string,
    databaseName: string = AIRA_HUAWEI_SPACE_BOOKMARK_DATABASE_NAME,
    context?: common.ApplicationContext | common.UIAbilityContext
  ) {
    this.uid = uid.trim();
    this.databaseName = this.normalizeDatabaseName(databaseName);
    this.context = context;
    this.chunkRepository = new HuaweiSpaceBookmarkChunkRepository(
      this.uid,
      this.snapshotValidationService
    );
    this.chunkRepository.setProjectionOffload(new AiraHuaweiSpaceBookmarkComputeExecutor());
  }

  async readState(): Promise<AiraSyncRemoteState> {
    // A full read supersedes the summary used for the baseline fast path. Compare the
    // merged parent with fresh Heads if a device published between the two reads.
    this.lastHeadParents = undefined;
    this.assertConfigured();
    const store = await this.getStore();
    const aggregate = await this.readAggregateAfterCloudFirst(store);
    return {
      snapshot: aggregate.snapshot,
      commitId: aggregate.commitId,
      history: aggregate.history
    };
  }

  async readHead(): Promise<AiraSyncRemoteHead> {
    this.lastHeadParents = undefined;
    try {
      this.assertConfigured();
      const store = await this.getStore();
      await this.runManualCloudSync(
        store,
        relationalStore.SyncMode.SYNC_MODE_CLOUD_FIRST,
        this.chunkRepository.getHeadCloudTableNames()
      );
      const readResult = await this.chunkRepository.readHeadSummaries(store);
      if (readResult.heads.length <= 0 && readResult.hasAnyRows) {
        throw new HuaweiSpaceBookmarkSyncError(HuaweiBookmarkFailureMessage.Pending, true);
      }
      const commitIds = readResult.heads.map((row: HuaweiSpaceBookmarkHeadSummary): string => {
        return row.commitId;
      }).sort();
      const singleHead = readResult.heads.length === 1 ? readResult.heads[0] : undefined;
      const parents: HuaweiSpaceBookmarkWriteParents = {
        commitId: commitIds.length > 0 ? this.buildAggregateCommitId(commitIds) : null,
        headCommitIds: commitIds
      };
      this.lastHeadParents = parents;
      return {
        commitId: parents.commitId,
        updatedAt: readResult.heads.reduce((latest: number, row: HuaweiSpaceBookmarkHeadSummary): number => {
          return Math.max(latest, row.updatedAt);
        }, 0),
        bookmarkFolders: singleHead?.bookmarkFolders ?? 0,
        bookmarkItems: singleHead?.bookmarkItems ?? 0,
        hasBookmarkSummary: singleHead !== undefined
      };
    } catch (error) {
      const message = this.stringifyError(error as Error);
      hilog.error(
        HUAWEI_SPACE_LOG_DOMAIN,
        HUAWEI_SPACE_LOG_TAG,
        'Huawei Space G8 head read failed uid=%{public}s reason=%{public}s',
        this.maskUid(this.uid),
        message
      );
      throw error instanceof HuaweiSpaceBookmarkSyncError ? error : new Error(message);
    }
  }

  async confirmPendingWrites(): Promise<void> {
    this.assertConfigured();
    const store = await this.getStore();
    // Same push of pending Blocks then Heads as writeState, so it carries the same transient-error
    // exposure and gets the same bounded retry.
    await this.runManualCloudSyncWithTransientRetry(
      store,
      relationalStore.SyncMode.SYNC_MODE_TIME_FIRST,
      this.chunkRepository.getBlockCloudTableNames(),
      true
    );
    await this.runManualCloudSyncWithTransientRetry(
      store,
      relationalStore.SyncMode.SYNC_MODE_TIME_FIRST,
      this.chunkRepository.getHeadCloudTableNames(),
      true
    );
  }

  async writeState(params: AiraSyncWriteStateParams): Promise<AiraSyncWriteStateResult> {
    let step: HuaweiBookmarkWriteStep = 'PREPARE';
    try {
      this.assertConfigured();
      // Only the envelope is needed for the read-only Head probe. The
      // projection validates the entire transferred tree before any Block write.
      const snapshot = this.snapshotValidationService.validateStructure(params.snapshot, '华为云空间');
      const history = this.historyService.validateHistory(
        params.history,
        '华为云空间书签墓碑历史纪元'
      );
      this.historyService.assertSnapshotWithinHistory(snapshot, history, '华为云空间');
      const store = await this.getStore();
      step = 'READ-HEAD';
      const current = await this.readWriteParentsAfterHeadsCloudFirst(store);
      AiraSyncJankProbe.markExtra('bookmark_write_parents', 'heads-only=1');
      if (current.commitId === null &&
        this.buildFallbackParentCommitIds(params.parentCommitId).length <= 0 &&
        this.isEmptyInitialSnapshot(snapshot)) {
        hilog.warn(
          HUAWEI_SPACE_LOG_DOMAIN,
          HUAWEI_SPACE_LOG_TAG,
          'Huawei Space G8 blocked empty root uid=%{public}s reason=remote-not-materialized',
          this.maskUid(this.uid)
        );
        throw new HuaweiSpaceBookmarkSyncError(HuaweiBookmarkFailureMessage.Pending, true);
      }
      if (params.overwriteExisting !== true &&
        params.parentCommitId !== undefined && current.commitId !== null &&
        params.parentCommitId !== current.commitId) {
        throw new HuaweiSpaceBookmarkSyncError(HuaweiBookmarkFailureMessage.Changed, false);
      }
      const commitId = this.createCommitId(snapshot.meta.deviceId, snapshot.meta.generatedAt);
      if (commitId.length <= 0) {
        throw new Error('华为云空间书签同步无法生成提交标识。');
      }
      const generatedAt = params.createdAt ?? snapshot.meta.generatedAt;
      const updatedAt = Date.now();
      const parentCommitIds = current.headCommitIds.length > 0
        ? current.headCommitIds
        : this.buildFallbackParentCommitIds(params.parentCommitId);
      step = 'SAVE-BLOCKS';
      const writeResult = await this.chunkRepository.writeSnapshotBlocks(store, {
        commitId,
        parentCommitIds,
        snapshot,
        history: history,
        deviceId: params.deviceId,
        generatedAt,
        updatedAt
      });
      step = 'BLOCKS';
      await this.runManualCloudSyncWithTransientRetry(
        store,
        relationalStore.SyncMode.SYNC_MODE_TIME_FIRST,
        this.chunkRepository.getBlockCloudTableNames(),
        true
      );
      step = 'CHECK-BLOCKS';
      if (!await this.chunkRepository.confirmPublicationBlocks(store, writeResult.publication)) {
        throw new HuaweiSpaceBookmarkSyncError(HuaweiBookmarkFailureMessage.Pending, true);
      }
      step = 'SAVE-HEAD';
      await this.chunkRepository.publishHead(store, writeResult.publication);
      step = 'HEAD';
      await this.runManualCloudSyncWithTransientRetry(
        store,
        relationalStore.SyncMode.SYNC_MODE_TIME_FIRST,
        this.chunkRepository.getHeadCloudTableNames(),
        true
      );
      step = 'CHECK-HEAD';
      if (!await this.chunkRepository.hasPublishedHead(store, writeResult.publication)) {
        throw new HuaweiSpaceBookmarkSyncError(HuaweiBookmarkFailureMessage.Pending, true);
      }
      step = 'CHECK-SNAPSHOT';
      if (!await this.chunkRepository.hasCompleteManifest(store, commitId)) {
        throw new HuaweiSpaceBookmarkSyncError(HuaweiBookmarkFailureMessage.Pending, true);
      }
      void this.runPhysicalGcSafely(store);
      return {
        commitId,
        writtenAt: generatedAt
      };
    } catch (error) {
      const fallback = step === 'PREPARE' || step === 'SAVE-BLOCKS'
        ? HuaweiBookmarkFailureMessage.Prepare : HuaweiBookmarkFailureMessage.Native;
      const failure = error instanceof HuaweiSpaceBookmarkSyncError ? error :
        this.buildCloudCapabilityError(error as Object, fallback);
      failure.writeStep = step;
      throw failure;
    }
  }

  async warmupTransport(): Promise<void> {
    this.assertConfigured();
    await this.getStore();
  }

  async checkCapability(): Promise<void> {
    this.assertConfigured();
    const store = await this.getStore();
    await this.runManualCloudSync(
      store,
      relationalStore.SyncMode.SYNC_MODE_CLOUD_FIRST,
      this.chunkRepository.getCloudTableNames()
    );
  }

  private buildAggregate(readResult: HuaweiSpaceBookmarkChunkHeadReadResult): HuaweiSpaceBookmarkAggregate {
    const heads = readResult.heads;
    if (heads.length <= 0) {
      if (readResult.hasAnyRows) {
        throw new HuaweiSpaceBookmarkSyncError(HuaweiBookmarkFailureMessage.Pending, true);
      }
      return {
        snapshot: null,
        commitId: null,
        history: null,
        headCommitIds: [],
        updatedAt: 0
      };
    }
    let snapshot = heads[0].snapshot;
    let history = heads[0].history;
    for (let index = 1; index < heads.length; index += 1) {
      const nextHistory = this.historyService.selectNewerHistory(history, heads[index].history);
      const localProjection = this.historyService.projectSnapshot(snapshot, nextHistory).snapshot;
      const remoteProjection = this.historyService.projectSnapshot(heads[index].snapshot, nextHistory).snapshot;
      snapshot = this.mergeService.merge(
        null,
        localProjection,
        remoteProjection,
        snapshot.meta.deviceId
      ).snapshot;
      history = nextHistory;
    }
    const headCommitIds = heads.map((row: HuaweiSpaceBookmarkChunkGeneration): string => row.commitId).sort();
    return {
      snapshot,
      commitId: this.buildAggregateCommitId(headCommitIds),
      history,
      headCommitIds,
      updatedAt: heads.reduce((latest: number, row: HuaweiSpaceBookmarkChunkGeneration): number => {
        return Math.max(latest, row.updatedAt);
      }, 0)
    };
  }

  private async readWriteParentsAfterHeadsCloudFirst(
    store: relationalStore.RdbStore
  ): Promise<HuaweiSpaceBookmarkWriteParents> {
    if (this.lastHeadParents !== undefined && this.lastHeadParents.commitId !== null) {
      const cached = this.lastHeadParents;
      this.lastHeadParents = undefined;
      AiraSyncJankProbe.markExtra('bookmark_write_parents', 'heads-only=1 reused=1');
      return cached;
    }
    await this.runManualCloudSync(
      store,
      relationalStore.SyncMode.SYNC_MODE_CLOUD_FIRST,
      this.chunkRepository.getHeadCloudTableNames()
    );
    const readResult = await this.chunkRepository.readHeadSummaries(store);
    if (readResult.hasAnyRows && readResult.heads.length === 0) {
      throw new HuaweiSpaceBookmarkSyncError(HuaweiBookmarkFailureMessage.Pending, true);
    }
    const commitIds = readResult.heads.map((row: HuaweiSpaceBookmarkHeadSummary): string => {
      return row.commitId;
    }).sort();
    return {
      commitId: commitIds.length > 0 ? this.buildAggregateCommitId(commitIds) : null,
      headCommitIds: commitIds
    };
  }

  private async readAggregateAfterCloudFirst(
    store: relationalStore.RdbStore
  ): Promise<HuaweiSpaceBookmarkAggregate> {
    await this.runManualCloudSync(
      store,
      relationalStore.SyncMode.SYNC_MODE_CLOUD_FIRST,
      this.chunkRepository.getHeadCloudTableNames()
    );
    let readResult = await this.chunkRepository.readMaterializedHeads(store);
    if (readResult.needsBlockSync) {
      await this.runManualCloudSync(
        store,
        relationalStore.SyncMode.SYNC_MODE_CLOUD_FIRST,
        this.chunkRepository.getBlockCloudTableNames()
      );
      readResult = await this.chunkRepository.readMaterializedHeads(store);
    }
    return this.buildAggregate(readResult);
  }

  private buildAggregateCommitId(headCommitIds: string[]): string {
    if (headCommitIds.length <= 0) {
      return '';
    }
    if (headCommitIds.length === 1) {
      return headCommitIds[0];
    }
    return `heads:${headCommitIds.join(',')}`;
  }

  private async getStore(): Promise<relationalStore.RdbStore> {
    if (this.store !== undefined) {
      return this.store;
    }
    if (this.storePromise === undefined) {
      this.storePromise = HuaweiSpaceRdbStoreOwner.getStore(this.resolveContext(), this.databaseName)
        .then((store: relationalStore.RdbStore): relationalStore.RdbStore => {
          this.store = store;
          return store;
        })
        .catch((error: Error) => {
          this.storePromise = undefined;
          throw this.buildCloudCapabilityError(error);
        });
    }
    return this.storePromise;
  }

  private resolveContext(): common.ApplicationContext | common.UIAbilityContext {
    if (this.context !== undefined) {
      return this.context;
    }
    if (AppRuntimeContext.hasUIAbilityContext()) {
      return AppRuntimeContext.getUIAbilityContext();
    }
    return AppRuntimeContext.getApplicationContext();
  }

  /**
   * Runs a cloud push and retries it once when the platform reports its transient UNKNOWN_ERROR.
   *
   * Only that specific, observed-transient error is retried; anything else propagates on the first
   * attempt. The caller's post-push verification (confirmPublicationBlocks / hasPublishedHead) still
   * runs after this returns, so a retry cannot let an unverified write through.
   */
  private async runManualCloudSyncWithTransientRetry(
    store: relationalStore.RdbStore,
    syncMode: relationalStore.SyncMode,
    tableNames: string[],
    requireFreshTask: boolean
  ): Promise<void> {
    for (let attempt = 1; attempt <= HUAWEI_SPACE_TRANSIENT_SYNC_ATTEMPTS; attempt += 1) {
      try {
        await this.runManualCloudSync(store, syncMode, tableNames, requireFreshTask);
        if (attempt > 1) {
          hilog.info(
            HUAWEI_SPACE_LOG_DOMAIN,
            HUAWEI_SPACE_LOG_TAG,
            'G8 transient cloud sync recovered uid=%{public}s tables=%{public}s attempt=%{public}d',
            this.maskUid(this.uid),
            tableNames.join(','),
            attempt
          );
        }
        return;
      } catch (error) {
        const failed = error as Error;
        if (attempt >= HUAWEI_SPACE_TRANSIENT_SYNC_ATTEMPTS || !this.isTransientCloudSyncError(failed)) {
          throw failed;
        }
        hilog.warn(
          HUAWEI_SPACE_LOG_DOMAIN,
          HUAWEI_SPACE_LOG_TAG,
          'G8 transient cloud sync error; retrying uid=%{public}s tables=%{public}s attempt=%{public}d reason=%{public}s',
          this.maskUid(this.uid),
          tableNames.join(','),
          attempt,
          this.stringifyError(failed)
        );
        await new Promise<void>((resolve: () => void): void => {
          setTimeout((): void => resolve(), HUAWEI_SPACE_TRANSIENT_SYNC_RETRY_DELAY_MS);
        });
      }
    }
  }

  private isTransientCloudSyncError(error: Error): boolean {
    return error instanceof HuaweiSpaceBookmarkSyncError &&
      error.progressCode === relationalStore.ProgressCode.UNKNOWN_ERROR;
  }

  private runManualCloudSync(
    store: relationalStore.RdbStore,
    syncMode: relationalStore.SyncMode,
    tableNames: string[],
    requireFreshTask: boolean = false
  ): Promise<void> {
    return HuaweiSpaceCloudSyncCoordinator.run({
      uid: this.uid,
      databaseName: this.databaseName,
      store,
      tableNames,
      syncMode,
      timeoutMs: HUAWEI_SPACE_CLOUD_SYNC_TIMEOUT_MS,
      requireFreshTask,
      buildTimeoutError: (): Error => {
        return new HuaweiSpaceBookmarkSyncError(HuaweiBookmarkFailureMessage.Timeout, true);
      },
      buildProgressError: (progressCode: number): Error => {
        return this.buildCloudProgressError(progressCode);
      },
      buildCompletionError: (error: BusinessError): Error => {
        return this.buildCloudCapabilityError(error);
      },
      buildInvocationError: (error: Object): Error => {
        return this.buildCloudCapabilityError(error);
      }
    });
  }

  private async runIncrementalCommitBarrier(
    store: relationalStore.RdbStore,
    tableNames: string[],
    recoverUnknownHeadUpload: boolean = false
  ): Promise<void> {
    const isHeadBarrier = tableNames.indexOf(this.chunkRepository.getHeadCloudTableNames()[0]) >= 0;
    if (isHeadBarrier) {
      hilog.info(
        HUAWEI_SPACE_LOG_DOMAIN,
        HUAWEI_SPACE_LOG_TAG,
        'G8 head inventory uid=%{public}s phase=%{public}s summary=%{public}s',
        this.maskUid(this.uid),
        'before-head-barrier',
        await this.chunkRepository.describeLocalHeadRows(store)
      );
    }
    try {
      await this.runManualCloudSync(store, relationalStore.SyncMode.SYNC_MODE_TIME_FIRST, tableNames, true);
    } catch (error) {
      const failed = error as Error;
      if (!recoverUnknownHeadUpload || !isHeadBarrier || !this.isTransientCloudSyncError(failed)) {
        throw failed;
      }
      hilog.warn(
        HUAWEI_SPACE_LOG_DOMAIN,
        HUAWEI_SPACE_LOG_TAG,
        'G8 head pending update rejected uid=%{public}s reason=%{public}s',
        this.maskUid(this.uid),
        this.stringifyError(failed)
      );
    }
    await this.runManualCloudSync(store, relationalStore.SyncMode.SYNC_MODE_CLOUD_FIRST, tableNames, true);
  }

  private async runPhysicalGcSafely(store: relationalStore.RdbStore): Promise<void> {
    if (this.gcTimer >= 0) {
      return;
    }
    this.gcTimer = setTimeout((): void => {
      this.gcTimer = -1;
      void this.runPhysicalGcNow(store);
    }, 30000);
  }

  private async runPhysicalGcNow(store: relationalStore.RdbStore): Promise<void> {
    try {
      await this.runManualCloudSync(
        store,
        relationalStore.SyncMode.SYNC_MODE_CLOUD_FIRST,
        this.chunkRepository.getHeadCloudTableNames(),
        true
      );
      const plan = await this.chunkRepository.buildPhysicalGcPlan(store);
      if (plan === undefined) {
        return;
      }
      const deletedHeads = await this.chunkRepository.deleteSupersededHeads(store, plan);
      if (deletedHeads > 0) {
        await this.runIncrementalCommitBarrier(store, this.chunkRepository.getHeadCloudTableNames());
      }
      if (!await this.chunkRepository.confirmSupersededHeadsRemoved(store, plan)) {
        throw new Error('G8 旧 Head 隔离删除尚未确认。');
      }
      const confirmedPlan = await this.chunkRepository.buildPhysicalGcPlan(store);
      if (confirmedPlan === undefined || confirmedPlan.storageEpoch !== plan.storageEpoch ||
        confirmedPlan.supersededHeadRowIds.length > 0) {
        return;
      }
      const deletedBlocks = await this.chunkRepository.deleteBlocksBeforeStorageEpoch(
        store,
        confirmedPlan.storageEpoch
      );
      if (deletedBlocks > 0) {
        await this.runIncrementalCommitBarrier(store, this.chunkRepository.getBlockCloudTableNames());
      }
      if (!await this.chunkRepository.confirmNoBlocksBeforeStorageEpoch(store, confirmedPlan.storageEpoch)) {
        throw new Error('G8 旧 Blocks 清理尚未确认。');
      }
      hilog.info(
        HUAWEI_SPACE_LOG_DOMAIN,
        HUAWEI_SPACE_LOG_TAG,
        'Huawei Space G8 maintenance confirmed uid=%{public}s epoch=%{public}d heads=%{public}d blocks=%{public}d',
        this.maskUid(this.uid),
        confirmedPlan.storageEpoch,
        deletedHeads,
        deletedBlocks
      );
    } catch (error) {
      hilog.warn(
        HUAWEI_SPACE_LOG_DOMAIN,
        HUAWEI_SPACE_LOG_TAG,
        'Huawei Space G8 maintenance deferred uid=%{public}s reason=%{public}s',
        this.maskUid(this.uid),
        this.stringifyError(error as Error)
      );
    }
  }

  private buildCloudProgressError(progressCode: number): Error {
    if (progressCode === relationalStore.ProgressCode.CLOUD_DISABLED) {
      // Leave the run unconfirmed and let the existing automatic backoff try again later.
      return new HuaweiSpaceBookmarkSyncError(HUAWEI_SPACE_UNAVAILABLE_MESSAGE, true, progressCode);
    }
    if (progressCode === relationalStore.ProgressCode.UNKNOWN_ERROR) {
      return new HuaweiSpaceBookmarkSyncError(HuaweiBookmarkFailureMessage.Unknown, true, progressCode);
    }
    if (progressCode === relationalStore.ProgressCode.NETWORK_ERROR) {
      return new HuaweiSpaceBookmarkSyncError(HuaweiBookmarkFailureMessage.Network, true, progressCode);
    }
    if (progressCode === relationalStore.ProgressCode.LOCKED_BY_OTHERS) {
      return new HuaweiSpaceBookmarkSyncError(HuaweiBookmarkFailureMessage.Busy, true, progressCode);
    }
    if (progressCode === relationalStore.ProgressCode.RECORD_LIMIT_EXCEEDED) {
      return new HuaweiSpaceBookmarkSyncError(HuaweiBookmarkFailureMessage.Limit, false, progressCode);
    }
    if (progressCode === relationalStore.ProgressCode.NO_SPACE_FOR_ASSET) {
      return new HuaweiSpaceBookmarkSyncError(HuaweiBookmarkFailureMessage.Quota, false, progressCode);
    }
    if (progressCode === relationalStore.ProgressCode.BLOCKED_BY_NETWORK_STRATEGY) {
      return new HuaweiSpaceBookmarkSyncError(HuaweiBookmarkFailureMessage.Policy, false, progressCode);
    }
    return new HuaweiSpaceBookmarkSyncError(
      `华为云空间书签同步未完成（进度码 ${progressCode}）。`,
      false,
      progressCode
    );
  }

  private buildFallbackParentCommitIds(parentCommitId: string | null | undefined): string[] {
    const normalized = parentCommitId?.trim() ?? '';
    return normalized.length > 0 ? [normalized] : [];
  }

  private isEmptyInitialSnapshot(snapshot: AiraSyncSnapshot): boolean {
    return snapshot.bookmarkItems.length <= 0 &&
      snapshot.tombstones.length <= 0 &&
      (snapshot.appPrivateBookmarks?.bookmarkItems.length ?? 0) <= 0 &&
      (snapshot.appPrivateBookmarks?.tombstones.length ?? 0) <= 0;
  }

  private createCommitId(deviceId: string, generatedAt: string): string {
    const safeTimestamp = generatedAt.replace(/[:.]/g, '-');
    const compactDeviceId = deviceId.replace(/[^a-zA-Z0-9_-]/g, '_');
    return `cmt_${safeTimestamp}_${compactDeviceId}`;
  }

  private normalizeDatabaseName(value: string): string {
    const normalized = value.trim();
    return normalized.length > 0 ? normalized : AIRA_HUAWEI_SPACE_BOOKMARK_DATABASE_NAME;
  }

  private assertConfigured(): void {
    if (this.uid.length <= 0) {
      throw new Error('请先使用华为账号开启华为云空间同步。');
    }
  }

  private buildCloudCapabilityError(
    error: Object,
    fallback: HuaweiBookmarkFailureMessage = HuaweiBookmarkFailureMessage.Native
  ): HuaweiSpaceBookmarkSyncError {
    // Native messages can contain record content. Preserve only the numeric BusinessError code.
    const code = (error as BusinessError)?.code;
    const nativeCode = Number.isSafeInteger(code) && code !== 0 ? code : undefined;
    let message: string = fallback;
    if (nativeCode === 801) {
      message = HuaweiBookmarkFailureMessage.Unsupported;
    } else if (nativeCode === 2001015) {
      message = HUAWEI_SPACE_PERMISSION_DENIED_MESSAGE;
    }
    return new HuaweiSpaceBookmarkSyncError(message, false, undefined, nativeCode);
  }

  private maskUid(uid: string): string {
    const normalized = uid.trim();
    if (normalized.length <= 8) {
      return `len${normalized.length}`;
    }
    return `${normalized.slice(0, 4)}...${normalized.slice(normalized.length - 4)}`;
  }

  private stringifyError(error: Error): string {
    return error.message !== undefined && error.message.length > 0 ? error.message : JSON.stringify(error);
  }
}
