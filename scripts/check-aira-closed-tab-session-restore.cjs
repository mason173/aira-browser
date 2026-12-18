#!/usr/bin/env node
'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const { test } = require('node:test');
const ts = require('./lib/deveco-typescript.cjs');
const root = path.resolve(__dirname, '../AiraBrowser/entry/src/main/ets');
const probe = new Proxy({}, { get: () => () => {} });

function harness() {
  const cache = new Map();
  const mocks = new Map([
    ['common/debug/AiraTabSessionProbe.ets', { AiraTabSessionProbe: probe }],
    ['core/browser/BrowserNativeTabSceneService.ets', {
      browserNativeTabSceneService: { isNativeTabUrl: () => false }
    }],
    ['app/runtime/BrowserWindowRuntime.ets', {
      resolveBrowserTabSessionProfileId: id => id || 'profile-main'
    }],
    ['core/deviceTabs/CrossDeviceTabPresenceCoordinator.ets', {
      sharedCrossDeviceTabPresenceCoordinator: { reconcileWindowRecords() {} }
    }]
  ].map(([file, value]) => [path.join(root, file), value]));

  function evaluate(source, filename, globals = {}) {
    const result = ts.transpileModule(source, {
      compilerOptions: { target: ts.ScriptTarget.ES2021, module: ts.ModuleKind.CommonJS },
      reportDiagnostics: true, fileName: filename
    });
    assert.equal((result.diagnostics || []).length, 0, filename);
    const module = { exports: {} };
    vm.runInNewContext(result.outputText, {
      module, exports: module.exports, ...globals,
      require: id => load(path.resolve(path.dirname(filename), `${id}.ets`))
    }, { filename });
    return module.exports;
  }

  function load(filename) {
    if (mocks.has(filename)) return mocks.get(filename);
    if (!cache.has(filename)) {
      cache.set(filename, evaluate(fs.readFileSync(filename, 'utf8'), filename));
    }
    return cache.get(filename);
  }

  function declarations(relative, names) {
    const filename = path.join(root, relative);
    const ast = ts.createSourceFile(filename, fs.readFileSync(filename, 'utf8'), ts.ScriptTarget.Latest, true);
    return names.map(name => {
      const declaration = ast.statements.find(node => node.name?.text === name);
      assert.ok(declaration, name);
      return declaration.getText(ast);
    }).join('\n');
  }

  const models = load(path.join(root, 'common/models/BrowserModels.ets'));
  const { RdbTabSessionRepository: Repository } = evaluate(declarations(
    'data/repositories/BrowserRepositories.ets',
    ['RdbTabSessionRepository', 'filterPersistentTabSessionRecords', 'normalizeTabSessionOrder', 'compareTabSessionOrder']
  ), 'TabSessionRepository.ts', { ...models, AiraTabSessionProbe: probe });
  let disk = [];
  const database = {
    initialize: async () => {},
    listTabRecords: async (windowId, profileId) => structuredClone(disk.filter(tab =>
      tab.windowId === windowId && (!profileId || tab.profileId === profileId))),
    replaceTabRecords: async (windowId, records, profileId) => {
      disk = disk.filter(tab => tab.windowId !== windowId || (profileId && tab.profileId !== profileId))
        .concat(structuredClone(records));
      return database.listTabRecords(windowId, profileId);
    }
  };
  const repository = new Repository(database);
  const general = { tabAutoClosePolicy: 'manual', privateTabRestorePolicy: 'never_restore' };
  mocks.set(path.join(root, 'app/bootstrap/BrowserAppRuntime.ets'), {
    sharedPreferencesRepository: { getPreferences: () => ({ general }) },
    sharedTabSessionRepository: repository
  });

  const { TabManager } = load(path.join(root, 'core/tabs/TabManager.ets'));
  const { BrowserTabSessionPersistenceCoordinator: Persistence } = load(
    path.join(root, 'core/browser/BrowserTabSessionPersistenceCoordinator.ets'));
  const { BrowserTabSessionRestoreService: Restore } = load(
    path.join(root, 'core/browser/BrowserTabSessionRestoreService.ets'));
  const { BrowserTabSessionRuntime: runtime } = load(path.join(root, 'app/runtime/BrowserTabSessionRuntime.ets'));
  const manager = new TabManager();
  let state = { tabs: [], activeTabId: '', tabSequence: 0 };
  let restoring = false;
  let disconnected = false;
  const persistence = new Persistence({
    tabManager: {
      serializeTabs: (...args) => disconnected ? [] : manager.serializeTabs(...args),
      createBootstrapTab: (...args) => manager.createBootstrapTab(...args)
    },
    documentViewerService: { isDocumentViewerTabRecord: () => false },
    downloadNavigationStateCoordinator: { sanitizePersistedRecord: record => ({ record }) },
    siteClearOnCloseCoordinator: {
      filterPersistableTabRecords: records => ({ records, removedRecords: [] }),
      persistPendingRecords() {}
    },
    siteClearOnCloseHost: {}
  }, {
    isRestoringTabs: () => restoring,
    getTabs: () => state.tabs,
    getActiveTabId: () => state.activeTabId,
    getCurrentWindowId: () => 'window-main',
    getCurrentTabSessionProfileId: () => 'profile-main'
  });

  return {
    general, persistence, runtime, database, manager,
    addTab(options = {}) {
      state = manager.createTab(state.tabs, state.tabSequence, 'https://example.test', 'Example', options);
    },
    moveTab(tabId, targetTabId) {
      state.tabs = manager.moveTabToSlot(state.tabs, tabId, targetTabId);
    },
    closeAll() {
      state = manager.closeTabsToHome(state.tabs, state.activeTabId, state.tabs.map(tab => tab.id));
    },
    closeOne() { state = manager.closeTab(state.tabs, state.activeTabId, state.tabs[0].id); },
    disconnect() { disconnected = true; },
    setRestoring(value) { restoring = value; },
    failStartupRestore() {
      state = { tabs: [], activeTabId: '', tabSequence: 0 };
      restoring = true;
      const filename = path.join(root, 'core/browser/BrowserStartupTabRestoreCoordinator.ets');
      const ast = ts.createSourceFile(filename, fs.readFileSync(filename, 'utf8'), ts.ScriptTarget.Latest, true);
      const coordinator = ast.statements.find(node => node.name?.text === 'BrowserStartupTabRestoreCoordinator');
      const failure = coordinator?.members.find(node => node.name?.text === 'applyRestoreFailure');
      assert.ok(failure, 'production startup failure path');
      const { StartupFailure } = evaluate(`export class StartupFailure { ${failure.getText(ast)} }`,
        'StartupFailure.ts');
      const startup = Object.assign(new StartupFailure(), {
        isStartupRestoreCurrent: () => true,
        host: {
          setStartupHomeSurfacePending() {},
          applyState: application => { if (application.restoreCompleted) restoring = false; }
        },
        dependencies: {
          tabSessionPersistenceCoordinator: persistence,
          resolveWindowContextCoordinator: () => ({ consumePendingWebSceneLaunch: () => false }),
          tabSwitchCoordinator: { synchronizeActiveTab() {} }
        },
        completePendingLaunch() {}
      });
      startup.applyRestoreFailure('', 1);
    },
    async flushLifecycle(source) {
      const filename = path.join(root, 'app/abilities/EntryAbility.ets');
      const ast = ts.createSourceFile(filename, fs.readFileSync(filename, 'utf8'), ts.ScriptTarget.Latest, true);
      const ability = ast.statements.find(node => node.name?.text === 'EntryAbility');
      const flush = ability?.members.find(node => node.name?.text === 'flushLastKnownTabSession');
      assert.ok(flush, 'production lifecycle flush');
      const pending = [];
      const { AbilityFlush } = evaluate(
        `export class AbilityFlush { currentWindowId = 'window-main'; ${flush.getText(ast)} }`,
        'AbilityFlush.ts', {
          BrowserTabSessionRuntime: runtime,
          BrowserTabSessionRestoreService: Restore,
          sharedPreferencesRepository: { getPreferences: () => ({ general }) },
          sharedTabSessionRepository: {
            replaceTabs: (...args) => {
              const operation = repository.replaceTabs(...args);
              pending.push(operation);
              return operation;
            }
          },
          AiraTabSessionProbe: probe, hilog: probe, DOMAIN: 0, TAG: 'test'
        });
      new AbilityFlush().flushLastKnownTabSession(source);
      await Promise.all(pending);
    },
    async restart() {
      // A new repository reads only persisted state; no runtime cache can mask stale records.
      const records = await new Repository(database).refresh('window-main', 'profile-main');
      return new Restore().prepareRecordsForColdRestore(records,
        new Restore().buildOptions(general.tabAutoClosePolicy, general.privateTabRestorePolicy)).records;
    }
  };
}

test('same-turn saves coalesce, in-flight changes keep a distinct awaited trailing write', async () => {
  const h = harness();
  for (let i = 0; i < 100; i++) h.addTab();
  const replace = h.database.replaceTabRecords;
  const counts = [];
  let resume;
  const started = new Promise(resolve => {
    h.database.replaceTabRecords = async (...args) => {
      counts.push(args[1].length);
      if (counts.length === 1) {
        resolve();
        await new Promise(done => { resume = done; });
      }
      return replace(...args);
    };
  });
  const initial = Array.from({length: 10}, () => h.persistence.persistAndWait());
  await started;
  h.closeOne();
  const followup = h.persistence.persistAndWait();
  h.closeOne();
  const final = h.persistence.persistAndWait();
  assert.deepEqual(counts, [100]);
  resume();
  await Promise.all([...initial, followup, final]);
  assert.deepEqual(counts, [100, 98]);
  assert.equal((await h.restart()).length, 98);
});

test('a failed session write cannot poison the next flush', async () => {
  const h = harness();
  h.addTab();
  const replace = h.database.replaceTabRecords;
  h.database.replaceTabRecords = async () => { throw Error('test write failure'); };
  await assert.rejects(h.persistence.persistAndWait());
  h.database.replaceTabRecords = replace;
  await h.persistence.persistAndWait();
  assert.equal((await h.restart()).length, 1);
});

test('cached tab index follows replacement, movement and closure without retaining tab objects', () => {
  const {manager} = harness();
  const tabs = [{id: 'a'}, {id: 'b'}];
  assert.equal(manager.getTab(tabs, 'b'), tabs[1]);
  tabs[1] = {id: 'b', title: 'new'};
  assert.equal(manager.getTab(tabs, 'b'), tabs[1]);
  tabs.reverse();
  assert.equal(manager.getTab(tabs, 'b'), tabs[0]);
  tabs.shift();
  assert.equal(manager.getTab(tabs, 'b'), undefined);
});

for (const mode of ['close all', 'close individually']) {
  test(`${mode}: restarting after closure must not resurrect tabs`, async () => {
    const h = harness();
    h.addTab();
    h.addTab();
    await h.persistence.persistAndWait();
    assert.equal((await h.restart()).length, 2, 'seed a persisted session');
    if (mode === 'close all') {
      h.closeAll();
    } else {
      h.closeOne();
      await h.persistence.persistAndWait();
      assert.equal((await h.restart()).length, 1);
      h.closeOne();
    }
    await h.persistence.persistAndWait();
    assert.equal((await h.restart()).length, 0, 'closed tabs must stay closed on cold restart');
    assert.equal(h.runtime.getSnapshot('window-main').records.length, 0,
      'lifecycle fallback must also remember the empty session');
    for (const source of ['ability-background', 'window-stage-destroy']) {
      await h.flushLifecycle(source);
      assert.equal((await h.restart()).length, 0, `${source} must not write closed tabs back`);
    }
  });
}

test('disconnected tab manager must not erase a nonempty session', async () => {
  const h = harness();
  h.addTab();
  await h.persistence.persistAndWait();
  h.disconnect();
  await h.persistence.persistAndWait();
  assert.equal((await h.restart()).length, 1);
  assert.equal(h.runtime.getSnapshot('window-main').records.length, 1);
});

test('temporary empty state while restoring must not erase the saved session', async () => {
  const h = harness();
  h.addTab();
  await h.persistence.persistAndWait();
  h.closeAll();
  h.setRestoring(true);
  await h.persistence.persistAndWait();
  assert.equal((await h.restart()).length, 1);
});

test('policy-driven empty persistence still removes the previous session', async () => {
  const h = harness();
  h.addTab();
  await h.persistence.persistAndWait();
  h.general.tabAutoClosePolicy = 'on_app_exit';
  await h.persistence.persistAndWait();
  h.general.tabAutoClosePolicy = 'manual';
  assert.equal((await h.restart()).length, 0);
});

test('explicit closure also clears private tabs opted into restoration', async () => {
  const h = harness();
  h.general.privateTabRestorePolicy = 'restore_private_tabs';
  h.addTab({ privacyMode: 'private', dataScope: 'session_ephemeral' });
  await h.persistence.persistAndWait();
  assert.equal((await h.restart()).length, 1);
  h.closeAll();
  await h.persistence.persistAndWait();
  await h.flushLifecycle('ability-background');
  assert.equal((await h.restart()).length, 0);
});

test('failed startup must preserve saved tabs until a live session is established', async () => {
  const h = harness();
  h.addTab();
  await h.persistence.persistAndWait();
  h.failStartupRestore();
  await h.persistence.persistAndWait();
  assert.equal((await h.restart()).length, 1, 'startup failure must not erase the unread saved session');
  h.addTab();
  await h.persistence.persistAndWait();
  h.closeAll();
  await h.persistence.persistAndWait();
  assert.equal((await h.restart()).length, 0, 'a new live session must still allow explicit closure');
});

test('dragging tabs in both directions persists their order and active tab across restart', async () => {
  const h = harness();
  for (let index = 0; index < 4; index++) h.addTab();
  await h.persistence.persistAndWait();
  const initial = await h.restart();
  const [a, b, c, d] = Array.from(initial, record => record.id);
  h.moveTab(a, c);
  h.moveTab(d, b);
  h.moveTab(d, 'closed-before-drop');
  await h.persistence.persistAndWait();
  const restored = await h.restart();
  assert.deepEqual(Array.from(restored, record => record.id), [d, b, c, a]);
  assert.equal(restored.find(record => record.isActive).id, initial.find(record => record.isActive).id);
});
