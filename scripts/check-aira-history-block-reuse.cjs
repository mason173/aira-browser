#!/usr/bin/env node
'use strict';

// Run the store's production read/repair, packing and publication boundaries.
// RDB, cloud, and compute are synthetic. No network or account data is used.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { test } = require('node:test');
const vm = require('node:vm');
const ts = require('./lib/deveco-typescript.cjs');
const filename = path.resolve(__dirname,
  '../AiraBrowser/entry/src/main/ets/data/sync/HuaweiSpaceHistoryRemoteStore.ets');
const code = ts.transpileModule(fs.readFileSync(filename, 'utf8'), {
  compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 }
}).outputText;
class AiraHistoryMirrorDecodeError extends Error {}

function fixture() {
  const stats = { packs: 0, cloud: [], queries: [] };
  const mod = { exports: {} };
  vm.runInNewContext(code, { module: mod, exports: mod.exports, Error, require(name) {
    if (name === '@kit.ArkData') return { relationalStore: { SyncMode: {
      SYNC_MODE_CLOUD_FIRST: 'cloud', SYNC_MODE_TIME_FIRST: 'time'
    } } };
    if (name.endsWith('/AiraSyncWorkThrottleService')) return { AiraSyncWorkThrottleService: class {} };
    if (name.endsWith('/AiraSyncJankProbe')) return { AiraSyncJankProbe: { endExtra() {}, markExtra() {} } };
    if (name.endsWith('/AiraSyncComputeExecutor')) return { AiraHistoryMirrorDecodeError,
      AiraSyncComputeExecutor: class {} };
    if (name.endsWith('/HuaweiSpaceRdbStoreOwner')) return {
      HUAWEI_SPACE_HISTORY_HEAD_TABLE: 'heads', HUAWEI_SPACE_HISTORY_BLOCK_TABLE: 'blocks'
    };
    if (name.endsWith('/HuaweiSpaceHistorySnapshotCodec')) return {
      huaweiHistoryPhysicalTable: kind => kind === 'snapshot_head' ? 'head' : 'block',
      HuaweiSpaceHistorySnapshotCodec: class {
        needsBlockCloudSync(rows, _device, missing) {
          if (rows.some(row => row.rowId === 'own')) return false;
          missing?.push('h2:' + 'a'.repeat(64));
          return true;
        }
      }
    };
    if (name.endsWith('/AiraHistoryTaskpoolTransferCodec')) return { AiraHistoryTaskpoolTransferCodec: {
      async encodeRowsCooperatively(rows) {
        stats.packs++;
        return new TextEncoder().encode(JSON.stringify(rows.map(row => row.rowId))).buffer;
      }
    } };
    return {};
  } }, { filename });
  const row = (deviceId, generation) => ({
    rowId: deviceId + '-head', recordKind: 'snapshot_head', logicalId: deviceId + ':head:0',
    data: JSON.stringify({ deviceId, generation, stateChecksum: 'state-' + generation }), updatedAt: generation
  });
  const state = { heads: [row('phone', 1), row('peer', 1)],
    blocks: [{ rowId: 'peer', logicalId: 'peer:chunk:0' }], onRefresh() {} };
  const store = new mod.exports.HuaweiSpaceHistoryRemoteStore('owner', 'phone', 'test', {});
  store.store = {};
  store.logStage = () => {};
  store.runCloudSync = async (_store, mode, fresh, tables) => {
    assert.equal(fresh, true);
    stats.cloud.push(mode + ':' + tables.join(','));
    if (mode === 'cloud' && tables.includes('blocks')) state.onRefresh();
  };
  store.readRawRows = async (_db, table, _ids, prefix) => {
    stats.queries.push(prefix || table);
    return state[table].filter(r => !prefix || r.logicalId.startsWith(prefix));
  };
  const repair = () => state.blocks.push({ rowId: 'own', logicalId: 'phone:chunk:0' });
  const unpack = bytes => JSON.parse(new TextDecoder().decode(bytes));
  return { store, state, stats, repair, row, unpack };
}

test('worker fallback reuses one repaired local replica and repacks only after transfer', async () => {
  const { store, state, stats, repair, unpack } = fixture();
  state.onRefresh = repair;
  await store.peekHeadChecksum();
  assert.equal(await store.preparePackedReplicaRows(true), true);
  assert.equal(await store.preparePackedReplicaRows(true), true);
  assert.equal(stats.packs, 1);
  const first = store.takePackedReplicaRows();
  assert.deepEqual(unpack(first), ['phone-head', 'peer-head', 'own']);
  structuredClone(first, { transfer: [first] });
  assert.equal(await store.preparePackedReplicaRows(true), true);
  assert.deepEqual(unpack(store.takePackedReplicaRows()), ['phone-head', 'peer-head', 'own']);
  assert.equal(stats.packs, 2);
  assert.equal(stats.queries.filter(query => query === 'phone:').length, 2);
  const full = await store.repackFreshReplicaRows(true);
  assert.deepEqual(unpack(full), ['phone-head', 'peer-head', 'peer', 'own']);
  assert.equal(await store.repackFreshReplicaRows(true), full);
  assert.equal(stats.packs, 3);
  assert.deepEqual(stats.cloud, ['cloud:heads', 'cloud:blocks']);
});

test('an unresolved gap reaches the journal after a single cloud repair and a fresh peek retries', async () => {
  const { store, stats, state, repair } = fixture();
  await store.peekHeadChecksum();
  for (let attempt = 0; attempt < 2; attempt++) assert.equal(await store.preparePackedReplicaRows(true), false);
  const marks = [];
  await assert.rejects(store.readCloudBlocksAndDecode({ async mark(...args) { marks.push(args); } }),
    AiraHistoryMirrorDecodeError);
  assert.equal(marks.length, 1);
  assert.match(marks[0][1], /^missing\/[0-9]+\/h2:/);
  assert.equal(stats.packs, 0);
  assert.deepEqual(stats.cloud, ['cloud:heads', 'cloud:blocks']);
  assert.equal(stats.queries.filter(query => query === 'phone:').length, 2);
  state.onRefresh = repair;
  await store.peekHeadChecksum();
  assert.equal(await store.preparePackedReplicaRows(true), true);
  assert.deepEqual(stats.cloud, ['cloud:heads', 'cloud:blocks', 'cloud:heads', 'cloud:blocks']);
});

test('a transport error cannot be disguised as missing data or start another transfer on fallback', async () => {
  const { store, stats, state } = fixture();
  const failure = new Error('cloud unavailable');
  state.onRefresh = () => { throw failure; };
  await store.peekHeadChecksum();
  await assert.rejects(store.preparePackedReplicaRows(true), e => e === failure);
  await assert.rejects(store.readCloudBlocksAndDecode(), e => e === failure);
  assert.deepEqual(stats.cloud, ['cloud:heads', 'cloud:blocks']);
  assert.equal(stats.packs, 0);
});

test('a changed peer during repair prevents packing and makes the previous buffer unusable', async () => {
  const { store, state, row, repair } = fixture();
  await store.peekHeadChecksum();
  state.onRefresh = () => { repair(); state.heads[1] = row('peer', 2); };
  await assert.rejects(store.preparePackedReplicaRows(true), /已更新/);
  assert.equal(store.takePackedReplicaRows(), undefined);
});

test('a new Head probe invalidates the previous successful read and pack', async () => {
  const { store, state, stats, repair } = fixture();
  repair();
  await store.peekHeadChecksum();
  await store.preparePackedReplicaRows(true);
  state.blocks.pop();
  await store.peekHeadChecksum();
  assert.equal(store.takePackedReplicaRows(), undefined);
  assert.equal(await store.preparePackedReplicaRows(true), false);
  assert.equal(store.peekFreshReplicaRows(), undefined);
  assert.deepEqual(stats.cloud, ['cloud:heads', 'cloud:heads', 'cloud:blocks']);
});

test('an overdue quarantine cannot use a complete own replica and rechecks Heads after Blocks', async () => {
  const { store, state, stats, repair, row } = fixture();
  repair();
  await store.peekHeadChecksum();
  // Equivalent to an expired q1 after inspectDetachedHeads has rejected the old deadline.
  store.detached = [{ rowId: 'retired-head', prefix: 'retired:' }];
  store.detachedUntil = 0;
  state.onRefresh = () => { state.heads[1] = row('peer', 2); };
  assert.equal(await store.preparePackedReplicaRows(true), false);
  await assert.rejects(store.readCloudBlocksAndDecode(), /已更新/);
  assert.deepEqual(stats.cloud, ['cloud:heads', 'cloud:blocks', 'cloud:heads']);
  assert.equal(stats.packs, 0);
});

test('a publication discards the pre-write pack and confirms against a new cloud Head', async () => {
  const { store, state, stats, repair, row } = fixture();
  state.onRefresh = repair;
  await store.peekHeadChecksum();
  assert.equal(await store.preparePackedReplicaRows(true), true);
  const next = row('phone', 2);
  store.stageProjection = async () => { state.heads[0] = next; return 1; };
  const projection = {
    targetHeadRowId: next.rowId, targetDeviceId: 'phone', targetGeneration: 2, targetStateChecksum: 'state-2',
    rowsToUpsert: [{ rowId: 'own', recordKind: 'snapshot_chunk' }, next],
    rowIdsToDeleteBeforePublish: [], legacyRowIdsToDeleteAfterConfirmation: []
  };
  await store.writePreparedProjection(projection, {});
  assert.deepEqual(stats.cloud, ['cloud:heads', 'cloud:blocks', 'time:blocks,heads', 'cloud:heads']);
  assert.equal(store.takePackedReplicaRows(), undefined);
  assert.equal(store.peekFreshReplicaRows(), undefined);
});
