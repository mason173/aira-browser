import { sharedSyncRecoveryJournal, SyncRecoveryTask } from './SyncRecoveryJournal';
import { PersonalizationSyncRecovery } from './PersonalizationSyncRecovery';
import { PersonalizationSyncComputeExecutor } from './PersonalizationSyncComputeExecutor';
import { PersonalizationSyncMergeResult, PersonalizationSyncMergeService } from './PersonalizationSyncMergeService';
import {
  PERSONALIZATION_SYNC_WRITE_CONFLICT
} from '../../common/constants/SyncFlowErrorCodes';
import {
  PERSONALIZATION_SYNC_ITEM_IDS,
  PersonalizationActivityHeatmapPayload,
  PersonalizationSyncConfig,
  PersonalizationSyncItemId,
  PersonalizationSyncItemSetting,
  PersonalizationSyncRemoteStore,
  PersonalizationSyncRemoteState,
  PersonalizationSyncRunResult,
  PersonalizationSyncSection,
  PersonalizationSyncSnapshot
} from '../../common/models/PersonalizationSyncModels';
import {
  AiraSyncProviderKind,
  AiraSyncSettings,
  resolveAiraHuaweiAccountIdentity,
  resolveAiraSyncProviderRuntimeState
} from '../../common/models/AiraSyncModels';
import { MembershipFeature } from '../../features/membership/MembershipFeature';
import { PersonalizationSyncConfigStore } from '../../data/sync/PersonalizationSyncConfigStore';
import { AiraSyncConfigStore } from './AiraSyncConfigStore';
import { createAiraCloudPersonalizationRemoteStore } from './AiraCloudPersonalizationRemoteStore';
import {
  PersonalizationCoreApplyProgress,
  PersonalizationSyncMergeIntent,
  PersonalizationSyncSnapshotService
} from './PersonalizationSyncSnapshotService';
import { WebdavPersonalizationSyncStore } from '../../data/sync/WebdavPersonalizationSyncStore';
import { HuaweiSpacePersonalizationSyncStore } from '../../data/sync/HuaweiSpacePersonalizationSyncStore';
import { AiraSyncWorkThrottleService } from './AiraSyncWorkThrottleService';
import { AiraSyncJankProbe } from '../../common/debug/AiraSyncJankProbe';
import { SyncAdditionalBackupPolicyService } from './SyncAdditionalBackupPolicyService';
import { PersonalizationSyncSnapshotValidationService } from './PersonalizationSyncSnapshotValidationService';
import {
  NovelBookshelfSyncRunResult,
  NovelBookshelfSyncSelectionState,
  NovelBookshelfSyncSnapshot
} from '../../common/models/NovelBookshelfSyncModels';
import { NovelBookshelfSyncModule } from './NovelBookshelfSyncModule';
import { AIRA_DISTRIBUTION_CAPABILITY_OWNER } from '../../common/config/AiraDistributionCapabilityOwner';
import { AIRA_PERSONAL_SERVER_INSTANCE_SERVICE } from './AiraPersonalServerInstanceService';

const PERSONALIZATION_SYNC_WRITE_MAX_ATTEMPTS: number = 3;

export type PersonalizationSyncRemoteStoreFactory = (
  remoteKind: AiraSyncProviderKind,
  settings: AiraSyncSettings
) => PersonalizationSyncRemoteStore;

interface PersonalizationBackupProgress {
  revision: string;
  fingerprint: string;
  withBookshelf: boolean;
  bookshelfRevision?: string;
  bookshelfChecksum?: string;
}

export interface PersonalizationSyncOptions {
  allowWithoutActiveSync?: boolean;
  targetRemoteKind?: AiraSyncProviderKind;
  targetMergeIntent?: PersonalizationSyncMergeIntent;
  skipBackupWrites?: boolean;
  forceBackupWrites?: boolean;
}

export class PersonalizationSyncService {
  private configStore: PersonalizationSyncConfigStore;
  private syncConfigStore: AiraSyncConfigStore;
  private membershipFeature: MembershipFeature;
  private snapshotService: PersonalizationSyncSnapshotService;
  private remoteStoreFactory: PersonalizationSyncRemoteStoreFactory;
  private syncPromise?: Promise<PersonalizationSyncRunResult>;
  private syncPromiseAllowsWithoutActiveSync: boolean = false;
  private additionalBackupPolicyService: SyncAdditionalBackupPolicyService =
    new SyncAdditionalBackupPolicyService();
  private snapshotValidationService: PersonalizationSyncSnapshotValidationService =
    new PersonalizationSyncSnapshotValidationService();
  private novelBookshelfSyncModule?: NovelBookshelfSyncModule;
  private readonly compute: PersonalizationSyncComputeExecutor = new PersonalizationSyncComputeExecutor();
  private readonly mergeService: PersonalizationSyncMergeService = new PersonalizationSyncMergeService();
  private workThrottle: AiraSyncWorkThrottleService = new AiraSyncWorkThrottleService();

  constructor(
    configStore: PersonalizationSyncConfigStore,
    syncConfigStore: AiraSyncConfigStore,
    membershipFeature: MembershipFeature,
    snapshotService: PersonalizationSyncSnapshotService,
    remoteStoreFactory?: PersonalizationSyncRemoteStoreFactory,
    novelBookshelfSyncModule?: NovelBookshelfSyncModule
  ) {
    this.configStore = configStore;
    this.syncConfigStore = syncConfigStore;
    this.membershipFeature = membershipFeature;
    this.snapshotService = snapshotService;
    this.novelBookshelfSyncModule = novelBookshelfSyncModule;
    this.remoteStoreFactory = remoteStoreFactory ?? ((remoteKind: AiraSyncProviderKind, settings: AiraSyncSettings) => {
      if (remoteKind === 'webdav') {
        return new WebdavPersonalizationSyncStore(settings.webdav);
      }
      if (remoteKind === 'huawei_space') {
        return new HuaweiSpacePersonalizationSyncStore(
          settings.huaweiSpace.uid,
          settings.huaweiSpace.databaseName
        );
      }
      if (remoteKind === 'self_hosted') {
        return AIRA_PERSONAL_SERVER_INSTANCE_SERVICE.createPersonalizationStore(settings);
      }
      return createAiraCloudPersonalizationRemoteStore(settings.huaweiCloud.uid);
    });
  }

  async buildLocalBackupSnapshot(): Promise<PersonalizationSyncSnapshot> {
    await this.configStore.initialize();
    const settings = await this.syncConfigStore.initialize();
    const config = this.buildLocalBackupConfig(this.configStore.getConfig());
    const snapshot = await this.snapshotService.buildLocalSnapshot(
      this.buildDeviceId(settings),
      config,
      Date.now(),
      this.resolveAccountUid(settings)
    );
    const activitySection = snapshot.sections.activity_heatmap;
    snapshot.sections.activity_heatmap = {
      enabled: true,
      updatedAt: activitySection.updatedAt,
      payload: this.snapshotService.buildLocalBackupActivityHeatmapPayload()
    };
    return this.snapshotValidationService.validate(snapshot, '本地备份');
  }

  async importLocalBackupSnapshot(snapshot: PersonalizationSyncSnapshot): Promise<number> {
    const incoming = this.snapshotValidationService.validate(snapshot, '本地备份');
    await this.configStore.initialize();
    const settings = await this.syncConfigStore.initialize();
    const config = this.buildLocalBackupConfig(this.configStore.getConfig());
    const deviceId = this.buildDeviceId(settings);
    const accountUid = this.resolveAccountUid(settings);
    const local = await this.snapshotService.buildLocalSnapshot(
      deviceId,
      config,
      Date.now(),
      accountUid
    );
    let appliedCount = 0;
    for (let index = 0; index < PERSONALIZATION_SYNC_ITEM_IDS.length; index += 1) {
      const id = PERSONALIZATION_SYNC_ITEM_IDS[index];
      const incomingSection = this.mergeService.activatePortableSection(id, incoming.sections[id]);
      if (incomingSection === undefined) {
        continue;
      }
      const localSection = this.mergeService.activatePortableSection(id, local.sections[id]);
      if (id === 'activity_heatmap') {
        await this.snapshotService.applyLocalBackupActivityHeatmapPayload(
          incomingSection.payload as PersonalizationActivityHeatmapPayload,
          accountUid
        );
        appliedCount += 1;
        continue;
      }
      let applyingSection = incomingSection;
      if (id !== 'core_preferences' && localSection !== undefined) {
        applyingSection = this.snapshotService.mergeLocalBackupSection(
          id,
          localSection,
          incomingSection
        ) ?? incomingSection;
      }
      await this.snapshotService.applySection(id, applyingSection, deviceId, accountUid);
      appliedCount += 1;
    }
    return appliedCount;
  }

  validateLocalBackupSnapshot(snapshot: PersonalizationSyncSnapshot): PersonalizationSyncSnapshot {
    return this.snapshotValidationService.validate(snapshot, '本地备份');
  }

  async syncNow(options: PersonalizationSyncOptions = {}): Promise<PersonalizationSyncRunResult> {
    const allowWithoutActiveSync = options.allowWithoutActiveSync === true;
    if (this.syncPromise !== undefined) {
      if ((allowWithoutActiveSync && !this.syncPromiseAllowsWithoutActiveSync) ||
        options.targetRemoteKind !== undefined || options.skipBackupWrites === true ||
        options.forceBackupWrites === true) {
        return this.syncPromise
          .catch((_error: Error) => this.buildResult(false, '个性化设置暂时未同步。', 0, false))
          .then(() => this.syncNow(options));
      }
      return this.syncPromise;
    }
    const promise = this.runSyncNow(options)
      .finally(() => {
        if (this.syncPromise === promise) {
          this.syncPromise = undefined;
          this.syncPromiseAllowsWithoutActiveSync = false;
        }
      });
    this.syncPromise = promise;
    this.syncPromiseAllowsWithoutActiveSync = allowWithoutActiveSync;
    return this.syncPromise;
  }

  buildCorePreferencesFingerprint(): string {
    return this.snapshotService.buildCorePreferencesFingerprint();
  }

  async initializeNovelBookshelfSelection(): Promise<NovelBookshelfSyncSelectionState> {
    await this.syncConfigStore.initialize();
    const settings: AiraSyncSettings = this.syncConfigStore.getSettings();
    if (this.novelBookshelfSyncModule === undefined) {
      return { initialized: true, enabled: false, updatedAt: 0 };
    }
    return this.novelBookshelfSyncModule.initialize(settings.remoteKind !== 'none');
  }

  async setNovelBookshelfSelection(enabled: boolean): Promise<NovelBookshelfSyncSelectionState> {
    const selection: NovelBookshelfSyncSelectionState = await this.initializeNovelBookshelfSelection();
    if (this.novelBookshelfSyncModule === undefined || selection.enabled === enabled) {
      return selection;
    }
    const settings: AiraSyncSettings = this.syncConfigStore.getSettings();
    if (enabled && settings.remoteKind !== 'none') {
      await this.assertProviderEligible(settings.remoteKind);
      await this.novelBookshelfSyncModule.sync(
        settings.remoteKind,
        settings,
        this.buildDeviceId(settings),
        'active',
        'ordinary',
        () => this.assertCurrentTarget(settings, settings.remoteKind as AiraSyncProviderKind)
      );
    }
    return this.novelBookshelfSyncModule.setSelection(enabled);
  }

  async restoreNovelBookshelfSelection(enabled: boolean): Promise<NovelBookshelfSyncSelectionState> {
    await this.initializeNovelBookshelfSelection();
    if (this.novelBookshelfSyncModule === undefined) {
      return { initialized: true, enabled: false, updatedAt: 0 };
    }
    return this.novelBookshelfSyncModule.setSelection(enabled);
  }

  async syncToProvider(
    remoteKind: AiraSyncProviderKind,
    targetMergeIntent?: PersonalizationSyncMergeIntent
  ): Promise<PersonalizationSyncRunResult> {
    const result = await this.syncNow({
      allowWithoutActiveSync: true,
      targetRemoteKind: remoteKind,
      targetMergeIntent: targetMergeIntent,
      skipBackupWrites: true
    });
    if (!result.ok) {
      throw new Error(result.message);
    }
    return result;
  }

  async writeAdditionalBackup(remoteKind: AiraSyncProviderKind): Promise<void> {
    await this.configStore.initialize();
    await this.syncConfigStore.initialize();
    const settings = this.syncConfigStore.getSettings();
    if (settings.personalizationSyncEnabled !== true) {
      return;
    }
    if (remoteKind !== 'webdav') {
      throw new Error('额外备份只能使用 WebDAV。');
    }
    if (!this.isProviderConfigured(settings, remoteKind)) {
      throw new Error('目标同步方式尚未完成个性化同步配置。');
    }
    await this.assertProviderEligible(remoteKind);
    const currentResult = await this.syncNow({ skipBackupWrites: true });
    if (!currentResult.ok) {
      throw new Error(currentResult.message);
    }
    const currentSettings = this.syncConfigStore.getSettings();
    const activeProvider = this.resolveActiveProvider(currentSettings);
    if (activeProvider === undefined) {
      throw new Error('请先选择主同步方式。');
    }
    const assertCurrent = (): void => {
      this.assertCurrentTarget(settings, remoteKind);
      this.assertCurrentTarget(settings, activeProvider);
    };
    assertCurrent();
    const activeRemoteStore = this.remoteStoreFactory(activeProvider, currentSettings);
    const activeRemoteState = await this.readValidatedRemoteState(activeRemoteStore, '当前同步方式');
    const config = this.configStore.getConfig();
    const deviceId = this.buildDeviceId(currentSettings);
    const localSnapshot = await this.compute.project(await this.snapshotService.buildLocalSnapshot(
      deviceId,
      config,
      Date.now(),
      this.resolveAccountUid(currentSettings)
    ));
    const activeMergeResult = await this.mergeRemoteHeads(localSnapshot, activeRemoteState, config);
    try {
      const selection = await this.initializeNovelBookshelfSelection();
      const shelf = selection.enabled ? await this.novelBookshelfSyncModule?.buildLocalSnapshot(deviceId) : undefined;
      await this.writeBackupPair(currentSettings, remoteKind, deviceId, activeMergeResult.snapshot, assertCurrent, shelf);
    } catch (error) {
      const message = error instanceof Error ? error.message : JSON.stringify(error);
      assertCurrent();
      await this.syncConfigStore.saveProviderRuntimeState(
        remoteKind,
        'degraded',
        message,
        false,
        'personalization_backup'
      );
      throw new Error(message);
    }
  }

  private async runSyncNow(options: PersonalizationSyncOptions): Promise<PersonalizationSyncRunResult> {
    await this.configStore.initialize();
    await this.syncConfigStore.initialize();
    const settings = this.syncConfigStore.getSettings();
    if (settings.personalizationSyncEnabled !== true && options.allowWithoutActiveSync !== true) {
      return this.buildResult(false, '请先开启同步后再同步个性化设置。', 0, false);
    }
    const activeProvider = options.targetRemoteKind ?? this.resolveActiveProvider(settings);
    if (activeProvider === undefined) {
      return this.buildResult(false, '请先选择同步方式。', 0, false);
    }
    await this.assertProviderEligible(activeProvider);
    const assertCurrent = (): void => this.assertCurrentTarget(settings, activeProvider);
    assertCurrent();
    const switching = options.targetRemoteKind !== undefined && settings.remoteKind !== 'none' &&
      (settings.remoteKind !== activeProvider ||
        (activeProvider === 'webdav' && options.targetMergeIntent === 'provider-switch'));
    const deferred = settings.remoteKind === activeProvider &&
      resolveAiraSyncProviderRuntimeState(settings, activeProvider).personalization.providerSwitchPending === true;
    const mergeIntent: PersonalizationSyncMergeIntent = switching || deferred ? 'provider-switch' : 'ordinary';
    let config = this.configStore.getConfig();
    const deviceId = this.buildDeviceId(settings);
    const remoteStore = this.remoteStoreFactory(activeProvider, settings);
    let mergeResult: PersonalizationSyncMergeResult | undefined = undefined;
    let bookshelfResult: NovelBookshelfSyncRunResult | undefined = undefined;
    let completedLocalSnapshot: PersonalizationSyncSnapshot | undefined = undefined;
    let completedRevision: string = '';
    const task = await sharedSyncRecoveryJournal.open(settings, activeProvider, 'personalization');
    try {
      const recovery = new PersonalizationSyncRecovery(task);
      for (let attempt = 0; attempt < PERSONALIZATION_SYNC_WRITE_MAX_ATTEMPTS; attempt += 1) {
        const remoteState = await AiraSyncJankProbe.measure('personalization_remote_read', () => this.readValidatedRemoteState(remoteStore, '同步源'));
        await this.workThrottle.afterStage();
        assertCurrent();
        config = this.configStore.getConfig();
        const physicalSnapshot = await AiraSyncJankProbe.measure('personalization_local_snapshot', () => this.snapshotService.buildLocalSnapshot(
          deviceId,
          config,
          Date.now(),
          this.resolveAccountUid(settings)
        ));
        completedLocalSnapshot = physicalSnapshot;
        const localBaseSnapshot = recovery.rebase(physicalSnapshot, remoteState);
        if (localBaseSnapshot !== physicalSnapshot) {
          config = recovery.withCoreBaseline(config);
        }
        await this.workThrottle.afterStage();
        mergeResult = await AiraSyncJankProbe.measure('personalization_merge', () => this.mergeRemoteHeads(localBaseSnapshot, remoteState, config, mergeIntent));
        await this.workThrottle.afterStage();
        recovery.plan(physicalSnapshot, mergeResult.snapshot);
        if (!mergeResult.shouldUpload) {
          completedRevision = remoteState.revision;
          break;
        }
        try {
          const outgoingSnapshot = await this.compute.validate(
            mergeResult.snapshot,
            '待写入同步源的'
          );
          assertCurrent();
          await recovery.beforeUpload(remoteState.snapshot === null);
          assertCurrent();
          const writeResult = await AiraSyncJankProbe.measure('personalization_remote_write', () => remoteStore.writeSnapshot(
            deviceId,
            outgoingSnapshot,
            remoteState.revision
          ));
          const writtenRevision = this.requireConfirmedRevision(writeResult.revision, '同步源');
          const confirmedState = await AiraSyncJankProbe.measure('personalization_remote_confirm', () => this.confirmRemoteSnapshot(
            remoteStore,
            outgoingSnapshot,
            writtenRevision,
            '同步源'
          ));
          completedRevision = confirmedState.revision;
          await recovery.mark('remote_confirmed');
          break;
        } catch (error) {
          const message = error instanceof Error ? error.message : JSON.stringify(error);
          if (!this.isWriteConflict(new Error(message)) || attempt + 1 >= PERSONALIZATION_SYNC_WRITE_MAX_ATTEMPTS) {
            throw new Error(message);
          }
          mergeResult = undefined;
        }
      }
      if (mergeResult === undefined || completedLocalSnapshot === undefined) {
        throw new Error('个性化同步并发更新较多，请稍后重试。');
      }
      const completedMergeResult = mergeResult as PersonalizationSyncMergeResult;
      const localApplyItemIds = await this.compute.buildLocalApplyItemIds(
        completedLocalSnapshot,
        completedMergeResult.snapshot,
        config
      );
      if (localApplyItemIds.length > 0) {
        await this.workThrottle.beforeMainThreadWrite();
        assertCurrent();
        await recovery.mark('local_apply');
        const observedCore = completedLocalSnapshot.sections.core_preferences;
        await AiraSyncJankProbe.measure('personalization_local_apply', () => this.applyMergedSnapshot(
          completedMergeResult.snapshot, localApplyItemIds, assertCurrent, observedCore,
          async (payload): Promise<void> => {
            await recovery.applied(payload);
            assertCurrent();
          }
        ));
      }
      if (localApplyItemIds.length > 0 || completedMergeResult.shouldUpload || recovery.needsCheckpoint()) {
        await this.workThrottle.afterBatchItem(1);
        await recovery.mark('checkpoint');
        await AiraSyncJankProbe.measure('personalization_persist', async () => {
          const states = await this.snapshotService.buildLocalSectionStates(completedMergeResult.snapshot, config);
          assertCurrent();
          return this.configStore.saveSectionStates(
            states,
            Date.now(),
            this.snapshotService.buildLocalDeletionStates(completedMergeResult.snapshot, config),
            assertCurrent
          );
        });
      }
      const bookshelfSelection: NovelBookshelfSyncSelectionState =
        await this.initializeNovelBookshelfSelection();
      if (bookshelfSelection.enabled && this.novelBookshelfSyncModule !== undefined) {
        await this.workThrottle.afterBatchItem(1);
        assertCurrent();
        await task.mark('bookshelf', '');
        assertCurrent();
        const bookshelfSpan = AiraSyncJankProbe.beginStage('novel_bookshelf_sync');
        try {
          bookshelfResult = await this.novelBookshelfSyncModule.sync(
            activeProvider,
            settings,
            deviceId,
            'active',
            mergeIntent,
            assertCurrent
          );
        } finally {
          AiraSyncJankProbe.endStage(bookshelfSpan);
        }
      }
      assertCurrent();
      await this.syncConfigStore.saveProviderRuntimeState(
        activeProvider,
        'healthy',
        '',
        true,
        'personalization',
        completedRevision
      );
    } catch (error) {
      const message = error instanceof Error ? error.message : JSON.stringify(error);
      assertCurrent();
      await this.syncConfigStore.saveProviderRuntimeState(activeProvider, 'unavailable', message, false, 'personalization');
      throw new Error(message);
    }
    const completedMergeResult = mergeResult as PersonalizationSyncMergeResult;
    const backupFailureCount = options.skipBackupWrites === true
      ? 0
      : await AiraSyncJankProbe.measure('personalization_backup', () => this.writeBackupSnapshots(
        settings,
        deviceId,
        completedMergeResult.snapshot,
        options.forceBackupWrites === true,
        bookshelfResult?.snapshot
      ));
    await task.complete();
    const appliedRemoteCount: number = completedMergeResult.appliedRemoteCount +
      (bookshelfResult?.appliedRemoteCount ?? 0);
    const uploaded: boolean = completedMergeResult.shouldUpload || bookshelfResult?.uploaded === true;
    const legacyContentSelected: boolean = config.items.some((item): boolean => item.enabled);
    const syncedContentLabel: string = bookshelfResult === undefined
      ? '个性化设置'
      : (legacyContentSelected ? '个性化设置和小说书架' : '小说书架');
    const message = appliedRemoteCount > 0
      ? `已恢复 ${appliedRemoteCount} 项并完成同步。`
      : (uploaded ? `${syncedContentLabel}已同步。` : `${syncedContentLabel}已是最新。`);
    const finalMessage = backupFailureCount > 0
      ? `${message} ${backupFailureCount} 个附加备份位置暂未写入。`
      : message;
    return this.buildResult(
      true,
      finalMessage,
      appliedRemoteCount,
      uploaded
    );
  }

  private async mergeRemoteHeads(
    localSnapshot: PersonalizationSyncSnapshot,
    remoteState: PersonalizationSyncRemoteState,
    config: PersonalizationSyncConfig,
    intent: PersonalizationSyncMergeIntent = 'ordinary'
  ): Promise<PersonalizationSyncMergeResult> {
    const headSnapshots = Array.isArray(remoteState.headSnapshots) && remoteState.headSnapshots.length > 0
      ? remoteState.headSnapshots
      : (remoteState.snapshot === null ? [] : [remoteState.snapshot]);
    if (headSnapshots.length <= 0) {
      return this.compute.mergeSnapshots(localSnapshot, null, config);
    }
    let aggregateSnapshot = localSnapshot;
    let appliedRemoteCount = 0;
    let shouldUpload = headSnapshots.length > 1;
    for (let index = 0; index < headSnapshots.length; index += 1) {
      await this.workThrottle.afterBatchItem(index + 1);
      const result = await this.compute.mergeSnapshots(
        aggregateSnapshot,
        headSnapshots[index],
        config,
        index === 0,
        intent
      );
      aggregateSnapshot = result.snapshot;
      appliedRemoteCount += result.appliedRemoteCount;
      shouldUpload = shouldUpload || result.shouldUpload;
    }
    return {
      snapshot: aggregateSnapshot,
      appliedRemoteCount: appliedRemoteCount,
      shouldUpload: shouldUpload
    };
  }

  private async applyRemoteSection(
    id: PersonalizationSyncItemId,
    section: PersonalizationSyncSection,
    onCoreApplied: PersonalizationCoreApplyProgress
  ): Promise<void> {
    if (section.enabled === false) {
      return;
    }
    const settings = this.syncConfigStore.getSettings();
    await this.snapshotService.applySection(
      id,
      section,
      this.buildDeviceId(settings),
      this.resolveAccountUid(settings),
      onCoreApplied
    );
  }

  private async applyMergedSnapshot(
    snapshot: PersonalizationSyncSnapshot,
    itemIds: PersonalizationSyncItemId[],
    assertCurrent: () => void,
    observedCore: PersonalizationSyncSection,
    onCoreApplied: PersonalizationCoreApplyProgress
  ): Promise<void> {
    const startedAt = Date.now();
    AiraSyncJankProbe.markExtra('personalization_local_apply_start', `items=${itemIds.length}`);
    for (let index = 0; index < itemIds.length; index += 1) {
      await this.workThrottle.afterBatchItem(index + 1);
      assertCurrent();
      const id = itemIds[index];
      const section = this.mergeService.activatePortableSection(id, snapshot.sections[id]);
      if (section !== undefined) {
        if (id === 'core_preferences' &&
          this.snapshotService.buildCorePreferencesFingerprint() !== JSON.stringify(observedCore.payload)) {
          throw new Error('本机个性化设置已更新，请重新同步。');
        }
        await this.applyRemoteSection(id, section, onCoreApplied);
      }
    }
    AiraSyncJankProbe.endExtra('personalization_local_apply', startedAt, `items=${itemIds.length}`);
  }

  private assertCurrentTarget(settings: AiraSyncSettings, target: AiraSyncProviderKind): void {
    if (!this.syncConfigStore.isPersonalizationTargetCurrent(settings, target)) {
      throw new Error('同步账号或配置已更改，请重新同步。');
    }
  }

  private buildDeviceId(settings: AiraSyncSettings): string {
    const sourceId = `${settings.sourceId ?? ''}`.trim();
    return sourceId.length > 0 ? sourceId : 'aira-personalization-device';
  }

  private resolveActiveProvider(settings: AiraSyncSettings): AiraSyncProviderKind | undefined {
    const activeProvider = settings.remoteKind;
    if ((activeProvider === 'aira_cloud' && AIRA_DISTRIBUTION_CAPABILITY_OWNER.isAvailable('aira_cloud')) ||
      activeProvider === 'webdav' ||
      activeProvider === 'self_hosted' ||
      (activeProvider === 'huawei_space' && AIRA_DISTRIBUTION_CAPABILITY_OWNER.isAvailable('huawei_space'))) {
      return activeProvider;
    }
    return undefined;
  }

  private isProviderConfigured(settings: AiraSyncSettings, remoteKind: AiraSyncProviderKind): boolean {
    if (remoteKind === 'aira_cloud') {
      return AIRA_DISTRIBUTION_CAPABILITY_OWNER.isAvailable('aira_cloud') &&
        settings.huaweiCloud.uid.trim().length > 0;
    }
    if (remoteKind === 'huawei_space') {
      return AIRA_DISTRIBUTION_CAPABILITY_OWNER.isAvailable('huawei_space') &&
        settings.huaweiSpace.uid.trim().length > 0;
    }
    if (remoteKind === 'self_hosted') {
      try {
        AIRA_PERSONAL_SERVER_INSTANCE_SERVICE.requireConfigured(settings);
        return true;
      } catch (_error) {
        return false;
      }
    }
    return settings.webdav.endpoint.trim().length > 0;
  }

  private async assertProviderEligible(remoteKind: AiraSyncProviderKind): Promise<void> {
    if (remoteKind === 'self_hosted') {
      AIRA_PERSONAL_SERVER_INSTANCE_SERVICE.requireConfigured(this.syncConfigStore.getSettings());
      return;
    }
    if (remoteKind !== 'aira_cloud') {
      if (remoteKind === 'huawei_space' && !AIRA_DISTRIBUTION_CAPABILITY_OWNER.isAvailable('huawei_space')) {
        throw new Error(AIRA_DISTRIBUTION_CAPABILITY_OWNER.resolveUnavailableReason('huawei_space'));
      }
      return;
    }
    if (!AIRA_DISTRIBUTION_CAPABILITY_OWNER.isAvailable('aira_cloud')) {
      throw new Error(AIRA_DISTRIBUTION_CAPABILITY_OWNER.resolveUnavailableReason('aira_cloud'));
    }
    await this.membershipFeature.refreshState({ force: false });
    if (this.membershipFeature.getState().plan !== 'pro') {
      throw new Error('Aira 云同步需要 Aira Pro；华为云空间和 WebDAV 个性化同步免费。');
    }
  }

  private async writeBackupSnapshots(
    settings: AiraSyncSettings,
    deviceId: string,
    snapshot: PersonalizationSyncSnapshot,
    forceBackupWrites: boolean = false,
    bookshelfSnapshot?: NovelBookshelfSyncSnapshot
  ): Promise<number> {
    const backupKinds = (settings.additionalBackupRemoteKinds ?? []).filter(
      (kind: AiraSyncProviderKind): boolean => kind === 'webdav'
    );
    const due = this.additionalBackupPolicyService.shouldWriteBackups(settings, 'personalization', forceBackupWrites);
    if (!due && !this.additionalBackupPolicyService.isEnabled(settings)) {
      return 0;
    }
    let failureCount = 0;
    for (let index = 0; index < backupKinds.length; index += 1) {
      const remoteKind = backupKinds[index];
      const assertCurrent = (): void => {
        this.assertCurrentTarget(settings, remoteKind);
        if (settings.remoteKind !== 'none') {
          this.assertCurrentTarget(settings, settings.remoteKind);
        }
      };
      try {
        if (!due && !await sharedSyncRecoveryJournal.peek(settings, remoteKind, 'personalization_backup')) {
          continue;
        }
        await this.assertProviderEligible(remoteKind);
        await this.writeBackupPair(settings, remoteKind, deviceId, snapshot, assertCurrent, bookshelfSnapshot);
      } catch (error) {
        failureCount += 1;
        if (!this.syncConfigStore.isPersonalizationTargetCurrent(settings, remoteKind)) {
          continue;
        }
        const message = error instanceof Error ? error.message : JSON.stringify(error);
        await this.syncConfigStore.saveProviderRuntimeState(
          remoteKind,
          'degraded',
          message,
          false,
          'personalization_backup'
        );
      }
    }
    return failureCount;
  }

  private readBackupProgress(task: SyncRecoveryTask): PersonalizationBackupProgress | undefined {
    const record = task.previous;
    if (!record || (record.stage === 'reading' && !record.detail)) {
      return undefined;
    }
    const previous = JSON.parse(record.detail || 'null') as PersonalizationBackupProgress;
    if ((record.stage !== 'remote_write' && record.stage !== 'bookshelf') ||
      !previous || typeof previous.revision !== 'string' || typeof previous.fingerprint !== 'string' ||
      !/^[A-Za-z0-9+/]{43}=$/.test(previous.fingerprint) || typeof previous.withBookshelf !== 'boolean' ||
      (record.stage === 'bookshelf' && (!previous.withBookshelf || !previous.revision.trim())) ||
      (previous.withBookshelf && (typeof previous.bookshelfRevision !== 'string' ||
        typeof previous.bookshelfChecksum !== 'string' || !/^[a-f0-9]{64}$/.test(previous.bookshelfChecksum)))) {
      throw new Error('附加备份恢复记录不完整，已暂停覆盖。');
    }
    return previous;
  }

  private async writeBackupPair(
    settings: AiraSyncSettings,
    remoteKind: AiraSyncProviderKind,
    deviceId: string,
    snapshot: PersonalizationSyncSnapshot,
    assertCurrent: () => void,
    bookshelfSnapshot?: NovelBookshelfSyncSnapshot
  ): Promise<void> {
    const assertBackupCurrent = (): void => {
      assertCurrent();
      const current = this.syncConfigStore.getSettings();
      if (current.additionalBackupEnabled !== settings.additionalBackupEnabled ||
        current.additionalBackupRemoteKinds.includes(remoteKind) !== settings.additionalBackupRemoteKinds.includes(remoteKind)) {
        throw new Error('附加备份配置已更改，请重新同步。');
      }
    };
    assertBackupCurrent();
    const task: SyncRecoveryTask = await sharedSyncRecoveryJournal.open(settings, remoteKind, 'personalization_backup');
    const store = this.remoteStoreFactory(remoteKind, settings);
    const remote = await this.readValidatedRemoteState(store, '附加备份位置');
    const target = await this.compute.validate(await this.compute.project(snapshot), '待写入附加备份的');
    const bookshelf = bookshelfSnapshot !== undefined && this.novelBookshelfSyncModule !== undefined
      ? await this.novelBookshelfSyncModule.prepareBackup(
        remoteKind, settings, deviceId, bookshelfSnapshot, assertBackupCurrent
      ) : undefined;
    // A response can be lost after the server commits. Accept the observed revision or
    // a validated copy of our last target, never an unrelated newer file on either side.
    const previous = this.readBackupProgress(task);
    if (previous !== undefined) {
      const settingsChanged = previous.revision !== remote.revision &&
        (remote.snapshot === null || await this.compute.backupFingerprint(remote.snapshot) !== previous.fingerprint);
      const shelfChanged = bookshelf !== undefined && previous.bookshelfRevision !== undefined &&
        previous.bookshelfRevision !== bookshelf.revision && previous.bookshelfChecksum !== bookshelf.checksum;
      if (settingsChanged || shelfChanged) {
        throw new Error('WebDAV 附加备份版本已变化，已暂停覆盖。');
      }
    }
    const progress: PersonalizationBackupProgress = {
      revision: remote.revision,
      fingerprint: await this.compute.backupFingerprint(target),
      withBookshelf: bookshelf !== undefined,
      bookshelfRevision: bookshelf?.revision,
      bookshelfChecksum: bookshelfSnapshot?.checksum
    };
    if (previous === undefined || remote.snapshot === null ||
      !await this.compute.sectionsExactlyEqual(remote.snapshot, target)) {
      await task.mark('remote_write', JSON.stringify(progress));
      assertBackupCurrent();
      const written = await store.writeSnapshot(deviceId, target, remote.revision);
      const revision = this.requireConfirmedRevision(written.revision, '附加备份位置');
      const confirmedState = await this.confirmRemoteSnapshot(store, target, revision, '附加备份位置');
      progress.revision = confirmedState.revision;
    }
    if (bookshelf !== undefined) {
      await task.mark('bookshelf', JSON.stringify(progress));
      assertBackupCurrent();
      await bookshelf.write();
    }
    assertBackupCurrent();
    await this.syncConfigStore.saveProviderRuntimeState(
      remoteKind, 'healthy', '', true, 'personalization_backup', progress.revision
    );
    await task.complete();
  }

  private buildLocalBackupConfig(config: PersonalizationSyncConfig): PersonalizationSyncConfig {
    return {
      items: PERSONALIZATION_SYNC_ITEM_IDS.map((id: PersonalizationSyncItemId): PersonalizationSyncItemSetting => {
        const existing = config.items.find((item) => item.id === id);
        return {
          id: id,
          enabled: true,
          updatedAt: existing?.updatedAt ?? 0
        };
      }),
      sections: config.sections.slice(),
      deletions: config.deletions.slice(),
      lastSyncAt: Math.max(1, config.lastSyncAt),
      updatedAt: config.updatedAt
    };
  }

  private resolveAccountUid(settings: AiraSyncSettings): string {
    return resolveAiraHuaweiAccountIdentity(settings.huaweiCloud, settings.huaweiSpace).uid;
  }

  private isWriteConflict(error: Error): boolean {
    return error.message === PERSONALIZATION_SYNC_WRITE_CONFLICT;
  }

  private async readValidatedRemoteState(
    store: PersonalizationSyncRemoteStore,
    sourceLabel: string
  ): Promise<PersonalizationSyncRemoteState> {
    const state = await store.readState();
    const revision = state.revision.trim();
    if ((state.snapshot === null) !== (revision.length <= 0)) {
      throw new Error(`${sourceLabel}返回的个性化同步快照和版本标识不完整。`);
    }
    if (state.snapshot !== null) {
      await this.compute.validate(state.snapshot, sourceLabel);
    }
    const headSnapshots = state.headSnapshots ?? [];
    for (let index = 0; index < headSnapshots.length; index += 1) {
      // Huawei returns the last head as the primary snapshot by reference.
      if (headSnapshots[index] !== state.snapshot) {
        await this.compute.validate(headSnapshots[index], sourceLabel);
      }
    }
    return {
      snapshot: state.snapshot,
      revision: revision,
      headSnapshots: state.headSnapshots
    };
  }

  private requireConfirmedRevision(revision: string, sourceLabel: string): string {
    const normalized = revision.trim();
    if (normalized.length <= 0) {
      throw new Error(`${sourceLabel}没有返回可用于条件写入的个性化同步版本标识。`);
    }
    return normalized;
  }

  private async confirmRemoteSnapshot(
    store: PersonalizationSyncRemoteStore,
    expectedSnapshot: PersonalizationSyncSnapshot,
    expectedRevision: string,
    sourceLabel: string
  ): Promise<PersonalizationSyncRemoteState> {
    const confirmedState = await this.readValidatedRemoteState(store, sourceLabel);
    if (confirmedState.revision !== expectedRevision || confirmedState.snapshot === null ||
      !await this.compute.sectionsExactlyEqual(confirmedState.snapshot, expectedSnapshot)) {
      throw new Error(`${sourceLabel}写入后未能回读确认完整的个性化同步快照。`);
    }
    return confirmedState;
  }

  private buildResult(
    ok: boolean,
    message: string,
    appliedRemoteCount: number,
    uploaded: boolean
  ): PersonalizationSyncRunResult {
    return {
      ok: ok,
      message: message,
      appliedRemoteCount: appliedRemoteCount,
      uploaded: uploaded,
      syncedAt: Date.now()
    };
  }

}
