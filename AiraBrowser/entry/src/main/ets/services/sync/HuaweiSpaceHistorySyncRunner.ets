import { BusinessError } from '@kit.BasicServicesKit';
import { HuaweiHistoryDatabasePlan } from '../../data/sync/HuaweiHistoryReplicaReader';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { HISTORY_SYNC_MAX_VISITS, HistorySyncMutation, HistorySyncRunResult, HuaweiSpaceHistorySyncState } from '../../common/models/HistorySyncModels';
import { BrowserDatabase, HistoryCountPruneReport } from '../../data/database/BrowserDatabase';
import {
  HuaweiSpaceHistoryRemoteStore,
  HuaweiSpaceHistoryWriteResult
} from '../../data/sync/HuaweiSpaceHistoryRemoteStore';
import { HuaweiSpaceHistorySnapshotCodec } from '../../data/sync/HuaweiSpaceHistorySnapshotCodec';
import {
  AiraHistoryInitialMergePlan,
  AiraSyncComputeExecutor,
  HuaweiHistoryReplicaPackedOutcome
} from './AiraSyncComputeExecutor';
import { AiraHistoryTaskpoolTransferCodec, AiraHistoryRemoteWriteProjection } from './AiraHistoryTaskpoolTransferCodec';
import { AiraSyncJankProbe } from '../../common/debug/AiraSyncJankProbe';
import { SyncRecoveryTask } from './SyncRecoveryJournal';

const HISTORY_HUAWEI_ENROLLMENT_BATCH_SIZE: number = 500;
const HISTORY_HUAWEI_MAX_ENROLLMENT_ROUNDS: number = 200;

export interface HuaweiSpaceHistorySyncIdentity {
  accountUid: string;
  clientId: string;
  deviceName: string;
}

export type HuaweiSpaceHistoryRemoteStoreFactory = (
  uid: string,
  clientId: string
) => HuaweiSpaceHistoryRemoteStore;

const HISTORY_HUAWEI_LOG_DOMAIN: number = 0x0000;
const HISTORY_HUAWEI_LOG_TAG: string = 'HuaweiHistorySync';

export function shouldSkipUnchangedHuaweiHistoryRemote(
  enrolledCount: number,
  hasPendingLocalMutations: boolean,
  knownChecksum: string,
  remoteHeadChecksum: string
): boolean {
  const known = knownChecksum.trim();
  const remote = remoteHeadChecksum.trim();
  return enrolledCount <= 0 && !hasPendingLocalMutations && known.length > 0 && known === remote;
}

export function shouldLoadUnchangedHuaweiHistoryReplica(
  enrolledCount: number,
  hasPendingLocalMutations: boolean,
  knownChecksum: string,
  remoteHeadChecksum: string
): boolean {
  const known = knownChecksum.trim();
  const remote = remoteHeadChecksum.trim();
  return (enrolledCount > 0 || hasPendingLocalMutations) && known.length > 0 && known === remote;
}

export type HuaweiHistoryRemoteReadPlan = 'skip' | 'replica' | 'cloud';

export function hasHuaweiHistoryLocalWork(
  enrolledCount: number,
  hasOutbox: boolean,
  hasRecentTombstones: boolean,
  headMatches: boolean
): boolean {
  return enrolledCount > 0 || hasOutbox || (headMatches && hasRecentTombstones);
}

export function resolveHuaweiHistoryRemoteReadPlan(
  hasLocalWork: boolean,
  headMatches: boolean,
  remoteHeadChecksum: string,
  localReplicaReady: boolean
): HuaweiHistoryRemoteReadPlan {
  if (remoteHeadChecksum.trim().length <= 0) {
    return 'cloud';
  }
  // A complete RDB replica proves the download finished, not that the independent
  // browser history transaction committed. Only that transaction's checkpoint counts.
  if (!hasLocalWork && headMatches) {
    return 'skip';
  }
  if (headMatches || localReplicaReady) {
    return 'replica';
  }
  return 'cloud';
}

export class HuaweiSpaceHistorySyncRunner {
  private readonly database: BrowserDatabase;
  private readonly remoteStoreFactory: HuaweiSpaceHistoryRemoteStoreFactory;
  private readonly computeExecutor: AiraSyncComputeExecutor = new AiraSyncComputeExecutor();

  constructor(
    database: BrowserDatabase,
    remoteStoreFactory?: HuaweiSpaceHistoryRemoteStoreFactory
  ) {
    this.database = database;
    this.remoteStoreFactory = remoteStoreFactory ??
      ((uid: string, clientId: string): HuaweiSpaceHistoryRemoteStore => {
        return new HuaweiSpaceHistoryRemoteStore(uid, clientId);
      });
  }

  async run(
    identity: HuaweiSpaceHistorySyncIdentity,
    clearOutboxAfterSuccess: boolean = true,
    task?: SyncRecoveryTask
  ): Promise<HistorySyncRunResult> {
    const runStartedAt = Date.now();
    await this.database.initialize();
    let stageStartedAt = Date.now();
    const pruneReport: HistoryCountPruneReport = { verifiedBoundary: false };
    let appliedChangeCount = await this.database.pruneHistorySyncProjection(identity.accountUid, stageStartedAt, pruneReport);
    this.logStage('prune', stageStartedAt, `applied=${appliedChangeCount}`);
    stageStartedAt = Date.now();
    const enrolled = await this.enrollLocalVisits(identity);
    this.logStage('enroll', stageStartedAt, `enrolled=${enrolled}`);
    const remoteStore = this.remoteStoreFactory(identity.accountUid, identity.clientId);
    const knownHead = await this.database.readHuaweiHistoryRemoteHead(identity.accountUid);
    const knownChecksum = knownHead.checksum;
    const hasOutbox = await this.database.hasHistorySyncOutbox(identity.accountUid);
    const hasRecentTombstones =
      await this.database.hasHistorySyncTombstonesSince(identity.accountUid, knownHead.updatedAt);
    let remote: HuaweiSpaceHistorySyncState | undefined = undefined;
    stageStartedAt = Date.now();
    const peekedChecksum = await remoteStore.peekHeadChecksum(knownChecksum, knownHead.retainedAfter, task);
    const recoveringWrite = task?.previous?.stage === 'remote_write';
    const sameCheckpoint = knownChecksum.length > 0 && knownChecksum === peekedChecksum;
    // A run can be interrupted after pruning the last pending upsert but before
    // publishing its boundary. Never let an empty outbox hide that change.
    const retentionUpdatedAt = knownHead.retentionUpdatedAt ?? 0;
    const retentionPending = retentionUpdatedAt > knownHead.updatedAt && retentionUpdatedAt <= Date.now();
    const hasLocalWork = appliedChangeCount > 0 || retentionPending || hasHuaweiHistoryLocalWork(
      enrolled,
      hasOutbox,
      hasRecentTombstones,
      sameCheckpoint
    );
    // A device can have a confirmed read without ever publishing. No Blocks
    // download can repair a nonexistent own slot. Plan its first write against
    // the complete verified peer replica, preserving any deferred origins.
    const headMatches = sameCheckpoint && !(hasLocalWork && remoteStore.hasNoLocalPublication);
    let localReplicaReady = false;
    let requiresFullPlan = (appliedChangeCount > 0 || retentionPending) && !pruneReport.verifiedBoundary;
    if (!recoveringWrite && hasLocalWork && headMatches) {
      if (!requiresFullPlan && remoteStore.supportsWorkerReplicaPlan()) {
        let databaseLite = await this.tryDatabaseReplicaWrite(identity, remoteStore,
          knownHead.updatedAt, clearOutboxAfterSuccess, appliedChangeCount, runStartedAt, task);
        if (databaseLite === 'overflow') {
          // Enrollment or a new visit during the Head request can cross the cap
          // again. Prune once on the database owner's queue, then recapture IDs
          // and state together. Never spin under continuous foreground edits.
          const retryReport: HistoryCountPruneReport = { verifiedBoundary: false };
          const startedAt = Date.now();
          const pruned = await this.database.pruneHistorySyncProjection(identity.accountUid, startedAt, retryReport);
          this.logStage('prune-overflow', startedAt, `applied=${pruned}`);
          appliedChangeCount += pruned;
          if (pruned > 0 && retryReport.verifiedBoundary) {
            databaseLite = await this.tryDatabaseReplicaWrite(identity, remoteStore,
              knownHead.updatedAt, clearOutboxAfterSuccess, appliedChangeCount, runStartedAt, task);
          }
        }
        if (databaseLite === 'full' || databaseLite === 'overflow') {
          requiresFullPlan = true;
          localReplicaReady = true;
        } else if (databaseLite !== undefined) {
          return databaseLite;
        }
      }
      localReplicaReady = localReplicaReady || await remoteStore.preparePackedReplicaRows(!requiresFullPlan);
    } else if (!recoveringWrite && !headMatches && peekedChecksum.length > 0) {
      remote = await remoteStore.tryReadLocalReplicaMatchingHead(peekedChecksum);
      localReplicaReady = remote !== undefined;
    }
    // A terminated write may have staged local rows without completing cloud sync.
    // Re-read cloud Heads and Blocks, then merge before any attempt to republish.
    const plan = recoveringWrite ? 'cloud' : resolveHuaweiHistoryRemoteReadPlan(
      hasLocalWork,
      headMatches,
      peekedChecksum,
      localReplicaReady
    );
    AiraSyncJankProbe.markExtra(
      'history_read_plan',
      `plan=${plan} headMatches=${headMatches ? 1 : 0} replicaReady=${localReplicaReady ? 1 : 0}` +
        ` localWork=${hasLocalWork ? 1 : 0} enrolled=${enrolled} outbox=${hasOutbox ? 1 : 0}` +
        ` tombstones=${hasRecentTombstones ? 1 : 0}`
    );
    if (plan === 'skip') {
      this.logStage('read-remote', stageStartedAt, 'source=head-unchanged');
      this.logStage('run-total', runStartedAt, 'applied=0 uploaded=0 skipped=1');
      return this.success(remoteStore, appliedChangeCount, 0);
    }
    // Like the database worker, capture only pending IDs before the first local
    // snapshot. An edit can arrive during any cooperative read or apply slice.
    let capturedMutationIds: string[] = [];
    if (clearOutboxAfterSuccess && hasOutbox) {
      capturedMutationIds = await this.database.listHistorySyncOutboxMutationIds(identity.accountUid);
    }
    if (plan === 'replica') {
      this.logStage('read-remote', stageStartedAt, 'source=verified-replica');
      if (headMatches) {
        const lite = requiresFullPlan ? undefined : await this.tryLiteReplicaWrite(
          identity,
          remoteStore,
          knownHead.updatedAt,
          capturedMutationIds,
          appliedChangeCount,
          runStartedAt,
          task
        );
        if (lite !== undefined) {
          return lite;
        }
        const packedRows = await remoteStore.repackFreshReplicaRows(true);
        if (packedRows !== undefined && packedRows.byteLength > 0) {
          return await this.runPackedReplica(
            identity,
            remoteStore,
            packedRows,
            capturedMutationIds,
            appliedChangeCount,
            runStartedAt,
            task
          );
        }
      }
    } else {
      remote = await remoteStore.readCloudBlocksAndDecode(task);
      this.logStage('read-remote', stageStartedAt, 'source=cloud');
    }
    stageStartedAt = Date.now();
    const local = await this.database.readHuaweiSpaceHistorySyncState(identity.accountUid);
    this.logStage('read-local', stageStartedAt);
    stageStartedAt = Date.now();
    if (remote === undefined) {
      remote = await remoteStore.readCloudBlocksAndDecode(task);
      this.logStage('read-remote', stageStartedAt, 'source=cloud');
    }
    if (remote === undefined) {
      throw new Error('华为云空间历史记录读取失败。');
    }
    stageStartedAt = Date.now();
    const initialPlan: AiraHistoryInitialMergePlan =
      await this.computeExecutor.planHuaweiHistoryInitialMerge(remote, local, remoteStore.protectedThrough);
    AiraSyncJankProbe.markExtra(
      'history_merge_yield_stats',
      `${this.computeExecutor.takeCooperativeYieldStats()} remoteVisits=${remote.visits.length}` +
        ` localVisits=${local.visits.length}`
    );
    this.logStage(
      'plan-merge',
      stageStartedAt,
      `write=${initialPlan.remoteWriteRequired ? 1 : 0} apply=${initialPlan.localApplyRequired ? 1 : 0}`
    );
    stageStartedAt = Date.now();
    const firstApplied = initialPlan.localApplyRequired
      ? await this.database.applyHuaweiSpaceHistorySyncState(identity.accountUid, initialPlan.merged, local.visits)
      : 0;
    appliedChangeCount += firstApplied;
    this.logStage('apply-local', stageStartedAt, `applied=${firstApplied}`);
    const desired = initialPlan.merged;
    const remoteMaintenanceRequired = remoteStore.requiresMaintenance();
    const remoteWriteRequired = initialPlan.remoteWriteRequired || remoteMaintenanceRequired || recoveringWrite;
    stageStartedAt = Date.now();
    if (remoteWriteRequired) {
      await task?.mark('remote_write');
    }
    const writeResult: HuaweiSpaceHistoryWriteResult = remoteWriteRequired
      ? await remoteStore.writeState(desired, false, recoveringWrite)
      : { state: remote, changedRowCount: 0, localApplyRequired: false };
    this.logStage(
      'write-remote',
      stageStartedAt,
      `required=${remoteWriteRequired ? 1 : 0} changed=${writeResult.changedRowCount} cached=0`
    );
    const confirmedState = remoteWriteRequired ? writeResult.state : initialPlan.merged;
    const confirmedLocalApplyRequired = remoteWriteRequired && writeResult.localApplyRequired;
    stageStartedAt = Date.now();
    const confirmedApplied = confirmedLocalApplyRequired
      ? await this.database.applyHuaweiSpaceHistorySyncState(identity.accountUid, confirmedState, desired.visits)
      : 0;
    appliedChangeCount += confirmedApplied;
    this.logStage('apply-confirmed', stageStartedAt, `applied=${confirmedApplied}`);
    stageStartedAt = Date.now();
    const pruned = initialPlan.localApplyRequired || confirmedLocalApplyRequired
      ? await this.database.pruneHistorySyncProjection(identity.accountUid)
      : 0;
    appliedChangeCount += pruned;
    this.logStage('prune-final', stageStartedAt, `pruned=${pruned}`);
    await this.finalizeConfirmedState(identity.accountUid, remoteStore, capturedMutationIds);
    this.logStage(
      'run-total',
      runStartedAt,
      `applied=${appliedChangeCount} uploaded=${writeResult.changedRowCount}`
    );
    return this.success(remoteStore, appliedChangeCount, writeResult.changedRowCount);
  }


  private reportDatabaseWorkerFallback(step: string, error: Error): void {
    const candidate = error as BusinessError;
    const code = typeof candidate.code === 'number' ? candidate.code : 0;
    AiraSyncJankProbe.markExtra(
      'history_replica_database_fallback',
      `reason=worker-unavailable step=${step} code=${code}`
    );
    hilog.error(HISTORY_HUAWEI_LOG_DOMAIN, HISTORY_HUAWEI_LOG_TAG, 'history database worker fallback step=%{public}s: %{public}s',
      step, `${candidate.name}: ${candidate.message}`);
  }

  private async tryDatabaseReplicaWrite(
    identity: HuaweiSpaceHistorySyncIdentity, remoteStore: HuaweiSpaceHistoryRemoteStore,
    knownHeadUpdatedAt: number, clearOutboxAfterSuccess: boolean,
    appliedChangeCount: number, runStartedAt: number, task?: SyncRecoveryTask
  ): Promise<HistorySyncRunResult | 'full' | 'overflow' | undefined> {
    const startedAt = Date.now();
    // Owners initialize/backfill on their existing serialized path before a worker
    // opens either database. Only database names and scalar hints cross into the
    // task; the worker resolves its own context, because a Context is not serializable.
    // Each step reports its own fallback reason so a failed worker is not flattened
    // into one opaque "unavailable".
    let localDatabase: string;
    try {
      localDatabase = await this.database.prepareHuaweiHistoryWorkerRead(identity.accountUid);
    } catch (error) {
      this.reportDatabaseWorkerFallback('prepare-local', error);
      return undefined;
    }
    // The Huawei replica Head/Block tables are DISTRIBUTED_CLOUD tables that a worker
    // connection cannot query, so the caller packs those rows (as the lite path does) and
    // the worker reads only the non-distributed local state itself.
    // A failed cloud repair cannot be fixed by retrying preparation as a worker fallback.
    const replicaReady = await remoteStore.preparePackedReplicaRows(true);
    const rowBuffer = replicaReady ? remoteStore.takePackedReplicaRows() : undefined;
    if (rowBuffer === undefined || rowBuffer.byteLength <= 0) {
      AiraSyncJankProbe.markExtra('history_replica_database_fallback', 'reason=replica-not-packed');
      return undefined;
    }
    let plan: HuaweiHistoryDatabasePlan;
    try {
      plan = await this.computeExecutor.planHuaweiHistoryReplicaLiteDatabase(localDatabase, rowBuffer,
        identity.accountUid, identity.clientId, knownHeadUpdatedAt, appliedChangeCount);
    } catch (error) {
      this.reportDatabaseWorkerFallback('dispatch', error);
      return undefined;
    }
    if (plan.requiresFullPlan === true) {
      // A second lite attempt against the same window would have the same outcome.
      AiraSyncJankProbe.markExtra('history_replica_database_fallback', `reason=${plan.errorMessage}`);
      return plan.errorMessage === 'retention' ? 'overflow' : 'full';
    }
    if (plan.projection === undefined || plan.desiredBuffer === undefined || plan.errorMessage.length > 0) {
      hilog.error(HISTORY_HUAWEI_LOG_DOMAIN, HISTORY_HUAWEI_LOG_TAG,
        'history database worker plan error: %{public}s', plan.errorMessage);
      AiraSyncJankProbe.markExtra('history_replica_database_fallback', `reason=${plan.errorMessage}`);
      return undefined;
    }
    this.logStage('plan-merge', startedAt, `write=1 apply=0 database=1 upsert=${plan.projection.rowsToUpsert.length}`);
    // Keep upload/confirmation outside the compute fallback. A transport failure must
    // retain pending mutations and must never trigger another full CPU plan in this run.
    const writeStartedAt = Date.now();
    await task?.mark('remote_write');
    const result = await remoteStore.writePreparedProjectionDeferred(plan.projection, plan.desiredBuffer);
    this.logStage('write-remote', writeStartedAt, `database=1 changed=${result.changedRowCount}`);
    if (result.localApplyRequired) {
      if (result.state === undefined) {
        throw new Error('华为云空间历史记录确认结果不完整，请稍后重试。');
      }
      appliedChangeCount += await this.database.applyHuaweiSpaceHistorySyncState(identity.accountUid, result.state);
      appliedChangeCount += await this.database.pruneHistorySyncProjection(identity.accountUid);
    }
    await this.finalizeConfirmedState(identity.accountUid, remoteStore, clearOutboxAfterSuccess ? plan.mutationIds : []);
    this.logStage('run-total', runStartedAt, `applied=${appliedChangeCount} uploaded=${result.changedRowCount} database=1`);
    return this.success(remoteStore, appliedChangeCount, result.changedRowCount);
  }

  private async tryLiteReplicaWrite(
    identity: HuaweiSpaceHistorySyncIdentity,
    remoteStore: HuaweiSpaceHistoryRemoteStore,
    knownHeadUpdatedAt: number,
    capturedMutationIds: string[],
    appliedChangeCount: number,
    runStartedAt: number,
    task?: SyncRecoveryTask
  ): Promise<HistorySyncRunResult | undefined> {
    const rawRows = remoteStore.peekFreshReplicaRows();
    if (rawRows === undefined || rawRows.length <= 0) {
      return undefined;
    }
    let stageStartedAt = Date.now();
    const local = await this.database.readHuaweiSpaceHistorySyncState(identity.accountUid);
    this.logStage('read-local', stageStartedAt);
    const outbox = await this.database.listHistorySyncOutbox(identity.accountUid, 33);
    if (outbox.length > 32) {
      // Only the database worker checks mutation kinds beyond the ID hint limit.
      return undefined;
    }
    if (local.visits.length > HISTORY_SYNC_MAX_VISITS) {
      // Enrollment occurs after pruning and can cross the limit; the lite path does not apply
      // a changed local state. Full merge must persist retention before confirming the outbox.
      AiraSyncJankProbe.markExtra('history_replica_lite_skip',
        `reason=retention visits=${local.visits.length}`);
      return undefined;
    }
    const outboxVisitIds: string[] = [];
    const mutationKinds: string[] = [];
    let hasRangeOrClear = false;
    for (let index = 0; index < outbox.length; index += 1) {
      const mutation: HistorySyncMutation = outbox[index];
      mutationKinds.push(mutation.kind);
      if (mutation.kind === 'delete_range' || mutation.kind === 'clear_before') {
        hasRangeOrClear = true;
        break;
      }
      const visitId = mutation.visit?.visitId ?? mutation.visitId ?? '';
      if (visitId.trim().length > 0) {
        outboxVisitIds.push(visitId.trim());
      }
    }
    const codec = new HuaweiSpaceHistorySnapshotCodec(identity.accountUid, identity.clientId);
    const dirty = codec.collectDirtyBucketIndexes(local, knownHeadUpdatedAt, outboxVisitIds,
      hasRangeOrClear, appliedChangeCount);
    if (dirty === undefined) {
      AiraSyncJankProbe.markExtra(
        'history_replica_lite_skip',
        `reason=no-dirty outbox=${outbox.length} kinds=${mutationKinds.join(',')}` +
          ` rangeOrClear=${hasRangeOrClear ? 1 : 0}` +
          ` outboxVisitIds=${outboxVisitIds.length} tombstones=${local.tombstones.length}` +
          ` frontierUpdatedAt=${local.retentionFrontier.updatedAt} headUpdatedAt=${knownHeadUpdatedAt}`
      );
      return undefined;
    }
    stageStartedAt = Date.now();
    const packedRows = remoteStore.takePackedReplicaRows();
    let projection: AiraHistoryRemoteWriteProjection | undefined = undefined;
    try {
      if (packedRows !== undefined) {
        projection = await this.computeExecutor.planHuaweiHistoryReplicaLitePacked(
          identity.accountUid,
          identity.clientId,
          packedRows,
          local,
          dirty
        );
        if (projection === undefined) {
          return undefined;
        }
      } else {
        projection = AiraHistoryTaskpoolTransferCodec.leanProjection(
          codec.buildProjectionReusingHead(local, rawRows, dirty)
        );
      }
    } catch (error) {
      AiraSyncJankProbe.endExtra(
        'history_replica_lite',
        stageStartedAt,
        `error=1 dirty=${dirty.length}`
      );
      return undefined;
    }
    // Only compute/replica validation failures can benefit from a full plan.
    // Transport or confirmation failure must preserve pending work and reach
    // the caller's retry policy, rather than repeating a large CPU task here.
    AiraSyncJankProbe.endExtra(
      'history_replica_lite',
      stageStartedAt,
      `dirty=${dirty.length} upsert=${projection.rowsToUpsert.length}` +
        ` delete=${projection.rowIdsToDeleteBeforePublish.length} taskpool=${packedRows !== undefined ? 1 : 0}`
    );
    this.logStage(
      'plan-merge',
      stageStartedAt,
      `write=1 apply=0 packed=0 lite=1 dirty=${dirty.length}`
    );
    stageStartedAt = Date.now();
    await task?.mark('remote_write');
    const writeResult: HuaweiSpaceHistoryWriteResult =
      await remoteStore.writePreparedProjection(projection, local);
    this.logStage(
      'write-remote',
      stageStartedAt,
      `required=1 changed=${writeResult.changedRowCount} packed=0 lite=1`
    );
    if (writeResult.localApplyRequired) {
      appliedChangeCount += await this.database.applyHuaweiSpaceHistorySyncState(
        identity.accountUid, writeResult.state, local.visits);
      appliedChangeCount += await this.database.pruneHistorySyncProjection(identity.accountUid);
    }
    await this.finalizeConfirmedState(identity.accountUid, remoteStore, capturedMutationIds);
    this.logStage(
      'run-total',
      runStartedAt,
      `applied=${appliedChangeCount} uploaded=${writeResult.changedRowCount} lite=1`
    );
    return this.success(remoteStore, appliedChangeCount, writeResult.changedRowCount);
  }

  private async runPackedReplica(
    identity: HuaweiSpaceHistorySyncIdentity,
    remoteStore: HuaweiSpaceHistoryRemoteStore,
    packedRows: ArrayBuffer,
    capturedMutationIds: string[],
    appliedChangeCount: number,
    runStartedAt: number,
    task?: SyncRecoveryTask
  ): Promise<HistorySyncRunResult> {
    let stageStartedAt = Date.now();
    const local = await this.database.readHuaweiSpaceHistorySyncState(identity.accountUid);
    this.logStage('read-local', stageStartedAt);
    stageStartedAt = Date.now();
    const packed: HuaweiHistoryReplicaPackedOutcome =
      await this.computeExecutor.planHuaweiHistoryReplicaPacked(
        identity.accountUid,
        identity.clientId,
        packedRows,
        local,
        remoteStore.protectedThrough
      );
    this.logStage(
      'plan-merge',
      stageStartedAt,
      `write=${packed.remoteWriteRequired ? 1 : 0} apply=${packed.localApplyRequired ? 1 : 0} packed=1`
    );
    if (packed.errorMessage.length > 0) {
      throw new Error(packed.errorMessage);
    }
    const desired = packed.mergedBuffer.byteLength > 0
      ? await this.computeExecutor.decodeHuaweiHistoryTransferredState(packed.mergedBuffer)
      : local;
    stageStartedAt = Date.now();
    const firstApplied = packed.localApplyRequired
      ? await this.database.applyHuaweiSpaceHistorySyncState(identity.accountUid, desired, local.visits)
      : 0;
    appliedChangeCount += firstApplied;
    this.logStage('apply-local', stageStartedAt, `applied=${firstApplied}`);
    stageStartedAt = Date.now();
    if (packed.remoteWriteRequired) {
      await task?.mark('remote_write');
    }
    const writeResult: HuaweiSpaceHistoryWriteResult = packed.remoteWriteRequired
      ? await remoteStore.writePreparedProjection(packed.projection, desired)
      : { state: desired, changedRowCount: 0, localApplyRequired: false };
    this.logStage(
      'write-remote',
      stageStartedAt,
      `required=${packed.remoteWriteRequired ? 1 : 0} changed=${writeResult.changedRowCount} packed=1`
    );
    stageStartedAt = Date.now();
    const confirmedApplied = writeResult.localApplyRequired
      ? await this.database.applyHuaweiSpaceHistorySyncState(identity.accountUid, writeResult.state, desired.visits)
      : 0;
    appliedChangeCount += confirmedApplied;
    this.logStage('apply-confirmed', stageStartedAt, `applied=${confirmedApplied}`);
    stageStartedAt = Date.now();
    const pruned = packed.localApplyRequired || writeResult.localApplyRequired
      ? await this.database.pruneHistorySyncProjection(identity.accountUid)
      : 0;
    appliedChangeCount += pruned;
    this.logStage('prune-final', stageStartedAt, `pruned=${pruned}`);
    await this.finalizeConfirmedState(identity.accountUid, remoteStore, capturedMutationIds);
    this.logStage(
      'run-total',
      runStartedAt,
      `applied=${appliedChangeCount} uploaded=${writeResult.changedRowCount}`
    );
    return this.success(remoteStore, appliedChangeCount, writeResult.changedRowCount);
  }

  private success(
    store: HuaweiSpaceHistoryRemoteStore, appliedChangeCount: number, uploadedMutationCount: number
  ): HistorySyncRunResult {
    const deferred = store.protectedThrough > 0;
    return {
      ok: true,
      appliedChangeCount,
      uploadedMutationCount,
      deferredSnapshot: deferred,
      message: deferred ? '可用的历史记录已同步。旧快照缺少部分数据，稍后会自动复查。' :
        appliedChangeCount > 0 || uploadedMutationCount > 0
          ? '历史记录已完成华为云空间增量同步。' : '历史记录已经是最新。'
    };
  }

  private async finalizeConfirmedState(
    accountUid: string,
    remoteStore: HuaweiSpaceHistoryRemoteStore,
    confirmedMutationIds: string[]
  ): Promise<void> {
    if (confirmedMutationIds.length > 0) {
      await AiraSyncJankProbe.measure('history_finalize_outbox', async (): Promise<number> => {
        return this.database.deleteHistorySyncOutboxMutations(accountUid, confirmedMutationIds);
      });
    }
    // The account-scoped durable Head already gates unchanged reads. Keeping a second
    // normalized copy of all visits here only repeats URL parsing and retains a full heap.
    const confirmedChecksum = remoteStore.consumeLastHeadChecksum();
    if (confirmedChecksum.length > 0) {
      await AiraSyncJankProbe.measure('history_finalize_head', async (): Promise<void> => {
        await this.database.writeHuaweiHistoryRemoteHeadChecksum(accountUid, confirmedChecksum);
      });
    }
  }

  private logStage(stage: string, startedAt: number, extra: string = ''): void {
    AiraSyncJankProbe.endExtra(`huawei_history_${stage}`, startedAt, extra);
    hilog.info(
      HISTORY_HUAWEI_LOG_DOMAIN,
      HISTORY_HUAWEI_LOG_TAG,
      'Huawei history stage=%{public}s durationMs=%{public}d extra=%{public}s',
      stage,
      Date.now() - startedAt,
      extra
    );
    AiraSyncJankProbe.endExtra(`history_stage_${stage}`, startedAt, extra);
  }

  private async enrollLocalVisits(identity: HuaweiSpaceHistorySyncIdentity): Promise<number> {
    let enrolledTotal = 0;
    for (let round = 0; round < HISTORY_HUAWEI_MAX_ENROLLMENT_ROUNDS; round += 1) {
      const enrolled = await this.database.prepareHistorySyncEnrollment(
        identity.accountUid,
        identity.clientId,
        identity.deviceName,
        HISTORY_HUAWEI_ENROLLMENT_BATCH_SIZE
      );
      enrolledTotal += enrolled;
      if (enrolled < HISTORY_HUAWEI_ENROLLMENT_BATCH_SIZE) {
        return enrolledTotal;
      }
    }
    throw new Error('本机历史记录初始化超过安全上限，请稍后继续同步。');
  }

}
