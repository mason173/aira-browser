#!/usr/bin/env node
'use strict';
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const ts = require('./lib/deveco-typescript.cjs');
const root = path.resolve(__dirname, '../AiraBrowser/entry/src/main/ets/core/browser');
function load(name, dependencies = {}, globals = {}) {
  const filename = path.join(root, `${name}.ets`);
  const result = ts.transpileModule(fs.readFileSync(filename, 'utf8'), {
    compilerOptions: { target: ts.ScriptTarget.ES2021, module: ts.ModuleKind.CommonJS },
    reportDiagnostics: true
  });
  assert.equal((result.diagnostics || []).length, 0, filename);
  const module = { exports: {} };
  vm.runInNewContext(result.outputText, {
    module, exports: module.exports, setTimeout, clearTimeout, ...globals,
    require(id) {
      assert.ok(Object.hasOwn(dependencies, id), `Unexpected runtime dependency: ${id}`);
      return dependencies[id];
    }
  }, { filename });
  return module.exports;
}
const storeModule = load('BrowserTabPreviewImageLeaseStore');
const drawableModule = load('tabsOverview/BrowserTabSnapshotPixelMapCache');
const Store = storeModule.BrowserTabPreviewImageLeaseStore;
const warnings = [];
class Cache {
  async removePreviewImage() { return false; }
  async clearAllPreviewImages() { return false; }
}
const { BrowserTabPreviewCoordinator: Coordinator } = load('BrowserTabPreviewCoordinator', {
  './BrowserTabPreviewImageLeaseStore': storeModule,
  './tabsOverview/BrowserTabSnapshotPixelMapCache': drawableModule,
  '@kit.PerformanceAnalysisKit': { hilog: { info() {}, warn(...args) { warnings.push(args); } } },
  '../../services/web/BrowserTabPreviewCaptureService': { BrowserTabPreviewCaptureService: class {} },
  '../../services/web/BrowserTabPreviewCacheStore': { BrowserTabPreviewCacheStore: Cache },
  './BrowserTabPreviewMetrics': { BROWSER_TAB_PREVIEW_PIXEL_WIDTH: 400, BROWSER_TAB_PREVIEW_PIXEL_HEIGHT: 800 },
  './BrowserTabPreviewMetricsService': {},
  './BrowserProfileBoundaryService': { BrowserProfileBoundaryService: class {} }
});
function pixelMap(throws = false) {
  return { releases: 0, release() { this.releases++; if (throws) throw Error('platform failure'); return Promise.resolve(); } };
}
function entry(pixel, uri = '') {
  return { tabId: 'tab', capturedAt: 1, sharedSnapshotPixelMap: pixel, sharedSnapshotImageUri: uri,
    lockedForTransition: false, signature: '', lastKnownGoodSignature: '' };
}
function coordinator(pixel, uri = '') {
  const c = new Coordinator({}, {});
  c.previewEntries.tab = entry(pixel, uri);
  return c;
}
const drawableCache = drawableModule.BrowserTabSnapshotPixelMapCache;
const transition = { captureSource: 'visible-tab-surface', captureScope: 'full-surface',
  transitionFrame: 'captured-surface' };
const tick = () => new Promise(done => setImmediate(done));
const tab = id => ({ id, url: 'https://example.test/' + id, isHome: false });
function previewFixture() {
  const c = new Coordinator({}, {});
  c.profileBoundaryService.isSessionEphemeral = () => false;
  c.captureCacheDirectoryStatsInBackground = () => {};
  c.cacheStore.savePreviewImageWithStats = async (_, key) => ({ uri: 'file://' + key, bytes: 1 });
  return c;
}
async function checkPersistedPreviewBudget() {
  const c = previewFixture();
  const adopt = (id, size = 1024) => {
    const p = pixelMap();
    p.getPixelBytesNumber = () => size;
    assert.equal(c.adoptExternalTransitionSnapshot(tab(id), p, transition), true);
    return p;
  };
  for (const id of ['first', 'second', 'third', 'fourth']) adopt(id);
  await tick();
  const visible = c.acquireSharedSnapshot('first');
  adopt('fifth');
  await tick();
  assert.ok(c.getSharedSnapshotState('first').sharedSnapshotPixelMap, 'a leased cover refreshes recency');
  assert.equal(c.getSharedSnapshotState('second').sharedSnapshotPixelMap, undefined);
  c.lockTransitionSnapshot('third');
  const ids = Array.from({ length: 503 }, (_, i) => 'card-' + i);
  ids.forEach(id => adopt(id));
  await tick();
  const snapshots = ids.map(id => c.getSharedSnapshotState(id));
  assert.ok(snapshots.every((s, i) => s.sharedSnapshotImageUri === 'file://' + ids[i] + '-shared'));
  assert.equal(snapshots.filter(s => s.sharedSnapshotPixelMap).length, 3);
  assert.ok(c.listPreviewStates(ids.map(tab)).every(s => s.sharedSnapshotPixelMap === undefined));
  assert.ok(ids.every(id => c.getTransitionSnapshotState(id).sharedSnapshotPixelMap === undefined));
  assert.ok(c.getSharedSnapshotState('third').sharedSnapshotPixelMap, 'locked transition survives pressure');
  assert.equal(c.acquireSharedSnapshot('first').state.sharedSnapshotImageUri, 'file://first-shared');
  assert.equal(visible.state.sharedSnapshotPixelMap.releases, 0);
  visible.release();
  assert.equal(visible.state.sharedSnapshotPixelMap.releases, 1);
  c.unlockTransitionSnapshot('third');
  const huge = adopt('huge', 16 * 1024 * 1024);
  await tick();
  assert.equal(huge.releases, 1, 'byte budget is independent of image count');
  assert.equal(c.getSharedSnapshotState('huge').sharedSnapshotPixelMap, undefined);
  const exposed = adopt('pending', 16 * 1024 * 1024);
  const displayed = c.getPreviewState('pending');
  assert.equal(displayed.sharedSnapshotPixelMap, exposed);
  await tick();
  assert.equal(c.getPreviewState('pending').sharedSnapshotPixelMap, undefined);
  assert.equal(displayed.sharedSnapshotPixelMap.releases, 0, 'existing gallery states can still hold the image');
  c.lockTransitionSnapshot('pinned');
  const pinned = adopt('pinned', 16 * 1024 * 1024);
  await tick();
  assert.equal(pinned.releases, 0);
  c.unlockTransitionSnapshot('pinned');
  assert.equal(pinned.releases, 1);
  c.profileBoundaryService.isSessionEphemeral = () => true;
  const ephemeral = adopt('private');
  c.profileBoundaryService.isSessionEphemeral = () => false;
  const save = c.cacheStore.savePreviewImageWithStats;
  c.cacheStore.savePreviewImageWithStats = async () => ({ uri: '', bytes: 0 });
  const failed = adopt('failed');
  await tick();
  c.cacheStore.savePreviewImageWithStats = save;
  adopt('pressure', 20 * 1024 * 1024);
  await tick();
  assert.equal(c.getSharedSnapshotState('private').sharedSnapshotPixelMap, ephemeral);
  assert.equal(c.getSharedSnapshotState('failed').sharedSnapshotPixelMap, failed);
  assert.equal(await c.seedSharedSnapshotFromTab(tab('failed'), tab('copy'), 'web-page'), true);
  assert.equal(c.getSharedSnapshotState('copy').sharedSnapshotPixelMap, undefined, 'the source owns its pixels');
  await c.removeTab('copy');
  assert.equal(failed.releases, 0, 'removing a duplicate must not invalidate its source');
  const image = adopt('external', 16 * 1024 * 1024);
  drawableCache.put('external', image, c.getSharedSnapshotState('external').capturedAt);
  await tick();
  assert.equal(drawableCache.get('external'), undefined, 'saved swipe frames retire their global cache reference');
  assert.equal(image.releases, 0, 'the image node may retain an already published drawable');
  const replacement = pixelMap();
  drawableCache.put('external', replacement, 30);
  drawableCache.removePersisted('external', 29);
  drawableCache.remove('external', image);
  assert.equal(drawableCache.get('external'), replacement, 'old persistence and disposal cannot evict a newer frame');
  drawableCache.clear();
  await c.clearAll();
  assert.equal(c.persistedPixelBytes.size, 0);
  assert.equal(ephemeral.releases, 1);
  assert.equal(failed.releases, 1);
}

async function checkEntryReaders() {
  const thumbnails = load('tabsOverview/BrowserTabsOverviewThumbnailStore', {
    '@kit.PerformanceAnalysisKit': { hilog: { info() {} } }
  }, { AppStorage: { setOrCreate() {} } });
  const { BrowserTabsOverviewSnapshotPipelineCoordinator: Pipeline } =
    load('tabsOverview/BrowserTabsOverviewSnapshotPipelineCoordinator', {
      '@kit.ImageKit': { image: {} },
      '../BrowserTabPreviewImageLeaseStore': storeModule,
      '../BrowserTabsOverviewEntrySnapshotSessionCoordinator': load('BrowserTabsOverviewEntrySnapshotSessionCoordinator'),
      './BrowserTabSnapshotPixelMapCache': drawableModule,
      './BrowserTabsOverviewThumbnailCoordinator': load('tabsOverview/BrowserTabsOverviewThumbnailCoordinator', {
        './BrowserTabsOverviewThumbnailStore': thumbnails
      })
    });
  for (const sequence of ['close-save-copy', 'close-copy-save', 'copy-close-save', 'copy-save-close',
    'save-copy-close', 'save-close-copy', 'copy-fail-close']) {
    const c = previewFixture();
    let state, encode, duplicate;
    const raw = pixelMap(), drawable = pixelMap();
    const pipeline = new Pipeline({
      previewCoordinator: c, readState: () => state, updateState(next) { state = next; },
      releasePixelMap: image => image.release(), notifyChanged() {}, onCapturedEntryReady() {},
      recordFailure() { assert.fail('unexpected entry error'); }
    });
    state = pipeline.buildIdleState();
    const id = sequence;
    pipeline.copyDrawablePixelMap = () => new Promise(done => { duplicate = done; });
    c.cacheStore.savePreviewImageWithStats = () => new Promise(done => { encode = done; });
    await pipeline.handleCapturedEntryPixelMap({ tab: tab(id), shouldKeepPixelMap: () => true,
      fallbackWidth: 400, fallbackHeight: 800 }, raw, transition);
    const actions = sequence.split('-');
    for (const [index, action] of actions.entries()) {
      if (action === 'close') pipeline.releaseSession();
      if (action === 'copy') duplicate(drawable);
      if (action === 'save' || action === 'fail') encode({ uri: action === 'save' ? 'file://' + id : '' });
      await tick();
      const done = actions.slice(0, index + 1);
      assert.equal(raw.releases, +((done.includes('save') || done.includes('fail')) && done.includes('copy')),
        'both encoder and copy must finish before disposal: ' + sequence + ' at ' + action);
      if (done.includes('copy') && !done.includes('close')) {
        assert.equal(drawableCache.get(id), drawable, 'active entry retains its drawable');
      }
    }
    if (actions.includes('save')) {
      assert.equal(drawableCache.get(id), undefined);
      assert.equal(c.getTransitionSnapshotState(id).sharedSnapshotImageUri, 'file://' + id);
      assert.equal(c.getSharedSnapshotState(id).sharedSnapshotPixelMap, undefined);
    } else {
      assert.equal(drawableCache.get(id), drawable, 'failed encode has no file fallback');
    }
    assert.equal(drawable.releases, +(actions.indexOf('close') < actions.indexOf('copy')),
      'only a stale unpublished copy can be disposed directly');
    await c.clearAll();
    pipeline.clearMissingTabs([]);
    assert.equal(drawableCache.get(id), undefined);
    assert.equal(raw.releases, 1);
  }
  const store = thumbnails.sharedBrowserTabsOverviewThumbnailStore;
  assert.equal(store.thumbnailsByTabId.size, 0, 'bulk cleanup leaves no tombstone keys');
  {
    const c = previewFixture();
    const raw = pixelMap(), copy = pixelMap();
    const pipeline = new Pipeline({
      previewCoordinator: c, releasePixelMap: image => image.release(), notifyChanged() {},
      recordFailure() { assert.fail('unexpected outgoing preview error'); }
    });
    let finishCopy;
    pipeline.copyDrawablePixelMap = () => new Promise(done => { finishCopy = done; });
    c.adoptExternalTransitionSnapshot(tab('race'), raw, transition);
    const copying = pipeline.publishOutgoingPreview('race');
    await tick();
    assert.equal(c.getSharedSnapshotState('race').sharedSnapshotPixelMap, raw);
    const saved = c.getPreviewState('race');
    store.rememberPreviewState(saved);
    finishCopy(copy);
    await copying;
    assert.equal(copy.releases, 1);
    assert.equal(drawableCache.get('race'), undefined);
    assert.equal(store.getThumbnail('race').imageUri, 'file://race-shared');
    store.clearTab('race');
    await c.clearAll();
    assert.equal(raw.releases, 1, 'the late copy returned its lease');
  }
  store.rememberUri('temporary', 'file://one', 100, 200, 1);
  store.clearTab('temporary');
  assert.equal(store.thumbnailsByTabId.size, 0);
}

async function main() {
  const store = new Store();
  const p = pixelMap();
  assert.equal(store.retain(p), true);
  assert.equal(store.retain(p), true);
  await store.requestRelease(p, () => p.release());
  await store.requestRelease(p, () => { throw Error('duplicate callback'); });
  await store.releaseLease(p);
  assert.equal(p.releases, 0);
  // Retaining a still-live deferred image extends its lifetime.
  assert.equal(store.retain(p), true);
  await store.releaseLease(p);
  assert.equal(p.releases, 0);
  await store.releaseLease(p);
  await store.releaseLease(p);
  await store.requestRelease(p, () => p.release());
  assert.equal(p.releases, 1);
  assert.equal(store.retain(p), false);

  const owned = pixelMap();
  store.retain(owned);
  await store.releaseLease(owned);
  assert.equal(owned.releases, 0, 'returning a lease must not release an owned entry');
  assert.equal(store.retain(owned), true);
  await store.releaseLease(owned);
  await store.requestRelease(owned, () => owned.release());
  assert.equal(owned.releases, 1);

  // Persisting a URI over an existing in-memory image must keep a live lease valid.
  {
    const orphan = pixelMap();
    const c = coordinator(orphan, 'file://previous');
    c.profileBoundaryService.isSessionEphemeral = () => false;
    const live = c.acquireSharedSnapshot('tab');
    c.captureCacheDirectoryStatsInBackground = () => {};
    c.cacheStore.savePreviewImageWithStats =
      async () => ({ uri: 'file://persisted', bytes: 1, reused: false });
    c.surfaceHost.resolveWebViewportSnapshotSize = () => ({ width: 400, height: 800 });
    assert.equal(await c.persistImmediateSharedSnapshot(
      { id: 'tab', url: 'https://example.com', isHome: false },
      pixelMap(),
      { captureSource: 'web-page', captureScope: 'web-content', transitionFrame: 'current-web' }), true);
    assert.equal(orphan.releases, 0, 'a replaced image is only requested for release');
    assert.equal(live.state.sharedSnapshotPixelMap, orphan);
    live.release();
    live.release();
    // Only the lease held by the gesture may still be outstanding here; if the coordinator forgot to
    // request disposal, this image would never be released at all.
    assert.equal(orphan.releases, 1);
    await c.releaseCachedPixelMap(orphan, 'tab', 'duplicate');
    assert.equal(orphan.releases, 1);
  }
  {
    const c = new Coordinator({}, { resolveWebViewportSnapshotSize: () => ({ width: 400, height: 800 }) });
    c.profileBoundaryService.isSessionEphemeral = () => false;
    c.captureCacheDirectoryStatsInBackground = () => {};
    const tab = { id: 'tab', url: 'https://example.test', isHome: false };
    const source = { captureSource: 'visible-tab-surface', captureScope: 'full-surface',
      transitionFrame: 'captured-surface' };
    const first = pixelMap(), obsolete = pixelMap(), latest = pixelMap();
    const published = [], writes = [];
    let unblock;
    const gate = new Promise(done => { unblock = done; });
    c.cacheStore.savePreviewImageWithStats = async image => {
      writes.push(image);
      await gate;
      assert.equal(image.releases, 0, 'encoding keeps its own image lease');
      return {uri: 'file://' + (image === latest ? 'latest' : 'older'), bytes: 1};
    };
    const adopt = image => c.adoptExternalTransitionSnapshot(tab, image, source, () => published.push(image));
    assert.equal(adopt(first), true);
    assert.equal(c.getSharedSnapshotState(tab.id).sharedSnapshotPixelMap, first);
    await new Promise(done => setImmediate(done));
    assert.equal(writes.length, 1);
    adopt(obsolete);
    adopt(latest);
    assert.equal(first.releases, 0);
    assert.equal(c.getSharedSnapshotState(tab.id).sharedSnapshotPixelMap, latest);
    assert.deepEqual(published, []);
    unblock();
    await new Promise(done => setImmediate(done));
    assert.deepEqual(writes, [first, latest]);
    assert.equal(first.releases, 1);
    assert.equal(obsolete.releases, 1);
    assert.deepEqual(published, [latest]);
    assert.equal(c.getSharedSnapshotState(tab.id).sharedSnapshotImageUri, 'file://latest');

    const order = [];
    let finish;
    c.cacheStore.savePreviewImageWithStats = async () => {
      await new Promise(done => { finish = done; });
      order.push('saved');
      return {uri:'file://old'};
    };
    c.cacheStore.removePreviewImage = async () => { order.push('removed'); return true; };
    adopt(pixelMap());
    await new Promise(done => setImmediate(done));
    const removed = c.removeTab(tab.id);
    assert.equal(c.getSharedSnapshotState(tab.id), undefined, 'detach before disk cleanup');
    finish();
    await removed;
    assert.deepEqual(order, ['saved', 'removed']);
    assert.deepEqual(published, [latest]);
    assert.equal(c.getSharedSnapshotState(tab.id), undefined);
    for (const clearAll of [false, true]) {
      let resume;
      const removing = new Promise(done => { resume = done; });
      c.cacheStore.clearAllPreviewImages = c.cacheStore.removePreviewImage = async () => {
        await removing;
        order.push('cleanup');
        return true;
      };
      c.cacheStore.savePreviewImageWithStats = async () => {
        order.push('fresh');
        return { uri: 'file://new', bytes: 1 };
      };
      const cleanup = clearAll ? c.clearAll() : c.removeTab(tab.id);
      const fresh = pixelMap();
      adopt(fresh);
      await new Promise(done => setImmediate(done));
      assert.notEqual(published.at(-1), fresh, 'new files must not race a pending unlink');
      resume();
      await cleanup;
      await new Promise(done => setImmediate(done));
      assert.deepEqual(order.slice(-2), ['cleanup','fresh']);
      assert.equal(published.at(-1), fresh);
      assert.equal(c.getSharedSnapshotState(tab.id).sharedSnapshotPixelMap, fresh);
    }
    c.profileBoundaryService.isSessionEphemeral = () => true;
    const ephemeral = pixelMap();
    adopt(ephemeral);
    await new Promise(done => setImmediate(done));
    assert.equal(c.previewWrites.size, 0);
    assert.equal(c.getSharedSnapshotState(tab.id).sharedSnapshotPixelMap, ephemeral);
  }
  for (const asynchronous of [false, true]) {
    const failing = pixelMap();
    let attempts = 0;
    await store.requestRelease(failing, () => {
      attempts++;
      assert.equal(store.retain(failing), false, 'mark released before callback');
      if (asynchronous) return Promise.reject(Error('async platform failure'));
      throw Error('sync platform failure');
    });
    await store.requestRelease(failing, () => { attempts++; });
    assert.equal(attempts, 1);
    assert.equal(store.retain(failing), false);
  }

  for (const operation of ['replace', 'remove', 'clear', 'private', 'sync', 'force']) {
    const old = pixelMap();
    const next = pixelMap();
    const c = coordinator(old, 'file://old');
    const a = c.acquireSharedSnapshot('tab');
    const b = c.acquireSharedSnapshot('tab');
    assert.notEqual(a.state, c.previewEntries.tab);
    assert.equal(a.state.sharedSnapshotPixelMap, old);
    assert.equal(a.state.transitionReady, c.getSharedSnapshotState('tab').transitionReady);
    assert.equal(c.isTransitionLocked('tab'), false);
    c.lockTransitionSnapshot('tab');
    a.release();
    a.release();
    assert.equal(c.isTransitionLocked('tab'), true, 'lease release does not unlock transition');
    c.unlockTransitionSnapshot('tab');
    if (operation === 'replace') {
      await c.releaseCachedPixelMap(old, 'tab', operation);
      c.previewEntries.tab = entry(next);
    } else if (operation === 'remove') await c.removeTab('tab');
    else if (operation === 'clear') await c.clearAll();
    else if (operation === 'private') await c.removeSessionEphemeralPreviews(['tab']);
    else if (operation === 'sync') c.syncTabs([]);
    else {
      c.profileBoundaryService.isSessionEphemeral = () => true;
      c.surfaceHost.resolveWebViewportSnapshotSize = () => ({ width: 400, height: 800 });
      c.captureService.captureWebPage = async () => ({ snapshot: next, source: 'web-page', sharedSnapshotImageUri: 'file://next' });
      c.captureCacheDirectoryStatsInBackground = () => {};
      assert.equal(await c.capturePreview({ tab: { id: 'tab', url: 'https://example.com', isHome: false },
        controller: {}, hasRenderableSurface: true, force: true }), true);
      assert.equal(c.getSharedSnapshotState('tab').sharedSnapshotPixelMap, next);
    }
    assert.equal(old.releases, 0, operation);
    assert.equal(b.state.sharedSnapshotPixelMap, old);
    assert.equal(b.state.sharedSnapshotImageUri, 'file://old');
    b.release();
    b.release();
    await c.releaseCachedPixelMap(old, 'tab', 'duplicate');
    assert.equal(old.releases, 1, operation);
    assert.equal(next.releases, 0);
  }
  const c = coordinator(undefined, 'file://only');
  const uri = c.acquireSharedSnapshot('tab');
  assert.equal(uri.state.sharedSnapshotImageUri, 'file://only');
  uri.release();
  uri.release();
  assert.equal(c.acquireSharedSnapshot('missing'), undefined);
  c.previewEntries.tab = entry(undefined);
  assert.equal(c.acquireSharedSnapshot('tab'), undefined);
  const broken = pixelMap(true);
  c.previewEntries.tab = entry(broken);
  const lease = c.acquireSharedSnapshot('tab');
  await c.releaseCachedPixelMap(broken, 'tab', 'failing');
  lease.release();
  await c.releaseCachedPixelMap(broken, 'tab', 'failing-again');
  assert.equal(broken.releases, 1);
  assert.equal(warnings.length, 1);
  assert.equal(c.acquireSharedSnapshot('tab'), undefined, 'released PixelMaps cannot be leased again');
  await checkPersistedPreviewBudget();
  await checkEntryReaders();
  console.log('Tab preview lease, memory budget and snapshot reader checks passed.');
}
main().catch(error => { console.error(error); process.exitCode = 1; });
