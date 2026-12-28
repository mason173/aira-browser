#!/usr/bin/env node
'use strict';
// Run the real export state and notification service against a controlled HarmonyOS boundary.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const { test } = require('node:test');
const ts = require('./lib/deveco-typescript.cjs');
const root = path.resolve(__dirname, '../AiraBrowser/entry/src/main/ets');
const tick = () => new Promise(resolve => setImmediate(resolve));
const savingTitle = 'app.string.download_export_saving';
const completeTitle = 'app.string.download_status_complete';
const exportFailureTitle = 'app.string.download_export_failed_short';

function load(relative, dependencies = {}) {
  const filename = path.join(root, relative + '.ets');
  const source = ts.transpileModule(fs.readFileSync(filename, 'utf8'), {
    fileName: filename, reportDiagnostics: true,
    compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 }
  });
  assert.equal(source.diagnostics?.length ?? 0, 0, filename);
  const exports = {};
  vm.runInNewContext(source.outputText, {
    exports, Date: { now: () => 1234 }, $r: id => id,
    require(id) {
      if (Object.hasOwn(dependencies, id)) return dependencies[id];
      if (id.startsWith('.')) return load(path.join(path.dirname(relative), id), dependencies);
      throw Error('Unexpected dependency ' + id);
    }
  }, { filename });
  return exports;
}

const progressModule = load('domain/downloadv2/DownloadV2Progress');
const exportModule = load('domain/downloadv2/DownloadV2ExportState');
function fixture({ proxy = true, enabled = true } = {}) {
  const notices = [], starts = [], stops = [], canceled = [];
  const context = { abilityInfo: { bundleName: 'org.aira.test', name: 'test' } };
  const wantAgent = {
    OperationType: { START_ABILITY: 1 }, WantAgentFlags: { UPDATE_PRESENT_FLAG: 1 },
    getWantAgent: async () => ({})
  };
  const backgroundTaskManager = {
    async startBackgroundRunning(_, modes) {
      starts.push(Array.from(modes));
      if (!proxy) throw Error('not available');
      return { notificationId: 123, continuousTaskId: 17 };
    },
    async stopBackgroundRunning(_, id) { stops.push(id); }
  };
  const notificationManager = {
    SlotType: { LIVE_VIEW: 1, CONTENT_INFORMATION: 2 },
    ContentType: { NOTIFICATION_CONTENT_SYSTEM_LIVE_VIEW: 1, NOTIFICATION_CONTENT_BASIC_TEXT: 2 },
    isNotificationEnabled: async () => enabled, isNotificationEnabledSync: () => enabled,
    requestEnableNotification: async () => {}, isSupportTemplate: async () => true,
    publish: async request => notices.push(request), cancel: async id => canceled.push(id)
  };
  const { DownloadV2SystemNotificationService } = load('services/downloadv2/DownloadV2SystemNotificationService', {
    '../../domain/downloadv2/DownloadV2Progress': progressModule,
    '../../domain/downloadv2/DownloadV2ExportState': exportModule,
    '../../app/runtime/AppRuntimeContext': { AppRuntimeContext: {
      hasUIAbilityContext: () => true, getUIAbilityContext: () => context
    } },
    '../../core/resources/AppResourceText': { resolveAppResourceText: id => id },
    '@kit.AbilityKit': { wantAgent }, '@kit.BackgroundTasksKit': { backgroundTaskManager },
    '@kit.NotificationKit': { notificationManager }, '@kit.PerformanceAnalysisKit': { hilog: { info() {}, warn() {} } }
  });
  const service = new DownloadV2SystemNotificationService();
  return {
    service, starts, stops, notices, canceled, wantAgent, backgroundTaskManager,
    terminal: () => notices.filter(n => n.tapDismissed !== false),
    emit(stage, previousStatus, guid = 'a', privateMode = false, files) {
      const transfer = stage === 'running' || stage === 'download_failed';
      const status = transfer ? (stage === 'running' ? 'running' : 'failed') : 'completed';
      const size = 8 * 1024 ** 3;
      service.handleTaskChanged({
        guid, status, suggestedFileName: guid + '.ipsw', privacyMode: privateMode ? 'private' : 'normal',
        dataScope: privateMode ? 'session_ephemeral' : 'persistent',
        timing: { updatedAt: 1234 }, persistence: files ?? {
          tempFilePath: '/app/' + guid, exportState: transfer ? undefined : stage,
          finalFileUri: stage === 'saved' ? 'file://docs/Download/' + guid : undefined
        },
        progress: { receivedBytes: transfer ? size - 1 : size, totalBytes: size, speedBytesPerSecond: 0 }
      }, previousStatus);
    }
  };
}

test('99% transfer becomes saving immediately and stays protected until its one success notice', async () => {
  const h = fixture();
  h.emit('running', 'queued');
  await tick();
  assert.equal(h.notices[0].content.systemLiveView.progress.currentValue, 99);
  h.emit('saving', 'running');
  h.emit('saving', 'completed');
  await tick();
  assert.deepEqual(h.starts, [['dataTransfer']]);
  assert.deepEqual(h.stops, []);
  assert.equal(h.notices.length, 2);
  const saving = h.notices[1];
  assert.equal(saving.id, h.notices[0].id);
  assert.equal(saving.content.systemLiveView.title, savingTitle);
  assert.equal(saving.content.systemLiveView.additionalText, '8.0 GB');
  assert.equal(saving.template.data.title, savingTitle);
  assert.equal(h.terminal().length, 0);
  h.emit('saved', 'completed');
  h.emit('saved', 'completed');
  await tick();
  h.emit('saved', 'running');
  await tick();
  assert.deepEqual(h.terminal().map(n => n.content.normal.title), [completeTitle]);
  assert.deepEqual(h.stops, [17]);
});

test('restored save failure is distinct from a network error and successful retry replaces it', async () => {
  const h = fixture();
  h.emit('saved', 'completed', 'old');
  h.emit('failed', 'completed', 'old-error');
  h.emit('saving', 'completed');
  await tick();
  assert.equal(h.terminal().length, 0);
  assert.equal(h.starts.length, 1);
  h.emit('failed', 'completed');
  h.emit('failed', 'completed');
  await tick();
  assert.deepEqual(h.terminal().map(n => n.content.normal.title), [exportFailureTitle]);
  assert.deepEqual(h.stops, [17]);
  h.emit('saving', 'completed');
  await tick();
  h.emit('saved', 'completed');
  h.emit('download_failed', 'running', 'other');
  await tick();
  const results = h.terminal();
  assert.deepEqual(results.map(n => n.content.normal.title),
    [exportFailureTitle, completeTitle, 'app.string.download_status_failed']);
  assert.equal(results[0].id, results[1].id);
  assert.deepEqual(h.stops, [17, 17]);
});

test('one saved file cannot stop another export or concurrent transfer', async () => {
  const h = fixture();
  h.emit('saving', 'running');
  h.emit('running', 'queued', 'b');
  await tick();
  assert.equal(h.notices.at(-1).content.systemLiveView.additionalText, savingTitle);
  h.emit('saving', 'running', 'b');
  await tick();
  assert.equal(h.notices.at(-1).content.systemLiveView.title, savingTitle);
  h.emit('saved', 'completed');
  await tick();
  assert.equal(h.terminal().length, 1);
  assert.equal(h.notices.at(-1).content.systemLiveView.text, 'b.ipsw');
  assert.equal(h.stops.length, 0);
  h.service.handleTaskRemoved('b');
  await tick();
  assert.deepEqual(h.stops, [17]);
});

test('legacy rows need a final URI to announce success and startup never replays old results', async () => {
  const h = fixture();
  h.emit('completed', 'completed', 'old', false, { tempFilePath: '/app/old' });
  h.emit('completed', 'completed', 'old-saved', false, { finalFileUri: 'file://docs/Download/old' });
  await tick();
  assert.deepEqual(h.notices, []);
  h.emit('completed', 'running', 'missing', false, { tempFilePath: '/app/missing' });
  h.emit('completed', 'running', 'ok', false, { finalFileUri: 'file://docs/Download/ok' });
  await tick();
  assert.deepEqual(h.terminal().map(n => n.content.normal.title), [exportFailureTitle, completeTitle]);
});

test('private transfers and local-only results publish neither filenames nor outcomes', async () => {
  const h = fixture();
  for (const stage of ['running', 'saving', 'saved', 'failed', 'download_failed', 'local_only']) {
    h.emit(stage, 'running', 'private', true);
  }
  h.emit('local_only', 'running');
  h.service.handleTaskChanged({ guid: 'ephemeral', privacyMode: 'normal', dataScope: 'session_ephemeral',
    status: 'completed', persistence: { finalFileUri: 'file://docs/Download/secret' } }, 'running');
  await tick();
  assert.equal(h.notices.length, 0);
  assert.equal(h.starts.length, 0);
});

test('disabled notifications do not disable saving protection and a missing proxy falls back to basic text', async () => {
  for (const proxy of [true, false]) {
    const h = fixture({ proxy, enabled: !proxy });
    h.emit('saving', 'completed');
    await tick();
    assert.equal(h.starts.length, 1);
    if (proxy) assert.equal(h.notices.length, 0);
    else assert.equal(h.notices.at(-1).content.normal.title, savingTitle);
    h.emit('saved', 'completed');
    await tick();
    if (proxy) assert.deepEqual(h.stops, [17]);
    else assert.deepEqual(h.canceled, [h.notices[0].id]);
  }
});

test('late proxy and notification callbacks cannot revive obsolete tasks', async () => {
  const h = fixture();
  let start, finish;
  h.backgroundTaskManager.startBackgroundRunning = () => new Promise(done => { start = done; });
  h.emit('running', 'queued');
  await tick();
  h.emit('saving', 'running');
  start({ notificationId: 123, continuousTaskId: 17 });
  await tick();
  assert.deepEqual(h.notices.map(n => n.content.systemLiveView.title), [savingTitle]);
  h.wantAgent.getWantAgent = () => new Promise(done => { finish = done; });
  h.emit('failed', 'completed');
  await tick();
  h.service.handleTaskRemoved('a');
  finish({});
  await tick();
  assert.equal(h.terminal().length, 0);
  assert.deepEqual(h.stops, [17]);
});
