import {
  NOVEL_BOOKSHELF_SYNC_WRITE_CONFLICT
} from '../../common/constants/SyncFlowErrorCodes';
import {
  AiraSyncProviderKind,
  AiraSyncSettings,
  resolveAiraHuaweiAccountIdentity
} from '../../common/models/AiraSyncModels';
import {
  NovelBookshelfSyncRemoteState,
  NovelBookshelfSyncRemoteStore,
  NovelBookshelfSyncRunResult,
  NovelBookshelfSyncSelectionState,
  NovelBookshelfSyncSnapshot
} from '../../common/models/NovelBookshelfSyncModels';
import { NovelLibraryRepository } from '../../data/novel/NovelLibraryRepository';
import { NovelReadingCheckpointRepository } from '../../data/novel/NovelReadingCheckpointRepository';
import {
  NovelBookshelfSyncLineageRole,
  NovelBookshelfSyncStateStore
} from '../../data/sync/NovelBookshelfSyncStateStore';
import { HuaweiSpaceNovelBookshelfSyncStore } from '../../data/sync/HuaweiSpaceNovelBookshelfSyncStore';
import { WebdavNovelBookshelfSyncStore } from '../../data/sync/WebdavNovelBookshelfSyncStore';
import { AiraCloudNovelBookshelfRemoteStore } from './AiraCloudNovelBookshelfRemoteStore';
import {
  NovelBookshelfSyncMergeIntent,
  NovelBookshelfSyncMergeResult,
  NovelBookshelfSyncMergeService
} from './NovelBookshelfSyncMergeService';
import { NovelBookshelfSyncSnapshotService } from './NovelBookshelfSyncSnapshotService';
import { NovelBookshelfSyncComputeExecutor } from './NovelBookshelfSyncComputeExecutor';
import { AIRA_DISTRIBUTION_CAPABILITY_OWNER } from '../../common/config/AiraDistributionCapabilityOwner';
import { AIRA_PERSONAL_SERVER_INSTANCE_SERVICE } from './AiraPersonalServerInstanceService';

const NOVEL_BOOKSHELF_SYNC_WRITE_MAX_ATTEMPTS: number = 3;
const NOVEL_BOOKSHELF_LOCAL_CHANGED: string = '本机小说书架已更改，请稍后重试。';

export type NovelBookshelfSyncRemoteStoreFactory = (
  remoteKind: AiraSyncProviderKind,
  settings: AiraSyncSettings
) => NovelBookshelfSyncRemoteStore;

export interface NovelBookshelfBackupPlan {
  revision: string;
  checksum: string;
  write: () => Promise<void>;
}

export class NovelBookshelfSyncModule {
  private readonly repository: NovelLibraryRepository;
  private readonly checkpointRepository: NovelReadingCheckpointRepository;
  private readonly stateStore: NovelBookshelfSyncStateStore;
  private readonly compute: NovelBookshelfSyncComputeExecutor;
  private readonly remoteStoreFactory: NovelBookshelfSyncRemoteStoreFactory;

  constructor(
    repository: NovelLibraryRepository,
    stateStore: NovelBookshelfSyncStateStore,
    checkpointRepository: NovelReadingCheckpointRepository,
    snapshotService?: NovelBookshelfSyncSnapshotService,
    mergeService?: NovelBookshelfSyncMergeService,
    remoteStoreFactory?: NovelBookshelfSyncRemoteStoreFactory
  ) {
    this.repository = repository;
    this.stateStore = stateStore;
    this.checkpointRepository = checkpointRepository;
    this.compute = new NovelBookshelfSyncComputeExecutor(snapshotService, mergeService);
    this.remoteStoreFactory = remoteStoreFactory ?? ((remoteKind: AiraSyncProviderKind, settings: AiraSyncSettings) => {
      if (remoteKind === 'webdav') {
        return new WebdavNovelBookshelfSyncStore(settings.webdav);
      }
      if (remoteKind === 'huawei_space') {
        return new HuaweiSpaceNovelBookshelfSyncStore(
          settings.huaweiSpace.uid,
          settings.huaweiSpace.databaseName
        );
      }
      if (remoteKind === 'self_hosted') {
        return AIRA_PERSONAL_SERVER_INSTANCE_SERVICE.createNovelBookshelfStore(settings);
      }
      return new AiraCloudNovelBookshelfRemoteStore(settings.huaweiCloud.uid);
    });
  }

  async initialize(activeProviderPresent: boolean): Promise<NovelBookshelfSyncSelectionState> {
    await this.stateStore.initialize();
    const current: NovelBookshelfSyncSelectionState = this.stateStore.getSelection(activeProviderPresent);
    if (current.initialized) {
      return current;
    }
    return this.stateStore.setSelection(current.enabled);
  }

  getSelection(activeProviderPresent: boolean): NovelBookshelfSyncSelectionState {
    return this.stateStore.getSelection(activeProviderPresent);
  }

  setSelection(enabled: boolean): Promise<NovelBookshelfSyncSelectionState> {
    return this.stateStore.setSelection(enabled);
  }

  async buildLocalSnapshot(deviceId: string): Promise<NovelBookshelfSyncSnapshot> {
    const localState = await this.repository.readSyncLocalState();
    const checkpoints = await this.checkpointRepository.listSyncable();
    return this.compute.buildLocalSnapshot(deviceId, localState, checkpoints);
  }

  async sync(
    remoteKind: AiraSyncProviderKind,
    settings: AiraSyncSettings,
    deviceId: string,
    role: NovelBookshelfSyncLineageRole = 'active',
    mergeIntent: NovelBookshelfSyncMergeIntent = 'ordinary',
    assertCurrent?: () => void
  ): Promise<NovelBookshelfSyncRunResult> {
    if (remoteKind === 'aira_cloud' && !AIRA_DISTRIBUTION_CAPABILITY_OWNER.isAvailable('aira_cloud')) {
      throw new Error(AIRA_DISTRIBUTION_CAPABILITY_OWNER.resolveUnavailableReason('aira_cloud'));
    }
    if (remoteKind === 'huawei_space' && !AIRA_DISTRIBUTION_CAPABILITY_OWNER.isAvailable('huawei_space')) {
      throw new Error(AIRA_DISTRIBUTION_CAPABILITY_OWNER.resolveUnavailableReason('huawei_space'));
    }
    const initialRevision = this.repository.syncRevision;
    await this.stateStore.initialize();
    assertCurrent?.();
    const remoteStore: NovelBookshelfSyncRemoteStore = this.remoteStoreFactory(remoteKind, settings);
    let completedResult: NovelBookshelfSyncMergeResult | undefined = undefined;
    let completedRevision: string = '';
    let uploaded: boolean = false;
    for (let attempt: number = 0; attempt < NOVEL_BOOKSHELF_SYNC_WRITE_MAX_ATTEMPTS; attempt += 1) {
      assertCurrent?.();
      const remoteState: NovelBookshelfSyncRemoteState = await this.readValidatedRemoteState(remoteStore, '同步源');
      assertCurrent?.();
      const expectedRevision = mergeIntent === 'provider-switch' ? initialRevision : this.repository.syncRevision;
      const assertMergeCurrent = (): void => {
        assertCurrent?.();
        if (this.repository.syncRevision !== expectedRevision) {
          throw new Error(NOVEL_BOOKSHELF_LOCAL_CHANGED);
        }
      };
      const localSnapshot: NovelBookshelfSyncSnapshot = await this.buildLocalSnapshot(deviceId);
      const mergeResult: NovelBookshelfSyncMergeResult = await this.mergeRemoteHeads(
        localSnapshot,
        remoteState,
        mergeIntent
      );
      try {
        assertMergeCurrent();
        let revision = remoteState.revision;
        if (mergeResult.shouldUpload) {
          const writeResult = await remoteStore.writeSnapshot(deviceId, mergeResult.snapshot, remoteState.revision);
          assertCurrent?.();
          const writtenRevision = this.requireRevision(writeResult.revision, '同步源');
          const confirmedState = await this.confirmRemoteSnapshot(
            remoteStore,
            mergeResult.snapshot,
            writtenRevision,
            '同步源'
          );
          revision = confirmedState.revision;
          uploaded = true;
          assertMergeCurrent();
        }
        if (mergeResult.shouldApplyLocal) {
          await this.repository.applySyncedBookshelf(
            this.compute.snapshots.toLocalBooks(mergeResult.snapshot),
            this.compute.snapshots.toLocalTombstones(mergeResult.snapshot),
            assertMergeCurrent
          );
          assertCurrent?.();
          await this.checkpointRepository.applySynced(
            this.compute.snapshots.toLocalReadingCheckpoints(mergeResult.snapshot)
          );
        }
        completedResult = mergeResult;
        completedRevision = revision;
        break;
      } catch (error) {
        const message: string = this.stringifyError(error as Error);
        // Retrying a switch with a newly created local tombstone would let the
        // old provider's live copy revive the book the user just removed.
        const canRetry = message === NOVEL_BOOKSHELF_SYNC_WRITE_CONFLICT ||
          (message === NOVEL_BOOKSHELF_LOCAL_CHANGED && mergeIntent === 'ordinary');
        if (!canRetry || attempt + 1 >= NOVEL_BOOKSHELF_SYNC_WRITE_MAX_ATTEMPTS) {
          throw new Error(message);
        }
      }
    }
    if (completedResult === undefined) {
      throw new Error('小说书架并发更新较多，请稍后重试。');
    }
    assertCurrent?.();
    await this.stateStore.saveLineage(
      remoteKind,
      role,
      this.buildProviderIdentity(remoteKind, settings),
      completedRevision,
      assertCurrent
    );
    return {
      appliedRemoteCount: completedResult.appliedRemoteCount,
      uploaded: uploaded,
      snapshot: completedResult.snapshot,
      revision: completedRevision
    };
  }

  async writeBackup(
    remoteKind: AiraSyncProviderKind,
    settings: AiraSyncSettings,
    deviceId: string,
    snapshot: NovelBookshelfSyncSnapshot,
    assertCurrent?: () => void
  ): Promise<void> {
    const plan = await this.prepareBackup(remoteKind, settings, deviceId, snapshot, assertCurrent);
    await plan.write();
  }

  // Observe both WebDAV files before either is changed. The closure retains exactly
  // this validated read and ETag for the later conditional companion write.
  async prepareBackup(
    remoteKind: AiraSyncProviderKind,
    settings: AiraSyncSettings,
    deviceId: string,
    snapshot: NovelBookshelfSyncSnapshot,
    assertCurrent?: () => void
  ): Promise<NovelBookshelfBackupPlan> {
    await this.stateStore.initialize();
    assertCurrent?.();
    const remoteStore: NovelBookshelfSyncRemoteStore = this.remoteStoreFactory(remoteKind, settings);
    const remoteState: NovelBookshelfSyncRemoteState = await this.readValidatedRemoteState(
      remoteStore,
      '附加备份位置'
    );
    return {
      revision: remoteState.revision,
      checksum: remoteState.snapshot?.checksum ?? '',
      write: (): Promise<void> => this.writePreparedBackup(
        remoteStore, remoteState, remoteKind, settings, deviceId, snapshot, assertCurrent
      )
    };
  }

  private async writePreparedBackup(
    remoteStore: NovelBookshelfSyncRemoteStore,
    remoteState: NovelBookshelfSyncRemoteState,
    remoteKind: AiraSyncProviderKind,
    settings: AiraSyncSettings,
    deviceId: string,
    snapshot: NovelBookshelfSyncSnapshot,
    assertCurrent?: () => void
  ): Promise<void> {
    if (remoteState.snapshot !== null && await this.compute.sameContent(remoteState.snapshot, snapshot)) {
      assertCurrent?.();
      await this.stateStore.saveLineage(
        remoteKind,
        'backup',
        this.buildProviderIdentity(remoteKind, settings),
        remoteState.revision,
        assertCurrent
      );
      return;
    }
    assertCurrent?.();
    const writeResult = await remoteStore.writeSnapshot(deviceId, snapshot, remoteState.revision);
    assertCurrent?.();
    const writtenRevision = this.requireRevision(writeResult.revision, '附加备份位置');
    const confirmedState = await this.confirmRemoteSnapshot(
      remoteStore,
      snapshot,
      writtenRevision,
      '附加备份位置'
    );
    assertCurrent?.();
    await this.stateStore.saveLineage(
      remoteKind,
      'backup',
      this.buildProviderIdentity(remoteKind, settings),
      confirmedState.revision,
      assertCurrent
    );
  }

  private async mergeRemoteHeads(
    localSnapshot: NovelBookshelfSyncSnapshot,
    remoteState: NovelBookshelfSyncRemoteState,
    intent: NovelBookshelfSyncMergeIntent = 'ordinary'
  ): Promise<NovelBookshelfSyncMergeResult> {
    const mergeService = this.compute;
    const headSnapshots: NovelBookshelfSyncSnapshot[] =
      Array.isArray(remoteState.headSnapshots) && remoteState.headSnapshots.length > 0
        ? remoteState.headSnapshots
        : (remoteState.snapshot === null ? [] : [remoteState.snapshot]);
    if (headSnapshots.length <= 0) {
      return mergeService.merge(localSnapshot, null, intent);
    }
    let aggregate: NovelBookshelfSyncMergeResult = await mergeService.merge(
      localSnapshot,
      headSnapshots[0],
      intent
    );
    let appliedRemoteCount: number = aggregate.appliedRemoteCount;
    let shouldApplyLocal: boolean = aggregate.shouldApplyLocal;
    let shouldUpload: boolean = aggregate.shouldUpload || headSnapshots.length > 1;
    for (let index: number = 1; index < headSnapshots.length; index += 1) {
      aggregate = await mergeService.merge(aggregate.snapshot, headSnapshots[index], intent);
      appliedRemoteCount += aggregate.appliedRemoteCount;
      shouldApplyLocal = shouldApplyLocal || aggregate.shouldApplyLocal;
      shouldUpload = shouldUpload || aggregate.shouldUpload;
    }
    return {
      snapshot: aggregate.snapshot,
      appliedRemoteCount: appliedRemoteCount,
      shouldApplyLocal: shouldApplyLocal,
      shouldUpload: shouldUpload
    };
  }

  private async readValidatedRemoteState(
    store: NovelBookshelfSyncRemoteStore,
    sourceLabel: string
  ): Promise<NovelBookshelfSyncRemoteState> {
    const state: NovelBookshelfSyncRemoteState = await store.readState();
    const revision: string = state.revision.trim();
    if ((state.snapshot === null) !== (revision.length <= 0)) {
      throw new Error(`${sourceLabel}返回的小说书架快照和版本标识不完整。`);
    }
    if (state.snapshot !== null) {
      await this.compute.validate(state.snapshot, sourceLabel);
    }
    const heads: NovelBookshelfSyncSnapshot[] = state.headSnapshots ?? [];
    for (let index: number = 0; index < heads.length; index += 1) {
      if (state.snapshot === null || heads[index] !== state.snapshot) {
        await this.compute.validate(heads[index], sourceLabel);
      }
    }
    return {
      snapshot: state.snapshot,
      revision: revision,
      headSnapshots: state.headSnapshots
    };
  }

  private buildProviderIdentity(remoteKind: AiraSyncProviderKind, settings: AiraSyncSettings): string {
    if (remoteKind === 'webdav') {
      return [
        'webdav',
        settings.webdav.endpoint.trim().replace(/\/+$/, ''),
        settings.webdav.username.trim(),
        'aira/g2/personalization/novel-bookshelf.json'
      ].join('|');
    }
    const uid: string = resolveAiraHuaweiAccountIdentity(
      settings.huaweiCloud,
      settings.huaweiSpace
    ).uid;
    if (remoteKind === 'huawei_space') {
      return ['huawei_space', uid, settings.huaweiSpace.databaseName.trim(), 'AiraG2NovelBookshelfCommits'].join('|');
    }
    if (remoteKind === 'self_hosted') {
      const config = AIRA_PERSONAL_SERVER_INSTANCE_SERVICE.requireConfigured(settings);
      return ['self_hosted', config.instanceId, config.baseUrl, 'novel-bookshelf-v2'].join('|');
    }
    return ['aira_cloud', uid, 'novel-bookshelf-v2'].join('|');
  }

  private requireRevision(revision: string, sourceLabel: string): string {
    const normalized: string = revision.trim();
    if (normalized.length <= 0) {
      throw new Error(`${sourceLabel}没有返回小说书架条件写入版本标识。`);
    }
    return normalized;
  }

  private async confirmRemoteSnapshot(
    store: NovelBookshelfSyncRemoteStore,
    expectedSnapshot: NovelBookshelfSyncSnapshot,
    expectedRevision: string,
    sourceLabel: string
  ): Promise<NovelBookshelfSyncRemoteState> {
    const confirmedState: NovelBookshelfSyncRemoteState = await this.readValidatedRemoteState(store, sourceLabel);
    if (confirmedState.revision !== expectedRevision || confirmedState.snapshot === null ||
      !await this.compute.sameContent(confirmedState.snapshot, expectedSnapshot)) {
      throw new Error(`${sourceLabel}写入后未能回读确认完整的小说书架同步快照。`);
    }
    return confirmedState;
  }

  private stringifyError(error: Error): string {
    return error.message !== undefined && error.message.length > 0 ? error.message : JSON.stringify(error);
  }
}
