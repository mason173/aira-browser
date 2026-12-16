#!/usr/bin/env node
'use strict';

const assert = require('node:assert/strict');
const { test } = require('node:test');
const { source, method, load, evaluate, policy, Shell, fixture, watch } =
  require('./check-aira-split-toolbar-immersion-frame.cjs');
const { BrowserWindowAvoidAreaCoordinator, BROWSER_WINDOW_SAFE_INSETS_REVISION_STORAGE_KEY } =
  load('core/browser/BrowserWindowAvoidAreaCoordinator');

function callback(name, type) {
  const match = source.match(new RegExp(
    `^( +)${name}: (\\(\\w+: ${type}\\): void => \\{[\\s\\S]*?^\\1\\})(?:,|$)`, 'm'));
  assert.ok(match, `Missing ${name} for ${type}`);
  return match[2];
}

const appearance = { toolbarChromeStyle: 'split', bottomToolbarScrollBehavior: 'fixed' };
const queries = [];
const { EventShell } = evaluate(`export class EventShell extends Shell {
  ${['consumeSplitAddressBarScrollNote', 'setWebBottomAddressFocused',
    'syncRootAddressKeyboardOverlayInset', 'applyBrowserFullscreenSessionEffect',
    'applyReaderModeSessionSnapshot', 'applyWebAppSessionSnapshot', 'handleVideoViewportChange',
    'cancelWindowInsetRequests', 'handleWindowSafeInsetsChange', 'readWindowSafeInsets', 'applyWindowSafeInsets',
    'resolveEffectiveTopChromeInsetVp', 'resolveEffectiveBottomChromeInsetVp',
    'applyRootAddressKeyboardOverlayInset', 'syncWindowSafeInsetsForShell',
    'resolveStatusBarStripInsetPx'].map(method).join('\n')}
  applyAppearanceState = ${callback('applyAppearanceState', 'BrowserShellLifecycleAppearanceState')};
  publishBottom = ${callback('publishPresentationSnapshot', 'BrowserRootBottomPanelPresentationSnapshot')};
  publishFullscreen = ${callback('publishPresentation', 'BrowserFullscreenSessionPresentation')};
  publishQuickSearch = ${callback('publishPresentation', 'BrowserQuickSearchSwitchingPresentation')};
}`, {
  Shell, ...policy, ...load('core/browser/BrowserCockpitAdaptationPolicy'),
  window: { getLastWindow: () => new Promise((resolve, reject) => queries.push({ resolve, reject })) },
  hilog: { info() {} }, LOG_DOMAIN: 0, LOG_TAG: 'test',
  sharedPreferencesRepository: { getPreferences: () => ({ appearance }) }
});

const splitTop = policy.resolveSplitToolbarTopRowHeightVp(39);
const splitBottom = policy.resolveSplitToolbarBottomReserveVp(12);
const dockBottom = policy.resolveDockToolbarBottomReserveVp(12);

function webShell({ document = false, hidden = false, quickSearch = 0, top = 39 } = {}) {
  const { shell } = fixture('split', top, quickSearch, true, EventShell);
  Object.assign(shell, {
    rootBottomPanelPresentationSnapshot: { scrollPresentation: hidden ? 'hidden' : 'resting' },
    buildCurrentDocumentViewerChromeContext() {
      const active = this.tabs.some(tab => tab.id === this.activeTabId && tab.document === true);
      return { policy: { active, fullViewport: active } };
    },
    browserWindowAvoidAreaCoordinator: new BrowserWindowAvoidAreaCoordinator(), windowInsetRequestGeneration: 0,
    browserShellPresentationRevision: 0, arkWebMediaTakeoverRevision: 0, windowSafeInsetsRevision: 0,
    resolveGuideDeviceFormFactor: () => 'phone', resolveRootBottomPanelAddressFocused: () => false,
    browserQuickSearchSwitchingCoordinator: { refreshEligibility() {} },
    syncWebBottomSafeAreaEnabled() {}, syncWebToolbarClearance() {},
    syncSearchInvocationPresentationHost() {}, noteBottomToolbarGuideBrowsingSurface() {}
  });
  for (const key of ['browserShellPresentationRevision', 'arkWebMediaTakeoverRevision',
    'windowSafeInsetsRevision']) watch(shell, key);
  bindWindow(shell, top);
  shell.browserWebBottomSafeAreaCoordinator.requestCheck = () => {};
  Object.assign(shell.browserWebScrollInteractionCoordinator, {
    applyBottomToolbarScrollBehavior() {}, takeSplitAddressBarScrollNote: () => true
  });
  shell.tabs = [{ id: 'new-tab', document }, { id: 'web' }];
  shell.applyOpenResolvedUrlState({ revealWebSurface: true });
  return shell;
}

// A simulated window only provides physical rectangles and the storage notifications.
// The production coordinator owns the unit conversion and the order of writes.
function bindWindow(shell, top) {
  const storage = new class extends Map {
    set(key, value) {
      super.set(key, value);
      if (key === BROWSER_WINDOW_SAFE_INSETS_REVISION_STORAGE_KEY) shell.windowSafeInsetsRevision = value;
      return this;
    }
    setOrCreate(key, value) { this.set(key, value); }
  }();
  shell.getSharedStageStorage = () => storage;
  const geometry = { system: top, cutout: Math.min(30, top), navigation: 12 };
  const mainWindow = {
    on(event, publish) {
      assert.equal(event, 'avoidAreaChange');
      shell.changeInset = (type, vp) => {
        geometry[type] = vp;
        publish({ type, area: this.getWindowAvoidArea(type) });
      };
    },
    getWindowAvoidArea(type) {
      const height = (geometry[type] ?? 0) * 2;
      return { visible: height > 0, leftRect: { width: 0 }, rightRect: { width: 0 },
        topRect: { height: ['system', 'cutout'].includes(type) ? height : 0 },
        bottomRect: { height: type === 'navigation' ? height : 0 } };
    }
  };
  shell.browserWindowAvoidAreaCoordinator.syncStorage(mainWindow, storage);
  shell.browserWindowAvoidAreaCoordinator.bind(mainWindow, storage);
  delete shell.resolveStatusBarStripInsetPx;
}

function frame(shell, top, bottom) {
  const state = shell.webViewportPresentation;
  assert.deepEqual([state.contentTopPx, state.reservedBottomInsetPx], [top, bottom]);
  assert.equal(state.topSafeOverlayHeightPx, top);
  assert.equal(state.hostHeightPx, 760 - bottom);
  assert.equal(state.contentHeightPx, 760 - top - bottom);
}

function scroll(shell, y, tracked = true) {
  shell.browserWebScrollInteractionCoordinator.getLastScrollY = () => y;
  shell.browserWebScrollInteractionCoordinator.wasSplitAddressBarScrollTracked = () => tracked;
  if (tracked) shell.browserWebTopImmersionSessionCoordinator.handleScroll(shell.activeTabId, y);
  else shell.browserWebTopImmersionSessionCoordinator.resetScrollBaseline(shell.activeTabId, y);
  shell.consumeSplitAddressBarScrollNote(shell.activeTabId);
}

function immerse(shell) {
  shell.browserWebTopImmersionSessionCoordinator.resetScrollBaseline(shell.activeTabId, 0);
  scroll(shell, 40);
  assert.equal(shell.webStatusBarVisible, false);
  frame(shell, splitTop, splitBottom);
}

test('switching toolbar styles while immersed removes only the rows no longer painted', () => {
  const shell = webShell();
  immerse(shell);
  for (const [style, top, bottom] of [
    ['floating', 0, 0], ['dock', 0, dockBottom], ['split', splitTop, splitBottom]
  ]) {
    appearance.toolbarChromeStyle = style;
    shell.applyAppearanceState({ globalImmersionEnabled: true, alwaysTopImmersionEnabled: false });
    frame(shell, top, bottom);
  }
});

test('manual fullscreen clears split rows even if the status bar is already hidden', () => {
  const shell = webShell();
  immerse(shell);
  shell.publishFullscreen({ fullScreenModeEnabled: true });
  shell.applyBrowserFullscreenSessionEffect({ type: 'fullscreen_chrome_entered' });
  frame(shell, 0, 0);
  shell.publishFullscreen({ fullScreenModeEnabled: false });
  shell.applyBrowserFullscreenSessionEffect({ type: 'fullscreen_chrome_exited', source: 'fullscreen-mode-exit' });
  frame(shell, splitTop, splitBottom);
});

test('switching from a full-viewport document to an ordinary tab needs no window resize', () => {
  const shell = webShell({ document: true });
  frame(shell, 0, 0);
  shell.activeTabId = 'web';
  frame(shell, splitTop, splitBottom);
  shell.activeTabId = 'new-tab';
  frame(shell, 0, 0);
});

test('the tab snapshot alone can replace a document in the current tab with a web page', () => {
  const shell = webShell({ document: true });
  frame(shell, 0, 0);
  shell.tabs = [{ id: shell.activeTabId, document: false }];
  frame(shell, splitTop, splitBottom);
});

test('leaving reader mode restores the split frame after an appearance refresh', () => {
  const shell = webShell();
  const reader = visible => shell.applyReaderModeSessionSnapshot({ state: { visible }, speech: {} }, 'none');
  reader(true);
  appearance.toolbarChromeStyle = 'split';
  shell.applyAppearanceState({ globalImmersionEnabled: true, alwaysTopImmersionEnabled: false });
  assert.equal(shell.webViewportPresentation.reservedBottomInsetPx, 0);
  reader(false);
  frame(shell, splitTop, splitBottom);
});

test('a direct bottom-panel restore brings both rows and stacked quick search back together', () => {
  const shell = webShell({ hidden: true, quickSearch: 48 });
  assert.equal(shell.webViewportPresentation.barsCollapsed, true);
  assert.equal(shell.webViewportPresentation.reservedBottomInsetPx, 0);
  shell.publishBottom({ scrollPresentation: 'resting' });
  assert.equal(shell.webViewportPresentation.barsCollapsed, false);
  frame(shell, splitTop + 48, splitBottom);
});

test('a collapsed address row does not carry over to a new tab at the top', () => {
  const shell = webShell();
  immerse(shell);
  scroll(shell, 80);
  assert.equal(shell.webViewportPresentation.addressBarCollapsed, true);
  shell.tabs = shell.tabs.map(tab => ({ ...tab, title: 'Updated' }));
  assert.equal(shell.webViewportPresentation.addressBarCollapsed, true, 'tab metadata alone must not reset scroll');
  shell.activeTabId = 'web';
  frame(shell, splitTop, splitBottom);
  scroll(shell, 0, false);
  assert.equal(shell.webViewportPresentation.addressBarCollapsed, false);
  frame(shell, splitTop, splitBottom);
});

test('an installed Web App on a large screen keeps the system inset and no browser rows', () => {
  const shell = webShell({ quickSearch: 48 });
  shell.isLargeScreenShellFamilyActive = () => true;
  shell.isWebAppSurfaceActive = () => true;
  shell.applyWebAppSessionSnapshot({ windowId: shell.currentWindowId }, 'web-app');
  frame(shell, 39, 0);
  assert.equal(shell.webViewportPresentation.fillParentHeight, false);
  shell.shouldHideWebAppTopSafeArea = () => true;
  shell.applyWebAppSessionSnapshot({ windowId: shell.currentWindowId }, 'web-app-fullscreen');
  frame(shell, 0, 0);
  assert.equal(shell.webViewportPresentation.fillParentHeight, false);
});

for (const [surface, active, revision] of [
  ['native video', 'isAssistantVideoTakeoverActive', 'arkWebMediaTakeoverRevision'],
  ['large screen', 'isLargeScreenShellFamilyActive', 'browserShellPresentationRevision']
]) {
  test(`${surface} fills its parent and releases the frame on return to split browsing`, () => {
    const shell = webShell({ quickSearch: 48 });
    frame(shell, splitTop + 48, splitBottom);
    shell[active] = () => true;
    shell[revision]++;
    frame(shell, 0, 0);
    assert.equal(shell.webViewportPresentation.fillParentHeight, true);
    shell[active] = () => false;
    shell[revision]++;
    frame(shell, splitTop + 48, splitBottom);
    assert.equal(shell.webViewportPresentation.fillParentHeight, false);
  });
}

test('avoid-area events update both edges without a window resize or an extra tab event', () => {
  const shell = webShell();
  shell.changeInset('system', 52);
  frame(shell, policy.resolveSplitToolbarTopRowHeightVp(52), splitBottom);
  shell.changeInset('navigation', 24);
  frame(shell, policy.resolveSplitToolbarTopRowHeightVp(52), policy.resolveSplitToolbarBottomReserveVp(24));
  // The combined top stays 52, but floating chrome reads the cutout independently.
  appearance.toolbarChromeStyle = 'floating';
  shell.applyAppearanceState({ globalImmersionEnabled: true, alwaysTopImmersionEnabled: false });
  const top = shell.webViewportPresentation.contentTopPx;
  shell.changeInset('cutout', 39);
  frame(shell, top + 9, 0);
  const revision = shell.windowSafeInsetsRevision;
  shell.changeInset('cutout', 39);
  assert.equal(shell.windowSafeInsetsRevision, revision);
});

test('a late top inset clears the painted address row even after first scroll immersion', () => {
  const shell = webShell({ top: 0 });
  frame(shell, policy.resolveSplitToolbarTopRowHeightVp(0), splitBottom);
  shell.browserWebTopImmersionSessionCoordinator.resetScrollBaseline(shell.activeTabId, 0);
  scroll(shell, 40);
  assert.equal(shell.webStatusBarVisible, false);
  shell.changeInset('cutout', 39);
  frame(shell, splitTop, splitBottom);
});

test('keyboard and focus keep both rows visible until the last input constraint is gone', () => {
  for (const keyboardFirst of [true, false]) {
    const shell = webShell({ hidden: true });
    const focus = open => shell.setWebBottomAddressFocused(open);
    const keyboard = open => shell.applyRootAddressKeyboardOverlayInset(open ? 250 : 0);
    const [first, second] = keyboardFirst ? [keyboard, focus] : [focus, keyboard];
    frame(shell, 46, 0);
    first(true);
    frame(shell, splitTop, splitBottom);
    second(true);
    first(false);
    frame(shell, splitTop, splitBottom);
    second(false);
    frame(shell, 46, 0);
  }
});

test('quick search occupies one row when added or removed while the system bar stays hidden', () => {
  const shell = webShell();
  immerse(shell);
  shell.publishQuickSearch({ occupiedHeightPx: 48 });
  frame(shell, splitTop + 48, splitBottom);
  const before = shell.webViewportPresentation;
  shell.publishQuickSearch({ occupiedHeightPx: 48 });
  assert.equal(shell.webViewportPresentation, before);
  scroll(shell, 80);
  frame(shell, 48, splitBottom);
  shell.publishQuickSearch({ occupiedHeightPx: 0 });
  frame(shell, 0, splitBottom);
});

test('an earlier window query cannot restore old edges after a newer query or page exit', async () => {
  const shell = webShell();
  const writes = [];
  shell.browserWindowAvoidAreaCoordinator.syncStorage = result => {
    writes.push(result);
    return { topInsetVp: result, bottomInsetVp: 12, leftInsetVp: 0, rightInsetVp: 0 };
  };
  shell.syncWindowSafeInsetsForShell();
  shell.syncWindowSafeInsetsForShell();
  const [first, second] = queries.splice(0);
  second.resolve(54);
  await new Promise(setImmediate);
  first.resolve(12);
  await new Promise(setImmediate);
  assert.deepEqual(writes, [54]);
  frame(shell, policy.resolveSplitToolbarTopRowHeightVp(54), splitBottom);
  shell.syncWindowSafeInsetsForShell();
  shell.cancelWindowInsetRequests();
  queries.shift().reject(new Error('cancelled'));
  await new Promise(setImmediate);
  frame(shell, policy.resolveSplitToolbarTopRowHeightVp(54), splitBottom);
  shell.syncWindowSafeInsetsForShell();
  shell.browserPageForeground = false;
  queries.shift().resolve(0);
  await new Promise(setImmediate);
  assert.deepEqual(writes, [54]);
});
