import { taskpool } from '@kit.ArkTS';
import { BookmarkNode } from '../../common/models/BrowserModels';
import {
  AiraBookmarkConflictResolution,
  AiraSyncSnapshot
} from '../../common/models/AiraSyncModels';
import {
  AiraBookmarkMergeDeletionPolicy,
  AiraBookmarkMergeResult,
  AiraBookmarkMergeService
} from './AiraBookmarkMergeService';
import {
  AiraBookmarkSnapshotCompute,
  AiraBookmarkSnapshotComputeResult
} from './AiraBookmarkSnapshotCompute';
import {
  AiraBookmarkTaskpoolTransferCodec,
  estimateBookmarkNodesTransferBytes,
  estimateBookmarkSnapshotTransferBytes
} from './AiraBookmarkTaskpoolTransferCodec';
import { AiraSyncWorkThrottleService } from './AiraSyncWorkThrottleService';

const AIRA_BOOKMARK_TASKPOOL_TRANSFER_BUDGET_BYTES: number = 16 * 1024 * 1024;
const AIRA_BOOKMARK_TASKPOOL_PACK_PREFLIGHT_BUDGET_BYTES: number = 16 * 1024 * 1024;

interface AiraBookmarkMergePackedOutcome {
  resultBuffer: ArrayBuffer;
  errorMessage: string;
}

interface AiraBookmarkSnapshotPackedOutcome {
  snapshotBuffer: ArrayBuffer;
  originRepairBuffer: ArrayBuffer;
  errorMessage: string;
}

@Concurrent
function mergeBookmarksPacked(
  baselineBuffer: ArrayBuffer,
  localBuffer: ArrayBuffer,
  remoteBuffer: ArrayBuffer,
  deviceId: string,
  resolution: string,
  deletionPolicy: string
): AiraBookmarkMergePackedOutcome {
  try {
    const baseline = AiraBookmarkTaskpoolTransferCodec.decodeOptionalSnapshot(baselineBuffer);
    const local = AiraBookmarkTaskpoolTransferCodec.decodeSnapshot(localBuffer);
    const remote = AiraBookmarkTaskpoolTransferCodec.decodeOptionalSnapshot(remoteBuffer);
    const mergeService = new AiraBookmarkMergeService();
    const result = mergeService.merge(
      baseline,
      local,
      remote,
      deviceId,
      resolution.length > 0 ? resolution as AiraBookmarkConflictResolution : undefined,
      deletionPolicy as AiraBookmarkMergeDeletionPolicy
    );
    return {
      resultBuffer: AiraBookmarkTaskpoolTransferCodec.encodeMergeResult(result),
      errorMessage: ''
    };
  } catch (error) {
    const candidate = error as Error;
    return {
      resultBuffer: new ArrayBuffer(0),
      errorMessage: candidate.message ?? JSON.stringify(error)
    };
  }
}

@Concurrent
function buildBookmarkSnapshotPacked(
  regularBuffer: ArrayBuffer,
  privateBuffer: ArrayBuffer,
  previousBuffer: ArrayBuffer,
  deviceId: string,
  generatedAt: string
): AiraBookmarkSnapshotPackedOutcome {
  try {
    const regularNodes = AiraBookmarkTaskpoolTransferCodec.decodeNodes(regularBuffer);
    const privateNodes = AiraBookmarkTaskpoolTransferCodec.decodeNodes(privateBuffer);
    const previousSnapshot = AiraBookmarkTaskpoolTransferCodec.decodeOptionalSnapshot(previousBuffer);
    const computed = new AiraBookmarkSnapshotCompute().buildFreshSnapshot(
      regularNodes,
      privateNodes,
      deviceId,
      generatedAt,
      previousSnapshot
    );
    return {
      snapshotBuffer: AiraBookmarkTaskpoolTransferCodec.encodeSnapshot(computed.snapshot),
      originRepairBuffer: AiraBookmarkTaskpoolTransferCodec.encodeOriginRepairs(computed.originRepairs),
      errorMessage: ''
    };
  } catch (error) {
    const candidate = error as Error;
    return {
      snapshotBuffer: new ArrayBuffer(0),
      originRepairBuffer: new ArrayBuffer(0),
      errorMessage: candidate.message ?? JSON.stringify(error)
    };
  }
}

function fitsTaskpoolTransferBudget(estimatedBytes: number): boolean {
  return estimatedBytes > 0 && estimatedBytes <= AIRA_BOOKMARK_TASKPOOL_TRANSFER_BUDGET_BYTES;
}

function fitsTaskpoolPackPreflightBudget(estimatedBytes: number): boolean {
  return estimatedBytes > 0 && estimatedBytes <= AIRA_BOOKMARK_TASKPOOL_PACK_PREFLIGHT_BUDGET_BYTES;
}

export class AiraBookmarkComputeExecutor {
  private readonly mergeService: AiraBookmarkMergeService = new AiraBookmarkMergeService();
  private readonly cooperativeThrottle: AiraSyncWorkThrottleService = new AiraSyncWorkThrottleService();

  async mergeCooperatively(
    baseline: AiraSyncSnapshot | null,
    local: AiraSyncSnapshot,
    remote: AiraSyncSnapshot | null,
    throttle: AiraSyncWorkThrottleService,
    deviceId: string = local.meta.deviceId,
    resolution?: AiraBookmarkConflictResolution,
    deletionPolicy: AiraBookmarkMergeDeletionPolicy = 'propagate'
  ): Promise<AiraBookmarkMergeResult> {
    const estimatedBytes = (await estimateBookmarkSnapshotTransferBytes(baseline, throttle)) +
      (await estimateBookmarkSnapshotTransferBytes(local, throttle)) +
      (await estimateBookmarkSnapshotTransferBytes(remote, throttle));
    if (!fitsTaskpoolPackPreflightBudget(estimatedBytes) && estimatedBytes > 0) {
      return this.mergeService.mergeCooperatively(
        baseline,
        local,
        remote,
        throttle,
        deviceId,
        resolution,
        deletionPolicy
      );
    }
    const baselineBuffer = await AiraBookmarkTaskpoolTransferCodec.encodeSnapshotCooperatively(baseline, throttle);
    const localBuffer = await AiraBookmarkTaskpoolTransferCodec.encodeSnapshotCooperatively(local, throttle);
    const remoteBuffer = await AiraBookmarkTaskpoolTransferCodec.encodeSnapshotCooperatively(remote, throttle);
    const transferBytes = baselineBuffer.byteLength + localBuffer.byteLength + remoteBuffer.byteLength;
    await throttle.afterStage();
    if (!fitsTaskpoolTransferBudget(transferBytes)) {
      return this.mergeService.mergeCooperatively(
        baseline,
        local,
        remote,
        throttle,
        deviceId,
        resolution,
        deletionPolicy
      );
    }
    const task = new taskpool.Task(
      'aira-sync-bookmark-merge-packed',
      mergeBookmarksPacked,
      baselineBuffer,
      localBuffer,
      remoteBuffer,
      deviceId,
      resolution ?? '',
      deletionPolicy
    );
    task.setTransferList([baselineBuffer, localBuffer, remoteBuffer]);
    let outcome: AiraBookmarkMergePackedOutcome;
    try {
      outcome = await taskpool.execute(task, taskpool.Priority.LOW) as AiraBookmarkMergePackedOutcome;
    } catch (_error) {
      return this.mergeService.mergeCooperatively(
        baseline,
        local,
        remote,
        throttle,
        deviceId,
        resolution,
        deletionPolicy
      );
    }
    if (outcome.errorMessage.length > 0) {
      return this.mergeService.mergeCooperatively(
        baseline,
        local,
        remote,
        throttle,
        deviceId,
        resolution,
        deletionPolicy
      );
    }
    const result = await AiraBookmarkTaskpoolTransferCodec.decodeMergeResult(outcome.resultBuffer, throttle);
    await throttle.afterStage();
    return result;
  }

  async buildFreshSnapshot(
    regularNodes: BookmarkNode[],
    privateNodes: BookmarkNode[],
    deviceId: string,
    previousSnapshot?: AiraSyncSnapshot | null
  ): Promise<AiraBookmarkSnapshotComputeResult | undefined> {
    const generatedAt = new Date().toISOString();
    const throttle = this.cooperativeThrottle;
    const estimatedBytes = (await estimateBookmarkNodesTransferBytes(regularNodes, throttle)) +
      (await estimateBookmarkNodesTransferBytes(privateNodes, throttle)) +
      (await estimateBookmarkSnapshotTransferBytes(previousSnapshot ?? null, throttle));
    if (!fitsTaskpoolPackPreflightBudget(estimatedBytes) && estimatedBytes > 0) {
      return undefined;
    }
    const regularBuffer = await AiraBookmarkTaskpoolTransferCodec.encodeNodesCooperatively(regularNodes, throttle);
    const privateBuffer = await AiraBookmarkTaskpoolTransferCodec.encodeNodesCooperatively(privateNodes, throttle);
    const previousBuffer = await AiraBookmarkTaskpoolTransferCodec.encodeSnapshotCooperatively(previousSnapshot ?? null, throttle);
    const transferBytes = regularBuffer.byteLength + privateBuffer.byteLength + previousBuffer.byteLength;
    await this.cooperativeThrottle.afterStage();
    if (!fitsTaskpoolTransferBudget(transferBytes)) {
      return undefined;
    }
    const task = new taskpool.Task(
      'aira-sync-bookmark-snapshot-packed',
      buildBookmarkSnapshotPacked,
      regularBuffer,
      privateBuffer,
      previousBuffer,
      deviceId,
      generatedAt
    );
    task.setTransferList([regularBuffer, privateBuffer, previousBuffer]);
    let outcome: AiraBookmarkSnapshotPackedOutcome;
    try {
      outcome = await taskpool.execute(task, taskpool.Priority.LOW) as AiraBookmarkSnapshotPackedOutcome;
    } catch (_error) {
      return undefined;
    }
    if (outcome.errorMessage.length > 0) {
      return undefined;
    }
    const snapshot = await AiraBookmarkTaskpoolTransferCodec.decodeSnapshotCooperatively(outcome.snapshotBuffer, throttle);
    const originRepairs = await AiraBookmarkTaskpoolTransferCodec.decodeOriginRepairs(outcome.originRepairBuffer, throttle);
    await this.cooperativeThrottle.afterStage();
    return {
      snapshot: snapshot,
      originRepairs: originRepairs
    };
  }
}
