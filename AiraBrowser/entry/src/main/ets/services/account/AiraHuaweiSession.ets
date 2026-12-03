import { AiraSystemHttpRequest } from '../network/AiraSystemHttpRequest';
import { authentication } from '@kit.AccountKit';
import { util } from '@kit.ArkTS';
import { asset } from '@kit.AssetStoreKit';
import { http } from '@kit.NetworkKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { AppRuntimeContext } from '../../app/runtime/AppRuntimeContext';
import { AIRA_HOSTED_API_BASE_URL } from '../../common/config/AiraDistributionCapabilityOwner';
import { HuaweiAccountOperationError } from '../sync/HuaweiAccountOperationError';

export interface AiraHuaweiSession {
  uid: string;
  unionId: string;
  token: string;
  expiresAt: number;
}

interface SessionResponse extends AiraHuaweiSession {
  ok: boolean;
  code?: string;
  message?: string;
}

interface SessionExchange {
  authorizationCode: string;
  expectedUid: string;
}

interface SessionLogout {
  authToken: string;
}

async function postSession(path: string, body: Object, timeoutMs: number = 30000): Promise<string> {
  const request = new AiraSystemHttpRequest('account');
  try {
    const response = await request.request(AIRA_HOSTED_API_BASE_URL + path, {
      method: http.RequestMethod.POST,
      header: { 'Content-Type': 'application/json', 'Accept': 'application/json' },
      extraData: JSON.stringify(body),
      expectDataType: http.HttpDataType.STRING,
      usingCache: false,
      connectTimeout: Math.min(timeoutMs, 15000),
      readTimeout: timeoutMs
    });
    if (response.responseCode !== 200 || typeof response.result !== 'string') {
      throw new Error(`账号服务暂不可用（HTTP ${response.responseCode}）。`);
    }
    return response.result;
  } finally {
    request.destroy();
  }
}

interface HuaweiProfileAuthorization {
  unionId: string;
  displayName: string;
  photoUrl: string;
  authorizationCode: string;
}

export async function requestHuaweiProfile(forLogin: boolean): Promise<HuaweiProfileAuthorization> {
  try {
    const request = new authentication.HuaweiIDProvider().createAuthorizationWithHuaweiIDRequest();
    request.scopes = ['openid', 'profile'];
    request.forceAuthorization = forLogin;
    if (forLogin) {
      request.permissions = ['serviceauthcode'];
    }
    request.state = util.generateRandomUUID();
    const controller = new authentication.AuthenticationController(AppRuntimeContext.getUIAbilityContext());
    const response = await controller.executeRequest(request) as authentication.AuthorizationWithHuaweiIDResponse;
    const profile = response.data;
    const code = profile?.authorizationCode?.trim() ?? '';
    if (response.state !== request.state || !profile?.unionID || (forLogin && !code)) {
      throw new Error('华为账号未返回有效的授权结果。');
    }
    return { unionId: profile.unionID, displayName: profile.nickName?.trim() ?? '',
      photoUrl: profile.avatarUri?.trim() ?? '', authorizationCode: code };
  } catch (error) {
    throw HuaweiAccountOperationError.from('huawei-login', error as Object);
  }
}

export async function renewAiraHuaweiSession(expectedUid: string): Promise<AiraHuaweiSession> {
  let code: string;
  try {
    const request = new authentication.HuaweiIDProvider().createLoginWithHuaweiIDRequest();
    request.forceLogin = false;
    request.state = util.generateRandomUUID();
    const controller = new authentication.AuthenticationController(AppRuntimeContext.getUIAbilityContext());
    const response = await controller.executeRequest(request) as authentication.LoginWithHuaweiIDResponse;
    code = response.data?.authorizationCode?.trim() ?? '';
    if (response.state !== request.state || !code) {
      throw new Error('华为账号未返回有效的登录凭证。');
    }
  } catch (error) {
    throw HuaweiAccountOperationError.from('huawei-login', error as Object);
  }

  return exchangeAiraHuaweiCode(code, expectedUid);
}

export async function exchangeAiraHuaweiCode(code: string, expectedUid: string): Promise<AiraHuaweiSession> {
  try {
    const body: SessionExchange = { authorizationCode: code, expectedUid: expectedUid };
    const result = JSON.parse(await postSession('/account/session/huawei', body)) as SessionResponse;
    if (result.ok !== true) {
      throw HuaweiAccountOperationError.from('session-exchange', result);
    }
    if (!result.uid || !result.unionId || typeof result.token !== 'string' ||
      !result.token.startsWith('aira_session_') || !Number.isFinite(result.expiresAt) ||
      result.expiresAt <= Date.now() || (expectedUid.length > 0 && expectedUid !== result.uid)) {
      throw new Error('账号服务返回的登录凭证无效。');
    }
    return { uid: result.uid, unionId: result.unionId, token: result.token, expiresAt: result.expiresAt };
  } catch (error) {
    throw HuaweiAccountOperationError.from('session-exchange', error as Object);
  }
}

export async function revokeAiraHuaweiSession(session: AiraHuaweiSession): Promise<void> {
  const body: SessionLogout = { authToken: session.token };
  await postSession('/account/session/logout', body, 3000);
}

export class AiraHuaweiSessionStore {
  private query(): asset.AssetMap {
    const attributes: asset.AssetMap = new Map<asset.Tag, asset.Value>();
    attributes.set(asset.Tag.ALIAS, util.TextEncoder.create('utf-8').encodeInto('aira.account.session.v1'));
    return attributes;
  }

  async read(): Promise<AiraHuaweiSession | undefined> {
    const query = this.query();
    query.set(asset.Tag.RETURN_TYPE, asset.ReturnType.ALL);
    try {
      const rows = await asset.query(query);
      if (!rows.length) {
        return undefined;
      }
      const bytes = rows[0].get(asset.Tag.SECRET);
      if (!(bytes instanceof Uint8Array)) {
        throw new Error('本机登录凭证不可读。');
      }
      return JSON.parse(util.TextDecoder.create('utf-8').decodeToString(bytes)) as AiraHuaweiSession;
    } catch (error) {
      if ((error as BusinessError).code === asset.ErrorCode.NOT_FOUND) {
        return undefined;
      }
      throw HuaweiAccountOperationError.from('session-storage', error as Object);
    }
  }

  async write(session: AiraHuaweiSession): Promise<void> {
    const attributes = this.query();
    attributes.set(asset.Tag.SECRET, util.TextEncoder.create('utf-8').encodeInto(JSON.stringify(session)));
    attributes.set(asset.Tag.ACCESSIBILITY, asset.Accessibility.DEVICE_FIRST_UNLOCKED);
    attributes.set(asset.Tag.SYNC_TYPE, asset.SyncType.NEVER);
    attributes.set(asset.Tag.CONFLICT_RESOLUTION, asset.ConflictResolution.OVERWRITE);
    await asset.add(attributes).catch((error: Object) => {
      throw HuaweiAccountOperationError.from('session-storage', error);
    });
  }

  async clear(): Promise<void> {
    await asset.remove(this.query()).catch((error: BusinessError) => {
      if (error.code !== asset.ErrorCode.NOT_FOUND) {
        throw HuaweiAccountOperationError.from('session-storage', error);
      }
    });
  }
}
