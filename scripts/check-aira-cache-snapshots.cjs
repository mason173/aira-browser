'use strict';
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { test } = require('node:test');
const vm = require('node:vm');
const ts = require('./lib/deveco-typescript.cjs');

const root = path.resolve(__dirname, '../AiraBrowser/entry/src/main/ets/core');
const directory = '/cache/web-tab-snapshots';
const day = 24 * 60 * 60 * 1000;
const code = new Map();
function load(relative, imports = {}) {
  if (!code.has(relative)) {
    code.set(relative, ts.transpileModule(fs.readFileSync(path.join(root, relative + '.ets'), 'utf8'), {
      compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2021 }
    }).outputText);
  }
  const exports = {};
  vm.runInNewContext(code.get(relative), {
    exports, Date: imports.Date ?? Date, ArrayBuffer, Uint8Array, $r: name => name,
    setTimeout: imports.setTimeout ?? setTimeout,
    require: name => imports[path.basename(name)] ?? {}
  });
  return exports[path.basename(relative)];
}

function fixture() {
  const files = new Map(), delays = [];
  let now = 1800000000000;
  const missing = () => Object.assign(Error('missing'), { code: 13900002 });
  const add = (name, size = 7, age = day * 2) => {
    const p = directory + '/' + name;
    files.set(p, { size, mtime: Math.floor((now - age) / 1000), isFile: () => true });
    return p;
  };
  const fileIo = {
    OpenMode: { READ_ONLY: 0, WRITE_ONLY: 1, CREATE: 2, TRUNC: 4 },
    access: async p => p === directory || files.has(p),
    listFile: async p => {
      assert.equal(p, directory);
      return [...files.keys()].map(key => key.slice(directory.length + 1));
    },
    lstat: async p => {
      if (p === directory) return { isDirectory: () => true };
      if (!files.has(p)) throw missing();
      return files.get(p);
    },
    open: async p => ({ fd: p }),
    write: async (p, data) => { add(path.basename(p), data.byteLength, 0); return data.byteLength; },
    read: async p => files.get(p).size,
    close: async () => {},
    unlink: async p => { if (!files.delete(p)) throw missing(); }
  };
  // A new evaluated module represents a new app process sharing the same disk.
  const boot = () => load('web/WebStateSnapshotStore', {
    Date: class extends Date { static now() { return now; } },
    '@kit.CoreFileKit': { fileIo },
    BrowsingActivitySignal: { sharedBrowsingActivitySignal: { isInteracting: () => true } },
    setTimeout(fn, ms) { delays.push(ms); queueMicrotask(fn); return delays.length; },
    AppRuntimeContext: { AppRuntimeContext: { getApplicationContext: () => ({ cacheDir: '/cache' }) } }
  });
  return { boot, fileIo, files, add, delays, advance: ms => { now += ms; } };
}

test('cold restore drops the snapshot path, then closing an unopened tab leaves a file for the next sweep', async () => {
  const f = fixture();
  const First = f.boot();
  const writer = new First();
  const nav = {
    sanitizePersistedRecord: record => ({ record }),
    resolveRecordRestorableNavigation: record => ({ url: record.url, source: 'record' })
  };
  const restore = new (load('browser/BrowserRestoreCoordinator'))(nav);
  const recovery = new (load('web/WebRecoveryManager'))(nav);
  const close = Object.create(load('browser/BrowserTabCloseCoordinator').prototype);
  close.profileBoundaryService = { isSessionEphemeral: () => false, buildBoundaryInput: () => ({}) };
  const active = { id: 'active', url: 'https://example.test/', isActive: true };
  const id = 'window-main-tab-1700000000000-2';
  const snapshot = await writer.saveSnapshot(id, new Uint8Array(123));
  const tab = { id, url: active.url, isActive: false, webStatePath: snapshot.path };
  assert.equal(close.buildCloseTabCleanupPlan([active, tab], active.id, id).shouldDeleteSnapshot, true);
  const cold = restore.buildColdRestoreResolution(recovery, [active, tab]).records;
  assert.equal(cold[1].webStatePath, '');
  assert.equal(close.buildCloseTabCleanupPlan(cold, active.id, id).shouldDeleteSnapshot, false);
  const Next = f.boot();
  const cleaner = new Next();
  assert.equal(await cleaner.pruneOrphans(async () => []), 0, 'grace period after a restart');
  f.advance(2 * day);
  assert.equal(await cleaner.pruneOrphans(async () => []), 123);
  assert.equal(f.files.size, 0);
  assert.equal(await cleaner.pruneOrphans(async () => []), 0);
});

test('maintenance protects new writes and restores across windows regardless of age', async () => {
  const f = fixture();
  const Store = f.boot();
  const first = new Store(), second = new Store();
  const old = f.add('window-b-tab-1-2-restored.bin');
  const saved = await first.saveSnapshot('window-a-tab-1-1', new Uint8Array(12));
  assert.equal((await second.loadSnapshot(old)).byteLength, 7);
  f.advance(3 * day);
  assert.equal(await new Store().pruneOrphans(async () => []), 0);
  assert.equal(await second.deleteSnapshotIfExists(saved.path), true);
  assert.equal(await first.deleteSnapshotIfExists(saved.path), false);
  assert.deepEqual([...f.files.keys()], [old]);
});

test('opening a recently closed tab protects its state even before the controller attaches', async () => {
  const f = fixture();
  const Store = f.boot();
  const p = f.add('window-main-tab-1-5.bin');
  const lifecycle = Object.create(load('browser/BrowserWebPageLifecycleApplicationCoordinator').prototype);
  lifecycle.dependencies = { webStateSnapshotStore: new Store() };
  const close = Object.create(load('browser/BrowserTabCloseCoordinator', {
    AppResourceText: { resolveAppResourceText: value => value }
  }).prototype);
  close.dependencies = {
    resolveWebPageLifecycleCoordinator: () => lifecycle,
    tabSwitchCoordinator: { synchronizeWebTabsAndPreviewAssets() {}, synchronizeAfterTabChange() {} },
    recentlyClosedApplicationCoordinator: { acceptRestoredRecords() {} },
    resolveTabSessionPersistenceCoordinator: () => ({ persist() {} })
  };
  const id = 'window-main-tab-1-5-restored';
  close.applySingleRestoreResult({
    restoredTabId: id, activeTabId: id, tabs: [{ id, webStatePath: p }], remainingRecords: []
  }, {
    persistActiveTabSnapshot() {}, applyRestoredTabState() {}, requestCloseTabsOverview() {}, setHelperMessage() {}
  });
  assert.equal(await new Store().pruneOrphans(async () => []), 0);
  assert.equal((await new Store().loadSnapshot(p)).byteLength, 7);
});

test('persisted paths protect unopened windows and recent tabs until their references disappear', async () => {
  const f = fixture();
  const Store = f.boot();
  const first = f.add('window-a-tab-1-3.bin');
  const last = f.add('window-b-tab-2-2.bin');
  const db = Object.create(load('../data/database/BrowserDatabase', {
    BookmarkSearchIndexRepository: { BookmarkSearchIndexRepository: class {} }
  }).prototype);
  const retained = [[first, ''], ['', JSON.stringify({ webStatePath: last })], ['', '{}']];
  let partial = true, closed = 0;
  db.getStore = async () => ({ querySql: async sql => {
    assert.match(sql, /web_state_path.*tab_sessions.*UNION ALL.*tab_payload.*recently_closed_tabs/s);
    assert.doesNotMatch(sql, /json_extract/i);
    let row = -1;
    return { rowCount: retained.length, getColumnIndex: key => ['web_state_path', 'tab_payload'].indexOf(key),
      goToNextRow: () => ++row < (partial ? 1 : retained.length),
      getString: i => retained[row][i], close() { closed++; } };
  } });
  const sweep = () => new Store().pruneOrphans(() => db.listPersistedSnapshotPaths());
  await assert.rejects(sweep(), /[Ii]ncomplete/);
  assert.equal(f.files.size, 2);
  partial = false;
  assert.equal(await sweep(), 0);
  retained.shift();
  retained.push(['', '{bad']);
  await assert.rejects(sweep());
  assert.equal(f.files.size, 2);
  retained.pop();
  assert.equal(await sweep(), 7);
  assert.deepEqual([...f.files.keys()], [last]);
  assert.equal(closed, 4);
});

test('large sweeps yield to gestures and skip path traversal in saved metadata', async () => {
  const f = fixture();
  const Store = f.boot();
  for (let i = 0; i < 70; i++) f.add('window-a-tab-1-' + i + '.bin');
  const store = new Store();
  assert.equal(await store.pruneOrphans(async () => []), 490);
  assert.ok(f.delays.filter(ms => ms > 0).length >= 2);
  const outside = f.add('../tab-1-9.bin');
  assert.equal(await store.loadSnapshot(outside), undefined);
  assert.equal(await store.deleteSnapshotIfExists(outside), false);
  assert.ok(f.files.has(outside));
  const legacy = await store.saveSnapshot('legacy.id+name', new Uint8Array(3));
  assert.equal((await store.loadSnapshot(legacy.path)).byteLength, 3);
});

test('an asynchronous metadata lookup must recheck for a competing restore before unlink', async () => {
  const f = fixture();
  const Store = f.boot();
  const p = f.add('window-main-tab-1-2.bin');
  const lstat = f.fileIo.lstat;
  f.fileIo.lstat = async file => {
    const stat = await lstat(file);
    if (file === p) await new Store().loadSnapshot(p);
    return stat;
  };
  assert.equal(await new Store().pruneOrphans(async () => []), 0);
  assert.ok(f.files.has(p));
});

test('an old pending unlink cannot remove a fresh write from a second window', async () => {
  const f = fixture();
  const Store = f.boot();
  const id = 'window-main-tab-1-3';
  const p = f.add(id + '.bin');
  const unlink = f.fileIo.unlink;
  let started, resume;
  const paused = new Promise(resolve => { started = resolve; });
  const gate = new Promise(resolve => { resume = resolve; });
  f.fileIo.unlink = async file => { started(); await gate; await unlink(file); };
  const sweep = new Store().pruneOrphans(async () => []);
  await paused;
  const save = new Store().saveSnapshot(id, new Uint8Array(13));
  const read = new Store().loadSnapshot(p);
  await new Promise(resolve => setImmediate(resolve));
  assert.equal(f.files.get(p).size, 7);
  resume();
  assert.equal(await sweep, 7);
  assert.equal((await save).size, 13);
  assert.equal((await read).byteLength, 13);
  assert.equal(f.files.get(p).size, 13);
});

test('only old regular tab files in the dedicated directory qualify', async () => {
  const f = fixture();
  const Store = f.boot();
  f.add('tab-1-9.bin');
  f.add('window-a-tab-42-3-restored-123-restored.bin', 9);
  f.add('unknown.bin');
  f.add('tab-2-3.bin.tmp');
  f.add('../tab-123-1.bin');
  f.add('tab-9-1.bin', 1, -day);
  const link = f.add('tab-3-2.bin');
  f.files.get(link).isFile = () => false;
  assert.equal(await new Store().pruneOrphans(async () => []), 16);
  assert.equal(f.files.size, 5);
  f.fileIo.lstat = async () => ({ isDirectory: () => false });
  f.fileIo.listFile = async () => assert.fail('followed a non-directory root');
  assert.equal(await new Store().pruneOrphans(async () => []), 0);
});

test('missing paths are benign, real cleanup failures propagate and do not poison the queue', async () => {
  const f = fixture();
  const Store = f.boot();
  const store = new Store();
  f.add('window-main-tab-1-4.bin');
  const unlink = f.fileIo.unlink;
  f.fileIo.unlink = async () => { throw Object.assign(Error('denied'), { code: 13900012 }); };
  await assert.rejects(store.pruneOrphans(async () => []), /denied/);
  f.fileIo.unlink = unlink;
  assert.equal(await store.pruneOrphans(async () => []), 7);
  f.fileIo.listFile = async () => { throw Object.assign(Error('missing'), { code: 13900002 }); };
  assert.equal(await store.pruneOrphans(async () => []), 0);
});
