#!/usr/bin/env node
'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const { test } = require('node:test');
const ts = require('./lib/deveco-typescript.cjs');
const root = path.resolve(__dirname, '../AiraBrowser/entry/src/main/ets');
const strings = JSON.parse(fs.readFileSync(path.join(root, '../resources/base/element/string.json'))).string;
const text = key => strings.find(entry => 'app.string.' + entry.name === key)?.value ?? key;
const cache = new Map();
function load(name) {
  if (cache.has(name)) return cache.get(name);
  const fileName = path.join(root, name + '.ets');
  const code = ts.transpileModule(fs.readFileSync(fileName, 'utf8'), {
    fileName, reportDiagnostics: true,
    compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020, experimentalDecorators: true }
  });
  assert.equal(code.diagnostics.length, 0, fileName);
  const exports = {};
  cache.set(name, exports);
  vm.runInNewContext(code.outputText, {
    exports, Observed: target => target, $r: key => key,
    require(id) {
      if (id.endsWith('/AppResourceText')) return { resolveAppResourceText: text };
      if (id.endsWith('/RecentlyClosedRecordTimeViewModel')) {
        return { RecentlyClosedRecordTimeViewModel: class { formatClosedTime() { return '10:00'; } } };
      }
      const next = path.join(path.dirname(name), id);
      if (/^(core\/download|domain\/download(v2)?|common\/models)\//.test(next)) return load(next);
      return {};
    }
  }, { filename: fileName });
  return exports;
}

const { DownloadManagerViewModel } = load('core/download/DownloadManagerViewModel');
const { DownloadRecentRecordsViewModel } = load('core/download/DownloadRecentRecordsViewModel');
const { DownloadToolbarIndicatorViewModel } = load('core/download/DownloadToolbarIndicatorViewModel');
const { canSelectDownloadTask } = load('core/download/DownloadSelectionViewModel');
const { DownloadQueryService } = load('core/download/DownloadQueryService');
const { DownloadRuntimeService } = load('services/download/DownloadRuntimeService');
const { createDownloadV2TaskEntity } = load('domain/downloadv2/DownloadV2TaskEntity');
const regular = { windowId: 'window', profileId: 'profile-main', privacyMode: 'regular', dataScope: 'profile_persistent' };
const privateWindow = { ...regular, privacyMode: 'private', dataScope: 'session_ephemeral' };
const bytes = 8 * 1024 ** 3 + 11;
const task = (guid, persistence, boundary = regular) => createDownloadV2TaskEntity({
  guid, ...boundary, status: 'completed', suggestedFileName: guid + '.ipsw',
  request: { url: 'https://example.test/' + guid, method: 'GET' },
  progress: { receivedBytes: bytes, totalBytes: bytes }, persistence
});
function fixture(tasks) {
  const retries = [];
  const runtime = Object.assign(Object.create(DownloadRuntimeService.prototype), {
    queryService: new DownloadQueryService(),
    downloadPolicyService: {
      canReadSessionTasks: () => true, canWriteSessionTasks: () => true, canExportFile: () => true,
      resolveSavePolicy: boundary => ({ reason: boundary.privacyMode === 'private' ?
        'private_session_temp_only' : 'default_location' })
    },
    downloadV2Service: {
      listTasks: () => tasks, findTask: guid => tasks.find(t => t.guid === guid),
      exportCompletedTaskToSystemDownloads: async guid => { retries.push(guid); return true; }
    }
  });
  const groups = (boundary = regular) => new DownloadManagerViewModel()
    .buildManagementListStateSnapshot(runtime, boundary).groups;
  const recent = item => new DownloadRecentRecordsViewModel().resolve([item],
    { viewportHeightVp: 800, reservedTopVp: 50, now: Date.now() }).records[0];
  return { runtime, groups, recent, retries };
}

test('saving an 8 GiB transfer blocks stale menu, selection, deletion and sharing requests', async () => {
  const copy = task('copy', { exportState: 'saving', tempFilePath: '/sandbox/copy' });
  const { groups, runtime, recent, retries } = fixture([copy]);
  const [active, done] = groups();
  assert.equal(active.count, 1);
  assert.equal(done.count, 0);
  const row = active.rows[0];
  assert.equal(row.statusText, '正在保存到系统目录');
  assert.equal(row.primaryAction, undefined);
  assert.equal(row.menuActions.length, 0);
  assert.equal(canSelectDownloadTask(row.status, row.exportState), false);
  const popup = recent(copy);
  assert.equal(popup.subtitle, row.statusText);
  assert.equal(popup.canOpenFile, false);
  assert.equal(popup.leadingHoverAction + popup.trailingHoverAction, '');
  const ring = new DownloadToolbarIndicatorViewModel().buildState([copy]);
  assert.ok(ring.visible && !ring.progressKnown);
  assert.equal(runtime.removeTaskRecordForBoundary('copy', regular), false);
  assert.equal((await runtime.deleteCompletedFileAndRemoveRecordForBoundary('copy', regular)).recordRemoved, false);
  assert.equal((await runtime.shareFilesForBoundary(['copy'], regular, () => true)).success, false);
  assert.equal(await runtime.saveTaskToSystemDownloadsForBoundary('copy', regular), false);
  assert.equal(retries.length, 0);
});

test('a retained row follows a local retry through saving to the actual public destination', async () => {
  const file = task('restore', { tempFilePath: '/sandbox/restore' });
  const { groups, runtime, recent, retries } = fixture([file]);
  const row = groups()[0].rows[0];
  assert.equal(row.statusText, '保存失败');
  assert.equal(row.primaryActionLabel, '重试保存');
  assert.equal(row.primaryAction, 'save_to_system');
  assert.equal(recent(file).leadingHoverAction, row.primaryAction);
  assert.equal(canSelectDownloadTask(row.status, row.exportState), false);
  assert.equal(await runtime.saveTaskToSystemDownloadsForBoundary(file.guid, regular), true);
  assert.deepEqual(retries, [file.guid]);
  file.persistence.exportState = 'saving';
  row.syncFromRow(groups()[0].rows[0]);
  assert.equal(row.exportState, 'saving');
  assert.equal(row.menuActions.length, 0);
  file.persistence = { finalFileUri: 'file://docs/Download/other/restore2.ipsw',
    finalDisplayPath: 'Download/other/restore2.ipsw' };
  const [active, done] = groups();
  assert.equal(active.count, 0);
  assert.equal(done.count, 1);
  row.syncFromRow(done.rows[0]);
  assert.equal(row.exportState, 'saved');
  assert.equal(row.statusText, file.persistence.finalDisplayPath);
  assert.equal(row.primaryAction, 'open_file');
  assert.ok(row.menuActions.some(item => item.action === 'open_location'));
  assert.equal(recent(file).subtitle, row.statusText);
  assert.equal(recent(file).leadingHoverAction, 'open_location');
});

test('missing files have no retry and private temporary paths stay out of the UI', () => {
  const missing = task('missing', { exportState: 'failed' });
  const local = task('local', { tempFilePath: '/private/local', finalDisplayPath: '/private/local' }, privateWindow);
  const { groups, recent } = fixture([missing, local]);
  assert.equal(groups()[0].rows[0].primaryAction, undefined);
  assert.equal(recent(missing).leadingHoverAction, '');
  const row = groups(privateWindow)[1].rows[0];
  assert.equal(row.statusText, '仅保存在应用内');
  assert.equal(recent(local).subtitle, row.statusText);
  assert.equal(recent(local).leadingHoverAction, '');
  assert.ok(!row.menuActions.some(item => ['save_to_system', 'open_location'].includes(item.action)));
});

// Exercise the same callbacks as the ArkUI rows, without requiring a device.
function component(name, methods, runtime, scope = {}) {
  const source = fs.readFileSync(path.join(root, 'app/components/browser', name + '.ets'), 'utf8');
  const body = methods.map(method => {
    const start = source.indexOf('  private ' + method + '(');
    assert.ok(start >= 0, method);
    return source.slice(start, source.indexOf('\n  }', start) + 4);
  }).join('\n');
  const code = ts.transpileModule('class Component { ' + body + ' } new Component()', {
    compilerOptions: { target: ts.ScriptTarget.ES2020 }
  });
  return vm.runInNewContext(code.outputText, {
    $r: key => key, resolveAppResourceText: text, sharedDownloadRuntimeService: runtime,
    canSelectDownloadTask, ...scope
  });
}

test('deleting a failed or private temporary file never promises recovery from the recycle bin', async () => {
  const failed = task('failed', { exportState: 'failed', tempFilePath: '/staging/file.part' });
  const local = task('private', { exportState: 'local_only', tempFilePath: '/sandbox/private' }, privateWindow);
  const saved = task('saved', { finalFileUri: 'file://docs/Download/file' });
  const { runtime } = fixture([failed, local, saved]);
  runtime.deleteCompletedFileAndRemoveRecordForBoundary = async () => ({ recordRemoved: true, fileStatus: 'deleted' });
  let dialog;
  let toast;
  const screen = component('BrowserDownloadManagementScreen', [
    'requestCompletedDelete', 'presentCompletedDeleteDialogIfNeeded', 'clearCompletedDeleteConfirmation',
    'async confirmDeleteCompletedTaskAndFile'
  ], runtime, { showCenteredAlertDialog: options => { dialog = options; } });
  const confirm = screen.confirmDeleteCompletedTaskAndFile.bind(screen);
  let deletion;
  screen.confirmDeleteCompletedTaskAndFile = (...args) => { deletion = confirm(...args); };
  screen.hideTaskLocally = screen.completeAsyncDownloadTaskAction = () => {};
  screen.showToast = message => { toast = message; };
  for (const item of [failed, local, saved]) {
    screen.getCurrentDownloadBoundary = () => item === local ? privateWindow : regular;
    screen.requestCompletedDelete(item.guid, 'task_only');
    assert.equal(dialog.message, text(item === saved ?
      'app.string.download_delete_task_message' : 'app.string.download_delete_local_task_message'));
    screen.requestCompletedDelete(item.guid, 'task_and_file');
    assert.match(dialog.message, item === saved ? /移入系统回收站/ : /永久删除/);
    toast = undefined;
    dialog.secondaryButton.action();
    await deletion;
    assert.equal(toast, text(item === saved ?
      'app.string.browser_ui_browser_download_management_screen_002' : 'app.string.download_deleted_local_file'));
  }
});

test('phone and desktop selections skip pending exports and saved rows remain locatable', () => {
  const { groups } = fixture([task('copy', { exportState: 'saving', tempFilePath: '/copy' }),
    task('retry', { tempFilePath: '/retry' }), task('ok', { finalFileUri: 'file://docs/ok' })]);
  const state = { groups: groups() };
  const screen = component('BrowserDownloadManagementScreen',
    ['collectSelectableRows', 'downloadRowKey', 'filterLocallyHiddenListState']);
  screen.resolveDesktopRows = screen.getRowsForGroup = () => state.groups.flatMap(group => group.rows);
  screen.isRowSelected = () => false;
  for (const mode of ['page', 'native_tab']) {
    screen.presentationMode = mode;
    assert.deepEqual(Array.from(screen.collectSelectableRows(), row => row.guid), ['ok']);
  }
  const row = state.groups[0].rows[0];
  assert.notEqual(screen.downloadRowKey(row), screen.downloadRowKey({ ...row, exportState: 'saved' }));
  screen.locallyHiddenGuids = ['gone', 'retry'];
  assert.deepEqual(Array.from(screen.filterLocallyHiddenListState(state).groups, group => group.count), [1, 1]);
  const source = fs.readFileSync(path.join(root, 'app/components/browser/BrowserDownloadManagementRow.ets'), 'utf8');
  assert.doesNotMatch(source, /menuAction\.action\s*!==\s*'open_location'/);
});

test('a reused recent row sends the current retry action with its original window boundary', async () => {
  const file = task('retry', { tempFilePath: '/retry' });
  const { runtime, recent, retries } = fixture([file]);
  const popup = component('BrowserLargeScreenDownloadPopover',
    ['applyRow', 'hoverAction', 'performAction', 'boundaryFor', 'resolveHoverLabel'], runtime);
  popup.row = {};
  popup.finishControl = promise => { popup.result = promise; };
  popup.applyRow(popup.row, recent(file));
  const action = popup.hoverAction(true);
  assert.equal(popup.resolveHoverLabel(action), '重试保存');
  popup.performAction(popup.row, action);
  assert.equal(await popup.result, true);
  assert.deepEqual(retries, ['retry']);
  file.persistence = { finalFileUri: 'file://docs/file', finalDisplayPath: 'Download/Aira/file' };
  popup.applyRow(popup.row, recent(file));
  assert.equal(popup.hoverAction(true), 'open_location');
  assert.equal(popup.row.subtitle, 'Download/Aira/file');
});
