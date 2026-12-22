#!/usr/bin/env node
'use strict';

// Replay the two production coordinators. Only platform geometry, time and
// completion of the native window calls are controlled by the fixture.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const { test } = require('node:test');
const ts = require('./lib/deveco-typescript.cjs');

const root = path.resolve(__dirname, '../AiraBrowser/entry/src/main/ets/core/browser');
const types = { TYPE_SYSTEM: 0, TYPE_CUTOUT: 1, TYPE_KEYBOARD: 2 };
const code = new Map();
const flush = () => new Promise(resolve => setImmediate(resolve));

function fixture() {
  let now = 10000, timerId = 0;
  const timers = new Map();
  function advance(ms) {
    now += ms;
    for (const [id, timer] of timers) {
      if (timer.time <= now) {
        timers.delete(id);
        timer.run();
      }
    }
  }
  function load(name) {
    if (name === '@kit.PerformanceAnalysisKit') return { hilog: { warn() {} } };
    if (name === '@kit.ArkUI') return {
      window: { AvoidAreaType: types }, display: { getDefaultDisplaySync: () => ({ densityPixels: 1 }) }
    };
    const filename = path.join(root, name + '.ets');
    if (!code.has(filename)) {
      code.set(filename, ts.transpileModule(fs.readFileSync(filename, 'utf8'), {
        compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 }
      }).outputText);
    }
    const exports = {};
    vm.runInNewContext(code.get(filename), {
      exports, require: load, Date: class extends Date { static now() { return now; } },
      setTimeout(run, delay) {
        timers.set(++timerId, { run, time: now + delay });
        return timerId;
      },
      clearTimeout(id) { timers.delete(id); }
    }, { filename });
    return exports;
  }
  return { load, advance };
}

function windowFixture() {
  const { load, advance } = fixture();
  const api = load('./BrowserWindowAvoidAreaCoordinator');
  const coordinator = new api.BrowserWindowAvoidAreaCoordinator();
  const storage = new Map();
  storage.setOrCreate = storage.set;
  const win = {
    system: 48, cutout: 24,
    getWindowAvoidArea(type) {
      const height = type === types.TYPE_SYSTEM ? this.system : type === types.TYPE_CUTOUT ? this.cutout : 0;
      return { topRect: { height }, bottomRect: { height: 0 }, leftRect: { width: 0 }, rightRect: { width: 0 } };
    },
    on(event, callback) {
      assert.equal(event, 'avoidAreaChange');
      this.change = type => callback({ type, area: this.getWindowAvoidArea(type) });
    }
  };
  coordinator.syncStorage(win, storage);
  return { api, coordinator, storage, win, advance };
}

test('safe-area change includes system and cutout geometry even if their maximum stays fixed', () => {
  const { coordinator, storage, win } = windowFixture();
  for (const [system, cutout, changed] of [[48, 25, true], [48, 48, true], [30, 48, true], [30, 48, false]]) {
    Object.assign(win, { system, cutout });
    assert.equal(coordinator.syncStorageWithResult(win, storage).changed, changed);
  }
});

test('only a changed native geometry event publishes a complete revision, once', () => {
  const { api, coordinator, storage, win } = windowFixture();
  const revision = api.BROWSER_WINDOW_SAFE_INSETS_REVISION_STORAGE_KEY;
  const snapshots = [];
  storage.set = storage.setOrCreate = function(key, value) {
    Map.prototype.set.call(this, key, value);
    if (key === revision) snapshots.push([value, this.get(api.BROWSER_WINDOW_SAFE_TOP_INSET_STORAGE_KEY),
      this.get(api.BROWSER_WINDOW_SAFE_SYSTEM_TOP_INSET_STORAGE_KEY),
      this.get(api.BROWSER_WINDOW_SAFE_CUTOUT_TOP_INSET_STORAGE_KEY)]);
  };
  coordinator.bind(win, storage);
  win.cutout = 31;
  win.change(types.TYPE_CUTOUT);
  win.change(types.TYPE_CUTOUT);
  win.system = 50;
  win.change(types.TYPE_SYSTEM);
  win.change(types.TYPE_KEYBOARD);
  win.system = 51;
  coordinator.syncStorageWithResult(win, storage);
  assert.deepEqual(snapshots, [[1, 48, 48, 31], [2, 50, 50, 31]]);
});

test('a previous fullscreen exit cannot overwrite or consume the next entry snapshot', async () => {
  for (const timing of ['timer', 'promise', 'cancel']) {
    const { coordinator, storage, win, advance } = windowFixture();
    const applied = [];
    let complete;
    const host = {
      resolveWindow: () => new Promise(resolve => { complete = resolve; }),
      resolveStorage: () => storage, applyRestoredInsets: insets => applied.push(insets.topInsetVp)
    };
    coordinator.captureFullscreenRestoreInsets(storage);
    coordinator.scheduleFullscreenInsetRestore(host);
    if (timing !== 'timer') advance(500);
    win.system = 32;
    coordinator.syncStorage(win, storage);
    if (timing === 'cancel') coordinator.cancelFullscreenInsetRestore();
    else coordinator.captureFullscreenRestoreInsets(storage);
    advance(500);
    complete?.(win);
    await flush();
    assert.deepEqual(applied, [], timing);
    assert.equal(coordinator.readStorage(storage).topInsetVp, 32, timing);
    if (timing === 'cancel') continue;
    win.system = 0;
    coordinator.scheduleFullscreenInsetRestore({ ...host, resolveWindow: async () => win });
    advance(500);
    await flush();
    assert.deepEqual(applied, [32]);
  }
});

test('fullscreen restoration preserves the two independent top measurements', async () => {
  const { coordinator, storage, win, advance } = windowFixture();
  win.system = 28;
  win.cutout = 40;
  coordinator.syncStorage(win, storage);
  coordinator.captureFullscreenRestoreInsets(storage);
  win.system = win.cutout = 0;
  coordinator.scheduleFullscreenInsetRestore({
    resolveWindow: async () => win, resolveStorage: () => storage, applyRestoredInsets() {}
  });
  advance(500);
  await flush();
  const restored = coordinator.readStoredWebTopGeometryInsets(storage);
  assert.equal(restored.systemTopInsetVp, 28);
  assert.equal(restored.cutoutTopInsetVp, 40);
});

function page() {
  const { load, advance } = fixture();
  const { BrowserWebTopImmersionSessionCoordinator } = load('./BrowserWebTopImmersionSessionCoordinator');
  const facts = { activeTabId: 'A', browserShellVisible: true, webPageVisible: true, homePageVisible: false,
    tabsSheetVisible: false, scrollTopImmersionEnabled: true, alwaysTopImmersionEnabled: false,
    scrollOffsetY: 0, statusBarVisible: true };
  const calls = [], settles = [];
  const host = {
    applyPresentation(visible, source, animationDurationMs) {
      assert.equal(typeof source, 'string');
      assert.equal(typeof animationDurationMs, 'number');
      facts.statusBarVisible = visible;
    },
    async applyWindowVisibility(visible, source, shouldApply) {
      if (!shouldApply()) return false;
      calls.push(visible);
      return true;
    },
    scheduleSafeInsetSettle(source) { settles.push(source); }
  };
  const session = new BrowserWebTopImmersionSessionCoordinator({ resolveFacts: () => facts, host });
  const scroll = y => session.handleScroll(facts.activeTabId, facts.scrollOffsetY = y);
  return { advance, session, facts, host, calls, settles, scroll };
}

function delayFirstWindowChange(host) {
  const apply = host.applyWindowVisibility;
  let complete;
  host.applyWindowVisibility = async (...args) => {
    host.applyWindowVisibility = apply;
    await apply(...args);
    return new Promise(resolve => { complete = resolve; });
  };
  return applied => complete(applied);
}

test('forced scroll shares the queued and in-flight hide and preserves a single settle', async () => {
  for (const mode of ['fullScreenModeEnabled', 'alwaysTopImmersionEnabled', 'webAppTopSafeAreaHidden',
    'assistantVideoTakeoverActive']) {
    const { session, host, facts, calls, settles, scroll } = page();
    session.handleBeforeWebBuild('A');
    session.handleControllerAttached('A');
    session.handlePageVisible('A');
    facts[mode] = true;
    const finish = delayFirstWindowChange(host);
    scroll(1);
    const first = session.visibilityTask;
    scroll(2);
    await flush();
    for (let y = 3; y <= 62; y++) scroll(y);
    assert.equal(session.visibilityTask, first, mode + ' must keep the in-flight request current');
    finish(true);
    await flush();
    scroll(63);
    await flush();
    assert.deepEqual(calls, [false], mode);
    assert.deepEqual(settles, ['web-scroll-forced'], mode);
    assert.equal(facts.statusBarVisible, false);
  }
});

test('forced scroll does not consume a reversed, replaced or failed window request', async () => {
  for (const action of ['release', 'new-runtime', 'new-tab', 'failed']) {
    const { session, host, facts, calls, settles, scroll } = page();
    facts.fullScreenModeEnabled = true;
    const finish = delayFirstWindowChange(host);
    scroll(1);
    await flush();
    scroll(30);
    if (action === 'release') session.releaseVisible('exit');
    if (action === 'new-tab') facts.activeTabId = 'B';
    if (action === 'new-runtime') session.handleBeforeWebBuild('A');
    if (action === 'new-tab' || action === 'new-runtime') scroll(40);
    finish(action !== 'failed');
    await flush();
    if (action === 'failed') {
      assert.equal(facts.statusBarVisible, true, 'failed hide must restore viewport clearance');
      assert.deepEqual(settles, []);
      scroll(50);
      await flush();
    }
    assert.deepEqual(calls, [false, action === 'release'], action);
    assert.deepEqual(settles, [action === 'release' ? 'exit' : 'web-scroll-forced'], action);
  }
});

test('forced scrolling respects explicit fullscreen requests and a covered page return', async () => {
  const { advance, session, facts, calls, settles, scroll } = page();
  facts.fullScreenModeEnabled = true;
  scroll(1);
  session.requestFullscreenHidden();
  scroll(20);
  await flush();
  assert.deepEqual(calls, [false]);
  assert.deepEqual(settles, ['fullscreen-mode']);
  session.releaseCoveredPage('covered');
  await flush();
  session.holdCoveredStatusBarForPageReturn();
  scroll(40);
  advance(100);
  await flush();
  assert.deepEqual(calls, [false, true]);
  advance(500);
  await flush();
  assert.deepEqual(calls, [false, true, false]);
  assert.deepEqual(settles, ['fullscreen-mode', 'page-show']);
});

test('a swipe during page return preserves clearance until the window can hide', async () => {
  for (const action of ['hide', 'reverse', 'another-tab', 'covered-again']) {
    const { advance, session, facts, calls, scroll } = page();
    session.releaseCoveredPage('page-hide');
    await flush();
    session.holdCoveredStatusBarForPageReturn();
    advance(40);
    scroll(46);
    await flush();
    assert.equal(facts.statusBarVisible, true, 'no premature loss of clearance');
    assert.deepEqual(calls, [true]);
    advance(380);
    if (action === 'reverse') scroll(0);
    if (action === 'another-tab') facts.activeTabId = 'B';
    if (action === 'covered-again') session.releaseCoveredPage('page-hide');
    advance(100);
    await flush();
    assert.equal(facts.statusBarVisible, action !== 'hide', action);
    assert.deepEqual(calls, action === 'hide' ? [true, false] : action === 'covered-again' ? [true, true] : [true]);
  }
});

test('return restores an already immersed page without changing its web geometry', async () => {
  const { advance, session, facts, calls, scroll } = page();
  scroll(0); scroll(56);
  await flush();
  session.releaseCoveredPage('page-hide');
  await flush();
  session.holdCoveredStatusBarForPageReturn();
  assert.equal(facts.statusBarVisible, false);
  advance(500);
  await flush();
  assert.deepEqual(calls, [false, true, false]);
});

test('page return rechecks visibility policy and the active tab before applying a deferred hide', async () => {
  for (const action of ['policy', 'focus', 'stale-tab', 'refresh']) {
    const { advance, session, facts, calls, scroll } = page();
    session.releaseCoveredPage('page-hide');
    await flush();
    session.holdCoveredStatusBarForPageReturn();
    if (action === 'policy') {
      facts.fullScreenModeEnabled = true;
      session.requestFullscreenHidden();
      facts.fullScreenModeEnabled = false;
      session.syncPolicy('appearance');
    } else if (action === 'stale-tab') {
      session.handleScroll('old', 0);
      session.handleScroll('old', 48);
    } else {
      scroll(48);
      if (action === 'focus') facts.addressFocused = true;
      else session.handleBeforeWebBuild('A');
    }
    advance(500);
    await flush();
    assert.equal(facts.statusBarVisible, true, action);
    assert.deepEqual(calls, [true], action);
  }
});

test('a late window result cannot settle the next request or cause a refresh loop', async () => {
  const { session, host, facts, calls, settles, scroll } = page();
  let complete;
  const apply = host.applyWindowVisibility;
  host.applyWindowVisibility = () => new Promise(resolve => { complete = resolve; });
  scroll(0); scroll(60);
  await flush();
  host.applyWindowVisibility = apply;
  session.requestVisible('new-page');
  complete(true);
  await flush();
  assert.equal(facts.statusBarVisible, true);
  assert.deepEqual(calls, [true]);
  assert.deepEqual(settles, ['new-page']);
  await session.reassertVisibleWindow('settle');
  assert.deepEqual(settles, ['new-page']);
});

test('a failed hide restores clearance and a fresh swipe can retry', async () => {
  const { advance, session, host, facts, calls, scroll } = page();
  const apply = host.applyWindowVisibility;
  host.applyWindowVisibility = async () => { throw new Error('unavailable'); };
  scroll(0); scroll(50);
  await flush();
  assert.equal(facts.statusBarVisible, true);
  host.applyWindowVisibility = apply;
  advance(500);
  scroll(100);
  await flush();
  assert.deepEqual(calls, [false]);
  assert.equal(facts.statusBarVisible, false);
  let attempts = 0;
  host.applyWindowVisibility = async () => { attempts++; throw new Error('unavailable'); };
  session.requestVisible('restore');
  await flush();
  assert.equal(attempts, 2, 'one bounded retry for a visible bar');
  host.applyWindowVisibility = apply;
  session.requestVisible('later');
  await flush();
  assert.deepEqual(calls, [false, true]);
});

test('a declined current request never counts as an applied visibility change', async () => {
  const { advance, session, host, facts, scroll } = page();
  const calls = [];
  host.applyWindowVisibility = async visible => {
    calls.push(visible);
    return calls.length % 2 === 0;
  };
  scroll(0); scroll(48);
  await flush();
  assert.equal(facts.statusBarVisible, true);
  advance(500);
  scroll(96);
  await flush();
  assert.equal(facts.statusBarVisible, false);
  session.requestVisible('restore');
  await flush();
  assert.deepEqual(calls, [false, false, true, true]);
  assert.equal(facts.statusBarVisible, true);
});
