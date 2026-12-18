import { taskpool } from '@kit.ArkTS';
import { NovelBookshelfSyncSnapshot } from '../../common/models/NovelBookshelfSyncModels';
import { NovelBookshelfSyncLocalState } from '../../features/novel/NovelLibraryModels';
import { NovelReadingCheckpointRecord } from '../../features/novel/NovelReaderModels';
import { AiraSyncSnapshotTask, AiraSyncSnapshotTaskResult } from './AiraSyncSnapshotTask';
import {
  NovelBookshelfSyncMergeIntent,
  NovelBookshelfSyncMergeResult,
  NovelBookshelfSyncMergeService
} from './NovelBookshelfSyncMergeService';
import { NovelBookshelfSyncSnapshotService } from './NovelBookshelfSyncSnapshotService';

@Concurrent
function parseBookshelf(payload: string, label: string): AiraSyncSnapshotTaskResult<NovelBookshelfSyncSnapshot> {
  try {
    const snapshot = JSON.parse(payload) as NovelBookshelfSyncSnapshot;
    return { value: new NovelBookshelfSyncSnapshotService().validate(snapshot, label) };
  } catch (error) {
    return { errorMessage: (error as Error).message, syntaxError: error instanceof SyntaxError };
  }
}

@Concurrent
function validateBookshelf(snapshot: NovelBookshelfSyncSnapshot, label: string): AiraSyncSnapshotTaskResult<boolean> {
  try {
    new NovelBookshelfSyncSnapshotService().validate(snapshot, label);
    return { value: true };
  } catch (error) {
    return { errorMessage: (error as Error).message };
  }
}

@Concurrent
function buildBookshelf(
  deviceId: string,
  state: NovelBookshelfSyncLocalState,
  checkpoints: NovelReadingCheckpointRecord[],
  generatedAt: number
): AiraSyncSnapshotTaskResult<NovelBookshelfSyncSnapshot> {
  try {
    return { value: new NovelBookshelfSyncSnapshotService().buildLocalSnapshot(deviceId, state, checkpoints, generatedAt) };
  } catch (error) {
    return { errorMessage: (error as Error).message };
  }
}

@Concurrent
function mergeBookshelf(
  local: NovelBookshelfSyncSnapshot,
  remote: NovelBookshelfSyncSnapshot,
  intent: NovelBookshelfSyncMergeIntent
): AiraSyncSnapshotTaskResult<NovelBookshelfSyncMergeResult> {
  try {
    return { value: new NovelBookshelfSyncMergeService().merge(local, remote, intent) };
  } catch (error) {
    return { errorMessage: (error as Error).message };
  }
}

@Concurrent
function compareBookshelf(
  left: NovelBookshelfSyncSnapshot,
  right: NovelBookshelfSyncSnapshot
): AiraSyncSnapshotTaskResult<boolean> {
  try {
    return { value: new NovelBookshelfSyncSnapshotService().sameContent(left, right) };
  } catch (error) {
    return { errorMessage: (error as Error).message };
  }
}

// A portable shelf is bounded to 1 MiB. Pass at most one pair to a task, so
// concurrent provider heads never form one unbounded serialized argument.
export class NovelBookshelfSyncComputeExecutor {
  readonly snapshots: NovelBookshelfSyncSnapshotService;
  private readonly merger: NovelBookshelfSyncMergeService;
  private readonly useWorkers: boolean;
  private readonly task: AiraSyncSnapshotTask = new AiraSyncSnapshotTask();

  constructor(snapshots?: NovelBookshelfSyncSnapshotService, merger?: NovelBookshelfSyncMergeService) {
    this.snapshots = snapshots ?? new NovelBookshelfSyncSnapshotService();
    this.merger = merger ?? new NovelBookshelfSyncMergeService(this.snapshots);
    // Explicitly supplied implementations belong to the calling environment.
    this.useWorkers = snapshots === undefined && merger === undefined;
  }

  parse(payload: string, label: string): Promise<NovelBookshelfSyncSnapshot> {
    return this.run<NovelBookshelfSyncSnapshot>(
      () => new taskpool.Task(parseBookshelf, payload, label),
      () => this.snapshots.validate(JSON.parse(payload) as NovelBookshelfSyncSnapshot, label)
    );
  }

  async validate(snapshot: NovelBookshelfSyncSnapshot, label: string): Promise<void> {
    await this.run<boolean>(
      () => new taskpool.Task(validateBookshelf, snapshot, label),
      (): boolean => {
        this.snapshots.validate(snapshot, label);
        return true;
      }
    );
  }

  buildLocalSnapshot(
    deviceId: string,
    state: NovelBookshelfSyncLocalState,
    checkpoints: NovelReadingCheckpointRecord[]
  ): Promise<NovelBookshelfSyncSnapshot> {
    const generatedAt = Date.now();
    return this.run<NovelBookshelfSyncSnapshot>(
      () => new taskpool.Task(buildBookshelf, deviceId, state, checkpoints, generatedAt),
      () => this.snapshots.buildLocalSnapshot(deviceId, state, checkpoints, generatedAt)
    );
  }

  async merge(
    local: NovelBookshelfSyncSnapshot,
    remote: NovelBookshelfSyncSnapshot | null,
    intent: NovelBookshelfSyncMergeIntent
  ): Promise<NovelBookshelfSyncMergeResult> {
    if (remote === null) return this.merger.merge(local, null, intent);
    return this.run<NovelBookshelfSyncMergeResult>(
      () => new taskpool.Task(mergeBookshelf, local, remote, intent),
      () => this.merger.merge(local, remote, intent)
    );
  }

  sameContent(left: NovelBookshelfSyncSnapshot, right: NovelBookshelfSyncSnapshot): Promise<boolean> {
    return this.run<boolean>(
      () => new taskpool.Task(compareBookshelf, left, right),
      () => this.snapshots.sameContent(left, right)
    );
  }

  private async run<T>(createTask: () => taskpool.Task, fallback: () => T): Promise<T> {
    if (!this.useWorkers) return fallback();
    return this.task.run<T>(createTask, fallback);
  }
}
