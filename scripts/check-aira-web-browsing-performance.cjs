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
    assert.equal(samples, 5);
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

test('viewport voting agrees with the full nine-point scan for ties, missing points and seeded samples', t => {
  const { PAGE_CHROME_THEME_SNAPSHOT_SCRIPT } = load(path.join(root, 'services/web/WebPageChromeThemeScript.ets'));
  const { window } = new JSDOM('<body></body>', { runScripts: 'outside-only' });
  t.after(() => window.close());
  const { document } = window;
  const sample = window.eval('(function () {' + PAGE_CHROME_THEME_SNAPSHOT_SCRIPT +
    '\nreturn resolvePageBackgroundColor; })()');
  const palette = Array.from({ length: 10 }, (_, i) => ({
    css: 'rgba(' + i + ', 32, 255, 0.8)', hex: '#0' + i + '20ff'
  }));
  let points = [], calls = 0;
  document.elementFromPoint = () => points[calls++];
  window.getComputedStyle = node => ({
    backgroundColor: node === document.documentElement ? 'rgb(10, 11, 12)' : node.css
  });
  function compare(input) {
    // The original algorithm chooses the first color to reach the winning count,
    // even when another color appeared earlier and later tied that count.
    const counts = new Map();
    let best = '', maximum = 0, expectedReads = 9;
    points = input.map(value => palette[value] ?? null);
    points.forEach((point, index) => {
      if (!point) return;
      const count = (counts.get(point.hex) ?? 0) + 1;
      counts.set(point.hex, count);
      if (count === 5) expectedReads = index + 1;
      if (count > maximum) { best = point.hex; maximum = count; }
    });
    calls = 0;
    assert.equal(sample(), maximum >= 2 ? best : '#0a0b0c', input.join(','));
    assert.equal(calls, expectedReads, input.join(','));
  }
  for (const votes of [
    [0, 0, 0, 0, 0, 1, 1, 1, 1], [0, 1, 1, 0, 1, 0, 1, 0, -1],
    [0, 1, 0, 1, 0, 1, 0, 1, 1], [0, 1, 2, 3, 4, 5, 6, 7, 8],
    Array(9).fill(-1), [0, -1, -1, -1, -1, -1, -1, -1, 0]
  ]) compare(votes);
  let seed = 0x41922;
  for (let i = 0; i < 1000; i++) {
    compare(Array.from({ length: 9 }, () => {
      seed = (Math.imul(1664525, seed) + 1013904223) >>> 0;
      return Math.floor(seed / 0x100000000 * (3 + i % 9)) - 1;
    }));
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
  assert.equal(samples, 10, 'no geometry queries from mutation callbacks');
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

function themeMutationFixture(t, weakRefs = true) {
  const { PAGE_CHROME_THEME_PROBE_SCRIPT } = load(path.join(root, 'services/web/WebPageChromeThemeScript.ets'));
  const { window } = new JSDOM('<main></main>', {
    url: 'https://feed.example.test/news', runScripts: 'outside-only', pretendToBeVisual: true
  });
  t.after(() => window.close());
  const { document } = window;
  if (!weakRefs) window.WeakRef = undefined;
  let now = 10000;
  const counts = { checks: 0, sends: 0, values: 0, timers: 0 };
  window.Date.now = () => now;
  document.elementFromPoint = () => document.body;
  window.setTimeout = window.setInterval = window.requestAnimationFrame = () => ++counts.timers;
  const query = document.querySelector.bind(document);
  document.querySelector = selector => {
    if (selector.includes('password')) counts.checks++;
    return query(selector);
  };
  const activate = () => { window.__airaUserScriptNativeBridge = { pageChromeThemeSignal() { counts.sends++; } }; };
  activate();
  const probe = () => window.eval(PAGE_CHROME_THEME_PROBE_SCRIPT);
  assert.ok(probe());
  counts.checks = 0;
  const change = async (frames = 1) => {
    for (let i = 0; i < frames; i++) {
      now += 20;
      document.documentElement.style.setProperty('--scroll-progress', now);
      await Promise.resolve();
    }
  };
  function addField() {
    const field = document.createElement('input');
    field.type = 'password';
    Object.defineProperty(field, 'value', { get() { counts.values++; return ''; } });
    document.body.appendChild(field);
    return field;
  }
  return { window, document, counts, activate, probe, change, addField };
}

test('root animation reuses a matching field and rechecks removals, type, route and document changes', async t => {
  for (const weakRefs of [true, false]) {
    const { window, document, counts, probe, change, addField } = themeMutationFixture(t, weakRefs);
    const first = addField();
    await change(500);
    assert.equal(counts.checks, 1);
    const second = addField();
    first.remove();
    await change();
    assert.equal(counts.sends, 0, 'the next field still blocks sampling');
    second.type = 'text';
    await change();
    assert.equal(counts.sends, 1);
    probe();
    second.autocomplete = 'one-time-code';
    await change();
    document.implementation.createHTMLDocument().body.appendChild(second);
    await change();
    assert.equal(counts.sends, 2);
    probe();
    const third = addField();
    await change();
    window.history.replaceState({}, '', '/login');
    third.remove();
    await change();
    assert.equal(counts.sends, 2);
    window.history.replaceState({}, '', '/news');
    await change();
    assert.equal(counts.sends, 3);
    assert.equal(counts.values, 0);
    assert.equal(counts.timers, 0);
  }
});

test('missing and failing theme bridges do not cause a selector scan on each animation frame', async t => {
  const { window, counts, activate, change } = themeMutationFixture(t);
  delete window.__airaUserScriptNativeBridge;
  await change(500);
  assert.equal(counts.checks, 0);
  let failures = 0;
  window.__airaUserScriptNativeBridge = { pageChromeThemeSignal() { failures++; throw new Error('bridge'); } };
  await change(500);
  assert.ok(failures > 1 && failures <= 5);
  assert.equal(counts.checks, failures);
  activate();
  await change();
  assert.equal(counts.sends, 1);
  assert.equal(counts.timers, 0);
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
  assert.equal(samples, 5);
  defer = false;
  await tick();
  assert.deepEqual(colors, ['#123ABC', '#456DEF']);
  assert.equal(timers.size, 0);
});

function themeSamplingFixture() {
  const timers = new Map();
  let id = 0, now = 10000;
  const { BrowserPageChromeThemeSamplingCoordinator } = load(
    path.join(root, 'core/browser/BrowserPageChromeThemeSamplingCoordinator.ets'), {
      '../../services/web/BrowserTabPreviewCaptureService': { buildBrowserTabPreviewComponentSnapshotId: key => key },
      '../../common/debug/AiraLoadScrollJankProbe': { AiraLoadScrollJankProbe: { beginUiTask() {}, endUiTask() {} } },
      '../../common/config/AiraScrollDiagnostics': { AIRA_ENABLE_SCROLL_DIAGNOSTICS: false }
    }, {
      Date: { now: () => now },
      setTimeout(callback, delay) { timers.set(++id, { callback, delay }); return id; },
      clearTimeout(key) { timers.delete(key); }
    });
  const tab = { id: 'tab', url: 'https://feed.example.test/', pendingUrl: '' };
  const facts = { tabs: [tab], activeTabId: 'tab', webPageVisible: true, chromeRuntimeState: {} };
  const colors = [], themes = [], samples = [], probes = [];
  const control = {
    controller: { runJavaScript() { return new Promise(done => probes.push(done)); } },
    scrolling: false
  };
  const coordinator = new BrowserPageChromeThemeSamplingCoordinator({
    runtimeLifecyclePort: { resolveController: () => control.controller },
    tabManager: { getTab: (tabs, key) => tabs.find(entry => entry.id === key) },
    resolveWebScrollInteractionCoordinator: () => ({
      getQuietDelayMs: ms => ms, shouldDeferTask: () => control.scrolling
    }),
    colorSampler: { sample() { return new Promise((resolve, reject) => samples.push({ resolve, reject })); } },
    chromeRuntimeCoordinator: {
      clearPageChromeTheme: state => state,
      applyPageChromeVisualTopColor(state, key, color) { colors.push(color); return state; },
      applyPageChromeTheme(state, key, snapshot) {
        themes.push(snapshot.themeColor);
        return state.themeColor === snapshot.themeColor ? state : snapshot;
      }
    }
  }, {
    readFacts: () => facts, resolveVisualSamplingContext: () => ({}),
    publishChromeRuntimeState(state) { facts.chromeRuntimeState = state; },
    syncBottomPanelStatusBarStyle() {}
  });
  const tick = () => {
    assert.equal(timers.size, 1);
    const [key, { callback, delay }] = timers.entries().next().value;
    timers.delete(key);
    now += delay;
    callback();
    return delay;
  };
  return { coordinator, tab, facts, control, timers, samples, colors, probes, themes, tick };
}

const settleTheme = () => new Promise(resolve => setImmediate(resolve));

test('obsolete visual reads cannot paint a new navigation, controller or hidden tab', async () => {
  const { coordinator, tab, facts, control, tick, samples, colors, timers } = themeSamplingFixture();
  const schedule = () => coordinator.scheduleVisualSample('tab');
  for (const invalidate of [
    () => { tab.url += 'article'; },
    () => { tab.pendingUrl = 'https://news.example.test/'; },
    () => { control.controller = {}; },
    () => { facts.showTabsSheet = true; },
    () => { facts.visualSamplingSuppressed = true; },
    () => { tab.runtimeState = 'suspended'; },
    () => { facts.activeTabId = 'other'; coordinator.clearTab('tab'); facts.activeTabId = 'tab'; }
  ]) {
    schedule();
    tick();
    invalidate();
    samples.shift().resolve({ color: '#BADBAD' });
    await settleTheme();
    assert.deepEqual(colors, []);
    facts.showTabsSheet = facts.visualSamplingSuppressed = false;
    tab.runtimeState = 'active';
  }
  schedule();
  tick();
  coordinator.clearTab('tab'); // Reload, same URL and controller.
  schedule();
  tick();
  samples.shift().resolve({ color: '#BADBAD' });
  await settleTheme();
  schedule();
  assert.equal(timers.size, 0, 'late completion must not release the current read');
  samples.shift().resolve({ color: '#112233' });
  await settleTheme();
  assert.deepEqual(colors, ['#112233']);
  coordinator.clearTab('tab');
  schedule();
  assert.equal(tick(), 120, 'the next page must not inherit a completed read cooldown');
  samples.shift().resolve({ color: '' });
  await settleTheme();
});

test('protected URLs block queued and new visual and script work, including native theme signals', () => {
  const { coordinator, tab, tick, samples, themes, timers } = themeSamplingFixture();
  coordinator.scheduleVisualSample('tab');
  tab.pendingUrl = 'https://pay.example.test/';
  tick();
  assert.equal(samples.length, 0);
  for (const key of ['pendingUrl', 'url']) {
    tab.pendingUrl = '';
    tab[key] = 'https://feed.example.test/login';
    coordinator.scheduleVisualSample('tab');
    coordinator.scheduleScriptProbe('tab');
    coordinator.handleThemeSignal('tab', '{"themeColor":"#123456"}');
    assert.equal(timers.size, 0);
    assert.deepEqual(themes, []);
  }
});

test('same-document reads share one timer and one in-flight sample, with one follow-up for changed colors', async () => {
  const { coordinator, control, tick, samples, colors, timers } = themeSamplingFixture();
  const schedule = () => coordinator.scheduleVisualSample('tab');
  schedule();
  const timerId = timers.keys().next().value;
  schedule();
  assert.ok(timers.has(timerId));
  control.scrolling = true;
  tick();
  assert.equal(samples.length, 0);
  control.scrolling = false;
  tick();
  for (let i = 0; i < 20; i++) schedule();
  assert.equal(timers.size, 0);
  for (const color of ['#112233', '#445566', '#445566']) {
    coordinator.handleThemeSignal('tab', JSON.stringify({ themeColor: color }));
  }
  assert.equal(timers.size, 0);
  samples.shift().resolve({ color: '#BADBAD' });
  await settleTheme();
  assert.deepEqual(colors, []);
  assert.ok(tick() >= 1200, 'visual cooldown must survive a theme change');
  control.scrolling = true;
  samples.shift().resolve({ color: '#BBBBBB' });
  await settleTheme();
  assert.deepEqual(colors, []);
  control.scrolling = false;
  tick();
  samples.shift().resolve({ color: '#445566' });
  await settleTheme();
  assert.deepEqual(colors, ['#445566']);
  assert.equal(timers.size, 0);
  schedule();
  tick();
  samples.shift().reject(new Error('synthetic read failure'));
  await settleTheme();
  schedule();
  tick();
  samples.shift().resolve({ color: '#778899' });
  await settleTheme();
  assert.deepEqual(colors, ['#445566', '#778899']);
});

test('clearTab rejects an old script response even when a reload reuses the URL and controller', async () => {
  const { coordinator, probes, tick, themes, timers } = themeSamplingFixture();
  coordinator.scheduleScriptProbe('tab');
  tick();
  coordinator.clearTab('tab');
  probes.shift()('{"themeColor":"#123456"}');
  await settleTheme();
  assert.deepEqual(themes, []);
  assert.equal(timers.size, 0);
});
