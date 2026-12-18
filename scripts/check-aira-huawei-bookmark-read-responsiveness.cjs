#!/usr/bin/env node
'use strict';

// Exercise the production G8 projection, read-back and validation paths against
// in-memory rows. The simulated costs measure uninterrupted work, not device FPS.
const assert = require('node:assert/strict');
const { createHash } = require('node:crypto');
const fs = require('node:fs');
const path = require('node:path');
const { test } = require('node:test');
const vm = require('node:vm');
const ts = require('./lib/deveco-typescript.cjs');
const root = path.resolve(__dirname, '../AiraBrowser/entry/src/main/ets');
const uid = 'fixture';
const date = '2026-08-01T00:00:00.000Z';
const history = { version: 1, epochId: 'epoch-a', retainedFrom: date };
const modules = new Map();
const tasks = [];
let workerActive = false;
let workerFails = false;
const taskpool = {
  Priority: { LOW: 2 },
  Task: class {
    constructor(name, worker, ...args) { Object.assign(this, { name, worker, args }); }
    setTransferList(buffers) { this.buffers = buffers; }
  },
  async execute(task, priority) {
    tasks.push([task.name, priority]);
    const args = structuredClone(task.args, { transfer: task.buffers });
    if (workerFails) throw new Error('worker unavailable');
    workerActive = true;
    try { return task.worker(...args); } finally { workerActive = false; }
  }
};
let now = Date.parse(date);
let burst = 0, longest = 0, yields = 0;
function work(ms) {
  if (workerActive) return;
  now += ms;
  burst += ms;
  longest = Math.max(longest, burst);
}
function resetCosts() {
  burst = longest = yields = 0;
}
class Clock extends Date {
  static now() { return now; }
}
class RdbPredicates {
  constructor(table) { this.table = table; this.criteria = {}; }
  equalTo(key, value) { this.criteria[key] = value; return this; }
  in(key, values) { this.criteria[key] = new Set(values); return this; }
}
function load(relative) {
  if (modules.has(relative)) return modules.get(relative);
  const filename = path.join(root, relative + '.ets');
  const exports = {};
  modules.set(relative, exports);
  const code = ts.transpileModule(fs.readFileSync(filename, 'utf8'), {
    compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 }
  }).outputText;
  vm.runInNewContext(code, {
    exports, Date: Clock, Error,
    setTimeout(callback, delay) { yields++; burst = 0; now += delay; queueMicrotask(callback); },
    JSON: {
      parse(text) { work(0.05); return JSON.parse(text); },
      stringify(value) { work(0.05); return JSON.stringify(value); }
    },
    require(id) {
      if (id === '@kit.ArkData') return { relationalStore: { RdbPredicates } };
      if (id === '@kit.PerformanceAnalysisKit') return { hilog: { info() {}, error() {}, warn() {} } };
      if (id === '@kit.BasicServicesKit') return {};
      if (id === '@kit.ArkTS') return { taskpool, util: { TextDecoder: { create: () => ({
        decodeToString: bytes => new TextDecoder().decode(bytes)
      }) }, TextEncoder: { create: () => ({
        encodeInto: text => new TextEncoder().encode(text)
      }) } } };
      if (id === '@kit.CryptoArchitectureKit') return { cryptoFramework: {
        createMd(algorithm) {
          const hash = createHash(algorithm);
          return { updateSync: input => hash.update(input.data), digestSync() {
            work(0.45);
            return { data: hash.digest() };
          } };
        }
      } };
      if (id.endsWith('/HuaweiSpaceRdbStoreOwner')) {
        return { HUAWEI_SPACE_BOOKMARK_BLOCK_TABLE: 'blocks', HUAWEI_SPACE_BOOKMARK_HEAD_TABLE: 'heads' };
      }
      if (id.endsWith('/AppRuntimeContext')) return {};
      assert.ok(id.startsWith('.'), id);
      return load(path.join(path.dirname(relative), id));
    }
  }, { filename });
  return exports;
}
const { HuaweiSpaceBookmarkChunkRepository } = load('data/sync/HuaweiSpaceBookmarkChunkRepository');
const { HuaweiSpaceBookmarkBlockCodec } = load('data/sync/HuaweiSpaceBookmarkBlockCodec');
const { AiraSyncWorkThrottleService } = load('services/sync/AiraSyncWorkThrottleService');
const { AiraBookmarkSnapshotValidationService } = load('services/sync/AiraBookmarkSnapshotValidationService');
const { AIRA_SYNC_SCHEMA_VERSION } = load('common/models/AiraSyncModels');
const codec = new HuaweiSpaceBookmarkBlockCodec();
function dataset(prefix, count) {
  const version = { updatedBy: 'phone', updatedAt: date, revision: 1 };
  const bookmarkItems = Array.from({ length: count }, (_, index) => ({
    id: prefix + '-' + String(index).padStart(5, '0'), type: 'bookmark-item',
    parentId: null, title: 'Bookmark ' + index, url: 'https://example.test/' + index, createdAt: date, ...version
  }));
  return { bookmarkFolders: [], bookmarkItems, tombstones: [],
    bookmarkOrders: [{ type: 'bookmark-order', parentId: null, ids: bookmarkItems.map(item => item.id).reverse(), ...version }] };
}
function generation(commitId, count, options = {}) {
  const deviceId = commitId + '-device';
  const snapshot = { meta: { version: AIRA_SYNC_SCHEMA_VERSION, generatedAt: date, deviceId },
    ...dataset(commitId, count), appPrivateBookmarks: dataset('private-' + commitId, 3) };
  if (options.invalidOrder) snapshot.bookmarkOrders[0].ids.pop();
  if (options.withFolders) {
    const { updatedAt, updatedBy, revision } = snapshot.bookmarkOrders[0];
    for (let index = 0; index < 131; index++) {
      const id = 'folder-' + index;
      snapshot.bookmarkFolders.push({ id, type: 'bookmark-folder', parentId: null, title: '目录' + index,
        createdAt: date, updatedAt, updatedBy, revision });
      snapshot.bookmarkOrders[0].ids.push(id);
      snapshot.bookmarkOrders.push({ type: 'bookmark-order', parentId: id, ids: [], updatedAt, updatedBy, revision });
      snapshot.tombstones.push({ id: 'gone-' + index, type: 'bookmark-item', deletedAt: date,
        deletedBy: updatedBy, lastKnownRevision: 2 });
    }
  }
  const storageEpoch = options.epoch || 9;
  const wire = codec.buildWriteProjection({ storageEpoch, commitId, parentCommitIds: options.parents || [],
    deviceId, generatedAt: date, updatedAt: 123, snapshot, history: options.history || history });
  const slotId = codec.sha256Hex(deviceId);
  const rowId = [uid, 'g8', 'head', slotId, commitId].map(value => value.length + ':' + value).join('|');
  const head = { rowId, accountUid: uid, recordKind: 'head', logicalId: commitId, storageEpoch,
    data: wire.manifestJson, updatedAt: 123 };
  const publication = { commitId, slotId, storageEpoch, encoded: wire.manifestJson, updatedAt: 123 };
  const blocks = ['index', 'chunk'].flatMap(recordKind => Array.from(
    recordKind === 'index' ? wire.indexes : wire.chunks, entry =>
      ({ recordKind, accountUid: uid, storageEpoch, logicalId: entry.id, data: entry.encoded })));
  return { snapshot, publication, head, blocks };
}
function fixture(...generations) {
  const rows = { heads: generations.map(g => g.head), blocks: generations.flatMap(g => g.blocks) };
  const reads = [];
  let cursors = 0;
  const store = {
    beginTransaction() {}, commit() {}, rollBack() {},
    async batchInsert(table, values) { rows[table].push(...values); return values.length; },
    async queryWithoutRowCount({ table, criteria }, columns) {
    assert.equal(criteria.accountUid, uid);
    const selected = rows[table].filter(row => Object.entries(criteria).every(([key, value]) =>
      value instanceof Set ? value.has(row[key]) : row[key] === value));
    if (table === 'blocks') {
      assert.ok(criteria.storageEpoch > 0);
      assert.ok(criteria.logicalId.size <= 400);
      reads.push(...selected.map(row => row.logicalId));
    }
    let index = -1;
    cursors++;
    return { getColumnIndex: key => columns.indexOf(key), goToNextRow: () => ++index < selected.length,
      getString: id => selected[index][columns[id]], getLong: id => selected[index][columns[id]],
      close() { cursors--; } };
  } };
  resetCosts();
  const repo = new HuaweiSpaceBookmarkChunkRepository(uid, new AiraBookmarkSnapshotValidationService());
  return { repo, store, reads, rows, closed() { assert.equal(cursors, 0); } };
}

test('Huawei validates the complete outbound tree once in its projection worker and verifies the read independently', async t => {
  const { AiraHuaweiSpaceBookmarkComputeExecutor } = load('services/sync/AiraHuaweiSpaceBookmarkComputeExecutor');
  const target = generation('worker', 1500, { withFolders: true });
  const f = fixture(target);
  f.repo.setProjectionOffload(new AiraHuaweiSpaceBookmarkComputeExecutor());
  const checks = [];
  const validate = AiraBookmarkSnapshotValidationService.prototype.validate;
  t.after(() => {
    AiraBookmarkSnapshotValidationService.prototype.validate = validate;
    workerFails = false;
  });
  AiraBookmarkSnapshotValidationService.prototype.validate = function (...args) {
    checks.push(workerActive ? 'worker' : 'caller');
    return validate.apply(this, args);
  };
  const write = snapshot => f.repo.writeSnapshotBlocks(f.store, {
    snapshot, commitId: 'next', parentCommitIds: ['worker'], history,
    deviceId: snapshot.meta.deviceId, generatedAt: date, updatedAt: 123
  });
  tasks.length = 0;
  const result = await write(target.snapshot);
  assert.equal(result.publication.commitId, 'next');
  assert.deepEqual(checks, ['worker']);
  assert.equal(tasks.length, 1, 'a projection must not transfer its snapshot twice');
  assert.equal(await f.repo.hasCompleteManifest(f.store, 'worker'), true);
  assert.deepEqual(checks, ['worker', 'worker']);
  assert.ok(tasks.every(([, priority]) => priority === taskpool.Priority.LOW));
  const invalid = structuredClone(target.snapshot);
  invalid.bookmarkOrders[0].ids.pop();
  const before = f.rows.blocks.length;
  await assert.rejects(write(invalid), /快照格式无效/);
  assert.equal(f.rows.blocks.length, before);
  workerFails = true;
  assert.equal(await f.repo.hasCompleteManifest(f.store, 'worker'), true);
  assert.equal(checks.at(-1), 'caller');
  await assert.rejects(write(invalid), /快照格式无效/);
  assert.equal(f.rows.blocks.length, before);
  assert.equal((await write(target.snapshot)).publication.encoded, result.publication.encoded);
  f.closed();
});

test('post-publication verification visits only the confirmed generation blocks', async () => {
  const older = generation('older', 550);
  const target = generation('current', 8, { parents: ['older'] });
  const f = fixture(older, target);
  assert.equal(await f.repo.hasCompleteManifest(f.store, 'current'), true);
  const expected = new Set(target.blocks.map(row => row.logicalId));
  const unrelated = f.reads.filter(id => !expected.has(id));
  assert.equal(unrelated.length, 0, 'unrelated blocks read: ' + unrelated.length);
  assert.deepEqual(new Set(f.reads), expected);
  f.closed();
});

test('hashing and materialization yield within a bounded slice on both confirmation paths and regular reads', async t => {
  const target = generation('large', 2048);
  const f = fixture(target);
  for (const method of ['confirmPublicationBlocks', 'hasCompleteManifest', 'readMaterializedHeads']) {
    resetCosts();
    const result = await f.repo[method](f.store, method === 'confirmPublicationBlocks' ? target.publication : 'large');
    if (method === 'readMaterializedHeads') {
      assert.equal(result.needsBlockSync, false);
      assert.deepEqual(JSON.parse(JSON.stringify(result.heads[0].snapshot)), target.snapshot);
    } else {
      assert.equal(result, true);
    }
    t.diagnostic(method + ' simulated longest slice ' + longest.toFixed(2) + ' ms, ' + yields + ' yields');
    assert.ok(longest <= 12, method + ' simulated uninterrupted work: ' + longest.toFixed(2) + ' ms');
    assert.ok(yields > 0 && yields < 500, method + ' should neither monopolize the UI nor sleep per record');
    f.closed();
  }
});

test('confirming aggregate checksums of many retained manifests also yields', async () => {
  const generations = Array.from({ length: 40 }, (_, i) =>
    generation('commit-' + i, 1, { parents: i === 0 ? [] : ['commit-' + (i - 1)] }));
  const f = fixture(...generations);
  // Common empty index shards are stored once, even if many generations refer to them.
  f.rows.blocks = Array.from(new Map(f.rows.blocks.map(row => [row.logicalId, row])).values());
  const result = await f.repo.readMaterializedHeads(f.store);
  assert.deepEqual(Array.from(result.heads, head => head.commitId), ['commit-39']);
  assert.ok(longest <= 12, 'retained manifests simulated longest slice: ' + longest.toFixed(2) + ' ms');
  f.closed();
});

test('sliced codec retains canonical chunk checks and matches synchronous ordering in both partitions', async () => {
  const target = generation('mixed', 531, { withFolders: true });
  const chunks = target.blocks.filter(row => row.recordKind === 'chunk');
  const records = [];
  const throttle = new AiraSyncWorkThrottleService();
  for (const { storageEpoch, logicalId, data } of chunks) {
    const parsed = await codec.parseChunkCooperatively(storageEpoch, logicalId, data, throttle);
    assert.deepEqual(parsed, codec.parseChunk(storageEpoch, logicalId, data));
    records.push(...parsed.records);
  }
  const ordered = await codec.sortRecordsCooperatively(records, throttle);
  assert.deepEqual(Array.from(ordered), Array.from(codec.sortChunkRecordsByStableKey(records)));
  for (const partition of ['shared', 'appPrivate']) {
    const actual = await codec.buildDataSetCooperatively(ordered, partition, throttle);
    assert.deepEqual(actual, codec.buildDataSet(ordered, partition));
  }
  const { storageEpoch, data } = chunks[0];
  const wrongBucket = JSON.parse(data);
  wrongBucket.bucketIndex = (wrongBucket.bucketIndex + 1) % 64;
  for (const corrupted of [data + ' ', JSON.stringify(wrongBucket)]) {
    const id = codec.sha256Hex(corrupted);
    assert.throws(() => codec.parseChunk(storageEpoch, id, corrupted), /规范编码|分桶/);
    await assert.rejects(codec.parseChunkCooperatively(storageEpoch, id, corrupted, throttle), /规范编码|分桶/);
  }
});

test('newer retention frontier excludes a stale commit before any block decoding', async () => {
  const f = fixture(generation('old', 16), generation('new', 4, {
    history: { version: 1, epochId: 'epoch-b', retainedFrom: '2026-08-02T00:00:00.000Z' }
  }));
  assert.equal(await f.repo.hasCompleteManifest(f.store, 'old'), false);
  assert.equal(f.reads.length, 0);
  assert.equal(await f.repo.hasCompleteManifest(f.store, 'missing'), false);
  f.closed();
});

test('fresh verification rejects a missing, altered, wrong-epoch or foreign-account block', async () => {
  for (const failure of ['deleted', 'changed', 'foreign', 'epoch']) {
    const target = generation('test', 48);
    const f = fixture(target);
    assert.equal(await f.repo.confirmPublicationBlocks(f.store, target.publication), true);
    const chunk = f.rows.blocks.find(row => row.recordKind === 'chunk');
    if (failure === 'deleted') f.rows.blocks.splice(f.rows.blocks.indexOf(chunk), 1);
    if (failure === 'changed') chunk.data += ' ';
    if (failure === 'foreign') chunk.accountUid = 'another-account';
    if (failure === 'epoch') chunk.storageEpoch++;
    assert.equal(await f.repo.hasCompleteManifest(f.store, 'test'), false, failure);
    f.closed();
  }
});

test('semantic validation still rejects an incomplete tree and preserves its valid parent as fallback', async () => {
  const target = generation('bad', 32, { invalidOrder: true, parents: ['valid'] });
  const f = fixture(generation('valid', 30), target);
  assert.equal(await f.repo.confirmPublicationBlocks(f.store, target.publication), false);
  assert.equal(await f.repo.hasCompleteManifest(f.store, 'bad'), false);
  const result = await f.repo.readMaterializedHeads(f.store);
  assert.deepEqual(Array.from(result.heads, head => head.commitId), ['valid']);
  f.closed();
});

test('a malformed current-format head is never ignored during targeted verification', async () => {
  const bad = generation('broken', 2);
  bad.head.data += ' ';
  const f = fixture(generation('valid', 2), bad);
  await assert.rejects(f.repo.hasCompleteManifest(f.store, 'valid'), /规范编码/);
  f.closed();
});
