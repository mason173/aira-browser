import { BookmarkFrameReader, BookmarkFrameWriter } from './AiraBookmarkTransferFrames';
import { AiraSyncCooperativeThrottle } from './AiraSyncWorkThrottleService';
import {
  AiraBookmarkHistoryDescriptor,
  AiraSyncSnapshot
} from '../../common/models/AiraSyncModels';

/**
 * Transfer framing for Huawei Space bookmark work that runs on TaskPool.
 *
 * Deliberately imports no relationalStore: this module is loaded inside the concurrent worker, and
 * only the pure codec half of a Huawei bookmark sync belongs there. The block codec
 * (`HuaweiSpaceBookmarkBlockCodec`) is constructed inside the worker by the executor, and the RDB
 * repository is never handed across the thread boundary.
 */

interface HuaweiProjectionHeader {
  storageEpoch: number;
  commitId: string;
  parentCommitIds: string[];
  history: AiraBookmarkHistoryDescriptor;
  deviceId: string;
  generatedAt: string;
  updatedAt: number;
}

export interface HuaweiBookmarkProjectionRequest extends HuaweiProjectionHeader {
  snapshot: AiraSyncSnapshot;
}

export interface HuaweiBookmarkBlockWire {
  id: string;
  encoded: string;
}

/**
 * What a write needs once the projection is built, without the parsed chunk/index/record graphs the
 * builder also produces. Kept narrow on purpose: it is both the TaskPool return shape and the shape
 * the RDB write consumes, so neither side has to reconstruct fields it never reads.
 */
export interface HuaweiBookmarkProjectionWire {
  commitId: string;
  storageEpoch: number;
  deviceId: string;
  updatedAt: number;
  manifestJson: string;
  chunks: HuaweiBookmarkBlockWire[];
  indexes: HuaweiBookmarkBlockWire[];
}

/**
 * A sink for projection work. The repository holds one when a TaskPool executor has been injected and
 * otherwise builds the projection itself, so an unavailable task pool degrades to the previous
 * behaviour instead of failing the write.
 */
export interface HuaweiBookmarkProjectionOffload {
  // A successful projection includes full validation of the worker's input.
  buildWriteProjection(request: HuaweiBookmarkProjectionRequest): Promise<HuaweiBookmarkProjectionWire>;
  validateMaterializedSnapshot(snapshot: AiraSyncSnapshot): Promise<void>;
}

export class AiraHuaweiSpaceBookmarkTaskpoolTransferCodec {
  static async encodeProjectionRequest(request: HuaweiBookmarkProjectionRequest,
    throttle: AiraSyncCooperativeThrottle): Promise<ArrayBuffer> {
    const writer = new BookmarkFrameWriter();
    const header: HuaweiProjectionHeader = {
      storageEpoch: request.storageEpoch, commitId: request.commitId, parentCommitIds: request.parentCommitIds,
      history: request.history, deviceId: request.deviceId, generatedAt: request.generatedAt, updatedAt: request.updatedAt
    };
    writer.header(header);
    writer.snapshot(request.snapshot);
    return writer.packCooperatively(throttle);
  }

  static decodeProjectionRequest(buffer: ArrayBuffer): HuaweiBookmarkProjectionRequest {
    const reader = new BookmarkFrameReader(buffer);
    const request = reader.read<HuaweiBookmarkProjectionRequest>();
    if (!Array.isArray(request.parentCommitIds)) {
      throw new Error('Huawei Bookmark TaskPool projection request is invalid.');
    }
    request.snapshot = reader.snapshot();
    reader.unpack();
    return request;
  }

  static encodeProjection(projection: HuaweiBookmarkProjectionWire): ArrayBuffer {
    const writer = new BookmarkFrameWriter();
    const header: HuaweiBookmarkProjectionWire = {
      commitId: projection.commitId, storageEpoch: projection.storageEpoch, deviceId: projection.deviceId,
      updatedAt: projection.updatedAt, manifestJson: projection.manifestJson, chunks: [], indexes: []
    };
    writer.header(header);
    writer.list(projection.chunks, 1);
    writer.list(projection.indexes, 1);
    return writer.pack();
  }

  static async decodeProjection(buffer: ArrayBuffer,
    throttle: AiraSyncCooperativeThrottle): Promise<HuaweiBookmarkProjectionWire> {
    const reader = new BookmarkFrameReader(buffer);
    const projection = reader.read<HuaweiBookmarkProjectionWire>();
    if (typeof projection.manifestJson !== 'string') {
      throw new Error('Huawei Bookmark TaskPool projection result is invalid.');
    }
    reader.list(projection.chunks);
    reader.list(projection.indexes);
    await reader.unpackCooperatively(throttle);
    return projection;
  }
}
