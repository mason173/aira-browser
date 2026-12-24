// Run the real popup policy, ArkWeb handoff owner and tab transitions with deferred opener previews.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { test } = require('node:test');
const vm = require('node:vm');
const ts = require('./lib/deveco-typescript.cjs');

const root = path.resolve(__dirname, '../AiraBrowser/entry/src/main/ets');
const modules = new Map();

function load(relative) {
  const filename = path.resolve(root, relative + '.ets');
  if (modules.has(filename)) return modules.get(filename);
  const exports = {};
  modules.set(filename, exports);
  const code = ts.transpileModule(fs.readFileSync(filename, 'utf8'), {
    compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 }, fileName: filename
  }).outputText;
  vm.runInNewContext(code, {
    exports, $r: key => key, setTimeout, clearTimeout,
    // Reproduce distinct opens within one millisecond, including on a slow test machine.
    Date: { now: () => 10000 },
    require(id) {
      if (id === '@ohos.url') return { default: { URL: { parseURL: url => new URL(url) } } };
      if (id === '@kit.ArkWeb' || id.endsWith('/BrowserDeviceFormFactorInputService')) return {};
      if (id.endsWith('/AppResourceText')) return { resolveAppResourceText: key => key };
      return load(path.resolve(path.dirname(filename), id));
    }
  }, { filename });
  return exports;
}

const { TabManager } = load('core/tabs/TabManager');
const { WebRuntimeBridge } = load('core/web/WebRuntimeBridge');
const { BrowserWindowOpenCoordinator } = load('core/browser/BrowserWindowOpenCoordinator');
const { BrowserWindowOpenApplicationCoordinator } = load('core/browser/BrowserWindowOpenApplicationCoordinator');
const { BrowserWebTabsController } = load('core/browser/BrowserWebTabsController');

function browser() {
  const manager = new TabManager();
  const state = manager.createTab([], 0, 'https://opener.example/', 'Opener');
  const opener = state.activeTabId;
  const controllers = new Map();
  const previews = [];
  const retained = [];
  const host = {
    getWebRuntimeBridge: () => new WebRuntimeBridge({}),
    findTabById: id => manager.getTab(state.tabs, id),
    buildCreateOptions: () => ({}),
    hasRecentAction: () => false,
    shouldBlockAdPopup: () => false,
    setHelperMessage() {}, recordRuntimeEvent() {},
    getTabs: () => state.tabs, setTabs(tabs) { state.tabs = tabs; },
    getTabSequence: () => state.tabSequence, setTabSequence(sequence) { state.tabSequence = sequence; },
    getActiveTabId: () => state.activeTabId, setActiveTabId(id) { state.activeTabId = id; },
    getHomeUrl: () => 'aira://home',
    resolveManagedTabController(tab) {
      if (!controllers.has(tab.id)) controllers.set(tab.id, { id: tab.id });
      return controllers.get(tab.id);
    },
    captureOpenerPreviewBeforeManagedTabOpen: () => new Promise(resolve => previews.push(resolve)),
    retainWindowOpenOpener: id => retained.push(id),
    syncTabPreviewCacheWithTabs() {}, requestCloseTabsOverview() {}, syncActiveTabToView() {},
    recordRecentCreate() {}, persistTabs() {}, syncPrivateModeLockForCurrentBoundary() {}
  };
  const owner = new BrowserWindowOpenApplicationCoordinator(manager, host, new BrowserWindowOpenCoordinator(), {
    resolveWindowOpenInputSync: () => ({ platformDeviceType: 'phone' })
  });
  const webTabs = new BrowserWebTabsController({
    handleActiveTabChanged() {}, resolveWebController: id => controllers.get(id),
    isNormalRuntimeAttached: () => true, isHostedWebNodeAttached: () => false,
    isArkWebControllerAttached: () => false, resolveWebId: () => 0
  }, { recordRuntimeEvent() {}, resolveWebTabSnapshot: host.findTabById }, owner);
  host.syncTabPreviewCacheWithTabs = () =>
    webTabs.syncTabs(state.tabs, state.activeTabId, { materializationPolicy: 'existing_only' });
  function open(targetUrl, isUserTrigger = true) {
    const claimed = [];
    const event = {
      targetUrl, isUserTrigger, isAlert: false,
      handler: { setWebController: controller => claimed.push(controller?.id ?? null) }
    };
    const done = owner.handle(opener, event);
    return { claimed, done, event };
  }
  return { state, opener, open, owner, previews, retained, manager, host, webTabs };
}

test('empty targets use the same native child as about:blank while unsolicited windows stay blocked', async () => {
  for (const target of ['', '   ', 'about:blank']) {
    const { state, opener, open, owner, previews, retained } = browser();
    const pending = open(target);
    const [child] = pending.claimed;
    assert.ok(child, 'a user-triggered blank child must claim a controller synchronously');
    assert.equal(state.activeTabId, opener);
    assert.deepEqual(retained, []);
    previews[0]();
    await pending.done;
    assert.deepEqual(pending.claimed, [child]);
    assert.equal(state.activeTabId, child);
    assert.equal(state.tabs[1].openerTabId, opener);
    assert.equal(state.tabs[1].url, 'about:blank');
    assert.equal(state.tabs[1].isHome, false);
    assert.equal(owner.wasStoredEventClaimed(child), true);
    assert.equal(owner.takeStoredEventForPageController(child), pending.event);
    const blocked = open(target, false);
    await blocked.done;
    assert.deepEqual(blocked.claimed, [null]);
    assert.equal(state.tabs.length, 2);
  }
});

test('same-tick window.open calls bind distinct controllers and keep both children in either preview order', async () => {
  for (const order of [[0, 1], [1, 0]]) {
    const { state, opener, open, owner, previews, retained, host } = browser();
    const urls = ['https://opener.example/report.pdf', 'blob:https://opener.example/123'];
    const pending = urls.map(url => open(url));
    const children = pending.map(item => item.claimed[0]);
    assert.ok(children.every(Boolean));
    assert.notEqual(children[0], children[1]);
    assert.equal(state.activeTabId, opener);
    assert.deepEqual(retained, []);
    for (const index of order) {
      previews[index]();
      await pending[index].done;
    }
    assert.equal(state.tabSequence, 3);
    assert.equal(state.tabs.length, 3);
    assert.equal(state.activeTabId, children[1]);
    for (const [index, child] of children.entries()) {
      assert.equal(host.findTabById(child).url, urls[index]);
      assert.equal(host.findTabById(child).openerTabId, opener);
      assert.equal(owner.takeStoredEventForPageController(child), pending[index].event);
      assert.deepEqual(pending[index].claimed, [child]);
    }
  }
});

test('closing a pending child drops its stored event without rejecting an already claimed controller', async () => {
  const { state, opener, open, owner, previews, retained, manager } = browser();
  const pending = open('https://child.example/');
  const [child] = pending.claimed;
  state.tabs = manager.closeTab(state.tabs, opener, child).tabs;
  previews[0]();
  await pending.done;
  assert.equal(state.activeTabId, opener);
  assert.equal(state.tabs.length, 1);
  assert.equal(owner.hasStoredEventForPageController(child), false);
  assert.deepEqual(retained, []);
  assert.deepEqual(pending.claimed, [child]);
});

test('an opener closed during a preview stays closed and late events for it are rejected', async () => {
  const { state, opener, open, previews, retained, manager, host } = browser();
  const pending = open('https://child.example/');
  Object.assign(state, manager.createTab(state.tabs, state.tabSequence, 'https://user.example/'));
  const selected = state.activeTabId;
  state.tabs = manager.closeTab(state.tabs, selected, opener).tabs;
  previews[0]();
  await pending.done;
  assert.equal(host.findTabById(opener), undefined);
  assert.equal(state.activeTabId, selected);
  assert.equal(state.tabSequence, 3);
  assert.deepEqual(retained, []);
  const stale = open('https://late.example/');
  assert.deepEqual(stale.claimed, [null]);
  await stale.done;
  assert.equal(previews.length, 1);
});

test('preview failure still presents the claimed child once', async () => {
  const { state, opener, open, host, retained } = browser();
  host.captureOpenerPreviewBeforeManagedTabOpen = async () => { throw new Error('preview unavailable'); };
  const pending = open('http://child.example/');
  const [child] = pending.claimed;
  assert.ok(child);
  assert.equal(state.activeTabId, opener);
  await pending.done;
  assert.equal(state.activeTabId, child);
  assert.deepEqual(pending.claimed, [child]);
  assert.deepEqual(retained, [opener]);
});

test('pending previews preserve live tab edits and a user-selected tab', async () => {
  const { state, opener, open, host, previews, manager } = browser();
  const pending = open('https://child.example/');
  const [child] = pending.claimed;
  Object.assign(state, manager.createTab(state.tabs, state.tabSequence, 'https://selected.example/'));
  const selected = state.activeTabId;
  state.tabs = state.tabs.map(tab => tab.id === opener ? { ...tab, title: 'Updated', pinned: true } : tab);
  previews[0]();
  await pending.done;
  assert.equal(state.activeTabId, selected);
  assert.equal(host.findTabById(opener).title, 'Updated');
  assert.equal(host.findTabById(opener).pinned, true);
  assert.equal(host.findTabById(child).openerTabId, opener);
  assert.equal(state.tabSequence, 3);
});

test('closing a never-displayed child frees its event without interfering with the visible handoff', async () => {
  const { state, open, owner, previews, manager, host, webTabs } = browser();
  const first = open('https://child.example/1');
  const second = open('https://child.example/2');
  const [background] = first.claimed;
  const [visible] = second.claimed;
  previews.forEach(finish => finish());
  await Promise.all([first.done, second.done]);
  assert.equal(owner.wasStoredEventClaimed(background), true);
  state.tabs = manager.closeTab(state.tabs, visible, background).tabs;
  host.syncTabPreviewCacheWithTabs();
  assert.equal(owner.hasStoredEventForPageController(background), false);
  assert.deepEqual(first.claimed, [background]);
  webTabs.onBeforeWebBuild(visible);
  assert.equal(owner.hasStoredEventForPageController(visible), false);
  assert.equal(webTabs.onControllerAttached(visible).shouldTreatAsWindowOpenHandoff, true);
  assert.deepEqual(second.claimed, [visible]);
});
