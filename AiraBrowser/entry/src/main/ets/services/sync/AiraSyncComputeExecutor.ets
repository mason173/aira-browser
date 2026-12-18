import { application } from '@kit.AbilityKit';
import { HuaweiHistoryReplicaReader, HuaweiHistoryDatabasePlan } from '../../data/sync/HuaweiHistoryReplicaReader';
import { taskpool } from '@kit.ArkTS';
import {
  HuaweiSpaceHistorySyncState
} from '../../common/models/HistorySyncModels';
import {
  HuaweiSpaceHistoryPhysicalMirror,
  HuaweiSpaceHistoryRow,
  HuaweiSpaceHistorySnapshotCodec
} from '../../data/sync/HuaweiSpaceHistorySnapshotCodec';
import { HistorySyncMergeService } from './HistorySyncMergeService';
import {
  AiraHistoryRemoteWriteProjection,
  AiraHistoryTaskpoolTransferCodec
} from './AiraHistoryTaskpoolTransferCodec';
import { AiraSyncWorkThrottleService } from './AiraSyncWorkThrottleService';
import { AiraSyncJankProbe } from '../../common/debug/AiraSyncJankProbe';

// A physical mirror can contain many devices' generations. A large buffer
// must never switch parsing, URL normalization or hashing to the UI thread.
// Transfer ownership once per task. A rejected job leaves the run pending.
export interface AiraHistoryInitialMergePlan {
  merged: HuaweiSpaceHistorySyncState;
  localApplyRequired: boolean;
  remoteWriteRequired: boolean;
}

export interface AiraHistoryRemoteStateDecode {
  packedRows: ArrayBuffer;
  state: HuaweiSpaceHistorySyncState;
  legacyRowIds: string[];
}

export interface AiraHistoryRemoteWritePlan {
  projection: AiraHistoryRemoteWriteProjection;
}

export interface AiraHistoryRemoteWriteConfirmation {
  confirmed: HuaweiSpaceHistorySyncState;
  projectionConfirmed: boolean;
  desiredStateConfirmed: boolean;
  localApplyRequired: boolean;
}

interface AiraHistoryRemoteStateDecodeOutcome {
  rowBuffer?: ArrayBuffer;
  stateBuffer?: ArrayBuffer;
  legacyRowIds?: string[];
  errorMessage: string;
}

interface AiraHistoryRemoteWritePlanOutcome {
  projection?: AiraHistoryRemoteWriteProjection;
  upserts?: ArrayBuffer;
  decodeErrorMessage: string;
  computeErrorMessage: string;
}

interface AiraHistoryConfirmationTarget {
  targetHeadRowId: string;
  targetDeviceId: string;
  targetGeneration: number;
  targetStateChecksum: string;
}

interface AiraHistoryRemoteWriteConfirmationOutcome {
  confirmedBuffer?: ArrayBuffer;
  projectionConfirmed?: boolean;
  desiredStateConfirmed?: boolean;
  localApplyRequired?: boolean;
  decodeErrorMessage: string;
  computeErrorMessage: string;
}

export class AiraHistoryMirrorDecodeError extends Error {
}

@Concurrent
function decodeHuaweiHistoryRemoteState(
  uid: string,
  deviceId: string,
  rowBuffer: ArrayBuffer,
  now: number,
  anchor: string,
  detachedAt: number
): AiraHistoryRemoteStateDecodeOutcome {
  try {
    const rows = AiraHistoryTaskpoolTransferCodec.decodeRows(rowBuffer);
    const mirror = new HuaweiSpaceHistorySnapshotCodec(uid, deviceId).decodeRows(rows, now, true, anchor, detachedAt);
    return {
      rowBuffer: rowBuffer,
      stateBuffer: AiraHistoryTaskpoolTransferCodec.encodeState(mirror.state),
      legacyRowIds: mirror.legacyRowIds,
      errorMessage: ''
    };
  } catch (error) {
    const candidate = error as Error;
    return {
      errorMessage: candidate.message ?? JSON.stringify(error)
    };
  }
}


export interface HuaweiHistoryReplicaPackedOutcome {
  localApplyRequired: boolean;
  remoteWriteRequired: boolean;
  mergedBuffer: ArrayBuffer;
  projection: AiraHistoryRemoteWriteProjection;
  errorMessage: string;
  computeDetail?: string;
}

interface AiraHistoryReplicaLitePackedOutcome {
  projection?: AiraHistoryRemoteWriteProjection;
  errorMessage: string;
  computeDetail?: string;
}

@Concurrent
function planHuaweiHistoryReplicaLiteDatabase(
  localDatabaseName: string, rowBuffer: ArrayBuffer,
  uid: string, deviceId: string, knownHeadUpdatedAt: number, prunedCount: number
): HuaweiHistoryDatabasePlan {
  // TaskPool rejects a returned Promise ("Can't return Promise in pending state"), so this
  // entry stays synchronous and the reader uses the platform's sync RDB APIs for a taskpool
  // thread. The worker also resolves its own application context, because a Context is not
  // serializable across TaskPool. rowBuffer holds the packed replica rows (a transferable
  // ArrayBuffer); the worker reads the non-distributed local database itself.
  return HuaweiHistoryReplicaReader.plan(application.getApplicationContext(), localDatabaseName,
    rowBuffer, uid, deviceId, knownHeadUpdatedAt, prunedCount);
}

@Concurrent
function planHuaweiHistoryReplicaLitePacked(
  uid: string,
  deviceId: string,
  rowBuffer: ArrayBuffer,
  localBuffer: ArrayBuffer,
  dirtyBucketIndexes: number[],
  now: number
): AiraHistoryReplicaLitePackedOutcome {
  try {
    const startedAt = Date.now();
    const rows = AiraHistoryTaskpoolTransferCodec.decodeRows(rowBuffer);
    const local = AiraHistoryTaskpoolTransferCodec.decodeState(localBuffer);
    const unpackedAt = Date.now();
    const projection = new HuaweiSpaceHistorySnapshotCodec(uid, deviceId)
      .buildProjectionReusingHead(local, rows, dirtyBucketIndexes, now);
    const projectedAt = Date.now();
    return {
      projection: AiraHistoryTaskpoolTransferCodec.leanProjection(projection),
      errorMessage: '',
      computeDetail: `unpackMs=${unpackedAt - startedAt} projectionMs=${projectedAt - unpackedAt}` +
        ` totalMs=${projectedAt - startedAt} rows=${rows.length} visits=${local.visits.length}`
    };
  } catch (error) {
    const candidate = error as Error;
    return {
      errorMessage: candidate.message ?? JSON.stringify(error)
    };
  }
}


interface AiraHistoryInitialMergePackedOutcome {
  localApplyRequired: boolean;
  remoteWriteRequired: boolean;
  mergedBuffer: ArrayBuffer;
  errorMessage: string;
}

@Concurrent
function planHuaweiHistoryInitialMergePacked(
  remoteBuffer: ArrayBuffer,
  localBuffer: ArrayBuffer,
  now: number,
  protectedThrough: number
): AiraHistoryInitialMergePackedOutcome {
  try {
    const remote = AiraHistoryTaskpoolTransferCodec.decodeState(remoteBuffer);
    const local = AiraHistoryTaskpoolTransferCodec.decodeState(localBuffer);
    const mergeService = new HistorySyncMergeService();
    const plan = mergeService.planMergeKeepingPreferredVisits(remote, local, now);
    const merged = plan.merged;
    mergeService.assertNoDetachedReplay(merged, local, protectedThrough);
    const localApplyRequired = plan.localApplyRequired;
    const remoteWriteRequired = plan.remoteWriteRequired;
    if (!localApplyRequired && !remoteWriteRequired) {
      return {
        localApplyRequired: false,
        remoteWriteRequired: false,
        mergedBuffer: new ArrayBuffer(0),
        errorMessage: ''
      };
    }
    return {
      localApplyRequired: localApplyRequired,
      remoteWriteRequired: remoteWriteRequired,
      mergedBuffer: AiraHistoryTaskpoolTransferCodec.encodeState(merged),
      errorMessage: ''
    };
  } catch (error) {
    const candidate = error as Error;
    return {
      localApplyRequired: false,
      remoteWriteRequired: false,
      mergedBuffer: new ArrayBuffer(0),
      errorMessage: candidate.message ?? JSON.stringify(error)
    };
  }
}


@Concurrent
function planHuaweiHistoryReplicaPacked(
  uid: string,
  deviceId: string,
  rowBuffer: ArrayBuffer,
  localBuffer: ArrayBuffer,
  now: number,
  protectedThrough: number
): HuaweiHistoryReplicaPackedOutcome {
  try {
    const startedAt = Date.now();
    const rows = AiraHistoryTaskpoolTransferCodec.decodeRows(rowBuffer);
    const local = AiraHistoryTaskpoolTransferCodec.decodeState(localBuffer);
    const unpackedAt = Date.now();
    const current = new HuaweiSpaceHistorySnapshotCodec(uid, deviceId)
      .decodeRows(rows, now, true);
    const decodedAt = Date.now();
    const mergeService = new HistorySyncMergeService();
    const plan = mergeService.planMergeKeepingPreferredVisits(current.state, local, now);
    const merged = plan.merged;
    mergeService.assertNoDetachedReplay(merged, local, protectedThrough);
    const localApplyRequired = plan.localApplyRequired;
    const remoteWriteRequired = plan.remoteWriteRequired;
    const comparedAt = Date.now();
    const computeDetail = `unpackMs=${unpackedAt - startedAt} decodeMs=${decodedAt - unpackedAt}` +
      ` mergeMs=${comparedAt - decodedAt}` +
      ` rows=${rows.length} visits=${local.visits.length}`;
    if (!remoteWriteRequired) {
      // A local-only change has no publication. Avoid rebuilding and serializing a discarded projection.
      const localUpdate = localApplyRequired ? AiraHistoryTaskpoolTransferCodec.encodeState(merged) : new ArrayBuffer(0);
      return {
        localApplyRequired: localApplyRequired,
        remoteWriteRequired: false,
        mergedBuffer: localUpdate,
        projection: {
          rowsToUpsert: [],
          rowIdsToDeleteBeforePublish: [],
          legacyRowIdsToDeleteAfterConfirmation: [],
          targetHeadRowId: '',
          targetDeviceId: '',
          targetGeneration: 0,
          targetStateChecksum: ''
        },
        errorMessage: '',
        computeDetail: `${computeDetail} totalMs=${Date.now() - startedAt}`
      };
    }
    const projection = new HuaweiSpaceHistorySnapshotCodec(uid, deviceId)
      .buildProjection(merged, current, now);
    const projectedAt = Date.now();
    const mergedBuffer = AiraHistoryTaskpoolTransferCodec.encodeState(merged);
    const encodedAt = Date.now();
    return {
      localApplyRequired: localApplyRequired,
      remoteWriteRequired: remoteWriteRequired,
      mergedBuffer: mergedBuffer,
      projection: AiraHistoryTaskpoolTransferCodec.leanProjection(projection),
      errorMessage: '',
      computeDetail: `${computeDetail} projectionMs=${projectedAt - comparedAt}` +
        ` encodeMs=${encodedAt - projectedAt} totalMs=${encodedAt - startedAt}`
    };
  } catch (error) {
    const candidate = error as Error;
    return {
      localApplyRequired: false,
      remoteWriteRequired: false,
      mergedBuffer: new ArrayBuffer(0),
      projection: {
        rowsToUpsert: [],
        rowIdsToDeleteBeforePublish: [],
        legacyRowIdsToDeleteAfterConfirmation: [],
        targetHeadRowId: '',
        targetDeviceId: '',
        targetGeneration: 0,
        targetStateChecksum: ''
      },
      errorMessage: candidate.message ?? JSON.stringify(error)
    };
  }
}

@Concurrent
function planHuaweiHistoryRemoteWrite(
  uid: string,
  deviceId: string,
  rowBuffer: ArrayBuffer,
  desiredBuffer: ArrayBuffer,
  generatedAt: number
): AiraHistoryRemoteWritePlanOutcome {
  let current: HuaweiSpaceHistoryPhysicalMirror;
  try {
    current = new HuaweiSpaceHistorySnapshotCodec(uid, deviceId)
      .decodeRows(AiraHistoryTaskpoolTransferCodec.decodeRows(rowBuffer), generatedAt, true);
  } catch (error) {
    const candidate = error as Error;
    return {
      decodeErrorMessage: candidate.message ?? JSON.stringify(error),
      computeErrorMessage: ''
    };
  }
  try {
    const desired = AiraHistoryTaskpoolTransferCodec.decodeState(desiredBuffer);
    const projection = new HuaweiSpaceHistorySnapshotCodec(uid, deviceId)
      .buildProjection(desired, current, generatedAt);
    const metadata = AiraHistoryTaskpoolTransferCodec.leanProjection(projection);
    const upserts = AiraHistoryTaskpoolTransferCodec.encodeRows(metadata.rowsToUpsert);
    metadata.rowsToUpsert = [];
    return {
      projection: metadata,
      upserts: upserts,
      decodeErrorMessage: '',
      computeErrorMessage: ''
    };
  } catch (error) {
    const candidate = error as Error;
    return {
      decodeErrorMessage: '',
      computeErrorMessage: candidate.message ?? JSON.stringify(error)
    };
  }
}

@Concurrent
function confirmHuaweiHistoryRemoteWrite(
  uid: string,
  deviceId: string,
  rowBuffer: ArrayBuffer,
  desiredBuffer: ArrayBuffer,
  projection: AiraHistoryConfirmationTarget,
  now: number
): AiraHistoryRemoteWriteConfirmationOutcome {
  let confirmedMirror: HuaweiSpaceHistoryPhysicalMirror;
  try {
    confirmedMirror = new HuaweiSpaceHistorySnapshotCodec(uid, deviceId)
      .decodeRows(AiraHistoryTaskpoolTransferCodec.decodeRows(rowBuffer), now, true);
  } catch (error) {
    const candidate = error as Error;
    return {
      decodeErrorMessage: candidate.message ?? JSON.stringify(error),
      computeErrorMessage: ''
    };
  }
  try {
    const desired = AiraHistoryTaskpoolTransferCodec.decodeState(desiredBuffer);
    const mergeService = new HistorySyncMergeService();
    const projectionConfirmed = new HuaweiSpaceHistorySnapshotCodec(uid, deviceId)
      .isProjectionTargetConfirmed(
        confirmedMirror,
        projection.targetHeadRowId,
        projection.targetDeviceId,
        projection.targetGeneration,
        projection.targetStateChecksum
      );
    if (projectionConfirmed) {
      return {
        confirmedBuffer: AiraHistoryTaskpoolTransferCodec.encodeState(confirmedMirror.state),
        projectionConfirmed: true,
        desiredStateConfirmed: true,
        localApplyRequired: false,
        decodeErrorMessage: '',
        computeErrorMessage: ''
      };
    }
    const confirmed = mergeService.merge(confirmedMirror.state, mergeService.emptyState(), now);
    const confirmedWithDesired = mergeService.merge(confirmedMirror.state, desired, now);
    return {
      confirmedBuffer: AiraHistoryTaskpoolTransferCodec.encodeState(confirmed),
      projectionConfirmed: false,
      desiredStateConfirmed: mergeService.sameState(confirmed, confirmedWithDesired),
      localApplyRequired: !mergeService.sameState(confirmed, desired),
      decodeErrorMessage: '',
      computeErrorMessage: ''
    };
  } catch (error) {
    const candidate = error as Error;
    return {
      decodeErrorMessage: '',
      computeErrorMessage: candidate.message ?? JSON.stringify(error)
    };
  }
}

export class AiraSyncComputeExecutor {
  private readonly cooperativeThrottle: AiraSyncWorkThrottleService = new AiraSyncWorkThrottleService(
    undefined,
    { batchSize: 250, batchPauseMs: 2 }
  );

  /**
   * Caller-side frame packing and unpacking yield independently of worker time.
   */
  takeCooperativeYieldStats(): string {
    return this.cooperativeThrottle.takeYieldStats();
  }

  async decodePackedHuaweiHistoryRemoteState(
    uid: string,
    deviceId: string,
    rowBuffer: ArrayBuffer,
    anchor: string = '',
    detachedAt: number = 0
  ): Promise<AiraHistoryRemoteStateDecode> {
    const now = Date.now();
    const task = new taskpool.Task(
      'aira-sync-history-decode-state',
      decodeHuaweiHistoryRemoteState,
      uid,
      deviceId,
      rowBuffer,
      now,
      anchor,
      detachedAt
    );
    task.setTransferList([rowBuffer]);
    const outcome = await taskpool.execute(task, taskpool.Priority.LOW) as AiraHistoryRemoteStateDecodeOutcome;
    if (outcome.errorMessage.length > 0) {
      throw new AiraHistoryMirrorDecodeError(outcome.errorMessage);
    }
    if (!outcome.rowBuffer || !outcome.stateBuffer || !outcome.legacyRowIds) {
      throw new Error('华为云空间历史记录后台读取未完成，请稍后重试。');
    }
    // The original input was detached. Use only the worker-returned buffer
    // for a later write plan and unpack the logical result in short slices.
    return {
      state: await this.decodeHuaweiHistoryTransferredState(outcome.stateBuffer),
      legacyRowIds: outcome.legacyRowIds,
      packedRows: outcome.rowBuffer
    };
  }


  async planHuaweiHistoryReplicaLiteDatabase(
    localDatabaseName: string, rowBuffer: ArrayBuffer,
    uid: string, deviceId: string, knownHeadUpdatedAt: number, prunedCount: number = 0
  ): Promise<HuaweiHistoryDatabasePlan> {
    const startedAt = Date.now();
    const task = new taskpool.Task('aira-sync-history-replica-lite-database',
      planHuaweiHistoryReplicaLiteDatabase, localDatabaseName, rowBuffer, uid, deviceId, knownHeadUpdatedAt, prunedCount);
    task.setTransferList([rowBuffer]);
    const outcome = await taskpool.execute(task, taskpool.Priority.LOW) as HuaweiHistoryDatabasePlan;
    AiraSyncJankProbe.endExtra('history_replica_database_taskpool', startedAt,
      `error=${outcome.errorMessage.length > 0 ? 1 : 0}`);
    if (outcome.computeDetail !== undefined) {
      AiraSyncJankProbe.markExtra('history_replica_database_compute', outcome.computeDetail);
    }
    return outcome;
  }

  async planHuaweiHistoryReplicaLitePacked(
    uid: string,
    deviceId: string,
    rowBuffer: ArrayBuffer,
    local: HuaweiSpaceHistorySyncState,
    dirtyBucketIndexes: number[]
  ): Promise<AiraHistoryRemoteWriteProjection | undefined> {
    const localBuffer = await this.packHuaweiHistoryStateForTransfer(local);
    // These buffers move ownership, as in the full replica task below. A size-only
    // rejection used to send the same large buffers to that more expensive task,
    // adding another local read/pack and decoding every device's replica. Attempt
    // the lite task first; its actual transfer/validation failure still falls back.
    const transferBytes = rowBuffer.byteLength + localBuffer.byteLength;
    const dirtyBuffer = dirtyBucketIndexes.slice();
    const task = new taskpool.Task(
      'aira-sync-history-replica-lite-packed',
      planHuaweiHistoryReplicaLitePacked,
      uid,
      deviceId,
      rowBuffer,
      localBuffer,
      dirtyBuffer,
      Date.now()
    );
    task.setTransferList([rowBuffer, localBuffer]);
    const startedAt = Date.now();
    let outcome: AiraHistoryReplicaLitePackedOutcome;
    try {
      outcome = await taskpool.execute(task, taskpool.Priority.LOW) as AiraHistoryReplicaLitePackedOutcome;
    } catch (_error) {
      AiraSyncJankProbe.endExtra('history_replica_lite_taskpool', startedAt, `error=throw bytes=${transferBytes}`);
      return undefined;
    }
    AiraSyncJankProbe.endExtra(
      'history_replica_lite_taskpool',
      startedAt,
      `error=${outcome.errorMessage.length > 0 ? 1 : 0} dirty=${dirtyBuffer.length} bytes=${transferBytes}`
    );
    if (outcome.computeDetail !== undefined) {
      // Worker-local probe state has no active capture. Return timings and emit
      // on the caller so they retain the manual/automatic run identifier.
      AiraSyncJankProbe.markExtra('history_replica_lite_compute', outcome.computeDetail);
    }
    if (outcome.errorMessage.length > 0 || outcome.projection === undefined) {
      return undefined;
    }
    return outcome.projection;
  }

  async planHuaweiHistoryReplicaPacked(
    uid: string,
    deviceId: string,
    rowBuffer: ArrayBuffer,
    local: HuaweiSpaceHistorySyncState,
    protectedThrough: number = 0
  ): Promise<HuaweiHistoryReplicaPackedOutcome> {
    const localBuffer = await this.packHuaweiHistoryStateForTransfer(local);
    const task = new taskpool.Task(
      'aira-sync-history-replica-packed',
      planHuaweiHistoryReplicaPacked,
      uid,
      deviceId,
      rowBuffer,
      localBuffer,
      Date.now(),
      protectedThrough
    );
    task.setTransferList([rowBuffer, localBuffer]);
    const startedAt = Date.now();
    const outcome = await taskpool.execute(task, taskpool.Priority.LOW) as HuaweiHistoryReplicaPackedOutcome;
    AiraSyncJankProbe.endExtra(
      'history_replica_packed',
      startedAt,
      `error=${outcome.errorMessage.length > 0 ? 1 : 0} write=${outcome.remoteWriteRequired ? 1 : 0}`
    );
    if (outcome.computeDetail !== undefined) {
      AiraSyncJankProbe.markExtra('history_replica_full_compute', outcome.computeDetail);
    }
    return outcome;
  }

  async planHuaweiHistoryInitialMerge(
    remote: HuaweiSpaceHistorySyncState,
    local: HuaweiSpaceHistorySyncState,
    protectedThrough: number = 0
  ): Promise<AiraHistoryInitialMergePlan> {
    const packStartedAt = Date.now();
    const remoteBuffer = await this.packHuaweiHistoryStateForTransfer(remote);
    const localBuffer = await this.packHuaweiHistoryStateForTransfer(local);
    AiraSyncJankProbe.endExtra(
      'history_merge_pack',
      packStartedAt,
      `bytes=${remoteBuffer.byteLength + localBuffer.byteLength}`
    );
    const task = new taskpool.Task(
      'aira-sync-history-initial-merge-packed',
      planHuaweiHistoryInitialMergePacked,
      remoteBuffer,
      localBuffer,
      Date.now(),
      protectedThrough
    );
    task.setTransferList([remoteBuffer, localBuffer]);
    const taskStartedAt = Date.now();
    const outcome = await taskpool.execute(task, taskpool.Priority.LOW) as AiraHistoryInitialMergePackedOutcome;
    AiraSyncJankProbe.endExtra(
      'history_merge_taskpool',
      taskStartedAt,
      `error=${outcome.errorMessage.length > 0 ? 1 : 0}`
    );
    if (outcome.errorMessage.length > 0) {
      throw new Error(outcome.errorMessage);
    }
    if (!outcome.localApplyRequired && !outcome.remoteWriteRequired) {
      return {
        merged: remote,
        localApplyRequired: false,
        remoteWriteRequired: false
      };
    }
    const unpackStartedAt = Date.now();
    const merged = await this.decodeHuaweiHistoryTransferredState(outcome.mergedBuffer);
    AiraSyncJankProbe.endExtra(
      'history_merge_unpack',
      unpackStartedAt,
      `apply=${outcome.localApplyRequired ? 1 : 0} write=${outcome.remoteWriteRequired ? 1 : 0}`
    );
    await this.cooperativeThrottle.afterStage();
    return {
      merged: merged,
      localApplyRequired: outcome.localApplyRequired,
      remoteWriteRequired: outcome.remoteWriteRequired
    };
  }

  async planHuaweiHistoryRemoteWrite(
    uid: string,
    deviceId: string,
    rows: HuaweiSpaceHistoryRow[],
    desired: HuaweiSpaceHistorySyncState,
    packedRows: ArrayBuffer | undefined = undefined
  ): Promise<AiraHistoryRemoteWritePlan> {
    const packStartedAt = Date.now();
    const rowBuffer = packedRows !== undefined ? packedRows : await this.packHuaweiHistoryRowsForTransfer(rows);
    const desiredBuffer = await this.packHuaweiHistoryStateForTransfer(desired);
    AiraSyncJankProbe.endExtra(
      'history_write_plan_pack',
      packStartedAt,
      `rows=${rows.length} bytes=${rowBuffer.byteLength + desiredBuffer.byteLength} reused=${packedRows !== undefined ? 1 : 0}`
    );
    const task = new taskpool.Task(
      'aira-sync-history-remote-write-plan',
      planHuaweiHistoryRemoteWrite,
      uid,
      deviceId,
      rowBuffer,
      desiredBuffer,
      Date.now()
    );
    task.setTransferList([rowBuffer, desiredBuffer]);
    const taskpoolStartedAt = Date.now();
    const outcome = await taskpool.execute(task, taskpool.Priority.LOW) as AiraHistoryRemoteWritePlanOutcome;
    AiraSyncJankProbe.endExtra(
      'history_write_plan_taskpool',
      taskpoolStartedAt,
      `decodeError=${outcome.decodeErrorMessage.length > 0 ? 1 : 0}` +
        ` computeError=${outcome.computeErrorMessage.length > 0 ? 1 : 0}`
    );
    if (outcome.decodeErrorMessage.length > 0) {
      throw new AiraHistoryMirrorDecodeError(outcome.decodeErrorMessage);
    }
    if (!outcome.projection || !outcome.upserts) {
      throw new Error(outcome.computeErrorMessage || '华为云空间历史记录后台写入规划未完成。');
    }
    const projection = outcome.projection;
    projection.rowsToUpsert = await AiraHistoryTaskpoolTransferCodec.decodeRowsCooperatively(
      outcome.upserts, this.cooperativeThrottle
    );
    return { projection: projection };
  }

  async confirmHuaweiHistoryRemoteWrite(
    uid: string,
    deviceId: string,
    rows: HuaweiSpaceHistoryRow[],
    projection: AiraHistoryRemoteWriteProjection,
    desired: HuaweiSpaceHistorySyncState
  ): Promise<AiraHistoryRemoteWriteConfirmation> {
    const rowBuffer = await this.packHuaweiHistoryRowsForTransfer(rows);
    const desiredBuffer = await this.packHuaweiHistoryStateForTransfer(desired);
    // Confirmation reads only the target Head identity. Never clone the full
    // projected row list back to the worker as an ordinary object argument.
    const target: AiraHistoryConfirmationTarget = {
      targetHeadRowId: projection.targetHeadRowId,
      targetDeviceId: projection.targetDeviceId,
      targetGeneration: projection.targetGeneration,
      targetStateChecksum: projection.targetStateChecksum
    };
    const task = new taskpool.Task(
      'aira-sync-history-remote-write-confirm',
      confirmHuaweiHistoryRemoteWrite,
      uid,
      deviceId,
      rowBuffer,
      desiredBuffer,
      target,
      Date.now()
    );
    task.setTransferList([rowBuffer, desiredBuffer]);
    const outcome = await taskpool.execute(task, taskpool.Priority.LOW) as AiraHistoryRemoteWriteConfirmationOutcome;
    if (outcome.decodeErrorMessage.length > 0) {
      throw new AiraHistoryMirrorDecodeError(outcome.decodeErrorMessage);
    }
    if (!outcome.confirmedBuffer || outcome.projectionConfirmed === undefined ||
      outcome.desiredStateConfirmed === undefined || outcome.localApplyRequired === undefined) {
      throw new Error(outcome.computeErrorMessage || '华为云空间历史记录后台确认未完成。');
    }
    return {
      confirmed: await this.decodeHuaweiHistoryTransferredState(outcome.confirmedBuffer),
      projectionConfirmed: outcome.projectionConfirmed,
      desiredStateConfirmed: outcome.desiredStateConfirmed,
      localApplyRequired: outcome.localApplyRequired
    };
  }

  async decodeHuaweiHistoryTransferredState(buffer: ArrayBuffer): Promise<HuaweiSpaceHistorySyncState> {
    return AiraHistoryTaskpoolTransferCodec.decodeStateCooperatively(buffer, this.cooperativeThrottle);
  }

  private async packHuaweiHistoryRowsForTransfer(
    rows: HuaweiSpaceHistoryRow[]
  ): Promise<ArrayBuffer> {
    return AiraHistoryTaskpoolTransferCodec.encodeRowsCooperatively(rows, this.cooperativeThrottle);
  }

  private async packHuaweiHistoryStateForTransfer(
    state: HuaweiSpaceHistorySyncState
  ): Promise<ArrayBuffer> {
    return AiraSyncJankProbe.measure('history_state_pack', async (): Promise<ArrayBuffer> => {
      this.cooperativeThrottle.takeYieldStats();
      const packed = await AiraHistoryTaskpoolTransferCodec.encodeStateCooperatively(state, this.cooperativeThrottle);
      AiraSyncJankProbe.markExtra('history_state_pack_work',
        `bytes=${packed.byteLength} visits=${state.visits.length} ${this.cooperativeThrottle.takeYieldStats()}`);
      return packed;
    });
  }

}
