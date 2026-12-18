import { AiraSyncWorkThrottleService } from './AiraSyncWorkThrottleService';
import { AiraSyncSnapshot } from '../../common/models/AiraSyncModels';
import { AiraBookmarkSnapshotValidationService } from './AiraBookmarkSnapshotValidationService';
import { AiraBookmarkTaskpoolTransferCodec, estimateBookmarkSnapshotTransferBytes } from './AiraBookmarkTaskpoolTransferCodec';
import { taskpool } from '@kit.ArkTS';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { AiraSyncJankProbe } from '../../common/debug/AiraSyncJankProbe';
import { HuaweiSpaceBookmarkBlockCodec } from '../../data/sync/HuaweiSpaceBookmarkBlockCodec';
import {
  AiraHuaweiSpaceBookmarkTaskpoolTransferCodec,
  HuaweiBookmarkProjectionOffload,
  HuaweiBookmarkProjectionRequest,
  HuaweiBookmarkProjectionWire
} from './AiraHuaweiSpaceBookmarkTaskpoolTransferCodec';

const HUAWEI_BOOKMARK_COMPUTE_LOG_DOMAIN: number = 0x0000;
const HUAWEI_BOOKMARK_COMPUTE_LOG_TAG: string = 'AiraHuaweiSpace';

// Same bound the History TaskPool path uses: the transfer list moves ownership rather than copying,
// so this guards memory pressure, not serialization. A bookmark projection is far smaller than a
// History mirror; the bound exists so a pathological snapshot degrades to the cooperative path
// instead of attempting an oversized transfer.
const AIRA_HUAWEI_BOOKMARK_TASKPOOL_BUDGET_BYTES: number = 16 * 1024 * 1024;

interface HuaweiBookmarkProjectionPackedOutcome {
  projectionBuffer: ArrayBuffer;
  // Time spent inside the worker building the projection, i.e. exactly the work that used to occupy
  // the caller's thread. Reported back so one log line shows the before/after without needing a
  // fallback run to measure the other half.
  computeMs: number;
  errorMessage: string;
}

/**
 * Builds the G8 bookmark write projection (canonical records, lane/segment chunking, per-chunk
 * SHA-256, index shards and the manifest) off the ArkTS main thread.
 *
 * The worker validates and projects the transferred tree without a store handle.
 * Storage epoch resolution, existence checks and insertion stay with the caller.
 *
 * Errors are returned rather than thrown so the caller can fall back to the on-thread builder.
 */
@Concurrent
function buildHuaweiBookmarkProjectionPacked(
  requestBuffer: ArrayBuffer
): HuaweiBookmarkProjectionPackedOutcome {
  try {
    const request = AiraHuaweiSpaceBookmarkTaskpoolTransferCodec.decodeProjectionRequest(requestBuffer);
    const computeStartedAt = Date.now();
    new AiraBookmarkSnapshotValidationService().validate(request.snapshot, '华为云空间');
    const projection = new HuaweiSpaceBookmarkBlockCodec().buildWriteProjection(request);
    const computeMs = Date.now() - computeStartedAt;
    return {
      projectionBuffer: AiraHuaweiSpaceBookmarkTaskpoolTransferCodec.encodeProjection(projection),
      computeMs,
      errorMessage: ''
    };
  } catch (error) {
    const candidate = error as Error;
    return {
      projectionBuffer: new ArrayBuffer(0),
      computeMs: 0,
      errorMessage: candidate.message ?? JSON.stringify(error)
    };
  }
}

@Concurrent
function validateHuaweiBookmarkTree(buffer: ArrayBuffer): boolean {
  const snapshot = AiraBookmarkTaskpoolTransferCodec.decodeSnapshot(buffer);
  new AiraBookmarkSnapshotValidationService().validate(snapshot, '华为云空间');
  return true;
}

export class AiraHuaweiSpaceBookmarkComputeExecutor implements HuaweiBookmarkProjectionOffload {
  async validateMaterializedSnapshot(snapshot: AiraSyncSnapshot): Promise<void> {
    const throttle = new AiraSyncWorkThrottleService();
    const budget = AIRA_HUAWEI_BOOKMARK_TASKPOOL_BUDGET_BYTES;
    if (await estimateBookmarkSnapshotTransferBytes(snapshot, throttle) > budget) {
      throw new Error('Huawei Bookmark validation exceeds the transfer budget.');
    }
    const buffer = await AiraBookmarkTaskpoolTransferCodec.encodeSnapshotCooperatively(snapshot, throttle);
    if (buffer.byteLength > budget) {
      throw new Error('Huawei Bookmark validation exceeds the transfer budget.');
    }
    const task = new taskpool.Task('aira-huawei-bookmark-validate', validateHuaweiBookmarkTree, buffer);
    task.setTransferList([buffer]);
    if (await taskpool.execute(task, taskpool.Priority.LOW) !== true) {
      throw new Error('Huawei Bookmark validation did not finish.');
    }
  }

  async buildWriteProjection(request: HuaweiBookmarkProjectionRequest): Promise<HuaweiBookmarkProjectionWire> {
    const startedAt = Date.now();
    const encodeStartedAt = Date.now();
    const throttle = new AiraSyncWorkThrottleService();
    const requestBuffer = await AiraHuaweiSpaceBookmarkTaskpoolTransferCodec.encodeProjectionRequest(request, throttle);
    // Every fact about the buffer must be captured here. setTransferList hands its ownership to the
    // worker, and the caller's copy is then detached, so reading even requestBuffer.byteLength
    // afterwards throws IsDetachedBuffer -- which would surface as an offload "failure" and make the
    // caller recompute the whole projection on its own thread.
    const requestBytes = requestBuffer.byteLength;
    const encodeMs = Date.now() - encodeStartedAt;
    if (requestBytes > AIRA_HUAWEI_BOOKMARK_TASKPOOL_BUDGET_BYTES) {
      throw new Error(
        `Huawei Bookmark TaskPool request exceeds the transfer budget: ${requestBytes}`
      );
    }
    const task = new taskpool.Task(
      'aira-huawei-bookmark-write-projection',
      buildHuaweiBookmarkProjectionPacked,
      requestBuffer
    );
    task.setTransferList([requestBuffer]);
    const outcome = await taskpool.execute(task, taskpool.Priority.LOW) as HuaweiBookmarkProjectionPackedOutcome;
    if (outcome === undefined || outcome.errorMessage.length > 0) {
      // Prefixed so a log read can tell a genuine worker failure from caller-side bookkeeping.
      throw new Error(
        outcome === undefined
          ? 'Huawei Bookmark TaskPool job returned no outcome.'
          : `Huawei Bookmark TaskPool worker failed: ${outcome.errorMessage}`
      );
    }
    const decodeStartedAt = Date.now();
    const projection = await AiraHuaweiSpaceBookmarkTaskpoolTransferCodec.decodeProjection(
      outcome.projectionBuffer, throttle);
    const decodeMs = Date.now() - decodeStartedAt;
    // Encoding and decoding now include time yielded to the browser. Report the
    // elapsed intervals and their waits separately. Logging must not trigger a rebuild.
    try {
      const yieldStats = throttle.takeYieldStats();
      AiraSyncJankProbe.endExtra(
        'huawei_bookmark_projection',
        startedAt,
        `path=taskpool computeMs=${outcome.computeMs} encodeMs=${encodeMs} decodeMs=${decodeMs} ${yieldStats}` +
          ` requestBytes=${requestBytes} chunks=${projection.chunks.length}` +
          ` indexes=${projection.indexes.length}`
      );
      hilog.info(
        HUAWEI_BOOKMARK_COMPUTE_LOG_DOMAIN,
        HUAWEI_BOOKMARK_COMPUTE_LOG_TAG,
        'G8 projection path=taskpool encodeMs=%{public}d computeMs=%{public}d decodeMs=%{public}d' +
          ' %{public}s wallMs=%{public}d requestBytes=%{public}d chunks=%{public}d indexes=%{public}d',
        encodeMs,
        outcome.computeMs,
        decodeMs,
        yieldStats,
        Date.now() - startedAt,
        requestBytes,
        projection.chunks.length,
        projection.indexes.length
      );
    } catch (_error) {
    }
    return projection;
  }
}
