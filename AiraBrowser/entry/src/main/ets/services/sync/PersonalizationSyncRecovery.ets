import {
  PersonalizationCorePreferencesPayload,
  PersonalizationSyncConfig,
  PersonalizationSyncRemoteState,
  PersonalizationSyncSection,
  PersonalizationSyncSnapshot
} from '../../common/models/PersonalizationSyncModels';
import { PersonalizationSyncSnapshotPolicy } from './PersonalizationSyncSnapshotService';
import { PersonalizationSyncSnapshotValidationService } from './PersonalizationSyncSnapshotValidationService';
import { SyncRecoveryTask } from './SyncRecoveryJournal';

// Only the portable core section is applied through multiple independent repositories.
// Never persist search URLs, activity, shortcuts, credentials or an entire snapshot here.
interface CoreApplyProgress {
  observed: PersonalizationSyncSection;
  target: PersonalizationSyncSection;
  unconfirmed?: boolean;
  creating?: boolean;
}

const CORE_NOT_SELECTED: string = '{"coreSelected":false}';

export class PersonalizationSyncRecovery {
  private readonly policy: PersonalizationSyncSnapshotPolicy = new PersonalizationSyncSnapshotPolicy();
  private readonly task: SyncRecoveryTask;
  private previous?: CoreApplyProgress;
  private current?: CoreApplyProgress;
  private rebased: boolean = false;

  constructor(task: SyncRecoveryTask) {
    this.task = task;
    const record = task.previous;
    if (!record || ((record.stage === 'reading' || record.stage === 'bookshelf') && !record.detail) ||
      record.detail === CORE_NOT_SELECTED) {
      return;
    }
    const previous = JSON.parse(record.detail || 'null') as CoreApplyProgress;
    const validation = new PersonalizationSyncSnapshotValidationService();
    if (!previous?.observed?.enabled || !previous.target?.enabled ||
      (previous.unconfirmed !== undefined && (previous.unconfirmed !== true || record.stage !== 'remote_write')) ||
      (previous.creating !== undefined && (typeof previous.creating !== 'boolean' || !previous.unconfirmed)) ||
      !validation.canUseSectionAsEnabled('core_preferences', previous.observed) ||
      !validation.canUseSectionAsEnabled('core_preferences', previous.target)) {
      throw new Error('个性化同步恢复记录不完整，已暂停写入。');
    }
    this.previous = previous;
  }

  needsCheckpoint(): boolean {
    const stage = this.task.previous?.stage;
    return stage === 'checkpoint' || stage === 'local_apply' || stage === 'remote_confirmed' || stage === 'remote_write';
  }

  // Merge against the newest validated head. The journal is comparison evidence, never
  // the source of a value to restore. Keep the physical snapshot for local-apply diffing.
  rebase(local: PersonalizationSyncSnapshot, remote: PersonalizationSyncRemoteState): PersonalizationSyncSnapshot {
    const current = local.sections.core_preferences;
    const progress = this.previous;
    this.rebased = false;
    if (progress === undefined) {
      return local;
    }
    if (remote.snapshot === null) {
      if (progress.unconfirmed && progress.creating) {
        return local;
      }
      throw new Error('同步源缺少上次的个性化设置，已暂停写入。');
    }
    const heads = remote.headSnapshots?.length ? remote.headSnapshots : [remote.snapshot];
    let latest: PersonalizationSyncSection | undefined;
    for (let index = 0; index < heads.length; index += 1) {
      const core = heads[index].sections.core_preferences;
      if (!core.enabled) {
        continue;
      }
      const next = this.policy.sanitizeSectionForProvider('core_preferences', core);
      latest = latest === undefined ? next : (next.updatedAt > latest.updatedAt
        ? this.policy.mergePreferredCorePreferencesSection(next, latest)
        : this.policy.mergePreferredCorePreferencesSection(latest, next));
    }
    if (latest === undefined) {
      throw new Error('同步源缺少上次的核心偏好，已暂停写入。');
    }
    if (!current?.enabled || (progress.unconfirmed &&
      !this.policy.areSectionPayloadsEqual('core_preferences', progress.target, latest))) {
      return local;
    }
    this.rebased = true;
    const payload = latest.payload as PersonalizationCorePreferencesPayload;
    const original = JSON.stringify(payload);
    const observed = progress.observed.payload as PersonalizationCorePreferencesPayload;
    const target = progress.target.payload as PersonalizationCorePreferencesPayload;
    const actual = current.payload as PersonalizationCorePreferencesPayload;
    if (actual.themeMode !== observed.themeMode && actual.themeMode !== target.themeMode) {
      payload.themeMode = actual.themeMode;
    }
    this.preserveEdits(payload.appearance!, actual.appearance!, observed.appearance!, target.appearance!);
    this.preserveEdits(payload.general!, actual.general!, observed.general!, target.general!);
    // The toolbar has its own clock and must retain the ordinary merge policy.
    const recovered = this.policy.mergePreferredCorePreferencesSection(latest, current);
    if (JSON.stringify(recovered.payload) !== original) {
      recovered.updatedAt = Math.max(latest.updatedAt + 1, current.updatedAt);
    }
    const sections: Record<string, PersonalizationSyncSection> = {};
    Object.keys(local.sections).forEach((id: string): void => {
      sections[id] = id === 'core_preferences' ? recovered : local.sections[id];
    });
    return { meta: local.meta, sections: sections };
  }

  // A first restore interrupted before its initial checkpoint has no persisted baseline.
  // Suppress first-sync remote preference for the rebased core only, never for collections.
  withCoreBaseline(config: PersonalizationSyncConfig): PersonalizationSyncConfig {
    if (config.sections.some((item): boolean => item.id === 'core_preferences')) {
      return config;
    }
    const sections = config.sections.slice();
    sections.push({ id: 'core_preferences', enabled: true, updatedAt: 0, checksum: '' });
    return {
      items: config.items, sections: sections, deletions: config.deletions,
      lastSyncAt: config.lastSyncAt, updatedAt: config.updatedAt
    };
  }

  plan(local: PersonalizationSyncSnapshot, merged: PersonalizationSyncSnapshot): void {
    const observed = local.sections.core_preferences;
    const target = merged.sections.core_preferences;
    this.current = observed?.enabled && target?.enabled ? {
      observed: this.policy.sanitizeSectionForProvider('core_preferences', observed),
      target: this.policy.sanitizeSectionForProvider('core_preferences', target)
    } : undefined;
  }

  async beforeUpload(creating: boolean): Promise<void> {
    // A failed retry must not forget edits that have yet to reach the remote.
    let pending: CoreApplyProgress | undefined;
    if (this.rebased && this.previous !== undefined) {
      pending = { observed: this.previous.observed, target: this.previous.target };
    } else if (this.current !== undefined) {
      pending = {
        observed: this.current.observed, target: this.current.target, unconfirmed: true, creating: creating
      };
    }
    await this.task.mark('remote_write', pending === undefined ? CORE_NOT_SELECTED : JSON.stringify(pending));
  }

  async mark(stage: 'remote_confirmed' | 'local_apply' | 'checkpoint'): Promise<void> {
    await this.task.mark(stage, this.current === undefined ? CORE_NOT_SELECTED : JSON.stringify(this.current));
  }

  async applied(payload: PersonalizationCorePreferencesPayload): Promise<void> {
    if (this.current === undefined) {
      return;
    }
    const observed = this.current.observed;
    if (JSON.stringify(observed.payload) !== JSON.stringify(payload)) {
      // Track the persisted value, including a possible user-visible normalization.
      // A later edit back to the original value is now distinguishable from an unapplied field.
      observed.payload = payload;
      await this.mark('local_apply');
    }
  }

  private preserveEdits(destination: Object, local: Object, observed: Object, target: Object): void {
    const fields = local as Record<string, Object>;
    const before = observed as Record<string, Object>;
    const after = target as Record<string, Object>;
    const result = destination as Record<string, Object>;
    Object.keys(fields).forEach((key: string): void => {
      const value = fields[key];
      if (value !== undefined && value !== before[key] && value !== after[key]) {
        result[key] = value;
      }
    });
  }
}
