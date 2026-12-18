#!/usr/bin/env node
'use strict';

const assert = require('node:assert/strict');
const { execFileSync } = require('node:child_process');
const { createHash } = require('node:crypto');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { test } = require('node:test');
const vm = require('node:vm');
const ts = require('./lib/deveco-typescript.cjs');
const root = path.resolve(__dirname, '../AiraBrowser/entry/src/main/ets');
const compiled = new Map();

function settings(provider = 'self_hosted') {
  return {
    sourceId: 'test-device', remoteKind: provider, bookmarkSyncEnabled: true,
    personalizationSyncEnabled: true, additionalBackupEnabled: true, additionalBackupRemoteKinds: ['webdav'],
    webdav: { endpoint: 'https://private.invalid/a/', username: 'alice', password: 'private-password' },
    huaweiCloud: { uid: 'cloud-user', photoUrl: '', displayName: '', lastAuthAt: 2 },
    huaweiSpace: { uid: 'space-user', databaseName: 'db1', photoUrl: '', displayName: '', lastAuthAt: 1 },
    selfHosted: { baseUrl: 'https://server.invalid', instanceId: 'server-one',
      credentialId: 'paired-one', deviceToken: 'private-token' }
  };
}

// Each statement opens and closes a real SQLite file, including across VM restarts.
// Only the HarmonyOS binding is replaced. No network or user database is involved.
function fixture(t) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'aira-recovery-'));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  const db = path.join(dir, 'journal.db');
  const preferences = new Map();
  const statements = [];
  let fail;
  function sql(statement, params = []) {
    statements.push(statement);
    if (fail && fail.test(statement)) throw new Error('simulated storage failure');
    return JSON.parse(execFileSync('python3', ['-c', [
      'import sqlite3,sys,json',
      'db=sqlite3.connect(sys.argv[1],isolation_level=None)',
      'print(json.dumps(db.execute(*json.load(sys.stdin)).fetchall()))',
      'db.close()'
    ].join('\n'), db], { input: JSON.stringify([statement, params]), encoding: 'utf8' }));
  }
  const relationalStore = {
    SecurityLevel: { S1: 1 }, async getRdbStore() {
      return {
        close() {}, async executeSql(...args) { sql(...args); },
        async querySql(...args) {
          const rows = sql(...args);
          let i = -1;
          return { goToNextRow: () => ++i < rows.length, getString: c => rows[i][c], close() {} };
        }
      };
    }
  };
  function restart() {
    const modules = new Map();
    function load(name) {
      if (modules.has(name)) return modules.get(name);
      if (!compiled.has(name)) {
        compiled.set(name, ts.transpileModule(fs.readFileSync(path.join(root, name + '.ets'), 'utf8'), {
          compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 }
        }).outputText);
      }
      const mod = { exports: {} };
      modules.set(name, mod.exports);
      vm.runInNewContext(compiled.get(name), { module: mod, exports: mod.exports, Error,
        require(id) {
          if (id === '@kit.ArkData') return { relationalStore, preferences: {
            async getPreferences() {
              return { getSync: (key, fallback) => preferences.get(key) ?? fallback,
                putSync: (key, value) => preferences.set(key, value), flushSync() {} };
            }
          } };
          if (id === '@kit.PerformanceAnalysisKit') return { hilog: { warn() {} } };
          if (id === '@kit.ArkTS') return { util: {
            TextEncoder: { create: () => ({ encodeInto: value => new TextEncoder().encode(value) }) },
            Base64Helper: class { encodeToStringSync(value) { return Buffer.from(value).toString('base64'); } }
          } };
          if (id === '@kit.CryptoArchitectureKit') return { cryptoFramework: { createMd(algorithm) {
            const hash = createHash(algorithm);
            return { updateSync: blob => hash.update(blob.data), digestSync: () => ({ data: hash.digest() }) };
          } } };
          if (id.endsWith('/AppRuntimeContext')) return { AppRuntimeContext: { getApplicationContext: () => ({}) } };
          if (/\/(SyncRecoveryStore|SyncRecoveryJournal|AiraSyncModels)$/.test(id)) {
            return load(path.join(path.dirname(name), id));
          }
          return {};
        }
      }, { filename: name });
      return mod.exports;
    }
    return { journal: load('services/sync/SyncRecoveryJournal').sharedSyncRecoveryJournal,
      experience: () => new (load('data/sync/SyncExperienceStateStore').SyncExperienceStateStore)(),
      runtime: () => load('core/sync/SyncExperienceAutomaticRuntime').SyncExperienceAutomaticRuntime };
  }
  return { restart, sql, statements, fail: pattern => { fail = pattern; } };
}

test('restart commits a staged History binding only for the confirmed target and account', async t => {
  const f = fixture(t);
  for (const [provider, account, expected] of [
    ['huawei_space', 'original', 'original'],
    ['self_hosted', 'other-instance', 'original'],
    ['self_hosted', 'confirmed-instance', 'confirmed-instance']
  ]) {
    const before = f.restart().experience();
    await before.setHistorySelected(true, 'original');
    await before.stageHistoryBinding('self_hosted', 'confirmed-instance');
    const after = f.restart().experience();
    assert.equal((await after.initialize()).historyAccountUid, 'original');
    const state = await after.finishHistoryBinding(provider, account);
    assert.equal(state.historyAccountUid, expected);
    assert.equal((await f.restart().experience().initialize()).pendingHistoryBinding, undefined);
  }
  const before = f.restart().experience();
  await before.stageHistoryBinding('aira_cloud', 'original');
  const signedOut = await before.finishHistoryBinding('aira_cloud', '');
  assert.equal(signedOut.pendingHistoryBinding.accountUid, 'original');
  await before.setHistorySelected(false);
  assert.equal((await f.restart().experience().finishHistoryBinding('aira_cloud', 'original')).historySelected, false);
});

test('a fresh runtime recovers the last durable stage, including a second interrupted recovery', async t => {
  const f = fixture(t);
  const s = settings();
  const args = [s, s.remoteKind, 'personalization'];
  const first = await f.restart().journal.open(...args);
  assert.equal(first.previous, undefined);
  assert.equal((await f.restart().journal.peek(...args)).stage, 'reading');
  const detail = JSON.stringify({ before: 'dark', after: 'light' });
  await first.mark('local_apply', detail);
  const retry = await f.restart().journal.open(...args);
  assert.equal(retry.previous.stage, 'local_apply');
  assert.equal(retry.previous.detail, detail);
  const again = await f.restart().journal.open(...args);
  assert.equal(again.previous.detail, detail);
  await again.mark('checkpoint');
  assert.equal((await f.restart().journal.peek(...args)).stage, 'checkpoint');
  await again.complete();
  assert.equal((await f.restart().journal.pendingScopes()).size, 0);
});

test('recovery follows the device, provider, account, domain and primary source of WebDAV backups', async t => {
  const f = fixture(t);
  const j = f.restart().journal;
  const changes = {
    aira_cloud: s => { s.huaweiCloud.uid = 'another'; },
    huawei_space: s => { s.huaweiSpace.uid = 'another'; },
    self_hosted: s => { s.selfHosted.instanceId = 'another'; },
    webdav: s => { s.webdav.username = 'another'; }
  };
  for (const [provider, change] of Object.entries(changes)) {
    const s = settings(provider);
    await j.open(s, provider, 'bookmark');
    const scopes = await j.pendingScopes();
    assert.equal(j.plan(s, scopes).bookmark, true);
    assert.equal(j.plan(s, scopes).personalization, false);
    assert.equal(j.plan({ ...s, bookmarkSyncEnabled: false }, scopes).bookmark, false);
    assert.equal(j.plan({ ...s, sourceId: 'second-device' }, scopes).bookmark, false);
    s.webdav.password = 'rotated';
    s.selfHosted.deviceToken = 'rotated';
    assert.equal(j.plan(s, scopes).bookmark, true);
    change(s);
    assert.equal(j.plan(s, scopes).bookmark, false);
  }
  const s = settings();
  await j.open(s, 'webdav', 'personalization_backup');
  const scopes = await j.pendingScopes();
  assert.equal(scopes.size, 5);
  const reconnected = settings();
  reconnected.selfHosted.credentialId = 'different-pairing';
  assert.equal(j.isSameScope(s, reconnected, 'self_hosted', 'bookmark'), false);
  assert.equal(j.isSameScope(s, reconnected, 'webdav', 'bookmark_backup'), false);
  assert.equal(j.isSameScope(s, reconnected, 'webdav', 'bookmark'), true);
  assert.equal(j.plan(s, scopes).personalization, true);
  assert.equal(j.plan({ ...s, additionalBackupEnabled: false }, scopes).personalization, false);
  assert.equal(j.plan(settings('webdav'), scopes).personalization, false);
  assert.equal(j.plan(settings('aira_cloud'), scopes).personalization, false);
  s.huaweiSpace.lastAuthAt = 3;
  assert.equal(j.plan(s, scopes).personalization, false);
  s.huaweiSpace.lastAuthAt = 1;
  s.selfHosted.credentialId = 'new-pairing';
  assert.equal(j.plan(s, scopes).personalization, false);
  assert.doesNotMatch(JSON.stringify(f.sql('SELECT * FROM sync_recovery_v1')),
    /invalid|alice|private-token|private-password|space-user|cloud-user|server-one|paired-one|test-device/);
});

test('I/O failures, stale callbacks, bad stages and oversized details preserve the preceding record', async t => {
  const f = fixture(t);
  const j = f.restart().journal;
  const args = [settings(), 'self_hosted', 'history'];
  f.fail(/CREATE TABLE/);
  await assert.rejects(j.open(...args), /storage failure/);
  f.fail();
  const old = await j.open(...args);
  await old.mark('remote_write');
  const retry = await j.open(...args);
  await assert.rejects(old.complete(), /Stale/);
  await assert.rejects(old.mark('checkpoint'), /Stale/);
  await assert.rejects(retry.mark('local_apply', '数'.repeat(45000)), /limit/);
  f.fail(/INSERT|DELETE/);
  await assert.rejects(retry.mark('local_apply'), /storage failure/);
  await assert.rejects(retry.complete(), /storage failure/);
  f.fail();
  assert.equal((await f.restart().journal.peek(...args)).stage, 'remote_write');
  f.sql("UPDATE sync_recovery_v1 SET stage='future_stage'");
  await assert.rejects(f.restart().journal.open(...args), /Unknown/);
  assert.equal(f.sql('SELECT stage FROM sync_recovery_v1')[0][0], 'future_stage');
});

test('foreground recovery schedules through normal timers with no pending local edits or detail reads', async t => {
  const f = fixture(t);
  const s = settings();
  const j = f.restart().journal;
  await Promise.all(['bookmark_backup', 'personalization', 'history'].map(domain =>
    j.open(s, domain.endsWith('_backup') ? 'webdav' : s.remoteKind, domain)));
  f.statements.length = 0;
  const start = f.restart();
  const Runtime = start.runtime();
  const timers = new Map();
  let id = 0;
  const runtime = Object.assign(Object.create(Runtime.prototype), {
    appForeground: true, executionRunning: false, automaticGeneration: 1, personalizationRepositoriesReady: true,
    experienceStateStore: { async initialize() {}, getState: () => ({ suspended: false }) },
    syncService: { async initializeAiraSyncSettings() {}, getAiraSyncSettings: () => s },
    syncConfigStore: { getSettings: () => s },
    startNetworkRecovery() {}, isBookmarkAutomaticSyncActive: () => true, isHistoryAutomaticSyncActive: () => true,
    historyStartupQuietUntil: 130000, bookmarkAutomaticNotBefore: 0, personalizationAutomaticNotBefore: 0,
    historyAutomaticNotBefore: 0, bookmarkTimerId: -1, historyTimerId: -1, personalizationTimerId: -1,
    clock: { now: () => 100000, setTimeout(fn, delay) { timers.set(++id, { fn, delay }); return id; },
      clearTimeout(key) { timers.delete(key); } }
  });
  await runtime.runPendingBookmarksOnForegroundAsync();
  assert.equal(runtime.bookmarkHasPendingChanges, true);
  assert.equal(timers.get(runtime.historyTimerId).delay, 30000);
  assert.equal(timers.get(runtime.bookmarkTimerId).delay, 3000);
  assert.equal(timers.get(runtime.personalizationTimerId).delay, 3000);
  assert.equal(await runtime.scheduleInterruptedSync(), false);
  assert.deepEqual(f.statements.filter(q => q.startsWith('SELECT')), ['SELECT scope FROM sync_recovery_v1']);
  runtime.recoveryScanStarted = false;
  const delayed = runtime.scheduleInterruptedSync();
  runtime.appForeground = false;
  assert.equal(await delayed, false);
  assert.equal(runtime.recoveryScanStarted, false);
  runtime.appForeground = true;
  runtime.experienceStateStore.initialize = async () => {
    runtime.experienceStateStore.getState = () => ({ suspended: true });
  };
  timers.clear();
  assert.equal(await runtime.scheduleInterruptedSync(), false);
  assert.equal(timers.size, 0);
  assert.equal(runtime.recoveryScanStarted, false);
  runtime.experienceStateStore.getState = () => ({ suspended: true });
  assert.equal(await runtime.scheduleInterruptedSync(), false);
  assert.equal(runtime.recoveryScanStarted, false);
});
