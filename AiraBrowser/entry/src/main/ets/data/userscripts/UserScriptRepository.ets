import { preferences } from '@kit.ArkData';
import { UserScriptPackageStorage } from './UserScriptPackageStorage';
import { UserScriptValueStateStore } from './UserScriptValueStateStore';
import { AppRuntimeContext } from '../../app/runtime/AppRuntimeContext';
import { resolveAppResourceText } from '../../core/resources/AppResourceText';
import {
  cloneInstalledUserScriptState,
  InstalledUserScriptState,
  UserScriptGrant,
  UserScriptInstallSource,
  UserScriptResourceRecord,
  UserScriptRunAt,
  UserScriptSettings
} from '../../features/userscripts/UserScriptMetadataModels';
import { UserScriptCapabilityContractService } from '../../services/userscripts/UserScriptCapabilityContractService';
import { UserScriptIconService } from '../../services/userscripts/UserScriptIconService';

const PREFERENCES_NAME: string = 'aira_browser_userscripts';
const USER_SCRIPT_SETTINGS_KEY: string = 'user_script_settings';
const STARTUP_PREFERENCES_NAME: string = 'aira_browser_userscript_startup';
const STARTUP_HINT_KEY: string = 'user_script_startup_hint';
const STARTUP_HINT_SCHEMA_VERSION: number = 1;

interface UserScriptStartupHint {
  schemaVersion: number;
  hasEnabledScripts?: boolean;
}

export class UserScriptRepository {
  private readonly valueStore: UserScriptValueStateStore;
  private removingScriptId: string = '';
  private packageStorage: UserScriptPackageStorage = new UserScriptPackageStorage();
  private mutationQueue: Promise<void> = Promise.resolve();
  private capabilityContract: UserScriptCapabilityContractService = new UserScriptCapabilityContractService();
  private iconService: UserScriptIconService = new UserScriptIconService();
  private store?: preferences.Preferences;
  private storePromise?: Promise<preferences.Preferences>;
  private startupStore?: preferences.Preferences;
  private startupStorePromise?: Promise<preferences.Preferences>;
  private initializationPromise?: Promise<void>;
  private initialized: boolean = false;
  private packageRevision: number = 0;
  private settings: UserScriptSettings = {
    scripts: [],
    autoUpdateEnabled: false,
    updatedAt: 0
  };

  constructor(valueStore: UserScriptValueStateStore) {
    this.valueStore = valueStore;
  }

  isRemovingScript(scriptId: string): boolean {
    return this.removingScriptId === scriptId;
  }

  // Only committed package lists can validate a preview. Multiple writes in
  // one millisecond still represent distinct lists.
  getPackageRevision(): number {
    return this.initialized ? this.packageRevision : 0;
  }

  async initialize(): Promise<UserScriptSettings> {
    if (this.initialized) {
      return this.getSettings();
    }
    if (this.initializationPromise === undefined) {
      this.initializationPromise = this.loadSettings();
    }
    try {
      await this.initializationPromise;
    } catch (error) {
      this.initializationPromise = undefined;
      if (error instanceof Error) {
        throw error;
      }
      throw new Error('User script repository initialization failed.');
    }
    return this.getSettings();
  }

  async mayHaveEnabledScriptsAtStartup(): Promise<boolean> {
    if (this.initialized) {
      return this.settings.scripts.some((script: InstalledUserScriptState): boolean => script.enabled);
    }
    try {
      const store = await this.getStartupStore();
      const rawHint = String(store.getSync(STARTUP_HINT_KEY, ''));
      const hint = JSON.parse(rawHint) as UserScriptStartupHint;
      // This is only a skip-work cache. Missing, invalid, or interrupted writes must
      // fall back to the authoritative package metadata before any script is omitted.
      return hint === undefined || hint === null || hint.schemaVersion !== STARTUP_HINT_SCHEMA_VERSION ||
        hint.hasEnabledScripts !== false;
    } catch (_error) {
      return true;
    }
  }

  private async loadSettings(): Promise<void> {
    const store = await this.getStore();
    const rawSettings = String(store.getSync(USER_SCRIPT_SETTINGS_KEY, ''));
    if (rawSettings.trim().length === 0) {
      this.settings = this.normalizeSettings(undefined);
      await this.persistSettings(this.settings);
    } else {
      const loaded = await this.packageStorage.read(rawSettings,
        (id: string): Promise<boolean> => this.valueStore.recoverPackageRemoval(id),
        (serialized: string): void => this.writeIndex(store, serialized));
      this.validateSettings(loaded);
      this.settings = this.normalizeSettings(loaded);
      this.packageStorage.acceptLoaded(this.settings);
      if (this.packageStorage.usesSplitLayout()) {
        this.packageRevision += 1;
        await this.refreshStartupHint();
      } else {
        await this.persistSettings(this.settings);
      }
    }
    this.initialized = true;
  }

  getSettings(): UserScriptSettings {
    return {
      scripts: this.settings.scripts.map((script: InstalledUserScriptState) => cloneInstalledUserScriptState(script)),
      autoUpdateEnabled: this.settings.autoUpdateEnabled === true,
      updatedAt: this.settings.updatedAt
    };
  }

  listScripts(): InstalledUserScriptState[] {
    return this.getSettings().scripts;
  }

  findScript(scriptId: string): InstalledUserScriptState | undefined {
    const record = this.settings.scripts.find((script: InstalledUserScriptState) => script.id === scriptId);
    return record === undefined ? undefined : cloneInstalledUserScriptState(record);
  }

  async saveInstalledState(
    state: InstalledUserScriptState,
    expected?: InstalledUserScriptState
  ): Promise<UserScriptSettings> {
    await this.initialize();
    return this.enqueueMutation(async (): Promise<UserScriptSettings> => {
      const now = Date.now();
      const nextState = cloneInstalledUserScriptState(state);
      if (expected !== undefined) {
        // Downloads, dependency resolution and GM initialization can span an edit
        // in another window. Check inside the queue, just before writing the index.
        const current = this.settings.scripts.find((script: InstalledUserScriptState) => script.id === state.id);
        if (current === undefined || current.source !== expected.source || current.updatedAt !== expected.updatedAt) {
          throw new Error(resolveAppResourceText($r('app.string.user_script_edit_stale')));
        }
        nextState.lastCheckedAt = Math.max(current.lastCheckedAt, nextState.lastCheckedAt);
      }
      const nextScripts = this.settings.scripts
        .filter((script: InstalledUserScriptState) => script.id !== nextState.id)
        .concat(nextState)
        .sort((left: InstalledUserScriptState, right: InstalledUserScriptState) => left.createdAt - right.createdAt);
      return this.persistSettings({
        scripts: nextScripts,
        autoUpdateEnabled: this.settings.autoUpdateEnabled,
        updatedAt: now
      });
    });
  }

  async setAutoUpdateEnabled(enabled: boolean): Promise<UserScriptSettings> {
    await this.initialize();
    return this.enqueueMutation(async (): Promise<UserScriptSettings> => {
      if (this.settings.autoUpdateEnabled === enabled) {
        return this.getSettings();
      }
      return this.persistSettings({
        scripts: this.settings.scripts.map((script: InstalledUserScriptState) => cloneInstalledUserScriptState(script)),
        autoUpdateEnabled: enabled,
        updatedAt: Date.now()
      });
    });
  }

  async deleteScript(scriptId: string): Promise<UserScriptSettings> {
    await this.initialize();
    return this.enqueueMutation(async (): Promise<UserScriptSettings> => {
      if (!this.settings.scripts.some((script: InstalledUserScriptState): boolean => script.id === scriptId)) {
        return this.getSettings();
      }
      await this.valueStore.initialize();
      const store = await this.getStore();
      const startup = await this.getStartupStore();
      const next: UserScriptSettings = {
        scripts: this.settings.scripts.filter((script: InstalledUserScriptState) => script.id !== scriptId),
        autoUpdateEnabled: this.settings.autoUpdateEnabled,
        updatedAt: Date.now()
      };
      const intent = await this.packageStorage.prepare(this.settings, scriptId);
      const prepared = await this.packageStorage.prepare(next);
      const previous = String(store.getSync(USER_SCRIPT_SETTINGS_KEY, ''));
      this.writeStartupHint(startup);
      // Until the manifest acknowledges removal, the old package and its payload
      // are recoverable. The intent also makes a crash after that ACK replayable.
      this.writeIndex(store, intent.serialized);
      this.removingScriptId = scriptId;
      try {
        await this.valueStore.deletePackageValues(scriptId);
      } catch (error) {
        this.writeIndex(store, previous);
        if (error instanceof Error) {
          throw error;
        }
        throw new Error('userscript-value-deletion-failed');
      } finally {
        this.removingScriptId = '';
      }
      try {
        this.writeIndex(store, prepared.serialized);
      } catch (_error) {
        // The manifest is already committed. The durable intent is equivalent
        // to the new index and will be folded into it on reopen or next write.
      }
      this.packageStorage.acceptCommitted(prepared);
      this.settings = next;
      this.packageRevision += 1;
      await this.refreshStartupHint();
      return this.getSettings();
    });
  }

  private enqueueMutation(operation: () => Promise<UserScriptSettings>): Promise<UserScriptSettings> {
    const result = this.mutationQueue.then(operation);
    this.mutationQueue = result.then((): void => {}, (): void => {});
    return result;
  }

  private normalizeSettings(value: UserScriptSettings | undefined): UserScriptSettings {
    return {
      scripts: this.normalizeScripts(value?.scripts ?? []),
      autoUpdateEnabled: value?.autoUpdateEnabled === true,
      updatedAt: this.normalizeTimestamp(value?.updatedAt)
    };
  }

  private normalizeScripts(values: InstalledUserScriptState[]): InstalledUserScriptState[] {
    const results: InstalledUserScriptState[] = [];
    values.forEach((value: InstalledUserScriptState) => {
      const runAt: UserScriptRunAt = this.normalizeRunAt(value.runAt);
      const installSource: UserScriptInstallSource = value.installSource === 'url' ||
        value.installSource === 'file' ||
        value.installSource === 'gallery' ? value.installSource : 'paste';
      const grants: UserScriptGrant[] = this.normalizeGrants(value.grants);
      const record: InstalledUserScriptState = {
        id: String(value.id ?? '').trim(),
        name: String(value.name ?? '').trim(),
        namespace: String(value.namespace ?? '').trim(),
        version: String(value.version ?? '').trim(),
        description: String(value.description ?? '').trim(),
        iconUrl: this.normalizeIconUrl(value),
        source: String(value.source ?? ''),
        sourceUrl: String(value.sourceUrl ?? '').trim(),
        updateUrl: String(value.updateUrl ?? '').trim(),
        downloadUrl: String(value.downloadUrl ?? '').trim(),
        enabled: value.enabled !== false,
        matches: this.normalizeStringList(value.matches),
        includes: this.normalizeStringList(value.includes),
        excludeMatches: this.normalizeStringList(value.excludeMatches),
        excludes: this.normalizeStringList(value.excludes),
        grants: grants,
        requireUrls: this.normalizeStringList(value.requireUrls),
        requireSources: this.normalizeStringList(value.requireSources),
        resources: this.normalizeResources(value.resources),
        connectRules: this.normalizeStringList(value.connectRules),
        noframes: value.noframes === true,
        runAt: runAt,
        installSource: installSource,
        createdAt: this.normalizeTimestamp(value.createdAt),
        updatedAt: this.normalizeTimestamp(value.updatedAt),
        lastCheckedAt: this.normalizeTimestamp(value.lastCheckedAt)
      };
      const pendingUrlRecovery = record.installSource === 'url' &&
        record.enabled === false &&
        (record.sourceUrl.length > 0 || record.updateUrl.length > 0 || record.downloadUrl.length > 0);
      if (record.id.length > 0 && record.name.length > 0 && (record.source.length > 0 || pendingUrlRecovery)) {
        results.push(record);
      }
    });
    return results;
  }

  private normalizeGrants(value: UserScriptGrant[] | undefined): UserScriptGrant[] {
    if (!Array.isArray(value)) {
      return ['none'];
    }
    return this.capabilityContract.normalizeGrants(value);
  }

  private normalizeRunAt(value: UserScriptRunAt | string | undefined): UserScriptRunAt {
    if (value === 'document-start' ||
      value === 'document-idle' ||
      value === 'main-menu' ||
      value === 'tool-menu' ||
      value === 'context-menu') {
      return value;
    }
    return 'document-end';
  }

  private normalizeResources(value: UserScriptResourceRecord[] | undefined): UserScriptResourceRecord[] {
    if (!Array.isArray(value)) {
      return [];
    }
    const results: UserScriptResourceRecord[] = [];
    value.forEach((resource: UserScriptResourceRecord) => {
      const record: UserScriptResourceRecord = {
        name: String(resource.name ?? '').trim(),
        url: String(resource.url ?? '').trim(),
        text: String(resource.text ?? ''),
        mimeType: String(resource.mimeType ?? '').trim(),
        contentBase64: typeof resource.contentBase64 === 'string' ? resource.contentBase64.trim() : undefined
      };
      if (record.name.length > 0 && record.url.length > 0) {
        results.push(record);
      }
    });
    return results;
  }

  private normalizeStringList(value: string[] | undefined): string[] {
    if (!Array.isArray(value)) {
      return [];
    }
    return value.map((item: string) => String(item ?? '').trim()).filter((item: string) => item.length > 0);
  }

  private validateSettings(parsed: UserScriptSettings): void {
    if (parsed === undefined || parsed === null || !Array.isArray(parsed.scripts) ||
      (parsed.autoUpdateEnabled !== undefined && typeof parsed.autoUpdateEnabled !== 'boolean') ||
      !this.isValidNonNegativeNumber(parsed.updatedAt)) {
      throw new Error('userscript-metadata-invalid-state: invalid-settings-shape');
    }
    const seenScriptIds: string[] = [];
    parsed.scripts.forEach((record: InstalledUserScriptState) => {
      this.validateScriptRecord(record, seenScriptIds);
      seenScriptIds.push(record.id.trim());
    });
  }

  private validateScriptRecord(record: InstalledUserScriptState, seenScriptIds: string[]): void {
    if (record === undefined || record === null ||
      typeof record.id !== 'string' || record.id.trim().length === 0 ||
      seenScriptIds.includes(record.id.trim()) ||
      typeof record.name !== 'string' || record.name.trim().length === 0 ||
      typeof record.namespace !== 'string' ||
      typeof record.version !== 'string' ||
      typeof record.description !== 'string' ||
      (record.iconUrl !== undefined && typeof record.iconUrl !== 'string') ||
      typeof record.source !== 'string' ||
      typeof record.sourceUrl !== 'string' ||
      typeof record.updateUrl !== 'string' ||
      typeof record.downloadUrl !== 'string' ||
      typeof record.enabled !== 'boolean' ||
      !this.isValidStringList(record.matches) ||
      !this.isValidStringList(record.includes) ||
      !this.isValidOptionalStringList(record.excludeMatches) ||
      !this.isValidStringList(record.excludes) ||
      !this.isValidGrantList(record.grants) ||
      !this.isValidOptionalStringList(record.requireUrls) ||
      !this.isValidOptionalStringList(record.requireSources) ||
      !this.isValidOptionalResourceList(record.resources) ||
      !this.isValidOptionalStringList(record.connectRules) ||
      (record.noframes !== undefined && typeof record.noframes !== 'boolean') ||
      !this.isValidRunAt(record.runAt) ||
      !this.isValidInstallSource(record.installSource) ||
      !this.isValidNonNegativeNumber(record.createdAt) ||
      !this.isValidNonNegativeNumber(record.updatedAt) ||
      !this.isValidNonNegativeNumber(record.lastCheckedAt)) {
      throw new Error('userscript-metadata-invalid-state: invalid-script-record');
    }
    const pendingUrlRecovery = record.installSource === 'url' &&
      record.enabled === false &&
      (record.sourceUrl.trim().length > 0 ||
        record.updateUrl.trim().length > 0 ||
        record.downloadUrl.trim().length > 0);
    if (record.source.length === 0 && !pendingUrlRecovery) {
      throw new Error('userscript-metadata-invalid-state: invalid-script-record');
    }
  }

  private isValidStringList(value: string[] | undefined): boolean {
    if (!Array.isArray(value)) {
      return false;
    }
    return value.every((item: string) => typeof item === 'string' && item.trim().length > 0);
  }

  private isValidOptionalStringList(value: string[] | undefined): boolean {
    return value === undefined || this.isValidStringList(value);
  }

  private isValidGrantList(value: UserScriptGrant[] | undefined): boolean {
    if (!Array.isArray(value) || value.length === 0) {
      return false;
    }
    const seenGrants: UserScriptGrant[] = [];
    return value.every((grant: UserScriptGrant) => {
      if (typeof grant !== 'string' || this.capabilityContract.normalizeGrant(grant) !== grant ||
        seenGrants.includes(grant)) {
        return false;
      }
      seenGrants.push(grant);
      return true;
    });
  }

  private isValidOptionalResourceList(value: UserScriptResourceRecord[] | undefined): boolean {
    if (value === undefined) {
      return true;
    }
    if (!Array.isArray(value)) {
      return false;
    }
    return value.every((resource: UserScriptResourceRecord) => {
      return resource !== undefined && resource !== null &&
        typeof resource.name === 'string' && resource.name.trim().length > 0 &&
        typeof resource.url === 'string' && resource.url.trim().length > 0 &&
        typeof resource.text === 'string' &&
        typeof resource.mimeType === 'string' &&
        (resource.contentBase64 === undefined || typeof resource.contentBase64 === 'string');
    });
  }

  private isValidRunAt(value: UserScriptRunAt | string | undefined): boolean {
    return value === 'document-start' ||
      value === 'document-idle' ||
      value === 'document-end' ||
      value === 'main-menu' ||
      value === 'tool-menu' ||
      value === 'context-menu';
  }

  private isValidInstallSource(value: string | undefined): boolean {
    return value === 'paste' || value === 'url' || value === 'file' || value === 'gallery';
  }

  private isValidNonNegativeNumber(value: number | undefined): boolean {
    return typeof value === 'number' && Number.isFinite(value) && value >= 0;
  }

  private async persistSettings(settings: UserScriptSettings): Promise<UserScriptSettings> {
    const nextSettings = this.normalizeSettings(settings);
    const store = await this.getStore();
    const startupStore = await this.getStartupStore();
    // Invalidate and durably flush before changing the authoritative payload. A
    // process exit between the two stores can only cause extra work, never hide an
    // enabled script behind an old all-disabled hint.
    this.writeStartupHint(startupStore);
    const prepared = await this.packageStorage.prepare(nextSettings);
    this.writeIndex(store, prepared.serialized);
    this.packageStorage.acceptCommitted(prepared);
    this.settings = nextSettings;
    this.packageRevision += 1;
    try {
      this.writeStartupHint(startupStore, nextSettings);
    } catch (_error) {
      // The payload is already committed and the durable hint remains unknown.
    }
    return this.getSettings();
  }

  private writeIndex(store: preferences.Preferences, serialized: string): void {
    const previous = String(store.getSync(USER_SCRIPT_SETTINGS_KEY, ''));
    try {
      store.putSync(USER_SCRIPT_SETTINGS_KEY, serialized);
      store.flushSync();
    } catch (error) {
      // Roll back the cached put as well as the in-memory package list.
      store.putSync(USER_SCRIPT_SETTINGS_KEY, previous);
      if (error instanceof Error) {
        throw error;
      }
      throw new Error('User script package index persistence failed.');
    }
  }

  private async refreshStartupHint(): Promise<void> {
    try {
      this.writeStartupHint(await this.getStartupStore(), this.settings);
    } catch (_error) {
      // An unavailable optimization cache must not make existing packages unreadable.
    }
  }

  private writeStartupHint(store: preferences.Preferences, settings?: UserScriptSettings): void {
    const hint: UserScriptStartupHint = { schemaVersion: STARTUP_HINT_SCHEMA_VERSION };
    if (settings !== undefined) {
      hint.hasEnabledScripts = settings.scripts.some((script: InstalledUserScriptState): boolean => script.enabled);
    }
    store.putSync(STARTUP_HINT_KEY, JSON.stringify(hint));
    store.flushSync();
  }

  private normalizeTimestamp(value: number | undefined): number {
    return typeof value === 'number' && value > 0 ? value : 0;
  }

  private normalizeIconUrl(value: InstalledUserScriptState): string {
    const iconUrl = String(value.iconUrl ?? '').trim();
    if (iconUrl.length > 0) {
      return this.iconService.resolveIconUrl(iconUrl, String(value.sourceUrl ?? ''));
    }
    const existing = this.settings.scripts.find((script: InstalledUserScriptState): boolean => script.id === value.id);
    if (existing !== undefined && existing.iconUrl === '' &&
      existing.source === value.source && existing.sourceUrl === value.sourceUrl) {
      return existing.iconUrl;
    }
    return this.iconService.recoverIconUrl(String(value.source ?? ''), String(value.sourceUrl ?? ''));
  }

  private async getStore(): Promise<preferences.Preferences> {
    if (this.store !== undefined) {
      return this.store;
    }
    if (this.storePromise === undefined) {
      this.storePromise = preferences.getPreferences(AppRuntimeContext.getApplicationContext(), PREFERENCES_NAME)
        .then((store: preferences.Preferences) => {
          this.store = store;
          return store;
        });
    }
    return this.storePromise;
  }

  private async getStartupStore(): Promise<preferences.Preferences> {
    if (this.startupStore !== undefined) {
      return this.startupStore;
    }
    if (this.startupStorePromise === undefined) {
      this.startupStorePromise = preferences.getPreferences(AppRuntimeContext.getApplicationContext(), STARTUP_PREFERENCES_NAME)
        .then((store: preferences.Preferences) => {
          this.startupStore = store;
          return store;
        });
    }
    try {
      return await this.startupStorePromise;
    } catch (error) {
      this.startupStorePromise = undefined;
      if (error instanceof Error) {
        throw error;
      }
      throw new Error('User script startup hint initialization failed.');
    }
  }
}
