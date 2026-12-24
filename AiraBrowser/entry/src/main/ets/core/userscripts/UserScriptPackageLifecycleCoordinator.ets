import { AIRA_FEATURE_USERSCRIPT_INSTALL } from '../../common/constants/MembershipFeatureKeys';
import { EntitlementDecision } from '../../common/models/MembershipModels';
import { UserScriptRepository } from '../../data/userscripts/UserScriptRepository';
import { UserScriptRuntimeStateRepository } from '../../data/userscripts/UserScriptRuntimeStateRepository';
import { UserScriptValueStateStore } from '../../data/userscripts/UserScriptValueStateStore';
import { MembershipFeature } from '../../features/membership/MembershipFeature';
import {
  cloneUserScriptPackageCandidate,
  createInstalledUserScriptState,
  InstalledUserScriptState,
  markInstalledUserScriptChecked,
  replaceInstalledUserScriptPackage,
  resolveUserScriptPackageSource,
  setInstalledUserScriptEnabled,
  UserScriptInstallSource,
  UserScriptMaterializedDependencies,
  UserScriptPackageSource,
  UserScriptResourceDeclaration,
  UserScriptMetadataParseResult,
  UserScriptPackageCandidate
} from '../../features/userscripts/UserScriptMetadataModels';
import { EntitlementContext } from '../../services/membership/EntitlementService';
import { BrowserPrivacyEffectPolicyService } from '../../services/privacy/BrowserPrivacyEffectPolicyService';
import {
  resolveUserScriptDependencyError,
  UserScriptBackupDependencyValidationResult,
  UserScriptDependencyFetchResult,
  UserScriptDependencyFetchService
} from '../../services/userscripts/UserScriptDependencyFetchService';
import { UserScriptIdentityService } from '../../services/userscripts/UserScriptIdentityService';
import { UserScriptMetadataParserService } from '../../services/userscripts/UserScriptMetadataParserService';
import {
  UserScriptSourceFetchResult,
  UserScriptSourceFetchService
} from '../../services/userscripts/UserScriptSourceFetchService';
import {
  UserScriptUpdatePackageResult,
  UserScriptUpdateResult,
  UserScriptUpdateService
} from '../../services/userscripts/UserScriptUpdateService';
import { BrowserProfileBoundaryService } from '../browser/BrowserProfileBoundaryService';
import { resolveAppResourceText } from '../resources/AppResourceText';

export interface UserScriptPackageSourceInput {
  source: string;
  installSource: UserScriptPackageSource;
  sourceUrl: string;
  existingScriptId: string;
  // Only an explicit source edit is bound to the bytes that opened the editor.
  originalSource?: string;
}

export interface UserScriptBackupRestoreState {
  source: string;
  sourceUrl: string;
  installSource: UserScriptInstallSource;
  enabled: boolean;
  dependencies: UserScriptMaterializedDependencies;
}

export interface UserScriptPackageDuplicateInfo {
  scriptId: string;
  scriptName: string;
}

export interface UserScriptPackageReadyPreviewResult {
  status: 'ready';
  candidate: UserScriptPackageCandidate;
  warnings: string[];
}

export interface UserScriptPackageDuplicatePreviewResult {
  status: 'duplicate';
  candidate: UserScriptPackageCandidate;
  warnings: string[];
  duplicate: UserScriptPackageDuplicateInfo;
}

export interface UserScriptPackageFailedPreviewResult {
  status: 'failed';
  warnings: string[];
  errorMessage: string;
}

export type UserScriptPackagePreviewResult =
  UserScriptPackageReadyPreviewResult |
  UserScriptPackageDuplicatePreviewResult |
  UserScriptPackageFailedPreviewResult;

// Kept only by the session displaying this draft. A new target or an installed
// package change affects validation, not the parser's copy of the source.
interface UserScriptDraftMetadata {
  source: string;
  installSource: UserScriptPackageSource;
  sourceUrl: string;
  preserveSource: boolean;
  parsed: UserScriptMetadataParseResult;
  checked?: UserScriptCheckedPreview;
}

interface UserScriptCheckedPreview {
  packageRevision: number;
  existingScriptId: string;
  originalSource?: string;
  preview: UserScriptPackagePreviewResult;
}

export interface UserScriptDraftPreviewCache {
  metadata?: UserScriptDraftMetadata;
}

function clonePreview(result: UserScriptPackagePreviewResult): UserScriptPackagePreviewResult {
  const warnings = result.warnings.slice();
  if (result.status === 'failed') {
    return { status: 'failed', warnings, errorMessage: result.errorMessage };
  }
  const candidate = cloneUserScriptPackageCandidate(result.candidate);
  if (result.status === 'duplicate') {
    return {
      status: 'duplicate', warnings, candidate,
      duplicate: { scriptId: result.duplicate.scriptId, scriptName: result.duplicate.scriptName }
    };
  }
  return { status: 'ready', warnings, candidate };
}

export interface UserScriptPackageSuccessResult {
  status: 'installed' | 'updated';
  scriptId: string;
  scriptName: string;
  warnings: string[];
}

export interface UserScriptPackageDeniedResult {
  status: 'denied';
  scriptId: string;
  scriptName: string;
  warnings: string[];
  errorMessage: string;
  entitlementDecision: EntitlementDecision;
}

export interface UserScriptPackageFailureResult {
  status: 'failed';
  warnings: string[];
  errorMessage: string;
}

export type UserScriptPackageCommitResult =
  UserScriptPackageSuccessResult |
  UserScriptPackageDeniedResult |
  UserScriptPackageFailureResult;

export type UserScriptPackageMutationResult = UserScriptPackageCommitResult;

interface UserScriptPackageCommitOptions {
  editingSource?: boolean;
  checkedAt?: number;
}

export class UserScriptPackageLifecycleCoordinator {
  private repository: UserScriptRepository;
  private valueStore: UserScriptValueStateStore;
  private runtimeStateRepository?: UserScriptRuntimeStateRepository;
  private membershipFeature: MembershipFeature;
  private sourceFetchService: UserScriptSourceFetchService;
  private parser: UserScriptMetadataParserService;
  private dependencyFetchService: UserScriptDependencyFetchService;
  private identityService: UserScriptIdentityService;
  private updateService: UserScriptUpdateService;
  private privacyEffectPolicy: BrowserPrivacyEffectPolicyService;
  private profileBoundaryService: BrowserProfileBoundaryService;

  constructor(
    repository: UserScriptRepository,
    valueStore: UserScriptValueStateStore,
    runtimeStateRepository: UserScriptRuntimeStateRepository | undefined,
    membershipFeature: MembershipFeature,
    sourceFetchService: UserScriptSourceFetchService = new UserScriptSourceFetchService(),
    parser: UserScriptMetadataParserService = new UserScriptMetadataParserService(),
    dependencyFetchService: UserScriptDependencyFetchService = new UserScriptDependencyFetchService(sourceFetchService),
    identityService: UserScriptIdentityService = new UserScriptIdentityService(),
    updateService: UserScriptUpdateService = new UserScriptUpdateService(
      sourceFetchService,
      parser
    ),
    privacyEffectPolicy: BrowserPrivacyEffectPolicyService = new BrowserPrivacyEffectPolicyService(),
    profileBoundaryService: BrowserProfileBoundaryService = new BrowserProfileBoundaryService()
  ) {
    this.repository = repository;
    this.valueStore = valueStore;
    this.runtimeStateRepository = runtimeStateRepository;
    this.membershipFeature = membershipFeature;
    this.sourceFetchService = sourceFetchService;
    this.parser = parser;
    this.dependencyFetchService = dependencyFetchService;
    this.identityService = identityService;
    this.updateService = updateService;
    this.privacyEffectPolicy = privacyEffectPolicy;
    this.profileBoundaryService = profileBoundaryService;
  }

  findInstalledScript(scriptId: string): InstalledUserScriptState | undefined {
    return this.repository.findScript(scriptId.trim());
  }

  async initializeMetadata(): Promise<void> {
    if (this.repository.getPackageRevision() === 0) {
      await this.repository.initialize();
    }
  }

  async restoreBackupState(
    state: UserScriptBackupRestoreState,
    entitlementContext: EntitlementContext = {
      dataScope: 'profile_persistent',
      privacyMode: 'regular',
      loggedIn: true
    }
  ): Promise<UserScriptPackageCommitResult> {
    this.ensureCanWriteDevicePreference(entitlementContext);
    await this.initializeMetadata();
    const installSource = resolveUserScriptPackageSource(state.installSource, state.sourceUrl);
    const parsed = this.parser.parse(state.source, installSource, state.sourceUrl);
    if (!parsed.valid || parsed.candidate === undefined) {
      return this.fail(this.resolveParseError(parsed, resolveAppResourceText($r('app.string.user_script_backup_invalid'))), parsed.warnings);
    }
    const candidate = parsed.candidate;
    const existing = this.identityService.findDuplicateScript(candidate, this.repository.listScripts());
    if (existing === undefined) {
      const decision = await this.membershipFeature.canUse(
        AIRA_FEATURE_USERSCRIPT_INSTALL,
        this.buildEntitlementContext(entitlementContext)
      );
      if (!decision.allowed) {
        return this.denied(decision, candidate, parsed.warnings);
      }
    }
    const dependencies: UserScriptMaterializedDependencies = {
      requireSources: Array.isArray(state.dependencies.requireSources)
        ? state.dependencies.requireSources.slice()
        : [],
      resources: Array.isArray(state.dependencies.resources) ? state.dependencies.resources.slice() : []
    };
    const dependencyValidation: UserScriptBackupDependencyValidationResult =
      this.dependencyFetchService.validateBackupDependencies(candidate, dependencies);
    if (!dependencyValidation.valid) {
      return this.fail(dependencyValidation.errorMessage, parsed.warnings);
    }
    const restoredAt = Date.now();
    let nextState = existing === undefined
      ? this.createUniqueBackupInstalledState(candidate, dependencyValidation.dependencies, restoredAt)
      : replaceInstalledUserScriptPackage(
        candidate,
        dependencyValidation.dependencies,
        existing,
        existing.lastCheckedAt,
        restoredAt
      );
    const shouldEnable = state.enabled === true;
    nextState = setInstalledUserScriptEnabled(nextState, shouldEnable, restoredAt);
    await this.saveExecutableInstalledState(nextState);
    await this.clearRuntimeDiagnostics(nextState.id);
    if (existing === undefined) {
      await this.membershipFeature.recordUsage(AIRA_FEATURE_USERSCRIPT_INSTALL);
    }
    return {
      status: existing === undefined ? 'installed' : 'updated',
      scriptId: nextState.id,
      scriptName: nextState.name,
      warnings: parsed.warnings.slice()
    };
  }

  previewSource(input: UserScriptPackageSourceInput, cache?: UserScriptDraftPreviewCache): UserScriptPackagePreviewResult {
    const preserveSource = input.originalSource !== undefined;
    // Backups and final commits always validate independently of any UI preview.
    if (cache === undefined) {
      return this.validatePreview(input,
        this.parser.parse(input.source, input.installSource, input.sourceUrl, preserveSource));
    }
    let metadata = cache.metadata;
    if (metadata === undefined || metadata.source !== input.source || metadata.installSource !== input.installSource ||
      metadata.sourceUrl !== input.sourceUrl || metadata.preserveSource !== preserveSource) {
      metadata = {
        source: input.source, installSource: input.installSource, sourceUrl: input.sourceUrl, preserveSource,
        parsed: this.parser.parse(input.source, input.installSource, input.sourceUrl, preserveSource)
      };
      cache.metadata = metadata;
    }
    const packageRevision = this.repository.getPackageRevision();
    const checked = metadata.checked;
    if (packageRevision > 0 && checked !== undefined && checked.packageRevision === packageRevision &&
      checked.existingScriptId === input.existingScriptId && checked.originalSource === input.originalSource) {
      return clonePreview(checked.preview);
    }
    const preview = this.validatePreview(input, metadata.parsed);
    metadata.checked = {
      packageRevision, existingScriptId: input.existingScriptId, originalSource: input.originalSource, preview
    };
    return clonePreview(preview);
  }

  private validatePreview(
    input: UserScriptPackageSourceInput,
    parsed: UserScriptMetadataParseResult
  ): UserScriptPackagePreviewResult {
    if (!parsed.valid || parsed.candidate === undefined) {
      return this.buildPreviewFailure(parsed);
    }
    const duplicate = this.findInteractiveDuplicate(parsed.candidate, input.existingScriptId);
    if (input.originalSource !== undefined) {
      const installed = this.findInstalledScript(input.existingScriptId);
      if (installed === undefined || installed.source !== input.originalSource || duplicate !== undefined) {
        return {
          status: 'failed',
          errorMessage: resolveAppResourceText(duplicate !== undefined ?
            $r('app.string.user_script_edit_identity_conflict') : $r('app.string.user_script_edit_stale')),
          warnings: parsed.warnings
        };
      }
      // A URL inherited from installation survives an unrelated edit. Removing
      // a directive from the original header is an explicit change to that URL.
      if ((!parsed.candidate.updateUrl && installed.updateUrl.length > 0) ||
        (!parsed.candidate.downloadUrl && installed.downloadUrl.length > 0)) {
        const original = input.originalSource === input.source ? parsed.candidate :
          this.parser.parse(input.originalSource, input.installSource, input.sourceUrl).candidate;
        return {
          status: 'ready',
          candidate: this.preserveRemoteUpdateUrls(parsed.candidate, installed, original),
          warnings: parsed.warnings
        };
      }
    }
    return this.buildPreviewSuccess(parsed, duplicate);
  }

  async saveInteractiveSource(
    input: UserScriptPackageSourceInput,
    entitlementContext: EntitlementContext = {
      dataScope: 'profile_persistent',
      privacyMode: 'regular',
      loggedIn: true
    }
  ): Promise<UserScriptPackageMutationResult> {
    await this.initializeMetadata();
    const preview = this.previewSource(input);
    switch (preview.status) {
      case 'failed':
        return this.fail(preview.errorMessage, preview.warnings);
      case 'duplicate': {
        // Confirming an install is an explicit overwrite: when the confirmed package
        // matches an installed script by identity, replace that script in place.
        const replacement = this.repository.findScript(preview.duplicate.scriptId);
        if (replacement === undefined) {
          return this.fail(resolveAppResourceText($r('app.string.user_script_save_missing_script')), preview.warnings);
        }
        return this.commitCandidate(preview.candidate, replacement, entitlementContext, preview.warnings);
      }
      case 'ready': {
        const existingScriptId = input.existingScriptId.trim();
        const existing = existingScriptId.length > 0 ? this.repository.findScript(existingScriptId) : undefined;
        if (existingScriptId.length > 0 && existing === undefined) {
          return this.fail(resolveAppResourceText($r('app.string.user_script_save_missing_script')), preview.warnings);
        }
        return this.commitCandidate(
          preview.candidate, existing, entitlementContext, preview.warnings, { editingSource: input.originalSource !== undefined }
        );
      }
    }
  }

  async installFromUrl(
    url: string,
    entitlementContext: EntitlementContext = {
      dataScope: 'profile_persistent',
      privacyMode: 'regular',
      loggedIn: true
    }
  ): Promise<UserScriptPackageCommitResult> {
    await this.initializeMetadata();
    const normalizedUrl = url.trim();
    const fetchResult: UserScriptSourceFetchResult = await this.sourceFetchService.fetchSource(normalizedUrl);
    if (!fetchResult.ok) {
      return this.fail(fetchResult.errorMessage);
    }
    const parsed = this.parser.parse(fetchResult.source, 'url', fetchResult.sourceUrl);
    if (!parsed.valid || parsed.candidate === undefined) {
      return this.fail(this.resolveParseError(parsed, resolveAppResourceText($r('app.string.user_script_invalid_format'))), parsed.warnings);
    }
    const existing = this.findDirectInstallReplacement(parsed.candidate);
    return this.commitCandidate(parsed.candidate, existing, entitlementContext, parsed.warnings);
  }

  canCheckUpdates(scriptId: string): boolean {
    const script = this.repository.findScript(scriptId.trim());
    return script !== undefined && this.updateService.canCheckUpdates(script);
  }

  async checkScriptUpdate(
    scriptId: string,
    checkedAt: number = Date.now(),
    entitlementContext: EntitlementContext = {
      dataScope: 'profile_persistent',
      privacyMode: 'regular',
      loggedIn: true
    }
  ): Promise<UserScriptUpdateResult> {
    await this.initializeMetadata();
    if (!this.canWriteDevicePreference(entitlementContext)) {
      return this.buildPolicyDeniedUpdateResult(scriptId, checkedAt);
    }
    const script = this.repository.findScript(scriptId.trim());
    if (script === undefined) {
      return this.buildMissingUpdateResult(scriptId, checkedAt);
    }
    const result = await this.updateService.checkScript(script, checkedAt);
    if (result.status !== 'unsupported') {
      await this.markScriptChecked(script, result.checkedAt);
    }
    return result;
  }

  async updateScript(
    scriptId: string,
    checkedAt: number = Date.now(),
    entitlementContext: EntitlementContext = {
      dataScope: 'profile_persistent',
      privacyMode: 'regular',
      loggedIn: true
    }
  ): Promise<UserScriptUpdateResult> {
    await this.initializeMetadata();
    if (!this.canWriteDevicePreference(entitlementContext)) {
      return this.buildPolicyDeniedUpdateResult(scriptId, checkedAt);
    }
    const script = this.repository.findScript(scriptId.trim());
    if (script === undefined) {
      return this.buildMissingUpdateResult(scriptId, checkedAt);
    }
    const result: UserScriptUpdatePackageResult = await this.updateService.prepareUpdate(script, checkedAt);
    if (result.candidate !== undefined) {
      const committed = await this.commitCandidate(
        result.candidate, script, entitlementContext, result.warnings, { checkedAt: result.checkedAt }
      );
      return this.updateCommitResult(result, committed);
    }
    if (result.status !== 'unsupported') {
      await this.markScriptChecked(script, result.checkedAt);
    }
    return result;
  }

  async setScriptEnabled(
    scriptId: string,
    enabled: boolean,
    entitlementContext: EntitlementContext = {
      dataScope: 'profile_persistent',
      privacyMode: 'regular',
      loggedIn: true
    }
  ): Promise<void> {
    this.ensureCanWriteDevicePreference(entitlementContext);
    await this.initializeMetadata();
    const state = this.repository.findScript(scriptId.trim());
    if (state === undefined) {
      return;
    }
    await this.saveExecutableInstalledState(setInstalledUserScriptEnabled(state, enabled, Date.now()), state);
    if (enabled && !state.enabled) {
      await this.clearRuntimeDiagnostics(state.id);
    }
  }

  async deleteScript(
    scriptId: string,
    entitlementContext: EntitlementContext = {
      dataScope: 'profile_persistent',
      privacyMode: 'regular',
      loggedIn: true
    }
  ): Promise<void> {
    this.ensureCanWriteDevicePreference(entitlementContext);
    await this.initializeMetadata();
    const normalizedId = scriptId.trim();
    await this.repository.deleteScript(normalizedId);
    await this.clearRuntimeDiagnostics(normalizedId);
  }

  private async clearRuntimeDiagnostics(scriptId: string): Promise<void> {
    try {
      await this.runtimeStateRepository?.deleteScriptState(scriptId);
    } catch (_error) {
      // The package is already committed. A diagnostics failure cannot undo it.
    }
  }

  private createUniqueBackupInstalledState(
    candidate: UserScriptPackageCandidate,
    dependencies: UserScriptMaterializedDependencies,
    restoredAt: number
  ): InstalledUserScriptState {
    let uniqueTimestamp = restoredAt;
    let state = createInstalledUserScriptState(candidate, dependencies, uniqueTimestamp);
    while (this.repository.findScript(state.id) !== undefined) {
      uniqueTimestamp += 1;
      state = createInstalledUserScriptState(candidate, dependencies, uniqueTimestamp);
    }
    return state;
  }

  private findInteractiveDuplicate(
    candidate: UserScriptPackageCandidate,
    existingScriptId: string
  ): InstalledUserScriptState | undefined {
    const normalizedExistingId = existingScriptId.trim();
    return this.identityService.findDuplicateScript(
      candidate,
      this.repository.listScripts(),
      normalizedExistingId
    );
  }

  private findDirectInstallReplacement(candidate: UserScriptPackageCandidate): InstalledUserScriptState | undefined {
    return this.identityService.findDuplicateScript(candidate, this.repository.listScripts());
  }

  private async commitCandidate(
    candidate: UserScriptPackageCandidate,
    existing: InstalledUserScriptState | undefined,
    entitlementContext: EntitlementContext,
    warnings: string[],
    options: UserScriptPackageCommitOptions = {}
  ): Promise<UserScriptPackageCommitResult> {
    if (!this.canWriteDevicePreference(entitlementContext)) {
      return this.fail(resolveAppResourceText($r('app.string.user_script_session_readonly')), warnings);
    }
    if (existing === undefined) {
      const decision = await this.membershipFeature.canUse(
        AIRA_FEATURE_USERSCRIPT_INSTALL,
        this.buildEntitlementContext(entitlementContext)
      );
      if (!decision.allowed) {
        return this.denied(decision, candidate, warnings);
      }
    }
    // An overwrite must not silently drop the remote update addresses: a local copy or a
    // marketplace re-install of a script that was first installed from a URL keeps future
    // update checks working when the new copy omits @updateURL/@downloadURL.
    const resolvedCandidate = existing === undefined || options.editingSource ?
      candidate : this.preserveRemoteUpdateUrls(candidate, existing);
    const materialized = options.editingSource && existing !== undefined &&
      this.dependenciesUnchanged(resolvedCandidate, existing) ?
      this.reuseDependencies(existing) : await this.dependencyFetchService.materialize(resolvedCandidate);
    const combinedWarnings = warnings.concat(materialized.warnings);
    const dependencyError = resolveUserScriptDependencyError(resolvedCandidate, materialized.dependencies);
    if (dependencyError.length > 0) {
      return this.fail(dependencyError, combinedWarnings);
    }
    const committedAt = Date.now();
    const nextState = existing === undefined ?
      createInstalledUserScriptState(resolvedCandidate, materialized.dependencies, committedAt) :
      replaceInstalledUserScriptPackage(
        resolvedCandidate,
        materialized.dependencies,
        existing,
        options.checkedAt ?? existing.lastCheckedAt,
        committedAt
      );
    await this.saveExecutableInstalledState(nextState, existing);
    if (existing !== undefined) {
      await this.clearRuntimeDiagnostics(nextState.id);
    }
    if (existing === undefined) {
      await this.membershipFeature.recordUsage(AIRA_FEATURE_USERSCRIPT_INSTALL);
    }
    const status: 'installed' | 'updated' = existing === undefined ? 'installed' : 'updated';
    return {
      status: status,
      scriptId: nextState.id,
      scriptName: nextState.name,
      warnings: combinedWarnings
    };
  }

  private dependenciesUnchanged(candidate: UserScriptPackageCandidate, installed: InstalledUserScriptState): boolean {
    return candidate.requireUrls.length === installed.requireUrls.length &&
      candidate.requireUrls.length === installed.requireSources.length &&
      candidate.requireUrls.every((url: string, index: number): boolean =>
        url === installed.requireUrls[index] && installed.requireSources[index].trim().length > 0) &&
      candidate.resourceDeclarations.length === installed.resources.length &&
      candidate.resourceDeclarations.every((resource: UserScriptResourceDeclaration, index: number): boolean =>
        resource.name === installed.resources[index].name && resource.url === installed.resources[index].url);
  }

  private reuseDependencies(installed: InstalledUserScriptState): UserScriptDependencyFetchResult {
    return {
      dependencies: { requireSources: installed.requireSources, resources: installed.resources },
      warnings: []
    };
  }

  private async saveExecutableInstalledState(
    state: InstalledUserScriptState,
    expected?: InstalledUserScriptState
  ): Promise<void> {
    if (state.enabled) {
      // Cold startup can skip all GM files while every package is disabled. Load
      // the existing commit authority before exposing a newly executable package;
      // never manufacture an empty value snapshot for an enable or install.
      await this.valueStore.initialize();
    }
    await this.repository.saveInstalledState(state, expected);
  }

  private preserveRemoteUpdateUrls(
    candidate: UserScriptPackageCandidate,
    installed: InstalledUserScriptState,
    original?: UserScriptPackageCandidate
  ): UserScriptPackageCandidate {
    const resolvedCandidate = cloneUserScriptPackageCandidate(candidate);
    if (resolvedCandidate.updateUrl.length === 0 && !original?.updateUrl) {
      resolvedCandidate.updateUrl = installed.updateUrl;
    }
    if (resolvedCandidate.downloadUrl.length === 0 && !original?.downloadUrl) {
      resolvedCandidate.downloadUrl = installed.downloadUrl;
    }
    return resolvedCandidate;
  }

  private buildEntitlementContext(context: EntitlementContext): EntitlementContext {
    return {
      dataScope: context.dataScope,
      privacyMode: context.privacyMode,
      loggedIn: context.loggedIn,
      currentUsage: this.repository.listScripts().length
    };
  }

  private ensureCanWriteDevicePreference(context: EntitlementContext): void {
    if (!this.canWriteDevicePreference(context)) {
      throw new Error(resolveAppResourceText($r('app.string.user_script_session_readonly')));
    }
  }

  private canWriteDevicePreference(context: EntitlementContext): boolean {
    return this.privacyEffectPolicy.decide({
      intent: 'settings_device_preference_write',
      requestingBoundary: this.profileBoundaryService.buildBoundary({
        dataScope: context.dataScope,
        privacyMode: context.privacyMode
      }),
      targetScope: 'device_preferences',
      targetIsClear: true
    }).outcome === 'allow';
  }

  private buildPolicyDeniedUpdateResult(scriptId: string, checkedAt: number): UserScriptUpdateResult {
    const script = this.repository.findScript(scriptId.trim());
    return {
      scriptId: script?.id ?? scriptId.trim(),
      scriptName: script?.name ?? resolveAppResourceText($r('app.string.user_script_generic_name')),
      status: 'failed',
      previousVersion: script?.version ?? '',
      nextVersion: '',
      checkedAt: checkedAt,
      message: resolveAppResourceText($r('app.string.user_script_session_readonly')),
      warnings: []
    };
  }

  private buildPreviewSuccess(
    parsed: UserScriptMetadataParseResult,
    duplicate: InstalledUserScriptState | undefined
  ): UserScriptPackagePreviewResult {
    if (parsed.candidate === undefined) {
      return this.buildPreviewFailure(parsed);
    }
    if (duplicate !== undefined) {
      return {
        status: 'duplicate',
        candidate: parsed.candidate,
        warnings: parsed.warnings,
        duplicate: this.buildDuplicateInfo(duplicate)
      };
    }
    return {
      status: 'ready',
      candidate: parsed.candidate,
      warnings: parsed.warnings
    };
  }

  private buildPreviewFailure(parsed: UserScriptMetadataParseResult): UserScriptPackageFailedPreviewResult {
    return {
      status: 'failed',
      warnings: parsed.warnings,
      errorMessage: this.resolveParseError(parsed, resolveAppResourceText($r('app.string.user_script_invalid_format')))
    };
  }

  private buildDuplicateInfo(record: InstalledUserScriptState): UserScriptPackageDuplicateInfo {
    return {
      scriptId: record.id,
      scriptName: record.name
    };
  }

  private denied(
    decision: EntitlementDecision,
    candidate: UserScriptPackageCandidate,
    warnings: string[]
  ): UserScriptPackageDeniedResult {
    return {
      status: 'denied',
      scriptId: '',
      scriptName: candidate.name,
      warnings: warnings,
      errorMessage: decision.message,
      entitlementDecision: decision
    };
  }

  private fail(message: string, warnings: string[] = []): UserScriptPackageFailureResult {
    return {
      status: 'failed',
      warnings: warnings,
      errorMessage: message
    };
  }

  private resolveParseError(parsed: UserScriptMetadataParseResult, fallback: string): string {
    return parsed.errorMessage.length > 0 ? parsed.errorMessage : fallback;
  }

  private buildMissingUpdateResult(scriptId: string, checkedAt: number): UserScriptUpdateResult {
    return {
      scriptId: scriptId,
      scriptName: '',
      status: 'failed',
      previousVersion: '',
      nextVersion: '',
      checkedAt: checkedAt,
      message: resolveAppResourceText($r('app.string.user_script_missing')),
      warnings: []
    };
  }

  private updateCommitResult(
    result: UserScriptUpdatePackageResult,
    committed: UserScriptPackageCommitResult
  ): UserScriptUpdateResult {
    const error = committed.status === 'failed' || committed.status === 'denied' ?
      committed.errorMessage : undefined;
    return {
      scriptId: result.scriptId,
      scriptName: result.scriptName,
      status: error === undefined ? 'updated' : 'failed',
      previousVersion: result.previousVersion,
      nextVersion: result.nextVersion,
      checkedAt: result.checkedAt,
      message: error ?? (result.nextVersion === result.previousVersion ?
        resolveAppResourceText($r('app.string.user_script_update_resources_refreshed')) :
        resolveAppResourceText($r('app.string.user_script_update_updated_to'), result.nextVersion)),
      warnings: committed.warnings
    };
  }

  private async markScriptChecked(state: InstalledUserScriptState, checkedAt: number): Promise<void> {
    const current = this.repository.findScript(state.id);
    if (current !== undefined && current.source === state.source) {
      await this.repository.saveInstalledState(markInstalledUserScriptChecked(current, checkedAt), current);
    }
  }
}
