#!/usr/bin/env node
'use strict';

// Exercise the real ArkWeb bridge, destination selection, export checks and conflict
// handling. Model the IPSW as one file identity with a size, without allocating it.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const { test } = require('node:test');
const ts = require('./lib/deveco-typescript.cjs');
const root = path.resolve(__dirname, '../AiraBrowser/entry/src/main/ets');
const bytes = 11564923858;
const name = 'iPhone14,8_27.3.1_24C101_Restore.ipsw';
const aira = 'file://docs/storage/Users/currentUser/Download/Aira';
const system = 'file://docs/storage/Users/currentUser/Download/org.aira.test';
const cache = '/data/storage/el2/base/cache';
const filePath = value => decodeURIComponent(value.replace(/^file:\/\/docs/, ''));
const fileUri = (folder, leaf) => folder + '/' + encodeURIComponent(leaf);
const modules = new Map();
const states = { PENDING: 1, IN_PROGRESS: 2, PAUSED: 3, COMPLETED: 4, INTERRUPTED: 5, CANCELED: 6 };

function load(relative, mocks) {
  const filename = path.join(root, relative + '.ets');
  if (!modules.has(filename)) {
    const result = ts.transpileModule(fs.readFileSync(filename, 'utf8'), {
      fileName: filename, reportDiagnostics: true,
      compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 }
    });
    assert.equal(result.diagnostics?.length ?? 0, 0, filename);
    modules.set(filename, new vm.Script(result.outputText, { filename }));
  }
  const exports = {};
  modules.get(filename).runInNewContext({
    exports, canIUse: () => true, $r: key => key,
    require(id) {
      if (Object.hasOwn(mocks, id)) return mocks[id];
      if (id.startsWith('.')) return load(path.join(path.dirname(relative), id), mocks);
      throw Error('Unexpected dependency ' + id);
    }
  });
  return exports;
}

function fixture() {
  let uuid = 0, fd = 0;
  const disk = new Map(), handles = new Map(), controls = {
    denied: new Set(), pickerResult: [system + '/'], hasContext: true,
    sizes: new Map(), blockMove: false, brokenProbeView: ''
  };
  const events = [], pickers = [], activations = [];
  const io = {
    OpenMode: { CREATE: 1, READ_WRITE: 2, TRUNC: 4, READ_ONLY: 8 },
    async access(target) { return disk.has(filePath(target)); },
    async stat(target) {
      events.push(['stat', target]);
      if (target.includes('/.aira-') &&
        ((controls.brokenProbeView === 'path' && !target.startsWith('file://')) ||
          (controls.brokenProbeView === 'uri' && target.startsWith('file://') && target.endsWith('.moved')))) {
        return { size: 0, isFile: () => true };
      }
      if (controls.sizes.has(target)) {
        const size = controls.sizes.get(target);
        if (size === null) throw Object.assign(Error('stat denied'), { code: 13900001 });
        return { size, isFile: () => true };
      }
      const file = disk.get(filePath(target));
      if (!file) throw Object.assign(Error('not found'), { code: 13900002 });
      return { size: file.size, isFile: () => !file.directory };
    },
    async open(uri, mode) {
      events.push(['open', uri, mode]);
      const parent = uri.slice(0, uri.lastIndexOf('/'));
      if ([...controls.denied].some(folder => filePath(folder) === filePath(parent))) throw Error('permission denied');
      const target = filePath(uri);
      if (!disk.has(target)) disk.set(target, { size: 0 });
      handles.set(++fd, target);
      return { fd };
    },
    async write(id, data) {
      const size = Buffer.byteLength(data);
      disk.get(handles.get(id)).size = size;
      return size;
    },
    async close(handle) { handles.delete(handle.fd); },
    async moveFile(source, target, mode) {
      events.push(['move', source, target, mode]);
      if (controls.blockMove) throw Error('permission denied');
      if (!disk.has(source)) throw Error('missing source');
      if (disk.has(target) && mode === 1) throw Error('name exists');
      disk.set(target, disk.get(source));
      disk.delete(source);
    },
    async unlink(uri) {
      events.push(['unlink', uri]);
      if (controls.denied.has(uri)) throw Object.assign(Error('permission denied'), { code: 13900001 });
      if (!disk.has(filePath(uri))) throw Object.assign(Error('not found'), { code: 13900002 });
      disk.delete(filePath(uri));
    }
  };
  const picker = {
    DocumentPickerMode: { DOWNLOAD: 1 }, DocumentSaveOptions: class {},
    DocumentViewPicker: class {
      async save(options) { pickers.push(options); return controls.pickerResult; }
    }
  };
  const mocks = {
    '@kit.CoreFileKit': { fileIo: io, picker,
      fileUri: { FileUri: class { constructor(uri) { this.path = filePath(uri); } } },
      fileShare: { OperationMode: { READ_MODE: 1, WRITE_MODE: 2 },
        async activatePermission(policies) { activations.push(policies[0].uri); } }
    },
    '@kit.ArkTS': { util: { generateRandomUUID: () => 'abcdefab-cdef-4321-8765-' +
      (++uuid).toString().padStart(12, '0'), Base64Helper: class {} } },
    '@kit.ArkWeb': { webview: { WebDownloadState: states, WebDownloadDelegate: class {} } },
    '@kit.PerformanceAnalysisKit': { hilog: { info() {}, warn() {}, error() {} } },
    '@kit.FileManagerServiceKit': {}, '@ohos.url': {},
    './LibcurlDownloadAdapter': { LibcurlDownloadAdapter: class {} },
    '../../core/resources/AppResourceText': { resolveAppResourceText: key => key },
    '../../app/runtime/AppRuntimeContext': { AppRuntimeContext: {
      hasApplicationContext: () => controls.hasContext,
      getApplicationContext: () => ({ cacheDir: cache, applicationInfo: { name: 'org.aira.test' } }),
      hasUIAbilityContext: () => false
    } }
  };
  const service = new (load('services/download/DownloadDirectTargetService', mocks).DownloadDirectTargetService)();
  const files = new (load('services/download/DownloadFileResolutionService', mocks).DownloadFileResolutionService)();
  return {
    service, files, disk, handles, controls, events, pickers, activations, mocks,
    async stage(size = bytes) {
      const target = await service.prepare(files, name);
      assert.ok(target);
      const payload = { size };
      disk.set(target.path, payload);
      events.length = 0;
      return { ...target, payload };
    },
    publish(target, checkpoint = async () => {}, expected = bytes) {
      return service.publish(files, target.path, target.folderUri, name, expected, checkpoint);
    }
  };
}

test('11,564,923,858-byte IPSW waits for a durable checkpoint and moves once in the same folder', async () => {
  const h = fixture();
  const part = await h.stage();
  assert.equal(part.folderUri, aira);
  assert.match(part.path, /\/aira-[0-9a-f-]+\.part$/);
  assert.equal(h.disk.size, 1, 'the capability probe was removed');
  assert.equal(h.handles.size, 0);
  assert.equal(h.pickers.length, 0);
  const uri = fileUri(aira, name);
  const display = 'Download/Aira/' + name;
  let resume;
  const pending = h.publish(part, (target, shown, size) => {
    assert.deepEqual([target, shown, size], [uri, display, bytes]);
    return new Promise(done => { resume = done; });
  });
  await new Promise(resolve => setImmediate(resolve));
  assert.equal(typeof resume, 'function');
  assert.equal(h.disk.get(part.path), part.payload);
  assert.ok(!h.disk.has(filePath(uri)));
  assert.ok(!h.events.some(e => e[0] === 'move'));
  assert.equal(await h.service.wasMoved(part.path, aira, uri), false);
  resume();
  const result = await pending;
  assert.equal(result.isExported, true);
  assert.equal(result.finalFileUri, uri);
  assert.match(uri, /iPhone14%2C8/);
  assert.equal(result.finalDisplayPath, display);
  assert.deepEqual(h.events.filter(e => e[0] !== 'stat'), [['move', part.path, filePath(uri), 1]]);
  assert.equal(h.disk.size, 1);
  assert.equal(h.disk.get(filePath(uri)), part.payload);
  assert.ok(h.events.findIndex(e => e[1] === uri) > h.events.findIndex(e => e[0] === 'move'));
  assert.equal(await h.service.wasMoved(part.path, aira, uri), true);
  assert.equal(await h.service.wasMoved(part.path, aira, fileUri(system, name)), false);
  assert.equal(await h.service.wasMoved(part.path, aira, fileUri(aira + '/other', name)), false);
  assert.equal(await h.service.wasMoved(part.path, aira, fileUri(aira, '../' + name)), false);
  assert.equal(await h.service.wasMoved(part.path, aira, aira + '/%zz'), false);
  assert.equal(await h.service.wasMoved('/cache/other.part', aira, uri), false);
  h.controls.sizes.set(part.path, null);
  assert.equal(await h.service.wasMoved(part.path, aira, uri), false, 'denied access cannot prove a move');
});

test('existing names and a same-size rival appearing after checkpoint are never overwritten', async () => {
  const h = fixture();
  const part = await h.stage();
  const first = filePath(fileUri(aira, name));
  const old = { size: 1 }, rival = { size: bytes }, claims = [];
  h.disk.set(first, old);
  const result = await h.publish(part, async (uri, display, size) => {
    claims.push([uri, display, size]);
    if (claims.length === 1) {
      h.disk.set(filePath(uri), rival);
      assert.equal(await h.files.isCompleteExport(uri, bytes), true);
      assert.equal(await h.service.wasMoved(part.path, aira, uri), false, 'the source still exists');
    }
  });
  const candidates = [1, 2].map(i => name.replace('.ipsw', ' (' + i + ').ipsw'));
  assert.deepEqual(claims, candidates.map(n => [fileUri(aira, n), 'Download/Aira/' + n, bytes]));
  assert.equal(h.disk.get(first), old);
  assert.equal(h.disk.get(filePath(claims[0][0])), rival);
  assert.equal(result.finalFileUri, claims[1][0]);
  assert.equal(result.finalDisplayPath, claims[1][1]);
  assert.equal(h.disk.get(filePath(result.finalFileUri)), part.payload);
});

test('two simultaneous downloads claiming one name keep both payloads', async () => {
  const h = fixture();
  const parts = [await h.stage(), await h.stage()];
  const results = await Promise.all(parts.map(p => h.publish(p)));
  assert.equal(new Set(results.map(result => result.finalFileUri)).size, 2);
  results.forEach((result, index) => {
    assert.equal(h.disk.get(filePath(result.finalFileUri)), parts[index].payload);
  });
});

test('partial, empty, unrelated and URI-invisible files never reach a publish checkpoint', async () => {
  for (const size of [0, bytes - 1, bytes + 1, bytes >>> 0]) {
    const h = fixture(), part = await h.stage(size);
    assert.equal(await h.publish(part, async () => assert.fail('invalid size')), undefined);
    assert.equal(h.disk.get(part.path), part.payload);
  }
  const h = fixture(), part = await h.stage();
  part.payload.directory = true;
  assert.equal(await h.publish(part), undefined, 'a directory is not a complete part');
  part.payload.directory = false;
  for (const source of ['/other/' + path.basename(part.path), path.dirname(part.path) + '/untouched.bin']) {
    assert.equal(await h.publish({ ...part, path: source }), undefined);
  }
  for (const reported of [null, 0, bytes - 1]) {
    h.controls.sizes.set(fileUri(aira, path.basename(part.path)), reported);
    assert.equal(await h.publish(part, async () => assert.fail('unverified source')), undefined);
    assert.equal(h.disk.get(part.path), part.payload);
  }
  assert.ok(!h.events.some(e => e[0] === 'move'));
});

test('checkpoint failure preserves the source and an unreadable post-move URI cannot report success', async () => {
  const h = fixture(), part = await h.stage();
  await assert.rejects(h.publish(part, async () => { throw Error('journal failed'); }), /journal failed/);
  assert.equal(h.disk.get(part.path), part.payload);
  assert.ok(!h.events.some(e => e[0] === 'move'));
  let pending;
  const result = await h.publish(part, async uri => { pending = uri; h.controls.sizes.set(uri, null); });
  assert.equal(result, undefined);
  assert.equal(h.disk.get(filePath(pending)), part.payload, 'do not delete an ambiguous, possibly complete file');
  assert.equal(await h.files.isCompleteExport(pending, bytes), false);
  h.controls.sizes.delete(pending);
  assert.equal(await h.files.isCompleteExport(pending, bytes), true);
});

test('system picker fallback uses a directory grant and cleans its probe', async () => {
  const h = fixture();
  h.controls.denied.add(aira);
  const result = await h.service.prepare(h.files, name);
  assert.equal(result.folderUri, system);
  assert.equal(h.pickers.length, 1);
  assert.equal(h.pickers[0].pickerMode, 1);
  assert.equal(h.pickers[0].newFileNames, undefined);
  assert.equal(h.handles.size + h.disk.size, 0);
  h.controls.denied.add(system);
  assert.equal(await h.service.prepare(h.files, name), undefined);
  h.controls.pickerResult = [];
  assert.equal(await h.service.prepare(h.files, name), undefined);
  assert.equal(h.disk.size, 0);
});

test('re-activate before part cleanup, keep permission errors distinct from a missing part', async () => {
  const h = fixture(), part = await h.stage();
  h.controls.denied.add(part.path);
  await assert.rejects(h.service.removePart(h.files, aira, part.path), /permission denied|download_part_delete_failed/);
  assert.equal(h.disk.get(part.path), part.payload);
  assert.deepEqual(h.activations, [aira]);
  h.controls.denied.clear();
  await assert.rejects(h.service.removePart(h.files, system, part.path), /invalid_download_staging_path/);
  assert.equal(await h.service.removePart(h.files, aira, part.path), 'deleted');
  assert.equal(await h.service.removePart(h.files, aira, part.path), 'missing');
});

test('custom and unsupported folders fail closed when path and URI capabilities differ', async () => {
  const custom = { uri: aira + '/My%20Files/', label: 'My Files' };
  const h = fixture();
  const result = await h.service.prepare(h.files, name, custom);
  assert.equal(result.folderUri, custom.uri.slice(0, -1));
  assert.equal(result.displayPath, 'Aira/My Files/' + name);
  assert.deepEqual(h.activations, [custom.uri]);
  h.controls.blockMove = true;
  assert.equal(await h.service.prepare(h.files, name, custom), undefined);
  assert.equal(h.disk.size + h.handles.size, 0);
  assert.equal(h.pickers.length, 0, 'keep a custom-folder failure on the protected export path');
  for (const uri of ['file://private/folder', aira + '/distributedfiles/share', aira + '/%2E%2E/other',
    aira + '/' + '文'.repeat(80)]) {
    const x = fixture();
    assert.equal(await x.service.prepare(x.files, name, { uri, label: '' }), undefined);
    assert.equal(x.events.length, 0);
  }
});

test('direct probing rejects a path-only ghost or an invisible moved URI and removes only its probe', async () => {
  for (const view of ['path', 'uri']) {
    const h = fixture(), previous = { size: bytes };
    const target = filePath(fileUri(aira, name));
    h.disk.set(target, previous);
    h.controls.brokenProbeView = view;
    assert.equal(await h.service.prepare(h.files, name, { uri: aira, label: 'Aira' }), undefined);
    assert.equal(h.handles.size, 0);
    assert.equal(h.disk.size, 1);
    assert.equal(h.disk.get(target), previous);
    assert.equal(h.events.filter(e => e[0] === 'move').length, view === 'path' ? 0 : 1);
  }
});

test('ArkWeb may fall back only under this application’s web cache', () => {
  const h = fixture();
  const original = { tempFilePath: '/docs/initial.part', partialFilePath: '/docs/initial.part', directFolderUri: aira };
  for (const value of [undefined, '', original.tempFilePath, '/system/tmp', cache + '/web/', cache + '/web',
    cache + '/web2/file', cache + '/web/../other', cache + '/web/download/..', cache + '/web/folder/',
    cache + '/web/.', cache + '/web/data\0file', cache + '/web//temp', cache + '/web/temp/./file']) {
    const record = { ...original };
    h.service.adoptWebCacheFallback(record, value);
    assert.deepEqual(record, original);
  }
  const actual = cache + '/web/downloads/12345';
  const record = { ...original };
  h.controls.hasContext = false;
  h.service.adoptWebCacheFallback(record, actual);
  assert.deepEqual(record, original);
  h.controls.hasContext = true;
  h.service.adoptWebCacheFallback(record, actual);
  assert.equal(record.directFolderUri, undefined);
  assert.equal(record.tempFilePath, actual);
  assert.equal(record.partialFilePath, actual);
});

test('ArkWeb reports a nonempty full path exclusively on completed items', () => {
  const { ArkWebDownloadBridge } = load('platform/download/ArkWebDownloadBridge', fixture().mocks);
  const bridge = new ArkWebDownloadBridge();
  const actual = cache + '/web/firmware.ipsw';
  for (const state of Object.values(states)) {
    for (const pathValue of [actual, '   ', undefined]) {
      let reads = 0;
      const snapshot = bridge.readSnapshot({
        getGuid: () => 'firmware', getSuggestedFileName: () => name, getState: () => state,
        getReceivedBytes: () => bytes, getTotalBytes: () => bytes,
        getFullPath() {
          reads++;
          if (pathValue === undefined) throw Error('unavailable');
          return pathValue;
        }
      });
      assert.equal(reads, +(state === states.COMPLETED));
      assert.equal(snapshot.completedPath, state === states.COMPLETED && pathValue === actual ? actual : undefined);
      assert.equal(snapshot.receivedBytes, bytes);
    }
  }
});

test('the target plan honors a Unicode custom directory for direct and staged transfers and excludes private tasks', async () => {
  const h = fixture();
  const { DownloadTargetResolutionService } = load('services/download/DownloadTargetResolutionService', {
    ...h.mocks, './DownloadPolicyService': { DownloadPolicyService: class {} }
  });
  const custom = aira + '/' + encodeURIComponent('固件 备份');
  const settings = { defaultLocation: 'custom', customLocationUri: custom, customLocationLabel: 'Aira/固件 备份' };
  const policy = { resolveSavePolicy: boundary => ({ isPrivateSession: boundary.privacyMode === 'private',
    reason: boundary.privacyMode === 'private' ? 'private_session_temp_only' : 'default_location', settings }) };
  h.files.resolveTemporaryTarget = async () => ({ targetPath: '/sandbox/test' });
  const owner = new DownloadTargetResolutionService(h.files, policy);
  const request = { guid: 'ordinary', boundary: { privacyMode: 'regular' }, suggestedFileName: name };
  const direct = await owner.resolveTargetPlan(request, true);
  assert.equal(direct.directFolderUri, custom);
  assert.equal(direct.requestedFolderUri, custom);
  assert.equal(path.dirname(direct.tempFilePath), filePath(custom));
  assert.equal(direct.initialDisplayPath, settings.customLocationLabel + '/' + name);
  const staged = await owner.resolveTargetPlan({ ...request, guid: 'curl' }, false);
  assert.equal(staged.tempFilePath, '/sandbox/test');
  assert.equal(staged.requestedFolderUri, custom);
  assert.equal(staged.directFolderUri, undefined);
  const session = await owner.resolveTargetPlan({ ...request, guid: 'session',
    boundary: { privacyMode: 'private', dataScope: 'session_ephemeral' } }, true);
  assert.equal(session.requestedFolderUri, undefined);
  assert.equal(session.directFolderUri, undefined);
  assert.equal(session.storageMode, 'session_temp_only');
  assert.equal(h.pickers.length, 0);
  assert.deepEqual(h.activations, [custom]);
});

test('a confirmed web download passes the user folder to the original item and publishes once after a settings change', async () => {
  const h = fixture();
  const mocks = { ...h.mocks, '@kit.ArkData': {}, '../../common/models/BrowserModels': {},
    '../../domain/download/DownloadTypes': {}, '../../features/downloadv2/DownloadV2RequestCapture': {},
    '../../common/models/RuntimeDiagnosticModels': { bucketRuntimeDiagnosticDuration: () => '' },
    '../download/DownloadNetworkPolicyService': {}, '../download/DownloadQueuePolicyService': {},
    '../download/DownloadPolicyService': {}, './DownloadPolicyService': {}, '../download/DownloadTriggerDiagnosticsService': {} };
  const { DownloadV2Service } = load('services/downloadv2/DownloadV2Service', mocks);
  const { ArkWebDownloadBridge } = load('platform/download/ArkWebDownloadBridge', mocks);
  const { InMemoryDownloadV2Repository } = load('data/downloadv2/DownloadV2Repository', mocks);
  const selected = aira + '/Firmware';
  const settings = { defaultLocation: 'custom', customLocationUri: selected, customLocationLabel: 'Aira/Firmware' };
  const policy = { canWriteSessionTasks: () => true,
    resolveSavePolicy: () => ({ settings, isPrivateSession: false, reason: 'ask_before_download' }) };
  const bridge = new ArkWebDownloadBridge();
  const service = new DownloadV2Service(undefined, { setCallbacks() {} }, new InMemoryDownloadV2Repository(),
    bridge, h.files, policy, undefined, undefined, { recordDriverSelection() {}, recordStartResult() {} },
    undefined, { resolveStartAdmission: () => ({ canStartNow: true }) }, { startMonitoring() {}, resolveStartAdmission() {} });
  service.scheduleNextQueuedDownloads = async () => {};
  const guid = 'browser-prompt';
  const url = 'https://example.invalid/' + name;
  let state = states.PENDING;
  const starts = [];
  const item = {
    getGuid: () => guid, getSuggestedFileName: () => name, getUrl: () => url,
    getMethod: () => 'GET', getState: () => state, getTotalBytes: () => bytes,
    getReceivedBytes: () => state === states.COMPLETED ? bytes : 0,
    getFullPath: () => starts[0], start(target) { starts.push(target); state = states.IN_PROGRESS; }
  };
  bridge.itemsByGuid[guid] = item;
  const snapshot = bridge.readSnapshot(item);
  await service.createTaskFromCapturedRequest({ ...snapshot, platformSnapshot: snapshot,
    boundary: { privacyMode: 'regular', dataScope: 'profile_persistent', profileId: 'default', windowId: 'A' } }, true);
  assert.equal(starts.length, 1);
  assert.equal(path.dirname(starts[0]), filePath(selected));
  assert.match(starts[0], /\.part$/);
  const identity = { size: bytes };
  h.disk.set(starts[0], identity);
  settings.customLocationUri = aira + '/Other';
  state = states.COMPLETED;
  const finish = { type: 'finished', snapshot: bridge.readSnapshot(item) };
  assert.equal(service.syncTaskFromPlatformEvent(finish), true);
  assert.equal(service.syncTaskFromPlatformEvent(finish), true);
  assert.equal(await service.exportsInFlight.get(guid), true);
  const saved = service.findTask(guid).persistence;
  assert.equal(saved.exportState, 'saved');
  assert.equal(saved.finalFileUri, fileUri(selected, name));
  assert.equal(saved.tempFilePath, undefined);
  assert.equal(h.disk.get(filePath(saved.finalFileUri)), identity);
  assert.equal(h.disk.size, 1);
  assert.equal(starts.length, 1);
});
