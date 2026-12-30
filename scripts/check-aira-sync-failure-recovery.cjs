const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { test } = require('node:test');
const vm = require('node:vm');
const ts = require('./lib/deveco-typescript.cjs');

const root = path.resolve(__dirname, '../AiraBrowser/entry/src/main/ets/app/components/sync');
const hostSource = fs.readFileSync(path.join(root, 'SyncExperienceHost.ets'), 'utf8');
const dialogSource = fs.readFileSync(path.join(root, 'SyncExperienceLinesDialog.ets'), 'utf8');

// Exercise the host's actual dialog callbacks and the action buttons without an ArkUI device.
function fixture(privacyMode = 'regular') {
  const events = [];
  const buttons = [];
  const methods = hostSource.slice(hostSource.indexOf('  private renderOutcome('));
  const dialog = hostSource.slice(hostSource.indexOf('SyncExperienceLinesDialog({'),
    hostSource.indexOf('\n    }),', hostSource.indexOf('SyncExperienceLinesDialog({')) + 7);
  const start = dialogSource.indexOf('Column({ space: 8 }) {') + 'Column({ space: 8 }) {'.length;
  const actions = dialogSource.slice(start, dialogSource.indexOf('\n      }\n      .width', start));
  const code = ts.transpileModule(`
    class Host {
      renderButtons() {
        const $outcomeDialogTitle = this.outcomeDialogTitle;
        const $outcomeDialogLines = this.outcomeDialogLines;
        const $outcomeDialogActionKind = this.outcomeDialogActionKind;
        const props = ${dialog};
        (function () { ${actions} }).call(props);
      }
      ${methods}
    Host;
  `, { compilerOptions: { target: ts.ScriptTarget.ES2020 } }).outputText;
  const Host = vm.runInNewContext(code, {
    $r: name => name.replace('app.string.', ''),
    DialogButtonDirection: { VERTICAL: 1 },
    showCenteredAlertDialog: options => buttons.push(...options.buttons.map(b => ({ label: b.value, onAction: b.action }))),
    SyncExperienceLinesDialog: props => props,
    BrowserSheetActionButton: props => buttons.push(props)
  });
  const host = Object.assign(new Host(), {
    boundary: { privacyMode, dataScope: 'profile_persistent' },
    state: { hasActiveProvider: false, goalOptions: [] },
    syncNow: () => events.push('retry'),
    outcomeLinesDialogController: { open: () => host.renderButtons(), close: () => events.push('close') },
    navigationCoordinator: {
      openSyncPersonalServerConfig(boundary, activate = false) {
        events.push([boundary.privacyMode, boundary.dataScope, activate]);
      }
    }
  });
  return { host, events, buttons };
}

const failure = { type: 'failed', remoteKind: 'self_hosted', title: 'failed', message: 'credentials rejected' };
const pair = 'settings_sync_self_host_pair_again';
const retry = 'settings_sync_retry_sync';
const change = 'settings_sync_change_method';
const dismiss = 'settings_pro_got_it';

test('a failed switch with saved credentials can re-pair without activating the server', () => {
  const { host, events, buttons } = fixture();
  host.renderOutcome(failure);
  assert.deepEqual(buttons.map(b => b.label), [pair, change, dismiss]);
  assert.deepEqual(events, []);
  buttons[0].onAction();
  assert.deepEqual(events, ['close', ['regular', 'profile_persistent', false]]);
});

test('multi-domain sync failures preserve details and support both retry and re-pair', () => {
  const lines = ['bookmarks', 'history'];
  for (const [index, action] of [[0, 'retry'], [1, ['regular', 'profile_persistent', false]], [2, null]]) {
    const { host, events, buttons } = fixture();
    host.renderOutcome({ ...failure, messageLines: lines, retryAction: 'sync', bookmarkDiagnostics: 'details' });
    assert.equal(host.outcomeDialogLines, lines);
    assert.equal(host.outcomeBookmarkDiagnostics, 'details');
    assert.deepEqual(buttons.map(b => b.label), [retry, pair, dismiss]);
    buttons[index].onAction();
    assert.deepEqual(events, action ? ['close', action] : ['close']);
  }
});

test('a manual sync exception without a provider uses only the selected provider', () => {
  for (const isSelected of [false, true]) {
    const { host, buttons } = fixture();
    host.state = { hasActiveProvider: true, goalOptions: [{ id: 'self_hosted', isSelected }] };
    host.renderOutcome({ ...failure, remoteKind: undefined, retryAction: 'sync' });
    assert.equal(buttons.some(b => b.label === pair), isSelected);
    assert.equal(buttons[0].label, retry);
  }
});

test('other providers, private sessions and mandatory updates keep their own recovery actions', () => {
  for (const [privacyMode, outcome] of [
    ['regular', { ...failure, remoteKind: 'webdav' }],
    ['private', failure],
    ['regular', { ...failure, bookmarkFailure: { code: 'BKM-PROTOCOL-UPDATE-001' } }]
  ]) {
    const { host, buttons } = fixture(privacyMode);
    host.renderOutcome(outcome);
    assert.ok(buttons.some(b => b.label === change));
    assert.ok(!buttons.some(b => b.label === pair));
  }
});
