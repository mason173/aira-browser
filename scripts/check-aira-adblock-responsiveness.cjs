// Exercise the production request and persistence owners without a site, UI, or disk.
const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const ts = require('./lib/deveco-typescript.cjs');
const root = path.resolve(__dirname, '../AiraBrowser/entry/src/main/ets');
const read = name => fs.readFileSync(path.join(root, name + '.ets'), 'utf8');
const compiled = new Map();
const settle = () => new Promise(setImmediate);

function fixture() {
  const timers = new Map();
  let next = 0;
  const modules = {
    '@kit.PerformanceAnalysisKit': { hilog: { info() {}, warn() {} } },
    AdBlockThirdPartyRuleSourceCatalog: { isAdBlockThirdPartyRuleSourceId: () => false },
    BrowserFingerprintPrivacyPolicyService: { BrowserFingerprintPrivacyPolicyService: {
      isEnhancedEnabled: () => false, resolveCurrentSummary: () => ''
    } }
  };
  function load(name, source = read(name), extra = {}) {
    if (!compiled.has(name)) {
      compiled.set(name, new vm.Script(ts.transpileModule(source, {
        compilerOptions: { target: ts.ScriptTarget.ES2020, module: ts.ModuleKind.CommonJS }
      }).outputText, { filename: name }));
    }
    const exports = {};
    compiled.get(name).runInNewContext({
      ...extra, exports, $r: key => key,
      setTimeout(callback, delay) { timers.set(++next, { callback, delay }); return next; },
      clearTimeout(id) { timers.delete(id); },
      require(id) { return modules[id] ?? modules[path.basename(id)] ?? {}; }
    });
    modules[path.basename(name)] = exports;
    return exports;
  }
  async function tick() {
    const task = [...timers].sort((a, b) => a[1].delay - b[1].delay)[0];
    assert.ok(task, 'expected scheduled work');
    timers.delete(task[0]);
    task[1].callback();
    await settle();
    return task[1].delay;
  }
  const values = new Map();
  const writes = { sync: 0, puts: 0, flushes: 0, copies: 0 };
  const store = {
    getSync: (key, fallback) => values.get(key) ?? fallback,
    putSync(key, value) { writes.sync++; values.set(key, value); },
    flushSync() { writes.sync++; },
    async put(key, value) { writes.puts++; values.set(key, value); },
    async flush() { writes.flushes++; }
  };
  const { AdBlockRepository } = load('data/adblock/AdBlockRepository');
  const repo = new AdBlockRepository();
  repo.store = store;
  repo.metadataInitialized = true;
  const clone = repo.cloneSettings.bind(repo);
  repo.cloneSettings = value => { writes.copies++; return clone(value); };
  function persisted() {
    assert.equal(values.get('ad_block_settings'), values.get('ad_block_runtime_boot_settings'));
    return JSON.parse(values.get('ad_block_settings'));
  }
  return { repo, store, values, writes, timers, tick, load, persisted };
}

test('a lifecycle flush waits for cold first hits and avoids rewriting an already-current boot mirror', async () => {
  const f = fixture();
  f.repo.metadataInitialized = false;
  const initial = JSON.stringify(f.repo.getSettings());
  f.values.set('ad_block_settings', initial);
  f.values.set('ad_block_runtime_boot_settings', initial);
  f.values.set('ad_block_engine_epoch', 'rust-v1');
  f.values.set('ad_block_legacy_payload_cleanup_epoch', 'rust-v1');
  await f.repo.initializeRuntimeBootState();
  void f.repo.recordBlockedRequest('regular');
  void f.repo.recordBlockedRequest('regular');
  await f.repo.flushStats();
  assert.equal(f.persisted().stats.networkBlockedCount, 2);
  assert.equal(f.writes.sync, 0);
  assert.equal(f.writes.flushes, 1);
  assert.equal(f.timers.size, 0);
});

test('the fast daily path merges hits while keeping eight local days across rollover', () => {
  const { repo } = fixture();
  let days = [];
  for (let day = 1; day <= 10; day++) {
    const sample = new Date(2026, 0, day, 15).getTime();
    days = repo.mergeDailyProtectionActivity(days, sample, 1, 1, 0, 0);
    days = repo.mergeDailyProtectionActivity(days, sample, 2, 0, 3, 2);
  }
  assert.equal(days.length, 8);
  assert.equal(days[0].dayStartedAt, new Date(2026, 0, 3).getTime());
  assert.ok(days.every(item => item.totalProtectionActionCount === 9));
});

test('network bursts and the last partial batch persist without synchronous calls or a settings copy per hit', async () => {
  const f = fixture();
  for (let i = 0; i < 41; i++) void f.repo.recordBlockedRequest('regular');
  await settle();
  assert.equal(f.repo.getProtectionActivitySummary().today.requestBlockingCount, 41);
  assert.equal(f.writes.sync, 0);
  assert.ok(f.writes.copies < 3);
  assert.equal(f.timers.size, 1);
  assert.ok(await f.tick() < 5000);
  assert.equal(f.persisted().stats.networkBlockedCount, 41);
  assert.equal(f.writes.flushes, 1);
  void f.repo.recordCosmeticElementsHidden('regular', 'profile_persistent', 3);
  void f.repo.recordManualElementsHidden('regular', 'profile_persistent', 2);
  void f.repo.recordUrlParametersRemoved('regular', 'profile_persistent', 8);
  assert.equal(f.timers.size, 1);
  assert.ok(await f.tick() <= 5000);
  assert.equal(f.persisted().stats.totalProtectionActionCount, 47);
  assert.equal(f.persisted().stats.dailyProtectionActivity[0].totalProtectionActionCount, 47);
  assert.equal(f.writes.sync, 0);
  assert.equal(f.timers.size, 0);
});

test('private actions never schedule a write or clone the persistent profile', async () => {
  const f = fixture();
  await f.repo.recordBlockedRequest('private', 'session_ephemeral');
  await f.repo.recordCosmeticElementsHidden('private', 'session_ephemeral', 9);
  await f.repo.recordManualElementsHidden('private', 'session_ephemeral', 7);
  await f.repo.recordUrlParametersRemoved('private', 'session_ephemeral', 4);
  await f.repo.flushStats();
  assert.deepEqual(f.writes, { sync: 0, puts: 0, flushes: 0, copies: 0 });
  assert.equal(f.timers.size, 0);
  assert.equal(f.repo.getProtectionActivitySummary().lifetimeTotalActionCount, 0);
});

test('an in-flight flush cannot roll back hits or overwrite a rule setting prepared before the hits', async () => {
  const f = fixture();
  const prepared = await f.repo.prepareSettingsMutation({
    kind: 'update_preferences', preferences: { enabled: true, updateOnForeground: false }, changedAt: Date.now()
  });
  let release;
  f.store.flush = () => new Promise(done => { release = done; });
  void f.repo.recordBlockedRequest('regular');
  const first = f.repo.flushStats();
  await settle();
  assert.equal(typeof release, 'function');
  void f.repo.recordBlockedRequest('regular');
  const changed = f.repo.commitPreparedSettings(prepared);
  await settle();
  assert.equal(f.writes.sync, 0, 'settings must wait behind the pending stats write');
  assert.equal(f.persisted().preferences.enabled, false);
  f.store.flush = async () => {};
  release();
  await Promise.all([first, changed]);
  await f.repo.flushStats();
  assert.equal(f.persisted().stats.networkBlockedCount, 2);
  assert.equal(f.persisted().preferences.enabled, true);
  assert.deepEqual(f.repo.getSettings().stats.networkBlockedCount, 2);
  assert.equal(f.timers.size, 0);
});

test('clear during an outstanding write keeps subsequent hits and the latest settings', async () => {
  const f = fixture();
  const prepared = await f.repo.prepareSettingsMutation({
    kind: 'upsert_rule_source', changedAt: Date.now(),
    source: { id: 'custom', title: 'Local', url: 'https://rules.invalid/list', enabled: true, ruleCount: 77 }
  });
  let release;
  f.store.flush = () => new Promise(done => { release = done; });
  void f.repo.recordBlockedRequest('regular');
  const first = f.repo.flushStats();
  await settle();
  const clear = f.repo.clearStats();
  void f.repo.recordManualElementsHidden('regular', 'profile_persistent', 4);
  const changed = f.repo.commitPreparedSettings(prepared);
  f.store.flush = async () => {};
  release();
  await Promise.all([first, clear, changed, f.repo.flushStats()]);
  assert.equal(f.persisted().customRuleSources[0].ruleCount, 77);
  assert.equal(f.persisted().stats.totalProtectionActionCount, 4);
  assert.equal(f.persisted().stats.networkBlockedCount, 0);
  assert.equal(f.repo.getProtectionActivitySummary().today.elementHidingCount, 4);
});

test('a failed stats write stays dirty and retries without counting the original action twice', async () => {
  const f = fixture();
  f.store.flush = async () => { throw Error('storage temporarily unavailable'); };
  void f.repo.recordBlockedRequest('regular');
  await f.tick();
  assert.equal(f.timers.size, 1);
  f.store.flush = async () => { f.writes.flushes++; };
  void f.repo.recordBlockedRequest('regular');
  await f.tick();
  assert.equal(f.persisted().stats.networkBlockedCount, 2);
  assert.equal(f.writes.flushes, 1);
  assert.equal(f.timers.size, 0);
});

test('a failed lifecycle flush keeps the batch for a bounded retry even without new hits', async () => {
  const f = fixture();
  const put = f.store.put;
  f.store.put = async () => { throw Error('write interrupted'); };
  void f.repo.recordBlockedRequest('regular');
  await assert.rejects(f.repo.flushStats(), /write interrupted/);
  assert.equal(f.timers.size, 1);
  await f.tick();
  assert.equal(f.timers.size, 0, 'do not poll a failing store indefinitely');
  f.store.put = put;
  await f.repo.flushStats();
  assert.equal(f.persisted().stats.networkBlockedCount, 1);
  assert.equal(f.writes.flushes, 1);
});

function siteFixture() {
  const f = fixture();
  f.load('core/browser/AddressDisplayFormatter');
  f.load('core/browser/BrowserWebProtectionFeedbackSessionCoordinator');
  const { BrowserSiteControlsRuntimeCoordinator: Site } = f.load('core/browser/BrowserSiteControlsRuntimeCoordinator');
  const reports = [];
  const state = { activeTabId: 'a', generation: 1, blocked: 0, hidden: 0, scrolling: false, status: 0,
    dataScope: 'profile_persistent' };
  const snapshot = () => ({
    tabId: 'a', navigationGeneration: state.generation, dataScope: state.dataScope,
    requestBlockingCount: state.blocked, elementHidingCount: state.hidden,
    linkCleaningCount: 0, totalActionCount: state.blocked + state.hidden
  });
  const adBlock = {
    handleInterceptRequest: ({ request }) => { if (!request.block) return null; state.blocked++; return request; },
    recordCosmeticHiddenFromPayload: () => { state.hidden++; return { totalActionCount: 1 }; },
    clearPrivateSiteProtectionOverrides() {},
    getPageProtectionSnapshot: snapshot, getProtectionActivitySummary: () => f.repo.getProtectionActivitySummary(),
    resolvePrivacyCoverage: () => ({}), resolveProtectionStatus: () => { state.status++; return {}; }
  };
  const context = () => ({ activeTabId: state.activeTabId, isActiveTab: true, currentUrl: 'https://site.invalid/',
    addressInput: '', dataScope: state.dataScope, privacyMode: state.dataScope === 'session_ephemeral' ? 'private' : 'regular' });
  const site = new Site({ buildChainDetailText: () => '' }, adBlock, {}, {}, { formatBytes: () => '' }, {}, {
    tabScopedEventContextCoordinator: { resolveCurrentContext: context, resolveContext: context }
  }, {
    readRuntimeFacts: () => ({ shouldDeferTrackingRefresh: state.scrolling, trackingRefreshDelayMs: 120 }),
    publishSnapshot: value => reports.push(value)
  });
  site.bindPageToolsSurface({ isActive: () => false });
  site.resetPageProtectionFeedback('a');
  reports.length = 0;
  return { ...f, site, state, reports, hit: () => site.handleInterceptRequest('a', { block: true }) };
}

test('request decisions stay synchronous while active protection reports coalesce across network and DOM hits', async () => {
  const f = siteFixture();
  assert.equal(f.site.handleInterceptRequest('a', {}), null);
  assert.equal(f.timers.size, 0);
  for (let i = 0; i < 60; i++) assert.equal(f.hit().block, true);
  f.site.handleAdBlockCosmeticHidden('a', '{}');
  assert.equal(f.state.blocked, 60);
  assert.equal(f.reports.length, 0);
  assert.equal(f.timers.size, 1);
  await f.tick();
  assert.equal(f.reports.length, 1);
  assert.equal(f.reports[0].session.protection.blockedCount, 61);
  assert.equal(f.state.status, 1);
  await f.tick(); // The existing one-off confirmation becomes visible.
  f.reports.length = 0;
  f.hit();
  await f.tick();
  assert.equal(f.reports.length, 1);
  assert.equal(f.reports[0].session.protection.blockedCount, 62);
});

test('scrolling defers reports, immediate refresh drains pending work, and an old document cannot publish', async () => {
  const f = siteFixture();
  f.state.scrolling = true;
  for (let i = 0; i < 25; i++) f.hit();
  await f.tick();
  assert.equal(f.reports.length, 0);
  f.state.scrolling = false;
  await f.tick();
  assert.equal(f.reports.length, 1);
  assert.equal(f.reports[0].session.protection.blockedCount, 25);
  for (const invalidate of [state => state.generation++, state => { state.activeTabId = 'b'; }]) {
    const g = siteFixture();
    g.hit();
    invalidate(g.state);
    await g.tick();
    assert.equal(g.reports.length, 0);
  }
  const g = siteFixture();
  g.hit();
  g.site.refreshActiveProtectionPresentation();
  assert.equal(g.reports.length, 1);
  assert.equal(g.reports[0].session.protection.blockedCount, 1);
  assert.equal(g.state.status, 1);
});

test('private cleanup discards only private pending reports and navigation resets publish once', async () => {
  const f = siteFixture();
  f.hit();
  f.site.clearPrivateProtectionSession('regular');
  await f.tick();
  assert.equal(f.reports.at(-1).session.protection.blockedCount, 1);
  f.reports.length = 0;
  f.state.generation++;
  f.site.resetPageProtectionFeedback('a');
  assert.equal(f.reports.length, 1);
  assert.equal(f.reports[0].session.protection.blockedCount, 0);
  const g = siteFixture();
  g.state.dataScope = 'session_ephemeral';
  g.hit();
  g.site.clearPrivateProtectionSession('regular');
  assert.equal(g.timers.size, 0);
});

test('the background preview forwards the same filter switch as an active page', () => {
  const { load } = fixture();
  const source = read('app/pages/BrowserShellPage');
  const start = source.indexOf('    buildPreviewSurfaceConfig:');
  const end = source.indexOf('\n  };', start);
  assert.ok(start > 0 && end > start);
  const { makeHost } = load('preview', 'export function makeHost() {return {' + source.slice(start, end) + '};}');
  const { BrowserHostedRuntimeSurfacePort } = load('services/web/BrowserHostedRuntimeSurfacePort');
  for (const enabled of [false, true]) {
    const port = Object.create(BrowserHostedRuntimeSurfacePort.prototype);
    port.host = makeHost.call({
      getUIContext() {}, buildWebAppearancePolicyForTab() {}, resolveEffectiveWebTextZoomRatio() {},
      browserLargeScreenWebZoomCoordinator: { resolveForceEnableWebZoom() {} }, webScrollExperimentSettings: {},
      userScriptRuntimeCoordinator: { createNativeBridge() {} }, buildHostedWebNodeCallbacks() {},
      browserSiteControlsRuntimeCoordinator: { isNetworkInterceptEnabled: () => enabled }
    });
    port.webHostCoordinator = { syncPreview: input => input };
    const result = port.syncPreviewFromHost({ id: 'preview' }, { controller: {} });
    assert.equal(result.networkInterceptEnabled, enabled);
  }
});
