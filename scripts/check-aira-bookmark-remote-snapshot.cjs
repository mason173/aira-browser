#!/usr/bin/env node
'use strict';

// Exercise both stores and the real @Concurrent bodies. Only the network and ArkTS runtime
// are simulated. Count JSON calls by execution context, not by device-dependent elapsed time.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const { test } = require('node:test');
const ts = require('./lib/deveco-typescript.cjs');
const root = path.resolve(__dirname, '../AiraBrowser/entry/src/main/ets');
const time = '2026-01-01T00:00:00.000Z';
const history = { version: 1, epochId: 'epoch', retainedFrom: time };
const protocol = 'aira-cloud-bookmarks-v4';

function fixture(count = 1200) {
  const order = { updatedAt: time, updatedBy: 'device', revision: 1, parentId: null };
  const item = { ...order, type: 'bookmark-item', createdAt: time, url: 'https://example.test/a' };
  const set = (prefix, n) => {
    const bookmarkItems = Array.from({ length: n }, (_, i) =>
      ({ ...item, id: prefix + i, title: '中文📚"\\\n' + i }));
    return { bookmarkFolders: [], bookmarkItems, tombstones: [],
      bookmarkOrders: [{ ...order, type: 'bookmark-order', ids: bookmarkItems.map(b => b.id) }] };
  };
  return { meta: { generatedAt: time, version: 2, deviceId: 'device' },
    ...set('a', count), appPrivateBookmarks: set('p', 70) };
}

function scenario(failPool = false) {
  const modules = new Map();
  const tasks = [];
  const calls = [];
  const json = [];
  const validations = [];
  let worker = false;
  let yields = 0;
  class Task {
    constructor(name, fn, ...args) { Object.assign(this, { name, fn, args }); }
    setTransferList(transfer) { this.transfer = transfer; }
  }
  const taskpool = { Task, Priority: { LOW: 2 }, async execute(task, priority) {
    const args = structuredClone(task.args, { transfer: task.transfer });
    tasks.push({ priority, args, transfer: task.transfer });
    if (failPool) throw new Error('Pool unavailable');
    worker = true;
    try {
      return structuredClone(task.fn(...args));
    } finally {
      worker = false;
    }
  } };
  const util = {
    TextEncoder: { create: () => ({ encodeInto: s => new TextEncoder().encode(s) }) },
    TextDecoder: { create: (format, opts) => {
      const decoder = new TextDecoder(format, opts);
      return { decodeToString: (bytes, options) => decoder.decode(bytes, options) };
    } }
  };
  const mock = { response: undefined };
  const stubs = {
    '@kit.ArkTS': { util, taskpool }, '@kit.ArkData': {}, '@ohos.net.http': {}, '@ohos.buffer': {},
    '@kit.NetworkKit': { http: { RequestMethod: { POST: 1 }, HttpDataType: { STRING: 1 } } },
    '@kit.PerformanceAnalysisKit': { hilog: { warn() {}, error() {} } },
    '../../common/config/AiraDistributionCapabilityOwner': { AIRA_HOSTED_API_BASE_URL: 'https://example.test' },
    './HuaweiAccountSyncAuthService': { HuaweiAccountSyncAuthService: class {} },
    '../network/AiraSystemHttpRequest': { AiraSystemHttpRequest: class {
      async request(url, options) { calls.push({ url, options }); return mock.response(); }
      destroy() {}
    } }
  };
  function load(file) {
    if (modules.has(file)) return modules.get(file);
    const exports = {};
    modules.set(file, exports);
    const code = ts.transpileModule(fs.readFileSync(file, 'utf8'), {
      compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 }, fileName: file
    }).outputText;
    vm.runInNewContext(code, {
      exports, Error, ArrayBuffer, Uint8Array, DataView, Date,
      setTimeout(callback) { ++yields; queueMicrotask(callback); },
      JSON: {
        parse(value) { json.push({ worker, size: value.length }); return JSON.parse(value); },
        stringify(value) { const text = JSON.stringify(value); json.push({ worker, size: text.length }); return text; }
      },
      require(name) {
        if (stubs[name]) return stubs[name];
        if (!name.startsWith('.')) throw new Error('Unexpected dependency ' + name);
        return load(path.resolve(path.dirname(file), name + '.ets'));
      }
    }, { filename: file });
    return exports;
  }
  const sync = name => load(path.join(root, 'services/sync', name + '.ets'));
  const { AiraWebdavRemoteStore } = sync('AiraWebdavRemoteStore');
  const { AiraCloudBookmarkRemoteStore } = sync('AiraCloudBookmarkRemoteStore');
  const validator = sync('AiraBookmarkSnapshotValidationService').AiraBookmarkSnapshotValidationService.prototype;
  const validate = validator.validate;
  validator.validate = function (...args) {
    validations.push(worker);
    return validate.apply(this, args);
  };
  load(path.join(root, 'common/activity/BrowsingActivitySignal.ets')).sharedBrowsingActivitySignal.markBrowsingInteraction();
  const webdav = new AiraWebdavRemoteStore({ endpoint: 'https://example.test' }, 'root');
  const auth = { async getAuthorizationHeader(_, fresh) { return fresh ? 'fresh' : 'cached'; } };
  const cloud = (server = false, adapter) => new AiraCloudBookmarkRemoteStore(
    'https://example.test/' + (server ? 'v1/sync/bookmarks' : 'sync/v4/bookmarks'), 'uid', auth, adapter);
  const transfer = sync('AiraBookmarkTaskpoolTransferCodec').AiraBookmarkTaskpoolTransferCodec;
  return { mock, tasks, calls, json, webdav, cloud, transfer, assertOffloaded(n) {
    assert.equal(tasks.length, n, 'large operations must each run once on TaskPool');
    for (const { priority, args, transfer } of tasks) {
      assert.equal(priority, taskpool.Priority.LOW);
      assert.ok(transfer.length > 0 && transfer.every(buffer => buffer.byteLength === 0));
      assert.ok(args.every(a => a instanceof ArrayBuffer || JSON.stringify(a).length < 1024));
    }
    assert.ok(json.some(c => c.worker && c.size > 65536));
    assert.ok(!json.some(c => !c.worker && c.size > 65536), 'whole JSON on caller');
    assert.ok(validations.length > 0 && validations.every(Boolean), 'tree validation on caller');
    assert.ok(yields > 0, 'large transfers should yield');
  } };
}

function webdavFile(snapshot) {
  return { version: 2, history, commitId: 'old', parentCommitId: null, deviceId: 'device', createdAt: time, snapshot };
}

function cloudState(snapshot) {
  return { ok: true, protocol, history, commitId: 'old', snapshot };
}

test('WebDAV reads once on 304, preflights a fresh ETag, writes file v2 and invalidates read cache', async () => {
  const s = scenario();
  const snapshot = fixture();
  const original = JSON.stringify(webdavFile(snapshot));
  const requests = [];
  let uploaded;
  s.webdav.ensureRemoteLayout = async () => {};
  s.webdav.ensureConditionalWriteSupport = async () => ({ createMode: 'if-none-match' });
  s.webdav.request = async (method, _path, body, condition) => {
    requests.push({ method, condition });
    if (method === 'PUT') { uploaded = body; return { status: 204 }; }
    if (condition) return { status: 304 };
    return { status: 200, body: uploaded ?? original, headers: { ETag: '"revision"' } };
  };
  assert.deepEqual((await s.webdav.readState()).snapshot, snapshot);
  assert.equal((await s.webdav.readHead()).bookmarkItems, 1200);
  const write = await s.webdav.writeState({ snapshot, history, deviceId: 'device', parentCommitId: 'old' });
  assert.deepEqual(JSON.parse(uploaded), { ...webdavFile(snapshot), commitId: write.commitId, parentCommitId: 'old' });
  assert.equal((await s.webdav.readState()).commitId, write.commitId);
  assert.deepEqual(requests.map(r => r.method), ['GET', 'GET', 'GET', 'PUT', 'GET']);
  assert.equal(requests[1].condition.ifNoneMatch, '"revision"');
  assert.equal(requests[2].condition, undefined);
  assert.equal(requests[3].condition.ifMatch, '"revision"');
  assert.equal(requests[4].condition, undefined);
  s.assertOffloaded(4);
});

for (const server of [false, true]) {
  test((server ? 'Personal Server' : 'Aira Cloud') + ' reads a wrapped result and retries a write with the same body', async () => {
    const s = scenario();
    const store = s.cloud(server);
    const snapshot = fixture();
    s.mock.response = () => ({ responseCode: 200, result: JSON.stringify({ body: JSON.stringify(cloudState(snapshot)) }) });
    assert.deepEqual((await store.readState()).snapshot, snapshot);
    s.mock.response = () => s.calls.length === 2 ? { responseCode: 401, result: '{}' }
      : { responseCode: 200, result: JSON.stringify({ ok: true, protocol, commitId: 'new' }) };
    const result = await store.writeState({ snapshot, history, deviceId: 'device', parentCommitId: 'old' });
    assert.equal(result.commitId, 'new');
    assert.equal(s.calls[2].options.header.Authorization, 'fresh');
    assert.equal(s.calls[1].options.extraData, s.calls[2].options.extraData);
    assert.deepEqual(JSON.parse(s.calls[2].options.extraData), { uid: 'uid', source: 'app', protocol,
      deviceId: 'device', parentCommitId: 'old', createdAt: time, history, snapshot });
    s.assertOffloaded(2);
  });
}

test('invalid trees and expired private tombstones never cause a write or a WebDAV probe', async () => {
  const s = scenario();
  let probes = 0;
  s.webdav.ensureRemoteLayout = async () => { ++probes; throw new Error('unexpected'); };
  for (const store of [s.cloud(), s.webdav]) {
    const snapshot = fixture();
    snapshot.bookmarkOrders[0].ids.pop();
    await assert.rejects(store.writeState({ snapshot, history, deviceId: 'device' }), /快照格式无效/);
    const old = fixture();
    old.appPrivateBookmarks.tombstones.push({ type: 'bookmark-item', id: 'dead',
      deletedAt: '2020-01-01T00:00:00.000Z', deletedBy: 'device', lastKnownRevision: 1 });
    await assert.rejects(store.writeState({ snapshot: old, history, deviceId: 'device' }), /保留边界/);
  }
  assert.equal(probes, 0);
  assert.equal(s.calls.length, 0);
  assert.equal(s.tasks.length, 4);
  assert.ok(!s.json.some(c => !c.worker && c.size > 65536));
});

test('malformed or mismatched state keeps existing provider diagnostics without reparsing large JSON', async () => {
  const s = scenario();
  const snapshot = fixture();
  const state = cloudState(snapshot);
  const cloud = s.cloud();
  const invalid = ' '.repeat(70000) + '{';
  for (const [result, code] of [
    [invalid, 'invalid_response'],
    [{ body: invalid }, 'invalid_response_body'],
    [JSON.stringify({ ...state, protocol: 'older', history: null }), 'client_update_required'],
    [JSON.stringify({ ...state, ok: false, code: 'sync_conflict' }), 'sync_conflict']
  ]) {
    s.mock.response = () => ({ responseCode: 200, result });
    await assert.rejects(cloud.readState(), error => error.code === code);
  }
  s.mock.response = () => ({ responseCode: 200, result: JSON.stringify({ ...state, history: null }) });
  await assert.rejects(cloud.readState(), /状态不完整/);
  for (const file of [{ ...webdavFile(snapshot), version: 1 }, { ...webdavFile(snapshot), deviceId: 'different' }]) {
    s.webdav.request = async () => ({ status: 200, body: JSON.stringify(file), headers: {} });
    await assert.rejects(s.webdav.readHead(), /快照格式无效/);
  }
  snapshot.appPrivateBookmarks.bookmarkItems[0].id = 'a0';
  snapshot.appPrivateBookmarks.bookmarkOrders[0].ids[0] = 'a0';
  s.mock.response = () => ({ responseCode: 200, result: JSON.stringify(state) });
  await assert.rejects(cloud.readState(), /快照格式无效/);
  s.assertOffloaded(8);
});

test('WebDAV preflight still rejects a stale parent and history rollback, including before a 412', async () => {
  const s = scenario();
  const snapshot = fixture();
  const params = { snapshot, history, deviceId: 'device', parentCommitId: 'old' };
  const file = webdavFile(snapshot);
  s.webdav.ensureRemoteLayout = async () => {};
  s.webdav.ensureConditionalWriteSupport = async () => ({ createMode: 'if-none-match' });
  let uploads = 0;
  s.webdav.request = async (method, _path, body) => {
    if (method === 'GET') return { status: 200, body: JSON.stringify(file), headers: { ETag: '"rev"' } };
    ++uploads;
    assert.equal(JSON.parse(body).parentCommitId, 'old');
    return { status: 412 };
  };
  await assert.rejects(s.webdav.writeState({ ...params, parentCommitId: 'stale' }), /远端已更新/);
  file.history = { ...history, retainedFrom: '2026-02-01T00:00:00.000Z' };
  await assert.rejects(s.webdav.writeState(params), /边界不能回退/);
  assert.equal(uploads, 0);
  await assert.rejects(s.webdav.writeState({ ...params, overwriteExisting: true, parentCommitId: null }), /其他设备更新/);
  assert.equal(uploads, 1);
  s.assertOffloaded(6);
});

test('when TaskPool rejects after taking ownership, the original data remains available and validated', async () => {
  const s = scenario(true);
  const snapshot = fixture();
  const normalized = { ...history, epochId: ' epoch ', retainedFrom: '2026-01-01T08:00:00+08:00' };
  let sent;
  const cloud = s.cloud(false, { async post(url, body, _auth, _timeout, serialized) {
    if (url.endsWith('/read')) return JSON.stringify({ ...cloudState(snapshot), history: normalized });
    sent = { body, serialized };
    return { ok: true, protocol, commitId: 'new' };
  } });
  const state = await cloud.readState();
  assert.deepEqual(state.snapshot, snapshot);
  assert.deepEqual({ ...state.history }, history);
  const params = { deviceId: 'device', snapshot, history: normalized };
  await cloud.writeState(params);
  assert.equal(sent.body.snapshot, snapshot);
  assert.deepEqual(JSON.parse(sent.serialized), JSON.parse(JSON.stringify(sent.body)));
  assert.deepEqual({ ...sent.body.history }, history);
  snapshot.bookmarkOrders[0].ids.pop();
  await assert.rejects(cloud.writeState(params), /快照格式无效/);
  s.webdav.request = async () => ({ status: 200, body: JSON.stringify(webdavFile(snapshot)), headers: {} });
  await assert.rejects(s.webdav.readHead(), /快照格式无效/);
  assert.equal(s.tasks.length, 4);
});

test('split UTF-16 surrogate pairs and mixed UTF-8 stream slices round-trip on a multi-megabyte tree', async () => {
  const s = scenario();
  const snapshot = fixture(10000);
  const state = cloudState(snapshot);
  let text = JSON.stringify(state);
  const start = text.indexOf('📚');
  text = ' '.repeat(32767 - start) + text;
  assert.equal(text.charCodeAt(32767), 0xd83d);
  s.mock.response = () => ({ responseCode: 200, result: { body: text } });
  const cloud = s.cloud();
  const read = await cloud.readState();
  assert.deepEqual(read.snapshot, snapshot);
  s.mock.response = () => ({ responseCode: 200, result: { ok: true, protocol, commitId: 'new' } });
  await cloud.writeState({ snapshot: read.snapshot, deviceId: 'device', history });
  assert.deepEqual(JSON.parse(s.calls[1].options.extraData).snapshot, snapshot);
  s.assertOffloaded(2);
});

test('small empty states, HEAD and object responses retain their lightweight path', async () => {
  const s = scenario();
  const cloud = s.cloud();
  s.mock.response = () => ({ responseCode: 200, result: { body: { ok: true, protocol, bookmarkItems: 3, bookmarkFolders: 1 } } });
  assert.equal((await cloud.readHead()).bookmarkItems, 3);
  s.mock.response = () => ({ responseCode: 200, result: JSON.stringify({ ok: true, protocol }) });
  assert.equal((await cloud.readState()).snapshot, null);
  const snapshot = fixture(2);
  s.mock.response = () => ({ responseCode: 200, result: { body: cloudState(snapshot) } });
  assert.equal((await cloud.readState()).snapshot, snapshot);
  s.mock.response = () => ({ responseCode: 200, result: { ok: true, protocol, commitId: 'new' } });
  await cloud.writeState({ snapshot, history, deviceId: 'device' });
  assert.deepEqual(JSON.parse(s.calls[3].options.extraData).snapshot, snapshot);
  assert.equal(s.tasks.length, 0);
});

test('10,000 long ASCII URLs under the Personal Server limit stay on TaskPool despite the UTF-8 estimate', async () => {
  const s = scenario();
  const snapshot = fixture(10000);
  for (const item of snapshot.bookmarkItems) item.url += 'a'.repeat(560);
  s.mock.response = () => ({ responseCode: 200, result: { ok: true, protocol, commitId: 'new' } });
  await s.cloud(true).writeState({ snapshot, history, deviceId: 'device', parentCommitId: 'old' });
  const body = s.calls[0].options.extraData;
  assert.ok(Buffer.byteLength(body) < 10 * 1024 * 1024);
  assert.deepEqual(JSON.parse(body).snapshot, snapshot);
  s.assertOffloaded(1);
});

test('the transfer cap counts UTF-8 bytes and length prefixes, stopping at the first oversized page', async () => {
  const { transfer } = scenario();
  const snapshot = fixture(200);
  const packed = transfer.encodeSnapshot(snapshot);
  let checkpoints = 0;
  const throttle = { async afterBatchItem() { checkpoints++; } };
  const pack = limit => transfer.encodeSnapshotCooperatively(snapshot, throttle, limit);
  assert.deepEqual(await pack(packed.byteLength), packed);
  const all = checkpoints;
  await assert.rejects(pack(packed.byteLength - 1), /byte budget/);
  checkpoints = 0;
  await assert.rejects(pack(4096), /byte budget/);
  assert.ok(checkpoints > 0 && checkpoints < all / 2);
});

test('a true over-budget write retains the original data and validation without submitting a task', async () => {
  const s = scenario();
  const snapshot = fixture(1000);
  for (const item of snapshot.bookmarkItems) item.title = '界'.repeat(5700);
  const params = { snapshot, history, deviceId: 'device' };
  const prepared = await s.webdav.snapshots.prepareWrite(params, 'WebDAV ');
  assert.ok(Buffer.byteLength(prepared.json) > 16 * 1024 * 1024);
  assert.equal(prepared.json, JSON.stringify(snapshot));
  snapshot.bookmarkOrders[0].ids.pop();
  await assert.rejects(s.cloud().writeState(params), /快照格式无效/);
  assert.equal(s.tasks.length, 0);
  assert.equal(s.calls.length, 0);
});
