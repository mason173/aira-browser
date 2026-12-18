#!/usr/bin/env node
'use strict';

// Real projection, binary transfer, history parser, checksums, merge, executor and throttle.
// Only SDK boundaries are simulated. Times below use deterministic operation costs, not device timings.
const assert = require('node:assert/strict');
const { createHash } = require('node:crypto');
const fs = require('node:fs');
const path = require('node:path');
const { test } = require('node:test');
const vm = require('node:vm');
const ts = require('./lib/deveco-typescript.cjs');
const root = path.resolve(__dirname, '../AiraBrowser/entry/src/main/ets');
const epoch = 1700000000000;

function runtime() {
  let us = epoch * 1000;
  let thread = 'fixture';
  const modules = new Map();
  const measurements = () => ({ mirrors: 0, chunks: 0, urls: 0, digests: 0, workUs: 0 });
  const stats = { main: measurements(), worker: measurements(), tasks: 0, timerTurns: 0, framePauses: 0 };
  function charge(key, cost) {
    if (thread === 'fixture') return;
    stats[thread][key]++;
    stats[thread].workUs += cost;
    us += cost;
  }
  class Clock extends Date { static now() { return Math.floor(us / 1000); } }
  class Encoder {
    static create() { return new Encoder(); }
    encodeInto(text) { return Buffer.from(text, 'utf8'); }
  }
  const taskpool = {
    Priority: { LOW: 2 },
    Task: class {
      constructor(name, work, ...args) { Object.assign(this, { name, work, args }); }
      setTransferList(transfer) { this.transfer = transfer; }
    },
    async execute(task, priority) {
      assert.equal(priority, taskpool.Priority.LOW);
      const args = structuredClone(task.args, { transfer: task.transfer });
      stats.tasks++;
      await new Promise(resolve => setImmediate(resolve));
      thread = 'worker';
      try {
        const result = task.work(...args);
        assert.equal(typeof result?.then, 'undefined', 'worker must return a completed result');
        const transfer = Object.values(result).filter(value => value instanceof ArrayBuffer);
        return structuredClone(result, { transfer });
      } finally { thread = 'main'; }
    }
  };
  function load(relative) {
    if (modules.has(relative)) return modules.get(relative);
    const filename = path.join(root, relative + '.ets');
    const exports = {};
    modules.set(relative, exports);
    const code = ts.transpileModule(fs.readFileSync(filename, 'utf8'), {
      compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 }, fileName: filename
    }).outputText;
    vm.runInNewContext(code, {
      exports, Date: Clock, ArrayBuffer, Uint8Array,
      setTimeout(callback, delay) {
        stats.timerTurns++;
        if (delay >= 16) stats.framePauses++;
        us += Math.max(0, delay) * 1000;
        setImmediate(callback);
      },
      require(id) {
        if (id === '@kit.AbilityKit' || id.endsWith('/HuaweiHistoryReplicaReader')) return {};
        if (id.endsWith('/AiraSyncJankProbe')) return { AiraSyncJankProbe: {
          mark() {}, markExtra() {}, endExtra() {}, measure: (_, work) => work()
        } };
        if (id === '@kit.ArkTS') return { taskpool, util: { TextEncoder: Encoder,
          TextDecoder: { create: () => ({ decodeToString: bytes => Buffer.from(bytes).toString('utf8') }) } } };
        if (id === '@ohos.url') return { default: { URL: {
          parseURL(text) { charge('urls', 200); return new URL(text); }
        } } };
        if (id === '@kit.CryptoArchitectureKit') return { cryptoFramework: { createMd(algorithm) {
          const hash = createHash(algorithm);
          return { updateSync({ data }) { hash.update(data); },
            digestSync() { charge('digests', 100); return { data: hash.digest() }; } };
        } } };
        assert.ok(id.startsWith('.'), id);
        return load(path.posix.normalize(path.posix.join(path.posix.dirname(relative), id)));
      }
    }, { filename });
    return exports;
  }
  const { AiraSyncComputeExecutor } = load('services/sync/AiraSyncComputeExecutor');
  const { HuaweiSpaceHistorySnapshotCodec: Codec } = load('data/sync/HuaweiSpaceHistorySnapshotCodec');
  const { AiraHistoryTaskpoolTransferCodec: Transfer } = load('services/sync/AiraHistoryTaskpoolTransferCodec');
  const { HistorySyncMergeService } = load('services/sync/HistorySyncMergeService');
  const { sharedBrowsingActivitySignal } = load('common/activity/BrowsingActivitySignal');
  for (const method of ['decodeRows', 'decodeRowsCooperatively', 'parseChunk']) {
    const original = Codec.prototype[method];
    Codec.prototype[method] = function (...args) {
      charge(method === 'parseChunk' ? 'chunks' : 'mirrors', 0);
      return original.apply(this, args);
    };
  }
  const executor = new AiraSyncComputeExecutor();
  return {
    Codec, Transfer, merge: new HistorySyncMergeService(), stats, executor,
    start() {
      sharedBrowsingActivitySignal.markBrowsingInteraction();
      us += 120000 * 1000; // Manual sync long after startup and the previous browsing gesture.
      assert.equal(sharedBrowsingActivitySignal.isBrowsingRecently(), false);
      thread = 'main';
    }
  };
}

// Seventeen device snapshots share a history prefix, as after an earlier sync.
// Large, valid multibyte titles keep one visit per chunk without invalid padding.
function fixture({ Codec, Transfer, merge }) {
  const visits = Array.from({ length: 539 }, (_, i) => ({
    visitId: 'h1:source:' + i, clientId: 'source', nativeVisitId: String(i),
    url: 'https://history.example.invalid/' + i, title: '历史'.repeat(900) + i,
    visitedAt: epoch - i, transition: 'link', referrer: '', deviceName: 'source', source: 'local'
  }));
  const rows = [];
  for (let i = 0; i < 17; i++) {
    const codec = new Codec('fixture', 'device' + i);
    const state = merge.emptyState();
    state.visits = visits.slice(0, i === 16 ? 539 : 536);
    rows.push(...codec.buildProjection(state, codec.decodeRows([], epoch), epoch).rowsToUpsert);
  }
  const heads = rows.filter(row => row.recordKind === 'snapshot_head').length;
  assert.equal(heads, 17);
  assert.equal(rows.length - heads, 10203);
  const packed = Transfer.encodeRows(rows);
  assert.ok(packed.byteLength > 24 * 1024 * 1024);
  return { packed, visits, chunks: rows.filter(row => row.recordKind === 'snapshot_chunk').length };
}

function digest(buffer) {
  return createHash('sha256').update(new Uint8Array(buffer)).digest('hex');
}

test('large packed Huawei history decodes on a LOW worker after startup idle and retains the full merged result', async () => {
  const r = runtime();
  const { packed, visits, chunks } = fixture(r);
  const bytes = packed.byteLength;
  const expectedDigest = digest(packed);
  r.start();
  let inputTurn = false;
  setImmediate(() => { inputTurn = true; });
  const decoded = await r.executor.decodePackedHuaweiHistoryRemoteState('fixture', 'reader', packed);
  console.log('Huawei history 17 heads / 10203 blocks', { bytes, ...r.stats });
  assert.deepEqual(Array.from(decoded.legacyRowIds), []);
  assert.deepEqual(structuredClone(decoded.state.visits), visits);
  assert.equal(r.stats.main.chunks, 0, 'cooperative main-thread chunk parsing still competes with UI input');
  assert.equal(r.stats.main.mirrors, 0);
  assert.equal(r.stats.main.digests, 0);
  assert.equal(r.stats.main.urls, 0);
  assert.ok(inputTurn, 'pending input must be admitted while waiting for the task');
  assert.ok(r.stats.framePauses > 0, 'state unpacking must yield through the production throttle');
  assert.equal(r.stats.worker.chunks, chunks);
  assert.ok(r.stats.worker.urls >= visits.length);
  assert.ok(r.stats.worker.digests >= chunks);
  assert.ok(r.stats.tasks > 0);
  assert.equal(packed.byteLength, 0, 'TaskPool must receive ownership of the packed buffer');
  assert.equal(decoded.packedRows.byteLength, bytes);
  assert.equal(digest(decoded.packedRows), expectedDigest, 'returned physical rows must still be reusable');
});

test('real history read, write plan and confirmation reuse the returned rows and only parse mirrors on LOW workers', async () => {
  const r = runtime();
  const codec = new r.Codec('fixture', 'phone');
  const visit = i => ({
    visitId: 'h1:phone:' + i, clientId: 'phone', nativeVisitId: String(i), url: 'https://example.invalid/' + i,
    title: '条目 ' + i, visitedAt: epoch + i, transition: 'link', referrer: '', deviceName: 'phone', source: 'local'
  });
  const initial = r.merge.emptyState();
  initial.visits = [visit(2), visit(1)];
  const rows = codec.buildProjection(initial, codec.decodeRows([], epoch), epoch + 5).rowsToUpsert;
  const input = r.Transfer.encodeRows(rows);
  r.start();
  const decoded = await r.executor.decodePackedHuaweiHistoryRemoteState('fixture', 'phone', input);
  assert.deepEqual(structuredClone(decoded.state.visits), initial.visits);
  assert.ok(decoded.packedRows?.byteLength > 0);
  const desired = structuredClone(decoded.state);
  desired.visits.unshift(visit(3));
  const { projection } = await r.executor.planHuaweiHistoryRemoteWrite(
    'fixture', 'phone', rows, desired, decoded.packedRows);
  assert.equal(decoded.packedRows.byteLength, 0, 'the write plan must consume the returned buffer');
  assert.equal(projection.targetGeneration, 2);
  const confirm = data => r.executor.confirmHuaweiHistoryRemoteWrite('fixture', 'phone', data, projection, desired);
  const stale = await confirm(rows);
  assert.equal(stale.projectionConfirmed, false);
  assert.equal(stale.desiredStateConfirmed, false);
  const physical = new Map(rows.map(row => [row.rowId, row]));
  for (const id of projection.rowIdsToDeleteBeforePublish) physical.delete(id);
  for (const row of projection.rowsToUpsert) physical.set(row.rowId, row);
  const confirmed = await confirm([...physical.values()]);
  assert.equal(confirmed.projectionConfirmed, true);
  assert.equal(confirmed.desiredStateConfirmed, true);
  assert.equal(confirmed.localApplyRequired, false);
  assert.deepEqual(structuredClone(confirmed.confirmed), desired);
  assert.equal(r.stats.main.mirrors, 0);
  assert.equal(r.stats.main.chunks, 0);
  assert.ok(r.stats.worker.mirrors >= 4);
});

test('an isolated publication cannot bring back previously absent visits on either full merge path', async () => {
  const r = runtime();
  const codec = new r.Codec('fixture', 'phone');
  const local = r.merge.emptyState();
  const remote = r.merge.emptyState();
  remote.visits.push({ visitId: 'h1:phone:1', clientId: 'phone', nativeVisitId: '1', url: 'https://example.invalid/',
    title: 'entry', visitedAt: epoch - 1, transition: 'link', referrer: '', deviceName: 'phone', source: 'local' });
  const rows = codec.buildProjection(remote, codec.decodeRows([], epoch), epoch).rowsToUpsert;
  r.start();
  await assert.rejects(r.executor.planHuaweiHistoryInitialMerge(remote, local, epoch), /快照/);
  const packed = await r.executor.planHuaweiHistoryReplicaPacked('fixture', 'phone',
    r.Transfer.encodeRows(rows), local, epoch);
  assert.match(packed.errorMessage, /快照/);
  assert.equal((await r.executor.planHuaweiHistoryInitialMerge(remote, local)).merged.visits.length, 1);
  const deleted = r.merge.emptyState();
  deleted.tombstones = [{ visitId: 'h1:phone:1', deletedAt: epoch }];
  assert.equal((await r.executor.planHuaweiHistoryInitialMerge(remote, deleted, epoch)).merged.visits.length, 0);
  remote.visits[0].visitedAt = epoch + 1;
  assert.equal((await r.executor.planHuaweiHistoryInitialMerge(remote, local, epoch)).merged.visits.length, 1);
});

test('a local-only packed merge returns visits without constructing a publication', async () => {
  const r = runtime();
  const codec = new r.Codec('fixture', 'other');
  const remote = r.merge.emptyState();
  remote.visits.push({ visitId: 'h1:other:1', clientId: 'other', nativeVisitId: '1', url: 'https://example.invalid/',
    title: 'entry', visitedAt: epoch - 1, transition: 'link', referrer: '', deviceName: 'other', source: 'local' });
  const rows = codec.buildProjection(remote, codec.decodeRows([], epoch), epoch).rowsToUpsert;
  r.Codec.prototype.buildProjection = () => { throw Error('unnecessary publication'); };
  r.start();
  const outcome = await r.executor.planHuaweiHistoryReplicaPacked('fixture', 'phone',
    r.Transfer.encodeRows(rows), r.merge.emptyState());
  assert.equal(outcome.errorMessage, '');
  assert.equal(outcome.localApplyRequired, true);
  assert.equal(outcome.remoteWriteRequired, false);
  assert.equal(outcome.projection.rowsToUpsert.length, 0);
  assert.deepEqual(structuredClone(r.Transfer.decodeState(outcome.mergedBuffer).visits), structuredClone(remote.visits));
});
