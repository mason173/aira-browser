#!/usr/bin/env node
'use strict';

// Run the production snapshot codec and merge service on synthetic records.
// Count platform URL parsing and whole-state normalization, not host timing.
const assert = require('node:assert/strict');
const crypto = require('node:crypto');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const { test } = require('node:test');
const ts = require('./lib/deveco-typescript.cjs');
const root = path.resolve(__dirname, '../AiraBrowser/entry/src/main/ets');

function fixture(count = 1000, rdb = {}, clock = Date, json = JSON) {
  const modules = new Map();
  let urlParses = 0;
  let stateNormalizations = 0;
  function load(relative) {
    if (modules.has(relative)) return modules.get(relative);
    const filename = path.join(root, relative);
    const module = { exports: {} };
    const code = ts.transpileModule(fs.readFileSync(filename, 'utf8'), {
      compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 }, fileName: filename
    }).outputText;
    vm.runInNewContext(code, { module, exports: module.exports, Date: clock, JSON: json, Error, require(name) {
      if (name === '@kit.ArkData') return { relationalStore: rdb };
      if (name === '@kit.PerformanceAnalysisKit') return { hilog: { info() {} } };
      if (name.endsWith('/HuaweiSpaceRdbStoreOwner')) return {
        HUAWEI_SPACE_HISTORY_BLOCK_TABLE: 'blocks', HUAWEI_SPACE_HISTORY_HEAD_TABLE: 'heads' };
      if (name.endsWith('/AiraSyncComputeExecutor')) return {
        AiraHistoryMirrorDecodeError: class extends Error {}, AiraSyncComputeExecutor: class {} };
      if (name.endsWith('/AiraSyncConfigStore') || name.endsWith('/AppRuntimeContext') ||
        name.endsWith('/HuaweiSpaceCloudSyncCoordinator') || name.endsWith('/HuaweiCloudSyncErrorMessageService')) return {};
      if (name.endsWith('/AiraSyncWorkThrottleService')) return { AiraSyncWorkThrottleService: class {
        async afterBatchItem() {} async afterStage() {}
      } };
      if (name === '@ohos.url') return { default: { URL: {
        parseURL(value) { urlParses++; return new URL(value); }
      } } };
      if (name === '@kit.ArkTS') return { util: { TextEncoder: class {
        static create() { return new this(); }
        encodeInto(value) { return new TextEncoder().encode(value); }
      }, TextDecoder: { create: () => ({ decodeToString: bytes => new TextDecoder().decode(bytes) }) } } };
      if (name === '@kit.CryptoArchitectureKit') return { cryptoFramework: {
        createMd() {
          const hash = crypto.createHash('sha256');
          return { updateSync({ data }) { hash.update(data); }, digestSync() { return { data: hash.digest() }; } };
        }
      } };
      if (name.endsWith('/AiraSyncJankProbe')) return { AiraSyncJankProbe: { markExtra() {}, endExtra() {} } };
      if (!name.startsWith('.')) throw new Error(`Unexpected dependency: ${name}`);
      return load(path.relative(root, path.resolve(path.dirname(filename), `${name}.ets`)));
    } }, { filename });
    modules.set(relative, module.exports);
    return module.exports;
  }
  const { HistorySyncMergeService } = load('services/sync/HistorySyncMergeService.ets');
  const normalize = HistorySyncMergeService.prototype.normalize;
  HistorySyncMergeService.prototype.normalize = function (...args) {
    stateNormalizations++;
    return normalize.apply(this, args);
  };
  const { HuaweiSpaceHistorySnapshotCodec } = load('data/sync/HuaweiSpaceHistorySnapshotCodec.ets');
  const codec = new HuaweiSpaceHistorySnapshotCodec('synthetic-owner', 'phone');
  const merge = new HistorySyncMergeService();
  const now = 1800000000000;
  const state = merge.emptyState();
  state.visits = Array.from({ length: count }, (_, i) => ({
    visitId: `h1:phone:${i}`, clientId: 'phone', nativeVisitId: String(i),
    url: `https://example.invalid/page/${i}?q=%E4%B8%AD`, title: `记录 ${i}`,
    visitedAt: now - i - 100, transition: 'link', referrer: '', deviceName: 'phone', source: 'local'
  }));
  const base = codec.buildProjection(state, codec.decodeRows([], now), now);
  const changed = structuredClone(state);
  changed.visits.push({ ...state.visits[0], visitId: 'h1:phone:new', nativeVisitId: 'new', visitedAt: now + 1 });
  return { codec, merge, now, state, base, changed, load,
    reset() { urlParses = 0; stateNormalizations = 0; },
    counts() { return { urlParses, stateNormalizations }; } };
}

function apply(rows, projection) {
  const result = new Map(rows.map(row => [row.rowId, row]));
  projection.rowIdsToDeleteBeforePublish.forEach(id => result.delete(id));
  projection.rowsToUpsert.forEach(row => result.set(row.rowId, row));
  return [...result.values()];
}

test('lite reuse compares canonical desired bytes without parsing stored visit URLs again', () => {
  const f = fixture();
  f.reset();
  // Deliberately empty hints: every bucket must still be checked against desired records.
  const projection = f.codec.buildProjectionReusingHead(f.changed, f.base.rowsToUpsert, [], f.now + 2);
  const counts = f.counts();
  assert.ok(counts.urlParses <= f.changed.visits.length,
    `duplicate record validation performed ${counts.urlParses} URL parses`);
  assert.equal(counts.stateNormalizations, 1, 'single-record validation must not construct a whole merge state');
  const decoded = f.codec.decodeRows(apply(f.base.rowsToUpsert, projection), f.now + 2);
  assert.equal(JSON.stringify(decoded.state), JSON.stringify(f.merge.merge(f.merge.emptyState(), f.changed, f.now + 2)));
});

test('snapshot bytes retain the pre-optimization format', () => {
  const f = fixture(16);
  const projection = f.codec.buildProjectionReusingHead(f.changed, f.base.rowsToUpsert, [], f.now + 2);
  const hash = crypto.createHash('sha256').update(JSON.stringify(projection)).digest('hex');
  // Captured from the production codec before removing redundant validation.
  assert.equal(hash, '91fff86424f920bd934d7eb145e2ecdb06ee12642f11a9b5d929e1e5e5caed09');
});

test('malformed or noncanonical record contents still fail validation', () => {
  const f = fixture(16);
  const changes = [
    value => { value.data.url = 'HTTPS://EXAMPLE.INVALID/noncanonical'; },
    value => { value.data.url = 'file:///private/data'; },
    value => { value.data.title = 123; },
    value => { value.data.transition = 'unsupported'; },
    value => { value.logicalId = 'h1:phone:wrong'; },
    value => { value.updatedAt++; },
    value => { value.data.extra = 'unexpected'; }
  ];
  for (const change of changes) {
    const rows = structuredClone(f.base.rowsToUpsert);
    const row = rows.find(row => row.recordKind === 'snapshot_chunk');
    const chunk = JSON.parse(row.data);
    change(chunk.records[0]);
    row.data = JSON.stringify(chunk);
    assert.throws(() => f.codec.decodeRows(rows, f.now), /invalid|canonical/);
  }
});

test('normalized local records retain strict transport validation and cooperative output', async () => {
  const f = fixture(16);
  for (const change of [
    value => { value.title = 123; },
    value => { value.transition = 'unsupported'; },
    value => { value.visitedAt = Number.MAX_SAFE_INTEGER + 1; }
  ]) {
    const state = structuredClone(f.changed);
    change(state.visits[0]);
    assert.throws(() => f.codec.buildProjectionReusingHead(state, f.base.rowsToUpsert, [], f.now + 2), /invalid/);
  }
  const mirror = f.codec.decodeRows(f.base.rowsToUpsert, f.now);
  const sync = f.codec.buildProjection(f.changed, mirror, f.now + 2);
  const cooperative = await f.codec.buildProjectionCooperatively(f.changed, mirror,
    { async afterBatchItem() {}, async afterStage() {} }, f.now + 2);
  assert.equal(JSON.stringify(cooperative), JSON.stringify(sync));
});

test('worker merges index deletion records instead of rescanning every deletion for each visit', async () => {
  const f = fixture(1000);
  const state = structuredClone(f.state);
  state.tombstones = Array.from({ length: 800 }, (_, i) => ({ visitId: `deleted:${i}`, deletedAt: f.now }));
  state.tombstones.push({ visitId: state.visits[0].visitId, deletedAt: f.now });
  state.deleteRanges = Array.from({ length: 200 }, (_, i) => ({ rangeId: `range:${i}`,
    url: `https://example.invalid/removed/${i}`, startedAt: 0, endedAt: f.now, seq: i + 1 }));
  state.deleteRanges.push({ rangeId: 'matched', url: state.visits[1].url,
    startedAt: state.visits[1].visitedAt, endedAt: state.visits[1].visitedAt, seq: 999 });
  state.clearBefore = state.visits[990].visitedAt;
  state.retentionFrontier = { cutoffAt: 0, boundaryVisitedAt: state.visits[980].visitedAt,
    boundaryVisitId: state.visits[980].visitId, updatedAt: f.now };
  let deletionReads = 0;
  for (const [method, field] of [['mergeTombstones', 'visitId'], ['mergeDeleteRanges', 'url']]) {
    const original = f.merge[method];
    f.merge[method] = function (...args) {
      const values = original.apply(this, args);
      for (const value of values) {
        const key = value[field];
        Object.defineProperty(value, field, { enumerable: true, get() { deletionReads++; return key; } });
      }
      return values;
    };
  }
  const result = f.merge.merge(state, f.merge.emptyState(), f.now);
  assert.ok(deletionReads < 20 * (state.visits.length + state.tombstones.length + state.deleteRanges.length),
    `merge performed ${deletionReads} deletion-key reads for ${state.visits.length} visits`);
  const expected = await f.merge.mergeCooperatively(state, f.merge.emptyState(),
    { async afterBatchItem() {}, async afterStage() {} }, f.now);
  assert.equal(JSON.stringify(result), JSON.stringify(expected), 'worker and cooperative deletion/retention rules must match');
  assert.ok(!result.visits.some(visit => visit.visitId === state.visits[0].visitId || visit.visitId === state.visits[1].visitId));
});

test('all publication paths reject an unretained 10001-visit snapshot instead of publishing an unreadable Head', async () => {
  const f = fixture(10000);
  const mirror = f.codec.decodeRows(f.base.rowsToUpsert, f.now);
  assert.equal(mirror.state.visits.length, 10000);
  assert.throws(() => f.codec.buildProjectionReusingHead(f.changed, f.base.rowsToUpsert, [], f.now + 2),
    /retention limit/);
  assert.throws(() => f.codec.buildProjection(f.changed, mirror, f.now + 2), /retention limit/);
  await assert.rejects(f.codec.buildProjectionCooperatively(f.changed, mirror,
    { async afterBatchItem() {}, async afterStage() {} }, f.now + 2), /retention limit/);
});

test('recover a previously published oversized Head only after full checksum validation, then republish at the retention limit', async () => {
  const f = fixture(10000);
  const state = f.merge.normalize(f.changed);
  // Reproduce the old writer's physical format independently of the guarded publication entry
  // points. This is synthetic legacy data, not a relaxation of the new writer's retention policy.
  const buckets = f.codec.buildBucketRecords(state);
  const refs = [];
  const rows = [];
  for (let index = 0; index < 64; index++) {
    const built = f.codec.buildBucket(index, 0, 1, f.now + 2, buckets.get(index) || []);
    rows.push(...built.rows); refs.push(built.reference);
  }
  const checksum = crypto.createHash('sha256').update(JSON.stringify(state)).digest('hex');
  rows.push(f.codec.buildHead(0, 1, f.now + 2, refs, state, checksum));
  const mirror = f.codec.decodeRows(rows, f.now + 2);
  assert.equal(mirror.selectedHeads[0].state.visits.length, 10001, 'validate the original complete snapshot before retention');
  assert.equal(mirror.state.visits.length, 10000);
  assert.ok(mirror.state.retentionFrontier.boundaryVisitedAt > 0);
  const merged = f.merge.mergeKeepingPreferredVisits(mirror.state, f.changed, f.now + 2);
  const repaired = f.codec.buildProjection(merged, mirror, f.now + 3);
  const head = repaired.rowsToUpsert.find(row => row.recordKind === 'snapshot_head');
  assert.equal(JSON.parse(head.data).counts.visits, 10000);
  assert.equal(f.codec.decodeRows(apply(rows, repaired), f.now + 3).state.visits.length, 10000);
  const cooperative = await f.codec.decodeRowsCooperatively(rows,
    { async afterBatchItem() {}, async afterStage() {} }, f.now + 2);
  assert.equal(JSON.stringify(cooperative.state), JSON.stringify(mirror.state));
  for (const count of [-1, 100001, 1.5, '10001']) {
    const invalid = structuredClone(rows);
    const h = invalid.find(row => row.recordKind === 'snapshot_head');
    const value = JSON.parse(h.data); value.counts.visits = count; h.data = JSON.stringify(value);
    assert.throws(() => f.codec.decodeRows(invalid, f.now + 2), /visits is invalid/);
  }
  const corrupt = structuredClone(rows);
  const chunk = corrupt.find(row => row.recordKind === 'snapshot_chunk');
  const value = JSON.parse(chunk.data); value.records[0].data.title = 'tampered'; chunk.data = JSON.stringify(value);
  assert.throws(() => f.codec.decodeRows(corrupt, f.now + 2), /incomplete|canonical/);
});

test('canonical-byte reuse rejects damaged payloads, metadata and reference hashes', () => {
  const f = fixture(128);
  const originalChunk = f.base.rowsToUpsert.find(row => row.recordKind === 'snapshot_chunk');
  const bucketIndex = JSON.parse(originalChunk.data).bucketIndex;
  const edits = [
    rows => { rows.find(r => r.rowId === originalChunk.rowId).data += ' '; },
    rows => { rows.find(r => r.rowId === originalChunk.rowId).updatedAt++; },
    rows => {
      const row = rows.find(r => r.rowId === originalChunk.rowId);
      const value = JSON.parse(row.data); value.records[0].data.title = 'tampered'; row.data = JSON.stringify(value);
    },
    rows => {
      const row = rows.find(r => r.recordKind === 'snapshot_head');
      const value = JSON.parse(row.data); value.buckets[bucketIndex].hash = 'a'.repeat(64); row.data = JSON.stringify(value);
    }
  ];
  for (const edit of edits) {
    const rows = structuredClone(f.base.rowsToUpsert);
    edit(rows);
    const projected = f.codec.buildProjectionReusingHead(f.state, rows, [], f.now + 2);
    assert.ok(projected.rowsToUpsert.some(r => r.recordKind === 'snapshot_bucket' &&
      JSON.parse(r.data).bucketIndex === bucketIndex), 'damaged bucket must not be reused');
  }
  const deleted = structuredClone(f.state);
  const removed = deleted.visits.splice(0, 3);
  deleted.tombstones = removed.map(v => ({ visitId: v.visitId, deletedAt: f.now + 1 }));
  const projected = f.codec.buildProjectionReusingHead(deleted, f.base.rowsToUpsert, [], f.now + 2);
  const decoded = f.codec.decodeRows(apply(f.base.rowsToUpsert, projected), f.now + 2);
  assert.equal(decoded.state.visits.length, f.state.visits.length - 3);
  assert.equal(decoded.state.tombstones.length, 3);
});

test('small repeated deletions reuse inactive-slot chunks instead of repacking every affected bucket', () => {
  const f = fixture(10000);
  const first = structuredClone(f.state);
  first.tombstones = first.visits.splice(0, 40).map(v => ({ visitId: v.visitId, deletedAt: f.now + 1 }));
  const firstProjection = f.codec.buildProjectionReusingHead(first, f.base.rowsToUpsert, [], f.now + 2);
  const rows = apply(f.base.rowsToUpsert, firstProjection);
  const second = structuredClone(first);
  second.tombstones.push(...second.visits.splice(0, 40).map(v => ({ visitId: v.visitId, deletedAt: f.now + 3 })));
  const baseline = f.codec.buildProjection(second, f.codec.decodeRows(rows, f.now + 4), f.now + 4);
  const optimized = f.codec.buildProjectionReusingHead(second, rows, [], f.now + 4);
  const before = baseline.rowsToUpsert.length;
  const after = optimized.rowsToUpsert.length;
  console.log(`Deletion amplification: ${before} -> ${after} upsert rows for 40 deletions`);
  assert.ok(after <= before * 0.75, `40 deletions still upload ${after} rows vs ${before} whole-bucket rows`);
  const stagedOnly = { ...optimized, rowsToUpsert: optimized.rowsToUpsert.filter(r => r.recordKind !== 'snapshot_head') };
  const stillPublished = f.codec.decodeRows(apply(rows, stagedOnly), f.now + 4);
  assert.equal(JSON.stringify(stillPublished.state), JSON.stringify(f.merge.merge(f.merge.emptyState(), first, f.now + 4)),
    'staging inactive chunks must not change the published snapshot before Head commit');
  const decoded = f.codec.decodeRows(apply(rows, optimized), f.now + 4);
  assert.equal(JSON.stringify(decoded.state), JSON.stringify(f.merge.merge(f.merge.emptyState(), second, f.now + 4)));
  // An unchanged follow-up reuses the new chunk layout instead of repacking it again.
  const unchanged = f.codec.buildProjectionReusingHead(second, apply(rows, optimized), [], f.now + 5);
  assert.equal(unchanged.rowsToUpsert.length, 1);
});


function databaseFixture(count = 1000, options = {}) {
  const tables = {};
  const stats = { stores: 0, results: 0, opens: [], queries: [] };
  class Predicates {
    constructor(table) { this.table = table; this.filters = []; }
    equalTo(key, value) { this.filters.push(r => r[key] === value); return this; }
    beginsWith(key, value) { this.filters.push(r => r[key].startsWith(value)); return this; }
    orderByAsc() { return this; } orderByDesc() { return this; } limitAs() { return this; }
  }
  const rdb = { RdbPredicates: Predicates, SecurityLevel: { S1: 1 }, getRdbStoreSync(_context, config) {
    assert.equal(stats.stores, 0, 'worker opens databases sequentially');
    stats.stores++; stats.opens.push(config.name);
    const store = {
      close() { assert.equal(stats.results, 0); stats.stores--; },
      querySync(p, columns) { return store.queryWithoutRowCountSync(p, columns); },
      queryWithoutRowCountSync(p, columns) {
        stats.queries.push(p.table);
        const rows = (tables[p.table] || []).filter(r => p.filters.every(f => f(r)));
        stats.results++; let at = -1;
        return { getColumnIndex: name => columns.indexOf(name), goToNextRow: () => ++at < rows.length,
          getString: i => rows[at][columns[i]], getLong: i => rows[at][columns[i]],
          close() {
            stats.results--;
            if (options.lateEdit && p.table === 'history_sync_outbox_v1') {
              tables[p.table].push({ account_uid: 'synthetic-owner', mutation_id: 'late', payload_json: '{}' });
            }
          }
        };
      },
      querySqlWithoutRowCountSync(sql, args) {
        const table = /FROM\s+(\w+)/.exec(sql)[1];
        stats.queries.push(table);
        const [accountUid, likePrefix] = args || [];
        let rows = (tables[table] || []).filter(r => r.accountUid === accountUid);
        if (likePrefix !== undefined) {
          const prefixValue = String(likePrefix).replace(/%$/, '');
          rows = rows.filter(r => r.logicalId.startsWith(prefixValue));
        }
        const columns = ['rowId', 'recordKind', 'logicalId', 'data', 'updatedAt'];
        stats.results++; let at = -1;
        return { getColumnIndex: name => columns.indexOf(name), goToNextRow: () => ++at < rows.length,
          getString: i => rows[at][columns[i]], getLong: i => rows[at][columns[i]],
          close() { stats.results--; }
        };
      }
    };
    return store;
  } };
  const f = fixture(count, rdb);
  const local = structuredClone(f.changed);
  local.visits = local.visits.filter(v => v.visitId !== 'h1:phone:0');
  local.tombstones = [{ visitId: 'h1:phone:0', deletedAt: f.now + 1 }];
  tables.history_sync_canonical_visits_v1 = local.visits.map(v => ({ account_uid: 'synthetic-owner',
    visit_id: v.visitId, payload_json: JSON.stringify(v) }));
  tables.history_sync_canonical_visits_v1.push({ account_uid: 'other', visit_id: 'private', payload_json: 'broken' });
  tables.history_sync_tombstones_v1 = [{ account_uid: 'synthetic-owner', visit_id: 'h1:phone:0', deleted_at: f.now + 1 }];
  tables.history_sync_outbox_v1 = [{ account_uid: 'synthetic-owner', mutation_id: 'captured',
    payload_json: JSON.stringify({ kind: 'delete_visit', visitId: 'h1:phone:0' }) },
    { account_uid: 'other', mutation_id: 'private', payload_json: 'broken' }];
  tables.heads = f.base.rowsToUpsert.filter(r => r.recordKind === 'snapshot_head')
    .map(r => ({ ...r, accountUid: 'synthetic-owner' }));
  tables.blocks = f.base.rowsToUpsert.filter(r => r.recordKind !== 'snapshot_head')
    .map(r => ({ ...r, accountUid: 'synthetic-owner' }));
  tables.blocks.push({ accountUid: 'other', logicalId: 'phone:private', data: 'invalid' },
    { accountUid: 'synthetic-owner', logicalId: 'another-device:private', data: 'invalid' });
  const { HuaweiHistoryReplicaReader } = f.load('data/sync/HuaweiHistoryReplicaReader.ets');
  const { AiraHistoryTaskpoolTransferCodec } = f.load('services/sync/AiraHistoryTaskpoolTransferCodec.ets');
  return { ...f, local, tables, stats, transfer: AiraHistoryTaskpoolTransferCodec,
    // The worker now reads only the local database; the caller packs the replica rows it
    // would send (own account + own device only), exactly like preparePackedReplicaRows(true).
    run: (prunedCount = 0) => {
      const ownRows = tables.heads.concat(tables.blocks.filter(r =>
        r.accountUid === 'synthetic-owner' && r.logicalId.startsWith('phone:')));
      return HuaweiHistoryReplicaReader.plan({}, 'local.db',
        AiraHistoryTaskpoolTransferCodec.encodeRows(ownRows), 'synthetic-owner', 'phone', f.now, prunedCount);
    } };
}

test('database worker produces a valid deletion snapshot, scopes accounts/devices, and captures only pre-read outbox IDs', async () => {
  const f = databaseFixture(1000, { lateEdit: true });
  const result = await f.run();
  assert.equal(result.errorMessage, '');
  assert.deepEqual(Array.from(result.mutationIds), ['captured']);
  assert.equal(f.tables.history_sync_outbox_v1.at(-1).mutation_id, 'late');
  const confirmed = f.codec.decodeRows(apply(f.base.rowsToUpsert, result.projection), f.now + 10).state;
  assert.equal(JSON.stringify(confirmed), JSON.stringify(f.merge.merge(f.merge.emptyState(), f.local, f.now + 10)));
  const reserved = f.transfer.decodeState(result.desiredBuffer);
  assert.equal(JSON.stringify(reserved), JSON.stringify(f.local));
  assert.deepEqual(f.stats.opens, ['local.db']);
  assert.equal(f.stats.stores, 0); assert.equal(f.stats.results, 0);
});

test('database worker fails closed on corrupt canonical data, missing chunks, retention, and range deletion', async () => {
  for (const reason of ['canonical', 'missing-chunk', 'retention', 'range']) {
    const f = databaseFixture(reason === 'retention' ? 10000 : 16);
    if (reason === 'retention') {
      const visit = { ...f.local.visits[0], visitId: 'h1:phone:overflow', nativeVisitId: 'overflow' };
      f.tables.history_sync_canonical_visits_v1.push({ account_uid: 'synthetic-owner',
        visit_id: visit.visitId, payload_json: JSON.stringify(visit) });
    }
    if (reason === 'canonical') f.tables.history_sync_canonical_visits_v1[0].payload_json = '{}';
    if (reason === 'missing-chunk') f.tables.blocks = f.tables.blocks.filter(r => r.recordKind !== 'snapshot_chunk');
    if (reason === 'range') f.tables.history_sync_outbox_v1[0].payload_json = JSON.stringify({ kind: 'delete_range' });
    const result = await f.run();
    assert.ok(result.errorMessage.length > 0, reason);
    assert.equal(result.projection, undefined, reason);
    assert.equal(result.mutationIds.length, 0, 'failed plans never acknowledge pending edits');
    assert.equal(f.stats.stores, 0); assert.equal(f.stats.results, 0);
  }
});

test('strict decode materializes only the newest head per device without dropping old rows or legacy visits', async () => {
  const f = fixture(40);
  const tablet = new f.codec.constructor('synthetic-owner', 'tablet');
  const rows = [];
  for (const codec of [f.codec, tablet]) {
    const first = codec.buildProjection(f.state, codec.decodeRows([], f.now), f.now);
    const next = codec.buildProjection(f.changed, codec.decodeRows(first.rowsToUpsert, f.now), f.now + 2);
    const both = apply(first.rowsToUpsert, next);
    // An equal generation still has a deterministic winner, even with newest slot first.
    if (codec === tablet) {
      const head = both.find(row => row.recordKind === 'snapshot_head' && JSON.parse(row.data).headSlot === 0);
      head.data = JSON.stringify({ ...JSON.parse(head.data), generation: 2 });
    }
    rows.push(...both.reverse());
  }
  const legacy = { ...f.state.visits[0], visitId: 'h1:phone:legacy', nativeVisitId: 'legacy' };
  const data = JSON.stringify(legacy);
  const rowId = f.codec.buildLegacyRowId('visit', legacy.visitId, data);
  rows.push({ rowId, recordKind: 'visit', logicalId: legacy.visitId, updatedAt: legacy.visitedAt, data });
  const expected = f.codec.decodeRows(rows, f.now + 3);
  assert.equal(expected.selectedHeads.length, 2);
  assert.ok(expected.selectedHeads.every(head => head.value.headSlot === 1));
  assert.ok(expected.state.visits.some(visit => visit.visitId === legacy.visitId));
  assert.equal(expected.legacyRowIds[0], rowId);
  const attempts = [];
  for (const name of ['materializeHead', 'materializeHeadCooperatively']) {
    const materialize = f.codec[name];
    f.codec[name] = function (head, ...args) {
      attempts.push([head.deviceId, head.generation, head.headSlot]);
      return materialize.call(this, head, ...args);
    };
  }
  const throttle = { async afterBatchItem() {}, async afterStage() {} };
  for (const decode of [
    () => f.codec.decodeRows(rows, f.now + 3, true),
    () => f.codec.decodeRowsCooperatively(rows, throttle, f.now + 3, true)
  ]) {
    attempts.length = 0;
    const strict = await decode();
    assert.deepEqual(attempts.sort(), [['phone', 2, 1], ['tablet', 2, 1]]);
    assert.equal(JSON.stringify(strict), JSON.stringify(expected));
    assert.equal(strict.rows.length, rows.length);
  }
});

test('compact visits are parsed once per chunk and inactive slots retain canonical validation', async () => {
  let visitParses = 0;
  let recordEncodes = 0;
  const f = fixture(100, {}, Date, {
    parse(text) {
      if (text.startsWith('{"visitId":')) visitParses++;
      return JSON.parse(text);
    },
    stringify(value) {
      if (value?.kind === 'v') recordEncodes++;
      return JSON.stringify(value);
    }
  });
  const changed = structuredClone(f.state);
  changed.visits[0].title = 'edited';
  const update = f.codec.buildProjection(changed, f.codec.decodeRows(f.base.rowsToUpsert, f.now), f.now + 2);
  const rows = apply(f.base.rowsToUpsert, update);
  visitParses = 0;
  recordEncodes = 0;
  f.codec.decodeRows(rows, f.now + 2, true);
  assert.equal(visitParses, 0, 'no visit-shaped JSON round trip inside a parsed chunk');
  assert.equal(recordEncodes, 0, 'canonical chunk bytes already cover the entire visit envelope');
  const old = rows.find(row => row.recordKind === 'snapshot_chunk' &&
    JSON.parse(row.data).records.some(record => record.logicalId === changed.visits[0].visitId &&
      record.data.title !== 'edited'));
  assert.ok(old);
  const chunk = JSON.parse(old.data);
  chunk.records[0].data.extra = 'invalid';
  old.data = JSON.stringify(chunk);
  const throttle = { async afterBatchItem() {}, async afterStage() {} };
  assert.throws(() => f.codec.decodeRows(rows, f.now + 2, true), /canonical/);
  await assert.rejects(f.codec.decodeRowsCooperatively(rows, throttle, f.now + 2, true), /canonical/);
});

test('shared visit validation and bucket assignment caches are decode-local and never mask corrupt peers', () => {
  const f = fixture(64);
  const tablet = new f.codec.constructor('synthetic-owner', 'tablet');
  const peer = tablet.buildProjection(f.state, tablet.decodeRows([], f.now), f.now).rowsToUpsert;
  const rows = f.base.rowsToUpsert.concat(peer);
  const canonical = f.codec.canonicalVisit;
  const digest = f.codec.sha256Hex;
  let validations = 0, bucketHashes = 0;
  f.codec.canonicalVisit = function (...args) { validations++; return canonical.apply(this, args); };
  f.codec.sha256Hex = function (text) {
    if (text.startsWith('v:h1:phone:')) bucketHashes++;
    return digest.call(this, text);
  };
  for (let run = 1; run <= 2; run++) {
    const decoded = f.codec.decodeRows(rows, f.now, true);
    assert.equal(decoded.state.visits.length, 64);
    assert.equal(validations, run * 64);
    assert.equal(bucketHashes, run * 64);
  }
  for (const change of [
    data => { data.extra = true; },
    data => { data.url = 'about:blank'; },
    data => { data.transition = 'invalid'; },
    data => { data.title = 'different but well-formed'; }
  ]) {
    const corrupt = structuredClone(peer);
    const row = corrupt.find(item => item.recordKind === 'snapshot_chunk');
    const chunk = JSON.parse(row.data);
    change(chunk.records[0].data);
    row.data = JSON.stringify(chunk);
    assert.throws(() => f.codec.decodeRows(f.base.rowsToUpsert.concat(corrupt), f.now, true),
      /invalid|canonical|incomplete/);
  }
});

test('a readable fallback slot cannot advance the browser checkpoint past an incomplete newer publication', async () => {
  const f = fixture(16);
  const next = f.codec.buildProjection(f.changed, f.codec.decodeRows(f.base.rowsToUpsert, f.now), f.now + 2);
  const refreshed = apply(f.base.rowsToUpsert, next);
  const newBlock = next.rowsToUpsert.find(row => row.recordKind === 'snapshot_chunk');
  assert.ok(newBlock);
  const incomplete = refreshed.filter(row => row.rowId !== newBlock.rowId);
  assert.equal(f.codec.decodeRows(incomplete, f.now + 2).selectedHeads[0].value.generation, 1,
    'keep the existing recovery slot readable');
  assert.throws(() => f.codec.decodeRows(incomplete, f.now + 2, true), /incomplete/);
  const throttle = { async afterBatchItem() {}, async afterStage() {} };
  await assert.rejects(f.codec.decodeRowsCooperatively(incomplete, throttle, f.now + 2, true), /incomplete/);
  assert.equal(f.codec.decodeRows(refreshed, f.now + 2, true).selectedHeads[0].value.generation, 2);
  assert.equal((await f.codec.decodeRowsCooperatively(refreshed, throttle, f.now + 2, true))
    .selectedHeads[0].value.generation, 2);
});

// A detached first publication from a retired device alongside an independently
// confirmed healthy device. All visit data is synthetic, including deletion evidence.
function detachedFixture() {
  const day = 86400000;
  let now = 1800000000000;
  class Time extends Date { static now() { return now; } }
  class Predicates {
    constructor(table) { this.table = table; }
    equalTo(key, value) {
      if (key === 'rowId') { this.rowId = value; return; }
      assert.equal(key, 'accountUid'); assert.equal(value, 'synthetic-owner');
    }
    beginsWith(key, value) { assert.equal(key, 'logicalId'); this.prefix = value; }
  }
  const f = fixture(12, { RdbPredicates: Predicates, SyncMode: { SYNC_MODE_CLOUD_FIRST: 6 } }, Time);
  const Store = f.load('data/sync/HuaweiSpaceHistoryRemoteStore.ets').HuaweiSpaceHistoryRemoteStore;
  const transfer = f.load('services/sync/AiraHistoryTaskpoolTransferCodec.ets').AiraHistoryTaskpoolTransferCodec;
  const old = new f.codec.constructor('synthetic-owner', 'retired');
  const ancient = f.merge.emptyState();
  ancient.visits = [{ ...f.state.visits[0], visitId: 'h1:retired:1', visitedAt: now - 100 * day }];
  ancient.tombstones = [{ visitId: f.state.visits[1].visitId, deletedAt: now - 99 * day }];
  const stale = old.buildProjection(ancient, old.decodeRows([], now), now - 90 * day).rowsToUpsert;
  const lost = stale.find(r => r.recordKind === 'snapshot_head');
  const healthy = structuredClone(f.state);
  const boundary = now - 50 * day;
  healthy.retentionFrontier = { cutoffAt: 0, boundaryVisitedAt: boundary, boundaryVisitId: 'b', updatedAt: now - 1 };
  healthy.tombstones = [{ visitId: 'h1:retired:1', deletedAt: now - 2 }];
  const valid = f.codec.buildProjection(healthy, f.codec.decodeRows([], now), now).rowsToUpsert;
  const tables = { heads: valid.filter(r => r.recordKind === 'snapshot_head').concat(lost),
    blocks: valid.filter(r => r.recordKind !== 'snapshot_head') };
  const known = JSON.parse(tables.heads[0].data).stateChecksum;
  const stats = { cloudBlocks: 0, decodes: 0, bytes: 0 };
  const db = {
    async queryWithoutRowCount(p, columns) {
      const found = tables[p.table].filter(r => (!p.prefix || r.logicalId.startsWith(p.prefix)) &&
        (!p.rowId || p.rowId === r.rowId));
      let i = -1;
      return { goToNextRow() { return ++i < found.length; }, getColumnIndex: name => columns.indexOf(name),
        getString(k) { const str = found[i][columns[k]]; if (columns[k] === 'data') stats.bytes += str.length; return str; },
        getLong(k) { return found[i][columns[k]]; }, close() {} };
    }
  };
  const open = (device = 'phone') => {
    const api = new Store('synthetic-owner', device, 'local', {});
    api.store = db;
    api.runCloudSync = async (_db, mode, fresh, names) => {
      assert.equal(mode, 6); assert.equal(fresh, true);
      if (names.includes('blocks')) stats.cloudBlocks++;
    };
    api.computeExecutor.decodePackedHuaweiHistoryRemoteState = async (_uid, _device, data, anchor, detachedAt) => {
      stats.decodes++;
      const rows = transfer.decodeRows(data);
      const decoded = f.codec.decodeRows(rows, now, true, anchor, detachedAt);
      return { state: decoded.state, legacyRowIds: [], packedRows: data };
    };
    return api;
  };
  const restore = () => tables.blocks.push(...stale.filter(r => r !== lost));
  return { ...f, tables, boundary, known, lost, stats, stale, open, restore, advance: () => { now += day; } };
}

test('a retired first Head beyond local retention is deferred, never acknowledged, then rejoined when Blocks arrive', async () => {
  const s = detachedFixture();
  const api = s.open();
  const key = await api.peekHeadChecksum(s.known, s.boundary);
  assert.equal(await api.tryReadLocalReplicaMatchingHead(key), undefined);
  assert.equal(s.stats.decodes, 0);
  const state = await api.readCloudBlocksAndDecode();
  assert.equal(s.stats.cloudBlocks, 1);
  assert.equal(state.visits.length, 12);
  assert.equal(state.tombstones.length, 1);
  const marker = api.consumeLastHeadChecksum();
  assert.match(marker, /^q1\//);
  assert.ok(!marker.includes(s.lost.rowId), 'orphan not in confirmed slot set');
  assert.equal(s.tables.heads.length, 2);
  const next = s.open();
  const bytes = s.stats.bytes;
  assert.equal(await next.peekHeadChecksum(marker, s.boundary), marker);
  assert.equal(s.stats.bytes - bytes, s.tables.heads.reduce((n,r) => n + r.data.length, 0));
  assert.equal(s.stats.cloudBlocks, 1);
  assert.throws(() => next.assertUnchangedHeads(s.tables.heads, [s.tables.heads[0]]), /更新/);
  s.restore();
  const repaired = s.open();
  const changed = await repaired.peekHeadChecksum(marker, s.boundary);
  assert.notEqual(changed, marker);
  const all = await repaired.tryReadLocalReplicaMatchingHead(changed);
  assert.equal(all.visits.length, 11);
  assert.equal(all.tombstones.length, 2);
  assert.equal(repaired.consumeLastHeadChecksum(), repaired.extractHeadChecksum(s.tables.heads));
});

test('a deferred Head gets a bounded cloud probe even if its generation never changes', async () => {
  const s = detachedFixture();
  const api = s.open();
  await api.peekHeadChecksum(s.known, s.boundary);
  await api.readCloudBlocksAndDecode();
  const marker = api.consumeLastHeadChecksum();
  s.advance();
  const next = s.open();
  const key = await next.peekHeadChecksum(marker, s.boundary);
  assert.notEqual(key, marker);
  assert.equal(await next.tryReadLocalReplicaMatchingHead(key), undefined);
  await next.readCloudBlocksAndDecode();
  assert.equal(s.stats.cloudBlocks, 2);
  assert.notEqual(next.consumeLastHeadChecksum(), marker);
});

test('never waive an own, unconfirmed, partial, recent, or multigeneration missing publication', async () => {
  const s = detachedFixture();
  for (const reason of ['own', 'no-checkpoint', 'unrelated', 'retained', 'recent', 'second', 'chunk', 'bucket', 'range']) {
    const api = s.open(reason === 'own' ? 'retired' : 'phone');
    const h = JSON.parse(s.lost.data);
    if (reason === 'second') h.generation++;
    if (reason === 'recent') h.generatedAt = s.now - 10000;
    if (reason === 'range') { h.counts.deleteRanges++; h.counts.tombstones--; }
    s.tables.heads[1] = { ...s.lost, updatedAt: h.generatedAt, data: JSON.stringify(h) };
    if (reason === 'bucket' || reason === 'chunk') {
      s.tables.blocks.push(s.stale.find(r => r.recordKind === 'snapshot_' + reason));
    }
    const checkpoint = reason === 'no-checkpoint' ? '' : reason === 'unrelated' ? '0'.repeat(64) : s.known;
    await api.peekHeadChecksum(checkpoint, reason === 'retained' ? 0 : reason === 'recent' ? s.now - 1 : s.boundary);
    await assert.rejects(api.readCloudBlocksAndDecode(), /快照|incomplete/, reason);
    if (reason === 'bucket' || reason === 'chunk') s.tables.blocks.pop();
  }
  assert.equal(s.stats.decodes, 0, 'do not normalize every URL when referenced rows are absent');
});

test('unresolved gaps are remembered across runs but a repaired replica wins immediately', async () => {
  const s = detachedFixture();
  let previous;
  const task = { async mark(stage, detail) { previous = { stage, detail }; } };
  const run = async () => {
    const api = s.open();
    const key = await api.peekHeadChecksum('', 0, { ...task, previous });
    return await api.tryReadLocalReplicaMatchingHead(key) ?? api.readCloudBlocksAndDecode({ ...task, previous });
  };
  await assert.rejects(run(), /快照/);
  assert.equal(previous.stage, 'reading');
  assert.equal(previous.detail.includes('retired'), false);
  const before = s.stats.bytes;
  await assert.rejects(run(), /快照/);
  assert.equal(s.stats.bytes - before, s.tables.heads.reduce((n, row) => n + row.data.length, 0),
    'a known missing block should cost the Head read and a single key lookup, with no history payloads');
  assert.equal(s.stats.cloudBlocks, 1);
  assert.equal(s.stats.decodes, 0);
  s.advance();
  await assert.rejects(run(), /快照/);
  assert.equal(s.stats.cloudBlocks, 2);
  s.restore();
  assert.equal((await run()).visits.length, 11);
  assert.equal(s.stats.cloudBlocks, 2);
});

test('re-admission needs a verified retained anchor even with a prior quarantine or an unchanged old checkpoint', async () => {
  const s = detachedFixture();
  const api = s.open();
  const v2 = api.extractHeadChecksum(s.tables.heads);
  assert.notEqual(await api.peekHeadChecksum(v2, s.boundary), v2, 'legacy checkpoint cannot skip first probe');
  await api.readCloudBlocksAndDecode();
  const q1 = api.consumeLastHeadChecksum();
  const healthy = s.tables.heads[0];
  const data = JSON.parse(healthy.data);
  const changed = { ...healthy, data: JSON.stringify({ ...data, stateChecksum: 'a'.repeat(64) }) };
  s.tables.heads[0] = changed;
  const next = s.open();
  const key = await next.peekHeadChecksum(q1, s.boundary);
  assert.equal(await next.tryReadLocalReplicaMatchingHead(key), undefined);
  await assert.rejects(next.readCloudBlocksAndDecode(), /快照/);
  s.tables.heads[0] = healthy;
  const reuse = s.open();
  await reuse.peekHeadChecksum(q1, s.boundary);
  const replaced = { ...s.lost, data: JSON.stringify({ ...JSON.parse(s.lost.data), generation: 2 }) };
  assert.throws(() => reuse.readableRows([healthy, replaced]), /更新/);
});

test('count pruning at 10000 keeps an exact worker projection, including a durable legacy age cutoff', () => {
  const f = databaseFixture(10000);
  const uid = 'synthetic-owner';
  const before = f.state;
  const local = f.merge.merge(f.merge.emptyState(), f.changed, f.now + 2);
  local.retentionFrontier.cutoffAt = f.now - 1000000;
  const boundary = local.retentionFrontier;
  f.tables.history_sync_retention_v1 = [{ account_uid: uid, cutoff_at: boundary.cutoffAt,
    boundary_visited_at: boundary.boundaryVisitedAt, boundary_visit_id: boundary.boundaryVisitId,
    updated_at: boundary.updatedAt }];
  f.tables.history_sync_canonical_visits_v1 = local.visits.map(v => ({ account_uid: uid,
    visit_id: v.visitId, payload_json: JSON.stringify(v) }));
  f.tables.history_sync_tombstones_v1 = [];
  f.tables.history_sync_outbox_v1 = [{ account_uid: uid, mutation_id: 'new', kind: 'upsert_visit',
    payload_json: JSON.stringify({ kind: 'upsert_visit', visit: f.changed.visits.at(-1) }) }];
  assert.ok(f.run().errorMessage, 'an unexplained frontier change still needs the full plan');
  f.reset();
  const plan = f.run(1);
  assert.equal(plan.errorMessage, '');
  assert.deepEqual(Array.from(plan.mutationIds), ['new']);
  assert.ok(f.counts().urlParses <= 10000, 'only normalize local visits once');
  const confirmed = f.codec.decodeRows(apply(f.base.rowsToUpsert, plan.projection), f.now + 3, true);
  const expected = f.merge.mergeKeepingPreferredVisits(before, local, f.now + 3);
  assert.ok(f.merge.sameState(confirmed.state, expected));
  assert.equal(confirmed.state.visits.length, 10000);
  assert.ok(!confirmed.state.visits.some(v => v.visitId === before.visits.at(-1).visitId));
  const row = f.tables.history_sync_canonical_visits_v1[3];
  const saved = row.payload_json;
  row.payload_json = JSON.stringify({ ...JSON.parse(saved), url: 'invalid' });
  assert.ok(f.run(1).errorMessage, 'normalization must never silently drop a visit from the published window');
  row.payload_json = saved;
  f.tables.history_sync_outbox_v1 = [];
  assert.equal(f.run(1).errorMessage, '', 'removing the last queued upsert must still publish the new boundary');
  const eligible = state => f.codec.collectDirtyBucketIndexes(state, f.now, ['new'], false, 1);
  for (const change of [
    s => { s.retentionFrontier.boundaryVisitId = 'wrong'; },
    s => { s.visits[0].visitedAt = boundary.boundaryVisitedAt - 1; },
    s => { s.visits.pop(); },
    s => { s.visits.push(before.visits.at(-1)); },
    s => { s.tombstones.push({ visitId: s.visits[0].visitId, deletedAt: f.now + 1 }); },
    s => { s.clearBefore = boundary.boundaryVisitedAt; }
  ]) {
    const state = structuredClone(local);
    change(state);
    assert.equal(eligible(state), undefined);
  }
  assert.equal(f.codec.collectDirtyBucketIndexes(local, f.now, [], true, 1), undefined);
  f.tables.history_sync_outbox_v1 = Array.from({ length: 33 }, (_, i) => {
    const kind = i === 32 ? 'clear_before' : 'upsert_visit';
    return { account_uid: uid, mutation_id: String(i), kind, payload_json: JSON.stringify({ kind }) };
  });
  assert.ok(f.run(1).errorMessage, 'a clear past the hint limit must prevent reuse');
});
