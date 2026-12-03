import { AiraSystemHttpRequest } from '../network/AiraSystemHttpRequest';
import { http } from '@kit.NetworkKit';
import { resolveAppResourceText } from '../../core/resources/AppResourceText';
import {
  AIRA_DISTRIBUTION_CAPABILITY_OWNER,
  AIRA_HOSTED_API_BASE_URL
} from '../../common/config/AiraDistributionCapabilityOwner';
import { HuaweiAccountSyncAuthService } from '../sync/HuaweiAccountSyncAuthService';

const AIRA_PHONE_PAGE_PUSH_ENDPOINT: string = AIRA_HOSTED_API_BASE_URL + '/phone-page-push/enqueue';
const AIRA_PHONE_PAGE_PUSH_TIMEOUT_MS: number = 30000;

export interface AiraPhonePagePushRequestBody {
  uid?: string;
  url: string;
  originalUrl: string;
  desktopUrl?: string;
  title: string;
  source: string;
  authToken?: string;
}

export interface AiraPhonePagePushTaskResponse {
  taskId?: string;
  url?: string;
  originalUrl?: string;
  desktopUrl?: string;
  title?: string;
  source?: string;
  status?: string;
  createdAt?: number;
  updatedAt?: number;
  expiresAt?: number;
  deliveredAt?: number;
  openedAt?: number;
  ackedAt?: number;
}

export interface AiraPhonePagePushResponseBody {
  ok?: boolean;
  code?: string;
  message?: string;
  version?: string;
  uidSuffix?: string;
  membershipPlan?: string;
  duplicate?: boolean;
  deliveryCount?: number;
  task?: AiraPhonePagePushTaskResponse;
}

export interface AiraPhonePagePushHttpAdapter {
  post(
    url: string,
    body: Object,
    timeoutMs: number,
    authorizationHeader?: string
  ): Promise<Object | string | null | undefined>;
}

class NetworkAiraPhonePagePushHttpAdapter implements AiraPhonePagePushHttpAdapter {
  async post(
    url: string,
    body: Object,
    timeoutMs: number,
    authorizationHeader?: string
  ): Promise<Object | string | null | undefined> {
    const request = new AiraSystemHttpRequest('page_push');
    try {
      const headers: Record<string, string> = {
        'Accept': 'application/json',
        'Content-Type': 'application/json; charset=utf-8',
        'User-Agent': 'AiraBrowser/1.0'
      };
      const normalizedAuthorizationHeader = authorizationHeader?.trim() ?? '';
      if (normalizedAuthorizationHeader.length > 0) {
        headers.Authorization = normalizedAuthorizationHeader;
      }
      const response = await request.request(url, {
        method: http.RequestMethod.POST,
        expectDataType: http.HttpDataType.STRING,
        connectTimeout: timeoutMs,
        readTimeout: timeoutMs,
        usingCache: false,
        header: headers,
        extraData: JSON.stringify(body)
      });
      if (response.responseCode < 200 || response.responseCode >= 300) {
        if (typeof response.result === 'string' || typeof response.result === 'object') {
          return response.result as string | Object | null | undefined;
        }
        const errorResponse: AiraPhonePagePushResponseBody = {
          ok: false,
          code: 'http_error',
          message: resolveAppResourceText($r('app.string.page_push_http_failed', response.responseCode))
        };
        return errorResponse;
      }
      return response.result as string | Object | null | undefined;
    } finally {
      request.destroy();
    }
  }
}

export class AiraPhonePagePushFunctionService {
  private adapter: AiraPhonePagePushHttpAdapter;
  private authService: HuaweiAccountSyncAuthService;

  constructor(adapter?: AiraPhonePagePushHttpAdapter, authService?: HuaweiAccountSyncAuthService) {
    this.adapter = adapter ?? new NetworkAiraPhonePagePushHttpAdapter();
    this.authService = authService ?? new HuaweiAccountSyncAuthService();
  }

  async enqueue(uid: string, url: string, title: string, desktopUrl: string = ''): Promise<AiraPhonePagePushResponseBody> {
    if (!AIRA_DISTRIBUTION_CAPABILITY_OWNER.isAvailable('aira_cloud')) {
      return {
        ok: false,
        code: 'distribution_unavailable',
        message: AIRA_DISTRIBUTION_CAPABILITY_OWNER.resolveUnavailableReason('aira_cloud')
      };
    }
    const normalizedUid = uid.trim();
    const normalizedUrl = url.trim();
    if (normalizedUid.length <= 0) {
      return {
        ok: false,
        code: 'missing_uid',
        message: resolveAppResourceText($r('app.string.page_push_sign_in_first'))
      };
    }
    if (!this.isHttpUrl(normalizedUrl)) {
      return {
        ok: false,
        code: 'invalid_url',
        message: resolveAppResourceText($r('app.string.browser_browser_phone_page_push_coordinator_004'))
      };
    }
    const normalizedDesktopUrl = this.isHttpUrl(desktopUrl) && desktopUrl.trim() !== normalizedUrl
      ? desktopUrl.trim()
      : '';
    const body: AiraPhonePagePushRequestBody = {
      uid: normalizedUid,
      url: normalizedDesktopUrl.length > 0 ? normalizedDesktopUrl : normalizedUrl,
      originalUrl: normalizedUrl,
      title: title.trim(),
      source: 'harmonyos_app'
    };
    if (normalizedDesktopUrl.length > 0) {
      body.desktopUrl = normalizedDesktopUrl;
    }
    try {
      const token = await this.authService.getCurrentAccessTokenForUid(normalizedUid, true);
      if (token.length > 0) {
        body.authToken = token;
      }
    } catch (_error) {
      return {
        ok: false,
        code: 'auth_token_required',
        message: resolveAppResourceText($r('app.string.page_push_sign_in_again'))
      };
    }
    const value = await this.adapter.post(AIRA_PHONE_PAGE_PUSH_ENDPOINT, body, AIRA_PHONE_PAGE_PUSH_TIMEOUT_MS);
    return this.parseFunctionValue(value);
  }

  async enqueuePersonalServer(
    baseUrl: string,
    deviceToken: string,
    url: string,
    title: string,
    desktopUrl: string = ''
  ): Promise<AiraPhonePagePushResponseBody> {
    const normalizedBaseUrl = baseUrl.trim().replace(/\/+$/, '');
    const normalizedToken = deviceToken.trim();
    const normalizedUrl = url.trim();
    if (normalizedBaseUrl.length === 0 || normalizedToken.length === 0) {
      return {
        ok: false,
        code: 'personal_server_auth_required',
        message: resolveAppResourceText($r('app.string.browser_browser_phone_page_push_coordinator_012'))
      };
    }
    if (!this.isHttpUrl(normalizedUrl)) {
      return {
        ok: false,
        code: 'invalid_url',
        message: resolveAppResourceText($r('app.string.browser_browser_phone_page_push_coordinator_004'))
      };
    }
    const normalizedDesktopUrl = this.isHttpUrl(desktopUrl) && desktopUrl.trim() !== normalizedUrl
      ? desktopUrl.trim()
      : '';
    const body: AiraPhonePagePushRequestBody = {
      url: normalizedDesktopUrl.length > 0 ? normalizedDesktopUrl : normalizedUrl,
      originalUrl: normalizedUrl,
      title: title.trim(),
      source: 'harmonyos_app'
    };
    if (normalizedDesktopUrl.length > 0) {
      body.desktopUrl = normalizedDesktopUrl;
    }
    const value = await this.adapter.post(
      `${normalizedBaseUrl}/v1/page-push/enqueue`,
      body,
      AIRA_PHONE_PAGE_PUSH_TIMEOUT_MS,
      `Bearer ${normalizedToken}`
    );
    return this.parseFunctionValue(value);
  }

  private parseFunctionValue(value: Object | string | null | undefined): AiraPhonePagePushResponseBody {
    if (value === undefined || value === null) {
      return {
        ok: false,
        code: 'empty_response',
        message: resolveAppResourceText($r('app.string.page_push_empty'))
      };
    }
    if (typeof value === 'string') {
      try {
        return this.parseFunctionObject(JSON.parse(value) as Object);
      } catch (_error) {
        return {
          ok: false,
          code: 'invalid_response',
          message: resolveAppResourceText($r('app.string.page_push_json_invalid'))
        };
      }
    }
    return this.parseFunctionObject(value);
  }

  private parseFunctionObject(value: Object): AiraPhonePagePushResponseBody {
    const raw = value as Record<string, Object | string | boolean | number | undefined | null>;
    const body = raw.body;
    if (typeof body === 'string') {
      try {
        return JSON.parse(body) as AiraPhonePagePushResponseBody;
      } catch (_error) {
        return {
          ok: false,
          code: 'invalid_response_body',
          message: resolveAppResourceText($r('app.string.page_push_body_invalid'))
        };
      }
    }
    if (body !== undefined && body !== null && typeof body === 'object') {
      return body as AiraPhonePagePushResponseBody;
    }
    return raw as AiraPhonePagePushResponseBody;
  }

  private isHttpUrl(url: string): boolean {
    const lower = url.trim().toLowerCase();
    return lower.startsWith('http://') || lower.startsWith('https://');
  }
}
