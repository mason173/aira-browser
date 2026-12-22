'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const { test } = require('node:test');
const ts = require('./lib/deveco-typescript.cjs');
const source = fs.readFileSync(path.resolve(__dirname,
  '../AiraBrowser/entry/src/main/ets/services/web/BrowserCacheStorageStats.ets'), 'utf8');
const code = ts.transpileModule(source, { compilerOptions: {
  module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2021
} }).outputText;
const GiB = 1024 ** 3;

function fixture(options = {}) {
  const entries = new Map([['/app', 'dir'], ['/module', 'dir']]);
  const reads = [], lists = [], priorities = [];
  function add(name, value) {
    for (let dir = path.dirname(name); dir !== '/' && !entries.has(dir); dir = path.dirname(dir)) {
      entries.set(dir, 'dir');
    }
    entries.set(name, value);
  }
  let worker = false;
  const taskpool = {
    Priority: { LOW: 2 },
    Task: class { constructor(name, fn, ...args) { Object.assign(this, { fn, args }); } },
    async execute(task, priority) {
      priorities.push(priority);
      if (options.noWorker) throw Error('worker unavailable');
      worker = true;
      try { return structuredClone(task.fn(...task.args)); } finally { worker = false; }
    }
  };
  const fileIo = {
    lstatSync(name) {
      reads.push(name);
      assert.ok(worker);
      const value = entries.get(name);
      if (value === undefined) throw Object.assign(Error('missing'), { code: 13900002 });
      if (value === 'denied') throw Object.assign(Error('denied'), { code: 13900012 });
      return { isDirectory: () => value === 'dir', isSymbolicLink: () => value === 'link',
        isFile: () => typeof value === 'number', size: value };
    },
    listFileSync(dir) {
      lists.push(dir);
      assert.ok(worker);
      if (dir === options.unreadable) throw Error('listing failed');
      return [...entries.keys()].filter(name => path.dirname(name) === dir).map(name => path.basename(name));
    }
  };
  const storageStatistics = { async getCurrentBundleStats() {
    if (options.noStats) throw Error('stats unavailable');
    return { cacheSize: options.bytes ?? 7 * GiB, appSize: 5, dataSize: 8 * GiB };
  } };
  const AppRuntimeContext = {
    getApplicationContext() { if (options.noApp) throw Error(); return { cacheDir: '/app' }; },
    getUIAbilityContext() { if (options.noModule) throw Error(); return { cacheDir: '/module' }; }
  };
  const libraries = { '@kit.ArkTS': { taskpool }, '@kit.CoreFileKit': { fileIo, storageStatistics },
    '../../app/runtime/AppRuntimeContext': { AppRuntimeContext } };
  const api = {};
  vm.runInNewContext(code, { exports: api, require: id => libraries[id] });
  return { add, reads, lists, priorities, ...api };
}

test('system-only requests do not walk directories and distinguish empty, failed and invalid totals', async () => {
  for (const [options, expected] of [[{}, 7 * GiB], [{bytes: 0}, 0], [{noStats: true}, undefined],
    [{bytes: -1}, undefined], [{bytes: NaN}, undefined]]) {
    const f = fixture(options);
    assert.equal(await f.readSystemCacheBytes(), expected);
    assert.deepEqual(f.priorities, []);
    assert.deepEqual(f.reads, []);
  }
});

test('one low-priority worker measures each tree once, with web/Cache as a subset and all preview windows', async () => {
  const f = fixture();
  f.add('/app/web/Cache/Cache_Data/big', 4 * GiB);
  f.add('/app/web/Cache/index', 2);
  f.add('/app/web/Code Cache/Cache/x', 99);
  f.add('/app/web/other', 23);
  f.add('/app/tab-preview-images/a/a.jpg', 5);
  f.add('/app/tab-preview-images/b/b.jpg', 7);
  f.add('/app/web-tab-snapshots/tab.bin', 17);
  f.add('/app/site-icons/x', 3);
  f.add('/module/image_file_cache/y', 11);
  f.add('/app/image_file_cache/not-the-module', 800);
  f.add('/app/reader-mode-images/z', 600);
  assert.deepEqual({ ...await f.readBrowserCacheStorageStats() }, {
    systemBytes: 7 * GiB, webBytes: 4 * GiB + 124, webResourceBytes: 4 * GiB + 2,
    previewBytes: 12, snapshotBytes: 17, iconBytes: 3, platformImageBytes: 11
  });
  assert.deepEqual(f.priorities, [2]);
  assert.equal(f.lists.length, new Set(f.lists).size);
  assert.equal(f.reads.filter(name => name.endsWith('/big')).length, 1);
  assert.ok(!f.lists.includes('/app') && !f.lists.includes('/module'));
});

test('a failed subtree never becomes a partial total or hides independent categories', async () => {
  const f = fixture({ noStats: true, unreadable: '/app/web/other' });
  f.add('/app/web/Cache/a', 230);
  f.add('/app/web/other/a', 5);
  f.add('/app/site-icons/ok', 10);
  f.add('/app/site-icons/missing-permissions', 'denied');
  f.add('/module/image_file_cache/x', 8);
  const result = await f.readBrowserCacheStorageStats();
  assert.equal(result.systemBytes, undefined);
  assert.equal(result.webBytes, undefined);
  assert.equal(result.webResourceBytes, 230);
  assert.equal(result.iconBytes, undefined);
  assert.equal(result.snapshotBytes, 0);
  assert.equal(result.previewBytes, 0);
  assert.equal(result.platformImageBytes, 8);
  f.add('/app/web/Cache/a', 'denied');
  assert.equal((await f.readBrowserCacheStorageStats()).webResourceBytes, undefined);
});

test('symbolic links are never followed, including a link at the web root', async () => {
  const f = fixture();
  f.add('/app/web', 'link');
  f.add('/app/web/Cache/big', 4 * GiB);
  f.add('/app/site-icons/link', 'link');
  f.add('/app/site-icons/link/nested', 123);
  f.add('/app/site-icons/img', 12);
  const result = await f.readBrowserCacheStorageStats();
  assert.equal(result.iconBytes, 12);
  assert.ok(!f.reads.some(name => name.startsWith('/app/web/') || name.endsWith('/nested')));
  assert.ok(!f.lists.includes('/app/web') && !f.lists.includes('/app/site-icons/link'));
});

test('missing context or worker leaves unavailable fields unknown without main-thread fallback', async () => {
  const app = await fixture({ noModule: true }).readBrowserCacheStorageStats();
  assert.equal(app.platformImageBytes, undefined);
  assert.equal(app.webBytes, 0);
  assert.equal(app.webResourceBytes, 0);
  const module = await fixture({ noApp: true }).readBrowserCacheStorageStats();
  assert.equal(module.previewBytes, undefined);
  assert.equal(module.platformImageBytes, 0);
  const f = fixture({ noWorker: true });
  const result = await f.readBrowserCacheStorageStats();
  assert.equal(result.systemBytes, 7 * GiB);
  assert.equal(result.webBytes, undefined);
  assert.equal(result.platformImageBytes, undefined);
  assert.deepEqual(f.reads, []);
});
