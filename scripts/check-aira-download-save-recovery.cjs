#!/usr/bin/env node
'use strict';

// Use real engine transitions, repository clones and on-disk record conversion.
// The filesystem adapter is gated so tests can restart at individual save steps.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const test = require('node:test');
const ts = require('./lib/deveco-typescript.cjs');
const root = path.resolve(__dirname, '../AiraBrowser/entry/src/main/ets');
const modules = new Map();
const unused = new Proxy({}, { get: () => class {} });
function load(file) {
  if (modules.has(file)) return modules.get(file);
  const exports = {};
  const code = ts.transpileModule(fs.readFileSync(file, 'utf8'), {
    compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 }
  }).outputText;
  vm.runInNewContext(code, {
    exports, $r: value => value,
    require(id) {
      if (id === '@kit.PerformanceAnalysisKit') return { hilog: { info() {}, warn() {}, error() {} } };
      if (id.endsWith('/BrowserModels')) return {
        normalizeBrowserSessionPrivacyMode: value => value, normalizeBrowserDataScope: value => value,
        normalizeBrowserProfileId: value => value
      };
      if (id.endsWith('/AppResourceText')) return { resolveAppResourceText: value => value };
      if (id.endsWith('/RuntimeDiagnosticModels')) return { bucketRuntimeDiagnosticDuration: () => '' };
      if (id.endsWith('/DownloadDirectTargetService')) return { DownloadDirectTargetService: class {
        async restoreAccess(files, folder) { files.restored.push(folder); }
        async wasMoved() { return true; }
        async removePart() { return 'missing'; }
      } };
      if (id.endsWith('/DownloadLocationDirectoryService')) return {
        DownloadLocationDirectoryService: class { retainTaskFolder() {} finishTaskFolder() {} },
        resolveCustomDownloadDirectory: settings => settings.custom,
        buildDownloadDirectoryLocationLabel: uri => uri.split('/').slice(-2).join('/')
      };
      if (/\/(DownloadV2(Types|TaskEntity|SegmentTypes|StateMachine|Engine|Repository|RecordStore)|DownloadTargetResolutionService)$/.test(id)) {
        return load(path.resolve(path.dirname(file), id + '.ets'));
      }
      return unused;
    }
  }, { filename: file });
  modules.set(file, exports);
  return exports;
}
const { DownloadV2Service } = load(root + '/services/downloadv2/DownloadV2Service.ets');
const { createDownloadV2TaskEntity } = load(root + '/domain/downloadv2/DownloadV2TaskEntity.ets');
const { ArkDownloadV2RecordStore } = load(root + '/data/downloadv2/DownloadV2RecordStore.ets');
const { InMemoryDownloadV2Repository } = load(root + '/data/downloadv2/DownloadV2Repository.ets');
const store = new ArkDownloadV2RecordStore();
const bytes = 11564923858;
const guid = 'test-ipsw';
const name = 'device.ipsw';
const url = 'https://example.invalid/' + name;
const source = '/cache/' + name;
const folder = 'file://docs/storage/Users/currentUser/Download/Aira';
const uri = folder + '/' + name;
const display = 'Download/Aira/' + name;
const target = { exportTargetUri: uri, exportTargetDisplayPath: display, exportTargetBytes: bytes };
function task(status, extra = {}, privateSession = false) {
  return createDownloadV2TaskEntity({
    guid, status, suggestedFileName: name, windowId: 'window', profileId: 'default',
    privacyMode: privateSession ? 'private' : 'regular', dataScope: privateSession ? 'session_ephemeral' : 'persistent',
    request: { url, method: 'GET' }, progress: { totalBytes: bytes, receivedBytes: status === 'completed' ? bytes : 0 },
    persistence: { downloadDriver: 'libcurl', tempFilePath: source, partialFilePath: source, expectedTotalBytes: bytes, ...extra }
  });
}
function roundTrip(record) {
  const result = store.parseRecords(JSON.stringify([store.toPersistedRecord(record)]));
  assert.equal(result.valid, true);
  assert.equal(result.records.length, 1);
  return result.records[0];
}
function fixture(record, options = {}) {
  const repo = new InMemoryDownloadV2Repository();
  repo.upsert(record);
  const states = [], errors = [], info = [], copies = [], deletes = [], checks = [], flushes = [];
  const files = () => repo.findOne({ guid }).persistence;
  repo.flushPersistence = async () => { if (repo.exists({ guid })) flushes.push(roundTrip(repo.findOne({ guid })).persistence); };
  const adapter = {
    restored: [],
    async getFileSize(path) { assert.equal(path, source); return options.sourceSize ?? bytes; },
    sanitizeFileName: value => value,
    async persistToDirectory(path, fileName, destination, label, checkpoint) {
      copies.push([path, fileName, destination]);
      await checkpoint(destination + '/' + fileName, label + '/' + fileName, bytes);
      return { isExported: true, status: 'exported', finalFileUri: destination + '/' + fileName,
        finalDisplayPath: label + '/' + fileName, destinationLabel: label };
    },
    async persistToSystemDownloads(path, fileName, checkpoint) {
      copies.push([path, fileName]);
      await checkpoint(uri, display, options.size ?? bytes);
      if (options.wait) await options.wait;
      if (options.fail) return { isExported: false, status: 'failed' };
      return { isExported: true, status: 'exported', finalFileUri: uri, finalDisplayPath: display, destinationLabel: 'Aira' };
    },
    async isCompleteExport(path, expected) { checks.push([path, expected]); return options.match === true; },
    async movePublicDocumentToTrash(path) { deletes.push([path]); return 'deleted'; },
    async deleteLocalPath(path) { deletes.push([path, flushes.at(-1)?.finalFileUri]); return 'deleted'; }
  };
  const policy = { resolveSavePolicy: boundary => ({
    settings: { custom: options.custom }, isPrivateSession: boundary.privacyMode === 'private',
    reason: boundary.privacyMode === 'private' ? (options.privateExport ? 'private_prompt_for_location' :
      'private_session_temp_only') : 'default_location'
  }) };
  const service = new DownloadV2Service(undefined, { setCallbacks() {} }, repo, {}, adapter, policy,
    { resolveFileName: () => name }, undefined, {}, undefined, {}, { startMonitoring() {} });
  service.scheduleNextQueuedDownloads = async () => {};
  service.setCallbacks({ onTaskChanged: task => states.push(task.persistence.exportState),
    onError: value => errors.push(value), onInfo: value => info.push(value) });
  service.engine.setObserver(service.buildEngineObserver());
  const finish = (snapshot = {}) => service.syncTaskFromPlatformEvent({ type: 'finished', snapshot: {
    guid, url, suggestedFileName: name, method: 'GET', state: 'COMPLETED', downloadDriver: 'libcurl',
    receivedBytes: bytes, totalBytes: bytes, currentSpeed: 0, ...snapshot
  } });
  const job = () => service.exportsInFlight.get(guid);
  return { service, files, finish, job, states, errors, info, copies, deletes, checks, flushes, restored: adapter.restored };
}

test('first terminal snapshot stays saving until the URI is confirmed, duplicates join the same job', async () => {
  let release;
  const h = fixture(task('running'), { wait: new Promise(resolve => { release = resolve; }) });
  assert.equal(h.finish(), true);
  assert.equal(h.states[0], 'saving');
  assert.equal(h.finish(), true);
  assert.equal(h.service.exportCompletedTaskToSystemDownloads(guid), h.job());
  await new Promise(resolve => setImmediate(resolve));
  assert.equal(h.files().exportTargetBytes, bytes);
  assert.equal(h.flushes.at(-1).exportTargetUri, uri);
  assert.equal(h.service.removeTaskRecord(guid), false);
  assert.equal(h.service.removeTaskRecord(guid, true), false);
  assert.equal((await h.service.deleteCompletedFileAndRemoveTaskRecord(guid)).recordRemoved, false);
  assert.deepEqual([h.info, h.deletes], [[], []]);
  release();
  assert.equal(await h.job(), true);
  h.finish();
  assert.equal(h.files().exportState, 'saved');
  assert.equal(h.files().finalDisplayPath, display);
  assert.equal(h.files().tempFilePath, undefined);
  assert.equal(h.files().exportTargetUri, undefined);
  assert.deepEqual(h.copies, [[source, name]]);
  assert.deepEqual(h.deletes, [[source, uri]]);
  assert.equal(h.info.length, 1);
});

test('a source truncated between verification and copy is rejected at the save checkpoint', async () => {
  for (const size of [0, bytes >>> 0, bytes - 1]) {
    const h = fixture(task('running'), { size });
    h.finish();
    assert.equal(await h.job(), false);
    assert.equal(h.files().exportState, 'failed');
    assert.equal(h.files().tempFilePath, source);
    assert.equal(h.files().finalFileUri, undefined);
    assert.deepEqual(h.deletes, []);
  }
});

test('metadata rejects empty, short, oversized or 32-bit truncated files before export or private success', async () => {
  for (const driver of ['arkweb', 'libcurl']) {
    for (const privateSession of [true, false]) {
      for (const sourceSize of [0, bytes >>> 0, bytes - 1, bytes + 1]) {
        const h = fixture(task('running', { expectedTotalBytes: undefined, downloadDriver: driver }, privateSession),
          { sourceSize });
        h.finish({ downloadDriver: driver });
        assert.equal(await h.job(), false);
        const failed = h.service.findTask(guid);
        assert.equal(failed.status, 'failed');
        assert.equal(failed.timing.completedAt, undefined);
        assert.equal(failed.failure.retriable, true);
        assert.equal(failed.persistence.finalFileUri, undefined);
        assert.deepEqual(h.errors, ['app.string.download_response_size_mismatch']);
        assert.deepEqual([h.info, h.copies, h.deletes], [[], [], []]);
      }
    }
  }
});

test('unknown total uses the final received count, never a progress peak or HLS estimate', async () => {
  for (const driver of ['arkweb', 'libcurl']) {
    for (const sourceSize of [bytes, bytes - 1]) {
      const record = task('running', { expectedTotalBytes: undefined, downloadDriver: driver });
      record.progress.totalBytes = -1;
      record.progress.receivedBytes = bytes + 10;
      const h = fixture(record, { sourceSize });
      h.finish({ downloadDriver: driver, totalBytes: -1, estimatedTotalBytes: bytes + 1 });
      assert.equal(await h.job(), sourceSize === bytes);
      assert.equal(h.copies.length, +(sourceSize === bytes));
    }
  }
});

test('without either counter, require a nonempty stable file and never guess from an estimate', async () => {
  for (const [sourceSize, size, saved] of [[bytes, bytes, true], [bytes, bytes - 1, false], [0, 0, false]]) {
    const h = fixture(task('running', { expectedTotalBytes: undefined }), { sourceSize, size });
    h.finish({ totalBytes: 0, receivedBytes: 0, estimatedTotalBytes: bytes + 1 });
    assert.equal(await h.job(), saved);
    assert.equal(h.info.length, +saved);
    assert.equal(h.deletes.length, +saved);
  }
});

test('a stale target checkpoint cannot certify a shorter file, and a verified direct move needs no source', async () => {
  const stale = fixture(roundTrip(task('completed', { exportState: 'saving', ...target,
    expectedTotalBytes: undefined, exportTargetBytes: bytes - 1 })), { match: true, sourceSize: bytes - 1 });
  await stale.service.initialize();
  assert.equal(await stale.job(), false);
  assert.equal(stale.service.findTask(guid).status, 'failed');
  assert.deepEqual([stale.checks, stale.copies, stale.deletes], [[], [], []]);
  const moved = fixture(roundTrip(task('completed', { exportState: 'saving', ...target,
    downloadDriver: 'arkweb', directFolderUri: folder })), { match: true, sourceSize: -1 });
  await moved.service.initialize();
  assert.equal(await moved.job(), true);
  assert.equal(moved.files().finalFileUri, uri);
  assert.deepEqual(moved.copies, []);
});

test('failed save preserves the source, retry saves locally, and no success is reported early', async () => {
  const options = { fail: true };
  const h = fixture(task('running'), options);
  h.finish();
  assert.equal(await h.job(), false);
  assert.equal(h.files().exportState, 'failed');
  assert.equal(h.files().tempFilePath, source);
  assert.equal(h.files().exportTargetUri, undefined);
  assert.equal(h.info.length, 0);
  assert.equal(h.errors.length, 1);
  assert.equal(h.deletes.length, 0);
  options.fail = false;
  assert.equal(await h.service.exportCompletedTaskToSystemDownloads(guid), true);
  assert.deepEqual(h.copies, [[source, name], [source, name]]);
  assert.equal(h.files().exportState, 'saved');
});
for (const match of [true, false]) {
  test('startup after interrupted save with ' + (match ? 'complete' : 'incomplete') + ' target', async () => {
    const restored = roundTrip(task('completed', { exportState: 'saving', ...target }));
    assert.equal(restored.persistence.expectedTotalBytes, bytes);
    const h = fixture(restored, { match });
    await h.service.initialize();
    await h.job();
    assert.deepEqual(h.restored, [folder]);
    assert.deepEqual(h.checks, [[uri, bytes]]);
    assert.equal(h.copies.length, match ? 0 : 1);
    assert.equal(h.files().finalFileUri, uri);
    assert.deepEqual(h.deletes, [[source, uri]]);
    assert.equal(h.info.length, 0);
  });
}
test('direct path and checkpoint survive storage and repository clones', () => {
  const h = fixture(roundTrip(task('completed', { downloadDriver: 'arkweb', directFolderUri: folder,
    exportState: 'saving', ...target })));
  for (const [key, value] of Object.entries({ directFolderUri: folder, exportState: 'saving', ...target })) {
    assert.equal(h.files()[key], value);
  }
});
test('deleting a failed direct save cannot claim a same-name file from an inconsistent checkpoint', async () => {
  for (const size of [bytes, bytes - 1]) {
    const h = fixture(roundTrip(task('completed', { downloadDriver: 'arkweb', directFolderUri: folder,
      expectedTotalBytes: undefined, exportState: 'failed', ...target, exportTargetBytes: size })), { match: true });
    const result = await h.service.deleteCompletedFileAndRemoveTaskRecord(guid);
    assert.equal(result.recordRemoved, size === bytes);
    assert.equal(result.fileStatus, size === bytes ? 'deleted' : 'failed');
    assert.deepEqual(h.deletes, size === bytes ? [[uri]] : []);
  }
});
test('old unexported tasks are recoverable only on demand', async () => {
  const h = fixture(roundTrip(task('completed')));
  await h.service.initialize();
  assert.equal(h.copies.length, 0);
  assert.equal(await h.service.exportCompletedTaskToSystemDownloads(guid), true);
  assert.deepEqual(h.copies, [[source, name]]);
});
test('system or custom location chosen before a restart wins over later changes to preferences', async () => {
  const original = folder + '/Initial';
  const custom = { uri: folder + '/Changed', label: 'Changed' };
  for (const requestedFolderUri of [original, '', undefined]) {
    const h = fixture(roundTrip(task('completed', { exportState: 'saving', requestedFolderUri })), { custom });
    await h.service.initialize();
    await h.job();
    const expected = requestedFolderUri === undefined ? custom.uri : requestedFolderUri;
    assert.deepEqual(h.copies, [expected ? [source, name, expected] : [source, name]]);
    assert.equal(h.files().finalFileUri, (expected || folder) + '/' + name);
  }
});
test('session-only downloads never go to a public folder', async () => {
  const h = fixture(task('running', {}, true));
  h.finish();
  await h.job();
  assert.equal(h.files().exportState, 'local_only');
  assert.equal(await h.service.exportCompletedTaskToSystemDownloads(guid), false);
  assert.equal(h.files().tempFilePath, source);
  assert.equal(h.copies.length, 0);
});
test('closing an ephemeral session during a save removes its record and suppresses late messages', async () => {
  let release;
  const h = fixture(task('running', {}, true), {
    privateExport: true, wait: new Promise(resolve => { release = resolve; })
  });
  h.finish();
  await new Promise(resolve => setImmediate(resolve));
  assert.equal(h.copies.length, 1);
  assert.equal(h.service.removeTaskRecord(guid), false);
  assert.equal(h.service.removeTaskRecord(guid, true), true);
  release();
  assert.equal(await h.job(), false);
  assert.equal(h.service.findTask(guid), undefined);
  assert.deepEqual([h.info, h.errors], [[], []]);
});
