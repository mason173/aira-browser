import { BrowserMigrationRepository } from '../../data/preferences/BrowserMigrationRepository';
import { PreferencesRepository } from '../../data/preferences/PreferencesRepository';

const WEB_VIDEO_TAKEOVER_DEFAULT_MIGRATION_ID: string = 'web_video_takeover_default_enabled_v1';

export interface BrowserExperimentMigrationResult {
  applied: boolean;
  reason: string;
}

export class BrowserExperimentMigrationCoordinator {
  private preferencesRepository: PreferencesRepository;
  private migrationRepository: BrowserMigrationRepository;

  constructor(
    preferencesRepository: PreferencesRepository,
    migrationRepository: BrowserMigrationRepository
  ) {
    this.preferencesRepository = preferencesRepository;
    this.migrationRepository = migrationRepository;
  }

  async enableDefaultWebVideoTakeoverIfNeeded(): Promise<BrowserExperimentMigrationResult> {
    await this.migrationRepository.initialize();
    if (this.migrationRepository.hasCompleted(WEB_VIDEO_TAKEOVER_DEFAULT_MIGRATION_ID)) {
      return {
        applied: false,
        reason: 'already_completed'
      };
    }

    const preferences = this.preferencesRepository.getPreferences();
    if (preferences.appServiceMode !== 'full') {
      return {
        applied: false,
        reason: 'not_full_mode'
      };
    }

    // Missing settings already receive the repository default. Preserve an explicit opt-out.
    await this.migrationRepository.markCompleted(WEB_VIDEO_TAKEOVER_DEFAULT_MIGRATION_ID);
    return {
      applied: false,
      reason: preferences.experiments.webVideoTakeoverEnabled ? 'already_enabled' : 'kept_disabled'
    };
  }
}
