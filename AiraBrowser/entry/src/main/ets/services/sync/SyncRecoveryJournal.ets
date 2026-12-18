import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { util } from '@kit.ArkTS';
import {
  AiraSyncProviderKind,
  AiraSyncSettings,
  resolveAiraHuaweiAccountIdentity,
  resolveAiraPersonalServerConfig
} from '../../common/models/AiraSyncModels';
import { SyncRecoveryRecord, SyncRecoveryStage, SyncRecoveryStore } from '../../data/sync/SyncRecoveryStore';

export { SyncRecoveryRecord, SyncRecoveryStage };
export type SyncRecoveryDomain =
  'bookmark' | 'personalization' | 'history' | 'bookmark_backup' | 'personalization_backup';

export interface SyncRecoveryPlan {
  bookmark: boolean;
  personalization: boolean;
  history: boolean;
}

export interface SyncRecoveryTask {
  previous?: SyncRecoveryRecord;
  mark: (stage: SyncRecoveryStage, detail?: string) => Promise<void>;
  complete: () => Promise<void>;
}

const MAX_DETAIL_BYTES: number = 128 * 1024;

function providerIdentity(settings: AiraSyncSettings, provider: AiraSyncProviderKind): string[] {
  if (provider === 'webdav') {
    return [provider, settings.webdav.endpoint.trim().replace(/\/+$/, ''), settings.webdav.username.trim()];
  }
  if (provider === 'self_hosted') {
    const server = resolveAiraPersonalServerConfig(settings);
    return [provider, server.baseUrl.trim().replace(/\/+$/, ''), server.instanceId, server.credentialId];
  }
  if (provider === 'huawei_space') {
    return [provider, settings.huaweiSpace.uid.trim(), settings.huaweiSpace.databaseName.trim()];
  }
  return [provider, settings.huaweiCloud.uid.trim()];
}

// Do not persist server addresses or credentials as journal keys. A backup belongs
// to the particular primary account that produced it, even for the same WebDAV target.
function scopeIdentity(settings: AiraSyncSettings, provider: AiraSyncProviderKind, domain: SyncRecoveryDomain): string {
  const parts: string[] = [settings.sourceId.trim(), domain].concat(providerIdentity(settings, provider));
  // The local activity repository and hosted history use the effective Huawei
  // account, which may differ from the stored provider UID during a transition.
  if (domain === 'personalization' || domain === 'personalization_backup' ||
    (domain === 'history' && provider !== 'self_hosted')) {
    parts.push(resolveAiraHuaweiAccountIdentity(settings.huaweiCloud, settings.huaweiSpace).uid);
  }
  if ((domain === 'bookmark_backup' || domain === 'personalization_backup') && settings.remoteKind !== 'none') {
    parts.push(...providerIdentity(settings, settings.remoteKind));
  }
  return JSON.stringify(parts);
}

function recoveryScope(settings: AiraSyncSettings, provider: AiraSyncProviderKind, domain: SyncRecoveryDomain): string {
  const digest = cryptoFramework.createMd('SHA256');
  digest.updateSync({ data: util.TextEncoder.create('utf-8').encodeInto(scopeIdentity(settings, provider, domain)) });
  const bytes = (digest.digestSync() as cryptoFramework.DataBlob).data;
  return new util.Base64Helper().encodeToStringSync(bytes);
}

function checkDetail(detail: string): void {
  if (detail.length > MAX_DETAIL_BYTES ||
    (detail.length > MAX_DETAIL_BYTES / 3 && util.TextEncoder.create('utf-8').encodeInto(detail).length > MAX_DETAIL_BYTES)) {
    throw new Error('Sync recovery detail exceeds limit');
  }
}

// Single owner in the sync runtime. Only serialize journal I/O, never network
// requests or local merges. An older run cannot clear a newer run's marker.
export class SyncRecoveryJournal {
  private store: SyncRecoveryStore = new SyncRecoveryStore();
  private tail: Promise<void> = Promise.resolve();
  private owners: Map<string, number> = new Map<string, number>();
  private sequence: number = 0;

  private enqueue<T>(operation: () => Promise<T>): Promise<T> {
    const result = this.tail.then(operation);
    this.tail = result.then((): void => {}, (): void => {});
    return result;
  }

  pendingScopes(): Promise<Set<string>> {
    return this.enqueue(() => this.store.pendingScopes());
  }

  isSameScope(initial: AiraSyncSettings, current: AiraSyncSettings, provider: AiraSyncProviderKind,
    domain: SyncRecoveryDomain): boolean {
    return scopeIdentity(initial, provider, domain) === scopeIdentity(current, provider, domain);
  }

  plan(settings: AiraSyncSettings, scopes: Set<string>): SyncRecoveryPlan {
    const provider = settings.remoteKind;
    if (provider === 'none' || scopes.size === 0) {
      return { bookmark: false, personalization: false, history: false };
    }
    const backup = provider !== 'webdav' && settings.additionalBackupEnabled &&
      settings.additionalBackupRemoteKinds.indexOf('webdav') >= 0;
    return {
      bookmark: settings.bookmarkSyncEnabled && (scopes.has(recoveryScope(settings, provider, 'bookmark')) ||
        (backup && scopes.has(recoveryScope(settings, 'webdav', 'bookmark_backup')))),
      personalization: settings.personalizationSyncEnabled &&
        (scopes.has(recoveryScope(settings, provider, 'personalization')) ||
          (backup && scopes.has(recoveryScope(settings, 'webdav', 'personalization_backup')))),
      history: provider !== 'webdav' && scopes.has(recoveryScope(settings, provider, 'history'))
    };
  }

  peek(settings: AiraSyncSettings, provider: AiraSyncProviderKind,
    domain: SyncRecoveryDomain): Promise<SyncRecoveryRecord | undefined> {
    const scope = recoveryScope(settings, provider, domain);
    return this.enqueue(() => this.read(scope));
  }

  private async read(scope: string): Promise<SyncRecoveryRecord | undefined> {
    const record = await this.store.read(scope);
    if (record) {
      checkDetail(record.detail);
    }
    return record;
  }

  open(settings: AiraSyncSettings, provider: AiraSyncProviderKind, domain: SyncRecoveryDomain): Promise<SyncRecoveryTask> {
    const scope = recoveryScope(settings, provider, domain);
    return this.enqueue(async (): Promise<SyncRecoveryTask> => {
      const previous = await this.read(scope);
      if (!previous) {
        await this.store.write(scope, 'reading', '');
      }
      const owner = ++this.sequence;
      this.owners.set(scope, owner);
      const task: SyncRecoveryTask = {
        previous: previous,
        mark: (stage: SyncRecoveryStage, detail: string = ''): Promise<void> => {
          return this.enqueue(async (): Promise<void> => {
            this.requireOwner(scope, owner);
            checkDetail(detail);
            await this.store.write(scope, stage, detail);
          });
        },
        complete: (): Promise<void> => {
          return this.enqueue(async (): Promise<void> => {
            this.requireOwner(scope, owner);
            await this.store.remove(scope);
            this.owners.delete(scope);
          });
        }
      };
      return task;
    });
  }

  private requireOwner(scope: string, owner: number): void {
    if (this.owners.get(scope) !== owner) {
      throw new Error('Stale sync recovery task');
    }
  }
}

export const sharedSyncRecoveryJournal: SyncRecoveryJournal = new SyncRecoveryJournal();
