#!/usr/bin/env node
// Exercise the real ArkTS snapshot builder, repositories and preferences decoder in memory.
'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { test } = require('node:test');
const vm = require('node:vm');
const ts = require('./lib/deveco-typescript.cjs');
const root = path.resolve(__dirname, '../AiraBrowser/entry/src/main/ets');
const modules = new Map();
const revisions = [];
const preferences = {};
const jobs = [];
const journalRecords = new WeakMap();
const journal = {
  async peek(settings, kind, domain) {
    return journalRecords.get(settings)?.get(kind + ':' + domain);
  },
  async open(settings, kind, domain) {
    if (!journalRecords.has(settings)) journalRecords.set(settings, new Map());
    const records = journalRecords.get(settings);
    const key = kind + ':' + domain;
    const previous = records.get(key);
    if (!previous) records.set(key, { stage: 'reading', detail: '' });
    return {
      previous,
      async mark(stage, detail = '') {
        assert.ok(Buffer.byteLength(detail) <= 128 * 1024);
        assert.ok(!/searchTerms|customEngines|site_permissions|credentialId|books\.test/.test(detail));
        records.set(key, { stage, detail });
      },
      async complete() { records.delete(key); }
    };
  }
};
let rejectWorker = false;
const taskpool = {
  Priority: { LOW: 2 },
  Task: class {
    constructor(name, worker, ...args) { Object.assign(this, { name, worker, args }); }
  },
  async execute(task, priority) {
    assert.equal(priority, taskpool.Priority.LOW);
    if (rejectWorker) throw new Error('TaskPool transfer unavailable');
    const args = structuredClone(task.args);
    jobs.push({ name: task.name, args });
    return structuredClone(task.worker(...args));
  }
};
function load(relative) {
  if (modules.has(relative)) return modules.get(relative);
  const filename = path.join(root, relative + '.ets');
  const source = ts.transpileModule(fs.readFileSync(filename, 'utf8'), {
    compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 }
  }).outputText;
  const exports = {};
  vm.runInNewContext(source, {
    exports, $r: id => id, setTimeout, clearTimeout, Error, SyntaxError, JSON,
    AppStorage: { get: () => revisions.length, setOrCreate: key => revisions.push(key) },
    require(id) {
      if (id.endsWith('/BrowserRecentlyClosedTabsService')) return {};
      if (id.endsWith('/ChangelogContentService')) return { ChangelogContentService: class {} };
      if (/\/(WebdavPersonalizationSyncStore|HuaweiSpacePersonalizationSyncStore|AiraCloudPersonalizationRemoteStore)$/.test(id)) return {};
      if (id.endsWith('/AiraDistributionCapabilityOwner')) return { AIRA_DISTRIBUTION_CAPABILITY_OWNER: { isAvailable: () => true } };
      if (id.endsWith('/AiraPersonalServerInstanceService')) return { AIRA_PERSONAL_SERVER_INSTANCE_SERVICE: { requireConfigured() {} } };
      if (id.endsWith('/SyncRecoveryJournal')) return { sharedSyncRecoveryJournal: journal };
      if (id.endsWith('/AiraSyncJankProbe')) return { AiraSyncJankProbe: {
        measure: (_, work) => work(), markExtra() {}, endExtra() {}, beginStage() {}, endStage() {}
      } };
      if (id === '@kit.PerformanceAnalysisKit') return { hilog: { info() {}, warn() {}, error() {} } };
      if (id.endsWith('/ReadingAppearancePreferencesRepository')) {
        return { sharedReadingAppearancePreferencesRepository: { load: async defaults => defaults } };
      }
      if (id === '@ohos.url') return { default: { URL: { parseURL: value => new URL(value) } } };
      if (id === '@kit.ArkTS') return { taskpool, util: {
        TextEncoder: { create: () => ({ encodeInto: text => Buffer.from(text) }) },
        Base64Helper: class { encodeToStringSync(bytes) { return bytes.toString('base64'); } }
      } };
      if (id === '@kit.CryptoArchitectureKit') return { cryptoFramework: { createMd() {
        const hash = require('node:crypto').createHash('sha256');
        return { updateSync({ data }) { hash.update(data); }, digestSync() { return { data: hash.digest() }; } };
      } } };
      if (id === '@kit.ArkData') return { preferences };
      if (id.endsWith('/AppRuntimeContext')) return { AppRuntimeContext: { getApplicationContext() {} } };
      if (id === '@kit.NetworkKit') return {};
      assert.ok(id.startsWith('.'), id);
      return load(path.posix.normalize(path.posix.join(path.posix.dirname(relative), id)));
    }
  }, { filename });
  modules.set(relative, exports);
  return exports;
}
const { PreferencesRepository } = load('data/preferences/PreferencesRepository');
const { ArkPreferencesStorageAdapter } = load('data/preferences/ArkPreferencesStorageAdapter');
const { SearchEngineRepository } = load('data/search/SearchEngineRepository');
const { PersonalizationSyncSnapshotService } = load('services/sync/PersonalizationSyncSnapshotService');
const { PERSONALIZATION_SYNC_ITEM_IDS } = load('common/models/PersonalizationSyncModels');

function fixture(theme = 'dark') {
  const origins = Array.from({ length: 64 }, (_, index) => {
    const displayHost = 'site' + index + '.example.test';
    const origin = 'https://' + displayHost;
    return { displayHost, origin, primaryOrigin: origin, siteKey: displayHost };
  });
  const values = new Map([['theme_mode', theme], ['site_permissions', JSON.stringify(origins)]]);
  const reads = [];
  const store = {
    getSync(key, fallback) { reads.push(key); return values.get(key) ?? fallback; },
    putSync(key, value) { values.set(key, value); }, flushSync() {}, async flush() {}
  };
  const adapter = new ArkPreferencesStorageAdapter();
  adapter.store = store;
  const prefs = new PreferencesRepository(adapter);
  const search = new SearchEngineRepository();
  search.store = store;
  const idle = { async initialize() {}, getSettings: () => ({}) };
  const service = new PersonalizationSyncSnapshotService({
    preferencesRepository: prefs, searchEngineRepository: search,
    homePagePresentationSettingsRepository: idle, customHomepageRepository: idle, wallpaperRepository: idle,
    activityRepository: { ...idle, async ensureAccountScope() {}, getState: () => ({ g2VisibleHistorySeedPrepared: true }) }
  });
  function snapshot(account = 'first', enabled = ['core_preferences', 'search']) {
    return service.buildLocalSnapshot('device', {
      lastSyncAt: 1, sections: [], deletions: [],
      items: PERSONALIZATION_SYNC_ITEM_IDS.map(id => ({ id, enabled: enabled.includes(id) }))
    }, 1000, account);
  }
  function reset() { reads.length = revisions.length = 0; }
  return { adapter, prefs, search, service, store, values, reads, snapshot, reset };
}

test('page color sync preserves explicit false and older snapshots leave the local switch alone', async () => {
  const f = fixture();
  await f.prefs.initialize();
  await f.prefs.updateToolbarPageColorEnabled(false);
  const core = (await f.snapshot()).sections.core_preferences.payload;
  assert.equal(f.service.sanitizeCorePreferencesPayload(core).appearance.toolbarPageColorEnabled, false);
  await f.service.applyCorePreferences({ appearance: { toolbarChromeStyle: 'dock' } });
  assert.equal(f.prefs.getPreferences().appearance.toolbarPageColorEnabled, false);
  await f.service.applyCorePreferences({ appearance: { toolbarPageColorEnabled: true } });
  assert.equal(f.prefs.getPreferences().appearance.toolbarPageColorEnabled, true);
  assert.equal(f.prefs.getPreferences().appearance.toolbarChromeStyle, 'dock');
});

test('cold concurrent snapshots share one preferences decode and one search read', async () => {
  const f = fixture();
  const snapshots = await Promise.all([f.snapshot(), f.snapshot()]);
  for (const s of snapshots) assert.equal(s.sections.core_preferences.payload.themeMode, 'dark');
  assert.equal(f.reads.filter(key => key === 'site_permissions').length, 1);
  assert.equal(f.reads.filter(key => key === 'search_engine_settings').length, 1);
});

test('a warm sync reads current edits without rereading the store or publishing a search revision', async () => {
  const f = fixture();
  await f.prefs.initialize();
  await f.search.initialize(f.prefs.getPreferences().searchEngineId);
  await f.prefs.updateThemeMode('light');
  await f.search.setDefaultEngine('google');
  f.reset();
  const first = await f.snapshot();
  const next = await f.snapshot('other-provider');
  for (const s of [first, next]) {
    assert.equal(s.sections.core_preferences.payload.themeMode, 'light');
    assert.equal(s.sections.search.payload.settings.defaultSearchEngineId, 'google');
  }
  assert.deepEqual(f.reads, []);
  assert.deepEqual(revisions, []);
});

test('an explicit refresh still reloads storage while repositories stay isolated', async () => {
  const first = fixture('dark');
  const second = fixture('light');
  await first.snapshot();
  first.values.set('theme_mode', 'system');
  await first.prefs.initialize();
  await first.search.initialize();
  assert.equal((await first.snapshot()).sections.core_preferences.payload.themeMode, 'system');
  assert.equal((await second.snapshot()).sections.core_preferences.payload.themeMode, 'light');
  for (const key of ['site_permissions', 'search_engine_settings']) {
    assert.equal(first.reads.filter(value => value === key).length, 2, key);
    assert.equal(second.reads.filter(value => value === key).length, 1, key);
  }
});

test('a failed cold read is retried, and disabled sections do not touch preferences or search', async () => {
  const f = fixture();
  await f.snapshot('first', []);
  assert.deepEqual(f.reads, []);
  for (const key of ['site_permissions', 'search_engine_settings']) {
    const get = f.store.getSync;
    f.store.getSync = (name, fallback) => {
      if (name === key) throw new Error('transient read');
      return get(name, fallback);
    };
    await assert.rejects(f.snapshot(), /transient read/);
    f.store.getSync = get;
  }
  const result = await f.snapshot();
  assert.equal(result.sections.core_preferences.payload.themeMode, 'dark');
  assert.equal(f.reads.filter(value => value === 'site_permissions').length, 1);
});

test('applying a remote section uses live repositories and the next snapshot sees applied state', async () => {
  const f = fixture();
  await f.snapshot();
  f.reset();
  await f.service.applySection('core_preferences', { payload: { themeMode: 'light' } }, 'device', 'first');
  const result = await f.snapshot('other-provider');
  assert.equal(result.sections.core_preferences.payload.themeMode, 'light');
  assert.deepEqual(f.reads, []);
});

test('a sync joins an in-flight explicit refresh and does not roll back a concurrent preference edit', async () => {
  const f = fixture();
  await f.snapshot();
  f.reset();
  let release, reached;
  const held = new Promise(resolve => { release = resolve; });
  const reading = new Promise(resolve => { reached = resolve; });
  const original = f.adapter.readSitePermissionSettings.bind(f.adapter);
  f.adapter.readSitePermissionSettings = async () => { reached(); await held; return original(); };
  const refresh = f.prefs.initialize();
  await reading;
  const snapshot = f.snapshot();
  await f.prefs.updateThemeMode('light');
  release();
  await refresh;
  assert.equal((await snapshot).sections.core_preferences.payload.themeMode, 'light');
  assert.equal(f.prefs.getPreferences().themeMode, 'light');
  assert.equal(f.reads.filter(key => key === 'site_permissions').length, 1);
});

test('a store-open failure does not poison future sync preparation', async () => {
  const f = fixture();
  f.adapter.store = f.search.store = undefined;
  const attempted = new Set();
  preferences.getPreferences = async (_, name) => {
    if (attempted.has(name)) return f.store;
    attempted.add(name);
    throw new Error('transient open');
  };
  await assert.rejects(f.snapshot(), /transient open/);
  await assert.rejects(f.snapshot(), /transient open/);
  assert.equal((await f.snapshot()).sections.core_preferences.payload.themeMode, 'dark');
  assert.equal(attempted.size, 2);
});

test('switching provider preserves a live search engine while ordinary sync honors its deletion', async () => {
  const f = fixture();
  await f.snapshot();
  await f.search.saveCustomEngine(undefined, 'example', 'https://example.test/q={searchTerms}');
  f.reset();
  const local = (await f.snapshot()).sections.search;
  const engine = local.payload.settings.customEngines[0];
  const remote = structuredClone(local);
  remote.payload.settings.customEngines = [];
  remote.payload.tombstones = [{ id: engine.id, deletedAt: engine.updatedAt + 1 }];
  const switched = f.service.mergeConcurrentSection('search', local, remote, 'provider-switch');
  const ordinary = f.service.mergeConcurrentSection('search', local, remote);
  assert.equal(switched.payload.settings.customEngines[0].id, engine.id);
  assert.equal(switched.payload.tombstones.length, 0);
  assert.equal(ordinary.payload.settings.customEngines.length, 0);
  await f.service.applySection('search', switched, 'device', 'first');
  assert.equal((await f.snapshot()).sections.search.payload.settings.customEngines[0].id, engine.id);
  await f.service.applySection('search', ordinary, 'device', 'first');
  assert.equal((await f.snapshot()).sections.search.payload.settings.customEngines.length, 0);
  assert.deepEqual(f.reads, []);
});

test('large collection merges index each ID once and keep the original first-match and deletion rules', () => {
  const { PersonalizationSyncCollectionMergeService } = load('services/sync/PersonalizationSyncCollectionMergeService');
  const service = new PersonalizationSyncCollectionMergeService();
  const rows = Array.from({ length: 10000 }, (_, n) => ({ id: String(n), time: n + 1 }));
  const other = [{ id: ' 4 ', time: 900 }, { id: 'new', time: 50 }, { id: 'new', time: 60 }];
  const markers = [{ id: '3', deletedAt: 2 }, { id: '4', deletedAt: 900 }, { id: 'gone', deletedAt: 99 }];
  const remote = [{ id: ' 3 ', deletedAt: 99 }, { id: 'gone', deletedAt: 0 }];
  for (const intent of ['ordinary', 'provider-switch']) {
    let lookups = 0;
    const result = service.merge(rows, other, markers, remote, item => { lookups++; return item.id; }, item => item.time, intent);
    assert.equal(lookups, rows.length + other.length);
    const switched = intent === 'provider-switch';
    assert.equal(result.items.length, switched ? 10001 : 9999);
    assert.equal(result.items.at(-1).time, 50);
    if (switched) assert.equal(result.items[4].time, 5);
    assert.deepEqual(structuredClone(result.tombstones), switched ? [markers[2]] :
      [{ id: '3', deletedAt: 99 }, markers[1], markers[2]]);
  }
});

test('one head at a time, off-thread merge, confirmation, validation and local fallback agree', async () => {
  const { PersonalizationSyncComputeExecutor } = load('services/sync/PersonalizationSyncComputeExecutor');
  const { AiraSyncSnapshotJson } = load('services/sync/AiraSyncSnapshotJson');
  const executor = new PersonalizationSyncComputeExecutor();
  const f = fixture();
  await f.snapshot();
  await f.search.saveCustomEngine(undefined, 'example', 'https://example.test/q={searchTerms}');
  const local = await f.snapshot();
  const remote = structuredClone(local);
  const engine = remote.sections.search.payload.settings.customEngines.pop();
  remote.sections.search.payload.tombstones = Array.from({ length: 2000 }, (_, i) => ({
    id: i === 0 ? engine.id : 'deleted-' + i, deletedAt: engine.updatedAt + 1
  }));
  const wire = JSON.stringify(remote);
  const config = { items: PERSONALIZATION_SYNC_ITEM_IDS.map(id => ({ id, enabled: local.sections[id].enabled, updatedAt: 1 })),
    sections: [{ id: 'search', checksum: 'private-baseline' }], deletions: [] };
  jobs.length = 0;
  assert.deepEqual(await AiraSyncSnapshotJson.parse(wire), JSON.parse(wire));
  assert.equal(await AiraSyncSnapshotJson.stringify(remote), wire);
  await assert.rejects(AiraSyncSnapshotJson.parse(wire.slice(0, -1)), SyntaxError);
  await executor.validate(remote, 'fixture');
  const switched = await executor.mergeSnapshots(local, remote, config, true, 'provider-switch');
  const ordinary = await executor.mergeSnapshots(local, remote, config);
  assert.equal(switched.snapshot.sections.search.payload.settings.customEngines.length, 1);
  assert.equal(ordinary.snapshot.sections.search.payload.settings.customEngines.length, 0);
  assert.equal(ordinary.snapshot.checksum, JSON.stringify(ordinary.snapshot.sections));
  assert.deepEqual(await executor.buildLocalApplyItemIds(local, ordinary.snapshot, config), ['search']);
  assert.ok(await executor.sectionsExactlyEqual(ordinary.snapshot, ordinary.snapshot));
  const changed = structuredClone(ordinary.snapshot);
  changed.sections.search.updatedAt++;
  assert.equal(await executor.sectionsExactlyEqual(changed, ordinary.snapshot), false);
  assert.deepEqual((await executor.mergeSnapshots(local, null, config)).snapshot, await executor.project(local));
  const malformed = structuredClone(local);
  delete malformed.sections.search;
  await assert.rejects(executor.validate(malformed, 'fixture'), /快照内容不完整/);
  for (const name of ['merge', 'validate', 'project', 'compare', 'confirm']) {
    const tasks = jobs.filter(job => job.name === 'aira-personalization-' + name);
    assert.ok(tasks.length > 0, name);
    for (const task of tasks) {
      assert.ok(!JSON.stringify(task.args).includes('private-baseline'));
      assert.ok(!('checksum' in task.args[0]));
    }
  }
  for (const name of ['decode', 'encode']) assert.ok(jobs.some(job => job.name === 'aira-sync-json-' + name));
  rejectWorker = true;
  try {
    assert.deepEqual(structuredClone(await executor.mergeSnapshots(local, remote, config)), ordinary);
    assert.deepEqual(structuredClone(await executor.mergeSnapshots(local, remote, config, true, 'provider-switch')), switched);
    await assert.rejects(executor.validate(malformed, 'fixture'), /快照内容不完整/);
    assert.deepEqual(structuredClone(await AiraSyncSnapshotJson.parse(wire)), JSON.parse(wire));
  } finally { rejectWorker = false; }
});

async function runFixture(kind) {
  const { PersonalizationSyncService } = load('services/sync/PersonalizationSyncService');
  const { AiraSyncConfigStore } = load('services/sync/AiraSyncConfigStore');
  const f = fixture();
  const snapshot = await f.snapshot();
  const store = new AiraSyncConfigStore({});
  store.initialized = true;
  const settings = store.getSettings();
  Object.assign(settings, { remoteKind: kind, personalizationSyncEnabled: true, sourceId: 'device' });
  Object.assign(settings.webdav, { endpoint: 'https://example.invalid', username: 'a' });
  settings.huaweiCloud.uid = settings.huaweiSpace.uid = 'a';
  settings.selfHosted = { baseUrl: 'https://example.invalid', instanceId: 'a', credentialId: 'fixture' };
  const events = [];
  const config = { lastSyncAt: 1, deletions: [], sections: [], items: PERSONALIZATION_SYNC_ITEM_IDS.map(id =>
    ({ id, enabled: ['core_preferences', 'search'].includes(id), updatedAt: 1 })) };
  const configStore = {
    async initialize() {}, getConfig() { return config; },
    async saveSectionStates(states) { events.push('save'); config.sections = states; }
  };
  store.saveProviderRuntimeState = async (_, health) => { events.push(health); };
  const remote = {
    state: { snapshot: null, revision: '' },
    async readState() { events.push('read'); return structuredClone(this.state); },
    async writeSnapshot(_, value, revision) {
      assert.equal(revision, this.state.revision);
      events.push('write');
      this.state = { snapshot: structuredClone(value), revision: 'v1' };
      return { revision: 'v1' };
    }
  };
  const create = (bookshelf, backup) => new PersonalizationSyncService(configStore, store,
    { async refreshState() {}, getState: () => ({ plan: 'pro' }) }, f.service, provider => {
      if (provider === 'webdav' && backup) return backup;
      assert.equal(provider, kind);
      return remote;
    }, bookshelf);
  const service = create();
  const run = () => service.syncNow({ skipBackupWrites: true });
  return { f, service, run, store, settings, remote, events, config, snapshot, create, configStore };
}

test('all four providers confirm a write before saving, then skip unchanged writes and local apply', async () => {
  for (const kind of ['webdav', 'self_hosted', 'aira_cloud', 'huawei_space']) {
    const s = await runFixture(kind);
    assert.ok((await s.run()).uploaded, kind);
    assert.deepEqual(s.events, ['read', 'write', 'read', 'save', 'healthy']);
    s.events.length = 0;
    assert.equal((await s.run()).uploaded, false, kind);
    assert.deepEqual(s.events, ['read', 'healthy']);
  }
});

test('exitBrowser order and hiding round-trip across devices without syncing slot bindings', async () => {
  for (const kind of ['webdav', 'self_hosted', 'aira_cloud', 'huawei_space']) {
    const source = await runFixture(kind);
    const receiver = await runFixture(kind);
    const initial = source.f.prefs.getPreferences().toolbarLayout;
    const primary = initial.primaryActionIds.filter(id => id !== 'exitBrowser');
    primary.splice(2, 0, 'exitBrowser');
    await source.f.prefs.updateToolbarLayoutSettings({ ...initial, primaryActionIds: primary,
      menuSlotActionId: 'exitBrowser', updatedAt: 100 });
    await source.run();
    receiver.remote.state = structuredClone(source.remote.state);
    assert.equal((await receiver.run()).uploaded, false, kind);
    const received = receiver.f.prefs.getPreferences().toolbarLayout;
    assert.deepEqual(received.primaryActionIds, primary);
    assert.notEqual(received.menuSlotActionId, 'exitBrowser');
    await receiver.f.prefs.updateToolbarLayoutSettings({ ...received,
      primaryActionIds: primary.filter(id => id !== 'exitBrowser'), secondaryActionIds: ['exitBrowser'], updatedAt: 200 });
    assert.equal((await receiver.run()).uploaded, true, kind);
    source.remote.state = structuredClone(receiver.remote.state);
    assert.equal((await source.run()).uploaded, false, kind);
    const hidden = source.f.prefs.getPreferences().toolbarLayout;
    assert.equal(hidden.primaryActionIds.includes('exitBrowser'), false);
    assert.deepEqual([...hidden.secondaryActionIds], ['exitBrowser']);
    assert.equal(hidden.menuSlotActionId, 'exitBrowser');
  }
});

test('a legacy toolbar cannot reset exitBrowser or trigger repeated repair writes', async () => {
  for (const hidden of [false, true]) {
    const s = await runFixture('webdav');
    const layout = structuredClone(s.snapshot.sections.core_preferences.payload.toolbarLayout);
    layout.primaryActionIds = layout.primaryActionIds.filter(id => id !== 'exitBrowser');
    if (hidden) layout.secondaryActionIds.push('exitBrowser');
    else layout.primaryActionIds.splice(2, 0, 'exitBrowser');
    layout.updatedAt = 100;
    await s.f.prefs.updateToolbarLayoutSettings(layout);
    await s.run();
    const core = s.remote.state.snapshot.sections.core_preferences;
    const legacy = core.payload.toolbarLayout;
    legacy.primaryActionIds = legacy.primaryActionIds.filter(id => id !== 'exitBrowser');
    legacy.secondaryActionIds = legacy.secondaryActionIds.filter(id => id !== 'exitBrowser');
    core.updatedAt += 1000;
    s.events.length = 0;
    await s.run();
    assert.deepEqual(s.events, ['read', 'healthy']);
    const local = () => structuredClone(s.f.service.buildCorePreferencesPayload().toolbarLayout);
    assert.deepEqual(local(), layout);
    // A real drag on an old device still moves the other buttons.
    legacy.primaryActionIds.reverse();
    legacy.updatedAt = 200;
    core.updatedAt += 1000;
    const expected = structuredClone(legacy);
    if (hidden) expected.secondaryActionIds.push('exitBrowser');
    else expected.primaryActionIds.splice(2, 0, 'exitBrowser');
    assert.equal((await s.run()).uploaded, false);
    assert.deepEqual(local(), expected);
    s.events.length = 0;
    await s.run();
    assert.deepEqual(s.events, ['read', 'healthy']);
    await s.f.service.applyCorePreferences({ toolbarLayout: structuredClone(legacy) });
    assert.deepEqual(local(), expected);
    // Explicit edits still publish to a legacy head, even if only this button changed.
    const edited = structuredClone(legacy);
    if (hidden) edited.primaryActionIds.unshift('exitBrowser');
    else edited.secondaryActionIds.push('exitBrowser');
    edited.updatedAt = 300;
    await s.f.prefs.updateToolbarLayoutSettings(edited);
    assert.equal((await s.run()).uploaded, true);
    assert.deepEqual(s.remote.state.snapshot.sections.core_preferences.payload.toolbarLayout, edited);
    assert.equal((await s.run()).uploaded, false);
  }
});

test('toolbar compatibility leaves the remote input, unselected sections and write confirmation intact', async () => {
  const { PersonalizationSyncComputeExecutor } = load('services/sync/PersonalizationSyncComputeExecutor');
  const executor = new PersonalizationSyncComputeExecutor();
  const s = await runFixture('webdav');
  const local = s.snapshot;
  const legacy = await executor.project(local);
  const layout = legacy.sections.core_preferences.payload.toolbarLayout;
  layout.primaryActionIds = layout.primaryActionIds.filter(id => id !== 'exitBrowser');
  const original = structuredClone(legacy);
  const merged = await executor.mergeSnapshots(local, legacy, s.config);
  assert.equal(merged.shouldUpload, false);
  assert.deepEqual(legacy, original);
  assert.equal(await executor.sectionsExactlyEqual(merged.snapshot, legacy), false);
  const disabledLocal = await s.f.snapshot('first', ['search']);
  s.config.items.find(item => item.id === 'core_preferences').enabled = false;
  const preserved = await executor.mergeSnapshots(disabledLocal, legacy, s.config);
  assert.equal(preserved.shouldUpload, false);
  assert.deepEqual(preserved.snapshot.sections.core_preferences, original.sections.core_preferences);
});

test('a changed destination or a mismatched read-back never advances an old baseline', async () => {
  for (const kind of ['webdav', 'self_hosted', 'aira_cloud', 'huawei_space']) {
    const s = await runFixture(kind);
    s.remote.readState = async () => {
      const next = structuredClone(s.settings);
      if (kind === 'self_hosted') next.selfHosted.credentialId = 'changed';
      else if (kind === 'webdav') next.webdav.username = 'changed';
      else if (kind === 'huawei_space') next.huaweiSpace.uid = 'changed';
      else next.huaweiCloud.uid = 'changed';
      s.store.cachedSettings = next;
      return { snapshot: null, revision: '' };
    };
    await assert.rejects(s.run(), /同步账号或配置已更改/, kind);
    assert.deepEqual(s.events, []);
  }
  const s = await runFixture('webdav');
  const write = s.remote.writeSnapshot.bind(s.remote);
  s.remote.writeSnapshot = async (...args) => {
    const outcome = await write(...args);
    s.remote.state.snapshot.sections.search.updatedAt++;
    return outcome;
  };
  await assert.rejects(s.run(), /回读确认/);
  assert.deepEqual(s.events, ['read', 'write', 'read', 'unavailable']);
});

test('preferences writes wait for durability, keep concurrent edits and recover from rejected writes', async () => {
  const { PersonalizationSyncConfigStore } = load('data/sync/PersonalizationSyncConfigStore');
  const config = new PersonalizationSyncConfigStore();
  let pending, committed, block = false, enter, release;
  const started = new Promise(resolve => { enter = resolve; });
  const gate = new Promise(resolve => { release = resolve; });
  const store = {
    async get(_, fallback) { return committed ?? fallback; },
    async put(_, text) { pending = text; },
    async flush() {
      if (block) { enter(); await gate; }
      committed = pending;
    }
  };
  config.store = store;
  await config.initialize();
  block = true;
  const encoded = 'x'.repeat(40000);
  const first = config.saveSectionStates([{ id: 'search', enabled: true, updatedAt: 3, checksum: encoded }], 100, []);
  await started;
  const toggle = config.setItemEnabled('search', false, 102);
  const deletion = config.recordItemDeletion('search', 'one', 103);
  assert.equal(config.getConfig().lastSyncAt, 0);
  release();
  await Promise.all([first, toggle, deletion]);
  const restored = new PersonalizationSyncConfigStore();
  restored.store = store;
  const state = await restored.initialize();
  assert.equal(state.lastSyncAt, 100);
  assert.equal(state.sections[0].checksum, encoded);
  assert.equal(state.items.find(item => item.id === 'search').enabled, false);
  assert.equal(state.deletions[0].id, 'one');
  await assert.rejects(config.saveSectionStates([], 200, [], () => { throw new Error('stale'); }), /stale/);
  await config.recordItemDeletion('search', 'two', 104);
  assert.equal(JSON.parse(committed).lastSyncAt, 100);
  assert.equal(JSON.parse(committed).deletions.length, 2);
});

test('shortcut order changes and duplicate IDs retain their positions and local icon treatment', async () => {
  const f = fixture();
  const ids = Array.from({ length: 1200 }, (_, i) => 's' + i);
  const sync = { state: 'synced', source: 'local', lastModifiedAt: 1, lastModifiedBy: 'device', deviceId: 'device' };
  const shortcuts = ids.map((id, position) => ({
    id, title: id, url: 'https://example.invalid/' + id, folderName: '', scenarioId: 'home',
    icon: 'file:///local/' + id, position, sync: { ...sync }
  }));
  let applied;
  f.service.dependencies.shortcutRepository = {
    async initialize() {}, listAll: () => shortcuts.slice(), listSyncShortcuts: () => shortcuts.slice(),
    listSyncScenarios: () => [], runExclusiveMutation: op => op(),
    async applySyncSnapshot(_, records) { applied = records; }
  };
  const local = await f.snapshot('one', ['home_shortcuts']);
  const section = local.sections.home_shortcuts;
  assert.deepEqual(Array.from(section.payload.orders[0].shortcutIds), ids);
  assert.equal(section.payload.shortcuts[0].icon, undefined);
  assert.equal(shortcuts[0].icon, 'file:///local/s0');
  const sorted = ids.slice().reverse();
  section.payload.orders[0].shortcutIds = [sorted[0], ...sorted, sorted[0]];
  await f.service.applySection('home_shortcuts', section, 'device', 'one');
  assert.deepEqual(Array.from(applied, row => row.id), sorted);
  assert.ok(applied.every((row, i) => row.position === i && row.icon === 'file:///local/' + row.id));
});

async function interruptedCore(kind, upload) {
  const s = await runFixture(kind);
  await s.run();
  s.events.length = 0;
  const section = s.remote.state.snapshot.sections.core_preferences;
  section.updatedAt += 1000;
  section.payload.themeMode = 'light';
  const appearance = section.payload.appearance;
  appearance.forceDarkWebContentEnabled = !appearance.forceDarkWebContentEnabled;
  section.payload.general.privateModeThemeEnabled = !section.payload.general.privateModeThemeEnabled;
  if (upload) await s.f.search.saveCustomEngine(undefined, 'example', 'https://example.test/q={searchTerms}');
  const update = s.f.prefs.updateAppearanceSettings;
  s.f.prefs.updateAppearanceSettings = async () => { throw new Error('interrupted before appearance'); };
  await assert.rejects(s.run(), /interrupted before appearance/);
  s.f.prefs.updateAppearanceSettings = update;
  assert.equal(s.f.prefs.getPreferences().themeMode, 'light');
  assert.equal(s.events.includes('write'), upload);
  assert.ok(!s.events.includes('save'));
  s.events.length = 0;
  return s;
}

test('a partial core apply is repaired from fresh heads without publishing half-applied preferences', async () => {
  for (const kind of ['webdav', 'self_hosted', 'aira_cloud', 'huawei_space']) {
    const s = await interruptedCore(kind, kind !== 'webdav');
    const remote = s.remote.state.snapshot.sections.core_preferences;
    remote.updatedAt = s.config.sections.find(item => item.id === 'core_preferences').updatedAt + 1;
    if (kind === 'huawei_space') {
      const newerHead = structuredClone(s.remote.state.snapshot);
      newerHead.sections.core_preferences.payload.themeMode = 'system';
      newerHead.sections.core_preferences.updatedAt++;
      s.remote.state.headSnapshots = [s.remote.state.snapshot, newerHead];
    }
    await s.create().syncNow();
    const current = s.f.prefs.getPreferences();
    assert.equal(current.appearance.forceDarkWebContentEnabled, remote.payload.appearance.forceDarkWebContentEnabled, kind);
    assert.equal(current.general.privateModeThemeEnabled, remote.payload.general.privateModeThemeEnabled, kind);
    assert.equal(current.themeMode, kind === 'huawei_space' ? 'system' : 'light');
    assert.equal(s.events.includes('write'), kind === 'huawei_space', kind);
    assert.ok(s.events.includes('save'));
    assert.equal(await journal.peek(s.settings, kind, 'personalization'), undefined);
  }
});

test('edits after an interruption survive another interrupted attempt and a newer remote field', async () => {
  const s = await interruptedCore('webdav', true);
  const fresh = s.remote.state.snapshot.sections.core_preferences;
  const expected = structuredClone(fresh.payload);
  fresh.updatedAt++;
  expected.appearance.showHomeShortcuts = fresh.payload.appearance.showHomeShortcuts = !fresh.payload.appearance.showHomeShortcuts;
  // Revert the already persisted theme, and edit an unrelated field in the yet-unapplied group.
  await s.f.prefs.updateThemeMode('dark');
  expected.themeMode = 'dark';
  const local = s.f.prefs.getPreferences().appearance;
  expected.appearance.blurPrivateTabPreviews = !local.blurPrivateTabPreviews;
  await s.f.prefs.updateAppearanceSettings({ ...local, blurPrivateTabPreviews: !local.blurPrivateTabPreviews });
  const write = s.remote.writeSnapshot.bind(s.remote);
  s.remote.writeSnapshot = async () => { throw new Error('offline'); };
  await assert.rejects(s.create().syncNow(), /offline/);
  s.remote.writeSnapshot = write;
  await s.create().syncNow();
  assert.deepEqual(JSON.parse(s.f.service.buildCorePreferencesFingerprint()), JSON.parse(JSON.stringify(expected)));
  assert.deepEqual(JSON.parse(JSON.stringify(s.remote.state.snapshot.sections.core_preferences.payload)),
    JSON.parse(JSON.stringify(expected)));
  assert.equal(await journal.peek(s.settings, 'webdav', 'personalization'), undefined);
});

test('failure before checkpoint persists missing baselines, then resumes the bookshelf independently', async () => {
  const s = await runFixture('aira_cloud');
  const save = s.configStore.saveSectionStates;
  s.configStore.saveSectionStates = async () => { throw new Error('before checkpoint'); };
  await assert.rejects(s.run(), /before checkpoint/);
  s.configStore.saveSectionStates = save;
  let attempts = 0;
  const companion = {
    async initialize() { return { enabled: true }; },
    async sync() {
      if (++attempts === 1) throw new Error('shelf interrupted');
      return { appliedRemoteCount: 0, uploaded: false };
    }
  };
  await assert.rejects(s.create(companion).syncNow(), /shelf interrupted/);
  assert.ok(s.config.sections.length > 0);
  assert.equal((await journal.peek(s.settings, 'aira_cloud', 'personalization')).stage, 'bookshelf');
  await s.create(companion).syncNow();
  assert.equal(attempts, 2);
  assert.equal(await journal.peek(s.settings, 'aira_cloud', 'personalization'), undefined);
});

async function interruptedBackup() {
  const s = await runFixture('aira_cloud');
  Object.assign(s.settings, { additionalBackupEnabled: true, additionalBackupRemoteKinds: ['webdav'] });
  const backup = {
    state: { snapshot: null, revision: '' }, writes: 0,
    async readState() { return structuredClone(this.state); },
    async writeSnapshot(_, snapshot, revision) {
      assert.equal(revision, this.state.revision);
      this.state = { snapshot: structuredClone(snapshot), revision: 'dav-' + ++this.writes };
      return { revision: this.state.revision };
    }
  };
  const shelf = {
    revision: 'shelf-old', checksum: 'old', writes: 0,
    async initialize() { return { enabled: true }; },
    async sync() { return { appliedRemoteCount: 0, snapshot: await this.buildLocalSnapshot() }; },
    async buildLocalSnapshot() { return { books: ['https://books.test/a'], checksum: 'a'.repeat(64) }; },
    async prepareBackup() {
      return { revision: this.revision, checksum: this.checksum, write: () => this.writeBackup() };
    },
    async writeBackup() {
      if (++this.writes === 1) throw new Error('interrupted after preferences');
      this.revision = 'shelf-new';
      this.checksum = 'a'.repeat(64);
    }
  };
  const start = () => {
    const service = s.create(shelf, backup);
    service.additionalBackupPolicyService.shouldWriteBackups = () => false;
    return service;
  };
  const result = await s.create(shelf, backup).syncNow({ forceBackupWrites: true });
  assert.ok(result.message.includes('暂未写入'));
  assert.equal(backup.writes, 1);
  assert.equal(shelf.writes, 1);
  return { s, backup, shelf, start };
}

test('an interrupted WebDAV pair retries despite its interval, only while enabled and without rewriting the first file', async () => {
  const { s, backup, shelf, start } = await interruptedBackup();
  const pending = () => journal.peek(s.settings, 'webdav', 'personalization_backup');
  s.settings.additionalBackupEnabled = false;
  await start().syncNow();
  assert.equal(shelf.writes, 1);
  assert.equal((await pending()).stage, 'bookshelf');
  s.settings.additionalBackupEnabled = true;
  await start().syncNow();
  assert.equal(shelf.writes, 2);
  assert.equal(backup.writes, 1);
  assert.equal(await pending(), undefined);
});

test('unknown changes to either WebDAV file block both writes on resume, including the manual entry point', async () => {
  for (const file of ['preferences', 'shelf']) {
    const { s, backup, shelf, start } = await interruptedBackup();
    if (file === 'preferences') {
      backup.state.revision = 'unknown';
      backup.state.snapshot.sections.core_preferences.payload.themeMode = 'system';
    } else {
      shelf.revision = 'unknown';
      shelf.checksum = 'other';
    }
    await s.f.prefs.updateThemeMode('light');
    const result = await start().syncNow();
    assert.ok(result.message.includes('暂未写入'), file);
    await assert.rejects(start().writeAdditionalBackup('webdav'), /版本已变化/);
    assert.equal(backup.writes, 1);
    assert.equal(shelf.writes, 1);
    assert.ok(await journal.peek(s.settings, 'webdav', 'personalization_backup'));
  }
});

test('a lost WebDAV response is reconciled from the actual stored sections and current primary data', async () => {
  const { s, backup, shelf, start } = await interruptedBackup();
  backup.state.revision = 'read-back-etag';
  await s.f.prefs.updateThemeMode('light');
  await start().writeAdditionalBackup('webdav');
  assert.equal(shelf.writes, 2);
  assert.equal(backup.writes, 2);
  assert.equal(backup.state.snapshot.sections.core_preferences.payload.themeMode, 'light');
  assert.equal(await journal.peek(s.settings, 'webdav', 'personalization_backup'), undefined);
});

test('a vanished primary or a missing core progress record never republishes a partial local copy', async () => {
  const s = await interruptedCore('webdav', false);
  const record = await journal.peek(s.settings, 'webdav', 'personalization');
  const original = s.remote.state;
  s.remote.state = { snapshot: null, revision: '' };
  await assert.rejects(s.create().syncNow(), /同步源.*缺少/);
  assert.equal(await journal.peek(s.settings, 'webdav', 'personalization'), record);
  s.remote.state = original;
  const detail = record.detail;
  for (const invalid of ['', '{}', 'null', '{', '{"observed":{}}']) {
    record.detail = invalid;
    await assert.rejects(s.create().syncNow());
    assert.equal(await journal.peek(s.settings, 'webdav', 'personalization'), record);
    assert.ok(!s.events.includes('write'));
  }
  record.detail = detail;
  await s.create().syncNow();
  assert.equal(await journal.peek(s.settings, 'webdav', 'personalization'), undefined);
});

test('missing or incomplete WebDAV progress cannot authorize fresh conditional writes', async () => {
  const { s, backup, shelf, start } = await interruptedBackup();
  const record = await journal.peek(s.settings, 'webdav', 'personalization_backup');
  const fields = JSON.parse(record.detail);
  const invalid = ['', '{}', 'null', '{'];
  for (const key of ['revision', 'fingerprint', 'bookshelfRevision', 'bookshelfChecksum']) {
    invalid.push(JSON.stringify({ ...fields, [key]: undefined }));
  }
  for (const detail of invalid) {
    record.detail = detail;
    const result = await start().syncNow();
    assert.ok(result.message.includes('暂未写入'));
    assert.equal(backup.writes, 1);
    assert.equal(shelf.writes, 1);
    assert.equal(await journal.peek(s.settings, 'webdav', 'personalization_backup'), record);
  }
});

test('a failed first create with no remote state can still retry from a fresh local snapshot', async () => {
  const s = await runFixture('webdav');
  const write = s.remote.writeSnapshot.bind(s.remote);
  s.remote.writeSnapshot = async () => { throw new Error('not sent'); };
  await assert.rejects(s.run(), /not sent/);
  await s.f.prefs.updateThemeMode('light');
  s.remote.writeSnapshot = write;
  assert.ok((await s.create().syncNow()).uploaded);
  assert.equal(s.remote.state.snapshot.sections.core_preferences.payload.themeMode, 'light');
});

test('first restore with no baseline keeps new local edits and still repairs unapplied fields', async () => {
  const s = await runFixture('huawei_space');
  for (const item of s.config.items) item.updatedAt = 0;
  s.remote.state = { snapshot: structuredClone(s.snapshot), revision: 'first' };
  const target = s.remote.state.snapshot.sections.core_preferences.payload;
  target.themeMode = 'light';
  target.appearance.forceDarkWebContentEnabled = !target.appearance.forceDarkWebContentEnabled;
  const update = s.f.prefs.updateAppearanceSettings;
  s.f.prefs.updateAppearanceSettings = async () => { throw new Error('restart'); };
  await assert.rejects(s.run(), /restart/);
  s.f.prefs.updateAppearanceSettings = update;
  assert.equal(s.config.sections.length, 0);
  await s.f.prefs.updateThemeMode('system');
  await s.create().syncNow();
  assert.equal(s.remote.state.snapshot.sections.core_preferences.payload.themeMode, 'system');
  assert.equal(s.f.prefs.getPreferences().appearance.forceDarkWebContentEnabled,
    target.appearance.forceDarkWebContentEnabled);
  assert.ok(s.config.sections.some(item => item.id === 'core_preferences'));
  assert.equal((await s.create().syncNow()).uploaded, false);
});

// Folder-capable builds kept containers and their members as separate records.
// Exercise the v3 wire format even though the current home surface only displays the links.
function folderFixture() {
  const { InMemoryShortcutRepository } = load('data/repositories/BrowserRepositories');
  const repository = new InMemoryShortcutRepository();
  const scenario = repository.listSyncScenarios()[0];
  const scenarioId = scenario.id;
  const revision = scenario.updatedAt + 100;
  const sync = { state: 'pending_push', source: 'local', lastModifiedAt: revision,
    lastModifiedBy: 'phone', deviceId: 'phone' };
  const record = (id, position, fields) => ({ id, scenarioId, kind: 'web', title: id,
    url: 'https://example.invalid/' + id, folderName: '首页', position, createdAt: revision,
    updatedAt: revision, sync: { ...sync }, ...fields });
  const shortcuts = [
    record('folder', 0, { kind: 'folder', url: '', folderDisplayMode: 'large' }),
    record('web', 1, { parentId: 'folder' }),
    record('system', 2, { kind: 'system', url: 'aira://system/history', parentId: 'folder' }),
    record('plain', 3, {})
  ];
  const orders = [{ scenarioId, shortcutIds: shortcuts.map(item => item.id), updatedAt: revision }];
  return { repository, scenarioId, home: { scenarios: [scenario], shortcuts, orders } };
}

function assertMembership(shortcuts) {
  const byId = new Map(shortcuts.map(item => [item.id, item]));
  assert.equal(byId.get('folder')?.kind, 'folder');
  assert.equal(byId.get('folder').folderDisplayMode, 'large');
  assert.equal(byId.get('folder').sync?.deletedAt, undefined);
  assert.equal(byId.get('web')?.parentId, 'folder');
  assert.equal(byId.get('system')?.parentId, 'folder');
  assert.equal(byId.get('plain')?.parentId, undefined);
}

test('an empty v2 device restores a v3 home and keeps groups through later edits, a fresh snapshot and another sync', async () => {
  const s = await runFixture('huawei_space');
  const { repository, scenarioId, home } = folderFixture();
  s.f.service.dependencies.shortcutRepository = repository;
  s.config.items.find(item => item.id === 'home_shortcuts').enabled = true;
  const local = await s.f.snapshot('owner', ['home_shortcuts', 'core_preferences', 'search']);
  assert.equal(local.meta.version, 2);
  assert.equal(local.sections.home_shortcuts.payload.shortcuts.length, 0);
  const remote = structuredClone(local);
  remote.meta.version = 3;
  remote.sections.home_shortcuts.payload = home;
  s.remote.state = { snapshot: remote, revision: 'v3' };
  await s.run();
  assertMembership(repository.listSyncShortcuts());
  assert.deepEqual(Array.from(repository.listAll(), item => item.id), ['web', 'system', 'plain']);
  const fresh = await s.f.snapshot('owner', ['home_shortcuts']);
  assert.equal(fresh.meta.version, 3);
  assertMembership(fresh.sections.home_shortcuts.payload.shortcuts);
  assert.deepEqual(Array.from(fresh.sections.home_shortcuts.payload.orders[0].shortcutIds), home.orders[0].shortcutIds);
  await repository.updateShortcut({ id: 'web', title: 'edited', url: home.shortcuts[1].url });
  await repository.updateShortcutIcon('web', home.shortcuts[1].url, 'file:///private/icon');
  assertMembership(repository.listSyncShortcuts());
  const visible = repository.listAll().reverse();
  // The flat editor may not know about parent IDs. It must not implicitly extract children.
  visible.forEach(item => { delete item.parentId; });
  await repository.replaceScenarioShortcuts({ scenarioId, expected: repository.listAll(), shortcuts: visible });
  assertMembership(repository.listSyncShortcuts());
  assert.ok((await s.create().syncNow()).uploaded);
  assert.equal(s.remote.state.snapshot.meta.version, 3);
  const outgoing = s.remote.state.snapshot.sections.home_shortcuts.payload;
  assertMembership(outgoing.shortcuts);
  assert.deepEqual(Array.from(outgoing.orders[0].shortcutIds), ['folder', 'plain', 'system', 'web']);
  assert.ok(!JSON.stringify(outgoing).includes('/private/icon'));
  assert.equal((await s.create().syncNow()).uploaded, false);
  await repository.deleteShortcut('web');
  const afterDelete = await s.f.snapshot('owner', ['home_shortcuts']);
  const removed = afterDelete.sections.home_shortcuts.payload.shortcuts.find(item => item.id === 'web');
  assert.ok(removed.sync.deletedAt > 0);
  assert.equal(removed.parentId, 'folder');
});

test('projected version follows the final contents including unselected home, tombstones and mixed-version edits', async () => {
  const { PersonalizationSyncComputeExecutor } = load('services/sync/PersonalizationSyncComputeExecutor');
  const compute = new PersonalizationSyncComputeExecutor();
  const { repository, home } = folderFixture();
  const f = fixture();
  f.service.dependencies.shortcutRepository = repository;
  const local = await f.snapshot('owner', ['home_shortcuts']);
  const remote = structuredClone(local);
  remote.meta.version = 3;
  remote.sections.home_shortcuts.payload = home;
  for (const snapshot of [local, remote]) await compute.validate(snapshot, 'fixture');
  for (const change of [
    value => { value.meta.version = 4; },
    value => { value.meta.version = '3'; },
    value => { value.sections.home_shortcuts.payload.shortcuts[1].parentId = 2; },
    value => { value.sections.home_shortcuts.payload.shortcuts[0].folderDisplayMode = 'unsupported'; },
    value => { value.sections.home_shortcuts.payload.shortcuts[0].kind = 'unknown'; },
    value => { delete value.sections.search; }
  ]) {
    const bad = structuredClone(remote);
    change(bad);
    await assert.rejects(compute.validate(bad, 'fixture'));
  }
  const config = { items: [{ id: 'home_shortcuts', enabled: true }], sections: [] };
  const edited = structuredClone(home.shortcuts[1]);
  delete edited.parentId;
  edited.title = 'v2 edit';
  edited.updatedAt++;
  local.sections.home_shortcuts.payload.shortcuts.push(edited);
  for (const [first, second] of [[local, remote], [remote, local]]) {
    const merged = (await compute.mergeSnapshots(first, second, config)).snapshot;
    assert.equal(merged.meta.version, 3);
    assertMembership(merged.sections.home_shortcuts.payload.shortcuts);
    assert.equal(merged.sections.home_shortcuts.payload.shortcuts.find(item => item.id === 'web').title, 'v2 edit');
  }
  config.items[0].enabled = false;
  const disabled = await f.snapshot('owner', []);
  const kept = (await compute.mergeSnapshots(disabled, remote, config)).snapshot;
  assert.equal(kept.meta.version, 3);
  assertMembership(kept.sections.home_shortcuts.payload.shortcuts);
  const tombstone = structuredClone(remote);
  const folder = tombstone.sections.home_shortcuts.payload.shortcuts[0];
  folder.sync.deletedAt = folder.updatedAt + 1;
  tombstone.sections.home_shortcuts.payload.shortcuts = [folder];
  tombstone.meta.version = 2;
  assert.equal((await compute.project(tombstone)).meta.version, 3);
  assert.equal((await compute.project(local)).meta.version, 2);
});

test('folder metadata survives the local backup and database row codecs', () => {
  const { LocalBackupService } = load('services/backup/LocalBackupService');
  const { BrowserDatabase } = load('data/database/BrowserDatabase');
  const { home } = folderFixture();
  const backup = new LocalBackupService();
  const portable = backup.buildPortableHomeShortcutsPayload(home);
  const restored = backup.buildPersonalizationSnapshot({
    sections: [{ id: 'home_shortcuts', updatedAt: 1, payload: JSON.parse(JSON.stringify(portable)) }]
  });
  assert.equal(restored.meta.version, 3);
  assertMembership(restored.sections.home_shortcuts.payload.shortcuts);
  const db = new BrowserDatabase();
  const rows = home.shortcuts.map(item => db.toShortcutValues(item));
  let index = -1, closed = false;
  const mapped = db.mapShortcutRows({
    getColumnIndex: name => name, goToNextRow: () => ++index < rows.length,
    getString: key => rows[index][key], getLong: key => rows[index][key],
    isColumnNull: key => rows[index][key] == null, close() { closed = true; }
  });
  assert.ok(closed);
  assertMembership(mapped);
});

test('both shipped layouts using schema 8 and v7 upgrade without dropping data, and failed migrations retry', async () => {
  const { BrowserDatabase } = load('data/database/BrowserDatabase');
  for (const prior of ['v7', 'folder-v8', 'history-v8']) {
    const db = new BrowserDatabase();
    let version = prior === 'v7' ? 7 : 8;
    let enrollment = prior === 'history-v8';
    const columns = new Set(['folder_display_mode', 'children']);
    if (prior === 'folder-v8') columns.add('parent_id');
    let statements = 0;
    db.ensureSchemaStateTable = async () => {};
    db.readSchemaVersion = async () => version;
    db.writeSchemaVersion = async (_, next) => { version = next; };
    const store = {
      async executeSql(sql) {
        statements++;
        assert.doesNotMatch(sql, /DROP|DELETE/i);
        if (/CREATE TABLE IF NOT EXISTS aira_history_enrollment_v1/.test(sql)) enrollment = true;
        const column = sql.match(/ADD COLUMN (\w+)/)?.[1];
        if (column) {
          if (columns.has(column)) throw new Error('column exists');
          columns.add(column);
        }
      },
      async querySql(sql) {
        assert.ok(sql.includes('parent_id') && columns.has('parent_id'));
        return { close() {} };
      }
    };
    const failingStore = { ...store, async querySql() { throw new Error('migration unavailable'); } };
    await assert.rejects(db.ensureSchema(failingStore));
    assert.equal(version, prior === 'v7' ? 7 : 8);
    await db.ensureSchema(store);
    assert.equal(version, 9);
    assert.ok(enrollment);
    assert.ok(columns.has('parent_id'));
    const done = statements;
    await db.ensureSchema(store);
    assert.equal(statements, done);
  }
});

for (const backend of ['memory', 'rdb']) {
  test(backend + ' protects folder members when sync finishes while a home reorder waits to save', async () => {
    const { repository: memory, home, scenarioId } = folderFixture();
    await memory.applySyncSnapshot(home.scenarios, home.shortcuts);
    let repo = memory;
    if (backend === 'rdb') {
      const { RdbShortcutRepository } = load('data/repositories/BrowserRepositories');
      repo = new RdbShortcutRepository({
        listShortcutScenarios: async () => memory.listSyncScenarios(),
        listShortcuts: async () => memory.listSyncShortcuts(),
        upsertShortcutSnapshot: (scenarios, shortcuts) => memory.applySyncSnapshot(scenarios, shortcuts)
      });
      repo.initializationPromise = Promise.resolve();
      await repo.refresh();
    }
    const expected = structuredClone(repo.listAll());
    const removed = structuredClone(home.shortcuts[1]);
    removed.sync.deletedAt = removed.updatedAt + 1;
    const added = { ...home.shortcuts[1], id: 'new-child', url: 'https://example.invalid/new-child' };
    let release;
    const gate = new Promise(resolve => { release = resolve; });
    const syncing = repo.runExclusiveMutation(async () => {
      await gate;
      await repo.applySyncSnapshot([], [removed, added]);
    });
    const stale = repo.replaceScenarioShortcuts({ scenarioId, expected, shortcuts: expected.slice().reverse() });
    const refused = assert.rejects(stale, /主页收藏已更新/);
    release();
    await syncing;
    await refused;
    const after = new Map(repo.listSyncShortcuts().map(row => [row.id, row]));
    assert.ok(after.get('web').sync.deletedAt);
    assert.equal(after.get('new-child').sync.deletedAt, undefined);
    assert.equal(after.get('new-child').parentId, 'folder');
    const current = repo.listAll();
    await repo.replaceScenarioShortcuts({ scenarioId, expected: current, shortcuts: current.slice().reverse() });
    assert.equal(repo.listSyncShortcuts().find(row => row.id === 'new-child').parentId, 'folder');
  });
}
