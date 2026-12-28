import {
  resolveDownloadProgressFraction,
  resolveDownloadDisplayTotal,
  isDownloadTotalEstimated
} from '../../domain/downloadv2/DownloadV2Progress';
import { common, WantAgent, wantAgent } from '@kit.AbilityKit';
import { backgroundTaskManager } from '@kit.BackgroundTasksKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { notificationManager } from '@kit.NotificationKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { AppRuntimeContext } from '../../app/runtime/AppRuntimeContext';
import { resolveAppResourceText } from '../../core/resources/AppResourceText';
import { resolveDownloadV2ExportState } from '../../domain/downloadv2/DownloadV2ExportState';
import { DownloadV2TaskEntity } from '../../domain/downloadv2/DownloadV2TaskEntity';
import { DownloadV2Status } from '../../domain/downloadv2/DownloadV2Types';

const DOMAIN = 0x0000;
const TAG = 'DownloadV2SystemNotify';
const DOWNLOAD_PROGRESS_NOTIFICATION_ID: number = 240000;
const DOWNLOAD_TERMINAL_NOTIFICATION_ID_BASE: number = 340000;
const DOWNLOAD_TERMINAL_NOTIFICATION_ID_RANGE: number = 100000;
const DOWNLOAD_FAILURE_NOTIFICATION_OFFSET: number = 100000;
const DOWNLOAD_WANT_REQUEST_CODE: number = 240000;
const MIN_PROGRESS_NOTIFICATION_INTERVAL_MS: number = 800;
const MIN_PROGRESS_PERCENT_DELTA: number = 1;
const NOTIFICATION_DISABLED_CODE: number = 1600004;
const NOTIFICATION_NOT_FOUND_CODE: number = 1600007;
const NOTIFICATION_NOT_ALLOWED_CODE: number = 1600020;

interface DownloadV2BackgroundNotificationState {
  context: common.UIAbilityContext;
  notificationId: number;
  continuousTaskId?: number;
  systemProxyActive: boolean;
  progressPublished: boolean;
  lastProgressPercent: number;
  lastProgressAt: number;
  lastTaskCount: number;
  lastSavingCount: number;
  lastPrimaryGuid: string;
}

interface DownloadV2AggregateProgress {
  taskCount: number;
  savingCount: number;
  primaryTask: DownloadV2TaskEntity;
  totalBytes: number;
  receivedBytes: number;
  progressPercent: number;
  progressDeterminate: boolean;
  totalEstimated: boolean;
}

type DownloadV2NotificationOutcome = 'saved' | 'export_failed' | 'download_failed';

interface DownloadV2TerminalNotification {
  guid: string;
  outcome: DownloadV2NotificationOutcome;
  fileName: string;
}

export class DownloadV2SystemNotificationService {
  private readonly runningTasksByGuid: Map<string, DownloadV2TaskEntity> = new Map();
  private readonly terminalByGuid: Map<string, DownloadV2TerminalNotification> = new Map();
  private terminalNotificationQueue: DownloadV2TerminalNotification[] = [];
  private backgroundState?: DownloadV2BackgroundNotificationState;
  private notificationPermissionRequested: boolean = false;
  private downloadTemplateSupported?: boolean;
  private reconcileRequested: boolean = false;
  private reconcileRunning: boolean = false;

  handleTaskChanged(task: DownloadV2TaskEntity, previousStatus?: DownloadV2Status): void {
    if (task.privacyMode === 'private' || task.dataScope === 'session_ephemeral') {
      this.handleTaskRemoved(task.guid);
      return;
    }
    const exportState = task.status === 'completed' ? resolveDownloadV2ExportState(task) : undefined;
    if (exportState === 'local_only') {
      this.handleTaskRemoved(task.guid);
      return;
    }
    if (task.status === 'running' || exportState === 'saving') {
      // The network transfer and export share a single dataTransfer task.
      this.runningTasksByGuid.set(task.guid, task);
      this.terminalByGuid.delete(task.guid);
    } else {
      const wasActive = this.runningTasksByGuid.delete(task.guid);
      const outcome: DownloadV2NotificationOutcome | undefined = task.status === 'failed' ? 'download_failed' :
        exportState === 'failed' ? 'export_failed' : exportState === 'saved' ? 'saved' : undefined;
      const previous = this.terminalByGuid.get(task.guid);
      if (outcome === undefined) {
        this.terminalByGuid.delete(task.guid);
      } else if (previous?.outcome !== outcome) {
        const notice: DownloadV2TerminalNotification = {
          guid: task.guid, outcome: outcome, fileName: this.resolveFileName(task)
        };
        this.terminalByGuid.set(task.guid, notice);
        // Export transitions keep status=completed. Suppress already terminal
        // rows on startup, but notify when a restored save reaches its result.
        if (wasActive || previousStatus !== task.status || previous !== undefined) {
          this.terminalNotificationQueue.push(notice);
        }
      }
    }
    this.requestReconcile();
  }

  handleTaskRemoved(guid: string): void {
    this.runningTasksByGuid.delete(guid.trim());
    this.terminalByGuid.delete(guid.trim());
    this.requestReconcile();
  }

  private requestReconcile(): void {
    this.reconcileRequested = true;
    if (this.reconcileRunning) {
      return;
    }
    this.reconcileRunning = true;
    void this.runReconcileLoop();
  }

  private async runReconcileLoop(): Promise<void> {
    try {
      while (this.reconcileRequested) {
        this.reconcileRequested = false;
        await this.reconcile();
      }
    } catch (error) {
      hilog.warn(DOMAIN, TAG, 'background download reconcile failed error=%{public}s', JSON.stringify(error));
    } finally {
      this.reconcileRunning = false;
      if (this.reconcileRequested) {
        this.requestReconcile();
      }
    }
  }

  private async reconcile(): Promise<void> {
    await this.publishQueuedTerminalNotifications();
    let active = Array.from(this.runningTasksByGuid.values());
    if (active.length <= 0) {
      await this.stopBackgroundTask();
      return;
    }
    const state = await this.ensureBackgroundTask(active[0]);
    if (state === undefined) {
      return;
    }
    // A short transfer may have finished while permission or the proxy was pending.
    if (this.reconcileRequested) {
      active = Array.from(this.runningTasksByGuid.values());
    }
    if (active.length > 0) {
      await this.publishProgressNotification(this.buildAggregateProgress(active), state);
    }
  }

  private async ensureBackgroundTask(
    representativeTask: DownloadV2TaskEntity
  ): Promise<DownloadV2BackgroundNotificationState | undefined> {
    if (this.backgroundState !== undefined) {
      return this.backgroundState;
    }
    if (!AppRuntimeContext.hasUIAbilityContext()) {
      hilog.warn(DOMAIN, TAG, 'background dataTransfer skipped because UIAbilityContext is unavailable');
      return undefined;
    }
    const context = AppRuntimeContext.getUIAbilityContext();
    await this.requestNotificationPermissionIfNeeded(context);
    const state: DownloadV2BackgroundNotificationState = {
      context: context,
      notificationId: DOWNLOAD_PROGRESS_NOTIFICATION_ID,
      systemProxyActive: false,
      progressPublished: false,
      lastProgressPercent: -1,
      lastProgressAt: 0,
      lastTaskCount: 0,
      lastSavingCount: 0,
      lastPrimaryGuid: ''
    };
    this.backgroundState = state;
    try {
      const result = await backgroundTaskManager.startBackgroundRunning(
        context,
        ['dataTransfer'],
        await this.createOpenDownloadsWantAgent(context)
      );
      state.notificationId = result.notificationId;
      state.continuousTaskId = result.continuousTaskId;
      state.systemProxyActive = true;
      hilog.info(
        DOMAIN,
        TAG,
        'background dataTransfer started guid=%{public}s notificationId=%{public}d taskId=%{public}d',
        representativeTask.guid,
        result.notificationId,
        result.continuousTaskId ?? -1
      );
    } catch (error) {
      const businessError = error as BusinessError;
      hilog.warn(
        DOMAIN,
        TAG,
        'background dataTransfer start failed guid=%{public}s code=%{public}d message=%{public}s',
        representativeTask.guid,
        Number(businessError?.code ?? 0),
        businessError?.message ?? ''
      );
    }
    return state;
  }

  private async stopBackgroundTask(): Promise<void> {
    const state = this.backgroundState;
    if (state === undefined) {
      return;
    }
    if (state.systemProxyActive) {
      try {
        if (state.continuousTaskId !== undefined && state.continuousTaskId >= 0) {
          await backgroundTaskManager.stopBackgroundRunning(state.context, state.continuousTaskId);
        } else {
          await backgroundTaskManager.stopBackgroundRunning(state.context);
        }
      } catch (error) {
        const businessError = error as BusinessError;
        hilog.warn(
          DOMAIN,
          TAG,
          'background dataTransfer stop failed code=%{public}d message=%{public}s',
          Number(businessError?.code ?? 0),
          businessError?.message ?? ''
        );
      }
    } else if (state.progressPublished) {
      try {
        await notificationManager.cancel(state.notificationId);
      } catch (_error) {
      }
    }
    this.backgroundState = undefined;
  }

  private async requestNotificationPermissionIfNeeded(context: common.UIAbilityContext): Promise<void> {
    if (this.notificationPermissionRequested) {
      return;
    }
    this.notificationPermissionRequested = true;
    try {
      if (!await notificationManager.isNotificationEnabled()) {
        await notificationManager.requestEnableNotification(context);
      }
    } catch (error) {
      const businessError = error as BusinessError;
      hilog.warn(
        DOMAIN,
        TAG,
        'notification permission request skipped code=%{public}d message=%{public}s',
        Number(businessError?.code ?? 0),
        businessError?.message ?? ''
      );
    }
  }

  private async publishProgressNotification(
    progress: DownloadV2AggregateProgress,
    state: DownloadV2BackgroundNotificationState
  ): Promise<void> {
    if (!this.canPublishNotification()) {
      return;
    }
    const now = Date.now();
    if (state.progressPublished &&
      state.lastTaskCount === progress.taskCount && state.lastSavingCount === progress.savingCount &&
      (progress.taskCount > 1 || state.lastPrimaryGuid === progress.primaryTask.guid) &&
      Math.abs(progress.progressPercent - state.lastProgressPercent) < MIN_PROGRESS_PERCENT_DELTA &&
      now - state.lastProgressAt < MIN_PROGRESS_NOTIFICATION_INTERVAL_MS) {
      return;
    }
    const request = await this.buildProgressNotificationRequest(progress, state);
    if (this.runningTasksByGuid.get(progress.primaryTask.guid)?.status !== progress.primaryTask.status) {
      return;
    }
    try {
      await notificationManager.publish(request);
      state.progressPublished = true;
      state.lastProgressPercent = progress.progressPercent;
      state.lastProgressAt = now;
      state.lastTaskCount = progress.taskCount;
      state.lastSavingCount = progress.savingCount;
      state.lastPrimaryGuid = progress.primaryTask.guid;
    } catch (error) {
      this.logNotificationFailure('publish progress', progress.primaryTask.guid, error as BusinessError);
    }
  }

  private async buildProgressNotificationRequest(
    progress: DownloadV2AggregateProgress,
    state: DownloadV2BackgroundNotificationState
  ): Promise<notificationManager.NotificationRequest> {
    const title = this.buildProgressTitle(progress);
    const fileName = progress.taskCount === 1
      ? this.resolveFileName(progress.primaryTask)
      : resolveAppResourceText($r('app.string.download_notification_tasks', progress.taskCount));
    const additionalText = this.buildProgressAdditionalText(progress);
    const request: notificationManager.NotificationRequest = {
      id: state.notificationId,
      notificationSlotType: state.systemProxyActive
        ? notificationManager.SlotType.LIVE_VIEW
        : notificationManager.SlotType.CONTENT_INFORMATION,
      updateOnly: state.systemProxyActive || state.progressPublished,
      tapDismissed: false,
      isAlertOnce: true,
      wantAgent: await this.createOpenDownloadsWantAgent(state.context),
      content: state.systemProxyActive
        ? {
          notificationContentType: notificationManager.ContentType.NOTIFICATION_CONTENT_SYSTEM_LIVE_VIEW,
          systemLiveView: {
            typeCode: 8,
            title: title,
            text: fileName,
            additionalText: additionalText,
            progress: {
              maxValue: 100,
              currentValue: progress.progressPercent,
              isPercentage: progress.progressDeterminate
            }
          }
        }
        : {
          notificationContentType: notificationManager.ContentType.NOTIFICATION_CONTENT_BASIC_TEXT,
          normal: {
            title: title,
            text: fileName,
            additionalText: additionalText
          }
        }
    };
    if (await this.isDownloadTemplateSupported()) {
      request.template = {
        name: 'downloadTemplate',
        data: {
          title: progress.savingCount === progress.taskCount ? title :
            resolveAppResourceText($r('app.string.download_notification_downloading')),
          fileName: fileName,
          progressValue: progress.progressPercent
        }
      };
    }
    return request;
  }

  private async publishQueuedTerminalNotifications(): Promise<void> {
    if (this.terminalNotificationQueue.length <= 0) {
      return;
    }
    const queued = this.terminalNotificationQueue.slice();
    this.terminalNotificationQueue = [];
    for (const notice of queued) {
      await this.publishTerminalNotification(notice);
    }
  }

  private async publishTerminalNotification(notice: DownloadV2TerminalNotification): Promise<void> {
    if (this.terminalByGuid.get(notice.guid) !== notice ||
      !this.canPublishNotification() || !AppRuntimeContext.hasUIAbilityContext()) {
      return;
    }
    try {
      const agent = await this.createOpenDownloadsWantAgent(AppRuntimeContext.getUIAbilityContext());
      if (this.terminalByGuid.get(notice.guid) !== notice) {
        return;
      }
      // A successful retry replaces the previous export failure for this file.
      const id = this.buildTerminalNotificationId(notice.guid) +
        (notice.outcome === 'download_failed' ? DOWNLOAD_FAILURE_NOTIFICATION_OFFSET : 0);
      const request: notificationManager.NotificationRequest = {
        id: id,
        notificationSlotType: notificationManager.SlotType.CONTENT_INFORMATION,
        wantAgent: agent,
        content: {
          notificationContentType: notificationManager.ContentType.NOTIFICATION_CONTENT_BASIC_TEXT,
          normal: {
            title: resolveAppResourceText(notice.outcome === 'saved' ? $r('app.string.download_status_complete') :
              notice.outcome === 'export_failed' ? $r('app.string.download_export_failed_short') :
              $r('app.string.download_status_failed')),
            text: notice.fileName,
            additionalText: resolveAppResourceText($r('app.string.download_notification_tap'))
          }
        }
      };
      await notificationManager.publish(request);
    } catch (error) {
      this.logNotificationFailure('publish terminal', notice.guid, error as BusinessError);
    }
  }

  private buildAggregateProgress(tasks: DownloadV2TaskEntity[]): DownloadV2AggregateProgress {
    let primaryTask = tasks[0];
    let savingCount = 0;
    let totalBytes = 0;
    let receivedBytes = 0;
    let totalWeight = 0;
    let completedWeight = 0;
    let progressDeterminate = true;
    let totalKnown = true;
    let totalEstimated = false;
    tasks.forEach((task: DownloadV2TaskEntity): void => {
      if (task.status === 'completed') savingCount += 1;
      if ((task.status === 'running' && primaryTask.status !== 'running') ||
        (task.status === primaryTask.status && task.timing.updatedAt > primaryTask.timing.updatedAt)) {
        primaryTask = task;
      }
      const fraction = resolveDownloadProgressFraction(task.progress);
      const total = resolveDownloadDisplayTotal(task.progress);
      const weight = Math.max(1, total);
      if (fraction < 0) progressDeterminate = false;
      if (total <= 0) totalKnown = false;
      totalEstimated = totalEstimated || isDownloadTotalEstimated(task.progress);
      totalWeight += weight;
      completedWeight += Math.max(0, fraction) * weight;
      totalBytes += total;
      receivedBytes += Math.max(0, task.progress.receivedBytes);
    });
    const progressPercent = progressDeterminate && totalWeight > 0
      ? Math.min(99, Math.max(0, Math.floor(completedWeight * 100 / totalWeight))) : 0;
    return {
      taskCount: tasks.length,
      savingCount: savingCount,
      primaryTask: primaryTask,
      totalBytes: totalKnown ? totalBytes : 0,
      receivedBytes: receivedBytes,
      progressPercent: progressPercent,
      progressDeterminate: progressDeterminate,
      totalEstimated: totalEstimated
    };
  }

  private buildProgressTitle(progress: DownloadV2AggregateProgress): string {
    if (progress.savingCount === progress.taskCount) {
      return resolveAppResourceText($r('app.string.download_export_saving'));
    }
    const downloading = progress.taskCount - progress.savingCount;
    const subject = downloading === 1
      ? resolveAppResourceText($r('app.string.download_notification_downloading'))
      : resolveAppResourceText($r('app.string.download_notification_files', downloading));
    return progress.progressDeterminate ? `${subject} ${progress.progressPercent}%` : subject;
  }

  private buildProgressAdditionalText(progress: DownloadV2AggregateProgress): string {
    if (progress.savingCount === progress.taskCount) {
      return progress.receivedBytes > 0 ? this.formatSize(progress.receivedBytes) : '';
    }
    if (progress.savingCount > 0) {
      return resolveAppResourceText($r('app.string.download_export_saving'));
    }
    if (!progress.progressDeterminate || progress.totalBytes <= 0) {
      return `${this.formatSize(progress.receivedBytes)} · ${this.formatSpeed(progress.primaryTask)}`;
    }
    const totalText = progress.totalEstimated
      ? resolveAppResourceText($r('app.string.download_size_estimated', this.formatSize(progress.totalBytes)))
      : this.formatSize(progress.totalBytes);
    return `${this.formatSize(progress.receivedBytes)} / ${totalText} · ` +
      this.formatSpeed(progress.primaryTask);
  }

  private formatSpeed(task: DownloadV2TaskEntity): string {
    const speed = Math.max(0, task.progress.speedBytesPerSecond);
    return speed > 0 ? `${this.formatSize(speed)}/s` : resolveAppResourceText($r('app.string.download_notification_preparing'));
  }

  private resolveFileName(task: DownloadV2TaskEntity): string {
    const resolved = task.resolvedFileName?.trim() ?? '';
    return resolved.length > 0 ? resolved : task.suggestedFileName;
  }

  private formatSize(size: number): string {
    const normalizedSize = Math.max(0, size);
    if (normalizedSize < 1024) {
      return `${Math.floor(normalizedSize)} B`;
    }
    if (normalizedSize < 1024 * 1024) {
      return `${(normalizedSize / 1024).toFixed(1)} KB`;
    }
    if (normalizedSize < 1024 * 1024 * 1024) {
      return `${(normalizedSize / 1024 / 1024).toFixed(1)} MB`;
    }
    return `${(normalizedSize / 1024 / 1024 / 1024).toFixed(1)} GB`;
  }

  private async isDownloadTemplateSupported(): Promise<boolean> {
    if (this.downloadTemplateSupported !== undefined) {
      return this.downloadTemplateSupported;
    }
    try {
      this.downloadTemplateSupported = await notificationManager.isSupportTemplate('downloadTemplate');
    } catch (_error) {
      this.downloadTemplateSupported = false;
    }
    return this.downloadTemplateSupported;
  }

  private async createOpenDownloadsWantAgent(context: common.UIAbilityContext): Promise<WantAgent> {
    return wantAgent.getWantAgent({
      wants: [{
        bundleName: context.abilityInfo.bundleName,
        abilityName: context.abilityInfo.name,
        parameters: {
          'aira.appShortcut': 'downloads'
        }
      }],
      actionType: wantAgent.OperationType.START_ABILITY,
      requestCode: DOWNLOAD_WANT_REQUEST_CODE,
      actionFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG]
    }) as Promise<WantAgent>;
  }

  private buildTerminalNotificationId(guid: string): number {
    let hash = 0;
    for (let index = 0; index < guid.length; index += 1) {
      hash = ((hash * 31) + guid.charCodeAt(index)) >>> 0;
    }
    return DOWNLOAD_TERMINAL_NOTIFICATION_ID_BASE + (hash % DOWNLOAD_TERMINAL_NOTIFICATION_ID_RANGE);
  }

  private canPublishNotification(): boolean {
    try {
      return notificationManager.isNotificationEnabledSync();
    } catch (_error) {
      return false;
    }
  }

  private logNotificationFailure(action: string, guid: string, error: BusinessError): void {
    const code = Number(error?.code ?? 0);
    if (code === NOTIFICATION_DISABLED_CODE || code === NOTIFICATION_NOT_ALLOWED_CODE ||
      code === NOTIFICATION_NOT_FOUND_CODE) {
      return;
    }
    hilog.warn(
      DOMAIN,
      TAG,
      '%{public}s failed guid=%{public}s code=%{public}d message=%{public}s',
      action,
      guid,
      code,
      error?.message ?? ''
    );
  }
}
