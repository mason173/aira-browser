#!/usr/bin/env node
'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const ts = require('./lib/deveco-typescript.cjs');
const root = path.resolve(__dirname, '../AiraBrowser/entry/src/main/ets');
const read = relative => fs.readFileSync(path.join(root, relative), 'utf8');
const page = read('app/pages/BrowserToolbarCustomizationPage.ets');
const screen = read('app/components/settings/BrowserToolbarCustomizationScreen.ets');

function evaluate(source, globals = {}) {
  const module = { exports: {} };
  const compiled = ts.transpileModule(source, {
    compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 }
  });
  vm.runInNewContext(compiled.outputText, { module, exports: module.exports, $r: name => name, ...globals });
  return module.exports;
}
const modules = new Map();
function load(relative) {
  if (!modules.has(relative)) {
    modules.set(relative, evaluate(read(relative), {
      require: id => load(path.posix.normalize(path.posix.join(path.posix.dirname(relative), `${id}.ets`)))
    }));
  }
  return modules.get(relative);
}
function method(source, name) {
  return source.match(new RegExp(`  (?:private )?${name}\\([^]*?\\n  }`))?.[0] ?? '';
}

const { BrowserToolbarScrollBehaviorSettingsViewModel } =
  load('core/settings/BrowserToolbarScrollBehaviorSettingsViewModel.ets');
let preferences;
const { ToolbarPage, ToolbarScreen } = evaluate(`
  export class ToolbarPage { ${method(page, 'onPageShow')} }
  export class ToolbarScreen {
    ${method(screen, 'refreshState')}
    ${method(screen, 'refreshScrollBehaviorCopy')}
  }
`, { sharedPreferencesRepository: { getPreferences: () => preferences } });
// Follow the actual page-to-component binding and @Watch target. No component
// remount or aboutToAppear is allowed when returning from the options page.
const revisionField = page.match(/refreshRevision:\s*this\.(\w+)/)?.[1];
const watcher = screen.match(/@Prop\s+@Watch\('([^']+)'\)\s+refreshRevision:/)?.[1];
for (const style of ['floating', 'split', 'dock']) {
  for (const initial of ['fixed', 'compact', 'hidden']) {
    preferences = { toolbarLayout: {}, experiments: { webBottomSafeAreaEnabled: false },
      appearance: { toolbarChromeStyle: style, bottomToolbarScrollBehavior: initial,
        globalImmersionEnabled: false, alwaysTopImmersionEnabled: false } };
    const route = new ToolbarPage();
    if (revisionField) route[revisionField] = 0;
    const mounted = Object.assign(new ToolbarScreen(), {
      viewModel: { buildState: settings => settings },
      scrollBehaviorViewModel: new BrowserToolbarScrollBehaviorSettingsViewModel()
    });
    mounted.refreshState();
    for (const selected of ['hidden', 'fixed', 'compact']) {
      preferences.appearance.bottomToolbarScrollBehavior = selected;
      const before = route[revisionField];
      route.onPageShow?.();
      if (revisionField && watcher && route[revisionField] !== before) mounted[watcher]();
      const actual = mounted.scrollBehaviorViewModel.formatBehaviorTitle(
        mounted.scrollBehavior, mounted.toolbarChromeStyle);
      const expected = mounted.scrollBehaviorViewModel.formatBehaviorTitle(selected, style);
      assert.equal(actual, expected,
        `Returning to the mounted toolbar page must update its summary: ${style}, ${initial} -> ${selected}`);
    }
  }
}
console.log('Toolbar settings return refresh passed: retained page, all styles and scroll options.');

// Exercise the retained shell and the same split/dock component through page and theme changes.
const shell = read('app/pages/BrowserShellPage.ets');
const split = read('app/components/browser/BrowserSplitToolbarChrome.ets');
const { BrowserChromeRuntimeCoordinator } = load('core/browser/BrowserChromeRuntimeCoordinator.ets');
const { resolveWebToolbarPalette } = load('core/browser/BrowserWebToolbarPalette.ets');
const { Shell, Bars } = evaluate(`
  export class Shell { ${method(shell, 'syncBottomPanelStatusBarStyle')} }
  export class Bars {
    ${method(split, 'restingWebPalette')}
    ${method(split, 'resolveBarBackground')}
    ${method(split, 'resolveChromeIconColor')}
    ${method(split, 'resolveChromePressedColor')}
  }
`, {
  sharedPreferencesRepository: { getPreferences: () => preferences },
  DEFAULT_HOME_WALLPAPER_PRESENTATION_STATE: {}, getContext: () => ({}), resolveWebToolbarPalette
});
const chrome = new BrowserChromeRuntimeCoordinator();
let palette, updates = 0, lightContent;
const instance = Object.assign(new Shell(), {
  activeTabId: 'a', showHomePage: false, isWebPageDrawnUnderTopSafeArea: () => false,
  browserChromeRuntimeCoordinator: chrome, browserChromeRuntimeState: chrome.createState(),
  browserThemeModeCoordinator: { resolveEffectiveMode: mode => mode },
  readerModeSessionSnapshot: { state: { visible: false } },
  isRootBottomPanelEffectiveHomeMode: () => false, isRootBottomPanelEffectiveWebMode: () => true,
  isLargeScreenShellFamilyActive: () => false, isWebAppSurfaceActive: () => false,
  browserStatusBarStyleService: { applyLightContentStyle(_, light) { lightContent = light; } },
  browserPageChromeThemeSamplingCoordinator: { syncAppearance() {} }
});
Object.defineProperty(instance, 'webToolbarPalette', {
  get: () => palette, set(value) { updates++; palette = value; }
});
const bars = Object.assign(new Bars(), {
  sessionMode: 'chrome', pageBackgroundColor: 'editor', textColor: 'theme-text',
  barBackgroundColor: 'split-default', dockBarBackgroundColor: 'dock-default'
});
assert.match(shell, /webPalette: this\.webToolbarPalette/);
assert.match(screen, /if \(isSplitFamilyStyle\(this\.toolbarChromeStyle\)\) \{\s*this\.buildToolbarPageColorSetting\(\)/);
for (const [tab, color] of [['a', '#102030'], ['b', '#FF0000']]) {
  instance.browserChromeRuntimeState = chrome.applyPageChromeTheme(instance.browserChromeRuntimeState, tab, {
    themeColor: color, pageBackgroundColor: color, prefersDarkScheme: false, supportsDarkAppearance: true
  });
}
function refreshBars() {
  instance.syncBottomPanelStatusBarStyle();
  bars.webPalette = instance.webToolbarPalette;
}
for (const style of ['split', 'dock']) {
  bars.chromeStyle = style;
  instance.activeTabId = 'a';
  preferences = { themeMode: 'light', appearance: { toolbarChromeStyle: style, toolbarPageColorEnabled: true } };
  refreshBars();
  const before = updates;
  for (let i = 0; i < 300; i++) refreshBars();
  assert.equal(updates, before);
  assert.equal(bars.resolveBarBackground(), instance.webTopSafeAreaPageBackdropColor);
  assert.equal(bars.resolveChromeIconColor(), '#FFFFFF');
  assert.equal(lightContent, true);
  assert.equal(bars.resolveChromePressedColor(), palette.field);
  bars.searching = true;
  assert.equal(bars.resolveChromeIconColor(), 'theme-text');
  assert.notEqual(bars.resolveBarBackground(), palette.background);
  bars.searching = false;
  bars.homeScene = true;
  bars.wallpaperIconsActive = true;
  bars.wallpaperIconColor = 'wallpaper';
  assert.equal(bars.resolveChromeIconColor(), 'wallpaper');
  bars.homeScene = bars.wallpaperIconsActive = false;
  instance.activeTabId = 'b';
  refreshBars();
  assert.equal(bars.resolveBarBackground(), '#FF0000');
  assert.equal(bars.resolveChromeIconColor(), '#000000');
  assert.equal(lightContent, false);
  preferences.appearance.toolbarPageColorEnabled = false;
  refreshBars();
  assert.equal(instance.webTopSafeAreaPageBackdropColor, '#FF0000');
  assert.equal(bars.resolveBarBackground(), style + '-default');
  preferences.appearance.toolbarPageColorEnabled = true;
  preferences.themeMode = 'dark';
  refreshBars();
  assert.equal(bars.resolveBarBackground(), style + '-default');
}
console.log('Page colors follow tab and theme changes with no redundant toolbar state writes.');
