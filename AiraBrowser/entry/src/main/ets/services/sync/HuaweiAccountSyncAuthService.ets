import { authentication } from '@kit.AccountKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { util } from '@kit.ArkTS';
import { AppRuntimeContext } from '../../app/runtime/AppRuntimeContext';
import { HuaweiCloudSyncInitService } from './HuaweiCloudSyncInitService';
import { AIRA_DISTRIBUTION_CAPABILITY_OWNER } from '../../common/config/AiraDistributionCapabilityOwner';
import { resolveAiraLocalTestIdentity } from '../../common/config/AiraLocalTestAuth';
import { HuaweiAccountOperationError } from './HuaweiAccountOperationError';
import {
  HuaweiAgcAuthHandle,
  HuaweiAgcAuthUserHandle,
  HuaweiAgcSdkHandle,
  sharedHuaweiAgcSdkLoader
} from '../../platform/huawei/HuaweiAgcSdkLoader';

const HUAWEI_ACCOUNT_AUTH_DOMAIN = 0x0000;
const HUAWEI_ACCOUNT_AUTH_TAG = 'HuaweiAccountAuth';
const sharedHuaweiCloudSyncInitService: HuaweiCloudSyncInitService = new HuaweiCloudSyncInitService();

export interface HuaweiAccountSyncIdentity {
  uid: string;
  displayName: string;
  photoUrl: string;
}

export interface HuaweiAccountAccessTokenProvider {
  getCurrentAccessToken(forceRefresh: boolean): Promise<string>;
  getCurrentAccessTokenForUid(uid: string, forceRefresh: boolean): Promise<string>;
}

export interface HuaweiAccountSyncAuthAdapter {
  signIn(): Promise<HuaweiAccountSyncIdentity>;
  resetSignInState(): Promise<void>;
  getCurrentIdentity(): Promise<HuaweiAccountSyncIdentity | undefined>;
  refreshCurrentIdentityProfile(): Promise<HuaweiAccountSyncIdentity | undefined>;
  signOut(): Promise<void>;
}

class AgcHuaweiAccountSyncAuthAdapter implements HuaweiAccountSyncAuthAdapter {
  async signIn(): Promise<HuaweiAccountSyncIdentity> {
    const current = await this.getCurrentIdentity();
    if (current !== undefined) {
      return this.enrichWithHuaweiProfile(current);
    }
    const auth: HuaweiAgcAuthHandle = await this.resolveAuth();
    const result = await auth.signIn({
      autoCreateUser: true,
      credentialInfo: {
        kind: 'hwid'
      }
    }).catch((error: Object) => {
      throw HuaweiAccountOperationError.from('agc-sign-in', error);
    });
    const user = result.getUser();
    const uid = this.resolveUid(user.getUid());
    const baseIdentity: HuaweiAccountSyncIdentity = {
      uid: uid,
      displayName: this.resolveDisplayName(user.getDisplayName(), uid),
      photoUrl: this.resolvePhotoUrl(user.getPhotoUrl())
    };
    return this.enrichWithHuaweiProfile(baseIdentity);
  }

  async resetSignInState(): Promise<void> {
    const auth = await this.resolveAuth();
    return auth.signOut()
      .catch((error: Object) => {
        const detail = error as HuaweiAccountSyncErrorDetail;
        if (isMissingOrUnauthorizedCachedSession(detail)) {
          return;
        }
        throw error as Error;
      });
  }

  async getCurrentIdentity(): Promise<HuaweiAccountSyncIdentity | undefined> {
    const auth = await this.resolveAuth();
    const user = await auth.getCurrentUser().catch((error: Object) => {
      if (isMissingOrUnauthorizedCachedSession(error as HuaweiAccountSyncErrorDetail)) {
        return null;
      }
      throw HuaweiAccountOperationError.from('cached-user-read', error);
    });
    if (user === null) {
      return undefined;
    }
    return this.buildIdentityFromUser(user);
  }

  async refreshCurrentIdentityProfile(): Promise<HuaweiAccountSyncIdentity | undefined> {
    const current = await this.getCurrentIdentity();
    if (current === undefined) {
      return undefined;
    }
    return this.enrichWithHuaweiProfile(current, false);
  }

  async signOut(): Promise<void> {
    const auth = await this.resolveAuth();
    return auth.signOut();
  }

  /**
   * Resolves the Official AGConnect SDK on demand. When the package does not carry it this rejects
   * with HuaweiAgcSdkUnavailableError, which the callers surface as "feature unavailable".
   */
  private async resolveAuth(): Promise<HuaweiAgcAuthHandle> {
    const sdk: HuaweiAgcSdkHandle = await sharedHuaweiAgcSdkLoader.load();
    return sdk.auth;
  }

  private resolveDisplayName(displayName: string | undefined, uid: string | undefined): string {
    const normalizedDisplayName = displayName?.trim() ?? '';
    if (normalizedDisplayName.length > 0) {
      return normalizedDisplayName;
    }
    const normalizedUid = uid?.trim() ?? '';
    const suffix = normalizedUid.length > 6 ? normalizedUid.slice(normalizedUid.length - 6) : normalizedUid;
    return suffix.length > 0 ? `华为账号 ${suffix}` : '华为账号';
  }

  private resolveUid(uid: string | undefined): string {
    return uid?.trim() ?? '';
  }

  private resolvePhotoUrl(photoUrl: string | undefined): string {
    return photoUrl?.trim() ?? '';
  }

  private buildIdentityFromUser(user: HuaweiAgcAuthUserHandle): HuaweiAccountSyncIdentity {
    const uid = this.resolveUid(user.getUid());
    return {
      uid: uid,
      displayName: this.resolveDisplayName(user.getDisplayName(), uid),
      photoUrl: this.resolvePhotoUrl(user.getPhotoUrl())
    };
  }

  private async enrichWithHuaweiProfile(
    identity: HuaweiAccountSyncIdentity,
    forceAuthorization: boolean = true
  ): Promise<HuaweiAccountSyncIdentity> {
    try {
      const profile = await this.requestHuaweiProfile(forceAuthorization);
      const displayName = profile.nickName.length > 0 ? profile.nickName : identity.displayName;
      const photoUrl = profile.avatarUri.length > 0 ? profile.avatarUri : identity.photoUrl;
      return {
        uid: identity.uid,
        displayName: this.resolveDisplayName(displayName, identity.uid),
        photoUrl: this.resolvePhotoUrl(photoUrl)
      };
    } catch (error) {
      const businessError = error as BusinessError;
      hilog.warn(
        HUAWEI_ACCOUNT_AUTH_DOMAIN,
        HUAWEI_ACCOUNT_AUTH_TAG,
        'profile authorization skipped code=%{public}s message=%{public}s',
        `${businessError.code ?? ''}`,
        businessError.message ?? ''
      );
      return identity;
    }
  }

  private async requestHuaweiProfile(forceAuthorization: boolean): Promise<HuaweiAccountProfile> {
    const request = new authentication.HuaweiIDProvider()
      .createAuthorizationWithHuaweiIDRequest();
    request.scopes = ['profile'];
    request.forceAuthorization = forceAuthorization;
    request.state = util.generateRandomUUID();

    const controller = new authentication.AuthenticationController(AppRuntimeContext.getUIAbilityContext());
    const response = await controller.executeRequest(request) as authentication.AuthorizationWithHuaweiIDResponse;
    if (response.state !== undefined && response.state !== request.state) {
      throw new Error('Huawei profile authorization state mismatch.');
    }

    const credential = response.data;
    if (credential === undefined) {
      return {
        nickName: '',
        avatarUri: ''
      };
    }
    return {
      nickName: credential.nickName?.trim() ?? '',
      avatarUri: credential.avatarUri?.trim() ?? ''
    };
  }
}

interface HuaweiAccountProfile {
  nickName: string;
  avatarUri: string;
}

export class HuaweiAccountSyncAuthService implements HuaweiAccountAccessTokenProvider {
  private adapter: HuaweiAccountSyncAuthAdapter;
  private initService: HuaweiCloudSyncInitService;

  constructor(adapter?: HuaweiAccountSyncAuthAdapter, initService?: HuaweiCloudSyncInitService) {
    this.adapter = adapter ?? new AgcHuaweiAccountSyncAuthAdapter();
    this.initService = initService ?? sharedHuaweiCloudSyncInitService;
  }

  async getCurrentAccessToken(forceRefresh: boolean = false): Promise<string> {
    const localTestIdentity = resolveAiraLocalTestIdentity();
    if (localTestIdentity !== undefined) {
      return localTestIdentity.authToken;
    }
    this.requireHuaweiAccountCapability();
    await this.ensureAuthInitializedIfPossible();
    const token = await this.getSignedInUserAccessToken(forceRefresh);
    return token.tokenString;
  }

  async getCurrentAccessTokenForUid(uid: string, forceRefresh: boolean = false): Promise<string> {
    const localTestIdentity = resolveAiraLocalTestIdentity();
    if (localTestIdentity !== undefined) {
      if (uid.trim() !== localTestIdentity.uid) {
        throw new Error('Local test account identity mismatch.');
      }
      return localTestIdentity.authToken;
    }
    this.requireHuaweiAccountCapability();
    const expectedUid = uid.trim();
    if (expectedUid.length <= 0) {
      return '';
    }
    await this.ensureAuthInitializedIfPossible();
    const current = await this.adapter.getCurrentIdentity();
    if (current === undefined) {
      hilog.warn(
        HUAWEI_ACCOUNT_AUTH_DOMAIN,
        HUAWEI_ACCOUNT_AUTH_TAG,
        'token current identity missing uidSuffix=%{public}s',
        this.maskUid(expectedUid)
      );
      const identity = await this.adapter.signIn();
      if (identity.uid.trim() !== expectedUid) {
        hilog.warn(
          HUAWEI_ACCOUNT_AUTH_DOMAIN,
          HUAWEI_ACCOUNT_AUTH_TAG,
          'token sign-in uid mismatch expected=%{public}s actual=%{public}s',
          this.maskUid(expectedUid),
          this.maskUid(identity.uid)
        );
        throw new Error('Huawei account identity mismatch.');
      }
    } else if (current.uid.trim() !== expectedUid) {
      hilog.warn(
        HUAWEI_ACCOUNT_AUTH_DOMAIN,
        HUAWEI_ACCOUNT_AUTH_TAG,
        'token current uid mismatch expected=%{public}s actual=%{public}s',
        this.maskUid(expectedUid),
        this.maskUid(current.uid)
      );
      throw new Error('Huawei account identity mismatch.');
    } else {
    }
    const token = await this.getSignedInUserAccessToken(forceRefresh);
    return token.tokenString;
  }

  async signInForBookmarkSync(forceNewSession: boolean = false): Promise<HuaweiAccountSyncIdentity> {
    const localTestIdentity = resolveAiraLocalTestIdentity();
    if (localTestIdentity !== undefined) {
      return {
        uid: localTestIdentity.uid,
        displayName: localTestIdentity.displayName,
        photoUrl: localTestIdentity.photoUrl
      };
    }
    this.requireHuaweiAccountCapability();
    // Preserve the distinction between a failed session reset and a failed new
    // sign-in. SDK signOut itself first reads the cached user, so a reset error
    // does not prove that a new Account Kit login request was ever made.
    if (forceNewSession) {
      await this.resetSignInState();
      return this.adapter.signIn();
    }
    try {
      return await this.adapter.signIn();
    } catch (error) {
      hilog.warn(
        HUAWEI_ACCOUNT_AUTH_DOMAIN,
        HUAWEI_ACCOUNT_AUTH_TAG,
        'sign-in failed, clearing cached session and retrying once error=%{public}s',
        HuaweiAccountOperationError.from('agc-sign-in', error as Object).technicalMessage()
      );
      try {
        await this.resetSignInState();
      } catch (resetError) {
        hilog.warn(
          HUAWEI_ACCOUNT_AUTH_DOMAIN,
          HUAWEI_ACCOUNT_AUTH_TAG,
          'cached session reset failed error=%{public}s',
          HuaweiAccountOperationError.from('session-reset', resetError as Object).technicalMessage()
        );
        const resetFailed = error as Error;
        throw resetFailed;
      }
      return this.adapter.signIn();
    }
  }

  resetSignInState(): Promise<void> {
    if (!AIRA_DISTRIBUTION_CAPABILITY_OWNER.isAvailable('huawei_account')) {
      return Promise.resolve();
    }
    return this.adapter.resetSignInState().catch((error: Object) => {
      throw HuaweiAccountOperationError.from('session-reset', error);
    });
  }

  async getCurrentIdentity(): Promise<HuaweiAccountSyncIdentity | undefined> {
    const localTestIdentity = resolveAiraLocalTestIdentity();
    if (localTestIdentity !== undefined) {
      return {
        uid: localTestIdentity.uid,
        displayName: localTestIdentity.displayName,
        photoUrl: localTestIdentity.photoUrl
      };
    }
    if (!AIRA_DISTRIBUTION_CAPABILITY_OWNER.isAvailable('huawei_account')) {
      return undefined;
    }
    await this.ensureAuthInitializedIfPossible();
    return this.adapter.getCurrentIdentity();
  }

  async refreshCurrentIdentityProfile(): Promise<HuaweiAccountSyncIdentity | undefined> {
    const localTestIdentity = resolveAiraLocalTestIdentity();
    if (localTestIdentity !== undefined) {
      return {
        uid: localTestIdentity.uid,
        displayName: localTestIdentity.displayName,
        photoUrl: localTestIdentity.photoUrl
      };
    }
    if (!AIRA_DISTRIBUTION_CAPABILITY_OWNER.isAvailable('huawei_account')) {
      return undefined;
    }
    await this.ensureAuthInitializedIfPossible();
    return this.adapter.refreshCurrentIdentityProfile();
  }

  signOut(): Promise<void> {
    if (!AIRA_DISTRIBUTION_CAPABILITY_OWNER.isAvailable('huawei_account')) {
      return Promise.resolve();
    }
    return this.adapter.signOut();
  }

  /**
   * Returns a one-time Huawei authorization code for the signed-in user, or ''
   * when unavailable. The backend exchanges this code for the UnionID. The
   * client must not send the UnionID or OpenID itself: an OpenID differs per
   * app, and a client-reported UnionID is not proof of who is signed in.
   * Requires a UI ability context; callers degrade on ''.
   */
  async getCurrentAuthorizationCode(): Promise<string> {
    if (!AIRA_DISTRIBUTION_CAPABILITY_OWNER.isAvailable('huawei_account')) {
      return '';
    }
    if (!AppRuntimeContext.hasUIAbilityContext()) {
      return '';
    }
    const request = new authentication.HuaweiIDProvider()
      .createAuthorizationWithHuaweiIDRequest();
    request.scopes = ['openid'];
    request.permissions = ['serviceauthcode'];
    request.forceAuthorization = false;
    request.state = util.generateRandomUUID();
    const controller = new authentication.AuthenticationController(AppRuntimeContext.getUIAbilityContext());
    const response = await controller.executeRequest(request) as authentication.AuthorizationWithHuaweiIDResponse;
    if (response.state !== undefined && response.state !== request.state) {
      return '';
    }
    return (response.data?.authorizationCode ?? '').trim();
  }

  private requireHuaweiAccountCapability(): void {
    if (!AIRA_DISTRIBUTION_CAPABILITY_OWNER.isAvailable('huawei_account')) {
      throw new Error(AIRA_DISTRIBUTION_CAPABILITY_OWNER.resolveUnavailableReason('huawei_account'));
    }
  }

  private async ensureAuthInitializedIfPossible(): Promise<void> {
    if (!AppRuntimeContext.hasUIAbilityContext()) {
      return;
    }
    await this.initService.initializeAuth(AppRuntimeContext.getUIAbilityContext());
  }

  private async getSignedInUserAccessToken(forceRefresh: boolean): Promise<HuaweiAccountSyncAccessToken> {
    const sdk: HuaweiAgcSdkHandle = await sharedHuaweiAgcSdkLoader.load();
    const user = await sdk.auth.getCurrentUser();
    if (user === null) {
      throw new Error('No AGC user signed in.');
    }
    const token = await user.getToken(forceRefresh);
    return {
      tokenString: token.getString().trim(),
      expiration: token.getExpirePeriod()
    };
  }

  private maskUid(uid: string): string {
    const normalizedUid = uid.trim();
    if (normalizedUid.length <= 6) {
      return normalizedUid;
    }
    return normalizedUid.slice(normalizedUid.length - 6);
  }
}

interface HuaweiAccountSyncErrorDetail {
  code?: number | string;
  message?: string;
}

function isMissingOrUnauthorizedCachedSession(error: HuaweiAccountSyncErrorDetail): boolean {
  const code = Number(error.code);
  const message = String(error.message || '').trim().toLowerCase();
  return code === 1210002 || code === 401 || message === 'no user signed in.';
}

interface HuaweiAccountSyncAccessToken {
  tokenString: string;
  expiration: number;
}
