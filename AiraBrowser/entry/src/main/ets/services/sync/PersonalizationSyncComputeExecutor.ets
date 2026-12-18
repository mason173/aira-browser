import { taskpool, util } from '@kit.ArkTS';
import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import {
  PersonalizationSyncConfig,
  PersonalizationSyncItemId,
  PersonalizationSyncSnapshot
} from '../../common/models/PersonalizationSyncModels';
import { AiraSyncSnapshotTask, AiraSyncSnapshotTaskResult } from './AiraSyncSnapshotTask';
import {
  PersonalizationMergeSelection,
  PersonalizationSyncMergeResult,
  PersonalizationSyncMergeService
} from './PersonalizationSyncMergeService';
import { PersonalizationSyncMergeIntent, PersonalizationSyncSnapshotPolicy } from './PersonalizationSyncSnapshotService';
import { PersonalizationSyncSnapshotValidationService } from './PersonalizationSyncSnapshotValidationService';

// A snapshot checksum is the full serialized content. Only persist a small digest of
// the actual sections. Never trust an incoming checksum to identify our interrupted PUT.
@Concurrent
function fingerprintBackup(snapshot: PersonalizationSyncSnapshot): AiraSyncSnapshotTaskResult<string> {
  try {
    const digest = cryptoFramework.createMd('SHA256');
    digest.updateSync({ data: util.TextEncoder.create('utf-8').encodeInto(JSON.stringify(snapshot.sections)) });
    const bytes = (digest.digestSync() as cryptoFramework.DataBlob).data;
    return { value: new util.Base64Helper().encodeToStringSync(bytes) };
  } catch (error) {
    return { errorMessage: (error as Error).message };
  }
}

@Concurrent
function mergePersonalization(
  local: PersonalizationSyncSnapshot,
  remote: PersonalizationSyncSnapshot,
  selection: PersonalizationMergeSelection,
  preferRemote: boolean,
  intent: PersonalizationSyncMergeIntent
): AiraSyncSnapshotTaskResult<PersonalizationSyncMergeResult> {
  try {
    return { value: new PersonalizationSyncMergeService().mergeSnapshots(local, remote, selection, preferRemote, intent) };
  } catch (error) {
    return { errorMessage: (error as Error).message };
  }
}

@Concurrent
function comparePersonalization(
  local: PersonalizationSyncSnapshot,
  merged: PersonalizationSyncSnapshot,
  selection: PersonalizationMergeSelection
): AiraSyncSnapshotTaskResult<PersonalizationSyncItemId[]> {
  try {
    return { value: new PersonalizationSyncMergeService().buildLocalApplyItemIds(local, merged, selection) };
  } catch (error) {
    return { errorMessage: (error as Error).message };
  }
}

@Concurrent
function confirmPersonalization(
  actual: PersonalizationSyncSnapshot,
  expected: PersonalizationSyncSnapshot
): AiraSyncSnapshotTaskResult<boolean> {
  try {
    return { value: new PersonalizationSyncSnapshotPolicy().areSnapshotSectionsExactlyEqual(actual, expected) };
  } catch (error) {
    return { errorMessage: (error as Error).message };
  }
}

@Concurrent
function projectPersonalization(snapshot: PersonalizationSyncSnapshot): AiraSyncSnapshotTaskResult<PersonalizationSyncSnapshot> {
  try {
    return { value: new PersonalizationSyncMergeService().buildActiveProviderSnapshot(snapshot) };
  } catch (error) {
    return { errorMessage: (error as Error).message };
  }
}

@Concurrent
function validatePersonalization(snapshot: PersonalizationSyncSnapshot, label: string): AiraSyncSnapshotTaskResult<boolean> {
  try {
    new PersonalizationSyncSnapshotValidationService().validate(snapshot, label);
    return { value: true };
  } catch (error) {
    return { errorMessage: (error as Error).message };
  }
}

// Only one head pair at a time. A checksum contains a second copy of the entire section tree.
// It is never trusted for equality or validation and is regenerated on outgoing snapshots.
function sectionData(snapshot: PersonalizationSyncSnapshot): PersonalizationSyncSnapshot {
  return { meta: snapshot.meta, sections: snapshot.sections };
}

function mergeSelection(config: PersonalizationSyncConfig): PersonalizationMergeSelection {
  return { items: config.items, baselineIds: config.sections.map((section): PersonalizationSyncItemId => section.id) };
}

export class PersonalizationSyncComputeExecutor {
  private readonly tasks: AiraSyncSnapshotTask = new AiraSyncSnapshotTask();

  async mergeSnapshots(
    local: PersonalizationSyncSnapshot,
    remote: PersonalizationSyncSnapshot | null,
    config: PersonalizationSyncConfig,
    preferRemote: boolean = false,
    intent: PersonalizationSyncMergeIntent = 'ordinary'
  ): Promise<PersonalizationSyncMergeResult> {
    if (remote === null) {
      return { snapshot: await this.project(local), appliedRemoteCount: 0, shouldUpload: true };
    }
    const selection = mergeSelection(config);
    return this.tasks.run<PersonalizationSyncMergeResult>(
      () => new taskpool.Task('aira-personalization-merge', mergePersonalization, sectionData(local),
        sectionData(remote), selection, preferRemote, intent),
      () => new PersonalizationSyncMergeService().mergeSnapshots(local, remote, selection, preferRemote, intent)
    );
  }

  buildLocalApplyItemIds(
    local: PersonalizationSyncSnapshot,
    merged: PersonalizationSyncSnapshot,
    config: PersonalizationSyncConfig
  ): Promise<PersonalizationSyncItemId[]> {
    const selection = mergeSelection(config);
    return this.tasks.run<PersonalizationSyncItemId[]>(
      () => new taskpool.Task('aira-personalization-compare', comparePersonalization, sectionData(local),
        sectionData(merged), selection),
      () => new PersonalizationSyncMergeService().buildLocalApplyItemIds(local, merged, selection)
    );
  }

  backupFingerprint(snapshot: PersonalizationSyncSnapshot): Promise<string> {
    return this.tasks.run<string>(
      () => new taskpool.Task('aira-personalization-backup-digest', fingerprintBackup, sectionData(snapshot)),
      (): string => {
        const result = fingerprintBackup(snapshot);
        if (result.value === undefined) {
          throw new Error(result.errorMessage ?? '个性化备份校验失败。');
        }
        return result.value;
      }
    );
  }

  sectionsExactlyEqual(actual: PersonalizationSyncSnapshot, expected: PersonalizationSyncSnapshot): Promise<boolean> {
    return this.tasks.run<boolean>(
      () => new taskpool.Task('aira-personalization-confirm', confirmPersonalization, sectionData(actual),
        sectionData(expected)),
      () => new PersonalizationSyncSnapshotPolicy().areSnapshotSectionsExactlyEqual(actual, expected)
    );
  }

  project(snapshot: PersonalizationSyncSnapshot): Promise<PersonalizationSyncSnapshot> {
    return this.tasks.run<PersonalizationSyncSnapshot>(
      () => new taskpool.Task('aira-personalization-project', projectPersonalization, sectionData(snapshot)),
      () => new PersonalizationSyncMergeService().buildActiveProviderSnapshot(snapshot)
    );
  }

  async validate(snapshot: PersonalizationSyncSnapshot, label: string): Promise<PersonalizationSyncSnapshot> {
    await this.tasks.run<boolean>(
      () => new taskpool.Task('aira-personalization-validate', validatePersonalization, sectionData(snapshot), label),
      (): boolean => {
        new PersonalizationSyncSnapshotValidationService().validate(snapshot, label);
        return true;
      }
    );
    return snapshot;
  }
}
