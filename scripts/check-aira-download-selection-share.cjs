#!/usr/bin/env node
'use strict';

// Run the actual selection callback, task-boundary checks and Share Kit adapter against a fake platform.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const { test } = require('node:test');
const ts = require('./lib/deveco-typescript.cjs');
const root = path.resolve(__dirname, '../AiraBrowser/entry/src/main/ets');
const read = file => fs.readFileSync(path.join(root, file + '.ets'), 'utf8');
const screen = read('app/components/browser/BrowserDownloadManagementScreen');
const runtime = read('services/download/DownloadRuntimeService');
const followup = read('services/download/DownloadFollowupService');
function methods(source, names) {
  return names.map(name => {
    const match = source.match(new RegExp('^  (?:private )?(?:async )?' + name + '\\([\\s\\S]*?^  \\}', 'm'));
    assert.ok(match, 'Missing method ' + name);
    return match[0];
  }).join('\n');
}
const code = ts.transpileModule([
  followup,
  'export class Runtime {',
  methods(runtime, ['shareFilesForBoundary', 'resolveV2FollowupTask', 'toFollowupTaskEntityFromV2']),
  '}',
  'export class Screen {',
  methods(screen, ['canShareSelectedRows', 'shareSelectedRows']),
  '}'
].join('\n'), {
  compilerOptions: { target: ts.ScriptTarget.ES2021, module: ts.ModuleKind.CommonJS }
}).outputText;
function createHost(ids) {
  const exports = {};
  const panels = [], checks = [], closed = [], messages = [];
  const boundary = { windowId: 'current' };
  const sharedDownloadRuntimeService = {};
  const fileIo = {
    OpenMode: { READ_ONLY: 1 },
    async open(uri, mode) {
      checks.push([uri, mode]);
      if (uri.endsWith('gone')) throw Error('missing');
      return { uri };
    },
    async close(file) { closed.push(file.uri); }
  };
  const systemShare = {
    SharedData: class {
      constructor(first) { this.records = [first]; }
      addRecord(record) { this.records.push(record); }
    },
    ShareController: class {
      constructor(data) { this.data = data; }
      async show() { panels.push(this.data.records); }
    },
    SelectionMode: { SINGLE: 1 }, SharePreviewMode: { DEFAULT: 1 }
  };
  vm.runInNewContext(code, {
    exports, sharedDownloadRuntimeService, $r: (key, arg) => [key, arg].join(' '),
    require() {
      return {
        fileIo, systemShare, resolveAppResourceText: text => text,
        AppRuntimeContext: { getUIAbilityContext: () => ({}) },
        uniformTypeDescriptor: { getUniformDataTypeByMIMEType: mime => mime, UniformDataType: { FILE_URI: 'file' } }
      };
    }
  });
  const adapter = new exports.DownloadFollowupService({ resolveUriFromLocalPath: file => 'file://local/' + file });
  const service = Object.assign(new exports.Runtime(), {
    downloadFollowupService: adapter,
    downloadPolicyService: { canReadSessionTasks: scope => scope === boundary },
    downloadV2Service: { findTask(id) {
      if (id === 'missing') return undefined;
      return {
        windowId: id === 'outside' ? 'other' : 'current', complete: id !== 'unfinished',
        suggestedFileName: id, request: {},
        persistence: id === 'local.png' ? { tempFilePath: id } : { finalFileUri: 'file://docs/' + id }
      };
    } },
    normalizeBoundary: value => value,
    isTaskInsideBoundary: (task, scope) => task.windowId === scope.windowId,
    allowsTaskFollowupAction: (task, action) => task.complete && action === 'share_file'
  });
  sharedDownloadRuntimeService.shareFilesForBoundary = service.shareFilesForBoundary.bind(service);
  const ui = Object.assign(new exports.Screen(), {
    pageActive: true, isSelectionMode: true, selectedGroup: 'completed', selectedGuids: ids,
    getCurrentDownloadBoundary: () => boundary, showToast: value => messages.push(value)
  });
  return { ui, panels, checks, closed, messages, systemShare };
}

test('both toolbars trigger one ordered share with a type per unique file', async () => {
  assert.equal(screen.match(/void this\.shareSelectedRows\(\)/g).length, 2);
  const h = createHost(['manual.pdf', 'local.png', 'manual.pdf']);
  const pending = h.ui.shareSelectedRows();
  assert.equal(h.ui.canShareSelectedRows(), false);
  await h.ui.shareSelectedRows();
  await pending;
  assert.equal(h.panels.length, 1);
  assert.deepEqual(h.panels[0].map(item => [item.uri, item.utd]),
    [['file://docs/manual.pdf', 'application/pdf'], ['file://local/local.png', 'image/png']]);
  assert.deepEqual(h.closed, ['file://docs/manual.pdf', 'file://local/local.png']);
  assert.equal(h.ui.canShareSelectedRows(), true);
});

test('empty or active selection, unreadable files and obsolete records never share a subset', async () => {
  const h = createHost([]);
  assert.equal(h.ui.canShareSelectedRows(), false);
  h.ui.selectedGroup = 'in_progress';
  h.ui.selectedGuids = ['unfinished'];
  assert.equal(h.ui.canShareSelectedRows(), false);
  for (const id of ['gone', 'outside', 'missing', 'unfinished']) {
    const mixed = createHost(['manual.pdf', id]);
    await mixed.ui.shareSelectedRows();
    assert.equal(mixed.panels.length, 0);
    assert.equal(mixed.messages.length, 1);
    assert.equal(mixed.ui.selectedGuids.length, 2);
    if (id !== 'gone') assert.equal(mixed.checks.length, 0);
  }
});

test('canceling the selection during a file check stops the pending share', async () => {
  const h = createHost(['manual.pdf', 'local.png']);
  const pending = h.ui.shareSelectedRows();
  h.ui.isSelectionMode = false;
  await pending;
  assert.deepEqual([h.panels.length, h.messages.length, h.ui.batchActionBusy], [0, 0, false]);
});

test('record limit and platform errors retain selection and release the busy state', async () => {
  const h = createHost(Array.from({ length: 501 }, (_, i) => i + '.pdf'));
  await h.ui.shareSelectedRows();
  assert.equal(h.panels.length, 0);
  assert.match(h.messages[0], /download_share_limit 500/);
  h.ui.selectedGuids = ['local.png'];
  h.systemShare.ShareController.prototype.show = async () => { throw Error('Unavailable'); };
  await h.ui.shareSelectedRows();
  assert.match(h.messages[1], /download_share_batch_failed/);
  assert.equal(h.ui.canShareSelectedRows(), true);
});
