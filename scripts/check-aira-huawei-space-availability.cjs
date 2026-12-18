#!/usr/bin/env node
'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { test } = require('node:test');
const vm = require('node:vm');
const ts = require('./lib/deveco-typescript.cjs');

// Run the ArkData callbacks, provider failure persistence and automatic gate together.
// No account, device, database or network is involved.
const root = path.resolve(__dirname, '../AiraBrowser/entry/src/main/ets');
const modules = new Map();
const ProgressCode = { SUCCESS: 0, UNKNOWN_ERROR: 1, NETWORK_ERROR: 2, CLOUD_DISABLED: 3,
  LOCKED_BY_OTHERS: 4, RECORD_LIMIT_EXCEEDED: 5, NO_SPACE_FOR_ASSET: 6, BLOCKED_BY_NETWORK_STRATEGY: 7 };
const modulesUnderTest = new Set([
  'AiraSyncModels', 'AiraSyncConfigStore', 'AiraHuaweiSpaceRemoteStore', 'HuaweiSpaceCloudSyncCoordinator',
  'HuaweiSpaceHistoryRemoteStore', 'HuaweiSpaceConditionalSnapshotStore', 'HuaweiCloudSyncErrorMessageService',
  'HuaweiAccountOperationError', 'SyncService', 'SyncExperienceAutomaticRuntime', 'SyncFailurePresentationService',
  'SyncBookmarkDomain', 'SyncExperienceCoordinator', 'SyncExperienceViewModel', 'AiraBookmarkSnapshotValidationService'
]);
const catalog = new Map();
function render(resource, locale = 'base') {
  if (typeof resource === 'string') return resource;
  if (!catalog.has(locale)) {
    const rows = require(path.join(root, '../resources', locale, 'element/string.json')).string;
    catalog.set(locale, new Map(rows.map(row => [row.name, row.value])));
  }
  const value = catalog.get(locale).get(resource.name.replace('app.string.', ''));
  assert.ok(value, locale + ': ' + resource.name);
  return value.replace(/%(\d+)\$[ds]/g, (_, n) => {
    assert.notEqual(resource.args[n - 1], undefined, resource.name);
    return resource.args[n - 1];
  });
}
function load(relative) {
  if (modules.has(relative)) return modules.get(relative);
  const filename = path.join(root, relative + '.ets');
  const code = ts.transpileModule(fs.readFileSync(filename, 'utf8'), {
    compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 }
  }).outputText;
  const exports = {};
  modules.set(relative, exports);
  vm.runInNewContext(code, { exports, Error, setTimeout, clearTimeout, $r: (name, ...args) => ({ name, args }), require(id) {
    if (id === '@kit.ArkData') return { relationalStore: { Progress: { SYNC_FINISH: 2 }, ProgressCode,
      SyncMode: { SYNC_MODE_TIME_FIRST: 4, SYNC_MODE_CLOUD_FIRST: 6 } } };
    if (id === '@kit.PerformanceAnalysisKit') return { hilog: { info() {}, warn() {}, error() {} } };
    if (id.endsWith('/AppResourceText')) return { resolveAppResourceText: render };
    if (id.endsWith('/SyncRecoveryJournal')) return { sharedSyncRecoveryJournal: {
      isSameScope: () => true,
      async open() { return { async mark() {}, async complete() {} }; }
    } };
    if (id.endsWith('/AiraSyncJankProbe')) return { AiraSyncJankProbe: {
      mark() {}, markExtra() {}, endExtra() {}, beginStage() {}, endStage() {}
    } };
    if (id.endsWith('/AiraDistributionCapabilityOwner')) return { AIRA_DISTRIBUTION_CAPABILITY_OWNER: {
      isAvailable: () => true, isOfficial: () => true, isCommunity: () => false
    } };
    if (id.endsWith('/HuaweiSpaceRdbStoreOwner')) return { HUAWEI_SPACE_HISTORY_HEAD_TABLE: 'history' };
    if (modulesUnderTest.has(path.basename(id))) return load(path.posix.join(path.posix.dirname(relative), id));
    return {};
  } }, { filename });
  return exports;
}

const { AiraSyncConfigStore, createDefaultAiraSyncSettings } = load('services/sync/AiraSyncConfigStore');
const { SyncService } = load('services/sync/SyncService');
const { AiraBookmarkSnapshotValidationService } = load('services/sync/AiraBookmarkSnapshotValidationService');
const { AIRA_SYNC_SCHEMA_VERSION } = load('common/models/AiraSyncModels');
const { SyncBookmarkDomain } = load('core/sync/SyncBookmarkDomain');
const { SyncExperienceCoordinator } = load('core/sync/SyncExperienceCoordinator');
const { SyncExperienceViewModel } = load('core/sync/SyncExperienceViewModel');
const { SyncExperienceAutomaticRuntime } = load('core/sync/SyncExperienceAutomaticRuntime');
const { HuaweiCloudSyncErrorMessageService } = load('services/sync/HuaweiCloudSyncErrorMessageService');
const { SyncFailurePresentationService } = load('core/sync/SyncFailurePresentationService');
const { AiraHuaweiSpaceRemoteStore, isRetryableHuaweiSpaceBookmarkSyncError } = load('data/sync/AiraHuaweiSpaceRemoteStore');
const { HuaweiSpaceHistoryRemoteStore } = load('data/sync/HuaweiSpaceHistoryRemoteStore');
const { HuaweiSpaceConditionalSnapshotStore } = load('data/sync/HuaweiSpaceConditionalSnapshotStore');
const legacy = '华为云空间书签同步不可用：系统返回 CLOUD_DISABLED（进度码 3）。请确认系统云空间同步已开启后再试。';
const legacyEmpty = '华为云空间尚未返回可确认的书签远端状态，已阻止空快照上传。本机书签未被覆盖，请稍后重试。';
const legacyPending = '华为云空间同步状态暂时不可确认，已保留本机书签和待同步变更。请确认华为账号与系统云空间同步可用后再试。';
const misleading = /系统云空间同步已开启|未开启同步|登录未完成/;

function remote(type, code, callbackFirst = true) {
  return Object.assign(Object.create(type.prototype), {
    uid: 'fixture', deviceId: 'phone', databaseName: 'fixture', options: { tableName: 'settings', operationLabel: '个性化同步' },
    chunkRepository: { getHeadCloudTableNames: () => ['heads'], getCloudTableNames: () => ['heads', 'blocks'] },
    store: { cloudSync(_mode, _tables, progress, done) {
      if (callbackFirst) done();
      progress({ schedule: 2, code, details: {} });
      if (!callbackFirst) done();
    } }
  });
}

async function scenario(code = ProgressCode.CLOUD_DISABLED) {
  let saved = createDefaultAiraSyncSettings();
  saved.huaweiSpace.uid = 'fixture';
  Object.assign(saved, { remoteKind: 'huawei_space', bookmarkSyncEnabled: true, pendingBookmarkSyncAt: 123 });
  const storage = { readSettings: async () => saved, writeSettings: async settings => { saved = settings; } };
  const config = new AiraSyncConfigStore(storage);
  await config.initialize();
  const service = Object.assign(Object.create(SyncService.prototype), { syncConfigStore: config,
    mergeAiraRemoteBookmarksForKind: () => service.runBookmarkStage('remote_read_validation',
      () => remote(AiraHuaweiSpaceRemoteStore, code).readState()) });
  const delays = [];
  const runtime = Object.assign(Object.create(SyncExperienceAutomaticRuntime.prototype), {
    appForeground: true, bookmarkAutomaticAllowPredicate: () => true, syncService: service, syncConfigStore: config,
    bookmarkDomain: new SyncBookmarkDomain(service), bookmarkTimerId: -1, manualBookmarkCoverageCount: 0,
    bookmarkConsecutiveFailureCount: 0, stopNetworkRecoveryIfInactive() {},
    clock: { now: () => 500, setTimeout: (_, delay) => delays.push(delay), clearTimeout() {} }
  });
  const state = () => saved.providerStates.find(p => p.remoteKind === 'huawei_space').bookmark;
  return { service, runtime, config, state, delays, reload: () => new AiraSyncConfigStore(storage).initialize() };
}

function publication({ blocks = 0, heads = 0, empty = false, failedCheck = '', localError } = {}) {
  const calls = [];
  const provider = remote(AiraHuaweiSpaceRemoteStore, 0);
  const parent = empty ? null : 'parent';
  const version = { updatedBy: 'phone', updatedAt: '2026-12-01', revision: 1 };
  const params = { parentCommitId: parent, snapshot: {
    meta: { version: AIRA_SYNC_SCHEMA_VERSION, deviceId: 'phone', generatedAt: version.updatedAt },
    bookmarkItems: empty ? [] : [{ ...version, id: 'item', type: 'bookmark-item', parentId: null,
      createdAt: version.updatedAt, title: 'fixture', url: 'https://example.invalid/' }],
    bookmarkFolders: [], tombstones: [],
    bookmarkOrders: empty ? [] : [{ ...version, type: 'bookmark-order', parentId: null, ids: ['item'] }]
  }, history: {}, deviceId: 'phone' };
  provider.snapshotValidationService = new AiraBookmarkSnapshotValidationService();
  provider.historyService = { validateHistory: value => value, assertSnapshotWithinHistory() {} };
  provider.runPhysicalGcSafely = () => calls.push('gc');
  provider.store.cloudSync = (mode, [table], progress, done) => {
    calls.push(mode === 6 ? 'read' : table);
    const result = mode === 6 ? 0 : table === 'blocks' ? blocks : heads;
    if (typeof result === 'object') return done(result);
    done();
    progress({ schedule: 2, code: result, details: {} });
  };
  Object.assign(provider.chunkRepository, {
    getBlockCloudTableNames: () => ['blocks'],
    readHeadSummaries: async () => ({ heads: parent ? [{ commitId: parent }] : [], hasAnyRows: !!parent }),
    writeSnapshotBlocks: async () => {
      provider.snapshotValidationService.validate(params.snapshot, 'fixture');
      calls.push('prepare');
      if (localError) throw localError;
      return { publication: {} };
    },
    confirmPublicationBlocks: async () => failedCheck !== 'blocks',
    publishHead: async () => calls.push('publish'),
    hasPublishedHead: async () => failedCheck !== 'heads',
    hasCompleteManifest: async () => failedCheck !== 'manifest'
  });
  return { provider, params, calls };
}

async function failedPublication(options) {
  const { service, runtime, state, delays } = await scenario();
  const { provider, params, calls } = publication(options);
  service.mergeAiraRemoteBookmarksForKind = () => service.runBookmarkStage('remote_commit',
    () => provider.writeState(params));
  const outcome = await runtime.executeBookmarkDomain('sync', true, 'periodic', 'enabled-domain');
  assert.equal(outcome.type, 'failed');
  assert.equal(outcome.failure.stage, 'remote_commit');
  assert.match(outcome.failure.code, /^BKM-REMOTE-WRITE-001/);
  assert.equal(state().failureCode, outcome.failure.code);
  assert.equal(state().lastSuccessAt, 0);
  assert.equal(service.getAiraSyncSettings().pendingBookmarkSyncAt, 123);
  assert.ok(!calls.includes('gc'));
  const ui = new SyncFailurePresentationService();
  const input = { remoteKind: 'huawei_space', operationName: '书签同步', failure: outcome.failure };
  return { calls, state: state(), delays, text: ui.buildBookmarkFailureMessage(input),
    resource: ui.buildBookmarkFailureResource(input), outcome, settings: service.getAiraSyncSettings() };
}

test('Huawei bookmark write reports which upload failed and keeps the actual progress code', async () => {
  for (const code of [2, 3, 4, 5, 6, 7, 1]) {
    for (const table of ['blocks', 'heads']) {
      const { calls, state, text, resource } = await failedPublication({ [table]: code });
      assert.ok(text.includes('进度码 ' + code), text);
      assert.ok(state.failureCode.endsWith(table === 'blocks' ? '-BLOCKS' : '-HEAD'));
      assert.ok(text.includes(state.failureCode));
      for (const locale of ['base', 'zh_CN', 'zh_Hant', 'en_US']) {
        assert.doesNotMatch(render(resource, locale), /BKM-|进度码|進度碼|progress code/i);
      }
      assert.doesNotMatch(resource.name, /raw|remote_commit/);
      assert.equal(calls.filter(call => call === table).length, code === 1 ? 2 : 1);
      assert.equal(calls.includes('publish'), table === 'heads');
      assert.equal(state.blocked, code >= 5);
    }
  }
});

test('a parentless empty first write waits for materialization without permanently disabling sync', async () => {
  const { calls, state, delays, resource } = await failedPublication({ empty: true });
  assert.deepEqual(calls, ['read']);
  assert.equal(state.blocked, false);
  assert.deepEqual(delays, [10000]);
  assert.match(render(resource), /读到|读取/);
});

test('local completeness failures remain unconfirmed and identify the check that stopped the write', async () => {
  for (const [failedCheck, tag] of [['blocks', 'CHECK-BLOCKS'], ['heads', 'CHECK-HEAD'], ['manifest', 'CHECK-SNAPSHOT']]) {
    const { calls, state, text } = await failedPublication({ failedCheck });
    assert.ok(state.failureCode.endsWith(tag), text);
    assert.equal(state.blocked, false);
    assert.equal(calls.includes('publish'), failedCheck !== 'blocks');
    assert.doesNotMatch(text, /进度码|系统云空间同步/);
  }
});

test('only numeric native error codes reach the write diagnostic and saved provider state', async () => {
  const error = { code: 14800000, message: 'private.example token=secret' };
  for (const options of [{ blocks: error }, { localError: error }]) {
    const { state, text } = await failedPublication(options);
    assert.match(text, /14800000/);
    assert.doesNotMatch(JSON.stringify(state) + text, /private.example|secret|进度码/);
  }
});

test('a full read supersedes a stale summary before comparing the write parent', async () => {
  const { provider, params, calls } = publication();
  provider.lastHeadParents = { commitId: 'stale', headCommitIds: ['stale'] };
  provider.chunkRepository.readMaterializedHeads = async () => ({
    heads: [{ commitId: 'parent', snapshot: params.snapshot, history: {} }], hasAnyRows: true, needsBlockSync: false
  });
  const current = await provider.readState();
  assert.equal(current.commitId, params.parentCommitId);
  await provider.writeState(params);
  assert.deepEqual(calls, ['read', 'read', 'prepare', 'blocks', 'publish', 'heads', 'gc']);
});

test('a genuine concurrent change and an incomplete current head still stop publication', async () => {
  for (const heads of [[], [{ commitId: 'other' }]]) {
    const { provider, params, calls } = publication();
    provider.chunkRepository.readHeadSummaries = async () => ({ heads, hasAnyRows: true });
    await assert.rejects(provider.writeState(params), error => {
      assert.equal(isRetryableHuaweiSpaceBookmarkSyncError(error), heads.length === 0);
      assert.doesNotMatch(error.message, /commit=other/);
      return true;
    });
    assert.deepEqual(calls, ['read']);
  }
});

function settingsView(settings) {
  const view = Object.assign(Object.create(SyncExperienceViewModel.prototype), {
    syncFailurePresentationService: new SyncFailurePresentationService(),
    buildPersonalizationItems: () => [], buildGoalOptions: () => []
  });
  return view.buildState({ settings, experienceState: { suspended: false, historySelected: false },
    personalizationConfig: { lastSyncAt: 0 }, isSyncing: false, huaweiSpaceBookmarkUpgradeRequired: false });
}

test('manual sync and the saved settings page lead with the remedy and reserve codes for details', async () => {
  const { settings, outcome } = await failedPublication({ heads: 3 });
  const ui = new SyncFailurePresentationService();
  const coordinator = Object.assign(Object.create(SyncExperienceCoordinator.prototype), {
    syncFailurePresentationService: ui, networkAvailabilityService: { refresh: () => ({ available: true }) },
    loadContext: async () => ({ settings, experienceState: {}, activeProvider: 'huawei_space' }),
    automaticRuntime: { runManual: async () => ({ bookmark: outcome }) }
  });
  const dialog = await coordinator.runEnabledDomains('sync');
  const view = settingsView(settings);
  assert.equal(view.statusKind, 'attention');
  assert.equal(view.huaweiBookmarkInitializing, false);
  assert.match(render(dialog.title), /书签/);
  assert.equal(render(dialog.message), render(view.statusDetail));
  assert.match(render(view.statusDetail), /稍后/);
  assert.doesNotMatch(render(view.statusDetail), /BKM|进度码|没开|未开启/);
  assert.match(render(view.statusMessage), /已保留/);
  assert.match(dialog.bookmarkDiagnostics, /BKM-REMOTE-WRITE-001-HEAD/);
  assert.match(dialog.bookmarkDiagnostics, /进度码 3/);
  assert.match(dialog.bookmarkDiagnostics, /更新书签版本/);
  assert.equal(view.statusDiagnostics, dialog.bookmarkDiagnostics);
  assert.equal(dialog.retryAction, 'sync');
});

test('old reports use only recognized causes, with an honest fallback when evidence is missing', async () => {
  const { settings } = await failedPublication({ heads: 6 });
  const bookmark = settings.providerStates.find(p => p.remoteKind === 'huawei_space').bookmark;
  Object.assign(bookmark, { failureCode: 'BKM-REMOTE-WRITE-001',
    failureDetail: '书签提交到同步源时未完成，本机内容和待同步状态已保留。',
    lastError: '华为云空间容量不足（进度码 6）。' });
  const restored = () => new AiraSyncConfigStore({ readSettings: async () => settings }).initialize();
  const quota = settingsView(await restored());
  assert.match(render(quota.statusDetail), /空间不足|剩余空间不足/);
  assert.match(quota.statusDiagnostics, /进度码 6/);
  bookmark.lastError = 'private.example token=secret 进度码 3';
  const unknown = settingsView(await restored());
  assert.match(render(unknown.statusDetail), /稍后/);
  assert.doesNotMatch(render(unknown.statusDetail) + unknown.statusDiagnostics, /secret|private.example|进度码|开启/);
  assert.match(unknown.statusDiagnostics, /BKM-REMOTE-WRITE-001/);
});

test('different confirmation failures give different guidance without inferring an account problem', async () => {
  const summaries = new Set();
  for (const options of [{ empty: true }, { failedCheck: 'manifest' }, { failedCheck: 'blocks' },
    { failedCheck: 'heads' }, { blocks: 2 }, { blocks: 6 }]) {
    const { resource } = await failedPublication(options);
    const copy = render(resource);
    assert.doesNotMatch(copy, /BKM-|进度码|开关|登录|同步源|快照|G8/);
    assert.match(copy, /重试|再试|检查|腾出/);
    summaries.add(copy);
  }
  assert.equal(summaries.size, 6);
});

test('copyable details never echo unknown error text, and preserve an unrecognized numeric progress result', async () => {
  const { settings } = await failedPublication({ blocks: 99 });
  const view = settingsView(settings);
  assert.match(view.statusDiagnostics, /进度码 99/);
  assert.doesNotMatch(render(view.statusDetail), /99|进度码/);
  const ui = new SyncFailurePresentationService();
  const notice = ui.buildBookmarkFailurePresentation({ remoteKind: 'huawei_space', operationName: '书签同步',
    failure: { code: 'BKM-REMOTE-WRITE-001-SECRET', stage: 'remote_commit', safeDetail: 'private.example 进度码 3' } });
  assert.doesNotMatch(render(notice.summary) + notice.diagnostics, /private.example|进度码|SECRET/);
  assert.match(notice.diagnostics, /BKM-UNKNOWN-001/);
});

test('a single failure opens the details dialog and only an explicit copy sends the safe diagnostic', async () => {
  const copied = [];
  function component(file, names) {
    const source = fs.readFileSync(path.join(root, 'app/components/sync', file + '.ets'), 'utf8');
    const methods = names.map(name => {
      const start = source.indexOf('  private ' + name + '(');
      assert.notEqual(start, -1, name);
      return source.slice(start, source.indexOf('\n  }', start) + 4);
    });
    const js = ts.transpileModule('class Component { ' + methods.join('\n') + ' }; Component;', {
      compilerOptions: { target: ts.ScriptTarget.ES2020 }
    }).outputText;
    return vm.runInNewContext(js, { $r: name => name, BrowserClipboardService: class {
      async copyText(request) { copied.push(request.value); return { message: 'copied' }; }
    } });
  }
  const Host = component('SyncExperienceHost',
    ['hasMultipleOutcomeLines', 'showMultipleOutcomeLines', 'hasVisibleOutcomeTitle']);
  const Details = component('SyncBookmarkFailureDetails', ['resetDetails', 'async copyDetails']);
  const { settings, resource } = await failedPublication({ blocks: 2 });
  const diagnostics = settingsView(settings).statusDiagnostics;
  let opened = 0;
  const host = Object.assign(new Host(), { outcomeLinesDialogController: { open() { opened++; } } });
  assert.equal(host.showMultipleOutcomeLines({ title: 'sync', message: resource,
    bookmarkDiagnostics: diagnostics }, 'retry_change'), true);
  assert.equal(opened, 1);
  assert.equal(host.outcomeDialogLines[0], resource);
  const details = Object.assign(new Details(), { diagnostics: host.outcomeBookmarkDiagnostics, expanded: true,
    getUIContext: () => ({ getPromptAction: () => ({ showToast() {} }) }) });
  assert.deepEqual(copied, []);
  await details.copyDetails();
  assert.deepEqual(copied, [diagnostics]);
  details.resetDetails();
  assert.equal(details.expanded, false);
  host.showMultipleOutcomeLines({ title: 'other', messageLines: ['a', 'b'] }, 'confirm');
  assert.equal(host.outcomeBookmarkDiagnostics, '');
});

test('the next confirmed upload after a temporary outage clears pending work and the failure', async () => {
  const { runtime, service, state } = await scenario();
  let heads = ProgressCode.CLOUD_DISABLED;
  service.mergeAiraRemoteBookmarksForKind = async () => {
    const { provider, params } = publication({ heads });
    const { commitId } = await service.runBookmarkStage('remote_commit', () => provider.writeState(params));
    return { commitId, merged: true, blocked: false, summary: 'complete',
      remoteObservation: { commitId, bookmarkFolders: 0, bookmarkItems: 1 } };
  };
  const failed = await runtime.executeBookmarkDomain('sync', true, 'periodic', 'enabled-domain');
  assert.equal(failed.type, 'failed');
  assert.equal(state().failureCode, 'BKM-REMOTE-WRITE-001-HEAD');
  assert.equal(service.getAiraSyncSettings().pendingBookmarkSyncAt, 123);
  heads = ProgressCode.SUCCESS;
  const retried = await runtime.executeBookmarkDomain('sync', true, 'retry', 'enabled-domain');
  assert.equal(retried.type, 'completed', retried.message);
  assert.equal(state().health, 'healthy');
  assert.equal(state().failureCode, '');
  assert.equal(state().revision, retried.result.commitId);
  assert.equal(service.getAiraSyncSettings().pendingBookmarkSyncAt, 0);
});

test('an unchanged bookmark probe calls readHead on the provider instance', async () => {
  const { service } = await scenario();
  const { provider, params, calls } = publication();
  const baseline = { commitId: 'parent', snapshot: params.snapshot, history: {} };
  provider.chunkRepository.readHeadSummaries = async () => ({
    heads: [{ commitId: 'parent', bookmarkFolders: 0, bookmarkItems: 1, updatedAt: 1 }], hasAnyRows: true
  });
  service.bookmarkIdentityNoOpService = { matchesConfirmedHead: (_, head) => head.commitId === 'parent' };
  service.recordSuccessfulSync = async () => calls.push('confirmed');
  const run = await service.openBookmarkRecovery(service.getAiraSyncSettings(), 'huawei_space', 'bookmark');
  const result = await service.tryBookmarkIdentityNoOp(provider, 'huawei_space',
    { baselineCommitId: 'parent', baselineFolderCount: 0, baselineItemCount: 1 }, baseline, 0, run);
  assert.equal(result?.commitId, 'parent');
  assert.deepEqual(calls, ['read', 'confirmed']);
});

test('a changed or unavailable Huawei Head goes straight to full validation after a single probe', async () => {
  for (const failed of [false, true]) {
    const { service, config } = await scenario();
    const calls = [];
    const provider = {
      async readHead() {
        calls.push('summary');
        if (failed) throw new Error('summary unavailable');
        return { commitId: 'changed' };
      },
      async readState() { calls.push('full'); throw new Error('end of read fixture'); }
    };
    config.readBaseline = async () => ({ commitId: 'parent', snapshot: {}, history: {} });
    Object.assign(service, {
      resolveProviderId: () => 'huawei_space',
      confirmPendingRemoteWrites: async () => {},
      runBookmarkStage: (_stage, read) => read(),
      buildBookmarkIdentityNoOpProbe: () => ({ baselineCommitId: 'parent' }),
      bookmarkIdentityNoOpService: { isEligible: () => true, matchesConfirmedHead: () => false }
    });
    await assert.rejects(service.mergeAiraRemoteBookmarksWithResolution(
      { ...service.getAiraSyncSettings(), bookmarkGenerationInitializedAt: 1 }, provider, 'huawei_space'),
    /end of read fixture/);
    assert.deepEqual(calls, ['summary', 'full']);
  }
});

test('a cloud-unavailable bookmark read retains pending work and permits a later automatic run', async () => {
  const { service, runtime, state, delays } = await scenario();
  assert.equal(runtime.isBookmarkAutomaticSyncActive(), true);
  const outcome = await runtime.executeBookmarkDomain('sync', true, 'periodic', 'enabled-domain');
  assert.equal(outcome.type, 'failed');
  assert.match(outcome.message, /进度码 3/);
  assert.equal(outcome.failure.stage, 'remote_read_validation');
  assert.equal(state().health, 'unavailable');
  assert.equal(state().lastSuccessAt, 0);
  assert.equal(service.getAiraSyncSettings().pendingBookmarkSyncAt, 123);
  assert.equal(runtime.isBookmarkAutomaticSyncActive(), true);
  assert.doesNotMatch(state().lastError, misleading);
  await runtime.executeBookmarkDomain('sync', true, 'retry', 'enabled-domain');
  assert.deepEqual(delays, [10000, 30000]);
});

test('cloud quota and network policy still require intervention', async () => {
  for (const code of [5, 6, 7]) {
    const { runtime, state, delays } = await scenario(code);
    await runtime.executeBookmarkDomain('sync', true, 'periodic', 'enabled-domain');
    assert.equal(state().blocked, true);
    assert.equal(runtime.isBookmarkAutomaticSyncActive(), false);
    assert.deepEqual(delays, []);
  }
});

test('the lightweight bookmark read preserves the retry classification and distinct network error', async () => {
  for (const code of [ProgressCode.NETWORK_ERROR, ProgressCode.CLOUD_DISABLED, ProgressCode.NO_SPACE_FOR_ASSET]) {
    await assert.rejects(remote(AiraHuaweiSpaceRemoteStore, code).readHead(), error => {
      assert.equal(isRetryableHuaweiSpaceBookmarkSyncError(error), code !== ProgressCode.NO_SPACE_FOR_ASSET);
      assert.ok(error.message.includes('进度码 ' + code));
      return true;
    });
  }
});

test('one unavailable service produces one localized notice and preserves unrelated failures', async () => {
  const { runtime } = await scenario();
  const outcome = await runtime.executeBookmarkDomain('sync', false, 'manual', 'enabled-domain');
  const coordinator = Object.assign(Object.create(SyncExperienceCoordinator.prototype), {
    syncFailurePresentationService: new SyncFailurePresentationService()
  });
  const lines = coordinator.resolveManualSyncIssueLines([
    { domain: 'bookmark', ...outcome }, { domain: 'history', message: outcome.message },
    { domain: 'personalization', message: 'other failure' }
  ], 'huawei_space');
  assert.equal(lines.length, 2);
  assert.equal(lines[0].name, 'app.string.settings_sync_bookmark_fail_huawei_unavailable');
  assert.equal(lines[1].name, 'app.string.settings_sync_line_content_raw');
});

test('upgrading only reopens known transient blocks, never a quota or merge block', async () => {
  for (const [message, blocked] of [[legacy, false], [legacyEmpty, false], [legacyPending, false],
    ['华为云空间容量不足（进度码 6）。', true], ['书签冲突', true], ['BKM-REMOTE-WRITE-001', true]]) {
    const { config, reload, state } = await scenario();
    await config.saveProviderRuntimeState('huawei_space', 'unavailable', message, false, 'bookmark', undefined, true);
    Object.assign(state(), { blocked: true, lastError: message, lastSuccessAt: 100, revision: 'old' });
    const restored = await reload();
    const bookmark = restored.providerStates.find(p => p.remoteKind === 'huawei_space').bookmark;
    assert.equal(bookmark.blocked, blocked);
    assert.equal(bookmark.health, 'unavailable');
    assert.equal(bookmark.lastSuccessAt, 100);
    assert.equal(bookmark.revision, 'old');
    assert.equal(restored.pendingBookmarkSyncAt, 123);
    if (message === legacy) assert.match(bookmark.failureDetail, /进度码 3/);
    if (message === legacyPending || message === legacyEmpty) assert.match(bookmark.failureDetail, /暂时无法确认/);
    assert.doesNotMatch(bookmark.lastError, misleading);
  }
});

test('progress 3 cannot diagnose a switch or a failed login in either callback order', async () => {
  for (const first of [false, true]) {
    for (const [type, method] of [[HuaweiSpaceHistoryRemoteStore, 'peekHeadChecksum'],
      [AiraHuaweiSpaceRemoteStore, 'checkCapability'], [HuaweiSpaceConditionalSnapshotStore, 'readState']]) {
      await assert.rejects(remote(type, 3, first)[method](), error => {
        assert.doesNotMatch(error.message, misleading);
        assert.match(error.message, /进度码 3/);
        if (method === 'checkCapability') {
          const text = new HuaweiCloudSyncErrorMessageService().formatForAccountOperation(error, 'huawei-space-capability');
          assert.doesNotMatch(text, misleading);
        }
        return true;
      });
    }
    await remote(AiraHuaweiSpaceRemoteStore, ProgressCode.SUCCESS, first).checkCapability();
  }
});

test('permission denial does not speculate about the system switch', () => {
  const error = 'code=2001015, permission denied';
  const message = new HuaweiCloudSyncErrorMessageService().build(error, 'huawei_space');
  assert.doesNotMatch(message.userMessage, misleading);
  assert.equal(message.technicalMessage, error);
  const result = new SyncFailurePresentationService().build({
    serviceName: '华为云空间', operationName: '同步', errorMessage: error
  });
  assert.equal(result.summary.name, 'app.string.settings_sync_fail_huawei_denied');
});

test('a missing remote state and unusable baseline cannot diagnose a disabled switch', () => {
  const service = Object.assign(Object.create(SyncService.prototype), { projectSnapshotForChromeSync: () => null });
  assert.throws(() => service.reconcileRemoteStateForMerge('huawei_space', { snapshot: null, commitId: '' },
    { snapshot: null, commitId: null }), error => {
    assert.match(error.message, /待同步变更已保留/);
    assert.doesNotMatch(error.message, /系统云空间同步/);
    return true;
  });
});
