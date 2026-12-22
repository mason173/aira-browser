#!/usr/bin/env node
'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const { test } = require('node:test');
const ts = require('./lib/deveco-typescript.cjs');

const root = path.join(__dirname, '../AiraBrowser/entry/src/main/ets');
const cache = '/cache/tab-preview-images';
const MiB = 1024 * 1024;
const day = 86400000;
const now = 1800000000000;
const code = new Map();
function missing() { return Object.assign(Error('missing'), { code: 13900002 }); }
function gate() {
  let open;
  const promise = new Promise(resolve => { open = resolve; });
  return { open, promise };
}

function fixture() {
  const files = new Map(), dirs = new Set(), seen = [], delays = [];
  const options = { interacting: false };
  let inode = 0;
  function add(scope, name, size, age = 10) {
    const p = cache + '/' + scope + '/' + name;
    dirs.add(cache);
    dirs.add(path.dirname(p));
    files.set(p, { size, mtime: (now - age * day) / 1000, ino: ++inode, isFile: () => true, isDirectory: () => false });
    return p;
  }
  function image(scope, tab, size, age = 10) {
    return add(scope, tab + '-shared-' + (now - age * day) + '.jpg', size, age);
  }
  const fileIo = {
    OpenMode: {},
    listFile: async dir => {
      if (!dirs.has(dir)) throw missing();
      return [...dirs, ...files.keys()].filter(p => path.dirname(p) === dir).map(f => path.basename(f));
    },
    lstat: async p => {
      if (dirs.has(p)) return { isDirectory: () => true, isFile: () => false };
      if (!files.has(p)) throw missing();
      return files.get(p);
    },
    unlink: async p => {
      if (!files.delete(p)) throw missing();
      seen.push(p);
    },
    access: async p => dirs.has(p) || files.has(p)
  };
  const modules = new Map();
  const mocks = {
    '@kit.CoreFileKit': { fileIo, fileUri: { getUriFromPath: p => 'file://' + p } },
    '@kit.ArkData': { relationalStore: { RdbPredicates: class { constructor(name) { this.name = name; } } } },
    '@kit.ArkTS': { util: { TextEncoder: { create: () => new TextEncoder() }, TextDecoder: { create: () => new TextDecoder() } } },
    '@kit.PerformanceAnalysisKit': { hilog: { info() {}, warn() {} } },
    BrowsingActivitySignal: { sharedBrowsingActivitySignal: { isInteracting: () => options.interacting } },
    AppRuntimeContext: { AppRuntimeContext: { getApplicationContext: () => ({ cacheDir: '/cache' }) } },
    DocumentViewerService: { DocumentViewerService: class {} },
    BookmarkSearchIndexRepository: { BookmarkSearchIndexRepository: class {} }
  };
  function load(relative) {
    if (modules.has(relative)) return modules.get(relative);
    if (!code.has(relative)) {
      const source = fs.readFileSync(path.join(root, relative + '.ets'), 'utf8');
      const compiled = ts.transpileModule(source, { compilerOptions: {
        module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2021
      }, reportDiagnostics: true });
      assert.equal(compiled.diagnostics.length, 0);
      code.set(relative, compiled.outputText);
    }
    const exports = {};
    modules.set(relative, exports);
    vm.runInNewContext(code.get(relative), {
      exports, Date: class extends Date { static now() { return now; } },
      setTimeout(fn, delay) { delays.push(delay); queueMicrotask(fn); return delays.length; },
      require(id) {
        if (id === './BrowserTabPreviewCacheMaintenance' || id === './BrowserCacheBudget') {
          return load('services/web/' + path.basename(id));
        }
        return mocks[id] ?? mocks[path.basename(id)] ?? {};
      }
    }, { filename: relative });
    return exports;
  }
  const Store = load('services/web/BrowserTabPreviewCacheStore').BrowserTabPreviewCacheStore;
  return { files, seen, fileIo, image, add, Store, load, options, delays,
    prune: (ids = []) => Store.pruneOrphans(async () => ids) };
}

test('previews share one budget across windows and retain complete JPEG/metadata pairs', async () => {
  const f = fixture();
  const first = f.image('window-old', 'old', 12 * MiB, 5);
  const firstMeta = f.add('window-old', 'old-shared-meta.json', 90, 5);
  const kept = [f.image('window-new', 'second', 14 * MiB, 3), f.add('window-new', 'second-shared-meta.json', 40, 3),
    f.image('window-old', 'third', 14 * MiB, 2), f.image('window-main', 'live', 8 * MiB, 20)];
  assert.equal(await f.prune(['live']), 12 * MiB + 90);
  assert.deepEqual(f.seen, [first, firstMeta]);
  assert.ok(kept.every(p => f.files.has(p)));
  assert.equal(await f.prune(['live']), 0);
});

test('retained, recently written, unrelated and symlinked entries survive even above the budget', async () => {
  const f = fixture();
  f.image('window-main', 'active_a', 50 * MiB, 50);
  f.add('window-main', 'active_a-shared-meta.json', 98);
  f.image('window-second', 'active_a', 8 * MiB, 50);
  f.image('window-main', 'new', 5 * MiB, 0.01);
  f.add('window-main', 'unrecognized.jpg', 111);
  f.add('window-main', 'unknown.json', 111);
  f.add('window-main', 'tab-11.bin', 12);
  const symlink = f.image('window-main', 'link', 80 * MiB);
  f.files.get(symlink).isFile = () => false;
  const legacy = f.add('window-old', 'stale-103500.jpg', 23);
  assert.equal(await f.prune(['active:a']), 23);
  assert.deepEqual(f.seen, [legacy]);
});

test('old unreferenced images and abandoned sidecars expire even under budget, without touching other data', async () => {
  const f = fixture();
  assert.equal(await f.prune(), 0);
  f.image('window-old', 'gone', 320);
  f.add('window-old', 'gone-shared-meta.json', 12);
  f.add('window-old', 'missing-shared-meta.json', 10);
  f.add('window-old', 'partial-shared-100.jpg.part', 55);
  assert.equal(await f.prune(), 397);
  assert.equal(f.files.size, 0);
});

test('a read in another store started before or during cleanup blocks deletion of its preview', async () => {
  for (const early of [true, false]) {
    const f = fixture();
    const store = new f.Store();
    store.setScopeId('window-second');
    f.image('window-second', 'busy', 60 * MiB, 50);
    const scan = gate(), resume = gate(), read = gate(), finish = gate();
    store.readSharedSnapshotMetadata = async () => { read.open(); await finish.promise; return { width: 1, height: 2 }; };
    let work;
    if (early) {
      work = store.restoreSharedSnapshotImageInfo('busy');
      await read.promise;
    }
    const prune = f.Store.pruneOrphans(async () => { scan.open(); await resume.promise; return []; });
    await scan.promise;
    if (!early) {
      work = store.restoreSharedSnapshotImageInfo('busy');
      await read.promise;
    }
    finish.open();
    assert.ok((await work).uri);
    resume.open();
    assert.equal(await prune, 0);
    assert.equal(f.files.size, 1);
  }
});

test('active JPEG write protects older source and metadata; a concurrent replacement is rechecked', async () => {
  const f = fixture(), begin = gate(), done = gate();
  const store = new f.Store();
  f.image('window-main', 'writing', 30 * MiB);
  f.add('window-main', 'writing-shared-meta.json', 44);
  f.image('window-main', 'other', 20 * MiB);
  store.packPreviewImage = async () => { begin.open(); await done.promise; throw Error('interrupted'); };
  const writing = store.savePreviewImageWithStats({}, 'writing-shared', {captureSource: 'web'});
  await begin.promise;
  const released = await f.Store.pruneOrphans(async () => {
    f.image('window-main', 'other', 20 * MiB);
    return [];
  });
  done.open();
  assert.equal((await writing).bytes, 0);
  assert.equal(released, 0);
  assert.equal(f.files.size, 3);
});

test('missing files are not counted, actual errors propagate and later runs can retry', async () => {
  const f = fixture();
  f.image('window-old', 'gone', 42);
  const unlink = f.fileIo.unlink;
  await assert.rejects(f.Store.pruneOrphans(async () => { throw Error('database unavailable'); }), /database unavailable/);
  f.fileIo.unlink = async () => { throw Error('write denied'); };
  await assert.rejects(f.prune(), /write denied/);
  assert.equal(f.files.size, 1);
  f.fileIo.unlink = async p => { f.files.delete(p); throw missing(); };
  assert.equal(await f.prune(), 0);
  f.fileIo.unlink = unlink;
  f.image('window-old', 'new', 17);
  assert.equal(await f.prune(), 17);
});

test('a failed JPEG unlink keeps its sidecar and does not block another group', async () => {
  const f = fixture();
  const held = f.image('window-main', 'held', 5);
  const metadata = f.add('window-main', 'held-shared-meta.json', 3);
  const free = f.image('window-main', 'free', 10);
  const unlink = f.fileIo.unlink;
  f.fileIo.unlink = async p => {
    if (p === held) throw Error('busy');
    await unlink(p);
  };
  await assert.rejects(f.prune(), /busy/);
  assert.ok(f.files.has(held) && f.files.has(metadata));
  assert.deepEqual(f.seen, [free]);
});

test('metadata reuse waits only on the affected in-flight unlink', async () => {
  const f = fixture(), start = gate(), finish = gate();
  const store = new f.Store();
  const sidecar = f.add('window-main', 'old-shared-meta.json', 7);
  const unlink = f.fileIo.unlink;
  f.fileIo.unlink = async p => { start.open(); await finish.promise; await unlink(p); };
  const pruning = f.prune();
  await start.promise;
  const saved = [];
  store.persistPreviewImage = async (_pixels, id) => {
    saved.push(id);
    f.add('window-main', id + '-meta.json', 8, 0);
    return { bytes: 8 };
  };
  const writing = store.savePreviewImageWithStats({}, 'old-shared', {});
  await store.savePreviewImageWithStats({}, 'other-shared', {});
  assert.deepEqual(saved, ['other-shared']);
  finish.open();
  await writing;
  assert.equal(await pruning, 7);
  assert.equal(f.files.get(sidecar).size, 8);
});

test('large cleanups yield between batches, and overlapping requests do not repeat writes', async () => {
  const f = fixture();
  f.options.interacting = true;
  for (let i = 0; i < 90; i++) f.image('window-' + (i % 4), 'old-' + i, 1);
  const counts = await Promise.all([f.prune(), f.prune()]);
  assert.equal(counts[0], 90);
  assert.equal(f.seen.length, 90);
  assert.ok(f.delays.filter(ms => ms > 0).length >= 2);
});

test('live and persisted id providers cover all windows, including inactive and private tabs', async () => {
  const f = fixture();
  const runtime = f.load('app/runtime/BrowserWindowRuntime').BrowserWindowRuntime;
  runtime.updateWindowTabSummary('main', 'a', ['a', 'b']);
  runtime.updateWindowTabSummary('private', 'c', ['c']);
  assert.deepEqual([...runtime.listRetainedTabIds()].sort(), ['a', 'b', 'c']);
  const db = new (f.load('data/database/BrowserDatabase').BrowserDatabase)();
  const ids = ['disk1', 'disk2'];
  let closed = 0, truncate = false;
  db.getStore = async () => ({ query: async (predicates, columns) => {
    assert.equal(predicates.name, 'tab_sessions');
    assert.deepEqual([...columns], ['id']);
    let next = 0;
    return { rowCount: ids.length, getColumnIndex: column => columns.indexOf(column),
      goToNextRow: () => next++ < (truncate ? 1 : ids.length), getString: () => ids[next - 1], close() { closed++; } };
  } });
  assert.deepEqual([...await db.listPersistedTabIds()], ids);
  truncate = true;
  await assert.rejects(db.listPersistedTabIds());
  assert.equal(closed, 2);
});
