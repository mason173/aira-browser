// Drive the production coordinators with a virtual clock, synthetic colors and a fake window.
const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const ts = require('./lib/deveco-typescript.cjs');
const root = path.resolve(__dirname, '../AiraBrowser/entry/src/main/ets');

function load(file, stubs = {}, globals = {}) {
  const exports = {};
  const code = ts.transpileModule(fs.readFileSync(file + '.ets', 'utf8'), {
    compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 }
  }).outputText;
  vm.runInNewContext(code, { exports, ...globals, require(name) {
    return stubs[name] ?? load(path.resolve(path.dirname(file), name), stubs, globals);
  } }, { filename: file });
  return exports;
}

const settle = () => new Promise(resolve => setImmediate(resolve));
const { BrowserChromeRuntimeCoordinator } = load(path.join(root, 'core/browser/BrowserChromeRuntimeCoordinator'));
const chrome = new BrowserChromeRuntimeCoordinator();
const snapshot = (color, dark = false) => ({
  themeColor: color, pageBackgroundColor: color, prefersDarkScheme: dark, supportsDarkAppearance: dark
});

test('the actual strip determines icon contrast without overriding home, video, reader or immersion', () => {
  for (const dark of [true, false]) {
    for (const [color, light] of [['#FFFFFF', false], ['#F1F1F1', false], ['#19202A', true]]) {
      const state = chrome.applyPageChromeTheme(chrome.createState(), 'a', snapshot(color, dark));
      const input = { state, activeTabId: 'a', resolvedThemeMode: dark ? 'dark' : 'light',
        pageDrawnUnderTopSafeArea: false, webPageVisible: true, bottomPanelHigh: false,
        bottomPanelVisible: true, homePageVisible: false, readerModeVisible: false };
      assert.equal(chrome.resolveWebTopSafeAreaBackdropColor(input), color);
      assert.equal(chrome.shouldUseLightStatusBarContent(input), light);
      assert.equal(chrome.shouldUseLightStatusBarContent({ ...input, readerModeVisible: true, readerModeTheme: 'light' }), false);
      assert.equal(chrome.shouldUseLightStatusBarContent({ ...input, homePageVisible: true, homeForegroundTone: 'dark' }), false);
      assert.equal(chrome.shouldUseLightStatusBarContent({ ...input, webVideoControllerActive: true }), true);
      assert.equal(chrome.shouldUseLightStatusBarContent({ ...input, pageDrawnUnderTopSafeArea: true }), dark);
    }
  }
});

function statusWindow() {
  let color = '', fail = false, pause;
  const writes = [];
  const main = {
    async setWindowSystemBarProperties(value) {
      writes.push(value.statusBarContentColor);
      if (fail) throw new Error('not ready');
      if (pause) await pause;
      color = value.statusBarContentColor;
    },
    getWindowSystemBarProperties() { return { statusBarContentColor: color }; }
  };
  const { BrowserStatusBarStyleService } = load(path.join(root, 'services/browser/BrowserStatusBarStyleService'), {
    '@kit.ArkUI': { window: { getLastWindow: async () => main } }
  });
  const service = new BrowserStatusBarStyleService();
  const context = {};
  return { writes, apply: (light, force = false) => service.applyLightContentStyle(context, light, force),
    failure(flag) { fail = flag; }, hold() { let release; pause = new Promise(done => release = done); return release; } };
}

test('a burst of intermediate icon colors collapses to the latest, even with a platform write pending', async () => {
  const f = statusWindow();
  const burst = () => { for (let i = 0; i < 20; i++) f.apply(i % 2 === 1); };
  burst();
  await settle();
  assert.deepEqual(f.writes, ['#FFFFFFFF']);
  const release = f.hold();
  f.apply(false);
  await settle();
  burst();
  release();
  await settle();
  assert.deepEqual(f.writes, ['#FFFFFFFF', '#FF000000', '#FFFFFFFF']);
  f.apply(true);
  await settle();
  assert.equal(f.writes.length, 3);
  f.apply(true, true);
  await settle();
  assert.equal(f.writes.length, 4, 'page return still forces a write');
});

test('a failed platform write is not mistaken for an applied icon style', async () => {
  const f = statusWindow();
  f.failure(true);
  f.apply(true);
  await settle();
  f.failure(false);
  f.apply(true);
  await settle();
  assert.deepEqual(f.writes, ['#FFFFFFFF', '#FFFFFFFF']);
});

function fixture() {
  let now = 5000, serial = 0;
  const timers = new Map();
  const { BrowserPageChromeThemeSamplingCoordinator } = load(
    path.join(root, 'core/browser/BrowserPageChromeThemeSamplingCoordinator'), {
      '../../services/web/BrowserTabPreviewCaptureService': { buildBrowserTabPreviewComponentSnapshotId: key => key },
      '../../common/debug/AiraLoadScrollJankProbe': { AiraLoadScrollJankProbe: { beginUiTask() {}, endUiTask() {} } },
      '../../common/config/AiraScrollDiagnostics': { AIRA_ENABLE_SCROLL_DIAGNOSTICS: false }
    }, {
      Date: { now: () => now },
      setTimeout(fn, ms) { timers.set(++serial, { fn, at: now + ms }); return serial; },
      clearTimeout(id) { timers.delete(id); }
    });
  // BrowserWebEventCommitCoordinator stores the committed URL in BOTH fields.
  const tab = { id: 'a', url: 'https://site.test/a', pendingUrl: 'https://site.test/a',
    runtimeState: 'active', lastLoadedAt: now };
  const facts = { tabs: [tab], activeTabId: 'a', webPageVisible: true, chromeRuntimeState: chrome.createState() };
  const control = { visual: '#123456', css: snapshot('#123456'), scrolling: false };
  const reads = [], scripts = [];
  const controller = { async runJavaScript() { scripts.push(now); return JSON.stringify(control.css); } };
  const c = new BrowserPageChromeThemeSamplingCoordinator({
    runtimeLifecyclePort: { resolveController: () => controller },
    tabManager: { getTab: () => tab },
    resolveWebScrollInteractionCoordinator: () => ({
      getQuietDelayMs: delay => delay, shouldDeferTask: () => control.scrolling
    }),
    colorSampler: { async sample(request) { reads.push(now); return { color: control.visual }; } },
    chromeRuntimeCoordinator: chrome
  }, {
    readFacts: () => facts, resolveVisualSamplingContext: () => ({}),
    publishChromeRuntimeState(state) { facts.chromeRuntimeState = state; }, syncBottomPanelStatusBarStyle() {}
  });
  async function advance(ms = 5000) {
    const end = now + ms;
    while (timers.size) {
      const [id, next] = [...timers.entries()].sort(([, a], [, b]) => a.at - b.at)[0];
      if (next.at > end) break;
      timers.delete(id);
      now = next.at;
      next.fn();
      await settle();
    }
    now = end;
  }
  const backdrop = () => chrome.resolveWebTopSafeAreaBackdropColor({ ...facts, state: facts.chromeRuntimeState,
    pageDrawnUnderTopSafeArea: false, resolvedThemeMode: 'light' });
  const loadPage = () => { c.scheduleScriptProbe('a'); c.scheduleVisualSample('a'); };
  return { c, tab, facts, control, reads, scripts, advance, backdrop, loadPage };
}

test('a matching stable initial frame is reused, a changed theme with no reliable pixels uses current CSS', async () => {
  const f = fixture();
  f.loadPage();
  f.loadPage();
  await f.advance();
  assert.equal(f.backdrop(), '#123456');
  assert.equal(f.reads.length, 1);
  assert.equal(f.scripts.length, 1);
  f.control.css = snapshot('#FEF100');
  f.control.visual = '';
  f.c.handleThemeSignal('a', '{"reason":"theme-change"}');
  await f.advance();
  assert.equal(f.reads.length, 2);
  assert.equal(f.backdrop(), '#FEF100');
});

test('a differing header keeps its second measurement and real pixels still take priority', async () => {
  const f = fixture();
  f.loadPage();
  await f.advance(130);
  f.control.visual = '#770000';
  f.control.css = snapshot('#999999');
  await f.advance();
  assert.equal(f.reads.length, 2);
  assert.equal(f.backdrop(), '#770000');
});

test('same-document transitions keep the current strip until the new route is measured, login clears it', async () => {
  const f = fixture();
  f.loadPage();
  await f.advance();
  f.tab.url = f.tab.pendingUrl = 'https://site.test/b';
  f.control.visual = '#230023';
  f.c.refreshDocument('a');
  assert.equal(f.backdrop(), '#123456');
  await f.advance();
  assert.equal(f.backdrop(), '#230023');
  const before = [f.reads.length, f.scripts.length];
  f.tab.url = f.tab.pendingUrl = 'https://site.test/login';
  f.c.refreshDocument('a');
  await f.advance();
  assert.equal(f.backdrop(), '');
  assert.deepEqual([f.reads.length, f.scripts.length], before);
});

test('returning from a hidden tab completes a missed probe once, and ignores settled tabs', async () => {
  const f = fixture();
  f.loadPage();
  await f.advance(130);
  f.facts.showTabsSheet = true;
  await f.advance();
  assert.equal(f.scripts.length, 0);
  f.facts.showTabsSheet = false;
  f.c.resumeTab('a');
  f.c.resumeTab('a');
  await f.advance();
  assert.equal(f.scripts.length, 1);
  assert.equal(f.reads.length, 1);
  f.c.resumeTab('a');
  await f.advance();
  assert.equal(f.scripts.length, 1);
  assert.equal(f.reads.length, 1);
});

test('appearance and site changes survive a covered page and are measured on return, without polling', async () => {
  const f = fixture();
  f.c.syncAppearance('light', false, false);
  f.loadPage();
  await f.advance();
  for (let i = 0; i < 20; i++) f.c.syncAppearance('light', false, false);
  await f.advance();
  assert.equal(f.reads.length, 1);
  assert.equal(f.scripts.length, 1);
  f.facts.webPageVisible = false;
  f.c.syncAppearance('dark', true, false);
  f.c.refreshDocument('a');
  await f.advance();
  assert.equal(f.reads.length, 1);
  assert.equal(f.scripts.length, 1);
  f.facts.webPageVisible = true;
  f.control.visual = '#323232';
  f.c.resumeTab('a');
  await f.advance();
  assert.equal(f.backdrop(), '#323232');
  assert.equal(f.reads.length, 2);
  assert.equal(f.scripts.length, 2);
  f.facts.visualSamplingSuppressed = true;
  f.c.syncAppearance('dark', true, true);
  f.c.scheduleVisualSample('a');
  await f.advance();
  assert.equal(f.reads.length, 2, 'no separate strip in always immersive mode');
  f.facts.visualSamplingSuppressed = false;
  f.c.syncAppearance('dark', true, false);
  await f.advance();
  assert.equal(f.reads.length, 3);
  await f.advance(60000);
  assert.equal(f.reads.length, 3, 'no idle polling');
});

test('a theme change skips obsolete in-flight reads and never retries a stale or moving surface', async () => {
  const f = fixture();
  const requests = [];
  f.c.dependencies.colorSampler.sample = request => new Promise(done => requests.push({ request, done }));
  f.c.scheduleVisualSample('a');
  await f.advance(130);
  const first = requests.shift();
  assert.equal(first.request.canRetry(), true);
  f.control.scrolling = true;
  assert.equal(first.request.canRetry(), false);
  f.control.scrolling = false;
  f.c.refreshDocument('a');
  assert.equal(first.request.canRetry(), false);
  first.done({ color: '#E00000' });
  await settle();
  assert.equal(f.backdrop(), '');
  await f.advance();
  assert.equal(requests.length, 1);
  f.tab.pendingUrl = 'https://login.site.test/';
  const last = requests.shift();
  assert.equal(last.request.canRetry(), false);
  last.done({ color: '#AA0000' });
  await settle();
  assert.notEqual(f.backdrop(), '#AA0000');
});

test('a protected route, suspended tab or loading document never starts a resume read', async () => {
  const f = fixture();
  for (const runtimeState of ['loading', 'restoring', 'discarded', 'suspended', 'cold']) {
    f.tab.runtimeState = runtimeState;
    f.c.resumeTab('a');
    await f.advance();
  }
  f.tab.runtimeState = 'active';
  f.tab.pendingUrl = 'https://site.test/next';
  f.c.resumeTab('a');
  await f.advance();
  f.tab.url = f.tab.pendingUrl = 'https://site.test/checkout';
  f.c.resumeTab('a');
  await f.advance();
  assert.deepEqual([f.reads.length, f.scripts.length], [0, 0]);
});

test('an inconclusive confirmation of a different first header keeps the only trusted visual sample', async () => {
  const f = fixture();
  f.control.css = snapshot('#EEEEEE');
  f.loadPage();
  await f.advance(130);
  f.control.visual = '';
  await f.advance();
  assert.equal(f.reads.length, 2);
  assert.equal(f.backdrop(), '#123456', 'first CSS metadata is not a later theme change');
});

test('tab switching after a theme notification defers the missed probe until it is visible again', async () => {
  const f = fixture();
  f.loadPage();
  await f.advance();
  f.c.handleThemeSignal('a', '{"reason":"theme-change"}');
  f.facts.activeTabId = 'b';
  await f.advance();
  assert.equal(f.scripts.length, 1);
  f.control.visual = '#CD9A20';
  f.control.css = snapshot('#CD9A20');
  f.facts.activeTabId = 'a';
  f.c.resumeTab('a');
  await f.advance();
  assert.equal(f.scripts.length, 2);
  assert.equal(f.backdrop(), '#CD9A20');
  f.c.clearTab('a');
  assert.deepEqual(Object.keys(f.facts.chromeRuntimeState.pageChromeThemes), []);
});

const { resolveWebToolbarPalette } = load(path.join(root, 'core/browser/BrowserWebToolbarPalette'));

function relativeLuminance(color) {
  const [r, g, b] = color.slice(1).match(/../g).map(value => {
    const c = parseInt(value, 16) / 255;
    return c <= 0.04045 ? c / 12.92 : ((c + 0.055) / 1.055) ** 2.4;
  });
  return 0.2126 * r + 0.7152 * g + 0.0722 * b;
}

test('split and dock keep addresses, tab counts and symbols readable on tinted bars and fields', () => {
  const colors = new Set(['#767676', '#777777', '#FF0000', '#00FF00', '#0000FF', '#808000', '#0080FF']);
  for (let r = 0; r <= 255; r += 17) {
    for (let g = 0; g <= 255; g += 17) {
      for (let b = 0; b <= 255; b += 17) {
        colors.add('#' + [r, g, b].map(c => c.toString(16).padStart(2, '0')).join(''));
      }
    }
  }
  for (const color of colors) {
    const palette = resolveWebToolbarPalette(color, 'light', 'split', true);
    assert.equal(palette.background, color);
    assert.equal(palette.lightContent, palette.foreground === '#FFFFFF');
    for (const surface of [color, palette.field]) {
      const base = relativeLuminance(surface);
      for (const [ink, minimum] of [[palette.foreground, 4.5], [palette.secondary, 3]]) {
        const level = relativeLuminance(ink);
        assert.ok((Math.max(level, base) + 0.05) / (Math.min(level, base) + 0.05) >= minimum,
          `${color}: ${ink} on ${surface} must meet ${minimum}:1`);
      }
    }
  }
});

test('toolbar uses the active strip with no new reads during scrolling, and releases stale colors', async () => {
  const f = fixture();
  f.loadPage();
  await f.advance();
  const color = f.backdrop();
  const palette = resolveWebToolbarPalette(color, 'light', 'split', true);
  assert.equal(palette.background, '#123456');
  f.control.scrolling = true;
  for (let tick = 0; tick < 600; tick++) {
    assert.equal(resolveWebToolbarPalette(f.backdrop(), 'light', 'dock', true, palette), palette);
  }
  await f.advance();
  assert.equal(f.reads.length, 1);
  assert.equal(f.scripts.length, 1);
  for (const [value, mode, style, enabled] of [
    [color, 'dark', 'split', true], [color, 'light', 'floating', true], [color, 'light', 'dock', false],
    ['', 'light', 'split', true], ['#00FFFFFF', 'light', 'dock', true]
  ]) {
    assert.equal(resolveWebToolbarPalette(value, mode, style, enabled, palette), undefined);
  }
  const next = resolveWebToolbarPalette('#FF0000', 'light', 'dock', true, palette);
  assert.equal(next.lightContent, false);
  assert.equal(chrome.shouldUseLightStatusBarContent({}, next.background, next.lightContent), false);
  f.facts.activeTabId = 'no-theme-yet';
  assert.equal(resolveWebToolbarPalette(f.backdrop(), 'light', 'split', true, next), undefined);
});

test('old appearance data defaults on and disabling page color survives other toolbar edits', async () => {
  const stubs = {
    '@kit.PerformanceAnalysisKit': { hilog: { info() {}, warn() {}, error() {} } },
    '@kit.ArkData': {}, '@ohos.url': { default: { URL } }, '../../app/bootstrap/AppRuntimeContext': {}
  };
  const { PreferencesRepository, DEFAULT_BROWSER_APPEARANCE_SETTINGS: defaults } =
    load(path.join(root, 'data/preferences/PreferencesRepository'), stubs, { $r: key => key });
  const { ArkPreferencesStorageAdapter } =
    load(path.join(root, 'data/preferences/ArkPreferencesStorageAdapter'), stubs, { $r: key => key });
  let stored = '{}';
  const adapter = new ArkPreferencesStorageAdapter();
  adapter.store = { getSync: () => stored, putSync: (_key, value) => { stored = value; }, flush: async () => {} };
  const prefs = new PreferencesRepository(adapter);
  assert.equal((await adapter.readAppearanceSettings(defaults)).toolbarPageColorEnabled, true);
  await prefs.updateToolbarPageColorEnabled(false);
  await prefs.updateToolbarChromeStyle('dock');
  await prefs.updateTopImmersionSettings(true, false);
  await prefs.updateBottomToolbarScrollBehavior('hidden');
  await prefs.updateToolbarChromeStyle('split');
  const saved = await adapter.readAppearanceSettings(defaults);
  assert.equal(saved.toolbarPageColorEnabled, false);
  assert.equal(saved.toolbarChromeStyle, 'split');
  adapter.store.putSync = () => { throw Error('write failed'); };
  await assert.rejects(prefs.updateToolbarPageColorEnabled(true), /write failed/);
  assert.equal(prefs.getPreferences().appearance.toolbarPageColorEnabled, false);
});
