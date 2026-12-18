import { AiraSyncSnapshotJson } from './AiraSyncSnapshotJson';
import { AiraSystemHttpRequest } from '../network/AiraSystemHttpRequest';
import { http } from '@kit.NetworkKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { AIRA_HOSTED_API_BASE_URL } from '../../common/config/AiraDistributionCapabilityOwner';
import {
  HISTORY_SYNC_BOOTSTRAP_PAGE_SIZE,
  HISTORY_SYNC_EXCHANGE_BATCH_SIZE,
  HistorySyncBootstrapKey,
  HistorySyncBootstrapResponse,
  HistorySyncChange,
  HistorySyncDeleteRange,
  HistorySyncExchangeResponse,
  HistorySyncMutation,
  HistorySyncMutationAcknowledgement,
  HistorySyncVisit
} from '../../common/models/HistorySyncModels';
import {
  AiraCloudBookmarkApiAuthProvider,
  RuntimeAiraCloudBookmarkApiAuthProvider
} from './AiraCloudBookmarkRemoteStore';

export const AIRA_CLOUD_HISTORY_SYNC_API_ENDPOINT: string = AIRA_HOSTED_API_BASE_URL + '/sync/v1/history';

const DOMAIN: number = 0x0000;
const TAG: string = 'AiraCloudHistory';
const HISTORY_API_TIMEOUT_MS: number = 45000;

export interface HistorySyncExchangeRequest {
  clientId: string;
  cursor: number;
  mutations: HistorySyncMutation[];
  pullLimit: number;
}

export interface HistorySyncBootstrapRequest {
  clientId: string;
  bootstrapHead?: number;
  afterUpdatedSeq?: number;
  afterVisitId?: string;
  pageLimit: number;
}

interface HistorySyncExchangeRequestBody {
  uid: string;
  source: string;
  clientId: string;
  cursor: number;
  mutations: HistorySyncMutation[];
  pullLimit: number;
}

interface HistorySyncBootstrapRequestBody {
  uid: string;
  source: string;
  clientId: string;
  pageLimit: number;
  bootstrapHead?: number;
  afterUpdatedSeq?: number;
  afterVisitId?: string;
}

export interface AiraCloudHistoryRemoteStore {
  exchange(request: HistorySyncExchangeRequest): Promise<HistorySyncExchangeResponse>;
  bootstrap(request: HistorySyncBootstrapRequest): Promise<HistorySyncBootstrapResponse>;
}

export interface AiraCloudHistoryApiHttpAdapter {
  post(url: string, body: Object, authorization: string, timeoutMs: number):
    Promise<Object | string | null | undefined>;
}

interface AiraCloudHistoryApiResponseBody {
  ok?: boolean;
  code?: string;
  message?: string;
  status?: number;
  retryAfterMs?: number;
  acknowledgements?: HistorySyncMutationAcknowledgement[];
  changes?: HistorySyncChange[];
  nextCursor?: number;
  headCursor?: number;
  hasMore?: boolean;
  bootstrapHead?: number;
  visits?: HistorySyncVisit[];
  deletedVisitIds?: string[];
  clearBefore?: number;
  deleteRanges?: HistorySyncDeleteRange[];
  nextKey?: HistorySyncBootstrapKey | null;
}

interface AiraCloudHistoryApiResponseEnvelope extends AiraCloudHistoryApiResponseBody {
  body?: Object | string;
}

function readHistoryRetryAfterMs(headers: Object): number {
  const name = Object.keys(headers).find((key: string): boolean => key.toLowerCase() === 'retry-after');
  if (name === undefined) {
    return 0;
  }
  const value = String((headers as Record<string, string>)[name]).trim();
  if (/^\d+$/.test(value)) {
    return Number(value) * 1000;
  }
  const date = Date.parse(value);
  return Number.isFinite(date) ? Math.max(0, date - Date.now()) : 0;
}

class NetworkAiraCloudHistoryApiHttpAdapter implements AiraCloudHistoryApiHttpAdapter {
  async post(
    url: string,
    body: Object,
    authorization: string,
    timeoutMs: number
  ): Promise<Object | string | null | undefined> {
    const request = new AiraSystemHttpRequest('cloud_history');
    try {
      const response = await request.request(url, {
        method: http.RequestMethod.POST,
        expectDataType: http.HttpDataType.STRING,
        connectTimeout: timeoutMs,
        readTimeout: timeoutMs,
        usingCache: false,
        header: {
          'Accept': 'application/json',
          'Authorization': authorization,
          'Content-Type': 'application/json; charset=utf-8',
          'User-Agent': 'AiraBrowser/1.0'
        },
        extraData: ((body as HistorySyncExchangeRequestBody).mutations?.length ?? 0) > 0
          ? await AiraSyncSnapshotJson.stringify(body) : JSON.stringify(body)
      });
      const retryAfterMs = readHistoryRetryAfterMs(response.header);
      const responseBody = response.result as string | Object;
      const failed = response.responseCode < 200 || response.responseCode >= 300;
      if (failed && (responseBody === undefined || responseBody === null || String(responseBody).trim().length === 0)) {
        return {
          ok: false,
          code: 'http_error',
          message: `Aira 云历史记录同步请求失败（${response.responseCode}）。`,
          status: response.responseCode,
          retryAfterMs: retryAfterMs
        } as AiraCloudHistoryApiResponseBody;
      }
      if (failed || retryAfterMs > 0) {
        return {
          body: responseBody, status: response.responseCode, retryAfterMs: retryAfterMs
        } as AiraCloudHistoryApiResponseEnvelope;
      }
      return responseBody;
    } finally {
      request.destroy();
    }
  }
}

export class HistorySyncRemoteError extends Error {
  readonly code: string;
  readonly status: number;
  readonly retryAfterMs: number;

  constructor(code: string, message: string, status: number = 0, retryAfterMs: number = 0) {
    super(message);
    this.code = code;
    this.retryAfterMs = retryAfterMs;
    this.status = Number.isFinite(status) ? Math.max(0, Math.floor(status)) : 0;
  }
}

export class NetworkAiraCloudHistoryRemoteStore implements AiraCloudHistoryRemoteStore {
  private endpoint: string;
  private uid: string;
  private authProvider: AiraCloudBookmarkApiAuthProvider;
  private adapter: AiraCloudHistoryApiHttpAdapter;

  constructor(
    endpoint: string,
    uid: string,
    authProvider?: AiraCloudBookmarkApiAuthProvider,
    adapter?: AiraCloudHistoryApiHttpAdapter
  ) {
    this.endpoint = endpoint.trim().replace(/\/+$/, '');
    this.uid = uid.trim();
    this.authProvider = authProvider ?? new RuntimeAiraCloudBookmarkApiAuthProvider();
    this.adapter = adapter ?? new NetworkAiraCloudHistoryApiHttpAdapter();
  }

  async exchange(request: HistorySyncExchangeRequest): Promise<HistorySyncExchangeResponse> {
    this.assertConfigured(request.clientId);
    const body: HistorySyncExchangeRequestBody = {
      uid: this.uid,
      source: 'app_history_sync',
      clientId: request.clientId,
      cursor: Math.max(0, Math.floor(request.cursor)),
      mutations: request.mutations,
      pullLimit: Math.min(
        HISTORY_SYNC_EXCHANGE_BATCH_SIZE,
        Math.max(1, Math.floor(request.pullLimit))
      )
    };
    const response = await this.post('/exchange', body);
    const acknowledgements = response.acknowledgements;
    const changes = response.changes;
    if (!Array.isArray(acknowledgements) || !Array.isArray(changes) || typeof response.hasMore !== 'boolean') {
      throw new HistorySyncRemoteError('invalid_history_exchange', 'Aira 云返回的历史记录增量不完整。');
    }
    // A stale receipt must never acknowledge a newer mutation still waiting
    // in another batch. Only receipts for this exact request can be committed.
    const submitted = new Set<string>(body.mutations.map((mutation: HistorySyncMutation): string => mutation.mutationId));
    for (const receipt of acknowledgements) {
      if (!receipt || !submitted.delete(receipt.mutationId)) {
        throw new HistorySyncRemoteError('invalid_history_exchange', 'Aira 云返回的历史记录回执无效。');
      }
    }
    const nextCursor = this.requireNonNegativeInteger(response.nextCursor, 'nextCursor');
    const headCursor = this.requireNonNegativeInteger(response.headCursor, 'headCursor');
    if (nextCursor < body.cursor || nextCursor > headCursor || (response.hasMore && nextCursor === body.cursor)) {
      throw new HistorySyncRemoteError('invalid_history_exchange', 'Aira 云返回的历史记录增量位置无效。');
    }
    return {
      acknowledgements: acknowledgements,
      changes: changes,
      nextCursor: nextCursor,
      headCursor: headCursor,
      hasMore: response.hasMore
    };
  }

  async bootstrap(request: HistorySyncBootstrapRequest): Promise<HistorySyncBootstrapResponse> {
    this.assertConfigured(request.clientId);
    const body: HistorySyncBootstrapRequestBody = {
      uid: this.uid,
      source: 'app_history_sync',
      clientId: request.clientId,
      pageLimit: Math.min(
        HISTORY_SYNC_BOOTSTRAP_PAGE_SIZE,
        Math.max(1, Math.floor(request.pageLimit))
      )
    };
    if (request.bootstrapHead !== undefined && request.bootstrapHead > 0) {
      body.bootstrapHead = Math.floor(request.bootstrapHead);
    }
    if (request.afterUpdatedSeq !== undefined && request.afterUpdatedSeq > 0) {
      body.afterUpdatedSeq = Math.floor(request.afterUpdatedSeq);
      body.afterVisitId = request.afterVisitId ?? '';
    }
    const response = await this.post('/bootstrap', body);
    const visits = response.visits;
    const deletedVisitIds = response.deletedVisitIds;
    const deleteRanges = response.deleteRanges;
    if (!Array.isArray(visits) || !Array.isArray(deletedVisitIds) || !Array.isArray(deleteRanges) ||
      typeof response.hasMore !== 'boolean') {
      throw new HistorySyncRemoteError('invalid_history_bootstrap', 'Aira 云返回的历史记录初始化数据不完整。');
    }
    const bootstrapHead = this.requireNonNegativeInteger(response.bootstrapHead, 'bootstrapHead');
    const headCursor = this.requireNonNegativeInteger(response.headCursor, 'headCursor');
    const nextKey = response.nextKey ?? undefined;
    if (bootstrapHead > headCursor || (body.bootstrapHead !== undefined && bootstrapHead !== body.bootstrapHead) ||
      (response.hasMore && (nextKey === undefined || typeof nextKey.visitId !== 'string' ||
        nextKey.visitId.trim().length <= 0 || !Number.isSafeInteger(nextKey.updatedSeq) ||
        nextKey.updatedSeq <= 0 || nextKey.updatedSeq > bootstrapHead ||
        (nextKey.updatedSeq === body.afterUpdatedSeq && nextKey.visitId === body.afterVisitId)))) {
      throw new HistorySyncRemoteError('invalid_history_bootstrap', 'Aira 云返回的历史记录分页位置无效。');
    }
    return {
      bootstrapHead: bootstrapHead,
      headCursor: headCursor,
      visits: visits,
      deletedVisitIds: deletedVisitIds,
      clearBefore: this.requireNonNegativeInteger(response.clearBefore, 'clearBefore'),
      deleteRanges: deleteRanges,
      nextKey: nextKey,
      hasMore: response.hasMore
    };
  }

  private async post(path: string, body: Object): Promise<AiraCloudHistoryApiResponseBody> {
    try {
      return await this.performPost(path, body, false);
    } catch (error) {
      if (error instanceof HistorySyncRemoteError && error.status === 401) {
        hilog.warn(
          DOMAIN,
          TAG,
          'access token rejected path=%{public}s uid=%{public}s, refreshing token and retrying once',
          path,
          this.maskUid(this.uid)
        );
        return await this.performPost(path, body, true);
      }
      throw this.resolveRethrownError(error);
    }
  }

  /** ArkTS rejects throwing the untyped catch value, so keep the original error when it already is one. */
  private resolveRethrownError(error: Object | Error | undefined | null): Error {
    if (error instanceof Error) {
      return error;
    }
    return new Error(error === undefined || error === null ? 'unknown' : JSON.stringify(error));
  }

  private async performPost(
    path: string,
    body: Object,
    forceRefresh: boolean
  ): Promise<AiraCloudHistoryApiResponseBody> {
    const authorization = await this.authProvider.getAuthorizationHeader(this.uid, forceRefresh);
    try {
      const value = await this.adapter.post(
        `${this.endpoint}${path}`,
        body,
        authorization,
        HISTORY_API_TIMEOUT_MS
      );
      const response = await this.parseResponseValue(value);
      if (response.ok !== true) {
        throw new HistorySyncRemoteError(
          (response.code ?? 'history_sync_failed').trim(),
          response.message ?? 'Aira 云历史记录同步暂时失败。',
          response.status ?? 0,
          response.retryAfterMs ?? 0
        );
      }
      return response;
    } catch (error) {
      const normalizedError = error instanceof Error
        ? error
        : new HistorySyncRemoteError('history_sync_failed', JSON.stringify(error));
      const message = normalizedError.message;
      hilog.error(
        DOMAIN,
        TAG,
        'request failed path=%{public}s uid=%{public}s error=%{public}s',
        path,
        this.maskUid(this.uid),
        message
      );
      throw normalizedError;
    }
  }

  private async parseResponseValue(value: Object | string | null | undefined): Promise<AiraCloudHistoryApiResponseBody> {
    if (value === undefined || value === null) {
      return {
        ok: false,
        code: 'empty_response',
        message: 'Aira 云历史记录同步没有返回结果。'
      };
    }
    if (typeof value === 'string') {
      try {
        return await this.parseResponseObject(await AiraSyncSnapshotJson.parse<Object>(value));
      } catch (_error) {
        return {
          ok: false,
          code: 'invalid_response',
          message: 'Aira 云历史记录同步返回的 JSON 无法解析。'
        };
      }
    }
    return this.parseResponseObject(value);
  }

  private async parseResponseObject(value: Object): Promise<AiraCloudHistoryApiResponseBody> {
    if (value === null || typeof value !== 'object' || Array.isArray(value)) {
      return { ok: false, code: 'invalid_response', message: 'Aira 云历史记录同步返回的数据无效。' };
    }
    const raw = value as AiraCloudHistoryApiResponseEnvelope;
    if (raw.body !== undefined && raw.body !== null) {
      const payload = await this.parseResponseValue(raw.body);
      if (raw.status !== undefined && (raw.status < 200 || raw.status >= 300)) {
        payload.ok = false;
        payload.status = raw.status === 401 || raw.status === 429 ? raw.status : (payload.status ?? raw.status);
      }
      if (raw.retryAfterMs !== undefined) {
        payload.retryAfterMs = raw.retryAfterMs;
      }
      return payload;
    }
    return raw;
  }

  private assertConfigured(clientId: string): void {
    if (this.endpoint.length <= 0) {
      throw new HistorySyncRemoteError('history_endpoint_missing', 'Aira 云历史记录同步地址未配置。');
    }
    if (this.uid.length <= 0) {
      throw new HistorySyncRemoteError('history_account_missing', '请先登录华为账号再同步历史记录。');
    }
    if (!/^[A-Za-z0-9._-]{1,160}$/.test(clientId.trim())) {
      throw new HistorySyncRemoteError('history_client_invalid', '本机历史记录同步标识无效。');
    }
  }

  private requireNonNegativeInteger(value: number | undefined, field: string): number {
    if (typeof value !== 'number' || !Number.isSafeInteger(value) || value < 0) {
      throw new HistorySyncRemoteError('invalid_history_response', `Aira 云返回的 ${field} 无效。`);
    }
    return value;
  }

  private maskUid(uid: string): string {
    const normalized = uid.trim();
    if (normalized.length <= 8) {
      return normalized;
    }
    return `${normalized.slice(0, 4)}...${normalized.slice(normalized.length - 4)}`;
  }
}

export function createAiraCloudHistoryRemoteStore(uid: string): AiraCloudHistoryRemoteStore {
  return new NetworkAiraCloudHistoryRemoteStore(AIRA_CLOUD_HISTORY_SYNC_API_ENDPOINT, uid);
}
