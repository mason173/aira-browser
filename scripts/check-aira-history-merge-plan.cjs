#!/usr/bin/env node
'use strict';

// The independently implemented cooperative path is an executable reference for
// worker plans. Count URL parses and sorts directly so timing and hardware do not matter.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const { test } = require('node:test');
const ts = require('./lib/deveco-typescript.cjs');
const filename = path.resolve(__dirname, '../AiraBrowser/entry/src/main/ets/services/sync/HistorySyncMergeService.ets');
const source = ts.transpileModule(fs.readFileSync(filename, 'utf8'), {
  compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 }
}).outputText;
const now = 1700000000000;
const throttle = { async afterStage() {}, async afterBatchItem() {} };

function fixture(limit = 10000) {
  const stats = { parses: 0, sorts: 0 };
  const exports = {};
  const context = vm.createContext({ exports, stats, Error, require(id) {
    if (id.endsWith('/HistorySyncModels')) return { HISTORY_SYNC_MAX_VISITS: limit };
    if (id === '@ohos.url') return { default: { URL: { parseURL(text) { stats.parses++; return new URL(text); } } } };
    throw Error('unexpected import ' + id);
  } });
  vm.runInContext('const sort = Array.prototype.sort; Array.prototype.sort = function(compare) {' +
    'stats.sorts++; return sort.call(this, compare); };', context);
  vm.runInContext(source, context, { filename });
  return { service: new exports.HistorySyncMergeService(), stats };
}

function visit(id, at = now - id) {
  return { visitId: 'h1:d:' + id, clientId: 'd', nativeVisitId: String(id), title: 'visit ' + id,
    visitedAt: at, url: 'https://EXAMPLE.invalid:443/' + (id % 29), source: 'local' };
}
const range = (id, start, end) => ({ rangeId: String(id), url: 'https://EXAMPLE.invalid:443/1',
  startedAt: start, endedAt: end, seq: 2 });
const tomb = (id, at) => ({ visitId: 'h1:d:' + id, deletedAt: at });
async function compare(service, remote, local) {
  const before = JSON.stringify([remote, local]);
  const expected = await service.mergeKeepingPreferredVisitsCooperatively(remote, local, throttle, now);
  const plan = service.planMergeKeepingPreferredVisits(remote, local, now);
  assert.equal(JSON.stringify(plan.merged), JSON.stringify(expected));
  assert.equal(JSON.stringify(service.mergeKeepingPreferredVisits(remote, local, now)), JSON.stringify(expected));
  for (const [state, flag] of [[remote, plan.remoteWriteRequired], [local, plan.localApplyRequired]]) {
    assert.equal(flag, !(await service.sameStateCooperatively(expected, state, throttle)));
    assert.equal(flag, !service.sameState(expected, state));
  }
  assert.equal(JSON.stringify([remote, local]), before);
  return plan;
}

test('an unchanged 10k mirror parses each distinct URL once and never sorts sorted input again', () => {
  const { service, stats } = fixture();
  const remote = service.emptyState();
  remote.visits = Array.from({ length: 10000 }, (_, index) => visit(index));
  remote.deleteRanges = [range(1, 0, 1)];
  const local = structuredClone(remote);
  const plan = service.planMergeKeepingPreferredVisits(remote, local, now);
  assert.equal(plan.localApplyRequired, false);
  assert.equal(plan.remoteWriteRequired, false);
  assert.equal(plan.merged.visits.length, 10000);
  assert.equal(stats.parses, 29);
  assert.equal(stats.sorts, 0);
  local.visits[0].url = 'file:///ignored';
  assert.equal(service.planMergeKeepingPreferredVisits(remote, local, now).localApplyRequired, true);
});

test('deletion facts retain their original wire order while comparison uses normalized order', async () => {
  const { service } = fixture();
  const remote = service.emptyState();
  remote.tombstones = [tomb(8, 4)];
  remote.deleteRanges = [range('z', 2, 4)];
  const local = service.emptyState();
  local.tombstones = [tomb(1, 1), tomb(8, 8)];
  local.deleteRanges = [range('a', 1, 2), ...remote.deleteRanges];
  const plan = await compare(service, remote, local);
  assert.equal(plan.localApplyRequired, false);
  assert.equal(plan.remoteWriteRequired, true);
  assert.equal(plan.merged.tombstones[0].visitId, 'h1:d:8');
  const prior = JSON.stringify(plan.merged);
  const normalized = service.normalize(local);
  const next = service.mergeNormalized(plan.merged, normalized, now);
  assert.equal(JSON.stringify(next), JSON.stringify(await service.mergeCooperatively(plan.merged, local, throttle, now)));
  assert.equal(JSON.stringify(plan.merged), prior);
});

test('single-side duplicates and range conflicts still stop sync, remote preference is cross-side only', async () => {
  const { service } = fixture();
  const remote = service.emptyState();
  remote.visits = [visit(2), visit(1), visit(2)];
  const local = service.emptyState();
  local.visits = [visit(2, now + 1)];
  assert.throws(() => service.merge(remote, local, now), /历史访问标识/);
  const plan = await compare(service, remote, local);
  assert.equal(plan.merged.visits[0].nativeVisitId, '1');
  assert.equal(plan.remoteWriteRequired, false);
  assert.equal(plan.localApplyRequired, true);
  assert.throws(() => service.assertNoDetachedReplay(plan.merged, local, now), /暂停导入/);
  remote.visits.push(visit(2, now + 1));
  assert.throws(() => service.planMergeKeepingPreferredVisits(remote, local, now), /历史访问标识/);
  assert.throws(() => service.planMergeKeepingPreferredVisits(local, remote, now), /历史访问标识/);
  remote.visits = [];
  remote.deleteRanges = [range('r', 0, 3)];
  local.deleteRanges = [range('r', 0, 4)];
  assert.throws(() => service.planMergeKeepingPreferredVisits(remote, local, now), /历史删除范围/);
});

test('mixed ordering, ties, malformed inputs, retention and explicit deletion match cooperative output', async () => {
  const { service } = fixture(9);
  for (let pass = 0; pass < 30; pass++) {
    const [remote, local] = [service.emptyState(), service.emptyState()];
    for (let i = 0; i < 48; i++) {
      const id = (i * 17 + pass) % 48;
      const value = visit(id, now - (id % 6));
      if (id % 9 === 0) value.url = 'javascript:void(0)';
      if (id % 13 === 0) value.visitId = 'invalid';
      if (i % 3) local.visits.push(value);
      if (i % 4) remote.visits.push({ ...value, title: 'remote' });
    }
    remote.tombstones = [tomb(1, 1), tomb(6, 8), tomb(1, 4)];
    local.tombstones = [tomb(16, 1), tomb(6, 9)];
    local.deleteRanges = [range('r', now - 1, now), range('invalid', 6, 1)];
    remote.clearBefore = pass % 2 ? now - 3 : 0;
    remote.retentionFrontier = { cutoffAt: now - 4, boundaryVisitedAt: now - 2, boundaryVisitId: 'h1:d:10', updatedAt: 7 };
    local.retentionFrontier = { cutoffAt: 1, boundaryVisitedAt: now - 3, boundaryVisitId: 'h1:d:20', updatedAt: 10 };
    await compare(service, remote, local);
  }
});
