import { taskpool, util } from '@kit.ArkTS';
import {
  AIRA_CLOUD_BOOKMARK_SYNC_PROTOCOL_ID,
  AiraBookmarkHistoryDescriptor,
  AiraSyncWriteStateParams
} from '../../common/models/AiraSyncModels';
import {
  AiraBookmarkRemoteSnapshotCodec,
  AiraCloudBookmarkApiResponseBody,
  AiraCloudBookmarkApiResponseEnvelope,
  AiraPreparedBookmarkSnapshot,
  AiraWebdavBookmarkHeader,
  AiraWebdavBookmarkSnapshotFile
} from './AiraBookmarkRemoteSnapshotCodec';
import { AiraBookmarkSnapshotValidationService } from './AiraBookmarkSnapshotValidationService';
import {
  AiraBookmarkTaskpoolTransferCodec,
  estimateBookmarkSnapshotTransferBytes
} from './AiraBookmarkTaskpoolTransferCodec';
import { AiraSyncWorkThrottleService } from './AiraSyncWorkThrottleService';

const SMALL_SNAPSHOT: number = 64 * 1024;
const TRANSFER_BUDGET_BYTES: number = 16 * 1024 * 1024;
const TEXT_SLICE: number = 32 * 1024;
type ReadKind = 'webdav' | 'cloud' | 'cloud-body';

interface ReadResult {
  webdav?: AiraWebdavBookmarkHeader;
  cloud?: AiraCloudBookmarkApiResponseBody;
  buffer?: ArrayBuffer;
  error?: string;
}

interface WriteResult {
  history?: AiraBookmarkHistoryDescriptor;
  bytes?: Uint8Array;
  error?: string;
}

@Concurrent
function readBookmarkFile(buffer: ArrayBuffer, kind: ReadKind): ReadResult {
  const codec = new AiraBookmarkRemoteSnapshotCodec();
  const text = util.TextDecoder.create('utf-8', { ignoreBOM: true }).decodeToString(new Uint8Array(buffer));
  if (kind === 'webdav') {
    let file: AiraWebdavBookmarkSnapshotFile;
    try {
      file = codec.readWebdav(text);
    } catch (error) {
      return { error: (error as Error).message };
    }
    return {
      webdav: { version: file.version, history: file.history, commitId: file.commitId,
        parentCommitId: file.parentCommitId, deviceId: file.deviceId, createdAt: file.createdAt },
      buffer: AiraBookmarkTaskpoolTransferCodec.encodeSnapshot(file.snapshot)
    };
  }
  let response: AiraCloudBookmarkApiResponseBody;
  try {
    const envelope: AiraCloudBookmarkApiResponseEnvelope = { body: text };
    response = codec.readCloud(kind === 'cloud-body' ? envelope : text);
  } catch (error) {
    return { error: (error as Error).message };
  }
  // Never return a provider-supplied object graph (including unknown wrapper fields) by clone.
  const header: AiraCloudBookmarkApiResponseBody = {
    ok: response.ok, code: response.code, message: response.message, protocol: response.protocol,
    status: response.status
  };
  if (response.ok !== true || response.protocol !== AIRA_CLOUD_BOOKMARK_SYNC_PROTOCOL_ID) {
    return { cloud: header };
  }
  header.commitId = response.commitId;
  header.history = response.history;
  return {
    cloud: header,
    buffer: AiraBookmarkTaskpoolTransferCodec.encodeOptionalSnapshot(response.snapshot ?? null)
  };
}

@Concurrent
function prepareBookmarkFile(buffer: ArrayBuffer, history: AiraBookmarkHistoryDescriptor, source: string): WriteResult {
  const snapshot = AiraBookmarkTaskpoolTransferCodec.decodeSnapshot(buffer);
  let result: AiraPreparedBookmarkSnapshot;
  try {
    result = new AiraBookmarkRemoteSnapshotCodec().prepareWrite(snapshot, history, source);
  } catch (error) {
    return { error: (error as Error).message };
  }
  return { history: result.history, bytes: util.TextEncoder.create('utf-8').encodeInto(result.json) };
}

// The network adapter supplies and consumes strings. Cross TaskPool with only transferable bytes
// and a small header. Convert text in slices, and use the same framed trees as the merge worker.
export class AiraBookmarkRemoteSnapshotExecutor {
  readonly codec: AiraBookmarkRemoteSnapshotCodec = new AiraBookmarkRemoteSnapshotCodec();

  async readWebdav(payload: string): Promise<AiraWebdavBookmarkSnapshotFile> {
    const result = await this.read(payload, 'webdav');
    if (result?.webdav !== undefined && result.buffer !== undefined) {
      const file = result.webdav as AiraWebdavBookmarkSnapshotFile;
      file.snapshot = await AiraBookmarkTaskpoolTransferCodec.decodeSnapshotCooperatively(
        result.buffer, new AiraSyncWorkThrottleService());
      return file;
    }
    return this.codec.readWebdav(payload);
  }

  async readCloud(value: Object | string | null | undefined): Promise<AiraCloudBookmarkApiResponseBody> {
    const wrapped = value as AiraCloudBookmarkApiResponseEnvelope | null | undefined;
    const text = typeof value === 'string' ? value : wrapped?.body;
    if (typeof text === 'string') {
      const result = await this.read(text, typeof value === 'string' ? 'cloud' : 'cloud-body');
      if (result?.cloud !== undefined) {
        if (result.buffer !== undefined && result.buffer.byteLength > 0) {
          result.cloud.snapshot = await AiraBookmarkTaskpoolTransferCodec.decodeSnapshotCooperatively(
            result.buffer, new AiraSyncWorkThrottleService());
        }
        return result.cloud;
      }
    }
    return this.codec.readCloud(value);
  }

  private async read(payload: string, kind: ReadKind): Promise<ReadResult | undefined> {
    if (payload.length < SMALL_SNAPSHOT || payload.length > TRANSFER_BUDGET_BYTES) {
      return undefined;
    }
    let result: ReadResult;
    try {
      const buffer = await this.encodeText(payload);
      if (buffer === undefined) {
        return undefined;
      }
      const task = new taskpool.Task('aira-bookmark-file-read', readBookmarkFile, buffer, kind);
      task.setTransferList([buffer]);
      result = await taskpool.execute(task, taskpool.Priority.LOW) as ReadResult;
    } catch (_error) {
      return undefined;
    }
    // A bad document is a definitive failure, not a reason to parse it again on the UI thread.
    if (result.error !== undefined) {
      throw new Error(result.error);
    }
    return result;
  }

  async prepareWrite(params: AiraSyncWriteStateParams, source: string): Promise<AiraPreparedBookmarkSnapshot> {
    // Frame headers rebuild the array containers. Check them before transfer so a malformed
    // container can never become a valid empty tree in the worker.
    new AiraBookmarkSnapshotValidationService().validateStructure(params.snapshot, source);
    const result = await this.write(params, source);
    if (result?.error !== undefined) {
      throw new Error(result.error);
    }
    if (result?.history !== undefined && result.bytes !== undefined) {
      return { history: result.history, json: await this.decodeText(result.bytes) };
    }
    return this.codec.prepareWrite(params.snapshot, params.history, source);
  }

  private async write(params: AiraSyncWriteStateParams, source: string): Promise<WriteResult | undefined> {
    try {
      const throttle = new AiraSyncWorkThrottleService();
      const estimate = await estimateBookmarkSnapshotTransferBytes(params.snapshot, throttle);
      // The estimate counts ASCII URLs at three bytes per character. Use it
      // only for small trees and enforce the upper limit on the actual frames.
      if (estimate < SMALL_SNAPSHOT) {
        return undefined;
      }
      const buffer = await AiraBookmarkTaskpoolTransferCodec.encodeSnapshotCooperatively(
        params.snapshot, throttle, TRANSFER_BUDGET_BYTES);
      const task = new taskpool.Task('aira-bookmark-file-write', prepareBookmarkFile, buffer, params.history, source);
      task.setTransferList([buffer]);
      return await taskpool.execute(task, taskpool.Priority.LOW) as WriteResult;
    } catch (_error) {
      // Also covers malformed rows that could not be framed. The canonical inline validator
      // must still run, with the original data, before any network side effect.
      return undefined;
    }
  }

  private async encodeText(text: string): Promise<ArrayBuffer | undefined> {
    const encoder = util.TextEncoder.create('utf-8');
    const throttle = new AiraSyncWorkThrottleService();
    const parts: Uint8Array[] = [];
    let length = 0;
    let start = 0;
    while (start < text.length) {
      let end = Math.min(text.length, start + TEXT_SLICE);
      const tail = text.charCodeAt(end - 1);
      if (end < text.length && tail >= 0xd800 && tail <= 0xdbff) {
        end--;
      }
      const bytes = encoder.encodeInto(text.slice(start, end));
      length += bytes.byteLength;
      if (length > TRANSFER_BUDGET_BYTES) {
        return undefined;
      }
      parts.push(bytes);
      start = end;
      await throttle.afterBatchItem(parts.length);
    }
    const output = new Uint8Array(length);
    let offset = 0;
    for (let i = 0; i < parts.length; i++) {
      output.set(parts[i], offset);
      offset += parts[i].byteLength;
      await throttle.afterBatchItem(i + 1);
    }
    return output.buffer;
  }

  private async decodeText(bytes: Uint8Array): Promise<string> {
    const decoder = util.TextDecoder.create('utf-8', { ignoreBOM: true });
    const throttle = new AiraSyncWorkThrottleService();
    const parts: string[] = [];
    for (let start = 0; start < bytes.byteLength; start += TEXT_SLICE) {
      const end = Math.min(start + TEXT_SLICE, bytes.byteLength);
      parts.push(decoder.decodeToString(bytes.subarray(start, end), { stream: end < bytes.byteLength }));
      await throttle.afterBatchItem(parts.length);
    }
    return parts.join('');
  }
}
