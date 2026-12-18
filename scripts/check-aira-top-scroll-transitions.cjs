#!/usr/bin/env node
'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { test } = require('node:test');
const vm = require('node:vm');
const ts = require('./lib/deveco-typescript.cjs');

const root = path.resolve(__dirname, '../AiraBrowser/entry/src/main/ets/core/browser');
const modules = new Map();
let now = 10000;
let timerId = 0;
const timers = new Map();
const checkpoints = [];
function advanceTime(ms) {
  const end = now + ms;
  while (timers.size) {
    const [id, task] = [...timers].sort((a,b) => a[1].due - b[1].due)[0];
    if (task.due > end) break;
    now = task.due;
    timers.delete(id);
    task.run();
  }
  now = end;
}
function load(name) {
  const file = path.resolve(root, name);
  if (modules.has(file)) return modules.get(file);
  const module = { exports: {} };
  const code = ts.transpileModule(fs.readFileSync(file + '.ets', 'utf8'), {
    compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 }
  }).outputText;
  vm.runInNewContext(code, {
    module, exports: module.exports, Date: class extends Date { static now() { return now; } },
    setTimeout(run, ms) { timers.set(++timerId, { due: now + ms, run }); return timerId; },
    clearTimeout(id) { timers.delete(id); },
    require(id) {
      if (id === '@kit.PerformanceAnalysisKit') return { hilog: { warn() {} } };
      if (id === '@kit.ArkWeb') return { webview: {} };
      if (id === './BrowserContinuationCoordinator') {
        return { sharedBrowserContinuationCoordinator: {
          updateActiveTabScroll(id, y) { checkpoints.push([id, y]); }
        } };
      }
      if (id === '../../common/debug/AiraScrollOscProbe') {
        return { AiraScrollOscProbe: { markSignal() {}, markSource() {} } };
      }
      assert.ok(id.startsWith('.'), id);
      return load(path.resolve(path.dirname(file), id));
    }
  }, { filename: file });
  modules.set(file, module.exports);
  return module.exports;
}

const { BrowserWebScrollInteractionCoordinator } = load('BrowserWebScrollInteractionCoordinator');
const { BrowserWebTopImmersionSessionCoordinator } = load('BrowserWebTopImmersionSessionCoordinator');
const { BrowserBottomChromeScrollCoordinator } = load('BrowserBottomChromeScrollCoordinator');
const { SplitAddressBarImmersionScrollCoordinator } = load('BrowserToolbarChromeStylePolicy');
const { BrowserWebViewportCoordinator } = load('BrowserWebViewportCoordinator');

function fixture() {
  const facts = {
    activeTabId: 'a', browserShellVisible: true, webPageVisible: true, homePageVisible: false,
    scrollTopImmersionEnabled: true, statusBarVisible: true, scrollOffsetY: 0, currentDetent: 'low',
    currentPresentation: 'resting', smoothModeRuntimeEnabled: true, experimentSettings: {}
  };
  const address = new SplitAddressBarImmersionScrollCoordinator();
  const status = new BrowserWebTopImmersionSessionCoordinator({
    resolveFacts: () => facts,
    host: {
      applyPresentation(visible) { facts.statusBarVisible = visible; },
      applyWindowVisibility: async () => true,
      scheduleSafeInsetSettle() {}
    }
  });
  let smoothMoves = 0;
  const interaction = new BrowserWebScrollInteractionCoordinator({
    topImmersionSessionCoordinator: status,
    bottomChromeScrollCoordinator: new BrowserBottomChromeScrollCoordinator(),
    recentActionManager: { recordClick() {} },
    scrollPerformanceCoordinator: {
      createState: () => ({}), activateForMove: state => state, activate: state => state
    },
    smoothModeService: { handleScrollMoveFromLifecyclePort() { smoothMoves++; } }, runtimeLifecyclePort: {}
  }, {
    resolveFacts: () => facts,
    applyBottomChromeDecision(decision) { facts.currentPresentation = decision.presentation; }
  });
  interaction.applyBottomToolbarScrollBehavior('fixed', facts.activeTabId);
  const touch = (...phases) => phases.forEach(phase => interaction.handleTouch(facts.activeTabId, phase));
  const scroll = y => {
    facts.scrollOffsetY = y;
    interaction.handleScroll(facts.activeTabId, y);
    assert.ok(interaction.takeSplitAddressBarScrollNote());
    const track = interaction.wasSplitAddressBarScrollTracked();
    const row = address.handleScroll({ tabId: facts.activeTabId, scrollOffsetY: y,
      eligible: facts.scrollTopImmersionEnabled, track });
    return [facts.statusBarVisible, !row.collapsed];
  };
  scroll(0);
  return { facts, address, status, interaction, touch, scroll, smoothMoves: () => smoothMoves };
}

const shown = [true, true];
const hidden = [false, false];

test('continuous scroll uses a bounded timer and still writes only the final offset after quiet', () => {
  timers.clear();
  checkpoints.length = 0;
  const start = timerId;
  const f = fixture();
  f.touch('down');
  const resolve = f.interaction.shell.resolveFacts;
  let reads = 0;
  f.interaction.shell.resolveFacts = () => { reads++; return resolve(); };
  for (let i = 1; i <= 120; i++) {
    advanceTime(8);
    f.touch('move');
    f.scroll(i * 4);
  }
  assert.equal(reads, 120, 'touch moves should not read the toolbar snapshot again');
  assert.equal(timers.size, 1);
  assert.ok(timerId - start <= 4);
  advanceTime(299);
  assert.deepEqual(checkpoints, []);
  f.scroll(480);
  advanceTime(1);
  assert.deepEqual(checkpoints, [['a', 480]]);
  assert.equal(timers.size, 0);
  f.scroll(520);
  f.interaction.resetForNavigation('a', 32);
  advanceTime(400);
  assert.deepEqual(checkpoints.at(-1), ['a', 32]);
  f.scroll(88);
  f.interaction.handleShellDisappear();
  const count = checkpoints.length;
  advanceTime(400);
  assert.equal(checkpoints.length, count);
  assert.deepEqual(checkpoints.at(-1), ['a', 88]);
});

test('a restored offset or a tap can update scrolling services without hiding either top row', () => {
  const f = fixture();
  assert.deepEqual(f.scroll(300), shown);
  assert.equal(f.smoothMoves(), 1);
  f.touch('down');
  assert.deepEqual(f.scroll(600), shown);
  f.touch('move');
  assert.deepEqual(f.scroll(623), shown, 'start at the last observed position');
  assert.deepEqual(f.scroll(624), hidden);
});

test('a short return to the top restores both rows even inside the switch cooldown', () => {
  const f = fixture();
  f.touch('down', 'move');
  assert.deepEqual(f.scroll(24), hidden);
  assert.deepEqual(f.scroll(1), hidden);
  assert.deepEqual(f.scroll(0), shown);
});

for (const atTopBeforeRelease of [false, true]) {
  test(`a bounce after reaching the top ${atTopBeforeRelease ? 'before' : 'after'} release stays visible`, () => {
    const f = fixture();
    assert.deepEqual(f.scroll(80), shown);
    f.touch('down', 'move');
    if (!atTopBeforeRelease) f.touch('up');
    assert.deepEqual(f.scroll(0), shown);
    if (atTopBeforeRelease) f.touch('up');
    now += 100;
    assert.deepEqual(f.scroll(32), shown);
    assert.deepEqual(f.scroll(0), shown);
    f.touch('down', 'move', 'up');
    assert.deepEqual(f.scroll(32), hidden);
  });
}

test('the next tab publishes the address reset, even for an untracked first sample', () => {
  const f = fixture();
  f.touch('down', 'move');
  assert.deepEqual(f.scroll(30), hidden);
  const result = f.address.handleScroll({ tabId: 'b', scrollOffsetY: 50, eligible: true, track: false });
  assert.equal(result.collapsed, false);
  assert.equal(result.changed, true);
  assert.equal(f.address.isCollapsed(), false);
  assert.equal(f.address.reset('b').changed, false);
});

for (const end of ['cancel', 'navigation', 'tab', 'expired']) {
  test(`${end} discards the previous gesture`, () => {
    const f = fixture();
    f.touch('down', 'move');
    if (end === 'cancel') f.touch('cancel');
    if (end === 'navigation') f.interaction.resetForNavigation('a');
    if (end === 'tab') {
      f.facts.activeTabId = 'b';
      f.status.resetScrollBaseline('b', 0);
    }
    if (end === 'expired') {
      f.touch('up');
      now += 400;
    }
    assert.deepEqual(f.scroll(80), shown);
    assert.deepEqual(f.scroll(200), shown);
    f.touch('down', 'move', 'up');
    now += 100;
    assert.deepEqual(f.scroll(240), hidden, 'a fresh fling still counts');
  });
}

function frame(top, bottom, height = 760) {
  return BrowserWebViewportCoordinator.resolveLayerLayout({
    hostHeightPx: height, visualTopInsetPx: top, visualBottomInsetPx: bottom,
    fullViewport: false, largeScreenShellActive: false, nativeVideoTakeoverActive: false
  });
}

test('a viewport correction to zero does not masquerade as an upward gesture', () => {
  const f = fixture();
  f.touch('down', 'move');
  assert.deepEqual(f.scroll(24), hidden);
  f.interaction.handleViewportChanged('a', frame(50, 0), frame(0, 0));
  assert.deepEqual(f.scroll(0), hidden);
});

for (const steps of [1, 2]) {
  test(`scroll anchoring after both split rows reveal in ${steps} step(s) does not hide them again`, () => {
    const f = fixture();
    f.touch('down', 'move');
    assert.deepEqual(f.scroll(60), hidden);
    now += 400;
    assert.deepEqual(f.scroll(0), shown);
    const before = frame(0, 0);
    const bottomOnly = frame(0, 68);
    if (steps === 2) f.interaction.handleViewportChanged('a', before, bottomOnly);
    f.interaction.handleViewportChanged('a', steps === 2 ? bottomOnly : before, frame(93, 68));
    assert.deepEqual(f.scroll(130), shown);
    f.touch('down', 'move');
    now += 400;
    assert.deepEqual(f.scroll(160), hidden, 'a fresh gesture resets the correction budget');
  });
}

test('turning off scroll immersion restores both rows and stops tracking hides', () => {
  const f = fixture();
  f.touch('down', 'move');
  assert.deepEqual(f.scroll(40), hidden);
  f.facts.scrollTopImmersionEnabled = false;
  assert.deepEqual(f.scroll(80), shown);
  assert.deepEqual(f.scroll(160), shown);
});
