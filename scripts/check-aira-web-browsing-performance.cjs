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

test('document-start signals and native probes agree after the site changes theme', async () => {
  const { PAGE_CHROME_THEME_SIGNAL_SCRIPT } = load(path.join(root, 'services/web/WebPageChromeThemeScript.ets'));
  const { BrowserPageChromeThemeProbe } = load(path.join(root, 'core/browser/BrowserPageChromeThemeProbe.ets'));
  const probeScript = new BrowserPageChromeThemeProbe().buildProbeScript();
  const { window } = new JSDOM('<body style="background:#304050"><article></article></body>', { runScripts: 'outside-only' });
  const { document } = window;
  try {
    const timers = new Map();
    const signals = [];
    let nextId = 0;
    window.setTimeout = callback => { timers.set(++nextId, callback); return nextId; };
    window.clearTimeout = id => timers.delete(id);
    window.requestAnimationFrame = callback => callback();
    window.__airaPageChromeThemeNativeBridge = { onSignal: payload => signals.push(JSON.parse(payload)) };
    document.elementFromPoint = () => document.querySelector('article');
    window.eval(PAGE_CHROME_THEME_SIGNAL_SCRIPT);
    async function flushSignals() {
      await Promise.resolve();
      for (const [id, callback] of timers) { timers.delete(id); callback(); }
    }
    await flushSignals();
    assert.equal(signals.length, 1);
    assert.equal(signals[0].pageBackgroundColor, '#304050');
    document.body.style.backgroundColor = 'rgb(80, 96, 112)';
    await flushSignals();
    assert.equal(signals.length, 2);
    const { reason, timestamp, ...colors } = signals[1];
    assert.deepEqual(colors, JSON.parse(window.eval(probeScript)));
    assert.equal(colors.pageBackgroundColor, '#506070');
  } finally {
    window.close();
  }
});
