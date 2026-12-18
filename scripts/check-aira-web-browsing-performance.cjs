'use strict';
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const { test } = require('node:test');
const { JSDOM } = require('jsdom');
const ts = require('./lib/deveco-typescript.cjs');
const root = path.resolve(__dirname, '../AiraBrowser/entry/src/main/ets');

function load(filename, stubs = {}, globals = {}) {
  const exports = {};
  const code = ts.transpileModule(fs.readFileSync(filename, 'utf8'), {
    compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 }
  }).outputText;
  vm.runInNewContext(code, { exports, ...globals, require(name) {
    if (name in stubs) return stubs[name];
    return load(path.resolve(path.dirname(filename), name + '.ets'), stubs, globals);
  } }, { filename });
  return exports;
}

function exerciseScrollDiagnostics(enabled) {
  const calls = { timers: 0, frames: 0, logs: 0, configs: 0, watchers: 0 };
  const log = () => calls.logs++;
  const stubs = {
    '../config/AiraScrollDiagnostics': { AIRA_ENABLE_SCROLL_DIAGNOSTICS: enabled },
    '@kit.ArkUI': { FrameCallback: class {} },
    '@kit.PerformanceAnalysisKit': {
      hiAppEvent: { event: {}, domain: {}, addWatcher() { calls.watchers++; },
        async setEventConfig() { calls.configs++; } },
      hilog: { info: log, warn: log }
    }
  };
  const globals = { setTimeout() { return ++calls.timers; } };
  const { AiraLoadScrollJankProbe: jank } = load(path.join(root, 'common/debug/AiraLoadScrollJankProbe.ets'), stubs, globals);
  const { AiraScrollOscProbe: scroll } = load(path.join(root, 'common/debug/AiraScrollOscProbe.ets'), stubs, globals);
  jank.installPlatformJankWatchers();
  jank.markLoadFinished();
  jank.startFrameCadence({ postFrameCallback() { calls.frames++; } });
  jank.endUiTask('page', jank.beginUiTask('page'));
  jank.noteShortcutRenderKey('1', 'icon', 'light', true);
  jank.noteShortcutTileBuild(true);
  scroll.markSource('feed', 0);
  scroll.markSignal('feed', 20, 20, 'scroll_hide', 'touch_active');
  scroll.markViewport(true, 0, 800, 0, 800);
  return calls;
}

test('scroll diagnostic timers, watchers and logs require explicit opt-in', () => {
  assert.deepEqual(exerciseScrollDiagnostics(false), { timers: 0, frames: 0, logs: 0, configs: 0, watchers: 0 });
  const enabled = exerciseScrollDiagnostics(true);
  assert.ok(enabled.frames && enabled.timers && enabled.logs && enabled.configs && enabled.watchers);
});

test('toolbar background samples shared ancestors once and follows page changes', () => {
  const { BrowserPageChromeThemeProbe } = load(path.join(root, 'core/browser/BrowserPageChromeThemeProbe.ets'));
  const script = new BrowserPageChromeThemeProbe().buildProbeScript();
  const dom = new JSDOM('<meta name="theme-color" content="navy"><meta name="color-scheme" content="light dark">' +
    '<body style="background:#183048">' + '<div>'.repeat(16) + '<b></b><i></i>' + '</div>'.repeat(16), { runScripts: 'outside-only' });
  const { window } = dom;
  try {
    const document = window.document;
    const leaves = [document.querySelector('b'), document.querySelector('i')];
    let samples = 0, styleReads = 0, spans = 0;
    document.elementFromPoint = () => leaves[(samples++) % leaves.length];
    const style = window.getComputedStyle.bind(window);
    window.getComputedStyle = node => { styleReads++; return style(node); };
    const append = window.Node.prototype.appendChild;
    window.Node.prototype.appendChild = function (node) {
      if (node.tagName === 'SPAN') spans++;
      return append.call(this, node);
    };
    const snapshot = () => JSON.parse(window.eval(script));
    const first = snapshot();
    assert.deepEqual(first, { themeColor: '#000080', pageBackgroundColor: '#183048',
      prefersDarkScheme: false, supportsDarkAppearance: true });
    assert.equal(samples, 9);
    assert.ok(spans <= 1 && styleReads <= 20, 'one sample inserted ' + spans + ' spans and read style ' + styleReads + ' times');
    document.body.style.backgroundColor = 'rgba(150, 80, 10, 0.79)';
    document.documentElement.style.backgroundColor = 'rgb(17, 34, 51)';
    assert.equal(snapshot().pageBackgroundColor, '#112233');
    leaves[0].parentElement.style.backgroundColor = 'rgba(128, 64, 32, 0.8)';
    assert.equal(snapshot().pageBackgroundColor, '#804020');
    document.querySelector('meta').content = 'rgba(128, 64, 32, 0.95)';
    assert.equal(snapshot().themeColor, '');
    document.elementFromPoint = () => null;
    assert.equal(snapshot().pageBackgroundColor, '#112233');
  } finally {
    window.close();
  }
});

test('the first quiet sample installs one observer and changes request one new quiet sample', async t => {
  const { BrowserPageChromeThemeProbe } = load(path.join(root, 'core/browser/BrowserPageChromeThemeProbe.ets'));
  const script = new BrowserPageChromeThemeProbe().buildProbeScript();
  const { window } = new JSDOM('<body style="background:#304050"><article></article></body>', {
    url: 'https://feed.example.test/', runScripts: 'outside-only', pretendToBeVisual: true
  });
  t.after(() => window.close());
  const { document } = window;
  let observers = 0, samples = 0, timers = 0;
  const signals = [];
  const scheme = new window.EventTarget();
  scheme.matches = false;
  window.matchMedia = () => scheme;
  window.MutationObserver = class extends window.MutationObserver {
    constructor(callback) { super(callback); observers++; }
  };
  window.setTimeout = window.setInterval = window.requestAnimationFrame = () => ++timers;
  window.__airaUserScriptNativeBridge = { pageChromeThemeSignal: payload => signals.push(JSON.parse(payload)) };
  document.elementFromPoint = () => { samples++; return document.querySelector('article'); };
  const probe = () => JSON.parse(window.eval(script));
  assert.equal(probe().pageBackgroundColor, '#304050');
  assert.equal(probe().pageBackgroundColor, '#304050');
  assert.equal(observers, 1);
  assert.equal(signals.length, 0);
  const article = document.querySelector('article');
  article.innerHTML = '<div></div>'.repeat(600);
  article.className = 'feed';
  document.head.appendChild(document.createElement('script'));
  await Promise.resolve();
  assert.equal(signals.length, 0);
  document.body.style.backgroundColor = 'rgb(80, 96, 112)';
  for (let i = 0; i < 40; i++) {
    document.documentElement.dataset.theme = String(i);
    await Promise.resolve();
  }
  assert.equal(signals.length, 1);
  assert.equal(signals[0].themeColor, undefined, 'colorless invalidations take the native quiet path');
  assert.equal(samples, 18, 'no geometry queries from mutation callbacks');
  assert.equal(probe().pageBackgroundColor, '#506070');
  const meta = document.head.appendChild(document.createElement('meta'));
  meta.name = 'theme-color';
  meta.content = '#13579b';
  await Promise.resolve();
  assert.equal(signals.length, 2);
  assert.equal(probe().themeColor, '#13579b');
  meta.content = '#372f21';
  await Promise.resolve();
  assert.equal(signals.length, 3);
  assert.equal(probe().themeColor, '#372f21');
  scheme.matches = true;
  scheme.dispatchEvent(new window.Event('change'));
  assert.equal(signals.length, 4);
  assert.equal(probe().prefersDarkScheme, true);
  assert.equal(observers, 1);
  assert.equal(timers, 0);
});

test('theme observation stays off in restricted documents and rechecks a late form or route', async t => {
  const { BrowserPageChromeThemeProbe } = load(path.join(root, 'core/browser/BrowserPageChromeThemeProbe.ets'));
  const script = new BrowserPageChromeThemeProbe().buildProbeScript();
  const { window } = new JSDOM('<input type="password">', {
    url: 'https://feed.example.test/', runScripts: 'outside-only', pretendToBeVisual: true
  });
  t.after(() => window.close());
  const { document } = window;
  let samples = 0, calls = 0;
  window.__airaUserScriptNativeBridge = { pageChromeThemeSignal() { calls++; } };
  document.elementFromPoint = () => { samples++; return document.body; };
  assert.equal(window.eval(script), '');
  assert.equal(samples, 0);
  document.querySelector('input').remove();
  window.eval(script);
  document.body.innerHTML = '<input autocomplete="one-time-code">';
  document.body.className = 'dark';
  await Promise.resolve();
  document.body.innerHTML = '';
  window.history.replaceState({}, '', '/checkout');
  document.body.className = 'light';
  await Promise.resolve();
  assert.equal(calls, 0);
  window.history.replaceState({}, '', '/news');
  document.body.className = 'blue';
  await Promise.resolve();
  assert.equal(calls, 1);
});

test('a native theme response cannot overwrite a different navigation or apply a skipped sample', async () => {
  const { BrowserPageChromeThemeProbe } = load(path.join(root, 'core/browser/BrowserPageChromeThemeProbe.ets'));
  const probe = new BrowserPageChromeThemeProbe();
  const tab = { url: 'https://feed.example.test/', pendingUrl: '' };
  let applied = 0, calls = 0, resolve;
  const controller = { runJavaScript() { calls++; return new Promise(done => { resolve = done; }); } };
  const host = { resolveTab: () => tab, resolveController: () => controller, applyPageChromeTheme() { applied++; } };
  probe.runPageChromeThemeProbe('tab', host);
  tab.pendingUrl = 'https://pay.example.test/';
  resolve('{"themeColor":"#123456"}');
  await Promise.resolve();
  probe.runPageChromeThemeProbe('tab', host);
  assert.equal(calls, 1);
  tab.pendingUrl = '';
  probe.runPageChromeThemeProbe('tab', host);
  resolve('""');
  await Promise.resolve();
  assert.equal(applied, 0);
  probe.runPageChromeThemeProbe('tab', host);
  resolve('{"themeColor":"#123456"}');
  await Promise.resolve();
  assert.equal(applied, 1);
});

test('dynamic theme changes wait for the native sampling coordinator to finish deferring scroll work', async t => {
  const timers = new Map();
  let id = 0;
  const { BrowserPageChromeThemeSamplingCoordinator } = load(
    path.join(root, 'core/browser/BrowserPageChromeThemeSamplingCoordinator.ets'), {
      '../../services/web/BrowserTabPreviewCaptureService': {},
      '../../common/debug/AiraLoadScrollJankProbe': { AiraLoadScrollJankProbe: {
        beginUiTask() {}, endUiTask() {}
      } },
      '../../common/config/AiraScrollDiagnostics': { AIRA_ENABLE_SCROLL_DIAGNOSTICS: false }
    }, {
      setTimeout(callback) { timers.set(++id, callback); return id; },
      clearTimeout(key) { timers.delete(key); }
    });
  const { window } = new JSDOM('<body style="background:#123abc">', {
    url: 'https://feed.example.test/', runScripts: 'outside-only', pretendToBeVisual: true
  });
  t.after(() => window.close());
  const tab = { url: window.location.href, pendingUrl: '' };
  const facts = { activeTabId: 'tab', webPageVisible: true, tabs: [tab], chromeRuntimeState: {} };
  const colors = [];
  let defer = false;
  let samples = 0;
  window.document.elementFromPoint = () => { samples++; return window.document.body; };
  const web = { async runJavaScript(body) { return window.eval(body); } };
  const coordinator = new BrowserPageChromeThemeSamplingCoordinator({
    runtimeLifecyclePort: { resolveController: () => web },
    tabManager: { getTab: () => tab },
    resolveWebScrollInteractionCoordinator: () => ({
      getQuietDelayMs: value => value, shouldDeferTask: () => defer
    }),
    chromeRuntimeCoordinator: { applyPageChromeTheme(state, tabId, snapshot) {
      colors.push(snapshot.pageBackgroundColor);
      return state;
    } }
  }, { readFacts: () => facts });
  window.__airaUserScriptNativeBridge = { pageChromeThemeSignal: data => coordinator.handleThemeSignal('tab', data) };
  async function tick() {
    assert.equal(timers.size, 1);
    const [key, task] = timers.entries().next().value;
    timers.delete(key);
    task();
    await new Promise(resolve => setImmediate(resolve));
  }
  coordinator.scheduleScriptProbe('tab');
  coordinator.scheduleScriptProbe('tab');
  assert.equal(samples, 0);
  await tick();
  assert.deepEqual(colors, ['#123ABC']);
  defer = true;
  window.document.body.style.backgroundColor = '#456def';
  await Promise.resolve();
  await tick();
  assert.equal(samples, 9);
  defer = false;
  await tick();
  assert.deepEqual(colors, ['#123ABC', '#456DEF']);
  assert.equal(timers.size, 0);
});
