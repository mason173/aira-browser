import {
  AIRA_CLOUD_BOOKMARK_SYNC_PROTOCOL_ID,
  AiraBookmarkHistoryDescriptor,
  AiraSyncSnapshot
} from '../../common/models/AiraSyncModels';
import { AiraBookmarkSnapshotValidationService } from './AiraBookmarkSnapshotValidationService';
import { AiraBookmarkTombstoneLifecycleService } from './AiraBookmarkTombstoneLifecycleService';

export const BOOKMARK_WEBDAV_FILE_VERSION: number = 2;

export interface AiraWebdavBookmarkHeader {
  version: number;
  history: AiraBookmarkHistoryDescriptor;
  commitId: string;
  parentCommitId: string | null;
  deviceId: string;
  createdAt: string;
}

export interface AiraWebdavBookmarkSnapshotFile extends AiraWebdavBookmarkHeader {
  snapshot: AiraSyncSnapshot;
}

export interface AiraCloudBookmarkApiResponseBody {
  ok?: boolean;
  code?: string;
  message?: string;
  protocol?: string;
  status?: number;
  snapshot?: AiraSyncSnapshot | null;
  history?: AiraBookmarkHistoryDescriptor | null;
  commitId?: string | null;
  updatedAt?: number;
  bookmarkFolders?: number;
  bookmarkItems?: number;
  writtenAt?: string;
}

export interface AiraCloudBookmarkApiResponseEnvelope extends AiraCloudBookmarkApiResponseBody {
  body?: Object | string;
}

export interface AiraPreparedBookmarkSnapshot {
  history: AiraBookmarkHistoryDescriptor;
  json: string;
}

// The worker and the inline fallback share the exact same wire and history checks.
// No transport, preferences or account access belongs in either direction of this codec.
export class AiraBookmarkRemoteSnapshotCodec {
  private readonly validation: AiraBookmarkSnapshotValidationService = new AiraBookmarkSnapshotValidationService();
  private readonly lifecycle: AiraBookmarkTombstoneLifecycleService = new AiraBookmarkTombstoneLifecycleService();

  private validate(snapshot: AiraSyncSnapshot, history: AiraBookmarkHistoryDescriptor,
    source: string): AiraBookmarkHistoryDescriptor {
    this.validation.validate(snapshot, source);
    const normalized = this.lifecycle.validateHistory(history, source + '书签墓碑历史纪元');
    this.lifecycle.assertSnapshotWithinHistory(snapshot, normalized, source);
    return normalized;
  }

  prepareWrite(snapshot: AiraSyncSnapshot, history: AiraBookmarkHistoryDescriptor,
    source: string): AiraPreparedBookmarkSnapshot {
    const normalized = this.validate(snapshot, history, source);
    return { history: normalized, json: JSON.stringify(snapshot) };
  }

  // The live WebDAV parent isn't known until the preflight GET. Only serialize the small,
  // typed header here. The final field is always the JSON object produced by prepareWrite.
  static withSnapshot(header: AiraWebdavBookmarkHeader | AiraCloudBookmarkWriteHeader,
    prepared: AiraPreparedBookmarkSnapshot): string {
    return JSON.stringify(header).slice(0, -1) + ',"snapshot":' + prepared.json + '}';
  }

  readWebdav(payload: string): AiraWebdavBookmarkSnapshotFile {
    let file: AiraWebdavBookmarkSnapshotFile;
    try {
      file = JSON.parse(payload) as AiraWebdavBookmarkSnapshotFile;
    } catch (_error) {
      throw new Error('WebDAV 书签同步快照无法解析。');
    }
    if (file === null || typeof file !== 'object' || Array.isArray(file) ||
      file.version !== BOOKMARK_WEBDAV_FILE_VERSION || !this.isNonEmptyString(file.commitId) ||
      (file.parentCommitId !== null && !this.isNonEmptyString(file.parentCommitId)) ||
      !this.isNonEmptyString(file.deviceId) || !this.isNonEmptyString(file.createdAt)) {
      throw new Error('WebDAV 书签同步快照格式无效。');
    }
    try {
      file.history = this.validate(file.snapshot, file.history, 'WebDAV ');
    } catch (_error) {
      throw new Error('WebDAV 书签同步快照格式无效。');
    }
    if (file.snapshot.meta.deviceId !== file.deviceId) {
      throw new Error('WebDAV 书签同步快照格式无效。');
    }
    return file;
  }

  private isNonEmptyString(value: string | undefined): boolean {
    return typeof value === 'string' && value.trim().length > 0;
  }

  readCloud(value: Object | string | null | undefined): AiraCloudBookmarkApiResponseBody {
    const response = this.parseCloudResponse(value);
    // Preserve protocol and structured HTTP/401 errors before inspecting any attached state.
    if (response.ok !== true || response.protocol !== AIRA_CLOUD_BOOKMARK_SYNC_PROTOCOL_ID) {
      return response;
    }
    const commitId = `${response.commitId ?? ''}`.trim();
    const snapshot = response.snapshot ?? null;
    const history = response.history ?? null;
    if ((commitId.length <= 0) !== (snapshot === null) ||
      (snapshot === null) !== (history === null)) {
      throw new Error('Aira 云书签同步状态不完整。');
    }
    return {
      ok: true, protocol: response.protocol,
      commitId: commitId.length > 0 ? commitId : null,
      history: snapshot !== null && history !== null ? this.validate(snapshot, history, 'Aira 云') : null,
      snapshot: snapshot
    };
  }

  parseCloudResponse(value: Object | string | null | undefined): AiraCloudBookmarkApiResponseBody {
    if (value === undefined || value === null) {
      return { ok: false, code: 'empty_response', message: 'Aira 云同步服务没有返回结果。' };
    }
    if (typeof value === 'string') {
      try {
        return this.parseResponseObject(JSON.parse(value) as Object);
      } catch (_error) {
        return { ok: false, code: 'invalid_response', message: 'Aira 云同步服务返回的 JSON 无法解析。' };
      }
    }
    return this.parseResponseObject(value);
  }

  private parseResponseObject(value: Object): AiraCloudBookmarkApiResponseBody {
    const raw = value as AiraCloudBookmarkApiResponseEnvelope;
    if (typeof raw.body === 'string') {
      try {
        return JSON.parse(raw.body) as AiraCloudBookmarkApiResponseBody;
      } catch (_error) {
        return { ok: false, code: 'invalid_response_body', message: 'Aira 云同步服务返回的 body 无法解析。' };
      }
    }
    if (raw.body !== undefined && raw.body !== null && typeof raw.body === 'object') {
      return raw.body as AiraCloudBookmarkApiResponseBody;
    }
    return raw;
  }
}

export interface AiraCloudBookmarkWriteHeader {
  uid: string;
  source: string;
  protocol: string;
  deviceId: string;
  parentCommitId: string | null;
  createdAt: string;
  history: AiraBookmarkHistoryDescriptor;
}
