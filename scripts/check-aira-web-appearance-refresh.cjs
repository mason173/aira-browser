#!/usr/bin/env node
// Run the screen lifecycle, theme delivery, and palette selection offline.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const { test } = require('node:test');
const ts = require('./lib/deveco-typescript.cjs');
const root = path.resolve(__dirname, '../AiraBrowser/entry/src/main/ets');
const read = name => fs.readFileSync(path.join(root, name + '.ets'), 'utf8');

function run(source, bindings = {}) {
  const exports = {};
  const code = ts.transpileModule(source, {
    compilerOptions: { target: ts.ScriptTarget.ES2020, module: ts.ModuleKind.CommonJS }
  }).outputText;
  vm.runInNewContext(code, { exports, ...bindings });
  return exports;
}

const scope = run(read('core/theme/BrowserThemePreferenceScopes'));
function preferences() {
  const listeners = [];
  const settings = { themeMode: 'system', experiments: {}, appearance: {}, general: {} };
  return {
    getPreferences: () => settings,
    subscribe(listener) { return String(listeners.push(listener)); },
    notifyThemeModePresentationChanged() { this.emit('theme_mode', 'presentation'); },
    emit(key, origin = 'local') { listeners.forEach(listener => listener(settings, key, origin)); }
  };
}

test('resuming a web tab sends one final config after experiments and site controls', () => {
  const events = [];
  const calls = new Proxy({}, { get: (_, name) => () => { events.push(name); } });
  const repo = preferences();
  const modules = {
    '../../app/bootstrap/BrowserAppRuntime': {
      sharedPreferencesRepository: repo,
      sharedSyncExperienceCoordinator: calls,
      sharedBrowserProxyRuntimeRefreshCoordinator: { subscribe: () => 'proxy', consumePendingRefresh: () => false }
    },
    '../theme/BrowserThemePreferenceScopes': scope,
    '@ohos.router': { default: { getParams: () => ({}) } }
  };
  const { BrowserShellLifecycleCoordinator } = run(read('core/browser/BrowserShellLifecycleCoordinator'), {
    require: name => modules[name] ?? new Proxy({}, { get: () => calls })
  });
  const facts = { hasHandledInitialPageShow: false, showHomePage: false };
  const shell = new Proxy({ readFacts: () => facts }, { get: (target, key) => target[key] ?? calls[key] });
  let replaceController = false;
  const deps = new Proxy({
    adBlockCoordinator: {
      subscribeRuntimeRefresh: () => 'adblock',
      consumePendingRuntimeRefresh: () => replaceController
    },
    tabManager: { getActiveTab: () => ({ id: 'web' }) },
    runtimeLifecyclePort: { replaceControllerForRuntimeRefresh: () => ({}) }
  }, { get: (target, key) => target[key] ?? calls });
  const lifecycle = new BrowserShellLifecycleCoordinator(deps, shell);
  function checkUpdate(action, expected, before = []) {
    events.length = 0;
    action();
    const update = 'updateCurrentActiveConfigFromHost';
    assert.equal(events.filter(event => event === update).length, expected);
    for (const name of before) {
      assert.ok(events.includes(name) && events.indexOf(name) < events.indexOf(update), name);
    }
  }
  checkUpdate(() => lifecycle.handlePageShow(), 0);
  facts.hasHandledInitialPageShow = true;
  for (let pass = 0; pass < 2; pass++) {
    checkUpdate(() => lifecycle.handlePageShow(), 1, [
      'applyExperimentSettings', 'syncEnabled', 'configureCurrentPageAdBlock',
      'refreshTrackingProtectionStatus', 'refreshAppearance'
    ]);
    assert.ok(events.indexOf('resumeActiveTabOnPageForeground') > events.indexOf('updateCurrentActiveConfigFromHost'));
  }
  replaceController = true;
  checkUpdate(() => lifecycle.handlePageShow(), 1, ['releaseAll', 'syncActiveFromHost', 'configureCurrentPageAdBlock']);
  checkUpdate(() => lifecycle.refreshExperimentSettings(), 1, ['applyExperimentSettings', 'syncEnabled']);
  checkUpdate(() => repo.emit('experiments'), 1, ['applyExperimentSettings', 'syncEnabled']);
  for (const key of ['theme_mode', 'appearance', 'general']) {
    checkUpdate(() => repo.emit(key), 1, ['refreshAppearance']);
  }
});

test('system configuration publishes once before and after preference binding, including same-mode changes', () => {
  const repo = preferences();
  const events = [];
  const source = ts.createSourceFile('BrowserAppRuntime.ts', read('app/bootstrap/BrowserAppRuntime'),
    ts.ScriptTarget.ES2020, true);
  let bind, change;
  function visit(node) {
    if (ts.isIfStatement(node) && node.expression.getText() === '!browserThemePreferenceSubscriptionAttached' &&
        node.thenStatement.getText().includes('sharedPreferencesRepository.subscribe')) {
      bind = node.getText();
    }
    if (ts.isFunctionDeclaration(node) && node.name?.text === 'refreshBrowserThemeForSystemConfigurationChange') {
      change = node.getText();
    }
    ts.forEachChild(node, visit);
  }
  visit(source);
  assert.ok(bind && change);
  const runtime = run([
    'let browserThemePreferenceSubscriptionAttached = false;',
    'export function bind() {', bind, '}', change
  ].join('\n'), {
    ...scope,
    sharedPreferencesRepository: repo,
    sharedBrowserThemeModeCoordinator: { syncSystemColorMode: mode => events.push(mode) },
    syncBrowserThemeAppStorage: () => events.push('storage')
  });
  runtime.refreshBrowserThemeForSystemConfigurationChange('light');
  assert.deepEqual(events, ['light', 'storage']);
  runtime.bind();
  runtime.bind();
  repo.subscribe((_settings, key) => events.push(key));
  for (const mode of ['dark', 'dark', 'light']) {
    events.length = 0;
    runtime.refreshBrowserThemeForSystemConfigurationChange(mode);
    assert.deepEqual(events, [mode, 'storage', 'theme_mode']);
  }
  repo.getPreferences().themeMode = 'light';
  events.length = 0;
  runtime.refreshBrowserThemeForSystemConfigurationChange('dark');
  assert.deepEqual(events, []);
  repo.emit('theme_mode', 'sync');
  repo.emit('appearance');
  repo.emit('general');
  assert.deepEqual(events, ['storage', 'theme_mode', 'storage', 'appearance', 'storage', 'general']);
});

test('web page background matches all full palettes without resolving localized labels', () => {
  let lookups = 0;
  function load(name) {
    return run(read(name), {
      $r: key => key,
      require: id => id.endsWith('/AppResourceText')
        ? { resolveAppResourceText: key => { lookups++; return key; } }
        : load(path.join(path.dirname(name), id))
    });
  }
  const { BrowserThemePaletteService } = load('services/theme/BrowserThemePaletteService');
  const service = new BrowserThemePaletteService();
  const ids = service.listPalettes().map(palette => palette.id);
  assert.ok(ids.length > 1 && lookups > 0);
  for (const id of [...ids, 'unknown-palette']) {
    for (const mode of ['light', 'dark']) {
      const expected = service.resolveTokens(id, mode).pageBackground;
      lookups = 0;
      assert.equal(service.resolvePageBackground(id, mode), expected);
      assert.equal(lookups, 0);
    }
  }
});
