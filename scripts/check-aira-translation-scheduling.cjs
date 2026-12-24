'use strict';
const {test} = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const ts = require('./lib/deveco-typescript.cjs');

function load(name, clock) {
  const filename = path.resolve(__dirname, '../AiraBrowser/entry/src/main/ets/core', name + '.ets');
  const exports = {};
  const code = ts.transpileModule(fs.readFileSync(filename, 'utf8'), {
    compilerOptions: {module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020}
  }).outputText;
  vm.runInNewContext(code, {exports, ...clock, $r: k => k, require() {
    return {resolveAppResourceText: k => k, hilog: {info() {}, warn() {}}};
  }}, {filename});
  return exports;
}
function fixture() {
  let now = 10000;
  let stale = false;
  const timers = [];
  const calls = [];
  const clock = {Date: {now: () => now}, setTimeout: (fn, delay) => timers.push({fn, delay})};
  const {BrowserWebScrollInteractionCoordinator} = load('browser/BrowserWebScrollInteractionCoordinator', clock);
  const {BrowserScrollPerformanceCoordinator} = load('browser/BrowserScrollPerformanceCoordinator', clock);
  const {WebpageTranslationCoordinator} = load('translation/WebpageTranslationCoordinator', clock);
  const perf = new BrowserScrollPerformanceCoordinator();
  const scroll = Object.assign(Object.create(BrowserWebScrollInteractionCoordinator.prototype), {
    config: {moveQuietRefreshMs:240, interactionQuietMs:2200},
    scrollPerformanceState: perf.createState(),
    dependencies: {scrollPerformanceCoordinator:perf}
  });
  const owner = Object.assign(Object.create(WebpageTranslationCoordinator.prototype), {
    applicationShell: {documentUpdateDelayMs: () => scroll.getDocumentUpdateDelayMs()},
    sessionCoordinator: {isStale: () => stale, getActiveSession: () => ({}), logSessionEvent() {}},
    lifecycleCoordinator: {isDynamicTrackingPaused: () => false, readSignalChange: async () => {
      calls.push('read'); return {routeChanged:false, pageChanged:false};
    }},
    runtimeBridge: {applyTranslations: async () => { calls.push('write'); return {appliedCount:0, appliedIds:[]}; }}
  });
  return {
    owner, calls, timers, move: () => scroll.activatePerformanceForMove(), cancel: () => { stale = true; },
    poll: () => owner.pollDynamicTranslation({}, {}, () => {}, 1),
    apply: () => owner.applyCachedTranslations({}, {
      sourceItems: [], cachedApplyItems:[{id:'p1', translatedText:'译文'}], stats:{cacheHitCount:1}
    }, {}, 'en', () => {}, 1),
    async advance(fling) {
      const timer = timers.shift();
      assert.ok(timer && timer.delay > 0 && timer.delay < 500);
      now += timer.delay;
      if (fling) scroll.activatePerformanceForMove();
      timer.fn();
      await Promise.resolve();
    }
  };
}

test('a fling postpones cached writes until the last movement and skips idle polls', async () => {
  const f = fixture();
  f.move();
  const result = f.apply();
  await f.poll();
  assert.deepEqual(f.calls, []);
  assert.equal(f.timers.length, 1);
  await f.advance(true);
  assert.deepEqual(f.calls, []);
  await f.advance(false);
  await result;
  await f.poll();
  assert.deepEqual(f.calls, ['write','read']);
});

test('a navigation or cancellation discards deferred translations', async () => {
  const f = fixture();
  f.move();
  const result = f.apply();
  f.cancel();
  await f.advance(false);
  await result;
  assert.deepEqual(f.calls, []);
  assert.equal(f.timers.length, 0);
});

for (const cancelled of [false, true]) {
  test('an in-flight provider reply waits out a new gesture' + (cancelled ? ' and respects cancellation' : ''), async () => {
    const f = fixture();
    const owner = f.owner;
    const items = [{id:'p1', text:'English paragraph', order:0, nearViewport:true}];
    owner.sessionCoordinator.getActiveSession = () => ({
      sourceLanguage:'en', settings:{preferences:{preferredTargetLanguage:'zh-CN'}}
    });
    owner.sessionCoordinator.addSessionProgress = () => {};
    owner.sessionCoordinator.nextLoadingRunId = () => 1;
    owner.policyService = {resolveSourceLanguageDecision: () => ({allowed:true})};
    owner.lifecycleCoordinator.readSignalChange = async () => ({pageChanged:true, routeChanged:false});
    owner.runtimeBridge.extractPendingBatch = async () => ({items});
    owner.runtimeBridge.markLoading = async () => { f.calls.push('loading'); };
    owner.runtimeBridge.clearLoading = async () => { f.calls.push('clear'); };
    owner.cacheCoordinator = {
      hydrateItems: async () => items,
      buildCachePipeline: () => ({cachedApplyItems:[], missedSourceItems:items, stats:{}}),
      storeTranslations: async () => {}
    };
    owner.requestCoordinator = {translateBatch: async () => {
      f.calls.push('request');
      f.move();
      return [{id:'p1', translatedText:'译文'}];
    }};
    const operation = f.poll();
    await new Promise(resolve => setImmediate(resolve));
    assert.deepEqual(f.calls, ['loading','request']);
    if (cancelled) f.cancel();
    await f.advance(false);
    await operation;
    assert.deepEqual(f.calls, cancelled ? ['loading','request','clear'] : ['loading','request','write','clear']);
  });
}
