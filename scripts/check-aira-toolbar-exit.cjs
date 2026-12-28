#!/usr/bin/env node
'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { test } = require('node:test');
const vm = require('node:vm');
const ts = require('./lib/deveco-typescript.cjs');
const root = path.resolve(__dirname, '../AiraBrowser/entry/src/main');
function load(name, dependencies = {}) {
  const filename = path.join(root, 'ets', name + '.ets');
  const code = ts.transpileModule(fs.readFileSync(filename, 'utf8'), {
    compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2021 }
  }).outputText;
  const exports = {};
  vm.runInNewContext(code, { exports, $r: value => value, require: id => dependencies[id] ?? {} }, { filename });
  return exports;
}
const text = load('core/browser/BrowserBottomPanelText');
const catalog = load('core/browser/BrowserBottomPanelActionCatalog', { './BrowserBottomPanelText': text });
const dependencies = {
  './BrowserBottomPanelText': text,
  './BrowserBottomPanelActionCatalog': catalog,
  './BrowserBottomPanelActionEnablement': load('core/browser/BrowserBottomPanelActionEnablement'),
  '../../common/config/BuildVariantFlags': { AIRA_MEDIA_DISCOVERY_ENABLED: true }
};
const { BrowserBottomAddressPanelViewModel } = load('core/browser/BrowserBottomAddressPanelViewModel', dependencies);
const { BrowserHomeActionAvailabilityCoordinator } = load('core/browser/BrowserHomeActionAvailabilityCoordinator', dependencies);
const { DEFAULT_BROWSER_TOOLBAR_LAYOUT_SETTINGS: defaults, PreferencesRepository } = load('data/preferences/PreferencesRepository');
const preferences = Object.create(PreferencesRepository.prototype);
const exit = 'exitBrowser';

test('exit is available on Home and Web, including private sessions, without moving existing buttons', () => {
  assert.equal(new BrowserHomeActionAvailabilityCoordinator().resolve(exit).available, true);
  assert.deepEqual([...catalog.BrowserBottomPanelActionCatalog.entry(exit).surfaces], ['web', 'home']);
  assert.equal(defaults.primaryActionIds.at(-1), exit);
  const view = new BrowserBottomAddressPanelViewModel();
  for (const privateModeActive of [false, true]) {
    const actions = view.buildQuickActionsByLayout({ privateModeActive, actionEnablement: {} }, defaults);
    const items = actions.filter(action => action.id === exit);
    assert.equal(items.length, 1);
    assert.equal(items[0].enabled, true);
    assert.equal(items[0].airaIconId, 'browser.toolbar.exitBrowser');
    assert.notEqual(items[0].title, actions.find(action => action.id === 'newPrivateTab').title);
  }
  const prior = ['share', 'history', 'downloads'];
  const updated = preferences.normalizeToolbarLayoutSettings({ primaryActionIds: prior, secondaryActionIds: ['home'] });
  assert.deepEqual([...updated.primaryActionIds.slice(0, prior.length)], prior);
  assert.equal(updated.primaryActionIds.at(-1), exit);
  assert.deepEqual([...updated.secondaryActionIds], ['home']);
});

test('exit can be parked, restored and assigned to toolbar gestures', () => {
  const stored = { primaryActionIds: ['share'], secondaryActionIds: [exit], menuSlotActionId: exit,
    splitWebMenuTapActionId: exit, tabsSlotSwipeUpActionId: exit };
  const updated = preferences.normalizeToolbarLayoutSettings(stored);
  assert.ok(!updated.primaryActionIds.includes(exit));
  assert.deepEqual([...updated.secondaryActionIds], [exit]);
  assert.equal(updated.menuSlotActionId, exit);
  assert.equal(updated.splitWebMenuTapActionId, exit);
  assert.equal(updated.tabsSlotSwipeUpActionId, exit);
  const restored = preferences.normalizeToolbarLayoutSettings({ primaryActionIds: [exit, exit, 'share'] });
  assert.equal(restored.primaryActionIds[0], exit);
  assert.equal(restored.primaryActionIds.filter(id => id === exit).length, 1);
  for (const locale of ['base', 'zh_CN', 'zh_Hant', 'en_US']) {
    const rows = JSON.parse(fs.readFileSync(path.join(root, 'resources', locale, 'element/string.json'), 'utf8')).string;
    for (const resource of [text.bottomPanelActionTitle(exit), text.bottomPanelReleasePrompt(exit),
      'app.string.bottom_panel_exit_browser_failed', 'app.string.web_page_share_auto_copied']) {
      assert.equal(rows.filter(r => r.name === resource.replace('app.string.', '') && r.value.trim()).length, 1);
    }
  }
});

function setup(terminateSelf) {
  const { BrowserApplicationTerminationService } = load('services/browser/BrowserApplicationTerminationService');
  const { BrowserRootBottomPanelFixedActionApplication } = load('core/browser/BrowserRootBottomPanelActionApplication', {
    './BrowserBottomPanelActionPresentationCoordinator': { BrowserBottomPanelActionPresentationCoordinator: class {} },
    '../resources/AppResourceText': { resolveAppResourceText: key => key }
  });
  const context = { terminateSelf };
  const messages = [];
  const actions = new BrowserRootBottomPanelFixedActionApplication({
    terminationService: new BrowserApplicationTerminationService()
  }, { readFacts: () => ({ context }), showToast: message => messages.push(message) });
  return { actions, messages };
}
const settle = () => new Promise(resolve => setImmediate(resolve));

test('exit dispatches on tap without waiting for sheet dismissal, once per active window', async () => {
  const calls = [];
  let resolveClose;
  const a = setup(() => { calls.push('A'); return new Promise(resolve => { resolveClose = resolve; }); });
  const b = setup(async () => { calls.push('B'); });
  for (const lane of ['home', 'web']) {
    const dispatch = { lane, actionId: exit };
    assert.equal(a.actions.isShellDepartingAction(dispatch), true);
    assert.equal(a.actions.isShellDepartingSheetAction(lane === 'home', exit), true);
    assert.equal(a.actions.apply(dispatch, lane === 'home'), undefined);
  }
  assert.deepEqual(calls, ['A']);
  b.actions.apply({ lane: 'web', actionId: exit }, false);
  assert.deepEqual(calls, ['A', 'B']);
  resolveClose();
  await settle();
  assert.deepEqual([...a.messages, ...b.messages], []);
  assert.equal(b.actions.isShellDepartingSheetAction(false, 'share'), false);
});

test('synchronous and asynchronous platform failures allow another exit attempt', async () => {
  let count = 0;
  const { actions, messages } = setup(() => {
    if (++count === 1) throw Error('invalid context');
    if (count === 2) return Promise.reject(Error('rejected'));
    return Promise.resolve();
  });
  for (let i = 0; i < 3; i++) {
    actions.apply({ lane: 'web', actionId: exit }, false);
    await settle();
  }
  assert.equal(count, 3);
  assert.deepEqual(messages, Array(2).fill('app.string.bottom_panel_exit_browser_failed'));
});
