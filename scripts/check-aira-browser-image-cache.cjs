'use strict';
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const { test } = require('node:test');
const ts = require('./lib/deveco-typescript.cjs');

const root = path.join(__dirname, '../AiraBrowser/entry/src/main/ets');
const MiB = 1024 * 1024;
const code = new Map();
function missing() { return Object.assign(new Error('Missing file'), { code: 13900002 }); }

function fixture() {
  const files = new Map(), dirs = new Set(), handles = new Map(), timers = [];
  const context = { cacheDir: '/cache' };
  const facts = { dismiss: undefined, gallery: async () => ['/gallery/photo'], engine: 0,
    deviceInfo: { sdkApiVersion: 26 }, storage: {}, measurements: 0 };
  const bytes = new Uint8Array(MiB);
  bytes.set([0x89, 0x50, 0x4e, 0x47]);
  function add(p, size, time = Date.now()) {
    dirs.add(path.dirname(p));
    files.set(p, { size, mtime: Math.floor(time / 1000), isFile: () => true });
  }
  const fileIo = {
    OpenMode: { WRITE_ONLY: 1, CREATE: 2, TRUNC: 4 },
    mkdir: async p => dirs.add(p),
    access: async p => files.has(p) || dirs.has(p),
    listFile: async p => {
      if (!dirs.has(p)) throw missing();
      return [...files.keys()].filter(f => path.dirname(f) === p).map(f => path.basename(f));
    },
    stat: async p => { if (!files.has(p)) throw missing(); return files.get(p); },
    lstat: async p => { if (!files.has(p)) throw missing(); return files.get(p); },
    open: async p => { const fd = Symbol(); add(p, 0); handles.set(fd, p); return { fd }; },
    close: async f => handles.delete(f.fd),
    write: async (fd, data, opts) => {
      const file = files.get(handles.get(fd));
      file.size = Math.max(file.size, (opts?.offset ?? 0) + data.byteLength);
      return data.byteLength;
    },
    unlink: async p => { if (!files.delete(p)) throw missing(); },
    rename: async (a, b) => { const file = files.get(a); if (!file) throw missing(); files.set(b, file); files.delete(a); }
  };
  const libraries = {
    '@kit.BasicServicesKit': {deviceInfo: facts.deviceInfo},
    BrowserCacheStorageStats: {
      readBrowserCacheStorageStats: async () => { facts.measurements++; return {...facts.storage}; },
      readSystemCacheBytes: async () => facts.storage.systemBytes
    },
    '@kit.CoreFileKit': { fileIo, fileUri: { getUriFromPath: p => 'file://' + p } },
    '@kit.ArkTS': { util: { generateRandomUUID: require('node:crypto').randomUUID } },
    '@kit.NetworkKit': { http: { RequestMethod: { GET: 1 }, HttpDataType: { ARRAY_BUFFER: 1 } } },
    '@kit.ArkWeb': { webview: { WebCookieManager: { fetchCookieSync: () => '' },
      WebviewController: { removeAllCache() { facts.engine++; if (facts.engineFails) throw Error('ArkWeb'); } } } },
    '@ohos.url': { default: { URL: { parseURL: s => new URL(s) } } },
    '@kit.PerformanceAnalysisKit': { hilog: { info() {}, warn() {} } },
    '@kit.ArkData': { uniformTypeDescriptor: { UniformDataType: { PNG: 'png' } } },
    '@kit.MediaLibraryKit': { photoAccessHelper: { getPhotoAccessHelper: () => ({ showAssetsCreationDialog: facts.gallery }),
      PhotoType: { IMAGE: 1 } } },
    '@kit.ShareKit': { systemShare: { SelectionMode: { SINGLE: 1 }, SharePreviewMode: { DEFAULT: 1 },
      SharedData: class {}, ShareController: class {
        on(event, fn) { if (event === 'dismiss') facts.dismiss = fn; }
        off() {}
        async show() { if (facts.shareFails) throw Error('share failed'); }
      } } },
    BrowserPrivacyRuntimeAdapter: { BrowserPrivacyRuntimeAdapter: class {} },
    BrowserModels: {
      buildBrowserDataBoundary: b => ({dataScope: b.privacyMode === 'private' || b.dataScope === 'session_ephemeral' ?
        'session_ephemeral' : 'profile_persistent'}),
      normalizeBrowserProfileId: () => 'profile-main',
      normalizeBrowserSessionPrivacyMode: mode => mode,
      normalizeBrowserDataScope: (scope, mode) => scope ?? (mode === 'private' ? 'session_ephemeral' : 'persistent'),
      resolveBrowserDataScopeForPrivacyMode: mode => mode === 'private' ? 'session_ephemeral' : 'persistent'
    },
    AppRuntimeContext: { AppRuntimeContext: { getApplicationContext: () => context, getUIAbilityContext: () => context } },
    AiraSystemHttpRequest: { AiraSystemHttpRequest: class {
      async request() { return facts.fetch ? facts.fetch() : { responseCode: 200, result: bytes.buffer }; }
      destroy() {}
    } },
    AppResourceText: { resolveAppResourceText: key => key },
    WebCookieHeaderService: { WebCookieHeaderService: class { putCookieHeaderIfAbsent() {} } }
  };
  const modules = new Map();
  function load(name) {
    if (modules.has(name)) return modules.get(name);
    if (!code.has(name)) {
      const directory = name === 'CacheCleanupCoordinator' ? 'core/settings' : 'services/web';
      const source = fs.readFileSync(path.join(root, directory, name + '.ets'), 'utf8');
      code.set(name, ts.transpileModule(source, { compilerOptions: {
        module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2021
      } }).outputText);
    }
    const exports = {};
    vm.runInNewContext(code.get(name), { exports, ArrayBuffer, Uint8Array, $r: key => key,
      setTimeout: (fn, ms) => { timers.push({fn, ms}); return timers.length; },
      require: id => {
        if (['BrowserImageFileCache','SiteDataControlService','BrowserCacheBudget','BrowserWebResourceCache']
          .includes(path.basename(id))) return load(path.basename(id));
        return libraries[id] ?? libraries[path.basename(id)] ?? {};
      }
    });
    modules.set(name, exports);
    return exports;
  }
  const reader = new (load('ReaderImageCacheService').ReaderImageCacheService)();
  const actions = new (load('WebImageContextActionService').WebImageContextActionService)();
  const read = (i, n = 9) => reader.cacheArticleImages({url: 'https://example.test/article/' + i,
    blocks: Array.from({length: n}, (_, j) => ({type:'image', url: 'https://example.test/' + i + '/' + j + '.png'}))});
  const settings = new (load('SiteDataControlService').SiteDataControlService)({});
  const clear = (selected = true, mode = 'regular') =>
    settings.clearSelectedSiteData({clearCache: selected}, false, undefined, 'profile-main', mode);
  return { add, files, fileIo, load, facts, timers, bytes, read, actions, clear };
}

const input = {imageUrl: 'https://example.test/image.png', title: 'test', incognito: false};
test('256 illustrated articles keep at most 128 MiB of reader files', async () => {
  const f = fixture();
  for (let i = 0; i < 256; i++) await f.read(i);
  const sizes = [...f.files.values()].map(file => file.size);
  assert.equal(sizes.reduce((total, size) => total + size, 0), 128 * MiB);
});
test('gallery cancellation and success release the temporary source', async () => {
  const f = fixture();
  f.facts.gallery = async () => [];
  assert.equal((await f.actions.saveToGallery(input)).ok, false);
  assert.equal(f.files.size, 0);
  f.facts.gallery = async () => ['/gallery/photo'];
  assert.equal((await f.actions.saveToGallery(input)).ok, true);
  assert.deepEqual([...f.files.keys()], ['/gallery/photo']);
});

test('startup reclaims legacy files, interrupted writes and expired shares without opening a reader', async () => {
  const f = fixture();
  const reader = '/cache/reader-mode-images/';
  const actions = '/cache/web-image-context-actions/';
  for (let i = 0; i < 40; i++) f.add(reader + i + '.png', 4 * MiB, 1000 * i);
  f.add(reader + 'partial.png.part', MiB);
  f.add(actions + 'old.png', 1, Date.now() - 25 * 3600000);
  f.add(actions + 'new.png', MiB);
  f.add('/cache/site-icons/keep', 100);
  await f.load('BrowserImageFileCache').maintainBrowserImageCaches();
  assert.equal(f.files.has(reader + '0.png'), false);
  assert.equal(f.files.has(reader + '39.png'), true);
  assert.equal(f.files.has(reader + 'partial.png.part'), false);
  assert.equal(f.files.has(actions + 'old.png'), false);
  assert.ok(f.files.has(actions + 'new.png') && f.files.has('/cache/site-icons/keep'));
});

test('selected cache cleanup preserves other app data, private scope, and active share handoff', async () => {
  const f = fixture();
  const orphan = '/cache/web-image-context-actions/legacy.png';
  f.add(orphan, 500);
  f.add('/downloads/keep', 90);
  await f.read(1, 1);
  assert.equal((await f.actions.shareImage(input)).ok, true);
  assert.equal(f.files.size, 4);
  await f.clear(false);
  await f.clear(true, 'private');
  assert.equal(f.files.size, 4);
  assert.equal(f.facts.engine, 0);
  assert.equal((await f.clear()).hasError, false);
  assert.equal(f.facts.engine, 1);
  assert.equal(f.files.has(orphan), false);
  assert.equal(f.files.size, 2);
  f.facts.dismiss();
  await f.clear();
  assert.equal(f.files.size, 2, 'receiver still has time to open URI');
  assert.equal(f.timers.length, 1);
  f.timers[0].fn();
  await f.load('BrowserImageFileCache').imageActionFiles.maintain();
  assert.deepEqual([...f.files.keys()], ['/downloads/keep']);
});

test('failed sharing releases its source and an ArkWeb failure does not block native cache cleanup', async () => {
  const f = fixture();
  f.facts.shareFails = true;
  assert.equal((await f.actions.shareImage(input)).ok, false);
  assert.equal(f.files.size, 0);
  await f.read(2, 2);
  f.facts.engineFails = true;
  assert.equal((await f.clear()).hasError, true);
  assert.equal(f.files.size, 0);
});

test('a fetch started before clearing cannot repopulate the reader cache', async () => {
  const f = fixture();
  let started, finish;
  const fetching = new Promise(resolve => { started = resolve; });
  f.facts.fetch = () => { started(); return new Promise(resolve => { finish = resolve; }); };
  const reading = f.read(1, 1);
  await fetching;
  await f.clear();
  finish({responseCode: 200, result: f.bytes.buffer});
  await reading;
  assert.equal(f.files.size, 0);
  f.facts.fetch = undefined;
  await f.read(2, 1);
  assert.equal(f.files.size, 1);
});

test('an interrupted reader write leaves no partial image and the next read can retry', async () => {
  const f = fixture();
  const write = f.fileIo.write;
  f.fileIo.write = async () => 0;
  await assert.rejects(f.read(1, 1), /Incomplete reader image/);
  assert.equal(f.files.size, 0);
  f.fileIo.write = write;
  const result = await f.read(1, 1);
  assert.match(result.blocks[0].url, /^file:/);
  assert.equal(f.files.size, 1);
});

test('a reader hit survives eviction before a colder image', async () => {
  const f = fixture();
  const first = await f.read(0, 1);
  const firstPath = new URL(first.blocks[0].url).pathname;
  const second = await f.read(1, 1);
  const secondPath = new URL(second.blocks[0].url).pathname;
  for (let i = 2; i < 128; i++) await f.read(i, 1);
  await f.read(0, 1);
  await f.load('BrowserImageFileCache').readBrowserImageCacheUsage();
  await f.read(128, 1);
  assert.equal(f.files.size, 128);
  assert.equal(f.files.has(firstPath), true);
  assert.equal(f.files.has(secondPath), false);
});

test('a failed unlink is reported, other files are cleaned, and a retry succeeds', async () => {
  const f = fixture();
  await f.read(1, 2);
  const [stubborn] = f.files.keys();
  const unlink = f.fileIo.unlink;
  f.fileIo.unlink = async p => {
    if (p === stubborn) throw Object.assign(Error('busy'), { code: 13900015 });
    await unlink(p);
  };
  assert.equal((await f.clear()).hasError, true);
  assert.deepEqual([...f.files.keys()], [stubborn]);
  f.fileIo.unlink = unlink;
  assert.equal((await f.clear()).hasError, false);
  assert.equal(f.files.size, 0);
});

test('measuring an upgraded sandbox reports actual byte sizes without deleting files', async () => {
  const f = fixture();
  const old = '/cache/reader-mode-images/legacy.png';
  f.add(old, 2 * 1024 * MiB);
  f.add('/cache/web-image-context-actions/old.png', 123, 1000);
  f.add('/cache/other/keep', MiB);
  const cache = f.load('BrowserImageFileCache');
  const usage = await cache.readBrowserImageCacheUsage();
  assert.equal(usage.reader.bytes, 2 * 1024 * MiB);
  assert.equal(usage.actions.bytes, 123);
  assert.equal(f.files.size, 3);
  f.files.delete(old);
  assert.equal((await cache.readBrowserImageCacheUsage()).reader.bytes, 0);
});

test('the cleanup screen reports bytes actually deleted, refreshes remaining files, and keeps share handoff', async () => {
  const f = fixture();
  const {CacheCleanupCoordinator} = f.load('CacheCleanupCoordinator');
  const screen = new CacheCleanupCoordinator({});
  let state;
  await f.read(1, 2);
  assert.equal((await f.actions.shareImage(input)).ok, true);
  await screen.open({}, next => { state = next; });
  assert.equal(state.usage.reader.bytes, 2 * MiB);
  assert.equal(state.usage.actions.inUseBytes, MiB);
  await Promise.all([screen.clear(), screen.clear()]);
  assert.equal(f.facts.engine, 1);
  assert.equal(state.result.hasError, false);
  assert.equal(state.result.clearedImageBytes, 2 * MiB);
  assert.equal(state.usage.reader.bytes, 0);
  assert.equal(state.usage.actions.bytes, MiB);
  screen.close();
});

test('web cache remains clearable with zero measured bytes or a failed measurement', async () => {
  const f = fixture();
  const screen = new (f.load('CacheCleanupCoordinator').CacheCleanupCoordinator)({});
  let state;
  const list = f.fileIo.listFile;
  f.fileIo.listFile = async () => { throw Error('cannot measure'); };
  await screen.open({}, next => { state = next; });
  assert.equal(state.phase, 'ready');
  assert.equal(state.usage, undefined);
  f.fileIo.listFile = list;
  await screen.clear();
  assert.equal(f.facts.engine, 1);
  assert.equal(state.result.clearedImageBytes, 0);
  assert.equal(state.usage.actions.bytes, 0);
  f.facts.engineFails = true;
  await screen.clear();
  assert.ok(state.result.hasError);
});

test('private boundaries never inspect or clear regular data and ignore outstanding measurement results', async () => {
  const f = fixture();
  const screen = new (f.load('CacheCleanupCoordinator').CacheCleanupCoordinator)({});
  let state, requests = 0, release;
  const pending = new Promise(resolve => { release = resolve; });
  f.fileIo.listFile = async () => { requests++; await pending; return []; };
  const regular = screen.open({}, next => { state = next; });
  await Promise.resolve();
  const ongoing = requests;
  const measurements = f.facts.measurements;
  for (const boundary of [{privacyMode:'private', dataScope:'profile_persistent'}, {dataScope:'session_ephemeral'}]) {
    await screen.open(boundary, next => { state = next; });
    await screen.clear();
    assert.equal(state.phase, 'private');
    assert.equal(state.usage, undefined);
    assert.equal(requests, ongoing);
    assert.equal(f.facts.measurements, measurements);
    assert.equal(f.facts.engine, 0);
  }
  release();
  await regular;
  assert.equal(state.phase, 'private');
});

test('system usage includes the Web resource subset once and leaves unidentified bytes unassigned', async () => {
  const f = fixture(), {CacheCleanupCoordinator} = f.load('CacheCleanupCoordinator');
  f.facts.storage = {systemBytes: 3072*MiB, webBytes: 2600*MiB, webResourceBytes: 100*MiB,
    previewBytes: 5*MiB, snapshotBytes: 10*MiB, iconBytes: 2*MiB, platformImageBytes: 40*MiB};
  f.add('/cache/reader-mode-images/legacy.png', MiB);
  let state, prunes = 0;
  const screen = new CacheCleanupCoordinator({}, async () => {
    prunes++;
    f.facts.storage.systemBytes -= 109*MiB;
    f.facts.storage.snapshotBytes -= 8*MiB;
    f.facts.storage.webBytes -= 100*MiB;
    f.facts.storage.webResourceBytes = 0;
  });
  await screen.open({}, next => { state = next; });
  assert.equal(state.storage.systemBytes, 3072*MiB);
  assert.equal(state.otherBytes, (3072-2600-5-10-2-40-1)*MiB);
  assert.equal(prunes, 0);
  f.facts.storage.systemBytes += MiB; // Changed while the page was open.
  await Promise.all([screen.clear(), screen.clear()]);
  assert.equal(prunes, 1);
  assert.equal(state.beforeBytes, 3073*MiB);
  assert.equal(state.storage.systemBytes, (3073-109)*MiB);
  assert.equal(state.storage.snapshotBytes, 2*MiB);
  assert.equal(state.result.hasError, false);
});

test('incomplete and inconsistent measurements cannot imply zero usage or negative other bytes', async () => {
  const f = fixture(), {CacheCleanupCoordinator} = f.load('CacheCleanupCoordinator');
  const screen = new CacheCleanupCoordinator({}, async () => { throw Error('busy'); });
  let state;
  f.facts.storage = {webBytes: 100*MiB};
  await screen.open({}, next => { state = next; });
  assert.equal(state.storage.systemBytes, undefined);
  assert.equal(state.otherBytes, undefined);
  f.facts.storage = {systemBytes: MiB, webBytes: 100*MiB, previewBytes: 0, snapshotBytes: 0,
    iconBytes: 0, platformImageBytes: 0};
  await screen.clear();
  assert.equal(state.otherBytes, undefined);
  assert.equal(state.result.hasError, true);
  assert.equal(f.facts.engine, 1);
});

test('on older systems clearing cached resources never falls back to sweeping a directory with cookies', async () => {
  const f = fixture();
  f.facts.deviceInfo.sdkApiVersion = 22;
  const runtime = f.load('BrowserWebResourceCache');
  const calls = [];
  runtime.rememberRegularWebController({removeCache: rom => calls.push(rom)}, true);
  await f.read(10, 1);
  const screen = new (f.load('CacheCleanupCoordinator').CacheCleanupCoordinator)({});
  let state;
  await screen.open({}, next => { state = next; });
  await screen.clear();
  assert.equal(state.result.webCacheUnavailable, true);
  assert.equal(state.usage.reader.bytes, 0);
  assert.equal(f.facts.engine, 0);
  assert.deepEqual(calls, []);
  const controller = {removeCache: rom => calls.push(rom)};
  runtime.rememberRegularWebController(controller, false);
  await screen.clear();
  assert.equal(state.result.hasError, false);
  assert.deepEqual(calls, [true]);
  assert.equal(f.facts.engine, 0);
});

test('a legacy cookie file or unreadable metadata on API 26 blocks a global clear during upgrades', async () => {
  const f = fixture(), runtime = f.load('BrowserWebResourceCache');
  const calls = [];
  const controller = { removeCache: disk => calls.push(disk) };
  runtime.rememberRegularWebController(controller, false);
  f.add('/cache/web/Cookies', 8192);
  await f.clear();
  assert.equal(f.facts.engine, 0);
  assert.deepEqual(calls, [true]);
  assert.equal(f.files.has('/cache/web/Cookies'), true);
  f.fileIo.lstat = async () => { throw Object.assign(Error('permission denied'), {code: 13900012}); };
  await f.clear();
  assert.equal(f.facts.engine, 0);
  assert.deepEqual(calls, [true, true]);
});
