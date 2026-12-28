import {
  PERSONALIZATION_SYNC_ITEM_IDS,
  PersonalizationCorePreferencesPayload,
  resolvePersonalizationSchemaVersion,
  PersonalizationSyncItemId,
  PersonalizationSyncItemSetting,
  PersonalizationSyncSection,
  PersonalizationSyncSnapshot
} from '../../common/models/PersonalizationSyncModels';
import { PersonalizationSyncMergeIntent, PersonalizationSyncSnapshotPolicy } from './PersonalizationSyncSnapshotService';
import { PersonalizationSyncSnapshotValidationService } from './PersonalizationSyncSnapshotValidationService';

export interface PersonalizationSyncMergeResult {
  snapshot: PersonalizationSyncSnapshot;
  appliedRemoteCount: number;
  shouldUpload: boolean;
}

// The baseline's presence matters here, not its potentially very large serialized content.
export interface PersonalizationMergeSelection {
  items: PersonalizationSyncItemSetting[];
  baselineIds: PersonalizationSyncItemId[];
}

export class PersonalizationSyncMergeService {
  private readonly snapshotService: PersonalizationSyncSnapshotPolicy = new PersonalizationSyncSnapshotPolicy();
  private readonly snapshotValidationService: PersonalizationSyncSnapshotValidationService =
    new PersonalizationSyncSnapshotValidationService();

  mergeSnapshots(
    localSnapshot: PersonalizationSyncSnapshot,
    remoteSnapshot: PersonalizationSyncSnapshot,
    config: PersonalizationMergeSelection,
    preferRemoteWithoutBaseline: boolean = false,
    intent: PersonalizationSyncMergeIntent = 'ordinary'
  ): PersonalizationSyncMergeResult {
    const remoteNeedsCleanup = this.hasNonPortableRemoteContent(remoteSnapshot);
    const activeRemoteSnapshot = this.buildActiveProviderSnapshot(remoteSnapshot, false);
    const mergedSections: Record<string, PersonalizationSyncSection> = {};
    let appliedRemoteCount = 0;
    for (let index = 0; index < PERSONALIZATION_SYNC_ITEM_IDS.length; index += 1) {
      const id = PERSONALIZATION_SYNC_ITEM_IDS[index];
      const localSection = localSnapshot.sections[id];
      const remoteSection = activeRemoteSnapshot.sections[id];
      if (!this.isItemSelected(config, id)) {
        const preservedSection = this.preserveUnselectedSection(id, localSection, remoteSection, intent);
        if (preservedSection !== undefined) {
          mergedSections[id] = preservedSection;
        }
        continue;
      }
      const activeRemoteSection = this.activatePortableSection(id, remoteSection);
      if (localSection === undefined && remoteSection === undefined) {
        continue;
      }
      if (localSection !== undefined && activeRemoteSection !== undefined) {
        if (id === 'core_preferences') {
          const useRemote = this.shouldUseRemoteSection(
            id,
            localSection,
            activeRemoteSection,
            config,
            preferRemoteWithoutBaseline
          );
          const preferredSection = useRemote ? activeRemoteSection : localSection;
          const alternateSection = useRemote ? localSection : activeRemoteSection;
          const mergedSection = this.snapshotService.mergePreferredCorePreferencesSection(
            preferredSection,
            alternateSection
          );
          mergedSections[id] = mergedSection;
          // Compare against the same completed layout on our private remote copy. An
          // old client dropping an unsupported action must not cause a write on every poll.
          const remoteCore = activeRemoteSection.payload as PersonalizationCorePreferencesPayload;
          if (remoteCore.toolbarLayout !== undefined) {
            const mergedCore = mergedSection.payload as PersonalizationCorePreferencesPayload;
            remoteCore.toolbarLayout = this.snapshotService.completeLegacyToolbar(
              remoteCore.toolbarLayout, mergedCore.toolbarLayout
            );
          }
          if (useRemote) {
            appliedRemoteCount += 1;
          }
          continue;
        }
        const mergedSection = this.snapshotService.mergeConcurrentSection(
          id,
          localSection,
          activeRemoteSection,
          intent
        );
        if (mergedSection !== undefined) {
          mergedSections[id] = mergedSection;
          continue;
        }
      }
      if (activeRemoteSection !== undefined &&
        this.shouldUseRemoteSection(
          id,
          localSection,
          activeRemoteSection,
          config,
          preferRemoteWithoutBaseline
        )) {
        mergedSections[id] = activeRemoteSection;
        appliedRemoteCount += 1;
        continue;
      }
      if (localSection !== undefined) {
        mergedSections[id] = localSection;
      }
    }
    const snapshot: PersonalizationSyncSnapshot = {
      meta: localSnapshot.meta,
      sections: mergedSections
    };
    const activeSnapshot = this.buildActiveProviderSnapshot(snapshot);
    const contentDiffers = !this.snapshotService.areSnapshotContentsEqual(activeSnapshot, activeRemoteSnapshot);
    return {
      snapshot: activeSnapshot,
      appliedRemoteCount: appliedRemoteCount,
      shouldUpload: contentDiffers || remoteNeedsCleanup
    };
  }

  private shouldUseRemoteSection(
    id: PersonalizationSyncItemId,
    localSection: PersonalizationSyncSection | undefined,
    remoteSection: PersonalizationSyncSection,
    config: PersonalizationMergeSelection,
    preferRemoteWithoutBaseline: boolean
  ): boolean {
    if (localSection === undefined) {
      return true;
    }
    const localItem = config.items.find((item) => item.id === id);
    const localToggleExplicitAt = this.normalizeTimestamp(localItem?.updatedAt);
    if (preferRemoteWithoutBaseline && localToggleExplicitAt <= 0 &&
      config.baselineIds.indexOf(id) < 0) {
      return true;
    }
    return this.normalizeTimestamp(remoteSection.updatedAt) > this.normalizeTimestamp(localSection.updatedAt);
  }

  private preserveUnselectedSection(
    id: PersonalizationSyncItemId,
    localSection: PersonalizationSyncSection | undefined,
    remoteSection: PersonalizationSyncSection | undefined,
    intent: PersonalizationSyncMergeIntent = 'ordinary'
  ): PersonalizationSyncSection | undefined {
    if (localSection === undefined) {
      return remoteSection;
    }
    if (remoteSection === undefined) {
      return localSection;
    }
    const localContent = this.activatePortableSection(id, localSection);
    const remoteContent = this.activatePortableSection(id, remoteSection);
    if (localContent === undefined) {
      return remoteSection;
    }
    if (remoteContent === undefined) {
      return localSection;
    }
    const mergedSection = this.snapshotService.mergeConcurrentSection(id, localContent, remoteContent, intent);
    if (mergedSection !== undefined) {
      return mergedSection;
    }
    return this.normalizeTimestamp(remoteContent.updatedAt) > this.normalizeTimestamp(localContent.updatedAt)
      ? remoteContent
      : localContent;
  }

  activatePortableSection(
    id: PersonalizationSyncItemId,
    section: PersonalizationSyncSection | undefined
  ): PersonalizationSyncSection | undefined {
    if (section === undefined) {
      return undefined;
    }
    if (section.enabled !== false) {
      return section;
    }
    if (!this.snapshotValidationService.canUseSectionAsEnabled(id, section)) {
      return undefined;
    }
    return {
      enabled: true,
      updatedAt: section.updatedAt,
      payload: section.payload
    };
  }

  private isItemSelected(config: PersonalizationMergeSelection, id: PersonalizationSyncItemId): boolean {
    const item = config.items.find((candidate) => candidate.id === id);
    return item === undefined || item.enabled !== false;
  }

  buildLocalApplyItemIds(
    localSnapshot: PersonalizationSyncSnapshot,
    mergedSnapshot: PersonalizationSyncSnapshot,
    config: PersonalizationMergeSelection
  ): PersonalizationSyncItemId[] {
    const itemIds: PersonalizationSyncItemId[] = [];
    for (let index = 0; index < PERSONALIZATION_SYNC_ITEM_IDS.length; index += 1) {
      const id = PERSONALIZATION_SYNC_ITEM_IDS[index];
      if (!this.isItemSelected(config, id)) {
        continue;
      }
      const localSection = this.activatePortableSection(id, localSnapshot.sections[id]);
      const mergedSection = this.activatePortableSection(id, mergedSnapshot.sections[id]);
      const payloadSame = this.snapshotService.areSectionPayloadsEqual(id, localSection, mergedSection);
      const applyRequired = mergedSection !== undefined && !payloadSame;
      if (applyRequired) {
        itemIds.push(id);
      }
    }
    return itemIds;
  }

  private normalizeTimestamp(value: number | undefined): number {
    const numberValue = Number(value ?? 0);
    if (!Number.isFinite(numberValue) || numberValue < 0) {
      return 0;
    }
    return Math.floor(numberValue);
  }

  buildActiveProviderSnapshot(
    snapshot: PersonalizationSyncSnapshot,
    checksum: boolean = true
  ): PersonalizationSyncSnapshot {
    const sections: Record<string, PersonalizationSyncSection> = {};
    PERSONALIZATION_SYNC_ITEM_IDS.forEach((id: PersonalizationSyncItemId): void => {
      const activeSection = snapshot.sections[id];
      if (activeSection !== undefined) {
        sections[id] = this.snapshotService.sanitizeSectionForProvider(id, activeSection);
      }
    });
    return {
      meta: {
        version: resolvePersonalizationSchemaVersion(sections),
        deviceId: snapshot.meta.deviceId,
        generatedAt: snapshot.meta.generatedAt
      },
      sections: sections,
      checksum: checksum ? JSON.stringify(sections) : undefined
    };
  }

  private hasNonPortableRemoteContent(snapshot: PersonalizationSyncSnapshot): boolean {
    const sectionIds = Object.keys(snapshot.sections);
    if (sectionIds.some((id: string): boolean => {
      return PERSONALIZATION_SYNC_ITEM_IDS.indexOf(id as PersonalizationSyncItemId) < 0;
    })) {
      return true;
    }
    return PERSONALIZATION_SYNC_ITEM_IDS.some((id: PersonalizationSyncItemId): boolean => {
      return !this.snapshotService.isSectionCanonicalForProvider(id, snapshot.sections[id]);
    });
  }
}
