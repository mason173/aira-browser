import { common } from '@kit.AbilityKit';
import { EntitlementDecision } from '../../common/models/MembershipModels';
import { EntitlementContext } from '../../services/membership/EntitlementService';
import { UserScriptLocalFileService } from '../../services/userscripts/UserScriptLocalFileService';
import {
  USER_SCRIPT_SOURCE_DOWNLOAD_FAILED_MESSAGE,
  UserScriptSourceFetchResult,
  UserScriptSourceFetchService
} from '../../services/userscripts/UserScriptSourceFetchService';
import {
  InstalledUserScriptState,
  resolveUserScriptPackageSource,
  UserScriptPackageSource
} from '../../features/userscripts/UserScriptMetadataModels';
import {
  UserScriptDraftPreviewCache,
  UserScriptPackageLifecycleCoordinator,
  UserScriptPackageMutationResult,
  UserScriptPackageCommitResult,
  UserScriptPackagePreviewResult,
  UserScriptPackageSourceInput
} from './UserScriptPackageLifecycleCoordinator';
import { formatUserScriptPackageCommitMessage } from './UserScriptFeatureCopy';
import { UserScriptManualSourceEditCompletionSignal } from './UserScriptManualSourceEditCompletionSignal';
import { resolveAppResourceText } from '../resources/AppResourceText';

export interface UserScriptInstallSessionStartInput {
  existingScriptId?: string;
  source?: string;
  sourceUrl?: string;
}

export interface UserScriptManualSourceEditOwner {
  windowId: string;
  surface: 'page' | 'native_tab';
  dataScope: string;
  privacyMode: string;
  boundarySource: string;
  hostSessionId: string;
}

interface UserScriptManualSourceEditSession {
  token: string;
  owner: UserScriptManualSourceEditOwner;
  source: string;
  installed?: InstalledUserScriptState;
  completionPending: boolean;
}

interface UserScriptSourceImportSession {
  token: string;
  owner?: UserScriptManualSourceEditOwner;
  releasePending: boolean;
}

export interface UserScriptInstallExistingTarget {
  scriptId: string;
  name: string;
  version: string;
  enabled: boolean;
}

export function buildEmptyUserScriptInstallExistingTarget(): UserScriptInstallExistingTarget {
  return {
    scriptId: '',
    name: '',
    version: '',
    enabled: true
  };
}

export function buildInstalledUserScriptExistingTarget(
  installed: InstalledUserScriptState
): UserScriptInstallExistingTarget {
  return {
    scriptId: installed.id,
    name: installed.name,
    version: installed.version,
    enabled: installed.enabled
  };
}

export function cloneUserScriptInstallExistingTarget(
  target: UserScriptInstallExistingTarget
): UserScriptInstallExistingTarget {
  return {
    scriptId: target.scriptId,
    name: target.name,
    version: target.version,
    enabled: target.enabled
  };
}

export interface UserScriptInstallSessionState {
  source: string;
  sourceUrl: string;
  installSource: UserScriptPackageSource;
  existingTarget: UserScriptInstallExistingTarget;
  editingInstalledSource: boolean;
  importBusy: boolean;
  commitBusy: boolean;
  helperMessage: string;
  revision: number;
  preview?: UserScriptPackagePreviewResult;
}

export type UserScriptInstallSessionObserver = (state: UserScriptInstallSessionState) => void;

export interface UserScriptInstallSessionReadyStartResult {
  status: 'ready';
  state: UserScriptInstallSessionState;
}

export interface UserScriptInstallSessionMissingScriptStartResult {
  status: 'missing-script';
  state: UserScriptInstallSessionState;
  scriptId: string;
}

export type UserScriptInstallSessionStartResult =
  UserScriptInstallSessionReadyStartResult |
  UserScriptInstallSessionMissingScriptStartResult;

export interface UserScriptInstallUrlSourceRequest {
  type: 'url';
  url: string;
}

export interface UserScriptInstallFileSourceRequest {
  type: 'file';
  context: common.UIAbilityContext;
}

export interface UserScriptInstallFileUriSourceRequest {
  type: 'file_uri';
  uri: string;
}

export type UserScriptInstallSourceRequest =
  UserScriptInstallUrlSourceRequest |
  UserScriptInstallFileSourceRequest |
  UserScriptInstallFileUriSourceRequest;

export interface UserScriptInstallSourceLoadedResult {
  status: 'loaded';
  state: UserScriptInstallSessionState;
}

export interface UserScriptInstallSourceCancelledResult {
  status: 'cancelled';
}

export interface UserScriptInstallSourceFailedResult {
  status: 'failed';
  errorMessage: string;
}

export type UserScriptInstallSourceResult =
  UserScriptInstallSourceLoadedResult |
  UserScriptInstallSourceCancelledResult |
  UserScriptInstallSourceFailedResult;

export interface UserScriptConfirmedUrlInstallCompletedResult {
  status: 'completed';
  scriptId: string;
  message: string;
}

export interface UserScriptConfirmedUrlInstallDeniedResult {
  status: 'denied';
  entitlementDecision: EntitlementDecision;
}

export interface UserScriptConfirmedUrlInstallFailedResult {
  status: 'failed';
  errorMessage: string;
}

export type UserScriptConfirmedUrlInstallResult =
  UserScriptConfirmedUrlInstallCompletedResult |
  UserScriptConfirmedUrlInstallDeniedResult |
  UserScriptConfirmedUrlInstallFailedResult;

interface UserScriptInstallSessionDraft {
  source: string;
  sourceUrl: string;
  installSource: UserScriptPackageSource;
  existingTarget: UserScriptInstallExistingTarget;
  clearOriginOnSourceEdit: boolean;
  previewRequested: boolean;
  importBusy: boolean;
  commitBusy: boolean;
  helperMessage: string;
  revision: number;
}

export class UserScriptInstallSessionCoordinator {
  private packageLifecycle: UserScriptPackageLifecycleCoordinator;
  private sourceFetchService: UserScriptSourceFetchService;
  private localFileService: UserScriptLocalFileService;
  private draftPreview: UserScriptDraftPreviewCache = {};
  private draft: UserScriptInstallSessionDraft = {
    source: '',
    sourceUrl: '',
    installSource: 'paste',
    existingTarget: buildEmptyUserScriptInstallExistingTarget(),
    clearOriginOnSourceEdit: true,
    previewRequested: false,
    importBusy: false,
    commitBusy: false,
    helperMessage: '',
    revision: 0
  };
  private observer?: UserScriptInstallSessionObserver;
  private installSurfaceObserverToken: string = '';
  private installSurfaceObserverTokenSerial: number = 0;
  private importOperationSerial: number = 0;
  private sourceImport?: UserScriptSourceImportSession;
  private commitPromise?: Promise<UserScriptPackageMutationResult>;
  private manualSourceEditTokenSerial: number = 0;
  private manualSourceEditSession?: UserScriptManualSourceEditSession;
  private installedSourceEditPreview?: UserScriptManualSourceEditSession;
  private manualSourceInstallHostTokenSerial: number = 0;
  private activeManualSourceInstallHosts: UserScriptManualSourceEditOwner[] = [];
  private manualSourceInstallOwner?: UserScriptManualSourceEditOwner;
  private manualSourceInstallToken: string = '';
  private manualSourceInstallReleasePending: boolean = false;
  private manualSourceEditCompletionSignal: UserScriptManualSourceEditCompletionSignal;

  constructor(
    packageLifecycle: UserScriptPackageLifecycleCoordinator,
    sourceFetchService: UserScriptSourceFetchService = new UserScriptSourceFetchService(),
    localFileService: UserScriptLocalFileService = new UserScriptLocalFileService(),
    manualSourceEditCompletionSignal: UserScriptManualSourceEditCompletionSignal =
      new UserScriptManualSourceEditCompletionSignal()
  ) {
    this.packageLifecycle = packageLifecycle;
    this.sourceFetchService = sourceFetchService;
    this.localFileService = localFileService;
    this.manualSourceEditCompletionSignal = manualSourceEditCompletionSignal;
  }

  reset(): UserScriptInstallSessionState {
    if (this.draft.commitBusy || this.manualSourceInstallOwner !== undefined || this.sourceImport !== undefined) {
      return this.getState();
    }
    this.invalidateImportOperation();
    return this.replaceDraft('', '', 'paste', buildEmptyUserScriptInstallExistingTarget(), true, false);
  }

  // A draft outlives its observer while the page is hidden. A new explicit
  // import replaces the previous draft, but a stale page cannot reclaim it.
  beginSourceImport(owner?: UserScriptManualSourceEditOwner): string {
    if (this.draft.commitBusy || this.manualSourceInstallOwner !== undefined ||
      this.manualSourceEditSession !== undefined || (owner !== undefined && !this.isActiveManualSourceInstallHost(owner))) {
      return '';
    }
    this.clearInstallObserver();
    const token = `user-script-import-${this.beginImportOperation()}`;
    this.sourceImport = {
      token: token,
      owner: owner === undefined ? undefined : this.normalizeManualSourceEditOwner(owner),
      releasePending: false
    };
    this.replaceDraft('', '', 'paste', buildEmptyUserScriptInstallExistingTarget(), true, false);
    return token;
  }

  // External file ingress hands off exactly once. Its old token cannot close
  // a confirmation panel after the receiving window takes ownership.
  adoptSourceImport(owner: UserScriptManualSourceEditOwner, token: string): string {
    if (this.sourceImport === undefined || !this.isCurrentSourceImport(undefined, token) ||
      this.draft.importBusy || this.draft.commitBusy || this.draft.source.length === 0 ||
      !this.isActiveManualSourceInstallHost(owner)) {
      return '';
    }
    this.clearInstallObserver();
    this.sourceImport.owner = this.normalizeManualSourceEditOwner(owner);
    this.sourceImport.token = `user-script-import-${this.beginImportOperation()}`;
    return this.sourceImport.token;
  }

  isCurrentSourceImport(owner: UserScriptManualSourceEditOwner | undefined, token: string): boolean {
    const current = this.sourceImport;
    if (current === undefined || current.releasePending || current.token !== token) {
      return false;
    }
    return current.owner === undefined ? owner === undefined :
      owner !== undefined && this.isSameManualSourceEditOwner(current.owner, owner) &&
        this.isActiveManualSourceInstallHost(owner);
  }

  releaseSourceImport(token: string): boolean {
    if (this.sourceImport === undefined || this.sourceImport.token !== token) {
      return false;
    }
    this.clearInstallObserver();
    if (this.draft.commitBusy) {
      this.sourceImport.releasePending = true;
    } else {
      this.sourceImport = undefined;
      this.reset();
    }
    return true;
  }

  private clearInstallObserver(): void {
    this.installSurfaceObserverToken = '';
    this.observer = undefined;
  }

  registerManualSourceInstallHost(owner: UserScriptManualSourceEditOwner): string {
    const normalizedOwner = this.normalizeManualSourceEditOwner(owner);
    if (normalizedOwner.windowId.length === 0) {
      return '';
    }
    this.manualSourceInstallHostTokenSerial += 1;
    const hostSessionId = `user-script-install-host-${this.manualSourceInstallHostTokenSerial}`;
    const registeredOwner: UserScriptManualSourceEditOwner = {
      windowId: normalizedOwner.windowId,
      surface: normalizedOwner.surface,
      dataScope: normalizedOwner.dataScope,
      privacyMode: normalizedOwner.privacyMode,
      boundarySource: normalizedOwner.boundarySource,
      hostSessionId: hostSessionId
    };
    this.activeManualSourceInstallHosts.push(registeredOwner);
    this.refreshManualSourceInstallReleasePendingForHostStack();
    return hostSessionId;
  }

  unregisterManualSourceInstallHost(owner: UserScriptManualSourceEditOwner): boolean {
    const normalizedOwner = this.normalizeManualSourceEditOwner(owner);
    const wasRegistered = this.activeManualSourceInstallHosts.some(
      (activeOwner: UserScriptManualSourceEditOwner): boolean =>
        this.isSameManualSourceEditOwner(activeOwner, normalizedOwner)
    );
    if (!wasRegistered) {
      return false;
    }
    if (this.sourceImport?.owner !== undefined &&
      this.isSameManualSourceEditOwner(this.sourceImport.owner, normalizedOwner)) {
      this.releaseSourceImport(this.sourceImport.token);
    }
    this.activeManualSourceInstallHosts = this.activeManualSourceInstallHosts.filter(
      (activeOwner: UserScriptManualSourceEditOwner): boolean =>
        !this.isSameManualSourceEditOwner(activeOwner, normalizedOwner)
    );
    // An installed-source preview belongs to its editor and cannot be resumed
    // by another host if this one disappears under a newer window or dialog.
    if (!this.draft.commitBusy && this.installedSourceEditPreview !== undefined &&
      this.isSameManualSourceEditOwner(this.installedSourceEditPreview.owner, normalizedOwner)) {
      this.clearManualSourceInstall();
    }
    this.refreshManualSourceInstallReleasePendingForHostStack();
    return true;
  }

  hasManualSourceInstallClaim(): boolean {
    return this.manualSourceInstallOwner !== undefined;
  }

  hasManualSourceWorkForHost(owner: UserScriptManualSourceEditOwner): boolean {
    const normalizedOwner = this.normalizeManualSourceEditOwner(owner);
    return (this.manualSourceEditSession !== undefined &&
      this.isSameManualSourceEditOwner(this.manualSourceEditSession.owner, normalizedOwner)) ||
      (this.manualSourceInstallOwner !== undefined &&
        this.isSameManualSourceEditOwner(this.manualSourceInstallOwner, normalizedOwner));
  }

  beginManualSourceEdit(owner: UserScriptManualSourceEditOwner, existingScriptId: string = ''): string {
    const normalizedOwner = this.normalizeManualSourceEditOwner(owner);
    if (this.draft.commitBusy || this.manualSourceEditSession !== undefined ||
      this.manualSourceInstallOwner !== undefined || this.sourceImport !== undefined ||
      !this.isActiveManualSourceInstallHost(normalizedOwner)) {
      return '';
    }
    const scriptId = existingScriptId.trim();
    const installed = scriptId.length > 0 ? this.packageLifecycle.findInstalledScript(scriptId) : undefined;
    if (scriptId.length > 0 && installed === undefined) {
      return '';
    }
    this.reset();
    const token = this.nextManualSourceEditToken();
    this.manualSourceEditSession = {
      token: token,
      owner: normalizedOwner,
      source: installed?.source ?? '',
      installed: installed,
      completionPending: false
    };
    return token;
  }

  getStateForInstallSurface(
    owner?: UserScriptManualSourceEditOwner,
    manualSourceInstallToken: string = ''
  ): UserScriptInstallSessionState | undefined {
    return this.canAccessInstallSurface(owner, manualSourceInstallToken) ? this.getState() : undefined;
  }

  isInstallCommitBusy(
    owner?: UserScriptManualSourceEditOwner,
    manualSourceInstallToken: string = ''
  ): boolean {
    return this.draft.commitBusy && this.canAccessInstallSurface(owner, manualSourceInstallToken);
  }

  observeInstallSurface(
    observer: UserScriptInstallSessionObserver,
    owner?: UserScriptManualSourceEditOwner,
    manualSourceInstallToken: string = ''
  ): string {
    if (!this.canAccessInstallSurface(owner, manualSourceInstallToken)) {
      return '';
    }
    this.installSurfaceObserverTokenSerial += 1;
    const token = `user-script-install-observer-${this.installSurfaceObserverTokenSerial}`;
    this.installSurfaceObserverToken = token;
    this.observer = observer;
    observer(this.getState());
    void this.packageLifecycle.initializeMetadata()
      .then((): void => {
        if (this.installSurfaceObserverToken === token) {
          this.publish(this.buildState());
        }
      })
      .catch((): void => {
        if (this.installSurfaceObserverToken === token) {
          this.draft.helperMessage = resolveAppResourceText($r('app.string.user_script_read_failed'));
          this.publish(this.buildState());
        }
      });
    return token;
  }

  clearInstallSurfaceObserver(token: string): boolean {
    if (token.trim().length === 0 || token !== this.installSurfaceObserverToken) {
      return false;
    }
    this.clearInstallObserver();
    return true;
  }

  cancelImport(owner?: UserScriptManualSourceEditOwner, token: string = ''): void {
    if (this.manualSourceInstallOwner !== undefined || !this.canAccessInstallSurface(owner, token)) {
      return;
    }
    const wasBusy = this.draft.importBusy;
    this.invalidateImportOperation();
    if (wasBusy) {
      this.updateImportState(false, '');
    }
  }

  begin(input: UserScriptInstallSessionStartInput = {}): UserScriptInstallSessionStartResult {
    if (this.draft.commitBusy || this.manualSourceInstallOwner !== undefined || this.sourceImport !== undefined) {
      return this.ready(this.getState());
    }
    const existingScriptId = String(input.existingScriptId ?? '').trim();
    if (existingScriptId.length > 0) {
      const existing = this.packageLifecycle.findInstalledScript(existingScriptId);
      if (existing !== undefined) {
        this.invalidateImportOperation();
        return this.ready(
          this.replaceDraft(
            existing.source,
            existing.sourceUrl,
            resolveUserScriptPackageSource(existing.installSource, existing.sourceUrl),
            buildInstalledUserScriptExistingTarget(existing),
            false,
            true
          )
        );
      }
      return {
        status: 'missing-script',
        state: this.reset(),
        scriptId: existingScriptId
      };
    }

    const source = String(input.source ?? '');
    if (source.trim().length > 0) {
      this.invalidateImportOperation();
      const sourceUrl = String(input.sourceUrl ?? '').trim();
      return this.ready(
        this.replaceDraft(
          source,
          sourceUrl,
          sourceUrl.length > 0 ? 'url' : 'paste',
          buildEmptyUserScriptInstallExistingTarget(),
          true,
          true
        )
      );
    }
    return this.ready(this.getState());
  }

  getState(): UserScriptInstallSessionState {
    return this.buildState();
  }

  editSource(source: string): void {
    if (this.draft.commitBusy || this.manualSourceInstallOwner !== undefined || this.sourceImport !== undefined) {
      return;
    }
    this.invalidateImportOperation();
    const clearOrigin = this.draft.clearOriginOnSourceEdit;
    if (source !== this.draft.source) {
      this.draftPreview = {};
    }
    this.draft = {
      source: source,
      sourceUrl: clearOrigin ? '' : this.draft.sourceUrl,
      installSource: clearOrigin ? 'paste' : this.draft.installSource,
      existingTarget: cloneUserScriptInstallExistingTarget(this.draft.existingTarget),
      clearOriginOnSourceEdit: clearOrigin,
      previewRequested: true,
      importBusy: false,
      commitBusy: false,
      helperMessage: '',
      revision: this.draft.revision + 1
    };
  }

  getManualSourceEditSource(token: string): string {
    return this.isCurrentManualSourceEditToken(token) ? this.manualSourceEditSession?.source ?? '' : '';
  }

  prepareInstalledSourceEditPreview(owner: UserScriptManualSourceEditOwner, token: string, source: string): string {
    const session = this.manualSourceEditSession;
    if (session?.installed === undefined || !this.isCurrentManualSourceEditToken(token) ||
      !this.isSameManualSourceEditOwner(session.owner, owner) ||
      !this.isActiveManualSourceInstallHost(owner) || session.completionPending || this.draft.commitBusy ||
      this.manualSourceInstallOwner !== undefined) {
      return resolveAppResourceText($r('app.string.user_script_edit_session_expired'));
    }
    const installed = session.installed;
    const installSource = resolveUserScriptPackageSource(installed.installSource, installed.sourceUrl);
    const draftPreview: UserScriptDraftPreviewCache = {};
    const preview = this.packageLifecycle.previewSource({
      source: source,
      sourceUrl: installed.sourceUrl,
      installSource: installSource,
      existingScriptId: installed.id,
      originalSource: installed.source
    }, draftPreview);
    if (preview.status === 'failed') {
      return preview.errorMessage;
    }
    // The editor owns its confirmation sheet. Keep the original snapshot and
    // draft together so returning to the editor never reloads a different package.
    this.draftPreview = draftPreview;
    session.source = source;
    this.installedSourceEditPreview = session;
    this.claimManualSourceInstall(session, session.owner);
    this.replaceDraft(
      source, installed.sourceUrl, installSource, buildInstalledUserScriptExistingTarget(installed), false, true, preview
    );
    return '';
  }

  returnToInstalledSourceEdit(owner: UserScriptManualSourceEditOwner, token: string): boolean {
    if (this.installedSourceEditPreview === undefined || this.draft.commitBusy ||
      !this.isSameManualSourceInstallAccess(owner, token)) {
      return false;
    }
    this.manualSourceEditSession = this.installedSourceEditPreview;
    this.clearManualSourceInstall();
    return true;
  }

  editManualSource(token: string, source: string): boolean {
    if (!this.isCurrentManualSourceEditToken(token) || this.manualSourceEditSession === undefined) {
      return false;
    }
    this.manualSourceEditSession.source = source;
    return true;
  }

  completeManualSourceEdit(token: string, source: string): boolean {
    if (this.draft.commitBusy || this.manualSourceInstallOwner !== undefined ||
      this.manualSourceEditSession?.installed !== undefined ||
      !this.editManualSource(token, source) || this.manualSourceEditSession === undefined) {
      return false;
    }
    this.manualSourceEditSession.completionPending = source.trim().length > 0;
    this.manualSourceEditCompletionSignal.bump();
    return true;
  }

  cancelManualSourceEdit(token: string): boolean {
    if (!this.isCurrentManualSourceEditToken(token)) {
      return false;
    }
    this.manualSourceEditSession = undefined;
    this.manualSourceEditCompletionSignal.bump();
    return true;
  }

  abandonManualSourceEdit(token: string): boolean {
    if (!this.isCurrentManualSourceEditToken(token) ||
      this.manualSourceEditSession?.completionPending === true) {
      return false;
    }
    this.manualSourceEditSession = undefined;
    this.manualSourceEditCompletionSignal.bump();
    return true;
  }

  consumeManualSourceEditCompletion(owner: UserScriptManualSourceEditOwner): string {
    const session = this.manualSourceEditSession;
    const normalizedOwner = this.normalizeManualSourceEditOwner(owner);
    if (this.draft.commitBusy || session === undefined || !session.completionPending ||
      !this.isSameManualSourceEditBoundary(session.owner, normalizedOwner) ||
      !this.isActiveManualSourceInstallHost(normalizedOwner)) {
      return '';
    }
    this.claimManualSourceInstall(session, normalizedOwner);
    this.replaceDraft(session.source, '', 'paste', buildEmptyUserScriptInstallExistingTarget(), true, true);
    return session.token;
  }

  private claimManualSourceInstall(
    session: UserScriptManualSourceEditSession,
    owner: UserScriptManualSourceEditOwner
  ): void {
    this.invalidateImportOperation();
    this.manualSourceEditSession = undefined;
    this.manualSourceInstallOwner = owner;
    this.manualSourceInstallToken = session.token;
    this.clearInstallObserver();
  }

  releaseManualSourceInstall(owner: UserScriptManualSourceEditOwner, manualSourceInstallToken: string): boolean {
    if (this.manualSourceInstallOwner === undefined ||
      !this.isSameManualSourceInstallAccess(owner, manualSourceInstallToken)) {
      return false;
    }
    if (this.draft.commitBusy) {
      this.manualSourceInstallReleasePending = true;
      return true;
    }
    this.clearManualSourceInstall();
    return true;
  }

  resumeManualSourceInstall(owner: UserScriptManualSourceEditOwner): string {
    const normalizedOwner = this.normalizeManualSourceEditOwner(owner);
    if (this.installedSourceEditPreview !== undefined || this.manualSourceInstallOwner === undefined ||
      !this.isSameManualSourceEditBoundary(this.manualSourceInstallOwner, normalizedOwner) ||
      !this.isActiveManualSourceInstallHost(normalizedOwner) ||
      this.draft.commitBusy || this.manualSourceInstallReleasePending ||
      this.draft.source.trim().length === 0) {
      return '';
    }
    if (!this.isSameManualSourceEditOwner(this.manualSourceInstallOwner, normalizedOwner)) {
      this.manualSourceInstallOwner = normalizedOwner;
      this.clearInstallObserver();
    }
    this.manualSourceInstallReleasePending = false;
    return this.manualSourceInstallToken;
  }

  async loadSource(
    request: UserScriptInstallSourceRequest,
    owner?: UserScriptManualSourceEditOwner,
    token: string = ''
  ): Promise<UserScriptInstallSourceResult> {
    if (this.manualSourceInstallOwner !== undefined) {
      return this.failed(resolveAppResourceText($r('app.string.user_script_busy_another_window_install')));
    }
    if (!this.canAccessInstallSurface(owner, token)) {
      return { status: 'cancelled' };
    }
    if (this.draft.commitBusy) {
      return this.failed(resolveAppResourceText($r('app.string.user_script_busy_installing')));
    }
    const operationSerial = this.beginImportOperation();
    this.updateImportState(
      true,
      request.type === 'url' ? resolveAppResourceText($r('app.string.user_script_downloading')) : ''
    );
    try {
      await this.packageLifecycle.initializeMetadata();
      if (!this.isCurrentImportOperation(operationSerial)) {
        return { status: 'cancelled' };
      }
      let result: UserScriptInstallSourceResult;
      switch (request.type) {
        case 'url':
          result = await this.loadUrlSource(request.url, operationSerial);
          break;
        case 'file':
          result = await this.loadFileSource(request.context, operationSerial);
          break;
        case 'file_uri':
          result = await this.loadFileUriSource(request.uri, operationSerial);
          break;
      }
      if (!this.isCurrentImportOperation(operationSerial)) {
        return { status: 'cancelled' };
      }
      if (result.status === 'failed') {
        this.updateImportState(false, result.errorMessage);
      } else if (result.status !== 'loaded') {
        this.updateImportState(false, '');
      }
      return result;
    } catch (error) {
      if (!this.isCurrentImportOperation(operationSerial)) {
        return { status: 'cancelled' };
      }
      const fallback = request.type === 'url' ?
        USER_SCRIPT_SOURCE_DOWNLOAD_FAILED_MESSAGE : resolveAppResourceText($r('app.string.user_script_file_read_failed'));
      const message = error instanceof Error && error.message.length > 0 ? error.message : fallback;
      const result = this.failed(message);
      this.updateImportState(false, message);
      return result;
    }
  }

  async commit(
    entitlementContext: EntitlementContext = {
      dataScope: 'profile_persistent',
      privacyMode: 'regular',
      loggedIn: true
    },
    manualSourceInstallOwner?: UserScriptManualSourceEditOwner,
    manualSourceInstallToken: string = ''
  ): Promise<UserScriptPackageMutationResult> {
    if (this.manualSourceEditSession?.completionPending) {
      return this.blockedCommit(resolveAppResourceText($r('app.string.user_script_edit_returning')));
    }
    if (!this.canAccessInstallSurface(manualSourceInstallOwner, manualSourceInstallToken)) {
      return this.blockedCommit(resolveAppResourceText($r('app.string.user_script_busy_another_window_install')));
    }
    if (this.commitPromise !== undefined) {
      return this.commitPromise;
    }
    if (this.draft.importBusy) {
      return {
        status: 'failed',
        warnings: [],
        errorMessage: resolveAppResourceText($r('app.string.user_script_import_still_running'))
      };
    }
    const sourceInput = this.buildSourceInput();
    this.updateCommitState(true, false);
    const commitPromise = this.performCommit(sourceInput, entitlementContext);
    this.commitPromise = commitPromise;
    this.publish(this.buildState());
    return commitPromise;
  }

  async installConfirmedUrl(
    url: string,
    entitlementContext: EntitlementContext = {
      dataScope: 'profile_persistent',
      privacyMode: 'regular',
      loggedIn: true
    }
  ): Promise<UserScriptConfirmedUrlInstallResult> {
    const result: UserScriptPackageCommitResult = await this.packageLifecycle.installFromUrl(url, entitlementContext);
    switch (result.status) {
      case 'denied':
        return {
          status: 'denied',
          entitlementDecision: result.entitlementDecision
        };
      case 'failed':
        return {
          status: 'failed',
          errorMessage: result.errorMessage
        };
      default:
        return {
          status: 'completed',
          scriptId: result.scriptId,
          message: formatUserScriptPackageCommitMessage(result)
        };
    }
  }

  private buildState(knownPreview?: UserScriptPackagePreviewResult): UserScriptInstallSessionState {
    const state: UserScriptInstallSessionState = {
      source: this.draft.source,
      sourceUrl: this.draft.sourceUrl,
      installSource: this.draft.installSource,
      existingTarget: cloneUserScriptInstallExistingTarget(this.draft.existingTarget),
      editingInstalledSource: this.installedSourceEditPreview !== undefined,
      importBusy: this.draft.importBusy,
      commitBusy: this.draft.commitBusy,
      helperMessage: this.draft.helperMessage,
      revision: this.draft.revision
    };
    if (this.draft.previewRequested) {
      state.preview = knownPreview ?? this.packageLifecycle.previewSource(this.buildSourceInput(), this.draftPreview);
    }
    return state;
  }

  private async loadUrlSource(url: string, operationSerial: number): Promise<UserScriptInstallSourceResult> {
    const normalizedUrl = url.trim();
    if (normalizedUrl.length === 0) {
      return this.failed(resolveAppResourceText($r('app.string.user_script_enter_url')));
    }
    const result: UserScriptSourceFetchResult = await this.sourceFetchService.fetchSource(normalizedUrl, true);
    if (!this.isCurrentImportOperation(operationSerial)) {
      return { status: 'cancelled' };
    }
    if (!result.ok) {
      return this.failed(result.errorMessage);
    }
    return this.applyLoadedSource(result.source, result.sourceUrl, 'url');
  }

  private async loadFileSource(
    context: common.UIAbilityContext,
    operationSerial: number
  ): Promise<UserScriptInstallSourceResult> {
    const uri = await this.localFileService.pickScriptFileUri(context);
    if (!this.isCurrentImportOperation(operationSerial)) {
      return { status: 'cancelled' };
    }
    if (uri === undefined) {
      return { status: 'cancelled' };
    }
    return await this.loadFileUriSource(uri, operationSerial);
  }

  private async loadFileUriSource(
    uri: string,
    operationSerial: number
  ): Promise<UserScriptInstallSourceResult> {
    const normalizedUri = uri.trim();
    if (normalizedUri.length === 0) {
      return this.failed(resolveAppResourceText($r('app.string.user_script_no_file')));
    }
    const source = await this.localFileService.readScriptFile(normalizedUri);
    if (!this.isCurrentImportOperation(operationSerial)) {
      return { status: 'cancelled' };
    }
    if (source.length === 0) {
      return this.failed(resolveAppResourceText($r('app.string.user_script_file_empty')));
    }
    return this.applyLoadedSource(source, normalizedUri, 'file');
  }

  private applyLoadedSource(
    source: string,
    sourceUrl: string,
    installSource: UserScriptPackageSource
  ): UserScriptInstallSourceResult {
    const preview = this.packageLifecycle.previewSource({
      source: source,
      sourceUrl: sourceUrl,
      installSource: installSource,
      existingScriptId: this.draft.existingTarget.scriptId
    }, this.draftPreview);
    // A package that matches an installed script by identity is a newer copy of that
    // script, not a second script, so the loaded draft adopts it as the replace target
    // and the confirmation surface reports an overwrite instead of refusing the load.
    const replacementScriptId = preview.status === 'duplicate' ?
      preview.duplicate.scriptId : this.draft.existingTarget.scriptId;
    const replacementPreview = replacementScriptId === this.draft.existingTarget.scriptId ?
      preview :
      this.packageLifecycle.previewSource({
        source: source,
        sourceUrl: sourceUrl,
        installSource: installSource,
        existingScriptId: replacementScriptId
      }, this.draftPreview);
    const resolvedTarget = this.resolveExistingTargetById(replacementScriptId);
    return {
      status: 'loaded',
      state: this.replaceDraft(
        source,
        sourceUrl,
        installSource,
        resolvedTarget,
        resolvedTarget.scriptId.length === 0,
        true,
        replacementPreview
      )
    };
  }

  private resolveExistingTargetById(scriptId: string): UserScriptInstallExistingTarget {
    const normalizedScriptId = scriptId.trim();
    if (normalizedScriptId.length === 0) {
      return buildEmptyUserScriptInstallExistingTarget();
    }
    const installed = this.packageLifecycle.findInstalledScript(normalizedScriptId);
    return installed === undefined ?
      buildEmptyUserScriptInstallExistingTarget() :
      buildInstalledUserScriptExistingTarget(installed);
  }

  private replaceDraft(
    source: string,
    sourceUrl: string,
    installSource: UserScriptPackageSource,
    existingTarget: UserScriptInstallExistingTarget,
    clearOriginOnSourceEdit: boolean,
    previewRequested: boolean,
    knownPreview?: UserScriptPackagePreviewResult
  ): UserScriptInstallSessionState {
    if (!previewRequested) {
      this.draftPreview = {};
    }
    this.draft = {
      source: source,
      sourceUrl: sourceUrl,
      installSource: installSource,
      existingTarget: cloneUserScriptInstallExistingTarget(existingTarget),
      clearOriginOnSourceEdit: clearOriginOnSourceEdit,
      previewRequested: previewRequested,
      importBusy: false,
      commitBusy: false,
      helperMessage: '',
      revision: this.draft.revision + 1
    };
    const state = this.buildState(knownPreview);
    this.publish(state);
    return state;
  }

  private updateImportState(importBusy: boolean, helperMessage: string): void {
    this.draft = {
      source: this.draft.source,
      sourceUrl: this.draft.sourceUrl,
      installSource: this.draft.installSource,
      existingTarget: cloneUserScriptInstallExistingTarget(this.draft.existingTarget),
      clearOriginOnSourceEdit: this.draft.clearOriginOnSourceEdit,
      previewRequested: this.draft.previewRequested,
      importBusy: importBusy,
      commitBusy: this.draft.commitBusy,
      helperMessage: helperMessage,
      revision: this.draft.revision + 1
    };
    this.publish(this.buildState());
  }

  private updateCommitState(commitBusy: boolean, publish: boolean = true): void {
    this.draft = {
      source: this.draft.source,
      sourceUrl: this.draft.sourceUrl,
      installSource: this.draft.installSource,
      existingTarget: cloneUserScriptInstallExistingTarget(this.draft.existingTarget),
      clearOriginOnSourceEdit: this.draft.clearOriginOnSourceEdit,
      previewRequested: this.draft.previewRequested,
      importBusy: this.draft.importBusy,
      commitBusy: commitBusy,
      helperMessage: this.draft.helperMessage,
      revision: this.draft.revision + 1
    };
    if (publish) {
      this.publish(this.buildState());
    }
  }

  private async performCommit(
    sourceInput: UserScriptPackageSourceInput,
    entitlementContext: EntitlementContext
  ): Promise<UserScriptPackageMutationResult> {
    try {
      const result = await this.packageLifecycle.saveInteractiveSource(sourceInput, entitlementContext);
      if (this.installedSourceEditPreview?.installed !== undefined && result.status === 'updated') {
        // The final observer notification must not report our own write as a stale edit.
        this.installedSourceEditPreview.installed.source = sourceInput.source;
      }
      return result;
    } finally {
      const shouldReleaseManualInstall = this.manualSourceInstallReleasePending &&
        this.manualSourceInstallOwner !== undefined &&
        !this.isActiveManualSourceInstallHost(this.manualSourceInstallOwner);
      this.commitPromise = undefined;
      this.updateCommitState(false);
      if (this.sourceImport?.releasePending) {
        this.releaseSourceImport(this.sourceImport.token);
      }
      if (shouldReleaseManualInstall) {
        this.clearManualSourceInstall();
      } else {
        this.manualSourceInstallReleasePending = false;
      }
    }
  }

  private clearManualSourceInstall(): void {
    this.clearInstallObserver();
    this.installedSourceEditPreview = undefined;
    this.manualSourceInstallOwner = undefined;
    this.manualSourceInstallToken = '';
    this.manualSourceInstallReleasePending = false;
    this.invalidateImportOperation();
    this.replaceDraft('', '', 'paste', buildEmptyUserScriptInstallExistingTarget(), true, false);
  }

  private beginImportOperation(): number {
    this.importOperationSerial += 1;
    return this.importOperationSerial;
  }

  private invalidateImportOperation(): void {
    this.importOperationSerial += 1;
  }

  private isCurrentImportOperation(operationSerial: number): boolean {
    return operationSerial === this.importOperationSerial;
  }

  private publish(state: UserScriptInstallSessionState): void {
    this.observer?.(state);
  }

  private buildSourceInput(): UserScriptPackageSourceInput {
    return {
      source: this.draft.source,
      sourceUrl: this.draft.sourceUrl,
      installSource: this.draft.installSource,
      existingScriptId: this.draft.existingTarget.scriptId,
      originalSource: this.installedSourceEditPreview?.installed?.source
    };
  }

  private normalizeManualSourceEditOwner(owner: UserScriptManualSourceEditOwner): UserScriptManualSourceEditOwner {
    return {
      windowId: owner.windowId.trim(),
      surface: owner.surface,
      dataScope: owner.dataScope.trim(),
      privacyMode: owner.privacyMode.trim(),
      boundarySource: owner.boundarySource.trim(),
      hostSessionId: owner.hostSessionId.trim()
    };
  }

  private nextManualSourceEditToken(): string {
    this.manualSourceEditTokenSerial += 1;
    return `manual-source-edit-${this.manualSourceEditTokenSerial}`;
  }

  private isCurrentManualSourceEditToken(token: string): boolean {
    const normalizedToken = token.trim();
    return normalizedToken.length > 0 && this.manualSourceEditSession?.token === normalizedToken;
  }

  private isSameManualSourceEditBoundary(
    expected: UserScriptManualSourceEditOwner,
    actual: UserScriptManualSourceEditOwner
  ): boolean {
    const normalizedActual = this.normalizeManualSourceEditOwner(actual);
    return expected.windowId.length > 0 &&
      expected.windowId === normalizedActual.windowId &&
      expected.surface === normalizedActual.surface &&
      expected.dataScope === normalizedActual.dataScope &&
      expected.privacyMode === normalizedActual.privacyMode &&
      expected.boundarySource === normalizedActual.boundarySource;
  }

  private isSameManualSourceEditOwner(
    expected: UserScriptManualSourceEditOwner,
    actual: UserScriptManualSourceEditOwner
  ): boolean {
    const normalizedActual = this.normalizeManualSourceEditOwner(actual);
    return expected.hostSessionId.length > 0 &&
      expected.hostSessionId === normalizedActual.hostSessionId &&
      this.isSameManualSourceEditBoundary(expected, normalizedActual);
  }

  isActiveManualSourceInstallHost(owner: UserScriptManualSourceEditOwner): boolean {
    let activeOwnerForBoundary: UserScriptManualSourceEditOwner | undefined = undefined;
    this.activeManualSourceInstallHosts.forEach(
      (activeOwner: UserScriptManualSourceEditOwner): void => {
        if (this.isSameManualSourceEditBoundary(activeOwner, owner)) {
          activeOwnerForBoundary = activeOwner;
        }
      }
    );
    return activeOwnerForBoundary !== undefined &&
      this.isSameManualSourceEditOwner(activeOwnerForBoundary, owner);
  }

  private refreshManualSourceInstallReleasePendingForHostStack(): void {
    if (!this.draft.commitBusy || this.manualSourceInstallOwner === undefined) {
      return;
    }
    this.manualSourceInstallReleasePending =
      !this.isActiveManualSourceInstallHost(this.manualSourceInstallOwner);
  }

  private isSameManualSourceInstallAccess(
    owner: UserScriptManualSourceEditOwner,
    manualSourceInstallToken: string
  ): boolean {
    const normalizedToken = manualSourceInstallToken.trim();
    return this.manualSourceInstallOwner !== undefined &&
      normalizedToken.length > 0 &&
      normalizedToken === this.manualSourceInstallToken &&
      this.isSameManualSourceEditOwner(this.manualSourceInstallOwner, owner) &&
      this.isActiveManualSourceInstallHost(owner);
  }

  canAccessInstallSurface(
    owner?: UserScriptManualSourceEditOwner,
    manualSourceInstallToken: string = ''
  ): boolean {
    if (this.sourceImport !== undefined) {
      return this.isCurrentSourceImport(owner, manualSourceInstallToken);
    }
    if (this.manualSourceInstallOwner === undefined) {
      return manualSourceInstallToken.trim().length === 0;
    }
    return owner !== undefined && this.isSameManualSourceInstallAccess(owner, manualSourceInstallToken);
  }

  private failed(errorMessage: string): UserScriptInstallSourceFailedResult {
    return {
      status: 'failed',
      errorMessage: errorMessage
    };
  }

  private blockedCommit(errorMessage: string): UserScriptPackageMutationResult {
    return {
      status: 'failed',
      warnings: [],
      errorMessage: errorMessage
    };
  }

  private ready(state: UserScriptInstallSessionState): UserScriptInstallSessionReadyStartResult {
    return {
      status: 'ready',
      state: state
    };
  }
}
