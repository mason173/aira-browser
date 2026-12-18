#!/usr/bin/env node
'use strict';

// Restart SyncService with only durable state preserved. No provider, account or device is used.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { test } = require('node:test');
const vm = require('node:vm');
const ts = require('./lib/deveco-typescript.cjs');
const root = path.resolve(__dirname, '../AiraBrowser/entry/src/main/ets');
const history = { version: 1, epochId: 'history', retainedFrom: '2026-01-01T00:00:00Z' };
const time = '2026-02-01T00:00:00Z';
const modules = new Map();

function load(relative) {
  if (modules.has(relative)) return modules.get(relative);
  const filename = path.join(root, relative + '.ets');
  const code = ts.transpileModule(fs.readFileSync(filename, 'utf8'), {
    compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 }
  }).outputText;
  const exports = {};
  modules.set(relative, exports);
  vm.runInNewContext(code, { exports, Error, require(id) {
    if (id.endsWith('/SyncRecoveryJournal')) return { sharedSyncRecoveryJournal: {
      isSameScope: (initial, current) => initial.fixtureAccount === current.fixtureAccount,
      open: (settings, kind, domain) => settings.journal.open(kind, domain),
      peek: (settings, kind, domain) => settings.journal.entries.get(kind + '/' + domain)
    } };
    if (id.endsWith('/AiraSyncJankProbe')) return { AiraSyncJankProbe: { markExtra() {}, endExtra() {} } };
    if (id.endsWith('/HuaweiCloudSyncErrorMessageService')) return { HuaweiBookmarkFailureMessage: { Changed: 'CAS' } };
    if (id.endsWith('/AiraCloudBookmarkV4BootstrapModels')) {
      return { shouldAcknowledgeNativeAiraCloudBookmarkV4Activation: () => false };
    }
    if (id === '@kit.PerformanceAnalysisKit') return { hilog: { info() {} } };
    if (id.endsWith('/AiraSyncModels')) return load('common/models/AiraSyncModels');
    return {};
  } }, { filename });
  return exports;
}
const { SyncService } = load('services/sync/SyncService');
const { AiraBookmarkMergeService } = load('services/sync/AiraBookmarkMergeService');
const { AiraBookmarkIdentityNoOpService } = load('services/sync/AiraBookmarkIdentityNoOpService');

function snapshot(...ids) {
  return {
    meta: { version: 2, deviceId: 'phone', generatedAt: time },
    bookmarkFolders: [], tombstones: [],
    bookmarkItems: ids.map(id => ({ id, type: 'bookmark-item', title: id, url: 'https://example.invalid/' + id,
      parentId: null, updatedBy: 'phone', createdAt: time, updatedAt: time, revision: 1 })),
    bookmarkOrders: [{ type: 'bookmark-order', parentId: null, ids, updatedBy: 'phone', updatedAt: time, revision: 1 }]
  };
}
const ids = value => Array.from(value.bookmarkItems, row => row.id).sort();

function fixture(kind = 'aira_cloud') {
  const entries = new Map();
  const calls = [];
  const settings = { remoteKind: kind, pendingBookmarkSyncAt: 12, bookmarkGenerationInitializedAt: 1,
    additionalBackupEnabled: true, bookmarkSyncEnabled: true,
    journal: { entries, async open(provider, domain) {
      const key = provider + '/' + domain;
      const previous = entries.get(key);
      if (!previous) entries.set(key, { stage: 'reading', detail: '' });
      return { previous, async mark(stage, detail = '') {
        calls.push(stage);
        assert.doesNotMatch(detail, /example\.invalid|bookmarkItems|bookmarkFolders/);
        entries.set(key, { stage, detail });
      }, async complete() { calls.push('complete'); entries.delete(key); } };
    } } };
  const baseline = { snapshot: snapshot('first'), history, commitId: 'original' };
  const s = { settings, calls, entries, baseline, local: snapshot('first', 'second'), remote: baseline,
    writes: [], decisions: [], due: true };
  const store = {
    async readHead() { calls.push('head'); return { ...s.remote, hasBookmarkSummary: true, bookmarkFolders: 0,
      bookmarkItems: s.remote.snapshot.bookmarkItems.length }; },
    async readState() { calls.push('read'); s.beforeRead?.(); return s.remote; },
    async writeState(params) {
      calls.push('write');
      assert.equal(params.parentCommitId, s.remote.commitId);
      s.writes.push(params);
      const commitId = 'commit-' + s.writes.length;
      s.remote = { commitId, snapshot: params.snapshot, history };
      s.afterWrite?.();
      return { commitId, writtenAt: time };
    }
  };
  const merge = new AiraBookmarkMergeService();
  const config = {
    async readBaseline() { return s.baseline; },
    async writeBaseline(commitId, value, h) { calls.push('baseline'); s.baseline = { commitId, snapshot: value, history: h }; },
    async markBookmarkGenerationInitialized() {},
    async clearBookmarkSyncPending(expected) {
      if (expected === settings.pendingBookmarkSyncAt) settings.pendingBookmarkSyncAt = 0;
    },
    async saveProviderRuntimeState(_kind, state) { calls.push(state); }
  };
  const restart = () => Object.assign(Object.create(SyncService.prototype), {
    getAiraSyncSettings: () => ({ ...settings }), resolveProviderId: provider => provider,
    requireSyncConfigStore: () => config, isRemoteKindConfigured: () => true,
    workThrottle: { afterStage: async () => {}, beforeMainThreadWrite: async () => {} },
    runBookmarkStage: (_stage, fn) => fn(), confirmPendingRemoteWrites: async () => {},
    bookmarkIdentityNoOpService: new AiraBookmarkIdentityNoOpService(), bookmarkMergeService: merge,
    bookmarkHistoryService: {
      readConfirmedHistory: async () => history,
      confirm: async () => { calls.push('history'); s.afterBaseline?.(); },
      sameHistory: (a, b) => a?.epochId === b?.epochId,
      projectSnapshot: value => ({ snapshot: value }),
      planMerge: async (base, local, remote) => ({ history, requiresRemoteHistoryWrite: false,
        baselineSnapshot: base?.snapshot ?? null, localSnapshot: local, remoteSnapshot: remote.snapshot })
    },
    bookmarkDecisionService: { async decideCooperatively(input) {
      s.decisions.push(input);
      return merge.merge(input.baseline, input.local, input.remote, 'phone', undefined, input.deletionPolicy);
    } },
    isRemoteKindEnabled: () => true, shouldClearBookmarkSyncPendingAfterProviderSuccess: () => true,
    projectRemoteStateForBookmarkSync: value => value, projectSnapshotForChromeSync: value => value,
    buildFreshAiraBookmarkSnapshot: async (cached = false) => { calls.push(cached ? 'cached' : 'fresh'); return s.local; },
    bookmarkSnapshotService: {
      applyBookmarkSnapshotToLocalDb: async value => { calls.push('apply'); s.beforeApply?.(value); s.local = value;
        return { blocked: false }; },
      buildFreshBookmarkSnapshot: async () => s.local, purgeBookmarkTombstonesBefore: async () => {}
    },
    resolveBackupRemoteKinds: () => ['webdav'], createRemoteStoreForKind: () => store,
    additionalBackupPolicyService: { isEnabled: () => settings.additionalBackupEnabled,
      shouldWriteBackups: () => s.due && settings.additionalBackupEnabled },
    ensureBookmarkStageError: error => ({ originalError: error, failure: { safeDetail: error.message, code: 'test' } })
  });
  s.run = (switching = false) => restart().mergeAiraRemoteBookmarksWithResolution(
    { ...settings }, store, kind, 'merge', switching);
  s.backup = () => restart().writeBookmarkBackupSnapshots(settings, kind);
  s.initializeBackup = () => restart().writeAdditionalBookmarkBackup('webdav');
  return s;
}

for (const provider of ['aira_cloud', 'self_hosted', 'huawei_space', 'webdav']) {
  test(provider + ' confirms a lost write acknowledgement by re-reading, without republishing', async () => {
    const s = fixture(provider);
    s.afterWrite = () => { throw new Error('response lost'); };
    await assert.rejects(s.run(), /response lost/);
    assert.equal(s.entries.get(provider + '/bookmark')?.stage, 'remote_write');
    assert.equal(s.baseline.commitId, 'original');
    s.calls.length = 0;
    s.afterWrite = undefined;
    assert.equal((await s.run()).blocked, false);
    assert.ok(s.calls.includes('read') && s.calls.includes('fresh') && !s.calls.includes('head'));
    assert.equal(s.writes.length, 1);
    assert.equal(s.entries.size, 0);
    assert.equal(s.baseline.commitId, s.remote.commitId);
    assert.equal(s.settings.pendingBookmarkSyncAt, 0);
  });
}

test('a partial local apply cannot publish the incomplete batch as a new remote revision', async () => {
  const s = fixture();
  s.local = s.baseline.snapshot;
  s.remote = { snapshot: snapshot('first', 'second', 'third'), history, commitId: 'incoming' };
  s.beforeApply = () => {
    // Partially updated positions can have a newer synthetic order timestamp.
    s.local = snapshot('second', 'first');
    s.local.bookmarkOrders[0].updatedAt = '2026-02-02T00:00:00Z';
    throw new Error('batch interrupted');
  };
  await assert.rejects(s.run(), /batch interrupted/);
  assert.equal(s.entries.get('aira_cloud/bookmark')?.stage, 'local_apply');
  s.beforeApply = undefined;
  await s.run();
  assert.deepEqual(ids(s.local), ['first', 'second', 'third']);
  assert.deepEqual(Array.from(s.local.bookmarkOrders[0].ids), ['first', 'second', 'third']);
  assert.equal(s.writes.length, 0);
  assert.equal(s.entries.size, 0);
});

test('a malformed journal cannot drop a switch policy or silently authorize an overwrite', async () => {
  for (const detail of ['', '{}', 'null', '{"conservativeMerge":"no"}', '{']) {
    const s = fixture();
    s.entries.set('aira_cloud/bookmark', { stage: 'remote_write', detail });
    await assert.rejects(s.run());
    assert.equal(s.entries.size, 1);
    assert.equal(s.writes.length, 0);
    assert.equal(s.calls.includes('apply'), false);
  }
});

test('new edits during downtime are merged with the missing tail of a local batch', async () => {
  const s = fixture();
  s.local = s.baseline.snapshot;
  s.remote = { snapshot: snapshot('first', 'second', 'third'), history, commitId: 'incoming' };
  s.beforeApply = () => { s.local = snapshot('first', 'second'); throw new Error('interrupted'); };
  await assert.rejects(s.run(), /interrupted/);
  s.settings.pendingBookmarkSyncAt++;
  s.local = snapshot('first', 'second', 'later');
  s.beforeApply = undefined;
  await s.run();
  assert.deepEqual(ids(s.local), ['first', 'later', 'second', 'third']);
  assert.deepEqual(ids(s.remote.snapshot), ids(s.local));
  assert.equal(s.entries.size, 0);
});

test('a temporarily absent remote cannot be seeded with a partially applied tree', async () => {
  const s = fixture();
  s.local = s.baseline.snapshot;
  s.remote = { snapshot: snapshot('first', 'second', 'third'), history, commitId: 'incoming' };
  s.beforeApply = () => { s.local = snapshot('first', 'second'); throw new Error('interrupted'); };
  await assert.rejects(s.run(), /interrupted/);
  s.beforeApply = undefined;
  s.remote = { snapshot: null, history: null, commitId: null };
  await assert.rejects(s.run());
  assert.equal(s.writes.length, 0);
  assert.equal(s.entries.get('aira_cloud/bookmark').stage, 'local_apply');
});

test('after baseline persistence a matching Head cannot hide a new local edit', async () => {
  const s = fixture('huawei_space');
  s.afterBaseline = () => { throw new Error('checkpoint interrupted'); };
  await assert.rejects(s.run(), /checkpoint interrupted/);
  assert.equal(s.entries.get('huawei_space/bookmark')?.stage, 'checkpoint');
  s.afterBaseline = undefined;
  s.settings.pendingBookmarkSyncAt = 0;
  s.local = snapshot('first', 'second', 'later');
  s.calls.length = 0;
  await s.run();
  assert.ok(!s.calls.includes('head') && s.calls.includes('read'));
  assert.deepEqual(ids(s.remote.snapshot), ['first', 'later', 'second']);
  assert.equal(s.entries.size, 0);
});

test('interruption preserves switch policy for that target only', async () => {
  const s = fixture('webdav');
  s.settings.remoteKind = 'aira_cloud';
  s.afterWrite = () => { throw new Error('response lost'); };
  await assert.rejects(s.run(true), /response lost/);
  s.afterWrite = undefined;
  await s.run();
  assert.equal(s.decisions.at(-1).baseline, null);
  assert.equal(s.decisions.at(-1).deletionPolicy, 'preserve-live-on-provider-switch');
  assert.equal(s.entries.size, 0);
});

test('pending changes arriving before local apply are left intact for the next merge', async () => {
  const s = fixture();
  s.afterWrite = () => {
    s.settings.pendingBookmarkSyncAt++;
    s.local = snapshot('first', 'second', 'later');
  };
  await assert.rejects(s.run());
  assert.equal(s.settings.pendingBookmarkSyncAt, 13);
  assert.equal(s.baseline.commitId, 'original');
  s.afterWrite = undefined;
  await s.run();
  assert.deepEqual(ids(s.remote.snapshot), ['first', 'later', 'second']);
  assert.equal(s.entries.size, 0);
});

test('backup retry ignores cooldown only when enabled and validates the actual remote', async () => {
  const s = fixture();
  s.afterWrite = () => { throw new Error('response lost'); };
  await s.backup();
  assert.equal(s.entries.get('webdav/bookmark_backup')?.stage, 'remote_write');
  s.due = false;
  s.afterWrite = undefined;
  s.settings.additionalBackupEnabled = false;
  s.calls.length = 0;
  await s.backup();
  assert.equal(s.calls.length, 0);
  s.settings.additionalBackupEnabled = true;
  await s.backup();
  assert.equal(s.writes.length, 1);
  assert.ok(s.calls.includes('read') && s.calls.includes('healthy'));
  assert.equal(s.entries.size, 0);
});

test('an unrelated backup revision is never automatically overwritten or pulled into local data', async () => {
  const s = fixture();
  s.afterWrite = () => { throw new Error('response lost'); };
  await s.backup();
  s.afterWrite = undefined;
  s.remote = { snapshot: snapshot('other'), commitId: 'other', history };
  await s.backup();
  assert.equal(s.writes.length, 1);
  assert.deepEqual(ids(s.local), ['first', 'second']);
  assert.equal(s.entries.size, 1);
  assert.equal(s.calls.at(-1), 'degraded');
});

test('a changed account during a read cannot apply data or advance a baseline', async () => {
  const s = fixture('self_hosted');
  s.beforeRead = () => { s.settings.fixtureAccount = 'different'; };
  await assert.rejects(s.run());
  assert.equal(s.entries.size, 1);
  assert.equal(s.writes.length, 0);
  assert.equal(s.baseline.commitId, 'original');
  assert.ok(!s.calls.includes('apply'));
});

test('an unconfirmed write never advances the baseline and later conflicts stay blocked', async () => {
  const s = fixture();
  s.local = snapshot('first');
  s.local.bookmarkItems[0].title = 'local edit';
  s.afterWrite = () => {
    s.remote = { commitId: 'concurrent', history, snapshot: snapshot('first') };
    s.remote.snapshot.bookmarkItems[0].title = 'remote edit';
  };
  await assert.rejects(s.run(), /未能确认/);
  assert.equal(s.baseline.commitId, 'original');
  assert.equal(s.entries.get('aira_cloud/bookmark').stage, 'remote_write');
  assert.equal((await s.run()).blocked, true);
  assert.equal(s.settings.pendingBookmarkSyncAt, 12);
  assert.equal(s.entries.size, 1);
  assert.equal(s.writes.length, 1);
  assert.equal(s.local.bookmarkItems[0].title, 'local edit');
});

test('an acknowledged backup retry includes newer edits and requires the exact known parent', async () => {
  const s = fixture();
  s.afterWrite = () => { s.beforeRead = () => { throw new Error('confirmation lost'); }; };
  await s.backup();
  assert.equal(s.entries.get('webdav/bookmark_backup').stage, 'remote_write');
  s.afterWrite = s.beforeRead = undefined;
  s.settings.pendingBookmarkSyncAt++;
  s.local = snapshot('first', 'second', 'third');
  await s.backup();
  assert.equal(s.writes.length, 2);
  assert.equal(s.writes[1].parentCommitId, 'commit-1');
  assert.equal(s.writes[1].overwriteExisting, false);
  assert.deepEqual(ids(s.remote.snapshot), ids(s.local));
  assert.equal(s.entries.size, 0);
});

test('only explicit backup initialization may replace an unrelated WebDAV revision', async () => {
  const s = fixture();
  s.remote = { snapshot: snapshot('other'), commitId: 'other', history };
  await s.backup();
  assert.equal(s.writes.length, 0);
  assert.equal(s.entries.size, 1);
  await s.initializeBackup();
  assert.equal(s.writes.length, 1);
  assert.equal(s.writes[0].overwriteExisting, true);
  assert.equal(s.entries.size, 0);
});
