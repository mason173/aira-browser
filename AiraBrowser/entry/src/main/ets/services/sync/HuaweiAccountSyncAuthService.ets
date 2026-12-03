import { HuaweiAccountOperationError } from './HuaweiAccountOperationError';
import { AIRA_DISTRIBUTION_CAPABILITY_OWNER } from '../../common/config/AiraDistributionCapabilityOwner';
import { resolveAiraLocalTestIdentity } from '../../common/config/AiraLocalTestAuth';
import { resolveAiraHuaweiAccountIdentity } from '../../common/models/AiraSyncModels';
import { appSyncConfigStore } from '../../data/preferences/ArkAiraSyncConfigStorageAdapter';
import {
  AiraHuaweiSession,
  AiraHuaweiSessionStore,
  exchangeAiraHuaweiCode,
  renewAiraHuaweiSession,
  requestHuaweiProfile,
  revokeAiraHuaweiSession
} from '../account/AiraHuaweiSession';

export interface HuaweiAccountSyncIdentity {
  uid: string;
  displayName: string;
  photoUrl: string;
}

export interface HuaweiAccountAccessTokenProvider {
  getCurrentAccessToken(forceRefresh: boolean): Promise<string>;
  getCurrentAccessTokenForUid(uid: string, forceRefresh: boolean): Promise<string>;
}

const sessions = new AiraHuaweiSessionStore();
let sessionTail: Promise<void> = Promise.resolve();

// All feature owners share this queue. A delayed silent renewal must never
// publish its credential after a sign-out or an explicit account switch.
function withSessionLock<T>(work: () => Promise<T>): Promise<T> {
  const task = sessionTail.then(work);
  sessionTail = task.then((): void => {}, (): void => {});
  return task;
}

async function retire(session?: AiraHuaweiSession): Promise<void> {
  if (session !== undefined) {
    await revokeAiraHuaweiSession(session).catch((_error: Error): void => {});
  }
}

export class HuaweiAccountSyncAuthService implements HuaweiAccountAccessTokenProvider {
  async getCurrentIdentity(): Promise<HuaweiAccountSyncIdentity | undefined> {
    const local = resolveAiraLocalTestIdentity();
    if (local !== undefined) {
      return { uid: local.uid, displayName: local.displayName, photoUrl: local.photoUrl };
    }
    if (!AIRA_DISTRIBUTION_CAPABILITY_OWNER.isAvailable('huawei_account')) {
      return undefined;
    }
    const settings = await appSyncConfigStore.initialize();
    const identity = resolveAiraHuaweiAccountIdentity(settings.huaweiCloud, settings.huaweiSpace);
    return identity.uid ? identity : undefined;
  }

  async withHuaweiSignIn<T>(saveIdentity: (identity: HuaweiAccountSyncIdentity) => Promise<T>): Promise<T> {
    const local = resolveAiraLocalTestIdentity();
    if (local !== undefined) {
      return saveIdentity({ uid: local.uid, displayName: local.displayName, photoUrl: local.photoUrl });
    }
    this.requireCapability();
    return withSessionLock<T>(async (): Promise<T> => {
      const oldIdentity = await this.getCurrentIdentity();
      // An unreadable previous token must not block an explicit login.
      const previous = await sessions.read().catch((): undefined => undefined);
      const profile = await requestHuaweiProfile(true);
      const fresh = await exchangeAiraHuaweiCode(profile.authorizationCode, oldIdentity?.uid ?? '');
      try {
        if (profile.unionId !== fresh.unionId) {
          throw HuaweiAccountOperationError.from('session-exchange', new Error('华为账号资料与当前账号不一致。'));
        }
        const identity: HuaweiAccountSyncIdentity = {
          uid: fresh.uid,
          displayName: profile.displayName || oldIdentity?.displayName || `华为账号 ${fresh.uid.slice(-6)}`,
          photoUrl: profile.photoUrl || oldIdentity?.photoUrl || ''
        };
        await sessions.write(fresh);
        try {
          const saved = await saveIdentity(identity);
          retire(previous);
          return saved;
        } catch (error) {
          if (previous === undefined) {
            await sessions.clear();
          } else {
            await sessions.write(previous);
          }
          throw error as Error;
        }
      } catch (error) {
        retire(fresh);
        throw error as Error;
      }
    });
  }

  async getCurrentAccessToken(forceRefresh: boolean = false): Promise<string> {
    const identity = await this.getCurrentIdentity();
    return identity === undefined ? '' : this.getCurrentAccessTokenForUid(identity.uid, forceRefresh);
  }

  async getCurrentAccessTokenForUid(uid: string, forceRefresh: boolean = false): Promise<string> {
    const expected = uid.trim();
    if (!expected) {
      return '';
    }
    const local = resolveAiraLocalTestIdentity();
    if (local !== undefined) {
      if (expected !== local.uid) {
        throw new Error('Local test account identity mismatch.');
      }
      return local.authToken;
    }
    this.requireCapability();
    return withSessionLock<string>(async (): Promise<string> => {
      const identity = await this.getCurrentIdentity();
      if (!identity || identity.uid !== expected) {
        throw new Error('华为账号身份已变化，请重新登录。');
      }
      const previous = await sessions.read();
      // Aira validates the opaque session on every server request. Refresh
      // callers renew near expiry, without prompting for every sync operation.
      const renewBefore = Date.now() + (forceRefresh ? 60000 : 0);
      if (previous?.uid === expected && previous.expiresAt > renewBefore) {
        return previous.token;
      }
      // Also upgrades a pre-session installation with its saved Aira UID. The
      // backend verifies expectedUid against Huawei before issuing a session.
      const fresh = await renewAiraHuaweiSession(expected);
      try {
        await sessions.write(fresh);
      } catch (error) {
        retire(fresh);
        throw error as Error;
      }
      retire(previous);
      return fresh.token;
    });
  }

  async refreshCurrentIdentityProfile(): Promise<HuaweiAccountSyncIdentity | undefined> {
    const identity = await this.getCurrentIdentity();
    if (identity === undefined || resolveAiraLocalTestIdentity() !== undefined) {
      return identity;
    }
    await this.getCurrentAccessTokenForUid(identity.uid);
    const session = await sessions.read();
    if (session?.uid !== identity.uid) {
      throw new Error('华为账号身份已变化，请重新登录。');
    }
    const profile = await requestHuaweiProfile(false);
    if (profile.unionId !== session.unionId) {
      throw new Error('华为账号资料与当前账号不一致。');
    }
    return { uid: identity.uid, displayName: profile.displayName || identity.displayName,
      photoUrl: profile.photoUrl || identity.photoUrl };
  }

  async signOut(clearIdentity: () => Promise<void>): Promise<void> {
    if (!AIRA_DISTRIBUTION_CAPABILITY_OWNER.isAvailable('huawei_account') || resolveAiraLocalTestIdentity() !== undefined) {
      return clearIdentity();
    }
    await withSessionLock<void>(async (): Promise<void> => {
      const previous = await sessions.read().catch((): undefined => undefined);
      await clearIdentity();
      try {
        await sessions.clear();
      } finally {
        await retire(previous);
      }
    });
  }

  private requireCapability(): void {
    if (!AIRA_DISTRIBUTION_CAPABILITY_OWNER.isAvailable('huawei_account')) {
      throw new Error(AIRA_DISTRIBUTION_CAPABILITY_OWNER.resolveUnavailableReason('huawei_account'));
    }
  }
}
