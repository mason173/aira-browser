#!/usr/bin/env node
'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const { test } = require('node:test');
const ts = require('./lib/deveco-typescript.cjs');
const root = path.resolve(__dirname, '../AiraBrowser/entry/src/main/ets');
const cache = new Map();
const timers = new Map();
let nextTimer = 0;
function evaluate(source, globals = {}) {
  const module = { exports: {} };
  vm.runInNewContext(ts.transpileModule(source, {
    compilerOptions: { target: ts.ScriptTarget.ES2021, module: ts.ModuleKind.CommonJS }
  }).outputText, {
    module, exports: module.exports, ...globals,
    setTimeout: () => 1, clearTimeout() {},
    require(specifier) {
      if (specifier === '@kit.PerformanceAnalysisKit') return { hilog: { warn() {} } };
      throw new Error(`Unexpected dependency: ${specifier}`);
    }
  });
  return module.exports;
}
function load(relative) {
  if (cache.has(relative)) return cache.get(relative);
  const source = fs.readFileSync(path.join(root, relative + '.ets'), 'utf8');
  const module = { exports: {} };
  vm.runInNewContext(ts.transpileModule(source, {
    compilerOptions: { target: ts.ScriptTarget.ES2021, module: ts.ModuleKind.CommonJS }
  }).outputText, {
    module, exports: module.exports,
    setTimeout(fn) { timers.set(++nextTimer, fn); return nextTimer; },
    clearTimeout(id) { timers.delete(id); },
    require(specifier) {
      if (specifier === '@kit.ArkUI') return {
        display: { getDefaultDisplaySync: () => ({ densityPixels: 2 }) },
        window: { AvoidAreaType: { TYPE_SYSTEM: 'system', TYPE_CUTOUT: 'cutout',
          TYPE_NAVIGATION_INDICATOR: 'navigation', TYPE_FLOAT_NAVIGATION: 'float', TYPE_KEYBOARD: 'keyboard' } }
      };
      if (specifier === '@kit.PerformanceAnalysisKit') return { hilog: { warn() {} } };
      assert.ok(specifier.startsWith('.'), `Unexpected dependency: ${specifier}`);
      return load(path.relative(root, path.resolve(root, path.dirname(relative), specifier)));
    }
  });
  cache.set(relative, module.exports);
  return module.exports;
}
const policy = load('core/browser/BrowserToolbarChromeStylePolicy');
const { BrowserWebViewportCoordinator } = load('core/browser/BrowserWebViewportCoordinator');
const { BrowserTabsOverviewStackOrder } = load('core/browser/tabsOverview/BrowserTabsOverviewStackOrder');
const { BrowserWindowAvoidAreaCoordinator } = load('core/browser/BrowserWindowAvoidAreaCoordinator');
const { BrowserWebTopImmersionSessionCoordinator } = load('core/browser/BrowserWebTopImmersionSessionCoordinator');
const source = fs.readFileSync(path.join(root, 'app/pages/BrowserShellPage.ets'), 'utf8');
const tokens = fs.readFileSync(path.join(root,
  'app/components/browser/BrowserShellPresentationTokens.ets'), 'utf8');
const gap = tokens.match(/export const WEB_TOP_CHROME_CONTENT_GAP_VP: number = (\d+);/);
assert.ok(gap, 'Missing top chrome content gap');
// Execute the real shell adapter and row geometry, rather than a fixture that
// silently assumes hiding the system status bar also hides the split address row.
function method(name) {
  const result = source.match(new RegExp(`^  private ${name}\\([\\s\\S]*?^  }`, 'm'));
  assert.ok(result, `Missing shell method ${name}`);
  return result[0];
}
const host = source.match(/^  private browserWebTopImmersionSessionHost:[\s\S]*?= (\{[\s\S]*?^  });/m);
assert.ok(host, 'Missing shell top-immersion host');
const reveal = source.match(/^    applyOpenResolvedUrlState: ([\s\S]*?^    }),/m);
assert.ok(reveal, 'Missing direct web-surface reveal');
const immersion = source.match(/new BrowserWebTopImmersionSessionCoordinator\((\{[\s\S]*?^    \})\);/m);
assert.ok(immersion, 'Missing immersion session bindings');
const { Shell } = evaluate(`export class Shell {
${['resolveWebViewportPresentationState', 'refreshWebViewportPresentation',
  'resolveWebViewportSystemBottomInsetVp', 'resolveWebAppTopSafeAreaReservePx',
  'reconcileShellTabPresentation', 'handleShellPresentationRevisionChange',
  'scheduleWebSafeInsetSettleSync', 'shouldUseSplitToolbarChrome', 'usesDockToolbarChrome',
  'canCollapseSplitAddressBarForTopImmersion', 'isAlwaysTopImmersionEnabled',
  'shouldCollapseSplitToolbarBars', 'resolveBottomChromeBlockVp',
  'isSplitToolbarChromeActiveHere', 'noteSplitAddressBarScroll'].map(method).join('\n')}
  applyOpenResolvedUrlState = ${reveal[1]};
  createImmersionSession() {
    this.browserWebTopImmersionSessionHost = ${host[1]};
    return new BrowserWebTopImmersionSessionCoordinator(${immersion[1]});
  }
}`, { ...policy, ...load('core/browser/BrowserTopImmersionScrollCoordinator'),
  ...load('core/webapps/WebAppTopSafeAreaPolicy'), BrowserWebTopImmersionSessionCoordinator,
  BrowserWebViewportCoordinator, WEB_TOP_CHROME_CONTENT_GAP_VP: Number(gap[1]),
  AiraScrollOscProbe: { markViewport() {} }, hilog: { info() {} }, LOG_DOMAIN: 0, LOG_TAG: 'test',
  WEB_SAFE_INSET_SETTLE_SYNC_DELAY_MS: 180, WEB_SAFE_INSET_SYSTEM_BAR_REFRESH_SETTLE_DELAY_MS: 120,
  Curve: { EaseOut: 'easeOut' } });

// Dispatch the listener declared in the shell. No synthetic layout or window revision
// should be necessary to repair the frame after any of these assignments.
function watch(shell, key) {
  const match = source.match(new RegExp(`@Watch\\('([^']+)'\\)\\s+(?:private )?${key}:`));
  assert.ok(match, `Missing watcher for ${key}`);
  let value = shell[key];
  Object.defineProperty(shell, key, {
    get: () => value,
    set(next) {
      if (value === next) return;
      value = next;
      shell[match[1]](key);
    }
  });
}

function fixture(style = 'split', safeInset = 39, quickSearchHeight = 0, home = false, ShellType = Shell) {
  const shell = new ShellType();
  const updates = [];
  Object.assign(shell, {
    browserPageForeground: true, isBrowserShellVisible: true, showHomePage: home, showTabsSheet: false,
    webStatusBarVisible: true, toolbarChromeStyle: style, viewportTabId: '', activeTabId: 'new-tab',
    tabs: [{ id: 'new-tab' }], currentWindowId: 'phone', webScrollGlobalImmersionEnabled: true,
    webScrollAlwaysTopImmersionEnabled: false, webBottomAddressFocused: false, rootKeyboardInsetVp: 0,
    rootBottomAddressPanelDetent: 'low', rootBottomPanelPresentationSnapshot: { scrollPresentation: 'resting' },
    readerModeSessionSnapshot: { state: { visible: false } }, novelReaderSnapshot: { visible: false },
    browserFullscreenSessionPresentation: { fullScreenModeEnabled: false },
    homeTopSafeInsetVp: safeInset, homeBottomSafeInsetVp: 12,
    rootBottomPanelLayoutState: { webHostHeight: 760 },
    webScrollExperimentSettings: { webBottomSafeAreaEnabled: false },
    webViewportPresentation: BrowserWebViewportCoordinator.resolvePresentation({
      hostHeightPx: 760, visualTopInsetPx: 0, fullViewport: false,
      largeScreenShellActive: false, nativeVideoTakeoverActive: false
    }),
    quickSearchSwitchingPresentation: { occupiedHeightPx: quickSearchHeight },
    splitAddressBarImmersionScrollCoordinator: new policy.SplitAddressBarImmersionScrollCoordinator(),
    isWebAppSurfaceActive: () => false, isLargeScreenShellFamilyActive: () => false,
    isAssistantVideoTakeoverActive: () => false, shouldHideWebAppTopSafeArea: () => false,
    shouldHideRootBottomChromeForImmersion() {
      return this.browserFullscreenSessionPresentation.fullScreenModeEnabled ||
        this.isAssistantVideoTakeoverActive() || this.isWebAppSurfaceActive();
    },
    buildCurrentDocumentViewerChromeContext: () => ({ policy: { active: false, fullViewport: false } }),
    resolveStatusBarStripInsetPx: () => safeInset,
    isWebPageVisible() { return !this.showHomePage; },
    browserWebScrollInteractionCoordinator: {
      getLastScrollY: () => 0,
      handleViewportChanged(_tabId, _previous, next) {
        updates.push({ contentTop: next.contentTopPx, rowPainted: !next.addressBarCollapsed && style === 'split' });
      }
    },
    browserAddressBarTabSwipeCoordinator: { reconcile() {} },
    tabsOverviewSessionCoordinator: { stackOrder: new BrowserTabsOverviewStackOrder() },
    browserWebBottomSafeAreaCoordinator: { retainTabs() {}, reconcile() {} },
    browserWebToolbarClearanceCoordinator: { retainTabs() {} },
    browserShellRouteCoordinator: { reconcilePhoneNativeTabHandoff() {} },
    browserWebPageLifecycleApplicationCoordinator: { handleWebSurfaceVisibilityChanged() {} },
    refreshTabPreviewStates() {}, connectBrowserSearchInvocationSurfaceIfReady() {}, publishCustomHomepageTabCount() {},
    browserStatusBarStyleService: { applyVisibility: async () => true },
    getAbilityContext: () => ({}), scheduleWebSafeInsetSettleSync() {},
    getUIContext: () => ({ animateTo(_options, apply) { apply(); } })
  });
  const coordinator = shell.createImmersionSession();
  shell.browserWebTopImmersionSessionCoordinator = coordinator;
  shell.refreshWebViewportPresentation();
  for (const key of ['showHomePage', 'activeTabId', 'tabs']) watch(shell, key);
  return { shell, coordinator, updates };
}

function firstNavigationScroll(item, offset = 40) {
  // Navigation has reset the status-bar scroll baseline before the new document's
  // first nonzero scroll callback. The split address-row tracker has not seen this tab.
  item.coordinator.resetScrollBaseline('new-tab', 0);
  item.coordinator.handleScroll('new-tab', offset);
  item.shell.noteSplitAddressBarScroll('new-tab', offset, true);
}

// Transition tests add production event adapters to this shell without running this suite twice.
module.exports = { source, method, load, evaluate, policy, Shell, fixture, watch };
if (require.main !== module) return;

for (const safeInset of [0, 16, 39, 60]) {
  for (const quickSearchHeight of [0, 48]) {
    for (const firstOffset of [24, 40, 72]) {
      const item = fixture('split', safeInset, quickSearchHeight);
      firstNavigationScroll(item, firstOffset);
      const beforeOverview = item.shell.webViewportPresentation.contentTopPx;
      const addressRowPainted = !item.shell.webViewportPresentation.addressBarCollapsed;
      // This is why the user can recover by opening tabs and returning: that entry
      // requests visible chrome, even though an address row was already painted.
      item.shell.showTabsSheet = true;
      item.coordinator.requestVisible('tabs-overview-entry');
      item.shell.showTabsSheet = false;
      item.coordinator.syncPolicy('tabs-overview-return');
      const afterOverview = item.shell.webViewportPresentation.contentTopPx;
      assert.equal(addressRowPainted, true);
      assert.equal(beforeOverview, afterOverview,
        `Opening tabs must not repair a covered web top: before=${beforeOverview}vp, after=${afterOverview}vp`);
      for (const update of item.updates) {
        if (update.rowPainted) assert.ok(update.contentTop >=
          policy.resolveSplitToolbarTopRowHeightVp(safeInset) + quickSearchHeight,
          `Painted split search row must not cover content (content top=${update.contentTop}vp)`);
      }
    }
  }
}

// Once a subsequent tracked scroll actually removes the address row, release
// its space. Reversing that scroll must restore the row and its reserve together.
const collapsed = fixture();
firstNavigationScroll(collapsed);
collapsed.coordinator.handleScroll('new-tab', 80);
collapsed.shell.noteSplitAddressBarScroll('new-tab', 80, true);
assert.equal(collapsed.shell.webViewportPresentation.addressBarCollapsed, true);
assert.equal(collapsed.shell.webViewportPresentation.contentTopPx, 0);
collapsed.coordinator.handleScroll('new-tab', 0);
collapsed.shell.noteSplitAddressBarScroll('new-tab', 0, true);
assert.equal(collapsed.shell.webViewportPresentation.addressBarCollapsed, false);
assert.equal(collapsed.shell.webViewportPresentation.contentTopPx, policy.resolveSplitToolbarTopRowHeightVp(39));
for (const update of collapsed.updates) {
  if (update.rowPainted) assert.ok(update.contentTop >= policy.resolveSplitToolbarTopRowHeightVp(39));
}

// The dock has no top search row; the existing floating immersion keeps its
// zero-inset contract. A stacked quick-search row still owns its own space.
for (const style of ['floating', 'dock']) {
  const item = fixture(style);
  firstNavigationScroll(item);
  assert.equal(item.shell.webViewportPresentation.contentTopPx, 0, `${style} must still immerse`);
}
const dockQuickSearch = fixture('dock', 39, 48);
firstNavigationScroll(dockQuickSearch);
assert.equal(dockQuickSearch.shell.webViewportPresentation.contentTopPx, 48);

test('direct web reveal clears the split address bar before any window or scroll callback', () => {
  for (const safeInset of [39, 0, 60]) {
    for (const quickSearch of [0, 48]) {
      const { shell } = fixture('split', safeInset, quickSearch, true);
      shell.applyOpenResolvedUrlState({ revealWebSurface: true });
      const top = policy.resolveSplitToolbarTopRowHeightVp(safeInset) + quickSearch;
      const bottom = policy.resolveSplitToolbarBottomReserveVp(12);
      assert.equal(shell.webViewportPresentation.contentTopPx, top,
        'The first web frame must clear the painted address row');
      assert.equal(shell.webViewportPresentation.contentHeightPx, 760 - top - bottom);
    }
  }
});

test('restored tab snapshots retain the right frame when Home is already gone', () => {
  for (const style of ['split', 'floating', 'dock']) {
    const { shell } = fixture(style, 39, 0, true);
    shell.showHomePage = false;
    shell.tabs = [{ id: 'restored' }];
    shell.activeTabId = 'restored';
    const expected = style === 'split' ? policy.resolveSplitToolbarTopRowHeightVp(39) : 39 + Number(gap[1]);
    assert.equal(shell.webViewportPresentation.contentTopPx, expected);
  }
});

test('scroll reads shell family and surface without copying the large-screen tab strip', () => {
  const browser = path.join(root, 'core/browser');
  const ownerCode = fs.readFileSync(path.join(browser, 'BrowserShellPresentationCoordinator.ets'), 'utf8');
  const binding = fs.readFileSync(path.join(browser, 'BrowserWindowSessionApplication.ets'), 'utf8');
  // Run the real owner, session binding and shell lookup. Only the tab projections are synthetic.
  const { Session, Page } = evaluate([
    ownerCode.slice(ownerCode.indexOf('export class BrowserShellPresentationCoordinator')),
    binding.match(/^class BrowserWindowSessionShellPresentationOperationsImplementation[\s\S]*?^}/m)[0],
    'export class Session {',
    '  shellPresentationCoordinator = new BrowserShellPresentationCoordinator();',
    binding.match(/^  private readonly shellPresentationOperations:[\s\S]*?^    \);/m)[0],
    binding.match(/^  resolveShellPresentationSurface\([\s\S]*?^  }/m)[0],
    '}',
    'export class Page {', method('isLargeScreenShellFamilyActive'), '}'
  ].join('\n'), { BrowserLargeScreenPresentationViewModel: class {} });
  const session = new Session();
  const owner = session.shellPresentationCoordinator;
  const operations = session.shellPresentationOperations;
  const page = new Page();
  page.browserShellPresentationOperations = operations;
  const large = () => page.isLargeScreenShellFamilyActive();
  assert.equal(large(), false);
  assert.equal(operations.surface(), undefined);
  owner.connect({
    revision: 1, phone: { kind: 'phone', ready: true, generation: 1 },
    webApp: { kind: 'web_app', ready: true, generation: 1 },
    largeScreen: { kind: 'large_screen', ready: true, generation: 1 }
  });
  owner.reconcile({ shellFamily: 'large_screen', revision: 1 });
  let copies = 0;
  const tabs = Array.from({ length: 50 }, (_, id) => ({
    id, get title() { copies++; return 'Tab ' + id; }, contextMenu: {}, titleSlot: {}
  }));
  owner.current.largeScreenPresentation = {
    topChrome: { actions: [] }, activeTabChrome: {}, sidePanel: {},
    tabStrip: { allTabs: tabs, visibleTabs: tabs.slice(0, 5), hiddenTabIds: [] }
  };
  for (let i = 0; i < 60; i++) {
    assert.equal(large(), true);
    assert.equal(operations.surface(), 'large_screen');
    assert.equal(session.resolveShellPresentationSurface(), 'large_screen');
  }
  assert.equal(copies, 0);
  const snapshot = operations.snapshot();
  assert.equal(copies, 55);
  snapshot.largeScreenPresentation.tabStrip.allTabs.pop();
  assert.equal(operations.snapshot().largeScreenPresentation.tabStrip.allTabs.length, 50);
  owner.reconcileWebAppPresentation(true);
  assert.equal(large(), true);
  assert.equal(operations.surface(), 'web_app');
  session.released = true;
  assert.equal(large(), false);
  assert.equal(operations.surface(), undefined);
  assert.equal(operations.snapshot(), undefined);
  assert.equal(session.resolveShellPresentationSurface(), undefined);
});

test('a successful status bar refresh lets the pending safe-area measurement finish once', async () => {
  const { shell, coordinator } = fixture();
  const calls = [];
  delete shell.scheduleWebSafeInsetSettleSync;
  Object.assign(shell, {
    browserWebTopImmersionSessionCoordinator: coordinator,
    browserWindowAvoidAreaCoordinator: new BrowserWindowAvoidAreaCoordinator(),
    browserFullscreenSessionPresentation: { fullScreenModeEnabled: false },
    browserStatusBarStyleService: { async applyVisibility() { calls.push('refresh'); return true; } },
    isWebPageVisible: () => true,
    syncWindowSafeInsetsForShell() { calls.push('measure'); }
  });
  shell.scheduleWebSafeInsetSettleSync('web-surface-enter');
  for (let i = 0; i < 2; i++) {
    assert.equal(timers.size, 1);
    const [id, run] = timers.entries().next().value;
    timers.delete(id);
    run();
    await new Promise(setImmediate);
  }
  assert.deepEqual(calls, ['refresh', 'measure']);
  assert.equal(timers.size, 0, 'settling must not restart itself');
});
console.log('Split toolbar immersion frame: first navigation scroll clears the painted search row without a tabs round trip.');
