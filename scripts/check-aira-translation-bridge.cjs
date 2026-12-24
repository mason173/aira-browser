'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { test } = require('node:test');
const vm = require('node:vm');
const ts = require('./lib/deveco-typescript.cjs');

const root = path.resolve(__dirname, '../AiraBrowser/entry/src/main/ets');
const compiled = new Map();

function fixture() {
  const intervals = new Map();
  let timer = 0;
  function load(name) {
    if (name === '@kit.PerformanceAnalysisKit') return { hilog: { info() {}, warn() {}, error() {} } };
    if (name.endsWith('/AppResourceText')) return { resolveAppResourceText: () => '翻译失败' };
    if (!compiled.has(name)) {
      const source = fs.readFileSync(name + '.ets', 'utf8');
      const code = ts.transpileModule(source, {
        compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 }
      }).outputText;
      compiled.set(name, new Function('exports', 'require', '$r', 'setInterval', 'clearInterval', code));
    }
    const exports = {};
    compiled.get(name)(exports,
      id => load(id.startsWith('.') ? path.resolve(path.dirname(name), id) : id),
      id => id, callback => { intervals.set(++timer, callback); return timer; }, id => intervals.delete(id));
    return exports;
  }
  const { WebpageTranslationLifecycleCoordinator } = load(root + '/core/translation/WebpageTranslationLifecycleCoordinator');
  const { WebpageTranslationRuntimeBridge } = load(root + '/services/web/WebpageTranslationRuntimeBridge');
  const bridge = new WebpageTranslationRuntimeBridge();
  const lifecycle = new WebpageTranslationLifecycleCoordinator();
  const calls = [];
  let page;
  let observers = 0;
  function navigate() {
    const events = { addEventListener() {}, removeEventListener() {} };
    page = vm.createContext({
      window: { ...events },
      document: { ...events, body: {}, querySelectorAll: () => [] },
      history: { pushState() {}, replaceState() {} },
      MutationObserver: class {
        observe() { observers++; }
        disconnect() { observers--; }
      },
      setTimeout: () => 1,
      clearTimeout() {}
    });
  }
  navigate();
  const controller = {
    async runJavaScript(script) {
      calls.push(Buffer.byteLength(script));
      return JSON.stringify(vm.runInContext(script, page));
    }
  };
  return {
    controller, bridge, lifecycle, calls, intervals, navigate,
    page: () => page, observers: () => observers,
    configure: () => bridge.configureCache(controller, 'test'),
    poll: () => lifecycle.readSignalChange(controller, bridge),
    start: (handler = async () => {}) => lifecycle.startDynamicTranslationPolling(controller, bridge, handler)
  };
}

test('unchanged pages send one short command per tick and read route and content signals together', async t => {
  const f = fixture();
  await f.configure();
  await f.start();
  assert.equal(f.observers(), 1);
  f.calls.length = 0;
  for (let i = 0; i < 10; i++) {
    assert.deepEqual(await f.poll(), { pageChanged: false, routeChanged: false });
  }
  const total = f.calls.reduce((a, b) => a + b, 0);
  t.diagnostic(`10 idle polls sent ${f.calls.length} JavaScript calls, ${total} bytes`);
  assert.equal(f.calls.length, 10);
  assert.ok(total < 5120, 'idle signals must not send the installer');
  f.page().history.pushState({}, '', '/next');
  assert.deepEqual(await f.poll(), { pageChanged: true, routeChanged: true });
  assert.deepEqual(await f.poll(), { pageChanged: false, routeChanged: false });
  f.page().window.__aira_translation__.getPageSignalVersion = () => '99';
  assert.deepEqual(await f.poll(), { pageChanged: true, routeChanged: false });
  f.lifecycle.handleTabDeactivated();
  assert.equal(f.observers(), 0);
  assert.equal(f.intervals.size, 0);
});

test('a warm document avoids resending the runtime for cache, loading and extraction commands', async () => {
  const f = fixture();
  await f.configure();
  const runtime = f.page().window.__aira_translation__;
  const items = [{ id: '2', text: 'hello' }];
  const extraction = JSON.stringify({ items });
  runtime.extractVisibleBatch = runtime.extractPageQueue = runtime.extractPendingBatch = () => extraction;
  f.calls.length = 0;
  await f.configure();
  assert.equal((await f.bridge.extractVisibleBatch(f.controller, 8, 512)).items[0].id, '2');
  await f.bridge.extractPageQueue(f.controller, 8, 512, 100);
  await f.bridge.extractPendingBatch(f.controller, 8, 512);
  await f.bridge.markLoading(f.controller, items, 1);
  await f.bridge.clearLoading(f.controller, items, 1);
  await f.bridge.markFailed(f.controller, items, 'failed', 1);
  await f.bridge.clearTransientStates(f.controller);
  assert.equal(f.calls.length, 8);
  assert.ok(f.calls.every(size => size < 1024));
});

test('navigation invalidates polling and writes without installing in a new document until a fresh request', async () => {
  const f = fixture();
  await f.configure();
  await f.start();
  f.navigate();
  f.calls.length = 0;
  assert.deepEqual(await f.poll(), { pageChanged: false, routeChanged: false });
  assert.equal(f.intervals.size, 0);
  await f.bridge.markLoading(f.controller, [{ id: '1', text: 'old' }], 1);
  const result = await f.bridge.applyTranslations(f.controller, [{ id: '1', translatedText: '旧' }]);
  assert.equal(result.appliedCount, 0);
  assert.equal(f.page().window.__aira_translation__, undefined);
  assert.ok(f.calls.every(size => size < 1024));
  await f.configure();
  assert.equal(f.page().window.__aira_translation__.installed, true);
  assert.equal(f.calls.filter(size => size > 10000).length, 1);
});

test('late observer startup and late signal reads cannot rearm a cancelled or replaced poller', async () => {
  const f = fixture();
  await f.configure();
  const execute = f.controller.runJavaScript;
  let release;
  f.controller.runJavaScript = async script => {
    const result = execute(script);
    f.controller.runJavaScript = execute;
    await new Promise(resolve => { release = resolve; });
    return result;
  };
  const starting = f.start();
  f.lifecycle.handleRuntimeDetached();
  release();
  await starting;
  assert.equal(f.intervals.size, 0);
  assert.equal(f.observers(), 0);
  await f.start();
  f.page().history.pushState({}, '', '/stale');
  f.controller.runJavaScript = async script => {
    const result = execute(script);
    f.controller.runJavaScript = execute;
    await new Promise(resolve => { release = resolve; });
    return result;
  };
  const pending = f.poll();
  f.lifecycle.handlePageBegin('https://example.com/new');
  f.navigate();
  await f.configure();
  await f.start();
  release();
  assert.deepEqual(await pending, { pageChanged: false, routeChanged: false });
  assert.deepEqual(await f.poll(), { pageChanged: false, routeChanged: false });
  assert.equal(f.intervals.size, 1);
  f.lifecycle.stopDynamicTranslationPolling();
});

test('a replaced runtime is installed once for a new request, never after an ambiguous write', async () => {
  const f = fixture();
  await f.configure();
  const old = f.page().window.__aira_translation__;
  old.runtimeVersion = 'old';
  old.markLoading = () => assert.fail('a stale runtime cannot accept writes');
  const item = [{ id: '4', text: 'hello' }];
  f.calls.length = 0;
  await f.bridge.markLoading(f.controller, item, 1);
  assert.equal(f.calls.length, 1);
  await f.configure();
  const current = f.page().window.__aira_translation__;
  assert.notEqual(current, old);
  assert.equal(f.calls.filter(size => size > 10000).length, 1);
  let writes = 0;
  current.markLoading = () => { writes++; throw new Error('interrupted'); };
  await assert.rejects(f.bridge.markLoading(f.controller, item, 1), /interrupted/);
  assert.equal(writes, 1);
});

test('poll ticks never overlap, and a late completion cannot reset the new interval', async () => {
  const f = fixture();
  await f.configure();
  let count = 0;
  const pending = [];
  const handler = () => {
    count++;
    return new Promise(resolve => pending.push(resolve));
  };
  await f.start(handler);
  const [previousTick] = f.intervals.values();
  previousTick();
  previousTick();
  assert.equal(count, 1);
  await f.start(handler);
  const [tick] = f.intervals.values();
  tick();
  pending.shift()();
  await new Promise(resolve => setImmediate(resolve));
  previousTick();
  tick();
  assert.equal(count, 2);
  pending.shift()();
  await new Promise(resolve => setImmediate(resolve));
  tick();
  assert.equal(count, 3);
  pending.shift()();
  f.lifecycle.pauseDynamicTranslation();
  await f.start(handler);
  assert.equal(f.intervals.size, 0);
  assert.equal(f.observers(), 0);
});
