const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { test } = require('node:test');
const vm = require('node:vm');
const ts = require('./lib/deveco-typescript.cjs');

function load(relative, dependencies = {}, globals = {}) {
  const filename = path.resolve(__dirname, '../AiraBrowser/entry/src/main/ets', relative + '.ets');
  const compiled = ts.transpileModule(fs.readFileSync(filename, 'utf8'), {
    compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 },
    fileName: filename, reportDiagnostics: true
  });
  assert.equal(compiled.diagnostics.filter(d => d.category === ts.DiagnosticCategory.Error).length, 0);
  const exports = {};
  vm.runInNewContext(compiled.outputText, {
    exports, require: name => dependencies[path.basename(name)] ?? {}, ...globals
  }, { filename });
  return exports;
}

const BrowserProfileBoundaryService = load('core/browser/BrowserProfileBoundaryService', {
  BrowserModels: load('common/models/BrowserModels')
});
const BrowserTabsOverviewSectionPolicy = load('core/browser/tabsOverview/BrowserTabsOverviewSectionPolicy', {
  BrowserProfileBoundaryService
});
const { SiteIconListPresenter } = load('core/siteicons/SiteIconListPresenter', {
  SiteIconDomainUpdateBinder: { SiteIconDomainUpdateBinder: class {} },
  SiteIconPrewarmCoordinator: { SiteIconPrewarmCoordinator: class {} }
});
const tab = (id, domain = 'a.test') => ({ id, url: 'https://' + domain, isHome: false });
const icon = (id, domain = 'a.test', sourceRevision = 1) =>
  ({ id, domain, uri: domain + '/' + sourceRevision, sourceRevision });

function fixture(tabs) {
  const snapshot = { tabs, section: 'tabs', iconStates: [] };
  const timers = new Map();
  let nextId = 0;
  const host = { snapshot, timers, reads: 0, publications: 0, requests: [], memory: false };
  // Stub storage and event delivery. The real presenter validates domains, preserves
  // PixelMaps and rejects stale revisions. It must only receive one row per lookup.
  class Presenter extends SiteIconListPresenter {
    constructor() { super({ resolveDomain: url => new URL(url).hostname.replace(/^www\./, '') }, {}); }
    bindDomainUpdates(targets, callback) { host.targets = targets; host.update = callback; }
    resolveTargets(targets, callback, options) {
      assert.equal(options.resolutionPolicy, 'cacheOnly');
      host.disk = callback;
      for (const target of targets) {
        if (options.shouldSkipTarget?.(target)) continue;
        host.requests.push(target.id);
        if (host.memory) callback(icon(target.id, new URL(target.url).hostname));
      }
    }
    hasResolvedIcon(states, target) {
      assert.ok(states.length <= 1);
      return super.hasResolvedIcon(states, target);
    }
    applyResolvedIcon(states, result) {
      assert.ok(states.length <= 1);
      return super.applyResolvedIcon(states, result);
    }
    dispose() { host.disposed = true; }
  }
  const { BrowserTabsOverlayViewModel } = load('core/browser/BrowserTabsOverlayViewModel', {
    BrowserTabsOverviewSectionPolicy, SiteIconListPresenter: { SiteIconListPresenter: Presenter },
    SiteIdentityService: { SiteIdentityService: class {} }
  }, {
    setTimeout(callback) { timers.set(nextId, callback); return nextId++; },
    clearTimeout(id) { timers.delete(id); }
  });
  const model = new BrowserTabsOverlayViewModel();
  const read = () => { host.reads++; return snapshot; };
  const publish = states => { host.publications++; snapshot.iconStates = states; };
  model.bindIdentityIconUpdates(read, publish);
  host.sync = () => model.syncIdentityIcons(read, publish);
  host.dispose = () => model.disposeIdentityIcons();
  host.flush = () => {
    assert.equal(timers.size, 1);
    const [id, callback] = timers.entries().next().value;
    timers.delete(id);
    callback();
  };
  return host;
}

test('500+ memory hits publish before the first build and a repeat sync is quiet', () => {
  const tabs = Array.from({ length: 503 }, (_, i) => tab(String(i)));
  const h = fixture(tabs.concat([
    { ...tab('private'), privacyMode: 'private' }, { ...tab('temporary'), dataScope: 'session_ephemeral' },
    { ...tab('home'), isHome: true }
  ]));
  h.memory = true;
  h.sync();
  assert.deepEqual(h.requests, tabs.map(t => t.id));
  assert.deepEqual(Array.from(h.targets(), t => t.id), h.requests);
  assert.equal(h.snapshot.iconStates.length, tabs.length);
  assert.equal(h.publications, 1);
  assert.equal(h.timers.size, 0);
  h.sync();
  assert.equal(h.requests.length, tabs.length);
  assert.equal(h.publications, 1);
  assert.equal(h.reads, 3); // two syncs and the domain binding's target request
});

test('cold and domain bursts share one current snapshot and retain the newest valid source', () => {
  const h = fixture(Array.from({ length: 503 }, (_, i) => tab(String(i))));
  h.sync();
  for (const t of h.snapshot.tabs) h.disk(icon(t.id));
  const pixelMap = {};
  h.update({ ...icon('0', 'a.test', 3), pixelMap });
  h.disk(icon('0', 'a.test', 2));
  h.disk(icon('0', 'a.test', 3));
  h.snapshot.tabs[1] = tab('1', 'b.test');
  h.snapshot.tabs.pop();
  h.flush();
  assert.equal(h.reads, 2);
  assert.equal(h.publications, 1);
  assert.equal(h.snapshot.iconStates.length, 501);
  assert.equal(h.snapshot.iconStates[0].pixelMap, pixelMap);
  assert.equal(h.snapshot.iconStates[0].sourceRevision, 3);
  h.memory = true;
  h.sync();
  h.disk(icon('1', 'a.test', 99));
  h.flush();
  assert.equal(h.snapshot.iconStates.find(state => state.id === '1').domain, 'b.test');
  assert.equal(h.publications, 2);
});

test('section changes and teardown prevent late updates from leaking into another collection', () => {
  const h = fixture([tab('1')]);
  h.memory = true;
  h.sync();
  h.update(icon('1', 'a.test', 2));
  h.snapshot.section = 'privacy';
  h.flush();
  assert.equal(h.snapshot.iconStates.length, 0);
  for (const section of ['privacy', 'devices']) {
    h.snapshot.section = section;
    h.sync();
    assert.equal(h.targets().length, 0);
  }
  assert.deepEqual(h.requests, ['1']);
  h.snapshot.section = 'tabs';
  h.memory = false;
  h.sync();
  h.disk(icon('1'));
  const delayedFlush = h.timers.values().next().value;
  const reads = h.reads;
  h.dispose();
  h.disk(icon('1'));
  h.update(icon('1'));
  delayedFlush();
  assert.equal(h.disposed, true);
  assert.equal(h.reads, reads);
  assert.equal(h.timers.size, 0);
  assert.equal(h.publications, 2);
});
