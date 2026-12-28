import { hilog } from '@kit.PerformanceAnalysisKit';
import { resolveAppResourceText } from '../../core/resources/AppResourceText';
import {
  DownloadV2Engine,
  DownloadV2EngineObserver
} from '../../core/downloadv2/DownloadV2Engine';
import {
  canContinueDownloadV2TaskFromPersistedData,
  createDownloadV2BoundarySnapshot,
  MutableDownloadV2TaskEntityPatch,
  DownloadV2TaskEntity
} from '../../domain/downloadv2/DownloadV2TaskEntity';
import {
  buildDownloadV2EmptyFailure,
  DownloadV2Failure,
  DownloadV2PersistenceSnapshot,
  DownloadV2ProgressSnapshot,
  DownloadV2RequestContext,
  DownloadV2RuntimeSnapshot,
  DownloadV2Status,
  DownloadV2FailureCode,
  DownloadV2Driver,
  isDownloadV2ActiveStatus,
  isDownloadV2TerminalStatus
} from '../../domain/downloadv2/DownloadV2Types';
import {
  DownloadV2CaptureBoundary,
  DownloadV2CapturedRequest,
  DownloadV2Prompt
} from '../../features/downloadv2/DownloadV2CaptureTypes';
import {
  DownloadV2ManualRequestContext,
  DownloadV2RequestCapture
} from '../../features/downloadv2/DownloadV2RequestCapture';
import { PlatformDownloadEvent } from '../../platform/download/PlatformDownloadAdapter';
import {
  DownloadV2Repository,
  PersistentDownloadV2Repository
} from '../../data/downloadv2/DownloadV2Repository';
import { PlatformDownloadAdapter, PlatformDownloadSnapshot } from '../../platform/download/PlatformDownloadAdapter';
import { ArkWebDownloadBridge } from '../../platform/download/ArkWebDownloadBridge';
import {
  bucketRuntimeDiagnosticDuration,
  DownloadRuntimeDiagnosticEvent,
  DownloadRuntimeDiagnosticRecorder
} from '../../common/models/RuntimeDiagnosticModels';
import {
  DownloadExportTargetHandler,
  DownloadFileResolutionAdapter,
  DownloadFileResolutionService,
  DownloadPersistResult
} from '../download/DownloadFileResolutionService';
import { DownloadDirectTargetService } from '../download/DownloadDirectTargetService';
import { DownloadFileNameService } from '../download/DownloadFileNameService';
import { DownloadPolicyService } from '../download/DownloadPolicyService';
import {
  DownloadQueuePolicyService,
  DownloadQueueSchedulePlan
} from '../download/DownloadQueuePolicyService';
import {
  DownloadNetworkPolicyService,
  DownloadNetworkSnapshot
} from '../download/DownloadNetworkPolicyService';
import {
  DownloadTargetResolutionService
} from '../download/DownloadTargetResolutionService';
import { DownloadTriggerDiagnosticsService } from '../download/DownloadTriggerDiagnosticsService';
import { ActivityTracker } from '../activity/ActivityTracker';
import { DownloadTaskBoundary } from '../../domain/download/DownloadTypes';
import {
  buildDownloadDirectoryLocationLabel, DownloadCustomDirectory, DownloadLocationDirectoryService,
  resolveCustomDownloadDirectory
} from '../download/DownloadLocationDirectoryService';
import { DownloadV2SystemNotificationService } from './DownloadV2SystemNotificationService';

const DOWNLOAD_V2_SERVICE_DOMAIN = 0x0000;
const DOWNLOAD_V2_SERVICE_TAG = 'DownloadV2Service';
const MAX_RECONNECT_TARGET_DIAGNOSTICS = 2;

export interface DownloadV2ServiceCallbacks {
  onTaskChanged?: (task: DownloadV2TaskEntity, changeKind?: DownloadV2TaskChangeKind) => void;
  onTaskRemoved?: (guid: string) => void;
  onPromptChanged?: (prompt?: DownloadV2Prompt) => void;
  onInfo?: (message: string) => void;
  onError?: (message: string) => void;
}

export type DownloadV2TaskChangeKind = 'progress' | 'terminal' | 'structural';

export type DownloadV2CompletedFileRemovalStatus =
  'deleted' |
  'missing' |
  'failed' |
  'not_found';

export interface DownloadV2CompletedFileRemovalResult {
  recordRemoved: boolean;
  fileStatus: DownloadV2CompletedFileRemovalStatus;
}

export interface DownloadV2ManualRequestResult {
  guid: string;
  prompt?: DownloadV2Prompt;
  started: boolean;
}

interface PageDownloadIdentity {
  url: string;
  userAgent: string;
  contentDisposition: string;
  mimeType: string;
  observedAt: number;
}

export class DownloadV2Service {
  private static readonly CONTROL_SYNC_GRACE_MS: number = 2200;
  private static readonly PAGE_DOWNLOAD_IDENTITY_WINDOW_MS: number = 10000;
  private static readonly PAGE_DOWNLOAD_IDENTITY_LIMIT: number = 8;
  private engine: DownloadV2Engine;
  private requestCapture: DownloadV2RequestCapture;
  private repository: DownloadV2Repository;
  private platformAdapter: PlatformDownloadAdapter;
  private fileResolutionService: DownloadFileResolutionAdapter;
  private fileNameService: DownloadFileNameService;
  private downloadPolicyService: DownloadPolicyService;
  private downloadQueuePolicyService: DownloadQueuePolicyService;
  private downloadNetworkPolicyService: DownloadNetworkPolicyService;
  private downloadTargetResolutionService: DownloadTargetResolutionService;
  private systemNotificationService?: DownloadV2SystemNotificationService;
  private callbacks: DownloadV2ServiceCallbacks = {};
  private readonly exportsInFlight: Map<string, Promise<boolean>> = new Map<string, Promise<boolean>>();
  private readonly directoryService: DownloadLocationDirectoryService = new DownloadLocationDirectoryService();
  private expectedStatusByGuid: Record<string, DownloadV2Status | undefined> = {};
  private expectedStatusDeadlineByGuid: Record<string, number | undefined> = {};
  private previousStatusByGuid: Record<string, DownloadV2Status | undefined> = {};
  private completedActivityGuids: Record<string, boolean | undefined> = {};
  private activityTracker?: ActivityTracker;
  private downloadTriggerDiagnosticsService: DownloadTriggerDiagnosticsService;
  private runtimeDiagnosticRecorder?: DownloadRuntimeDiagnosticRecorder;
  private isQueueScheduling: boolean = false;
  private initializationPromise?: Promise<void>;
  private pageDownloadIdentities: PageDownloadIdentity[] = [];

  constructor(
    engine?: DownloadV2Engine,
    requestCapture?: DownloadV2RequestCapture,
    repository?: DownloadV2Repository,
    platformAdapter?: PlatformDownloadAdapter,
    fileResolutionService?: DownloadFileResolutionAdapter,
    downloadPolicyService?: DownloadPolicyService,
    fileNameService?: DownloadFileNameService,
    activityTracker?: ActivityTracker,
    downloadTriggerDiagnosticsService?: DownloadTriggerDiagnosticsService,
    downloadTargetResolutionService?: DownloadTargetResolutionService,
    downloadQueuePolicyService?: DownloadQueuePolicyService,
    downloadNetworkPolicyService?: DownloadNetworkPolicyService
  ) {
    this.repository = repository ?? new PersistentDownloadV2Repository();
    this.engine = engine ?? new DownloadV2Engine(this.repository);
    this.requestCapture = requestCapture ?? new DownloadV2RequestCapture();
    this.platformAdapter = platformAdapter ?? new ArkWebDownloadBridge();
    this.fileResolutionService = fileResolutionService ?? new DownloadFileResolutionService();
    this.fileNameService = fileNameService ?? new DownloadFileNameService();
    this.downloadPolicyService = downloadPolicyService ?? new DownloadPolicyService();
    this.activityTracker = activityTracker;
    this.downloadTriggerDiagnosticsService = downloadTriggerDiagnosticsService ?? new DownloadTriggerDiagnosticsService();
    this.downloadTargetResolutionService = downloadTargetResolutionService ??
      new DownloadTargetResolutionService(this.fileResolutionService, this.downloadPolicyService);
    this.downloadQueuePolicyService = downloadQueuePolicyService ?? new DownloadQueuePolicyService();
    this.downloadNetworkPolicyService = downloadNetworkPolicyService ?? new DownloadNetworkPolicyService();
    this.bindRequestCaptureCallbacks();
  }

  initialize(): Promise<void> {
    if (this.initializationPromise !== undefined) {
      return this.initializationPromise;
    }
    this.initializationPromise = this.initializeRuntime()
      .catch((error: Error) => {
        this.initializationPromise = undefined;
        throw error;
      });
    return this.initializationPromise;
  }

  attachRuntimeDiagnosticRecorder(recorder: DownloadRuntimeDiagnosticRecorder): void {
    this.runtimeDiagnosticRecorder = recorder;
  }

  attachSystemNotificationService(service: DownloadV2SystemNotificationService): void {
    this.systemNotificationService = service;
  }

  private async initializeRuntime(): Promise<void> {
    await this.engine.initialize();
    this.engine.setObserver(this.buildEngineObserver());
    this.downloadNetworkPolicyService.startMonitoring((_snapshot: DownloadNetworkSnapshot): void => {
      void this.scheduleNextQueuedDownloads('network_changed');
    });
    // Resume local commits only. Never turn recovery into another HTTP request.
    const restoredFolders = new Set<string>();
    for (const task of this.engine.listTasks()) {
      const requested = task.persistence.requestedFolderUri;
      if (requested && task.privacyMode !== 'private' && task.dataScope !== 'session_ephemeral' &&
        !task.persistence.finalFileUri && task.status !== 'canceled' && task.status !== 'removed') {
        const policy = this.downloadPolicyService.resolveSavePolicy(this.buildSaveBoundary(task));
        const current = resolveCustomDownloadDirectory(policy.settings);
        this.directoryService.retainTaskFolder(task.guid, requested, current?.uri !== requested);
      }
      const folder = task.persistence.directFolderUri;
      if (folder && isDownloadV2ActiveStatus(task.status) && !restoredFolders.has(folder)) {
        await new DownloadDirectTargetService().restoreAccess(this.fileResolutionService, folder);
        restoredFolders.add(folder);
      }
      if (task.status === 'completed' && task.persistence.exportState === 'saving' &&
        task.privacyMode !== 'private' && task.dataScope !== 'session_ephemeral') {
        this.systemNotificationService?.handleTaskChanged(task, 'completed');
        void this.finalizeCompletedTask(task.guid, true);
      }
    }
    await this.reconnectPersistedActiveTasks();
  }

  setCellularDownloadsAllowed(allowed: boolean, rescheduleQueuedDownloads: boolean = true): void {
    this.downloadNetworkPolicyService.setCellularDownloadsAllowed(allowed);
    if (rescheduleQueuedDownloads) {
      void this.scheduleNextQueuedDownloads('cellular_download_policy_changed');
    }
  }

  async reconnectPersistedActiveTasks(): Promise<void> {
    const scanStartEvent: DownloadRuntimeDiagnosticEvent = {
      owner: 'service',
      operation: 'reconnect_scan',
      state: 'task_clone_pending',
      result: 'begin'
    };
    await this.runtimeDiagnosticRecorder?.recordDownloadRuntimeDiagnosticAndWait(scanStartEvent);
    const scanStartedAt = Date.now();
    const allTasks = this.engine.listTasks();
    const reconnectTargets = allTasks
      .filter((task: DownloadV2TaskEntity) => this.shouldReconnectPersistedTask(task));
    const scanResultEvent: DownloadRuntimeDiagnosticEvent = {
      owner: 'service',
      operation: 'reconnect_scan',
      state: `records=${allTasks.length} targets=${reconnectTargets.length} elapsed=${bucketRuntimeDiagnosticDuration(Date.now() - scanStartedAt)}`,
      result: 'ok'
    };
    await this.runtimeDiagnosticRecorder?.recordDownloadRuntimeDiagnosticAndWait(scanResultEvent);
    for (let index = 0; index < reconnectTargets.length; index += 1) {
      const task = reconnectTargets[index];
      const platformTaskId = task.runtime.platformTaskId?.trim() ?? '';
      const platformTaskToken = task.runtime.platformTaskToken?.trim() ?? '';
      const shouldRecordTarget = index < MAX_RECONNECT_TARGET_DIAGNOSTICS;
      const driverClass = task.persistence.downloadDriver ?? 'unknown';
      if (shouldRecordTarget) {
        const targetStartEvent: DownloadRuntimeDiagnosticEvent = {
          owner: 'service',
          operation: 'reconnect_target',
          state: `index=${index + 1}/${reconnectTargets.length} status=${task.status} driver=${driverClass}`,
          result: 'begin'
        };
        await this.runtimeDiagnosticRecorder?.recordDownloadRuntimeDiagnosticAndWait(targetStartEvent);
      }
      hilog.info(
        DOWNLOAD_V2_SERVICE_DOMAIN,
        DOWNLOAD_V2_SERVICE_TAG,
        'restore inspect guid=%{public}s status=%{public}s platformTaskId=%{public}s taskToken=%{public}s',
        task.guid,
        task.status,
        platformTaskId,
        platformTaskToken.length > 0 ? 'yes' : 'no'
      );
      let snapshot: PlatformDownloadSnapshot | undefined = undefined;
      if (platformTaskId.length > 0) {
        snapshot = await this.platformAdapter.reconnectDownload(task.guid, platformTaskId, platformTaskToken);
      }
      if (snapshot === undefined) {
        if (shouldRecordTarget) {
          const targetUnavailableEvent: DownloadRuntimeDiagnosticEvent = {
            owner: 'service',
            operation: 'reconnect_target',
            state: `index=${index + 1}/${reconnectTargets.length} status=${task.status} driver=${driverClass}`,
            result: platformTaskId.length > 0 ? 'unavailable' : 'no_platform_id'
          };
          this.runtimeDiagnosticRecorder?.recordDownloadRuntimeDiagnostic(targetUnavailableEvent);
        }
        hilog.warn(
          DOWNLOAD_V2_SERVICE_DOMAIN,
          DOWNLOAD_V2_SERVICE_TAG,
          'restore unavailable guid=%{public}s status=%{public}s',
          task.guid,
          task.status
        );
        this.markTaskRestoreUnavailable(task.guid);
        continue;
      }
      this.syncTaskFromPlatformEvent({
        type: 'updated',
        snapshot: snapshot
      }, true);
      if (shouldRecordTarget) {
        const targetRestoredEvent: DownloadRuntimeDiagnosticEvent = {
          owner: 'service',
          operation: 'reconnect_target',
          state: `index=${index + 1}/${reconnectTargets.length} status=${task.status} driver=${driverClass}`,
          result: 'restored'
        };
        this.runtimeDiagnosticRecorder?.recordDownloadRuntimeDiagnostic(targetRestoredEvent);
      }
    }
    await this.repository.flushPersistence();
  }

  setCallbacks(callbacks: DownloadV2ServiceCallbacks): void {
    this.callbacks = callbacks;
  }

  consumePlatformEvent(event: PlatformDownloadEvent, boundary: DownloadV2CaptureBoundary): boolean {
    this.downloadTriggerDiagnosticsService.recordPlatformEvent(event);
    if (event.type === 'before_download') {
      this.startInitializationOnDemand();
      const promotedManualPromptCount = this.requestCapture.removeManualPendingRequestsForUrl(event.snapshot.url);
      if (promotedManualPromptCount > 0) {
        hilog.info(
          DOWNLOAD_V2_SERVICE_DOMAIN,
          DOWNLOAD_V2_SERVICE_TAG,
          'promote platform before_download over manual pending url=%{public}s count=%{public}d',
          event.snapshot.url,
          promotedManualPromptCount
        );
      }
      if (this.shouldIgnoreDuplicatePlatformBeforeDownload(event.snapshot)) {
        hilog.info(
          DOWNLOAD_V2_SERVICE_DOMAIN,
          DOWNLOAD_V2_SERVICE_TAG,
          'ignore duplicate platform before_download guid=%{public}s url=%{public}s',
          event.snapshot.guid,
          event.snapshot.url
        );
        return true;
      }
      const requiresConfirmation = this.shouldRequireConfirmation(boundary);
      const captured = this.requestCapture.capturePlatformRequest(event.snapshot, boundary, requiresConfirmation);
      this.downloadTriggerDiagnosticsService.recordCapturedRequest(
        'arkweb_delegate',
        captured,
        'captured',
        requiresConfirmation ? 'prompt' : 'auto_start'
      );
      if (!requiresConfirmation) {
        void this.startCapturedRequest(captured, false, 'platform_before_download');
      }
      return true;
    }
    return this.syncTaskFromPlatformEvent(event);
  }

  createManualPrompt(
    url: string,
    boundary: DownloadV2CaptureBoundary,
    suggestedFileName?: string,
    sourceHost?: string,
    context?: DownloadV2ManualRequestContext
  ): DownloadV2Prompt | undefined {
    this.startInitializationOnDemand();
    const requiresConfirmation = this.shouldRequireConfirmation(boundary);
    const request = this.requestCapture.createManualRequest(
      url,
      boundary,
      suggestedFileName,
      sourceHost,
      requiresConfirmation,
      context
    );
    if (request === undefined) {
      return undefined;
    }
    this.downloadTriggerDiagnosticsService.recordCapturedRequest(
      'manual',
      request,
      'captured',
      requiresConfirmation ? 'prompt' : 'auto_start'
    );
    if (!requiresConfirmation) {
      void this.startCapturedRequest(request, false, 'manual_request');
      return undefined;
    }
    return this.requestCapture.getPendingPrompt();
  }

  /** The caller's batch download button already confirms these requests. Keep unrelated prompts intact. */
  async createConfirmedManualRequest(
    url: string,
    boundary: DownloadV2CaptureBoundary,
    suggestedFileName?: string,
    sourceHost?: string,
    context?: DownloadV2ManualRequestContext
  ): Promise<DownloadV2TaskEntity | undefined> {
    const request = this.requestCapture.createManualRequest(
      url, boundary, suggestedFileName, sourceHost, false, context
    );
    if (request === undefined) {
      return undefined;
    }
    const confirmed = this.requestCapture.confirmRequest(request.guid, false);
    if (confirmed === undefined) {
      return undefined;
    }
    this.downloadTriggerDiagnosticsService.recordCapturedRequest('manual', confirmed, 'captured', 'batch_confirmed');
    return this.createTaskFromCapturedRequest(confirmed, true);
  }

  createManualRequest(
    url: string,
    boundary: DownloadV2CaptureBoundary,
    suggestedFileName?: string,
    sourceHost?: string,
    context?: DownloadV2ManualRequestContext
  ): DownloadV2ManualRequestResult | undefined {
    this.startInitializationOnDemand();
    const requiresConfirmation = this.shouldRequireConfirmation(boundary);
    const request = this.requestCapture.createManualRequest(
      url,
      boundary,
      suggestedFileName,
      sourceHost,
      requiresConfirmation,
      context
    );
    if (request === undefined) {
      return undefined;
    }
    this.downloadTriggerDiagnosticsService.recordCapturedRequest(
      'manual',
      request,
      'captured',
      requiresConfirmation ? 'prompt' : 'auto_start'
    );
    if (!requiresConfirmation) {
      void this.startCapturedRequest(request, false, 'manual_request');
      return {
        guid: request.guid,
        started: true
      };
    }
    return {
      guid: request.guid,
      prompt: this.requestCapture.getPendingPrompt(),
      started: false
    };
  }

  getPendingPrompt(): DownloadV2Prompt | undefined {
    return this.requestCapture.getPendingPrompt();
  }

  /**
   * Exposes the captured request behind a prompt so callers can resolve facts
   * (such as the save location) against the boundary the request was captured
   * under, instead of whichever boundary happens to be active later.
   */
  getCapturedRequest(guid: string): DownloadV2CapturedRequest | undefined {
    return this.requestCapture.getPendingRequest(guid);
  }

  /**
   * Keeps the user agent from onDownloadStart. A download item created before that callback
   * is updated in place; one already confirmed picks the identity up before the transfer starts.
   */
  rememberPageDownloadIdentity(
    url: string,
    userAgent: string,
    contentDisposition: string,
    mimeType: string
  ): void {
    const normalizedUrl = this.normalizeDownloadIdentityUrl(url);
    const normalizedUserAgent = userAgent.trim();
    if (normalizedUrl.length <= 0 || normalizedUserAgent.length <= 0) {
      return;
    }
    const now = Date.now();
    this.pageDownloadIdentities = this.pageDownloadIdentities.filter((identity: PageDownloadIdentity) =>
      now - identity.observedAt <= DownloadV2Service.PAGE_DOWNLOAD_IDENTITY_WINDOW_MS &&
      identity.url !== normalizedUrl
    );
    this.pageDownloadIdentities.push({
      url: normalizedUrl,
      userAgent: normalizedUserAgent,
      contentDisposition: contentDisposition.trim(),
      mimeType: mimeType.trim(),
      observedAt: now
    });
    if (this.pageDownloadIdentities.length > DownloadV2Service.PAGE_DOWNLOAD_IDENTITY_LIMIT) {
      this.pageDownloadIdentities = this.pageDownloadIdentities.slice(
        this.pageDownloadIdentities.length - DownloadV2Service.PAGE_DOWNLOAD_IDENTITY_LIMIT
      );
    }
    const updatedCount = this.requestCapture.applyPageIdentityToPendingUrl(
      normalizedUrl,
      normalizedUserAgent,
      contentDisposition,
      mimeType
    );
    if (updatedCount > 0) {
      hilog.info(
        DOWNLOAD_V2_SERVICE_DOMAIN,
        DOWNLOAD_V2_SERVICE_TAG,
        'apply page download identity urlHost=%{public}s pending=%{public}d',
        this.downloadIdentityHost(normalizedUrl),
        updatedCount
      );
    }
  }

  clearPendingPrompt(guid?: string): void {
    const currentPrompt = this.requestCapture.getPendingPrompt();
    if (guid !== undefined && currentPrompt?.guid !== guid) {
      return;
    }
    const currentRequest = currentPrompt === undefined
      ? undefined
      : this.requestCapture.getPendingRequest(currentPrompt.guid);
    if (currentRequest !== undefined) {
      this.requestCapture.cancelRequest(currentRequest.guid);
      this.cancelPlatformPendingRequest(currentRequest);
    }
  }

  async confirmPendingPrompt(guid: string, fileName?: string): Promise<DownloadV2TaskEntity | undefined> {
    const currentPrompt = this.requestCapture.getPendingPrompt();
    hilog.info(
      DOWNLOAD_V2_SERVICE_DOMAIN,
      DOWNLOAD_V2_SERVICE_TAG,
      'confirm prompt begin guid=%{public}s currentPrompt=%{public}s existingTask=%{public}s',
      guid,
      currentPrompt?.guid ?? 'none',
      this.engine.findTask(guid)?.status ?? 'none'
    );
    const request = this.requestCapture.confirmRequest(guid);
    if (request === undefined) {
      hilog.warn(
        DOWNLOAD_V2_SERVICE_DOMAIN,
        DOWNLOAD_V2_SERVICE_TAG,
        'confirm prompt missing guid=%{public}s',
        guid
      );
      return undefined;
    }
    const task = await this.createTaskFromCapturedRequest(request, true, fileName);
    hilog.info(
      DOWNLOAD_V2_SERVICE_DOMAIN,
      DOWNLOAD_V2_SERVICE_TAG,
      'confirm prompt result guid=%{public}s status=%{public}s temp=%{public}s',
      guid,
      task?.status ?? 'none',
      task?.persistence.tempFilePath ?? ''
    );
    return task;
  }

  cancelPendingPrompt(guid: string): DownloadV2CapturedRequest | undefined {
    const canceledRequest = this.requestCapture.cancelRequest(guid);
    this.cancelPlatformPendingRequest(canceledRequest);
    return canceledRequest;
  }

  listTasks(boundary?: Partial<DownloadV2CaptureBoundary>): DownloadV2TaskEntity[] {
    return this.engine.listTasks(boundary);
  }

  findTask(guid: string): DownloadV2TaskEntity | undefined {
    return this.engine.findTask(guid);
  }

  exportCompletedTaskToSystemDownloads(guid: string): Promise<boolean> {
    return this.finalizeCompletedTask(guid, false, true);
  }

  syncActiveSnapshots(snapshots: PlatformDownloadSnapshot[]): boolean {
    let changed = false;
    snapshots.forEach((snapshot: PlatformDownloadSnapshot) => {
      const applied = this.syncTaskFromPlatformEvent({
        type: 'updated',
        snapshot: snapshot
      }, true);
      if (applied) {
        changed = true;
      }
    });
    return changed;
  }

  removeTaskRecord(guid: string, closingPrivateSession: boolean = false): boolean {
    const task = this.engine.findTask(guid);
    const isSessionCleanup = closingPrivateSession && task?.privacyMode === 'private' &&
      task.dataScope === 'session_ephemeral';
    if (!isSessionCleanup && (task?.persistence.exportState === 'saving' || this.exportsInFlight.has(guid))) {
      return false;
    }
    return this.engine.removeTaskRecord(guid);
  }

  async deleteCompletedFileAndRemoveTaskRecord(guid: string): Promise<DownloadV2CompletedFileRemovalResult> {
    const task = this.engine.findTask(guid);
    if (task === undefined || task.status !== 'completed' ||
      task.persistence.exportState === 'saving' || this.exportsInFlight.has(guid)) {
      return {
        recordRemoved: false,
        fileStatus: 'not_found'
      };
    }
    let deletedAnyFile = false;
    try {
      const files = task.persistence;
      const direct = files.directFolderUri;
      const tempFilePath = files.tempFilePath?.trim() ?? '';
      let finalFileUri = files.finalFileUri?.trim() ?? '';
      if (direct && files.exportTargetUri && !finalFileUri) {
        await new DownloadDirectTargetService().restoreAccess(this.fileResolutionService, direct);
        const recovered = await this.recoverWrittenTarget(files, tempFilePath, this.expectedDownloadBytes(task));
        finalFileUri = recovered?.finalFileUri ?? '';
      }
      if (finalFileUri.length > 0) {
        if (!direct) {
          await new DownloadDirectTargetService().restoreAccess(this.fileResolutionService,
            finalFileUri.slice(0, finalFileUri.lastIndexOf('/')));
        }
        const publicDeleteResult = await this.fileResolutionService.movePublicDocumentToTrash(finalFileUri);
        deletedAnyFile = publicDeleteResult === 'deleted';
      }
      if (tempFilePath.length > 0 && !(direct && finalFileUri)) {
        const localDeleteResult = direct === undefined ? await this.fileResolutionService.deleteLocalPath(tempFilePath) :
          await new DownloadDirectTargetService().removePart(this.fileResolutionService, direct, tempFilePath);
        if (direct && files.exportTargetUri && localDeleteResult === 'missing') {
          // The rename may have committed, but the recorded URI could not be verified.
          return { recordRemoved: false, fileStatus: 'failed' };
        }
        if (localDeleteResult === 'deleted') {
          deletedAnyFile = true;
        }
      }
      const recordRemoved = this.engine.removeTaskRecord(guid);
      if (!recordRemoved) {
        return {
          recordRemoved: false,
          fileStatus: 'not_found'
        };
      }
      await this.repository.flushPersistence();
      return {
        recordRemoved: true,
        fileStatus: deletedAnyFile ? 'deleted' : 'missing'
      };
    } catch (error) {
      hilog.warn(
        DOWNLOAD_V2_SERVICE_DOMAIN,
        DOWNLOAD_V2_SERVICE_TAG,
        'delete completed file failed guid=%{public}s file=%{public}s error=%{public}s',
        task.guid,
        task.suggestedFileName,
        JSON.stringify(error)
      );
      return {
        recordRemoved: false,
        fileStatus: 'failed'
      };
    }
  }

  async pauseTask(guid: string): Promise<boolean> {
    const task = this.engine.findTask(guid);
    if (task === undefined) {
      return false;
    }
    hilog.info(
      DOWNLOAD_V2_SERVICE_DOMAIN,
      DOWNLOAD_V2_SERVICE_TAG,
      'pause request guid=%{public}s platformTaskId=%{public}s',
      task.guid,
      task.runtime.platformTaskId ?? ''
    );
    if (!await this.platformAdapter.pauseDownload(task.guid, task.runtime.platformTaskId, task.runtime.platformTaskToken)) {
      hilog.warn(DOWNLOAD_V2_SERVICE_DOMAIN, DOWNLOAD_V2_SERVICE_TAG, 'pause platform failed guid=%{public}s', task.guid);
      return false;
    }
    const updatedTask = this.engine.dispatch(task.guid, 'pause', {
      progress: {
        speedBytesPerSecond: 0
      },
      runtime: {
        platformTaskId: task.runtime.platformTaskId,
        platformTaskToken: task.runtime.platformTaskToken,
        resumeCapability: 'live_resume'
      }
    });
    this.rememberExpectedStatus(task.guid, 'paused');
    await this.repository.flushPersistence();
    void this.scheduleNextQueuedDownloads('pause');
    return updatedTask !== undefined;
  }

  async resumeTask(guid: string): Promise<boolean> {
    const task = this.engine.findTask(guid);
    if (task === undefined) {
      return false;
    }
    hilog.info(
      DOWNLOAD_V2_SERVICE_DOMAIN,
      DOWNLOAD_V2_SERVICE_TAG,
      'resume request guid=%{public}s status=%{public}s received=%{public}d total=%{public}d resumeCapability=%{public}s platformTaskId=%{public}s',
      task.guid,
      task.status,
      task.progress.receivedBytes,
      task.progress.totalBytes,
      task.runtime.resumeCapability,
      task.runtime.platformTaskId ?? ''
    );
    if (canContinueDownloadV2TaskFromPersistedData(task)) {
      hilog.info(
        DOWNLOAD_V2_SERVICE_DOMAIN,
        DOWNLOAD_V2_SERVICE_TAG,
        'resume rebuild persisted task guid=%{public}s received=%{public}d',
        task.guid,
        task.progress.receivedBytes
      );
      return this.retryTask(task.guid);
    }
    if (task.status !== 'paused') {
      return false;
    }
    const persistence = this.mergePersistenceSnapshot(task, this.buildPlatformSnapshotFromTask(task));
    persistence.resumeMode = task.persistence.downloadDriver === 'libcurl' && !this.platformAdapter.hasActiveDownload(task.guid)
      ? 'platform_live_resume' : 'queued_live_resume';
    const queued = this.engine.dispatch(task.guid, 'queue', {
      progress: { speedBytesPerSecond: 0 },
      persistence: persistence,
      failure: buildDownloadV2EmptyFailure()
    });
    if (queued === undefined) {
      return false;
    }
    await this.repository.flushPersistence();
    const started = await this.startPreparedTaskFromRequest(this.buildCapturedRequestFromTask(queued), queued, 'resume');
    await this.repository.flushPersistence();
    return started || this.engine.findTask(guid)?.status === 'queued';
  }

  async retryTask(guid: string): Promise<boolean> {
    const task = this.engine.findTask(guid);
    if (task === undefined || task.status !== 'failed' ||
      (task.persistence.downloadDriver === 'arkweb' && task.failure.code === 'context_lost' &&
        !task.failure.retriable) ||
      (task.persistence.tempFilePath?.trim().length ?? 0) <= 0) {
      return false;
    }
    // Queue before invoking either adapter: a resume may synchronously emit running/finished.
    // Dispatching retry afterwards would overwrite that state and start the same transfer twice.
    const persistence = this.mergePersistenceSnapshot(task, this.buildPlatformSnapshotFromTask(task));
    if (persistence.resumeMode === 'queued_live_resume') persistence.resumeMode = 'platform_live_resume';
    const queuedTask = this.engine.dispatch(task.guid, 'retry', {
      progress: { speedBytesPerSecond: 0 },
      persistence: persistence,
      failure: buildDownloadV2EmptyFailure()
    });
    if (queuedTask === undefined) {
      return false;
    }
    await this.repository.flushPersistence();
    const request = this.buildCapturedRequestFromTask(queuedTask);
    const started = await this.startPreparedTaskFromRequest(request, queuedTask, 'retry');
    await this.repository.flushPersistence();
    return started || this.engine.findTask(guid)?.status === 'queued';
  }

  async cancelTask(guid: string): Promise<boolean> {
    const task = this.engine.findTask(guid);
    if (task === undefined) {
      return false;
    }
    if (!await this.platformAdapter.cancelDownload(task.guid, task.runtime.platformTaskId, task.runtime.platformTaskToken)) {
      if (!this.canCancelTaskLocally(task)) {
        return false;
      }
      return this.cancelTaskLocally(task);
    }
    const updatedTask = this.engine.dispatch(task.guid, 'cancel', {
      progress: {
        speedBytesPerSecond: 0
      },
      failure: {
        code: 'canceled',
        sourceCode: task.failure.sourceCode,
        message: resolveAppResourceText($r('app.string.download_canceled_message')),
        retriable: false
      },
      runtime: {
        platformTaskId: task.runtime.platformTaskId,
        platformTaskToken: task.runtime.platformTaskToken,
        resumeCapability: 'none'
      }
    });
    await this.repository.flushPersistence();
    void this.scheduleNextQueuedDownloads('cancel');
    return updatedTask !== undefined;
  }

  async cancelAndRemoveTask(guid: string): Promise<boolean> {
    const task = this.engine.findTask(guid);
    if (task === undefined || task.status === 'completed' || task.status === 'removed') {
      return false;
    }
    const canceled = task.status === 'canceled' ? true : await this.cancelTask(guid);
    const latestTask = this.engine.findTask(guid);
    // Completion can win while the native cancellation is in flight.
    if (latestTask === undefined || latestTask.status === 'completed' || latestTask.status === 'removed') {
      return false;
    }
    if (!canceled && !this.canRemoveTaskLocally(latestTask)) {
      return false;
    }
    if (!await this.cleanupLocalTempFile(latestTask.persistence.tempFilePath, latestTask.guid,
      latestTask.suggestedFileName, 'remove', latestTask.persistence.directFolderUri)) {
      return false;
    }
    const removed = this.engine.removeTaskRecord(guid);
    await this.repository.flushPersistence();
    return removed;
  }

  private shouldRequireConfirmation(boundary: DownloadV2CaptureBoundary): boolean {
    return this.downloadPolicyService.resolveSavePolicy({
      windowId: boundary.windowId,
      profileId: boundary.profileId,
      privacyMode: boundary.privacyMode,
      dataScope: boundary.dataScope,
      sourcePageUrl: boundary.sourcePageUrl
    }).requiresConfirmation;
  }

  private async startCapturedRequest(
    request: DownloadV2CapturedRequest,
    requiresConfirmation: boolean,
    source: string
  ): Promise<DownloadV2TaskEntity | undefined> {
    const requestToStart = requiresConfirmation
      ? request
      : (this.requestCapture.confirmRequest(request.guid) ?? request);
    hilog.info(
      DOWNLOAD_V2_SERVICE_DOMAIN,
      DOWNLOAD_V2_SERVICE_TAG,
      'start captured request guid=%{public}s source=%{public}s requiresConfirmation=%{public}s',
      request.guid,
      source,
      requiresConfirmation ? 'true' : 'false'
    );
    this.downloadTriggerDiagnosticsService.recordCapturedRequest(
      source === 'platform_before_download' ? 'arkweb_delegate' : 'manual',
      requestToStart,
      'captured',
      source
    );
    return this.createTaskFromCapturedRequest(requestToStart, requiresConfirmation);
  }

  private shouldIgnoreDuplicatePlatformBeforeDownload(snapshot: PlatformDownloadSnapshot): boolean {
    const guid = snapshot.guid.trim();
    if (guid.length <= 0) {
      return false;
    }
    if (this.requestCapture.getPendingRequest(guid)?.platformSnapshot !== undefined) {
      return true;
    }
    const task = this.engine.findTask(guid);
    return task !== undefined && !isDownloadV2TerminalStatus(task.status);
  }

  private cancelPlatformPendingRequest(request?: DownloadV2CapturedRequest): void {
    if (request?.platformSnapshot === undefined) {
      return;
    }
    this.platformAdapter.cancelPendingDownload(request.guid);
  }

  private bindRequestCaptureCallbacks(): void {
    this.requestCapture.setCallbacks({
      onPromptChanged: (prompt?: DownloadV2Prompt) => {
        this.callbacks.onPromptChanged?.(prompt);
      }
    });
  }

  private startInitializationOnDemand(): void {
    void this.initialize().catch((_error: Error): void => {});
  }

  private async createTaskFromCapturedRequest(
    request: DownloadV2CapturedRequest,
    requiresConfirmation: boolean,
    confirmedFileName?: string
  ): Promise<DownloadV2TaskEntity | undefined> {
    this.applyRememberedPageDownloadIdentity(request);
    await this.initialize();
    this.applyRememberedPageDownloadIdentity(request);
    // The selected transport owns every request, including HTTP redirects and cookies.
    // A speculative HTML GET would consume one-use URLs before that transport starts.
    // Manual downloads save the selected resource; HTML/JS navigation belongs to ArkWeb.
    const requestToCreate = request;
    const normalizedConfirmedFileName = confirmedFileName?.trim() ?? '';
    if (normalizedConfirmedFileName.length > 0) {
      const userFileName = this.fileNameService.ensureExtension(
        normalizedConfirmedFileName,
        requestToCreate.mimeType,
        requestToCreate.url
      );
      requestToCreate.suggestedFileName = userFileName;
      if (requestToCreate.platformSnapshot !== undefined) {
        requestToCreate.platformSnapshot.suggestedFileName = userFileName;
      }
    }
    if (!this.downloadPolicyService.canWriteSessionTasks({
      windowId: requestToCreate.boundary.windowId,
      profileId: requestToCreate.boundary.profileId,
      privacyMode: requestToCreate.boundary.privacyMode,
      dataScope: requestToCreate.boundary.dataScope,
      sourcePageUrl: requestToCreate.boundary.sourcePageUrl
    })) {
      return undefined;
    }
    hilog.info(
      DOWNLOAD_V2_SERVICE_DOMAIN,
      DOWNLOAD_V2_SERVICE_TAG,
      'create task begin guid=%{public}s file=%{public}s url=%{public}s snapshot=%{public}s confirm=%{public}s boundary=%{public}s/%{public}s/%{public}s/%{public}s',
      requestToCreate.guid,
      requestToCreate.suggestedFileName,
      requestToCreate.url,
      requestToCreate.platformSnapshot !== undefined ? 'yes' : 'no',
      requiresConfirmation ? 'true' : 'false',
      requestToCreate.boundary.windowId,
      requestToCreate.boundary.profileId,
      requestToCreate.boundary.privacyMode,
      requestToCreate.boundary.dataScope
    );
    const createdTask = this.engine.createTask({
      guid: requestToCreate.guid,
      suggestedFileName: requestToCreate.suggestedFileName,
      request: {
        url: requestToCreate.url,
        originalUrl: requestToCreate.originalUrl,
        method: requestToCreate.method,
        sourcePageUrl: requestToCreate.sourcePageUrl,
        sourceHost: requestToCreate.sourceHost,
        userAgent: requestToCreate.userAgent,
        referer: requestToCreate.referer,
        mimeType: requestToCreate.mimeType,
        contentDisposition: requestToCreate.contentDisposition,
        headers: requestToCreate.headers
      },
      boundary: createDownloadV2BoundarySnapshot(
        requestToCreate.boundary.profileId,
        requestToCreate.boundary.privacyMode,
        requestToCreate.boundary.dataScope,
        requestToCreate.boundary.windowId
      ),
      progress: {
        totalBytes: requestToCreate.totalBytes,
        receivedBytes: 0,
        speedBytesPerSecond: 0
      },
      requiresConfirmation: requiresConfirmation
    });
    const queuedTask = requiresConfirmation
      ? (this.engine.dispatch(createdTask.guid, 'confirm') ?? createdTask)
      : createdTask;
    hilog.info(
      DOWNLOAD_V2_SERVICE_DOMAIN,
      DOWNLOAD_V2_SERVICE_TAG,
      'create task queued guid=%{public}s status=%{public}s',
      queuedTask.guid,
      queuedTask.status
    );
    const downloadDriver = this.resolveInitialDownloadDriver(requestToCreate);
    // ArkWeb accepts an authorized path without replaying the page's request.
    // The native downloader also owns resume metadata and HLS parts, kept in the sandbox.
    const direct = downloadDriver === 'arkweb' && requestToCreate.platformSnapshot !== undefined &&
      /^https?:\/\//i.test(requestToCreate.url) && !this.isHlsCapturedRequest(requestToCreate);
    const targetPlan = await this.downloadTargetResolutionService.resolveTargetPlan(requestToCreate, direct);
    const afterSelection = this.engine.findTask(queuedTask.guid);
    if (afterSelection === undefined || afterSelection.status === 'canceled' || afterSelection.status === 'removed') {
      this.directoryService.finishTaskFolder(queuedTask.guid);
      return undefined;
    }
    if (targetPlan === undefined) {
      hilog.error(
        DOWNLOAD_V2_SERVICE_DOMAIN,
        DOWNLOAD_V2_SERVICE_TAG,
        'create task target resolve failed guid=%{public}s file=%{public}s',
        requestToCreate.guid,
        requestToCreate.suggestedFileName
      );
      this.engine.dispatch(queuedTask.guid, 'fail', {
        failure: {
          code: 'file_system',
          message: resolveAppResourceText($r('app.string.download_start_no_directory')),
          retriable: true
        }
      });
      await this.repository.flushPersistence();
      this.callbacks.onError?.(resolveAppResourceText($r('app.string.download_start_no_directory')));
      return this.engine.findTask(queuedTask.guid);
    }
    hilog.info(
      DOWNLOAD_V2_SERVICE_DOMAIN,
      DOWNLOAD_V2_SERVICE_TAG,
      'create task target resolved guid=%{public}s path=%{public}s display=%{public}s mode=%{public}s export=%{public}s',
      requestToCreate.guid,
      targetPlan.tempFilePath,
      targetPlan.initialDisplayPath,
      targetPlan.storageMode,
      targetPlan.completionExportPolicy
    );
    const sourceSnapshot = requestToCreate.platformSnapshot;
    this.downloadTriggerDiagnosticsService.recordDriverSelection(requestToCreate, downloadDriver);
    const preparedTask = this.engine.synchronizeTask(queuedTask.guid, {
      resolvedFileName: targetPlan.fileName,
      persistence: {
        tempFilePath: targetPlan.tempFilePath,
        requestedFolderUri: targetPlan.requestedFolderUri,
        directFolderUri: targetPlan.directFolderUri,
        finalFileUri: queuedTask.persistence.finalFileUri,
        finalDisplayPath: targetPlan.initialDisplayPath,
        partialFilePath: targetPlan.partialFilePath,
        writtenBytes: 0,
        downloadDriver: downloadDriver,
        resumeMode: 'platform_live_resume',
        needsFullRestart: false,
        segmentPlan: undefined
      },
      runtime: {
        platformTaskId: '',
        platformTaskToken: undefined,
        resumeCapability: sourceSnapshot === undefined ? 'none' : this.resolveResumeCapability(sourceSnapshot.state)
      }
    });
    await this.repository.flushPersistence();
    const latestPreparedTask = this.engine.findTask(queuedTask.guid) ?? preparedTask ?? queuedTask;
    const admission = this.downloadQueuePolicyService.resolveStartAdmission(
      this.engine.listTasks(),
      latestPreparedTask.guid,
      this.downloadNetworkPolicyService.resolveStartAdmission()
    );
    if (!admission.canStartNow) {
      this.persistQueuedAdmissionReason(latestPreparedTask, admission.reason);
      await this.repository.flushPersistence();
      hilog.info(
        DOWNLOAD_V2_SERVICE_DOMAIN,
        DOWNLOAD_V2_SERVICE_TAG,
        'create task queued for scheduler guid=%{public}s reason=%{public}s running=%{public}d queued=%{public}d max=%{public}d network=%{public}s',
        latestPreparedTask.guid,
        admission.reason,
        admission.runningCount,
        admission.queuedCount,
        admission.maxConcurrentDownloads,
        admission.networkMessage ?? ''
      );
      this.notifyQueuedAdmission(requestToCreate.suggestedFileName, admission.reason);
      return latestPreparedTask;
    }
    this.applyRememberedPageDownloadIdentity(requestToCreate);
    await this.startPreparedTaskFromRequest(requestToCreate, latestPreparedTask, 'create_task');
    return preparedTask ?? this.engine.findTask(queuedTask.guid);
  }

  private resolveInitialDownloadDriver(request: DownloadV2CapturedRequest): DownloadV2Driver {
    const method = request.method.trim().toUpperCase();
    // Non-GET requests (POST "download a copy" flows such as Office on the web) cannot be
    // replayed through libcurl because ArkWeb does not expose the request body, so ArkWeb
    // finishes those itself.
    if (method !== 'GET') {
      return 'arkweb';
    }
    // blob:/data: and other non-http(s) URLs only resolve inside the renderer that produced
    // them, so libcurl cannot fetch them either; ArkWeb writes those itself.
    const normalized = request.url.trim().toLowerCase();
    if (!normalized.startsWith('http://') && !normalized.startsWith('https://')) {
      return 'arkweb';
    }
    // The browser already started this request with the page session. Replaying a signed
    // download through libcurl consumes the one-time URL and the server answers HTTP 403.
    if (request.platformSnapshot !== undefined && !this.isHlsCapturedRequest(request)) {
      return 'arkweb';
    }
    return 'libcurl';
  }

  private isHlsCapturedRequest(request: DownloadV2CapturedRequest): boolean {
    const url = request.url.trim().toLowerCase();
    const mime = request.mimeType?.trim().toLowerCase() ?? '';
    return url.indexOf('.m3u8') >= 0 || mime.indexOf('mpegurl') >= 0 || mime.indexOf('hls') >= 0;
  }

  private async startPreparedTaskFromRequest(
    request: DownloadV2CapturedRequest,
    task: DownloadV2TaskEntity,
    reason: string
  ): Promise<boolean> {
    this.persistPageDownloadIdentity(task, request);
    const currentTask = this.engine.findTask(task.guid);
    if (currentTask === undefined) {
      return false;
    }
    const targetPath = currentTask.persistence.tempFilePath?.trim() ?? '';
    const downloadDriver = currentTask.persistence.downloadDriver ?? 'libcurl';
    if (targetPath.length <= 0 || currentTask.status !== 'queued') {
      hilog.warn(
        DOWNLOAD_V2_SERVICE_DOMAIN,
        DOWNLOAD_V2_SERVICE_TAG,
        'start prepared rejected guid=%{public}s reason=%{public}s status=%{public}s path=%{public}s driver=%{public}s',
        currentTask.guid,
        reason,
        currentTask.status,
        targetPath,
        downloadDriver
      );
      return false;
    }
    const admission = this.downloadQueuePolicyService.resolveStartAdmission(
      this.engine.listTasks(),
      currentTask.guid,
      this.downloadNetworkPolicyService.resolveStartAdmission()
    );
    if (!admission.canStartNow) {
      this.persistQueuedAdmissionReason(currentTask, admission.reason);
      await this.repository.flushPersistence();
      hilog.info(
        DOWNLOAD_V2_SERVICE_DOMAIN,
        DOWNLOAD_V2_SERVICE_TAG,
        'start prepared deferred guid=%{public}s reason=%{public}s running=%{public}d queued=%{public}d max=%{public}d network=%{public}s',
        task.guid,
        admission.reason,
        admission.runningCount,
        admission.queuedCount,
        admission.maxConcurrentDownloads,
        admission.networkMessage ?? ''
      );
      return false;
    }
    hilog.info(
      DOWNLOAD_V2_SERVICE_DOMAIN,
      DOWNLOAD_V2_SERVICE_TAG,
      'start prepared begin guid=%{public}s reason=%{public}s path=%{public}s driver=%{public}s',
      request.guid,
      reason,
      targetPath,
      downloadDriver
    );
    // Reserve the queue slot synchronously. A cold native import or ArkWeb callback
    // can yield long enough for a second drain or another task to be admitted.
    this.engine.dispatch(currentTask.guid, 'start');
    this.rememberExpectedStatus(currentTask.guid, 'running');
    let startedSnapshot: PlatformDownloadSnapshot | undefined;
    const resumeExisting = currentTask.persistence.resumeMode === 'queued_live_resume';
    if (resumeExisting) {
      const resumed = await this.platformAdapter.resumeDownload(
        currentTask.guid, currentTask.runtime.platformTaskId, currentTask.runtime.platformTaskToken
      );
      if (resumed) {
        startedSnapshot = this.platformAdapter.getActiveDownloadSnapshot(currentTask.guid) ??
          this.buildPlatformSnapshotFromTask(currentTask);
        if (this.isPendingState(startedSnapshot.state)) startedSnapshot.state = 'IN_PROGRESS';
      }
    } else if (downloadDriver !== 'arkweb' && currentTask.timing.failedAt !== undefined &&
      (currentTask.runtime.platformTaskId?.trim().length ?? 0) > 0) {
      const retried = await this.platformAdapter.retryDownload(
        currentTask.guid, targetPath, currentTask.runtime.platformTaskId,
        currentTask.runtime.platformTaskToken, this.resolveTaskHlsSegmentConcurrency(currentTask)
      );
      if (retried) {
        startedSnapshot = this.platformAdapter.getActiveDownloadSnapshot(currentTask.guid) ??
          this.buildPlatformSnapshotFromTask(currentTask);
        startedSnapshot.state = 'IN_PROGRESS';
      }
    }
    if (startedSnapshot === undefined && !resumeExisting) {
      startedSnapshot = await this.startDirectRequest(request, targetPath, currentTask);
    }
    if (startedSnapshot === undefined) {
      const status = this.engine.findTask(currentTask.guid)?.status;
      if (status !== 'running') return false;
      await this.failPreparedTaskStart(currentTask, request, downloadDriver);
      return false;
    }
    const statusAfterStart = this.engine.findTask(currentTask.guid)?.status;
    if (statusAfterStart === undefined || statusAfterStart === 'canceled' || statusAfterStart === 'removed') {
      await this.platformAdapter.cancelDownload(currentTask.guid, startedSnapshot.platformTaskId, startedSnapshot.platformTaskToken);
      return false;
    }
    if (statusAfterStart === 'failed' || statusAfterStart === 'paused') {
      return false;
    }
    if (statusAfterStart === 'completed') return true;
    this.downloadTriggerDiagnosticsService.recordStartResult(request, true, downloadDriver);
    hilog.info(
      DOWNLOAD_V2_SERVICE_DOMAIN,
      DOWNLOAD_V2_SERVICE_TAG,
      'start prepared accepted guid=%{public}s state=%{public}s taskId=%{public}s received=%{public}d total=%{public}d reason=%{public}s',
      request.guid,
      startedSnapshot.state,
      startedSnapshot.platformTaskId ?? '',
      startedSnapshot.receivedBytes,
      startedSnapshot.totalBytes,
      reason
    );
    this.syncTaskFromPlatformEvent({
      type: 'updated',
      snapshot: startedSnapshot
    });
    this.markStartedSnapshotAccepted(currentTask.guid, startedSnapshot);
    this.callbacks.onInfo?.(resolveAppResourceText($r('app.string.download_started', request.suggestedFileName)));
    return true;
  }

  private async failPreparedTaskStart(
    task: DownloadV2TaskEntity,
    request: DownloadV2CapturedRequest,
    downloadDriver: DownloadV2Driver
  ): Promise<void> {
    this.downloadTriggerDiagnosticsService.recordStartResult(
      request,
      false,
      downloadDriver,
      'adapter_start_failed'
    );
    hilog.error(
      DOWNLOAD_V2_SERVICE_DOMAIN,
      DOWNLOAD_V2_SERVICE_TAG,
      'start prepared failed guid=%{public}s path=%{public}s driver=%{public}s',
      request.guid,
      task.persistence.tempFilePath ?? '',
      downloadDriver
    );
    const failure: DownloadV2Failure = downloadDriver === 'arkweb' &&
      !this.platformAdapter.hasActiveDownload(task.guid)
      ? this.buildArkWebContextUnavailableFailure(task)
      : {
        code: 'unknown',
        message: resolveAppResourceText($r('app.string.download_start_failed', request.suggestedFileName)),
        retriable: true
      };
    this.engine.dispatch(task.guid, 'fail', { failure: failure });
    await this.repository.flushPersistence();
    this.callbacks.onError?.(failure.message);
    void this.scheduleNextQueuedDownloads('start_failed');
  }

  private markStartedSnapshotAccepted(guid: string, snapshot: PlatformDownloadSnapshot): void {
    const latestTask = this.engine.findTask(guid);
    if (latestTask === undefined || latestTask.status !== 'queued') {
      return;
    }
    const nextPersistence = this.mergePersistenceSnapshot(latestTask, snapshot, {
      totalBytes: snapshot.totalBytes,
      receivedBytes: Math.max(latestTask.progress.receivedBytes, snapshot.receivedBytes),
      speedBytesPerSecond: snapshot.currentSpeed
    });
    nextPersistence.restartReason = undefined;
    nextPersistence.needsFullRestart = false;
    const startedTask = this.engine.dispatch(guid, 'start', {
      progress: {
        totalBytes: snapshot.totalBytes > 0 ? snapshot.totalBytes : latestTask.progress.totalBytes,
        receivedBytes: Math.max(latestTask.progress.receivedBytes, snapshot.receivedBytes),
        speedBytesPerSecond: snapshot.currentSpeed,
        progressFraction: snapshot.progressFraction ?? -1,
        estimatedTotalBytes: snapshot.estimatedTotalBytes ?? 0
      },
      persistence: nextPersistence,
      runtime: {
        platformTaskId: snapshot.platformTaskId ?? latestTask.runtime.platformTaskId,
        platformTaskToken: snapshot.platformTaskToken ?? latestTask.runtime.platformTaskToken,
        resumeCapability: this.resolveResumeCapability(snapshot.state)
      },
      failure: buildDownloadV2EmptyFailure(),
      timing: {
        startedAt: Date.now()
      }
    });
    if (startedTask !== undefined) {
      this.rememberExpectedStatus(guid, 'running');
    }
  }

  private async scheduleNextQueuedDownloads(reason: string): Promise<void> {
    if (this.isQueueScheduling) {
      return;
    }
    this.isQueueScheduling = true;
    // One drain must never hand the same task to the adapter twice. A successful start moves the
    // task to `running` and a deferred admission makes the next plan un-startable, so a guid that
    // comes back around is a start that keeps reporting failure without moving the task out of
    // `queued`. Retrying it here is what turned one un-startable download into an unbounded
    // main-thread loop, so stop and leave the task for the user instead.
    const attemptedGuids = new Set<string>();
    try {
      while (true) {
        const plan = this.downloadQueuePolicyService.buildSchedulePlan(
          this.engine.listTasks(),
          this.downloadNetworkPolicyService.resolveStartAdmission()
        );
        if (!plan.canStartNow || plan.nextGuid === undefined) {
          this.logQueueScheduleIdle(reason, plan);
          return;
        }
        if (attemptedGuids.has(plan.nextGuid)) {
          hilog.warn(
            DOWNLOAD_V2_SERVICE_DOMAIN,
            DOWNLOAD_V2_SERVICE_TAG,
            'queue schedule stalled guid=%{public}s reason=%{public}s attempted=%{public}d; leaving task queued',
            plan.nextGuid,
            reason,
            attemptedGuids.size
          );
          return;
        }
        const task = this.engine.findTask(plan.nextGuid);
        if (task === undefined || task.status !== 'queued') {
          return;
        }
        attemptedGuids.add(plan.nextGuid);
        const request = this.buildCapturedRequestFromTask(task);
        this.applyRememberedPageDownloadIdentity(request);
        const started = await this.startPreparedTaskFromRequest(request, task, reason);
        if (!started) {
          const afterFailurePlan = this.downloadQueuePolicyService.buildSchedulePlan(
            this.engine.listTasks(),
            this.downloadNetworkPolicyService.resolveStartAdmission()
          );
          if (!afterFailurePlan.canStartNow || afterFailurePlan.nextGuid === undefined) {
            return;
          }
        }
      }
    } finally {
      this.isQueueScheduling = false;
    }
  }

  private logQueueScheduleIdle(reason: string, plan: DownloadQueueSchedulePlan): void {
    hilog.info(
      DOWNLOAD_V2_SERVICE_DOMAIN,
      DOWNLOAD_V2_SERVICE_TAG,
      'queue schedule idle reason=%{public}s admission=%{public}s running=%{public}d queued=%{public}d max=%{public}d network=%{public}s',
      reason,
      plan.reason,
      plan.runningCount,
      plan.queuedCount,
      plan.maxConcurrentDownloads,
      plan.networkMessage ?? ''
    );
  }

  private notifyQueuedAdmission(
    suggestedFileName: string,
    reason: 'concurrency_limit' | 'waiting_wifi' | 'offline_network' | 'network_unknown' | 'not_startable' | 'start_now'
  ): void {
    if (reason === 'concurrency_limit') {
      this.callbacks.onInfo?.(resolveAppResourceText($r('app.string.download_queued', suggestedFileName)));
      return;
    }
    if (reason === 'waiting_wifi') {
      this.callbacks.onInfo?.(resolveAppResourceText($r('app.string.download_queued_wifi', suggestedFileName)));
      return;
    }
    if (reason === 'offline_network') {
      this.callbacks.onInfo?.(resolveAppResourceText($r('app.string.download_queued_offline', suggestedFileName)));
      return;
    }
    if (reason === 'network_unknown') {
      this.callbacks.onInfo?.(resolveAppResourceText($r('app.string.download_queued_unknown_network', suggestedFileName)));
    }
  }

  private persistQueuedAdmissionReason(
    task: DownloadV2TaskEntity,
    reason: 'concurrency_limit' | 'waiting_wifi' | 'offline_network' | 'network_unknown' | 'not_startable' | 'start_now'
  ): void {
    const restartReason = this.resolveQueuedRestartReason(reason);
    task.persistence.restartReason = restartReason;
    this.engine.synchronizeTask(task.guid, { persistence: task.persistence });
  }

  private resolveQueuedRestartReason(
    reason: 'concurrency_limit' | 'waiting_wifi' | 'offline_network' | 'network_unknown' | 'not_startable' | 'start_now'
  ): string | undefined {
    switch (reason) {
      case 'concurrency_limit':
        return 'queued_concurrency_limit';
      case 'waiting_wifi':
        return 'waiting_wifi';
      case 'offline_network':
        return 'waiting_network';
      case 'network_unknown':
        return 'network_unknown';
      default:
        return undefined;
    }
  }

  private persistPageDownloadIdentity(
    task: DownloadV2TaskEntity,
    request: DownloadV2CapturedRequest
  ): void {
    const userAgent = request.userAgent?.trim() ?? '';
    const contentDisposition = request.contentDisposition?.trim() ?? '';
    const mimeType = request.mimeType?.trim() ?? '';
    const storedUserAgent = task.request.userAgent?.trim() ?? '';
    const storedDisposition = task.request.contentDisposition?.trim() ?? '';
    const storedMimeType = task.request.mimeType?.trim() ?? '';
    if ((userAgent.length <= 0 || userAgent === storedUserAgent) &&
      (contentDisposition.length <= 0 || contentDisposition === storedDisposition) &&
      (mimeType.length <= 0 || mimeType === storedMimeType)) {
      return;
    }
    this.engine.synchronizeTask(task.guid, {
      request: {
        url: task.request.url,
        originalUrl: task.request.originalUrl,
        method: task.request.method,
        sourcePageUrl: task.request.sourcePageUrl,
        sourceHost: task.request.sourceHost,
        userAgent: userAgent.length > 0 ? userAgent : task.request.userAgent,
        referer: task.request.referer,
        mimeType: mimeType.length > 0 ? mimeType : task.request.mimeType,
        contentDisposition: contentDisposition.length > 0 ? contentDisposition : task.request.contentDisposition,
        headers: task.request.headers
      }
    });
  }

  private buildCapturedRequestFromTask(task: DownloadV2TaskEntity): DownloadV2CapturedRequest {
    return {
      guid: task.guid,
      url: task.request.url,
      originalUrl: task.request.originalUrl,
      suggestedFileName: task.resolvedFileName ?? task.suggestedFileName,
      sourceHost: task.request.sourceHost ?? '',
      totalBytes: task.progress.totalBytes,
      mimeType: task.request.mimeType,
      method: task.request.method,
      userAgent: task.request.userAgent,
      referer: task.request.referer,
      contentDisposition: task.request.contentDisposition,
      headers: task.request.headers,
      sourcePageUrl: task.request.sourcePageUrl,
      platformSnapshot: undefined,
      boundary: {
        windowId: task.windowId ?? '',
        profileId: task.profileId,
        privacyMode: task.privacyMode,
        dataScope: task.dataScope,
        sourcePageUrl: task.request.sourcePageUrl
      },
      createdAt: task.timing.createdAt
    };
  }

  private buildPlatformSnapshotFromTask(task: DownloadV2TaskEntity): PlatformDownloadSnapshot {
    return {
      guid: task.guid,
      url: task.request.url,
      originalUrl: task.request.originalUrl,
      suggestedFileName: task.resolvedFileName ?? task.suggestedFileName,
      totalBytes: task.progress.totalBytes,
      progressFraction: task.progress.progressFraction,
      estimatedTotalBytes: task.progress.estimatedTotalBytes,
      receivedBytes: task.progress.receivedBytes,
      currentSpeed: task.progress.speedBytesPerSecond,
      state: 'PENDING',
      lastErrorCode: task.failure.sourceCode ?? 0,
      mimeType: task.request.mimeType,
      method: task.request.method,
      userAgent: task.request.userAgent,
      referer: task.request.referer,
      contentDisposition: task.request.contentDisposition,
      headers: task.request.headers,
      hlsSegmentConcurrency: this.resolveTaskHlsSegmentConcurrency(task),
      platformTaskId: task.runtime.platformTaskId,
      platformTaskToken: task.runtime.platformTaskToken,
      downloadDriver: task.persistence.downloadDriver,
      privacyMode: task.privacyMode
    };
  }

  private syncTaskFromPlatformEvent(event: PlatformDownloadEvent, silent: boolean = false): boolean {
    const currentTask = this.engine.findTask(event.snapshot.guid);
    if (currentTask === undefined) {
      return false;
    }
    // Late snapshots must not put an already published task back into saving,
    // restore the old temporary path, or dispatch a second export.
    if (currentTask.status === 'completed') {
      return true;
    }
    // Once compatibility recovery has replaced the transport, a late callback from the
    // interrupted ArkWeb item must not fail or cancel its replacement.
    if (currentTask.persistence.downloadDriver === 'libcurl' && event.snapshot.downloadDriver === 'arkweb') {
      return true;
    }
    if (currentTask.persistence.resumeMode === 'queued_live_resume' &&
      (this.isPausedState(event.snapshot.state) || this.isPausingState(event.snapshot.state))) {
      return true;
    }
    if (this.shouldSuppressStaleControlEcho(currentTask, event.snapshot.state)) {
      return true;
    }
    const nextRequest = this.mergeRequestContext(currentTask.request, event);
    const resolvedEventFileName = this.fileNameService.resolveFileName({
      suggestedFileName: event.snapshot.suggestedFileName.length > 0
        ? event.snapshot.suggestedFileName
        : currentTask.resolvedFileName ?? currentTask.suggestedFileName,
      url: event.snapshot.url.length > 0 ? event.snapshot.url : currentTask.request.url,
      mimeType: event.snapshot.mimeType ?? nextRequest.mimeType,
      contentDisposition: event.snapshot.contentDisposition ?? nextRequest.contentDisposition
    });
    let eventName = this.resolveEngineEvent(currentTask.status, event);
    const finished = eventName === 'finish';
    const mismatch = finished && this.hasDownloadSizeMismatch(currentTask, event.snapshot);
    if (mismatch) {
      eventName = 'fail';
    }
    const nextRuntime: Partial<DownloadV2RuntimeSnapshot> = {
      platformTaskId: event.snapshot.platformTaskId ?? currentTask.runtime.platformTaskId,
      platformTaskToken: event.snapshot.platformTaskToken ?? currentTask.runtime.platformTaskToken,
      resumeCapability: mismatch ? 'retry_only' : this.resolveResumeCapability(event.snapshot.state)
    };
    const nextProgress: Partial<DownloadV2ProgressSnapshot> = {
      totalBytes: event.snapshot.downloadDriver === 'libcurl' ? Math.max(0, event.snapshot.totalBytes)
        : event.snapshot.totalBytes > 0 ? event.snapshot.totalBytes : currentTask.progress.totalBytes,
      receivedBytes: finished || event.snapshot.downloadDriver === 'libcurl' ? Math.max(0, event.snapshot.receivedBytes)
        : Math.max(currentTask.progress.receivedBytes, event.snapshot.receivedBytes),
      speedBytesPerSecond: event.snapshot.currentSpeed,
      progressFraction: event.snapshot.progressFraction ?? -1,
      estimatedTotalBytes: event.snapshot.estimatedTotalBytes ?? 0
    };
    const nextFailure = mismatch ? this.incompleteDownloadFailure() :
      this.buildFailureFromPlatformEvent(event, currentTask.failure);
    const isPausing = this.isPausingState(event.snapshot.state);
    hilog.info(
      DOWNLOAD_V2_SERVICE_DOMAIN,
      DOWNLOAD_V2_SERVICE_TAG,
      'platform sync guid=%{public}s currentStatus=%{public}s platformState=%{public}s eventType=%{public}s mappedEvent=%{public}s received=%{public}d total=%{public}d speed=%{public}d resume=%{public}s taskId=%{public}s',
      currentTask.guid,
      currentTask.status,
      event.snapshot.state,
      event.type,
      eventName ?? (isPausing ? 'noop_pausing' : 'none'),
      event.snapshot.receivedBytes,
      event.snapshot.totalBytes,
      event.snapshot.currentSpeed,
      nextRuntime.resumeCapability ?? currentTask.runtime.resumeCapability,
      nextRuntime.platformTaskId ?? currentTask.runtime.platformTaskId ?? ''
    );
    if (eventName === undefined) {
      return isPausing;
    }
    const nextPersistence = this.mergePersistenceSnapshot(currentTask, event.snapshot, nextProgress);
    if (eventName === 'finish') {
      if (nextPersistence.directFolderUri !== undefined) {
        new DownloadDirectTargetService().adoptWebCacheFallback(nextPersistence, event.snapshot.completedPath);
      }
      nextPersistence.exportState = (nextPersistence.finalFileUri?.trim().length ?? 0) > 0 ? 'saved' : 'saving';
    }
    if (eventName === 'start' || eventName === 'resume') {
      nextPersistence.restartReason = undefined;
      nextPersistence.needsFullRestart = false;
    }
    const patch: MutableDownloadV2TaskEntityPatch = {
      request: nextRequest,
      resolvedFileName: resolvedEventFileName,
      progress: nextProgress,
      persistence: nextPersistence,
      runtime: nextRuntime,
      failure: nextFailure
    };
    const previousStatus = currentTask.status;
    if (currentTask.status === 'queued' && (eventName === 'finish' || eventName === 'pause')) {
      // ArkWeb can finish a resumed temporary file before an intermediate progress callback.
      this.engine.dispatch(currentTask.guid, 'start');
    }
    const updated = this.engine.dispatch(currentTask.guid, eventName, patch);
    if (updated === undefined) {
      return false;
    }
    hilog.info(
      DOWNLOAD_V2_SERVICE_DOMAIN,
      DOWNLOAD_V2_SERVICE_TAG,
      'platform sync applied guid=%{public}s nextStatus=%{public}s received=%{public}d total=%{public}d speed=%{public}d resume=%{public}s',
      updated.guid,
      updated.status,
      updated.progress.receivedBytes,
      updated.progress.totalBytes,
      updated.progress.speedBytesPerSecond,
      updated.runtime.resumeCapability
    );
    this.clearExpectedStatusIfReached(updated);
    void this.flushSideEffectsForPlatformEvent(updated, event, silent, previousStatus);
    return true;
  }

  private hasDownloadSizeMismatch(task: DownloadV2TaskEntity, snapshot: PlatformDownloadSnapshot): boolean {
    // A compatibility retry must produce the original attachment, even on HTTP 200.
    const original = task.persistence.expectedTotalBytes ?? 0;
    const received = snapshot.receivedBytes;
    if (original > 0 && received !== original) {
      return true;
    }
    // ArkWeb may revise the total to the short result in its final callback.
    // Native restarts and HLS can legitimately change their previous totals.
    const arkWeb = (snapshot.downloadDriver ?? task.persistence.downloadDriver) === 'arkweb';
    const previous = arkWeb ? task.progress.totalBytes : 0;
    const total = snapshot.totalBytes;
    return (previous > 0 && total > 0 && previous !== total) ||
      (received > 0 && ((total > 0 && received !== total) || (previous > 0 && received !== previous)));
  }

  private incompleteDownloadFailure(): DownloadV2Failure {
    return {
      code: 'file_system',
      sourceCode: 18,
      message: resolveAppResourceText($r('app.string.download_response_size_mismatch')),
      retriable: true
    };
  }

  private mergePersistenceSnapshot(
    currentTask: DownloadV2TaskEntity,
    snapshot: PlatformDownloadSnapshot,
    progress?: Partial<DownloadV2ProgressSnapshot>
  ): DownloadV2PersistenceSnapshot {
    const receivedBytes = progress?.receivedBytes ?? currentTask.progress.receivedBytes;
    return {
      tempFilePath: currentTask.persistence.tempFilePath,
      requestedFolderUri: currentTask.persistence.requestedFolderUri,
      directFolderUri: currentTask.persistence.directFolderUri,
      finalFileUri: currentTask.persistence.finalFileUri,
      finalDisplayPath: currentTask.persistence.finalDisplayPath,
      partialFilePath: currentTask.persistence.partialFilePath ?? currentTask.persistence.tempFilePath,
      finalFilePath: currentTask.persistence.finalFilePath,
      writtenBytes: receivedBytes,
      expectedTotalBytes: currentTask.persistence.expectedTotalBytes,
      etag: currentTask.persistence.etag,
      lastModified: currentTask.persistence.lastModified,
      acceptRanges: currentTask.persistence.acceptRanges,
      contentRange: currentTask.persistence.contentRange,
      validatorCapturedAt: currentTask.persistence.validatorCapturedAt,
      downloadDriver: snapshot.downloadDriver ?? currentTask.persistence.downloadDriver ?? 'libcurl',
      resumeMode: currentTask.persistence.resumeMode === 'queued_live_resume' &&
        (this.isRunningState(snapshot.state) || this.isCompletedState(snapshot.state))
        ? 'platform_live_resume' : currentTask.persistence.resumeMode ?? 'platform_live_resume',
      needsFullRestart: currentTask.persistence.needsFullRestart,
      restartReason: currentTask.persistence.restartReason,
      segmentPlan: currentTask.persistence.segmentPlan
    };
  }

  private async startPlatformSnapshotRequest(
    guid: string,
    targetPath: string,
    snapshot: PlatformDownloadSnapshot
  ): Promise<PlatformDownloadSnapshot | undefined> {
    hilog.info(
      DOWNLOAD_V2_SERVICE_DOMAIN,
      DOWNLOAD_V2_SERVICE_TAG,
      'start snapshot request guid=%{public}s path=%{public}s existingState=%{public}s taskId=%{public}s',
      guid,
      targetPath,
      snapshot.state,
      snapshot.platformTaskId ?? ''
    );
    const started = await this.platformAdapter.startDownload(guid, targetPath);
    hilog.info(
      DOWNLOAD_V2_SERVICE_DOMAIN,
      DOWNLOAD_V2_SERVICE_TAG,
      'start snapshot platform result guid=%{public}s started=%{public}s',
      guid,
      started ? 'true' : 'false'
    );
    if (!started) {
      return undefined;
    }
    const activeSnapshot = this.platformAdapter.getActiveDownloadSnapshot(guid);
    hilog.info(
      DOWNLOAD_V2_SERVICE_DOMAIN,
      DOWNLOAD_V2_SERVICE_TAG,
      'start snapshot active lookup guid=%{public}s found=%{public}s',
      guid,
      activeSnapshot !== undefined ? 'true' : 'false'
    );
    return activeSnapshot ?? {
      guid: snapshot.guid,
      url: snapshot.url,
      originalUrl: snapshot.originalUrl,
      suggestedFileName: snapshot.suggestedFileName,
      totalBytes: snapshot.totalBytes,
      progressFraction: snapshot.progressFraction,
      estimatedTotalBytes: snapshot.estimatedTotalBytes,
      receivedBytes: snapshot.receivedBytes,
      currentSpeed: snapshot.currentSpeed,
      state: 'PENDING',
      lastErrorCode: snapshot.lastErrorCode,
      mimeType: snapshot.mimeType,
      method: snapshot.method,
      userAgent: snapshot.userAgent,
      referer: snapshot.referer,
      contentDisposition: snapshot.contentDisposition,
      headers: snapshot.headers,
      platformTaskId: snapshot.platformTaskId,
      platformTaskToken: snapshot.platformTaskToken,
      downloadDriver: snapshot.downloadDriver,
      privacyMode: snapshot.privacyMode
    };
  }

  private startDirectRequest(
    request: DownloadV2CapturedRequest,
    targetPath: string,
    task?: DownloadV2TaskEntity
  ): Promise<PlatformDownloadSnapshot | undefined> {
    hilog.info(
      DOWNLOAD_V2_SERVICE_DOMAIN,
      DOWNLOAD_V2_SERVICE_TAG,
      'start direct request guid=%{public}s path=%{public}s method=%{public}s url=%{public}s',
      request.guid,
      targetPath,
      request.method,
      request.url
    );
    return this.platformAdapter.startDirectDownload({
      guid: request.guid,
      url: request.url,
      originalUrl: request.originalUrl,
      suggestedFileName: request.suggestedFileName,
      totalBytes: request.totalBytes,
      receivedBytes: 0,
      currentSpeed: 0,
      state: 'PENDING',
      lastErrorCode: 0,
      mimeType: request.mimeType,
      method: request.method,
      userAgent: request.userAgent,
      referer: request.referer,
      contentDisposition: request.contentDisposition,
      headers: request.headers,
      hlsSegmentConcurrency: this.resolveHlsSegmentConcurrency(request.boundary),
      platformTaskId: task?.runtime.platformTaskId ?? request.platformSnapshot?.platformTaskId,
      platformTaskToken: task?.runtime.platformTaskToken ?? request.platformSnapshot?.platformTaskToken,
      downloadDriver: task?.persistence.downloadDriver ?? this.resolveInitialDownloadDriver(request),
      privacyMode: request.boundary.privacyMode
    }, targetPath).then((snapshot?: PlatformDownloadSnapshot) => {
      hilog.info(
        DOWNLOAD_V2_SERVICE_DOMAIN,
        DOWNLOAD_V2_SERVICE_TAG,
        'start direct result guid=%{public}s state=%{public}s taskId=%{public}s received=%{public}d total=%{public}d',
        request.guid,
        snapshot?.state ?? 'none',
        snapshot?.platformTaskId ?? '',
        snapshot?.receivedBytes ?? -1,
        snapshot?.totalBytes ?? -1
      );
      return snapshot;
    });
  }

  private async flushSideEffectsForPlatformEvent(
    task: DownloadV2TaskEntity,
    event: PlatformDownloadEvent,
    silent: boolean = false,
    previousStatus?: DownloadV2Status
  ): Promise<void> {
    if (this.shouldRecoverArkWebNetworkFailure(task)) {
      await this.recoverArkWebNetworkFailure(task);
      return;
    }
    const shouldFinalizeCompletion = task.status === 'completed' && previousStatus !== 'completed' &&
      (event.type === 'finished' || this.isCompletedState(event.snapshot.state));
    if (shouldFinalizeCompletion) {
      await this.finalizeCompletedTask(task.guid, silent);
    }
    if (!silent && task.status === 'failed') {
      this.callbacks.onError?.(task.failure.message.length > 0
        ? task.failure.message
        : resolveAppResourceText($r('app.string.download_failed_file', task.suggestedFileName)));
    }
    await this.repository.flushPersistence();
    if (task.status === 'completed' || task.status === 'failed' || task.status === 'canceled') {
      void this.scheduleNextQueuedDownloads('platform_terminal');
    }
  }

  private shouldRecoverArkWebNetworkFailure(task: DownloadV2TaskEntity): boolean {
    const url = task.request.url.trim().toLowerCase();
    return task.status === 'failed' && task.persistence.downloadDriver === 'arkweb' &&
      task.failure.sourceCode === 20 && task.request.method.trim().toUpperCase() === 'GET' &&
      (url.startsWith('https://') || url.startsWith('http://')) &&
      task.progress.receivedBytes > 0 && task.progress.receivedBytes < task.progress.totalBytes &&
      (task.persistence.tempFilePath?.trim().length ?? 0) > 0;
  }

  private async recoverArkWebNetworkFailure(task: DownloadV2TaskEntity): Promise<void> {
    const current = this.engine.findTask(task.guid);
    if (current === undefined || !this.shouldRecoverArkWebNetworkFailure(current)) {
      return;
    }
    const previousPath = current.persistence.tempFilePath ?? '';
    // ArkWeb may have parallel, sparse received slices. Its byte count is not a safe
    // contiguous resume offset, so start a separate file and let libcurl own validators.
    let targetPath = `${previousPath}.http1`;
    if (current.persistence.directFolderUri !== undefined) {
      const temporary = await this.fileResolutionService.resolveTemporaryTarget(current.suggestedFileName);
      if (temporary === undefined || this.engine.findTask(task.guid)?.status !== 'failed') {
        return;
      }
      if (!await this.cleanupLocalTempFile(previousPath, current.guid, current.suggestedFileName, 'retry',
        current.persistence.directFolderUri) || this.engine.findTask(task.guid)?.status !== 'failed') {
        return;
      }
      targetPath = temporary.targetPath;
    }
    const queued = this.engine.dispatch(current.guid, 'retry', {
      progress: { receivedBytes: 0, speedBytesPerSecond: 0 },
      persistence: {
        tempFilePath: targetPath,
        requestedFolderUri: current.persistence.requestedFolderUri,
        partialFilePath: targetPath,
        writtenBytes: 0,
        expectedTotalBytes: current.progress.totalBytes,
        downloadDriver: 'libcurl',
        resumeMode: 'none',
        needsFullRestart: true,
        restartReason: 'arkweb_network_fallback'
      },
      runtime: { platformTaskId: '', platformTaskToken: '', resumeCapability: 'retry_only' },
      failure: buildDownloadV2EmptyFailure()
    });
    if (queued === undefined) {
      return;
    }
    hilog.info(DOWNLOAD_V2_SERVICE_DOMAIN, DOWNLOAD_V2_SERVICE_TAG,
      'recover interrupted GET guid=%{public}s sourceCode=20 received=%{public}d total=%{public}d driver=libcurl',
      current.guid, current.progress.receivedBytes, current.progress.totalBytes);
    // The owner change above makes this a single attempt and suppresses stale ArkWeb
    // callbacks, including ones emitted synchronously by cancel during the handoff.
    if (current.persistence.directFolderUri === undefined) {
      await this.cleanupLocalTempFile(previousPath, current.guid, current.suggestedFileName, 'retry');
    }
    await this.cleanupLocalTempFile(targetPath, current.guid, current.suggestedFileName, 'retry');
    await this.repository.flushPersistence();
    await this.startPreparedTaskFromRequest(this.buildCapturedRequestFromTask(queued), queued, 'arkweb_network_fallback');
    await this.repository.flushPersistence();
  }

  // One owner for automatic saves, restart recovery and the retry button. Install
  // the promise before any observer or asynchronous file operation can re-enter.
  private finalizeCompletedTask(guid: string, silent: boolean, manual: boolean = false): Promise<boolean> {
    const pending = this.exportsInFlight.get(guid);
    if (pending !== undefined) {
      return pending;
    }
    const job = Promise.resolve().then(() => this.saveCompletedTask(guid, silent, manual))
      .catch(async (error: Error): Promise<boolean> => {
        hilog.warn(DOWNLOAD_V2_SERVICE_DOMAIN, DOWNLOAD_V2_SERVICE_TAG,
          'download save failed guid=%{public}s reason=%{public}s', guid, error.message);
        const task = this.engine.findTask(guid);
        if (task?.status === 'completed' && task.persistence.exportState === 'saving') {
          const files = task.persistence;
          files.exportState = 'failed';
          // A known failed copy (including fsync failure) must not be certified
          // by its length on a retry. A direct move may already own the new name.
          if (files.directFolderUri === undefined) {
            this.clearExportTarget(files);
          }
          this.engine.synchronizeTask(guid, { persistence: files });
          if (!silent) {
            this.callbacks.onError?.(resolveAppResourceText(
              $r('app.string.download_export_retry_message', task.suggestedFileName)));
          }
          try {
            await this.repository.flushPersistence();
          } catch (_error) {
            hilog.warn(DOWNLOAD_V2_SERVICE_DOMAIN, DOWNLOAD_V2_SERVICE_TAG, 'save status flush failed');
          }
        }
        return false;
      }).finally((): void => {
        this.exportsInFlight.delete(guid);
      });
    this.exportsInFlight.set(guid, job);
    return job;
  }

  private clearExportTarget(files: DownloadV2PersistenceSnapshot): void {
    files.exportTargetUri = undefined;
    files.exportTargetBytes = undefined;
    files.exportTargetDisplayPath = undefined;
  }

  private buildSaveBoundary(task: DownloadV2TaskEntity): DownloadTaskBoundary {
    return {
      windowId: task.windowId,
      profileId: task.profileId,
      privacyMode: task.privacyMode,
      dataScope: task.dataScope,
      sourcePageUrl: task.request.sourcePageUrl
    };
  }

  private expectedDownloadBytes(task: DownloadV2TaskEntity): number {
    // Never use estimatedTotalBytes (HLS) or a progress percentage as evidence.
    const original = task.persistence.expectedTotalBytes ?? 0;
    if (original > 0) return original;
    return task.progress.totalBytes > 0 ? task.progress.totalBytes : Math.max(0, task.progress.receivedBytes);
  }

  private async saveCompletedTask(guid: string, silent: boolean, manual: boolean): Promise<boolean> {
    const task = this.engine.findTask(guid);
    if (task === undefined || task.status !== 'completed') {
      return false;
    }
    const files = task.persistence;
    if ((files.finalFileUri?.trim().length ?? 0) > 0) {
      return true;
    }
    const name = task.suggestedFileName;
    const boundary = this.buildSaveBoundary(task);
    const policy = this.downloadTargetResolutionService.resolveCompletionTargetPolicy(boundary, name);
    const keepLocal = !policy.shouldPromptForExport || files.exportState === 'local_only';
    if (files.exportState !== 'saving') {
      files.exportState = 'saving';
      this.engine.synchronizeTask(guid, { persistence: files });
    }
    await this.repository.flushPersistence();
    if (this.engine.findTask(guid)?.persistence.exportState !== 'saving') {
      return false;
    }
    const source = files.tempFilePath?.trim() ?? '';
    if (source.length === 0) {
      throw new Error('missing_download_source');
    }
    let expectedBytes = this.expectedDownloadBytes(task);
    const direct = files.directFolderUri;
    const targetUri = files.exportTargetUri ?? '';
    const folder = direct ?? targetUri.slice(0, Math.max(0, targetUri.lastIndexOf('/')));
    if (!keepLocal && folder && (manual || silent || targetUri.length > 0)) {
      await new DownloadDirectTargetService().restoreAccess(this.fileResolutionService, folder);
    }
    // A committed direct move can leave no source path after a restart.
    let result = keepLocal ? undefined : await this.recoverWrittenTarget(files, source, expectedBytes);
    if (result === undefined) {
      const actual = await this.fileResolutionService.getFileSize(source);
      if (this.engine.findTask(guid)?.persistence.exportState !== 'saving') {
        return false;
      }
      if (actual < 0 && !keepLocal) {
        throw new Error('unreadable_download_source');
      }
      if (actual <= 0 || (expectedBytes > 0 && actual !== expectedBytes)) {
        // Retrying export cannot repair a truncated source. Offer download retry instead.
        files.exportState = undefined;
        this.clearExportTarget(files);
        const failure = this.incompleteDownloadFailure();
        this.engine.synchronizeTask(guid, {
          status: 'failed', persistence: files, failure: failure, runtime: { resumeCapability: 'retry_only' },
          progress: { speedBytesPerSecond: 0 }, timing: { failedAt: Date.now() }, clearTimingFields: ['completedAt']
        });
        if (!silent) this.callbacks.onError?.(failure.message);
        await this.repository.flushPersistence();
        return false;
      }
      // Pin the verified size even if the platform supplied neither counter.
      expectedBytes = actual;
    }
    if (keepLocal) {
      files.exportState = 'local_only';
      files.finalDisplayPath = policy.tempDisplayPath;
      this.engine.synchronizeTask(guid, { persistence: files });
      await this.repository.flushPersistence();
      if (this.engine.findTask(guid) === undefined) {
        return false;
      }
      this.recordDownloadActivityOnce(guid);
      if (!silent && !manual) {
        this.callbacks.onInfo?.(policy.completionMessage);
      }
      return false;
    }
    const checkpoint: DownloadExportTargetHandler = async (
      uri: string, display: string, size?: number
    ): Promise<void> => {
      if (size !== undefined && size !== expectedBytes) {
        throw new Error('incomplete_download_source');
      }
      if (this.engine.findTask(guid)?.persistence.exportState !== 'saving') {
        throw new Error('download_no_longer_active');
      }
      files.exportTargetUri = uri;
      files.exportTargetDisplayPath = display;
      files.exportTargetBytes = size;
      this.engine.synchronizeTask(guid, { persistence: files });
      await this.repository.flushPersistence();
      if (this.engine.findTask(guid)?.persistence.exportState !== 'saving') {
        throw new Error('download_no_longer_active');
      }
    };
    if (result === undefined) {
      if (direct !== undefined) {
        result = await new DownloadDirectTargetService().publish(this.fileResolutionService, source, direct,
          name, expectedBytes, checkpoint);
      } else {
        result = await this.persistFinishedDownload(source, name, boundary, checkpoint, files.requestedFolderUri);
      }
    }
    if (result === undefined || !result.isExported || (result.finalFileUri?.trim().length ?? 0) === 0) {
      throw new Error('download_export_unconfirmed');
    }
    if (this.engine.findTask(guid)?.persistence.exportState !== 'saving') {
      return false;
    }
    files.exportState = 'saved';
    files.finalFileUri = result.finalFileUri;
    files.finalDisplayPath = result.finalDisplayPath;
    files.requestedFolderUri = undefined;
    this.clearExportTarget(files);
    if (direct !== undefined) {
      files.tempFilePath = undefined;
      files.partialFilePath = undefined;
      files.directFolderUri = undefined;
    }
    const now = Date.now();
    this.engine.synchronizeTask(guid, { persistence: files, timing: { completedAt: now, updatedAt: now } });
    // Keep the only local copy until the verified public URI is durable.
    await this.repository.flushPersistence();
    this.directoryService.finishTaskFolder(guid);
    if (this.engine.findTask(guid) === undefined) {
      return false;
    }
    this.recordDownloadActivityOnce(guid);
    if (direct === undefined && await this.cleanupLocalTempFile(source, guid, name,
      manual ? 'manual_export' : 'completed_export')) {
      files.tempFilePath = undefined;
      files.partialFilePath = undefined;
      this.engine.synchronizeTask(guid, { persistence: files });
      await this.repository.flushPersistence();
    }
    if (!silent && this.engine.findTask(guid) !== undefined) {
      this.callbacks.onInfo?.(this.buildSavedLocationMessage(manual ? 'saved' : 'completed', name, result));
    }
    return true;
  }

  private async recoverWrittenTarget(files: DownloadV2PersistenceSnapshot,
    source: string, expectedBytes: number): Promise<DownloadPersistResult | undefined> {
    const uri = files.exportTargetUri;
    const size = files.exportTargetBytes ?? 0;
    const display = files.exportTargetDisplayPath;
    if (!uri || !display || size <= 0 || (expectedBytes > 0 && size !== expectedBytes) ||
      this.fileResolutionService.isCompleteExport === undefined) {
      return undefined;
    }
    // A same-name file may have appeared between the checkpoint and a move.
    // If the part still exists, claim a fresh name instead of adopting that file.
    if (files.directFolderUri !== undefined &&
      !await new DownloadDirectTargetService().wasMoved(source, files.directFolderUri, uri)) {
      return undefined;
    }
    if (!await this.fileResolutionService.isCompleteExport(uri, size)) {
      return undefined;
    }
    return {
      status: 'exported', isExported: true, finalFileUri: uri, finalDisplayPath: display,
      destinationLabel: display.slice(0, Math.max(0, display.lastIndexOf('/')))
    };
  }

  private async persistFinishedDownload(
    localPath: string,
    suggestedFileName: string,
    boundary: DownloadTaskBoundary,
    onTarget?: DownloadExportTargetHandler,
    requestedFolderUri?: string
  ): Promise<DownloadPersistResult | undefined> {
    const savePolicy = this.downloadPolicyService.resolveSavePolicy(boundary);
    let customDirectoryBypassed = false;
    if (!savePolicy.isPrivateSession) {
      // Legacy tasks have no location snapshot. A captured empty value means
      // the user chose the system directory, even if settings have since changed.
      let customDirectory: DownloadCustomDirectory | undefined = undefined;
      if (requestedFolderUri === undefined) {
        customDirectory = resolveCustomDownloadDirectory(savePolicy.settings);
      } else if (requestedFolderUri.length > 0) {
        customDirectory = { uri: requestedFolderUri, label: buildDownloadDirectoryLocationLabel(requestedFolderUri) };
      }
      if (customDirectory !== undefined) {
        const persisted = await this.fileResolutionService.persistToDirectory(
          localPath,
          suggestedFileName,
          customDirectory.uri,
          customDirectory.label,
          onTarget
        );
        if (persisted !== undefined && (persisted.isExported || persisted.stopFallback === true)) {
          return persisted;
        }
        customDirectoryBypassed = true;
      }
    }
    const fallbackPersisted = await this.fileResolutionService.persistToSystemDownloads(localPath, suggestedFileName, onTarget);
    if (customDirectoryBypassed && fallbackPersisted !== undefined && fallbackPersisted.isExported) {
      fallbackPersisted.customDirectoryBypassed = true;
    }
    return fallbackPersisted;
  }

  private buildSavedLocationMessage(
    kind: 'saved' | 'completed',
    fileName: string,
    persisted: DownloadPersistResult | undefined
  ): string {
    const location = persisted?.destinationLabel !== undefined && persisted.destinationLabel.length > 0
      ? persisted.destinationLabel
      : resolveAppResourceText($r('app.string.download_system_downloads'));
    if (kind === 'completed' && persisted?.customDirectoryBypassed === true) {
      return resolveAppResourceText(
        $r('app.string.download_completed_custom_folder_unavailable', location, fileName)
      );
    }
    return resolveAppResourceText(kind === 'saved'
      ? $r('app.string.download_saved_to_location', location, fileName)
      : $r('app.string.download_completed_saved_to', location, fileName));
  }

  private async markTaskResumeUnavailable(task: DownloadV2TaskEntity): Promise<void> {
    const fallbackToRetry = !this.platformAdapter.hasActiveDownload(task.guid);
    if (!fallbackToRetry) {
      return;
    }
    hilog.info(
      DOWNLOAD_V2_SERVICE_DOMAIN,
      DOWNLOAD_V2_SERVICE_TAG,
      'resume degraded to retry guid=%{public}s status=%{public}s platformTaskId=%{public}s',
      task.guid,
      task.status,
      task.runtime.platformTaskId ?? ''
    );
    this.expectedStatusByGuid[task.guid] = undefined;
    this.expectedStatusDeadlineByGuid[task.guid] = undefined;
    this.engine.synchronizeTask(task.guid, {
      status: 'failed',
      progress: {
        speedBytesPerSecond: 0
      },
      runtime: {
        platformTaskId: task.runtime.platformTaskId,
        platformTaskToken: task.runtime.platformTaskToken,
        resumeCapability: 'retry_only'
      },
      failure: this.buildTaskLostFailure(task),
      timing: {
        updatedAt: Date.now(),
        failedAt: Date.now()
      }
    });
    await this.repository.flushPersistence();
  }

  private resolveTaskHlsSegmentConcurrency(task: DownloadV2TaskEntity): number {
    return this.resolveHlsSegmentConcurrency({
      windowId: task.windowId ?? '',
      profileId: task.profileId,
      privacyMode: task.privacyMode,
      dataScope: task.dataScope,
      sourcePageUrl: task.request.sourcePageUrl
    });
  }

  private resolveHlsSegmentConcurrency(boundary: DownloadV2CaptureBoundary): number {
    const taskBoundary: DownloadTaskBoundary = {
      windowId: boundary.windowId ?? '',
      profileId: boundary.profileId,
      privacyMode: boundary.privacyMode,
      dataScope: boundary.dataScope,
      sourcePageUrl: boundary.sourcePageUrl
    };
    const settings = this.downloadPolicyService.resolveSavePolicy(taskBoundary).settings;
    return Number(settings.hlsSegmentConcurrency);
  }

  private canCancelTaskLocally(task: DownloadV2TaskEntity): boolean {
    return !this.platformAdapter.hasActiveDownload(task.guid);
  }

  private canRemoveTaskLocally(task: DownloadV2TaskEntity): boolean {
    return !this.platformAdapter.hasActiveDownload(task.guid);
  }

  private async cancelTaskLocally(task: DownloadV2TaskEntity): Promise<boolean> {
    hilog.info(
      DOWNLOAD_V2_SERVICE_DOMAIN,
      DOWNLOAD_V2_SERVICE_TAG,
      'cancel local fallback guid=%{public}s status=%{public}s platformTaskId=%{public}s',
      task.guid,
      task.status,
      task.runtime.platformTaskId ?? ''
    );
    const updatedTask = this.engine.dispatch(task.guid, 'cancel', {
      progress: {
        speedBytesPerSecond: 0
      },
      failure: {
        code: 'canceled',
        sourceCode: task.failure.sourceCode,
        message: resolveAppResourceText($r('app.string.download_canceled_message')),
        retriable: false
      },
      runtime: {
        platformTaskId: '',
        platformTaskToken: undefined,
        resumeCapability: 'none'
      }
    });
    if (updatedTask === undefined) {
      return false;
    }
    await this.cleanupLocalTempFile(task.persistence.tempFilePath, task.guid, task.suggestedFileName, 'cancel',
      task.persistence.directFolderUri);
    await this.repository.flushPersistence();
    void this.scheduleNextQueuedDownloads('cancel_local');
    return true;
  }

  private async cleanupLocalTempFile(
    path: string | undefined,
    guid: string,
    suggestedFileName: string,
    reason: 'cancel' | 'retry' | 'remove' | 'completed_export' | 'manual_export',
    directFolderUri?: string
  ): Promise<boolean> {
    const localPath = path?.trim() ?? '';
    if (localPath.length <= 0) {
      return true;
    }
    try {
      const deleteResult = directFolderUri === undefined ? await this.fileResolutionService.deleteLocalPath(localPath) :
        await new DownloadDirectTargetService().removePart(this.fileResolutionService, directFolderUri, localPath);
      hilog.info(
        DOWNLOAD_V2_SERVICE_DOMAIN,
        DOWNLOAD_V2_SERVICE_TAG,
        'cleanup temp file guid=%{public}s reason=%{public}s result=%{public}s path=%{public}s',
        guid,
        reason,
        deleteResult,
        localPath
      );
      return true;
    } catch (error) {
      hilog.warn(
        DOWNLOAD_V2_SERVICE_DOMAIN,
        DOWNLOAD_V2_SERVICE_TAG,
        'cleanup temp file failed guid=%{public}s reason=%{public}s path=%{public}s error=%{public}s',
        guid,
        reason,
        localPath,
        JSON.stringify(error)
      );
      if (reason !== 'retry' && reason !== 'completed_export' && reason !== 'manual_export') {
        this.callbacks.onError?.(resolveAppResourceText($r('app.string.download_cleanup_failed', suggestedFileName)));
      }
      return false;
    }
  }

  private shouldReconnectPersistedTask(task: DownloadV2TaskEntity): boolean {
    if (!isDownloadV2ActiveStatus(task.status)) {
      return false;
    }
    return task.persistence.downloadDriver === 'arkweb' ||
      (task.runtime.platformTaskId?.trim().length ?? 0) > 0;
  }

  private markTaskRestoreUnavailable(guid: string): void {
    const currentTask = this.engine.findTask(guid);
    if (currentTask === undefined) {
      return;
    }
    hilog.info(
      DOWNLOAD_V2_SERVICE_DOMAIN,
      DOWNLOAD_V2_SERVICE_TAG,
      'restore degraded to failed guid=%{public}s',
      guid
    );
    this.engine.synchronizeTask(guid, {
      status: 'failed',
      progress: {
        speedBytesPerSecond: 0
      },
      runtime: {
        platformTaskId: currentTask.runtime.platformTaskId,
        platformTaskToken: currentTask.runtime.platformTaskToken,
        resumeCapability: 'retry_only'
      },
      failure: this.buildTaskLostFailure(currentTask),
      timing: {
        updatedAt: Date.now(),
        failedAt: Date.now()
      }
    });
  }

  private recordDownloadActivityOnce(guid: string): void {
    if (this.completedActivityGuids[guid] === true) {
      return;
    }
    this.completedActivityGuids[guid] = true;
    this.activityTracker?.recordDownloadComplete(Date.now());
  }

  private buildArkWebContextUnavailableFailure(task: DownloadV2TaskEntity): DownloadV2Failure {
    return {
      code: 'context_lost',
      sourceCode: task.failure.sourceCode,
      message: resolveAppResourceText($r('app.string.download_browser_context_unavailable')),
      retriable: false
    };
  }

  private buildTaskLostFailure(task: DownloadV2TaskEntity): DownloadV2Failure {
    if (task.persistence.downloadDriver === 'arkweb') {
      return this.buildArkWebContextUnavailableFailure(task);
    }
    const partialBytes = Math.max(task.progress.receivedBytes, task.persistence.writtenBytes ?? 0);
    return {
      code: 'context_lost',
      sourceCode: task.failure.sourceCode,
      message: partialBytes > 0
        ? resolveAppResourceText($r('app.string.download_paused_progress_kept'))
        : resolveAppResourceText($r('app.string.download_connection_lost')),
      retriable: true
    };
  }

  private resolveEngineEvent(
    currentStatus: DownloadV2Status,
    event: PlatformDownloadEvent
  ): 'queue' | 'start' | 'pause' | 'resume' | 'finish' | 'fail' | 'cancel' | undefined {
    if (event.type === 'finished') {
      return 'finish';
    }
    if (event.type === 'canceled') {
      return 'cancel';
    }
    if (event.type === 'failed') {
      if (this.isCanceledState(event.snapshot.state)) {
        return 'cancel';
      }
      return 'fail';
    }
    if (this.isCompletedState(event.snapshot.state)) {
      return 'finish';
    }
    if (this.isCanceledState(event.snapshot.state)) {
      return 'cancel';
    }
    if (this.isFailureState(event.snapshot.state)) {
      return 'fail';
    }
    if (this.isPausedState(event.snapshot.state)) {
      return 'pause';
    }
    if (this.isRunningState(event.snapshot.state)) {
      return currentStatus === 'paused' ? 'resume' : 'start';
    }
    if (this.isPendingState(event.snapshot.state)) {
      return 'queue';
    }
    return undefined;
  }

  private rememberExpectedStatus(guid: string, status: DownloadV2Status): void {
    this.expectedStatusByGuid[guid] = status;
    this.expectedStatusDeadlineByGuid[guid] = Date.now() + DownloadV2Service.CONTROL_SYNC_GRACE_MS;
  }

  private clearExpectedStatusIfReached(task: DownloadV2TaskEntity): void {
    const expectedStatus = this.expectedStatusByGuid[task.guid];
    if (expectedStatus === undefined) {
      return;
    }
    if (task.status === expectedStatus) {
      hilog.info(
        DOWNLOAD_V2_SERVICE_DOMAIN,
        DOWNLOAD_V2_SERVICE_TAG,
        'expected status reached guid=%{public}s status=%{public}s',
        task.guid,
        task.status
      );
      this.expectedStatusByGuid[task.guid] = undefined;
      this.expectedStatusDeadlineByGuid[task.guid] = undefined;
    }
  }

  private shouldSuppressStaleControlEcho(task: DownloadV2TaskEntity, platformState: string): boolean {
    const expectedStatus = this.expectedStatusByGuid[task.guid];
    if (expectedStatus === undefined) {
      return false;
    }
    const deadline = this.expectedStatusDeadlineByGuid[task.guid] ?? 0;
    if (Date.now() > deadline) {
      hilog.info(
        DOWNLOAD_V2_SERVICE_DOMAIN,
        DOWNLOAD_V2_SERVICE_TAG,
        'expected status expired guid=%{public}s expected=%{public}s platformState=%{public}s',
        task.guid,
        expectedStatus,
        platformState
      );
      this.expectedStatusByGuid[task.guid] = undefined;
      this.expectedStatusDeadlineByGuid[task.guid] = undefined;
      return false;
    }
    if (expectedStatus === 'running' && (this.isPausedState(platformState) || this.isPendingState(platformState))) {
      hilog.info(
        DOWNLOAD_V2_SERVICE_DOMAIN,
        DOWNLOAD_V2_SERVICE_TAG,
        'suppress stale echo guid=%{public}s expected=%{public}s current=%{public}s platformState=%{public}s',
        task.guid,
        expectedStatus,
        task.status,
        platformState
      );
      return true;
    }
    if (expectedStatus === 'paused' && (this.isRunningState(platformState) || this.isPendingState(platformState))) {
      hilog.info(
        DOWNLOAD_V2_SERVICE_DOMAIN,
        DOWNLOAD_V2_SERVICE_TAG,
        'suppress stale echo guid=%{public}s expected=%{public}s current=%{public}s platformState=%{public}s',
        task.guid,
        expectedStatus,
        task.status,
        platformState
      );
      return true;
    }
    return false;
  }

  private mergeRequestContext(
    current: DownloadV2RequestContext,
    event: PlatformDownloadEvent
  ): DownloadV2RequestContext {
    return {
      url: event.snapshot.url.length > 0 ? event.snapshot.url : current.url,
      originalUrl: event.snapshot.originalUrl ?? current.originalUrl,
      method: event.snapshot.method?.trim() ?? current.method,
      sourcePageUrl: current.sourcePageUrl,
      sourceHost: current.sourceHost,
      userAgent: event.snapshot.userAgent ?? current.userAgent,
      referer: event.snapshot.referer ?? current.referer,
      mimeType: event.snapshot.mimeType ?? current.mimeType,
      contentDisposition: event.snapshot.contentDisposition ?? current.contentDisposition,
      headers: event.snapshot.headers ?? current.headers
    };
  }

  private buildFailureFromPlatformEvent(
    event: PlatformDownloadEvent,
    currentFailure: DownloadV2Failure
  ): DownloadV2Failure {
    if (
      event.type !== 'failed' &&
      event.type !== 'canceled' &&
      !this.isFailureState(event.snapshot.state) &&
      !this.isCanceledState(event.snapshot.state)
    ) {
      return currentFailure.code === 'none' ? buildDownloadV2EmptyFailure() : currentFailure;
    }
    if (event.type === 'canceled' || this.isCanceledState(event.snapshot.state)) {
      return {
        code: 'canceled',
        sourceCode: event.snapshot.lastErrorCode,
        message: resolveAppResourceText($r('app.string.download_canceled_message')),
        retriable: false
      };
    }
    const nativeMessage = event.snapshot.errorMessage?.trim() ?? '';
    return {
      code: 'unknown',
      sourceCode: event.snapshot.lastErrorCode,
      message: nativeMessage.length > 0
        ? nativeMessage
        : resolveAppResourceText($r('app.string.download_failed_file', event.snapshot.suggestedFileName)),
      retriable: true
    };
  }

  private resolveResumeCapability(state: string): 'none' | 'live_resume' | 'retry_only' {
    if (this.isPausedState(state) || this.isPausingState(state) ||
      this.isRunningState(state) || this.isPendingState(state)) {
      return 'live_resume';
    }
    if (this.isCompletedState(state) || this.isCanceledState(state)) {
      return 'none';
    }
    return 'retry_only';
  }

  private isPendingState(state: string): boolean {
    const normalized = state.trim().toUpperCase();
    return normalized.indexOf('PENDING') >= 0 || normalized.indexOf('QUEUE') >= 0;
  }

  private isRunningState(state: string): boolean {
    const normalized = state.trim().toUpperCase();
    return normalized.indexOf('IN_PROGRESS') >= 0 || normalized.indexOf('RUNNING') >= 0 || normalized.indexOf('PROGRESS') >= 0;
  }

  private isPausedState(state: string): boolean {
    return state.trim().toUpperCase().indexOf('PAUSED') >= 0;
  }

  private isPausingState(state: string): boolean {
    return state.trim().toUpperCase().indexOf('PAUSING') >= 0;
  }

  private isCompletedState(state: string): boolean {
    const normalized = state.trim().toUpperCase();
    return normalized.indexOf('COMPLETE') >= 0 || normalized.indexOf('FINISH') >= 0;
  }

  private isCanceledState(state: string): boolean {
    return state.trim().toUpperCase().indexOf('CANCEL') >= 0;
  }

  private applyRememberedPageDownloadIdentity(request: DownloadV2CapturedRequest): void {
    const now = Date.now();
    const normalizedUrl = this.normalizeDownloadIdentityUrl(request.url);
    const matchedIdentity: PageDownloadIdentity = {
      url: '',
      userAgent: '',
      contentDisposition: '',
      mimeType: '',
      observedAt: 0
    };
    this.pageDownloadIdentities = this.pageDownloadIdentities.filter((identity: PageDownloadIdentity) => {
      if (now - identity.observedAt > DownloadV2Service.PAGE_DOWNLOAD_IDENTITY_WINDOW_MS) {
        return false;
      }
      if (identity.url === normalizedUrl) {
        matchedIdentity.url = identity.url;
        matchedIdentity.userAgent = identity.userAgent;
        matchedIdentity.contentDisposition = identity.contentDisposition;
        matchedIdentity.mimeType = identity.mimeType;
        matchedIdentity.observedAt = identity.observedAt;
      }
      return true;
    });
    if (matchedIdentity.userAgent.length <= 0) {
      return;
    }
    const identity = matchedIdentity;
    if ((request.userAgent?.trim().length ?? 0) <= 0) {
      request.userAgent = identity.userAgent;
    }
    if ((request.contentDisposition?.trim().length ?? 0) <= 0 && identity.contentDisposition.length > 0) {
      request.contentDisposition = identity.contentDisposition;
    }
    if ((request.mimeType?.trim().length ?? 0) <= 0 && identity.mimeType.length > 0) {
      request.mimeType = identity.mimeType;
    }
    const snapshot = request.platformSnapshot;
    if (snapshot === undefined) {
      return;
    }
    if ((snapshot.userAgent?.trim().length ?? 0) <= 0) {
      snapshot.userAgent = identity.userAgent;
    }
    if ((snapshot.contentDisposition?.trim().length ?? 0) <= 0 && identity.contentDisposition.length > 0) {
      snapshot.contentDisposition = identity.contentDisposition;
    }
    if ((snapshot.mimeType?.trim().length ?? 0) <= 0 && identity.mimeType.length > 0) {
      snapshot.mimeType = identity.mimeType;
    }
  }

  private normalizeDownloadIdentityUrl(url: string): string {
    const trimmed = url.trim();
    const hashIndex = trimmed.indexOf('#');
    return hashIndex >= 0 ? trimmed.substring(0, hashIndex) : trimmed;
  }

  private downloadIdentityHost(url: string): string {
    const schemeSeparator = url.indexOf('://');
    const start = schemeSeparator >= 0 ? schemeSeparator + 3 : 0;
    const end = url.indexOf('/', start);
    return end >= 0 ? url.substring(start, end) : url.substring(start);
  }

  private isFailureState(state: string): boolean {
    const normalized = state.trim().toUpperCase();
    return normalized.indexOf('FAIL') >= 0 || normalized.indexOf('ERROR') >= 0 || normalized.indexOf('INTERRUPT') >= 0;
  }

  private buildEngineObserver(): DownloadV2EngineObserver {
    return {
      onTaskChanged: (task: DownloadV2TaskEntity) => {
        const previousStatus = this.previousStatusByGuid[task.guid];
        this.previousStatusByGuid[task.guid] = task.status;
        this.systemNotificationService?.handleTaskChanged(task, previousStatus);
        this.callbacks.onTaskChanged?.(task, this.resolveTaskChangeKind(task));
      },
      onTaskRemoved: (guid: string) => {
        this.directoryService.finishTaskFolder(guid);
        this.previousStatusByGuid[guid] = undefined;
        this.systemNotificationService?.handleTaskRemoved(guid);
        this.callbacks.onTaskRemoved?.(guid);
      }
    };
  }

  private resolveTaskChangeKind(task: DownloadV2TaskEntity): DownloadV2TaskChangeKind {
    if (isDownloadV2TerminalStatus(task.status)) {
      return 'terminal';
    }
    if (task.status === 'running') {
      return 'progress';
    }
    return 'structural';
  }
}
