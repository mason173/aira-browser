#!/usr/bin/env node
'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const { test } = require('node:test');
const ts = require('./lib/deveco-typescript.cjs');
const root = path.resolve(__dirname, '../AiraBrowser/entry/src/main/ets');
const read = name => fs.readFileSync(path.join(root, name + '.ets'), 'utf8');
function run(source, scope) {
  const code = ts.transpileModule(source, {
    compilerOptions: { target: ts.ScriptTarget.ES2020, module: ts.ModuleKind.CommonJS }
  }).outputText;
  return vm.runInNewContext(code, scope);
}
const settings = {};
run(read('core/download/DownloadSettingsViewModel'), { exports: settings, require: () => ({}) });
const windowBoundary = { windowId: 'A', profileId: 'profile-main', privacyMode: 'regular', dataScope: 'profile_persistent' };
const oldUri = 'file://docs/Old';
const newUri = 'file://docs/New';
const pick = (uri = newUri) => ({ status: 'selected', selection: { uri, label: uri.split('/').pop() }, isPersisted: true });
function fixture() {
  const events = [];
  const dir = {
    isFolderSelectionSupported: () => true,
    selectDirectory: async context => { events.push('pick:' + context); return pick(); },
    verifyDirectoryWritable: async () => true,
    releaseDirectory: async uri => { events.push('release:' + uri); }
  };
  const policy = {
    value: { defaultLocation: 'custom', customLocationUri: oldUri, customLocationLabel: 'Old', askBeforeDownload: true },
    readSettings(boundary) { this.boundary = boundary; return this.value; },
    async updateSettings(boundary, next) {
      assert.equal(boundary, this.boundary);
      events.push('write:' + next.customLocationUri);
      await this.write?.();
      events.push('committed');
      this.value = next;
      return next;
    }
  };
  const exports = {};
  run(read('services/download/DownloadFolderSettingsService'), {
    exports, $r: key => key, require: id => id.endsWith('DownloadSettingsViewModel') ? settings :
      { DownloadLocationDirectoryService: class { constructor() { return dir; } } }
  });
  const { DownloadFolderSettingsService } = exports;
  const change = (action = 'choose', isCurrent = () => true, boundary = windowBoundary) =>
    new DownloadFolderSettingsService(policy).change(boundary, action, () => 'host', isCurrent);
  function host(name, methods) {
    const source = read('app/' + name);
    const body = methods.map(method => {
      const start = source.indexOf('  private ' + method + '(');
      assert.ok(start >= 0, method);
      return source.slice(start, source.indexOf('\n  }', start) + 4);
    }).join('\n');
    const screen = run('class Screen { ' + body + ' } new Screen()', {
      DownloadFolderSettingsService, sharedDownloadPolicyService: policy, resolveAppResourceText: key => key,
      BrowserWindowRuntime: { getActiveWindowId: () => 'A' }, DEFAULT_BROWSER_PROFILE_ID: 'profile-main',
      normalizeBrowserSessionPrivacyMode: value => value, normalizeBrowserDataScope: value => value
    });
    Object.assign(screen, {
      getUIContext: () => ({ getHostContext: () => 'host' }), getPickerContext: () => 'host',
      getAbilityContext: () => 'host', getCurrentDownloadBoundary: () => windowBoundary,
      showToast: message => events.push(message), showNativeToast: message => events.push(message),
      applySettingsState: value => { screen.shown = value; }, applyDownloadSettingsState: value => { screen.shown = value; },
      handleSettingsChanged: () => events.push('refreshed')
    });
    return screen;
  }
  return { dir, policy, events, change, host };
}

test('phone keeps the old choice until the new preference is durable and ignores repeat taps', async () => {
  const { host, events, policy } = fixture();
  const screen = host('components/browser/BrowserDownloadSettingsScreen', ['onRequestFolderChange', 'async changeDownloadFolder']);
  Object.assign(screen, { settingsBoundary: windowBoundary, settingsReady: true, shown: policy.value });
  let finish;
  const writing = new Promise(resolve => {
    policy.write = () => new Promise(done => { finish = done; resolve(); });
  });
  const pending = screen.changeDownloadFolder('choose');
  await writing;
  screen.onRequestFolderChange();
  assert.equal(screen.shown.customLocationUri, oldUri);
  assert.deepEqual(events, ['pick:host', 'write:' + newUri]);
  finish();
  await pending;
  assert.deepEqual(events.slice(-2), ['committed', 'release:' + oldUri]);
  assert.equal(screen.shown.customLocationUri, newUri);
  assert.equal(screen.shown.askBeforeDownload, true);
  await screen.changeDownloadFolder('choose');
  assert.equal(events.filter(e => e.startsWith('write')).length, 1);
});

test('embedded desktop settings use the session boundary and release only after a successful reset', async () => {
  const { host, events, policy } = fixture();
  const pane = host('components/settings/SettingsEmbeddedDetailPanel', ['downloadBoundary', 'async changeDownloadFolder']);
  Object.assign(pane, { selectedDestination: 'downloads', panelActive: true, privacyMode: 'private', dataScope: 'session_ephemeral' });
  policy.write = async () => { throw Error('disk'); };
  await pane.changeDownloadFolder('choose');
  assert.equal(policy.boundary.dataScope, 'session_ephemeral');
  assert.equal(pane.shown.customLocationUri, oldUri);
  assert.ok(events.includes('release:' + newUri));
  await pane.changeDownloadFolder('reset');
  assert.equal(pane.shown.customLocationUri, oldUri);
  assert.ok(!events.includes('release:' + oldUri));
  policy.write = undefined;
  await pane.changeDownloadFolder('reset');
  assert.deepEqual(events.slice(-3), ['committed', 'release:' + oldUri, 'refreshed']);
  assert.equal(pane.shown.defaultLocation, 'system_downloads');
  assert.equal(pane.shown.customLocationUri, '');
});

test('desktop management waits for dialog dismissal, reopens on cancellation and stops on teardown', async () => {
  const { host, events, dir } = fixture();
  const name = 'components/browser/BrowserDownloadManagementScreen';
  assert.match(read('app/' + name), /onDidDisappear:[^}]+this\.onDownloadSettingsDialogClosed\(\)/);
  const screen = host(name, ['openDownloadSettingsDialog', 'closeDownloadSettingsDialog',
    'pickCustomDownloadLocationFromDialog', 'onDownloadSettingsDialogClosed', 'async chooseCustomDownloadLocationAfterDialog']);
  const reopened = new Promise(resolve => {
    screen.downloadSettingsDialogController = { open: () => { events.push('open'); resolve(); }, close: () => events.push('close') };
  });
  dir.selectDirectory = async () => { events.push('pick'); return { status: 'cancelled' }; };
  Object.assign(screen, { pageActive: true, downloadSettingsDialogOpen: true, downloadSettingsDialogRevision: 1 });
  screen.pickCustomDownloadLocationFromDialog();
  screen.pickCustomDownloadLocationFromDialog();
  assert.deepEqual(events, ['close']);
  screen.onDownloadSettingsDialogClosed();
  await reopened;
  assert.deepEqual(events, ['close', 'pick', 'open']);
  assert.equal(screen.downloadSettingsDialogRevision, 2);
  screen.pickCustomDownloadLocationFromDialog();
  screen.pageActive = false;
  screen.onDownloadSettingsDialogClosed();
  assert.deepEqual(events.slice(3), ['close']);
});

test('download prompt can change the global folder, preserving the pending decision and ignoring stale prompts', async () => {
  const { host, events, policy } = fixture();
  const shell = host('pages/BrowserShellPage', ['async changeDownloadLocationFromPrompt']);
  shell.pendingDownloadPrompt = { guid: 'original', canChangeLocation: false };
  assert.equal(await shell.changeDownloadLocationFromPrompt(), false);
  assert.deepEqual(events, []);
  shell.pendingDownloadPrompt.canChangeLocation = true;
  const stale = shell.changeDownloadLocationFromPrompt();
  shell.pendingDownloadPrompt = { guid: 'replacement', canChangeLocation: true };
  assert.equal(await stale, false);
  assert.equal(policy.value.customLocationUri, oldUri);
  assert.equal(await shell.changeDownloadLocationFromPrompt(), true);
  assert.equal(shell.pendingDownloadPrompt.guid, 'replacement');
  assert.equal(policy.value.customLocationUri, newUri);
});

test('capability, policy and picker failures do not change or revoke the current folder', async () => {
  const { change, dir, policy, events } = fixture();
  dir.isFolderSelectionSupported = () => false;
  assert.match((await change()).message, /unsupported$/);
  dir.isFolderSelectionSupported = () => true;
  dir.selectDirectory = async () => ({ status: 'unusable_folder' });
  assert.match((await change()).message, /unavailable$/);
  dir.selectDirectory = async () => { throw Error('picker'); };
  assert.match((await change()).message, /folder_failed$/);
  policy.readSettings = () => { throw Error('denied'); };
  assert.equal((await change()).saved, false);
  assert.deepEqual(events, []);
});

test('a failed write cannot revoke a grant already selected in another window', async () => {
  const { change, policy, dir, events } = fixture();
  let rejectFirst;
  const writing = new Promise(resolve => {
    policy.write = () => new Promise((_, reject) => { rejectFirst = reject; resolve(); });
  });
  const first = change();
  await writing;
  const picked = new Promise(resolve => { dir.verifyDirectoryWritable = async () => { resolve(); return true; }; });
  const second = change('choose', () => true, { ...windowBoundary, windowId: 'B' });
  await picked;
  policy.write = undefined;
  rejectFirst(Error('disk'));
  assert.equal((await first).saved, false);
  assert.equal((await second).saved, true);
  assert.deepEqual(events.filter(event => event.startsWith('release:')), ['release:' + oldUri]);
  assert.equal(policy.value.customLocationUri, newUri);
});

test('a concurrent settings switch cannot overwrite a new folder and failed writes leave the cache intact', async () => {
  const name = 'data/preferences/PreferencesRepository';
  const ast = ts.createSourceFile(name, read(name), ts.ScriptTarget.Latest, true);
  const owner = ast.statements.find(s => s.name?.text === 'PreferencesRepository');
  const methods = ['updateDownloadSettings', 'enqueueStorageWrite'].map(method =>
    owner.members.find(n => n.name?.text === method).getText(ast));
  const repo = run('class Repository { ' + methods.join('\n') + ' }\nnew Repository()', {});
  const before = { defaultLocation: 'custom', customLocationUri: oldUri, customLocationLabel: 'Old',
    askBeforeDownload: true, allowCellularDownloads: false };
  const writes = [];
  Object.assign(repo, {
    pendingStorageWrite: Promise.resolve(), cachedPreferences: { downloads: before },
    normalizeDownloadSettings: value => value,
    mergeCachedPreferences(value) { this.cachedPreferences = value; },
    notifyChanged() {},
    storageAdapter: { async writeDownloadSettings(value) { writes.push(value); } }
  });
  await Promise.all([
    repo.updateDownloadSettings({ ...before, customLocationUri: newUri, customLocationLabel: 'New' }),
    repo.updateDownloadSettings({ ...before, askBeforeDownload: false }),
    repo.updateDownloadSettings({ ...before, allowCellularDownloads: true })
  ]);
  assert.equal(writes.at(-1).customLocationUri, newUri);
  assert.equal(writes.at(-1).askBeforeDownload, false);
  assert.equal(writes.at(-1).allowCellularDownloads, true);
  repo.storageAdapter.writeDownloadSettings = async () => { throw Error('disk'); };
  await assert.rejects(repo.updateDownloadSettings(before), /disk/);
  assert.equal(repo.cachedPreferences.downloads.customLocationUri, newUri);
});
