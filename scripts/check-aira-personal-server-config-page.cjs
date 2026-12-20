const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { test } = require('node:test');
const vm = require('node:vm');
const ts = require('./lib/deveco-typescript.cjs');

const file = path.join(__dirname, '../AiraBrowser/entry/src/main/ets/app/pages/SyncPersonalServerConfigPage.ets');
const source = fs.readFileSync(file, 'utf8');
// Execute the page actions without the native ArkUI layout.
const methods = source.slice(source.indexOf('  private canPair()'));
const code = ts.transpileModule('class Page {\n' + methods + '\nnew Page()', {
  compilerOptions: { target: ts.ScriptTarget.ES2021 }
}).outputText;
const config = { baseUrl: 'https://sync.example', deviceName: 'Phone', instanceId: 'server', deviceToken: 'test' };

function fixture(coordinator) {
  const dialogs = [];
  let refreshes = 0;
  const page = vm.runInNewContext(code, {
    sharedSyncExperienceCoordinator: coordinator,
    createDefaultAiraPersonalServerConfig: () => ({ baseUrl: '', deviceName: '', instanceId: '', deviceToken: '' }),
    showCenteredAlertDialog: dialog => dialogs.push(dialog),
    resolveAppResourceText: key => key,
    $r: key => key
  });
  Object.assign(page, {
    baseUrl: config.baseUrl, deviceName: config.deviceName, pairingCode: 'one-time',
    isBusy: false, isConfigured: false, activateExperienceAfterPair: true,
    refreshSignal: { bump: () => ++refreshes }
  });
  return { page, dialogs, refreshes: () => refreshes };
}

test('pairing is reflected before activation and retained when activation fails', async () => {
  const events = [];
  const { page, dialogs, refreshes } = fixture({
    async pairPersonalServer(...args) {
      events.push(args);
      return config;
    },
    async completeConfiguredGoal(kind) {
      events.push([kind, page.pairingCode, page.isConfigured, page.instanceId]);
      return { type: 'failed', title: 'activation failed', message: 'retry sync' };
    }
  });
  await page.pairAndPersist();
  assert.deepEqual(events, [[config.baseUrl, 'one-time', 'Phone'], ['self_hosted', '', true, 'server']]);
  assert.equal(page.isConfigured, true);
  assert.equal(page.canPair(), false);
  assert.equal(refreshes(), 1);
  assert.equal(dialogs[0].message, 'retry sync');
});

test('managing an existing pairing does not activate a new sync goal', async () => {
  const { page, refreshes } = fixture({ pairPersonalServer: async () => config });
  page.activateExperienceAfterPair = false;
  await page.pairAndPersist();
  assert.equal(page.pairingCode, '');
  assert.equal(page.instanceId, 'server');
  assert.equal(page.statusText, 'app.string.settings_sync_self_host_status_connected');
  assert.equal(refreshes(), 1);
});

test('rejected replacement keeps the original instance and never starts activation', async () => {
  const { page, dialogs, refreshes } = fixture({
    async pairPersonalServer() { throw new Error('disconnect first'); }
  });
  page.applyConfig(config);
  page.baseUrl = 'https://other.example';
  await page.pairAndPersist();
  assert.equal(page.instanceId, 'server');
  assert.equal(page.isConfigured, true);
  assert.equal(refreshes(), 0);
  assert.equal(dialogs[0].message, 'disconnect first');
});

test('an activation exception is distinct from failure to pair', async () => {
  const { page, dialogs, refreshes } = fixture({
    pairPersonalServer: async () => config,
    async completeConfiguredGoal() { throw new Error('interrupted'); }
  });
  await page.pairAndPersist();
  assert.equal(page.pairingCode, '');
  assert.equal(page.isConfigured, true);
  assert.equal(refreshes(), 1);
  assert.equal(dialogs[0].title, 'app.string.settings_sync_open_incomplete');
});

test('disconnect waits for the coordinator and retains the old pairing on failure', async () => {
  let calls = 0;
  const { page, refreshes } = fixture({
    async disconnectPersonalServer() {
      if (++calls === 1) throw new Error('busy');
    }
  });
  page.applyConfig(config);
  page.disconnect();
  page.disconnect();
  await new Promise(setImmediate);
  assert.equal(calls, 1);
  assert.equal(page.isConfigured, true);
  assert.equal(refreshes(), 0);
  page.disconnect();
  await new Promise(setImmediate);
  assert.equal(page.isConfigured, false);
  assert.equal(refreshes(), 1);
});

test('a cleanup warning stays visible after the paired instance is removed', async () => {
  const { page, dialogs, refreshes } = fixture({ disconnectPersonalServer: async () => 'cleanup pending' });
  page.applyConfig(config);
  page.disconnect();
  await new Promise(setImmediate);
  assert.equal(page.isConfigured, false);
  assert.equal(refreshes(), 1);
  assert.equal(dialogs[0].message, 'cleanup pending');
});
