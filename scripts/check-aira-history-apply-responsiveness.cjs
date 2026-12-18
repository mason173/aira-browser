#!/usr/bin/env node
'use strict';

// Run the real history apply loops against synthetic RDB cursors. Count work between
// event-loop turns instead of comparing wall times on different development machines.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { test } = require('node:test');
const { spawn } = require('node:child_process');
const { createInterface } = require('node:readline');
const vm = require('node:vm');
const ts = require('./lib/deveco-typescript.cjs');
const file = path.resolve(__dirname, '../AiraBrowser/entry/src/main/ets/data/database/BrowserDatabase.ets');
const source = ts.createSourceFile(file + '.ts', fs.readFileSync(file, 'utf8'), ts.ScriptTarget.Latest, true);
const owner = source.statements.find(node => node.name?.text === 'BrowserDatabase');
const methods = owner.members.filter(node => node.name && [
  'historyWriteTail', 'acquireHistoryWrite',
  'applyHuaweiSpaceHistorySyncStateMutation', 'applyHistorySyncVisitUpsert',
  'applyHistorySyncBootstrapMutation', 'applyHistorySyncExchangeMutation', 'applyHistorySyncChangesInStore',
  'applyHistorySyncVisitBatches', 'applyHistorySyncVisitBatch', 'queryHistorySyncVisitBatch', 'insertHistorySyncVisits',
  'upsertHistorySyncState', 'deleteHistorySyncOutboxMutationsInStore',
  'persistHistorySyncTombstone', 'deleteHistorySyncCanonicalVisit', 'persistHistorySyncClearBefore',
  'persistHistorySyncDeleteRange',
  'deleteHistoryVisitBySyncIdInStore', 'deleteHistorySyncRangeInStore', 'deleteHistorySyncBeforeInStore',
  'deleteRemoteHistoryProjectionInStore', 'deleteHydratedHistoryVisitEvents', 'recalculateHistoryUrlAggregate',
  'findHistoryVisitEventBySyncId', 'findHistoryUrlById', 'findHistoryUrlByHash', 'toHistoryUrlValues',
  'createHistoryVisitsByUrlIdPredicates', 'createHistoryUrlIdPredicates', 'createHistoryUrlHashPredicates',
  'readHistorySyncRetentionBoundaryInStore', 'advanceHistorySyncRetentionFromRemotePrune',
  'persistHistorySyncRetentionFrontier', 'prepareHistorySyncEnrollmentMutation', 'enrollHistorySyncBatch',
  'mapHistoryVisitEventRows', 'hydrateHistoryVisits', 'chunkHistoryUrlIds', 'mapHistoryUrlRows',
  'mergeHistoryVisitWithUrlRecord', 'buildHistorySyncVisitId', 'buildHistorySyncVisitUpsert',
  'createHistorySyncMutationId', 'toHistoryVisitValues', 'createHistoryVisitIdPredicates', 'enqueueHistoryVisitUpsert',
  'insertHistorySyncMutation',
  'readHistorySyncIds', 'listHistorySyncOutboxMutationIds',
  'prepareHuaweiHistoryVisits', 'prepareHuaweiHistoryTombstones', 'sameHistorySyncVisit',
  'yieldHistorySyncReadBatch', 'settleHistorySyncBeforeApply', 'historySyncWriteBatchSize',
  'normalizeHistoryUrl', 'resolveHistoryTitle', 'resolveHistoryHost',
  'resolveHistoryOrigin', 'hashHistoryUrl', 'createHistoryUrlId'
].includes(node.name.text));
const settings = source.statements.filter(node => ts.isVariableStatement(node) &&
  node.declarationList.declarations.some(item => item.name.text.startsWith('HISTORY_SYNC_PREPARE_') ||
    item.name.text.startsWith('HISTORY_SYNC_VISIT_WRITE_') ||
    ['HISTORY_SYNC_SETTLE_POLL_MS', 'HISTORY_SYNC_SETTLE_MAX_WAIT_MS',
      'HISTORY_SYNC_DELETE_ID_BATCH_SIZE', 'HISTORY_HYDRATE_URL_ID_BATCH_SIZE',
      'HISTORY_SYNC_RETENTION_FRONTIER_GRANULARITY_MS'].includes(item.name.text)));
const code = ts.transpileModule(settings.map(node => node.getText(source)).join('\n') +
  '\nexport class Database {\n' + methods.map(node => node.getText(source)).join('\n') + '\n}', {
  compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2021 }
}).outputText;

function visit(id) {
  return { visitId: 'h1:phone:' + id, clientId: 'phone', nativeVisitId: String(id),
    title: 'record ' + id, url: 'https://example.invalid/' + id, visitedAt: 1000 + id,
    transition: 'link', referrer: '', deviceName: 'phone', source: 'local' };
}

function fixture(local, tombstones = []) {
  const stats = { serializations: 0, readBurst: 0, maxBurst: 0, yields: 0, waitsInTransaction: 0,
    begins: 0, commits: 0, rollbacks: 0, openCursors: 0, writes: [] };
  const ownerById = new Map(local.map(v => [v.visitId, 'account']));
  const deleted = new Set(tombstones.map(t => t.visitId));
  let transaction = false;
  const store = {
    async queryWithoutRowCount(predicates, [column]) {
      assert.equal(transaction, false);
      assert.ok(predicates.filters.some(([key, value]) => key.endsWith('uid') && value === 'account'));
      const rows = column === 'sync_id' ?
        [...ownerById].filter(([, uid]) => uid === 'account').map(([id]) => id) :
        column === 'mutation_id' ? local.map(v => 'mutation:' + v.visitId) : [...deleted];
      let cursor = -1;
      stats.openCursors++;
      return {
        getColumnIndex: () => 0, goToNextRow: () => ++cursor < rows.length,
        getString() { stats.maxBurst = Math.max(stats.maxBurst, ++stats.readBurst); return rows[cursor]; },
        close() { stats.openCursors--; }
      };
    },
    beginTransaction() { assert.equal(stats.openCursors, 0); transaction = true; stats.begins++; },
    commit() { transaction = false; stats.commits++; }
  };
  const context = {
    exports: {}, AiraSyncJankProbe: { mark() {}, end() {}, endExtra() {} }, hilog: { error() {} }, DOMAIN: 0, TAG: 'fixture',
    sharedBrowsingActivitySignal: {
      isInteracting: () => !!stats.scrolling, isBrowsingRecently: () => !!stats.scrolling
    },
    relationalStore: { ConflictResolution: { ON_CONFLICT_REPLACE: 'REPLACE' }, RdbPredicates: class {
      filters = [];
      constructor(table) { this.table = table; }
      equalTo(...args) { this.filters.push(args); }
      in(...args) { this.filters.push(args); }
      between(column, from, to) { this.filters.push([column, [from, to], 'range']); }
      orderByDesc(column) { this.order = ' ORDER BY ' + column + ' DESC'; }
      limitAs(n) { this.limit = ' LIMIT ' + n; }
    } },
    HISTORY_SYNC_TOMBSTONES_TABLE: 'tombstones', HISTORY_VISITS_TABLE: 'visits', HISTORY_SYNC_OUTBOX_TABLE: 'outbox',
    HISTORY_SYNC_MAX_VISITS: 10000,
    JSON: { stringify(value) { stats.serializations++; return JSON.stringify(value); } },
    setTimeout(callback) {
      if (transaction) stats.waitsInTransaction++;
      stats.readBurst = 0;
      stats.yields++;
      stats.onYield?.();
      queueMicrotask(callback);
    }
  };
  vm.runInNewContext(code, context);
  const db = new context.exports.Database();
  db.getStore = async () => store;
  db.describeError = error => error.message;
  db.rollbackHistoryTransaction = (_store, started) => { assert.ok(started); stats.rollbacks++; transaction = false; };
  db.readHistorySyncCanonicalVisits = async () => local;
  db.normalizeHistorySyncUrl = url => url;
  db.resolveDayBucketLabel = () => 'day';
  db.isHistorySyncVisitBehindFrontier = async (_store, _uid, item) => {
    assert.ok(transaction);
    return deleted.has(item.visitId) || item.visitedAt < (stats.cutoff ?? 0);
  };
  db.persistHistorySyncCanonicalVisit = async (_store, _uid, item, replace) => {
    assert.ok(transaction);
    stats.writes.push(['canonical', item.visitId, replace]);
  };
  db.findHistoryVisitEventBySyncId = async (_store, id) =>
    ownerById.has(id) ? { syncAccountUid: ownerById.get(id), syncId: id } : undefined;
  db.rehomeHistoryVisitSyncAccount = async (_store, item) => stats.writes.push(['rehome', item.syncId]);
  db.upsertHistoryVisitInStore = async (_store, item) => stats.writes.push(['insert', item.syncId]);
  db.persistHistorySyncTombstone = async (_store, _uid, id) => { deleted.add(id); stats.writes.push(['delete', id]); };
  db.deleteHistoryVisitBySyncIdInStore = async () => 1;
  db.persistHistorySyncClearBefore = db.persistHistorySyncRetentionFrontier = async () => {};
  db.deleteHistorySyncBeforeInStore = db.deleteHistoryVisitsBehindRetentionFrontierInStore = async () => 0;
  return {
    db, stats, ownerById, deleted, store, context,
    apply: (visits, removed = [], previous = local) => db.applyHuaweiSpaceHistorySyncStateMutation('account', {
      visits, tombstones: removed, deleteRanges: [], clearBefore: 0, retentionFrontier: {}
    }, previous)
  };
}

// Node 18 CI has no built-in SQLite. Run the production SQL on one isolated
// SQLite connection, with the app's schema and parameter binding, no database files.
async function sqlFixture(t) {
  const f = fixture([]);
  const python = spawn('python3', ['-u', '-c', [
    'import sys,json,sqlite3',
    'db=sqlite3.connect(":memory:", isolation_level=None)',
    'db.row_factory=sqlite3.Row',
    'for line in sys.stdin:',
    '  try:',
    '    sql,args=json.loads(line)',
    '    print(json.dumps([dict(row) for row in db.execute(sql,args)]))',
    '  except Exception as ex: print(json.dumps({"error":str(ex)}))'
  ].join('\n')]);
  const lines = createInterface({ input: python.stdout })[Symbol.asyncIterator]();
  t.after(() => python.stdin.end());
  const sql = async (statement, args = []) => {
    python.stdin.write(JSON.stringify([statement, args]) + '\n');
    const result = JSON.parse((await lines.next()).value);
    if (result.error) throw new Error(result.error);
    return result;
  };
  const schema = source.statements.filter(node => ts.isVariableStatement(node) &&
    node.declarationList.declarations.some(item =>
      /^HISTORY_(?:URLS_TABLE|URL_COLUMNS|URL_SCHEMA_SQL|VISITS_TABLE|VISIT_COLUMNS|VISIT_SCHEMA_SQL|SYNC_SCHEMA_SQL|SYNC_STATE_TABLE)$/.test(item.name.text) ||
      /^(AIRA_HISTORY_ENROLLMENT_TABLE|HUAWEI_HISTORY_REMOTE_HEAD_TABLE)$/.test(item.name.text)));
  const reader = fs.readFileSync(path.join(path.dirname(file), 'HistorySyncSnapshotReader.ets'), 'utf8');
  const readerTables = [...reader.matchAll(/export const (HISTORY_SYNC_\w+_TABLE) = '([^']+)'/g)];
  for (const [, name, value] of readerTables) f.context[name] = value;
  const compiled = ts.transpileModule(schema.map(node => node.getText(source)).join('\n') +
    '\nconst statements = [...HISTORY_URL_SCHEMA_SQL,...HISTORY_VISIT_SCHEMA_SQL,...HISTORY_SYNC_SCHEMA_SQL];',
    { compilerOptions: { target: ts.ScriptTarget.ES2021 } }).outputText;
  const statements = vm.runInNewContext(compiled + '\nstatements', f.context);
  for (const statement of statements) await sql(statement);
  const stats = { statements: 0, maxBinds: 0, maxChars: 0, cursors: 0 };
  let barrier = Promise.resolve();
  const { beginTransaction, commit } = f.store;
  const rollback = f.db.rollbackHistoryTransaction;
  f.store.beginTransaction = () => { beginTransaction(); barrier = sql('BEGIN'); };
  f.store.commit = () => { commit(); barrier = sql('COMMIT'); };
  f.db.rollbackHistoryTransaction = (...args) => { rollback(...args); barrier = sql('ROLLBACK'); };
  const run = async (statement, args) => {
    await barrier;
    stats.statements++;
    stats.maxBinds = Math.max(stats.maxBinds, args.length);
    stats.maxChars = Math.max(stats.maxChars, args.join('').length);
    return sql(statement, args);
  };
  f.store.executeSql = run;
  f.store.querySql = async (...args) => {
    const rows = await run(...args);
    let index = -1;
    stats.cursors++;
    return { goToNextRow: () => ++index < rows.length, getColumnIndex: name => name,
      getLong: key => rows[index][key], getString: key => rows[index][key], isColumnNull: key => rows[index][key] === null,
      close() { stats.cursors--; } };
  };
  return { ...f, sql, counts: stats, settled: () => barrier };
}

// Use real storage for the exchange, cursor, acknowledgements and deletion
// frontiers. Thin predicate adapters translate ArkData operations to SQLite.
async function httpFixture(t) {
  const f = await sqlFixture(t);
  const { store, db } = f;
  function where(p) {
    return p.filters.map(([name, value, mode]) => mode === 'range' ? name + ' BETWEEN ? AND ?' :
      Array.isArray(value) ? name + ' IN (' + value.map(() => '?').join(',') + ')' : name + '=?').join(' AND ');
  }
  const args = p => p.filters.flatMap(([, value]) => value);
  store.query = (p, cols) => store.querySql('SELECT ' + cols.join(',') + ' FROM ' + p.table +
    ' WHERE ' + where(p) + (p.order || '') + (p.limit || ''), args(p));
  store.delete = async p => {
    await store.executeSql('DELETE FROM ' + p.table + ' WHERE ' + where(p), args(p));
    return (await f.sql('SELECT changes() AS n'))[0].n;
  };
  store.update = (values, p) => store.executeSql('UPDATE ' + p.table + ' SET ' +
    Object.keys(values).map(k => k + '=?').join(',') + ' WHERE ' + where(p), [...Object.values(values), ...args(p)]);
  store.insert = (table, row, conflict = 'ABORT') => store.executeSql('INSERT OR ' + conflict + ' INTO ' + table +
    '(' + Object.keys(row).join(',') + ') VALUES (' + Object.keys(row).map(() => '?').join(',') + ')',
    Object.values(row));
  store.batchInsertWithConflictResolution = async (table, rows, conflict) => {
    for (const row of rows) await store.insert(table, row, conflict);
  };
  delete db.persistHistorySyncTombstone;
  delete db.persistHistorySyncClearBefore;
  delete db.persistHistorySyncRetentionFrontier;
  delete db.deleteHistoryVisitBySyncIdInStore;
  delete db.findHistoryVisitEventBySyncId;
  delete db.deleteHistorySyncBeforeInStore;
  db.readHistorySyncRetentionFrontier = async () => ({ cutoffAt: 0, boundaryVisitedAt: 0, boundaryVisitId: '', updatedAt: 0 });
  f.bootstrap = (visits, overrides = {}, reset = false) => db.applyHistorySyncBootstrapMutation('account', 'client',
    { visits, clearBefore: 0, deletedVisitIds: [], deleteRanges: [], hasMore: false, bootstrapHead: 10, ...overrides },
    reset);
  f.exchange = (changes, nextCursor, acknowledgements = [], removeAcknowledged = true) =>
    db.applyHistorySyncExchangeMutation('account', 'client', { changes, nextCursor, acknowledgements }, removeAcknowledged);
  return f;
}

const upsert = item => ({ kind: 'upsert_visit', visit: item, visitId: item.visitId });

test('cloud and personal-server bootstrap and exchange are bounded, ordered and never sleep under the write lock', async t => {
  const f = await httpFixture(t);
  f.stats.scrolling = true;
  f.stats.onYield = () => { f.stats.scrolling = false; };
  const visits = Array.from({ length: 500 }, (_, i) => ({ ...visit(i), url: 'https://example.invalid/same' }));
  assert.equal(await f.bootstrap(visits, { hasMore: true, nextKey: { updatedSeq: 42, visitId: 'resume' } }), 500);
  await f.settled();
  assert.equal(f.stats.writes.length, 0, 'bootstrap must use real bulk writes');
  assert.ok(f.counts.statements <= 70);
  assert.ok(f.stats.yields > 0);
  assert.equal(f.stats.waitsInTransaction, 0);
  const state = () => f.sql('SELECT initialized,cursor,bootstrap_head,bootstrap_after_updated_seq,bootstrap_after_visit_id FROM history_sync_state_v1');
  assert.deepEqual(await state(), [{ initialized: 0, cursor: 0, bootstrap_head: 10,
    bootstrap_after_updated_seq: 42, bootstrap_after_visit_id: 'resume' }]);
  t.diagnostic('500 bootstrap visits: ' + f.counts.statements + ' SQL calls');
  assert.equal(await f.bootstrap([visits[499]]), 0);
  await f.settled();
  assert.equal((await state())[0].cursor, 10);
  const before = f.counts.statements;
  const changes = Array.from({ length: 200 }, (_, i) => upsert(visit(i + 500)));
  assert.equal(await f.exchange(changes, 210), 200);
  await f.settled();
  assert.ok(f.counts.statements - before <= 31);
  t.diagnostic('200 exchange visits: ' + (f.counts.statements - before) + ' SQL calls');
  assert.equal(f.stats.writes.length, 0);
  assert.equal(f.stats.waitsInTransaction, 0);
  assert.equal(f.counts.cursors, 0);
  assert.equal((await state())[0].cursor, 210);
  assert.equal((await f.sql('SELECT sum(visit_count) AS n FROM history_urls'))[0].n, 700);
});

test('an exchange drains visits before each delete and keeps the first accepted canonical identity across providers', async t => {
  const f = await httpFixture(t);
  assert.equal(await f.bootstrap([visit(1), visit(2), visit(3)], { deletedVisitIds: [visit(2).visitId] }), 2);
  await f.settled();
  await f.sql("UPDATE history_visits SET id='old', sync_account_uid='previous' WHERE sync_id=?", [visit(3).visitId]);
  const revised = { ...visit(3), title: 'changed remotely' };
  const changes = [upsert(visit(2)), upsert(revised), upsert(visit(4)),
    { kind: 'delete_visit', visitId: visit(4).visitId },
    upsert(visit(4)), upsert(visit(5)),
    { kind: 'delete_range', rangeId: 'r', url: visit(5).url, startedAt: 1005, endedAt: 1005, seq: 11 },
    upsert(visit(5)), { kind: 'clear_before', clearBefore: 1001 }, upsert(visit(1)), upsert(visit(6))];
  assert.equal(await f.exchange(changes, 40), 6);
  await f.settled();
  const rows = await f.sql('SELECT id,sync_id,sync_account_uid FROM history_visits ORDER BY sync_id');
  assert.equal((await f.sql('SELECT sum(visit_count) AS n FROM history_urls'))[0].n, 2);
  assert.deepEqual(rows, [{ id: 'old', sync_id: visit(3).visitId, sync_account_uid: 'account' },
    { id: visit(6).visitId, sync_id: visit(6).visitId, sync_account_uid: 'account' }]);
  const canonical = await f.sql('SELECT payload_json FROM history_sync_canonical_visits_v1 WHERE visit_id=?', [visit(3).visitId]);
  assert.equal(JSON.parse(canonical[0].payload_json).title, visit(3).title);
});

test('a cursor failure rolls back the whole page including acknowledgements, then source handoff retains them', async t => {
  const f = await httpFixture(t);
  await f.bootstrap([visit(1)]);
  await f.settled();
  await f.sql("INSERT INTO history_sync_outbox_v1 VALUES ('account','m','upsert_visit','{}',0)");
  await f.sql("CREATE TRIGGER stop BEFORE INSERT ON history_sync_state_v1 WHEN NEW.cursor = 90 " +
    "BEGIN SELECT RAISE(ABORT, 'interrupted'); END");
  const changes = Array.from({ length: 80 }, (_, i) => upsert(visit(2 + i)));
  const ack = [{ mutationId: 'm' }];
  await assert.rejects(f.exchange(changes, 90, ack));
  await f.settled();
  for (const table of ['history_visits', 'history_urls', 'history_sync_canonical_visits_v1', 'history_sync_outbox_v1']) {
    assert.equal((await f.sql('SELECT count(*) AS n FROM ' + table))[0].n, 1);
  }
  assert.equal((await f.sql('SELECT cursor FROM history_sync_state_v1'))[0].cursor, 10);
  assert.equal(f.stats.rollbacks, 1);
  assert.equal(await f.exchange(changes, 91, ack, false), 80);
  await f.settled();
  assert.equal((await f.sql('SELECT count(*) AS n FROM history_sync_outbox_v1'))[0].n, 1);
  assert.equal(await f.exchange(changes, 92, ack), 0);
  await f.settled();
  assert.equal((await f.sql('SELECT count(*) AS n FROM history_sync_outbox_v1'))[0].n, 0);
});

test('a failed fresh bootstrap restores the previous projection, deletion frontiers, counts and cursor', async t => {
  const f = await httpFixture(t);
  await f.bootstrap([visit(0), visit(1)]);
  await f.settled();
  await f.sql("CREATE TRIGGER stop BEFORE INSERT ON history_visits WHEN NEW.visited_at=1055 " +
    "BEGIN SELECT RAISE(ABORT, 'failed after first batch'); END");
  const incoming = Array.from({ length: 70 }, (_, index) => visit(index + 10));
  await assert.rejects(f.bootstrap(incoming, {
    clearBefore: 1000, deletedVisitIds: [visit(1).visitId], bootstrapHead: 99
  }, true));
  await f.settled();
  assert.equal(f.stats.rollbacks, 1);
  assert.equal(f.counts.cursors, 0);
  assert.equal((await f.sql('SELECT cursor FROM history_sync_state_v1'))[0].cursor, 10);
  for (const table of ['history_visits', 'history_urls', 'history_sync_canonical_visits_v1']) {
    assert.equal((await f.sql('SELECT count(*) AS n FROM ' + table))[0].n, 2);
  }
  for (const table of ['history_sync_tombstones_v1', 'history_sync_frontiers_v1']) {
    assert.equal((await f.sql('SELECT count(*) AS n FROM ' + table))[0].n, 0);
  }
});

test('duplicate upserts straddling a retention change keep the first accepted payload and observe the live cutoff', async t => {
  const f = await httpFixture(t);
  const changed = { ...visit(1), title: 'later' };
  const retained = { ...visit(2), visitedAt: 86400001 };
  assert.equal(await f.exchange([upsert(visit(1)), upsert(changed), upsert(visit(3)),
    { kind: 'retention_prune', visitIds: [visit(3).visitId], cutoff: 86400000 },
    upsert(visit(3)), upsert(retained)], 17), 4);
  await f.settled();
  assert.equal(f.stats.writes.length, 0);
  const rows = await f.sql('SELECT payload_json FROM history_sync_canonical_visits_v1 ORDER BY visit_id');
  assert.deepEqual(rows.map(r => JSON.parse(r.payload_json).title), [visit(1).title, retained.title]);
});

test('local enrollment batches persistent visits and outbox inserts, rechecking a deletion made while scrolling', async t => {
  const f = await httpFixture(t);
  const visits = Array.from({ length: 500 }, (_, i) => visit(i));
  await f.bootstrap(visits);
  await f.settled();
  await f.sql("UPDATE history_visits SET sync_origin='',sync_id='',sync_account_uid=''");
  await f.sql("UPDATE history_visits SET data_scope='session_ephemeral' WHERE id=?", [visit(1).visitId]);
  await f.sql("UPDATE history_visits SET sync_origin='remote' WHERE id=?", [visit(2).visitId]);
  await f.sql("UPDATE history_visits SET sync_id='h1:another:3', sync_account_uid='other' WHERE id=?", [visit(3).visitId]);
  await f.sql('DELETE FROM history_sync_canonical_visits_v1');
  const before = f.counts.statements;
  f.stats.scrolling = true;
  let deletion;
  f.stats.onYield = () => {
    f.stats.scrolling = false;
    deletion ??= f.sql('DELETE FROM history_visits WHERE id=?', [visit(4).visitId]);
  };
  const enrolled = await f.db.prepareHistorySyncEnrollmentMutation('account', 'phone', 'my phone', 500);
  assert.ok(deletion, 'yield before the write transaction');
  await deletion;
  await f.settled();
  assert.equal(enrolled, 497);
  assert.equal(f.stats.waitsInTransaction, 0);
  assert.equal(f.counts.cursors, 0);
  assert.ok(f.counts.statements - before <= 90, 'excessive enrollment calls');
  t.diagnostic('497 enrolled visits: ' + (f.counts.statements - before) + ' SQL calls');
  const rows = await f.sql('SELECT payload_json FROM history_sync_outbox_v1');
  assert.equal(rows.length, 496);
  const payloads = rows.map(row => JSON.parse(row.payload_json).visit);
  assert.ok(payloads.every(v => v.deviceName === 'my phone' && v.source === 'app' && v.clientId === 'phone'));
  assert.ok(payloads.every(v => ![1, 2, 3, 4].includes(Number(v.nativeVisitId.split(':').at(-1)))));
  assert.equal((await f.sql('SELECT count(*) AS n FROM history_sync_canonical_visits_v1'))[0].n, 496);
  assert.equal(await f.db.prepareHistorySyncEnrollmentMutation('account', 'phone', 'my phone', 500), 0);
  assert.equal(f.stats.commits, 2);
});

test('a deleted candidate cannot cause an early short enrollment page; a failed outbox insert undoes all stamps', async t => {
  const f = await httpFixture(t);
  await f.bootstrap(Array.from({ length: 70 }, (_, i) => visit(i)));
  await f.settled();
  await f.sql("UPDATE history_visits SET sync_origin='',sync_id='',sync_account_uid=''");
  await f.sql('DELETE FROM history_sync_canonical_visits_v1');
  f.stats.scrolling = true;
  f.stats.onYield = () => {
    f.stats.scrolling = false;
    void f.sql('DELETE FROM history_visits WHERE id=?', [visit(68).visitId]);
  };
  const enroll = limit => f.db.prepareHistorySyncEnrollmentMutation('account', 'phone', 'device', limit);
  assert.equal(await enroll(2), 2, 'the Huawei runner treats a short batch as the end of enrollment');
  await f.settled();
  await f.sql("CREATE TRIGGER stop BEFORE INSERT ON history_sync_outbox_v1 " +
    "WHEN (SELECT count(*) FROM history_sync_outbox_v1) > 40 BEGIN SELECT RAISE(ABORT, 'failure'); END");
  await assert.rejects(enroll(60));
  await f.settled();
  assert.equal(f.stats.rollbacks, 1);
  assert.equal((await f.sql("SELECT count(*) AS n FROM history_visits WHERE sync_origin='local'"))[0].n, 2);
  for (const table of ['history_sync_canonical_visits_v1', 'history_sync_outbox_v1']) {
    assert.equal((await f.sql('SELECT count(*) AS n FROM ' + table))[0].n, 2);
  }
});

test('Huawei applies 1,000 new visits in bounded SQL batches with stable URL counts and first-write identity', async t => {
  const f = await sqlFixture(t);
  const visits = Array.from({ length: 1000 }, (_, i) => ({
    ...visit(i), url: 'https://example.invalid/' + i % 10, title: "Title's " + i, transition: i % 2 ? 'typed' : 'link'
  }));
  assert.equal(await f.apply(visits), 1000);
  await f.settled();
  assert.equal(f.stats.writes.length, 0, 'the per-visit writer ran for a bulk merge');
  assert.ok(f.counts.statements <= 160, 'SQL calls: ' + f.counts.statements);
  assert.ok(f.counts.maxBinds <= 500);
  assert.equal(f.counts.cursors, 0);
  assert.equal((await f.sql('SELECT count(*) AS n FROM history_visits'))[0].n, 1000);
  assert.equal((await f.sql('SELECT count(*) AS n FROM history_sync_canonical_visits_v1'))[0].n, 1000);
  const urls = await f.sql('SELECT title,visit_count,typed_count,last_visit_at FROM history_urls ORDER BY url');
  assert.equal(urls.length, 10);
  assert.deepEqual(urls[1], { title: "Title's 991", visit_count: 100, typed_count: 100, last_visit_at: 1991 });
  assert.equal(urls[2].typed_count, 0);
  t.diagnostic('1,000 new visits: ' + f.counts.statements + ' database calls');
  assert.equal(await f.apply(visits), 0);
  await f.settled();
  assert.equal((await f.sql('SELECT sum(visit_count) AS n FROM history_urls'))[0].n, 1000);
});

test('an invalid URL cannot overwrite canonical data for an existing visit', async t => {
  const f = await sqlFixture(t);
  const original = visit(0);
  await f.apply([original]);
  await f.settled();
  f.db.normalizeHistorySyncUrl = () => '';
  await assert.rejects(f.apply([{ ...original, url: 'invalid' }]));
  await f.settled();
  const rows = await f.sql('SELECT payload_json FROM history_sync_canonical_visits_v1');
  assert.equal(JSON.parse(rows[0].payload_json).url, original.url);
});

test('long history URLs bound each SQL batch and a gesture yields only before opening the transaction', async t => {
  const f = await sqlFixture(t);
  f.stats.scrolling = true;
  f.stats.onYield = () => { f.stats.scrolling = false; };
  const visits = Array.from({ length: 32 }, (_, i) => ({ ...visit(i), url: visit(i).url + 'a'.repeat(8000) }));
  assert.equal(await f.apply(visits), visits.length);
  await f.settled();
  assert.ok(f.counts.maxChars < 96 * 1024, 'largest statement text payload: ' + f.counts.maxChars);
  assert.ok(f.stats.yields > 0);
  assert.equal(f.stats.waitsInTransaction, 0);
});

test('a legacy local primary key uses the original ordered writer before any bulk write', async t => {
  const f = await sqlFixture(t);
  const id = visit(1).visitId;
  await f.sql('INSERT INTO history_visits(id,url_id,visited_at,source,device_id,session_id) ' +
    "VALUES(?, 'old-url', 1, 'local', 'old', 'old-session')", [id]);
  assert.equal(await f.apply([visit(1)]), 1);
  await f.settled();
  assert.deepEqual(f.stats.writes, [['canonical', id, true], ['insert', id]]);
  assert.equal(f.counts.statements, 1);
  assert.equal(f.counts.cursors, 0);
});

test('a 10k history merge skips unchanged visits without serialization or sleeping in the transaction', async () => {
  const local = Array.from({ length: 10000 }, (_, i) => visit(i));
  const tombstones = local.map((v, i) => ({ visitId: 'removed-' + i, deletedAt: 42 }));
  const f = fixture(local, tombstones);
  assert.equal(await f.apply(structuredClone(local), tombstones), 0);
  assert.equal(f.stats.serializations, 0);
  assert.ok(f.stats.maxBurst <= 128, 'uninterrupted cursor reads: ' + f.stats.maxBurst);
  assert.ok(f.stats.yields > 0);
  assert.equal(f.stats.waitsInTransaction, 0);
  assert.equal(f.stats.commits, 1);
  assert.deepEqual(f.stats.writes, []);
});

test('pending mutation IDs use bounded cursor slices and close the cursor even on cancellation', async () => {
  const local = Array.from({ length: 500 }, (_, i) => visit(i));
  const f = fixture(local);
  assert.deepEqual(Array.from(await f.db.listHistorySyncOutboxMutationIds('account')),
    local.map(v => 'mutation:' + v.visitId));
  assert.ok(f.stats.maxBurst <= 128);
  assert.equal(f.stats.openCursors, 0);
  f.db.yieldHistorySyncReadBatch = async () => { throw new Error('cancelled'); };
  await assert.rejects(f.db.listHistorySyncOutboxMutationIds('account'), /cancelled/);
  assert.equal(f.stats.openCursors, 0);
});

test('a confirmed visit repairs stale canonical metadata and rehomes a previous provider without duplication', async t => {
  const local = [visit(0), visit(1), visit(2)];
  const f = await sqlFixture(t);
  assert.equal(await f.apply(local), 3);
  await f.settled();
  await f.sql("UPDATE history_visits SET id = 'legacy-id', sync_account_uid = 'previous' WHERE sync_id = ?",
    [visit(2).visitId]);
  f.db.readHistorySyncCanonicalVisits = async () => assert.fail('merge input already contains canonical visits');
  f.ownerById.set(visit(2).visitId, 'previous');
  f.ownerById.set(visit(0).visitId, 'account');
  f.ownerById.set(visit(1).visitId, 'account');
  assert.equal(await f.apply([visit(0), { ...visit(1), deviceName: 'confirmed' }, visit(2), visit(3)], [], local), 1);
  await f.settled();
  const rows = await f.sql('SELECT id, sync_account_uid FROM history_visits WHERE sync_id = ?', [visit(2).visitId]);
  assert.deepEqual(rows, [{ id: 'legacy-id', sync_account_uid: 'account' }]);
  const saved = await f.sql('SELECT payload_json FROM history_sync_canonical_visits_v1 WHERE visit_id = ?', [visit(1).visitId]);
  assert.equal(JSON.parse(saved[0].payload_json).deviceName, 'confirmed');
  assert.equal((await f.sql('SELECT sum(visit_count) AS n FROM history_urls'))[0].n, 4);
});

test('a changed Head after a worker upload can repair a stale visit without a caller snapshot', async t => {
  const f = await sqlFixture(t);
  const local = [visit(0), visit(1)];
  assert.equal(await f.apply(local), 2);
  await f.settled();
  local.forEach(v => f.ownerById.set(v.visitId, 'account'));
  f.db.readHistorySyncCanonicalVisits = async () => local;
  const applied = await f.db.applyHuaweiSpaceHistorySyncStateMutation('account', {
    visits: [visit(0), { ...visit(1), title: 'confirmed' }], tombstones: [], deleteRanges: [],
    clearBefore: 0, retentionFrontier: {}
  });
  await f.settled();
  assert.equal(applied, 0);
  const saved = await f.sql('SELECT payload_json FROM history_sync_canonical_visits_v1 WHERE visit_id = ?', [visit(1).visitId]);
  assert.equal(JSON.parse(saved[0].payload_json).title, 'confirmed');
});

test('deletions and retention changes arriving between slices still win when the write starts', async t => {
  const local = Array.from({ length: 300 }, (_, i) => visit(i + 10));
  const f = await sqlFixture(t);
  let deletion;
  f.stats.onYield = () => {
    deletion ??= f.sql("INSERT INTO history_sync_tombstones_v1 VALUES ('account', ?, 5)", [visit(2).visitId]);
  };
  await f.sql("INSERT INTO history_sync_retention_v1 VALUES ('account', 1001, 1003, ?, 1)", [visit(3).visitId]);
  await f.sql("INSERT INTO history_sync_delete_ranges_v1 VALUES ('account','r',?,1004,1004,1)", [visit(4).url]);
  await f.sql("INSERT INTO history_sync_tombstones_v1 VALUES ('different', ?, 5)", [visit(5).visitId]);
  const tomb = { visitId: 'missing', deletedAt: 12 };
  const visits = [visit(0), visit(1), { ...visit(2), visitedAt: 1005 }, visit(3), visit(4), visit(5),
    { ...visit(6), url: visit(4).url }, { ...visit(1), visitId: 'h1:phone:1a', visitedAt: 1003 }];
  assert.equal(await f.apply(visits, [tomb], local), 4);
  assert.ok(deletion);
  await deletion;
  await f.settled();
  const ids = await f.sql('SELECT visit_id FROM history_sync_canonical_visits_v1 ORDER BY visit_id');
  assert.deepEqual(ids.map(r => r.visit_id), [3, 5, 6].map(i => visit(i).visitId));
  await f.sql("INSERT INTO history_sync_frontiers_v1 VALUES ('account', 1010, 1)");
  assert.equal(await f.apply([visit(10), visit(11)]), 1);
  await f.settled();
  assert.equal(f.counts.cursors, 0);
  assert.equal(f.stats.waitsInTransaction, 0);
});

test('a failure after the first batch rolls back events, canonical records and URL counts together', async t => {
  const f = await sqlFixture(t);
  await f.sql("CREATE TRIGGER stop BEFORE INSERT ON history_visits WHEN NEW.visited_at = 1040 " +
    "BEGIN SELECT RAISE(ABORT, 'fixture failure'); END");
  await assert.rejects(f.apply(Array.from({ length: 80 }, (_, i) => visit(i))), /Failed to apply/);
  await f.settled();
  for (const table of ['history_visits', 'history_urls', 'history_sync_canonical_visits_v1']) {
    assert.equal((await f.sql('SELECT count(*) AS n FROM ' + table))[0].n, 0);
  }
  assert.equal(f.stats.begins, 1);
  assert.equal(f.stats.commits, 0);
  assert.equal(f.stats.rollbacks, 1);
});

test('the caller slices deletion reads without changing the worker snapshot or leaking cursors', async () => {
  const filename = path.join(path.dirname(file), 'HistorySyncSnapshotReader.ets');
  const api = {};
  const relationalStore = { RdbPredicates: class {
    equalTo(name, value) { assert.equal(name, 'account_uid'); assert.equal(value, 'account'); }
    orderByDesc() {}
    limitAs() {}
  } };
  vm.runInNewContext(ts.transpileModule(fs.readFileSync(filename, 'utf8'), {
    compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2021 }
  }).outputText, { exports: api, require: () => ({ relationalStore }) });
  let openCursors = 0, burst = 0, longest = 0;
  function query(_predicates, columns) {
    const length = columns.includes('deleted_at') || columns.includes('range_id') ? 300 : 0;
    burst = 0;
    let index = -1;
    openCursors++;
    return {
      goToNextRow() {
        if (++index >= length) return false;
        longest = Math.max(longest, ++burst);
        return true;
      },
      getColumnIndex: name => columns.indexOf(name), getString: column => columns[column] + index,
      getLong: () => index, close() { openCursors--; }
    };
  }
  const store = { query, queryWithoutRowCount: query, querySync: query, queryWithoutRowCountSync: query };
  const reader = api.HistorySyncSnapshotReader;
  const result = await reader.readState(store, 'account', async () => { burst = 0; });
  assert.ok(longest <= 128, 'uninterrupted deletion rows: ' + longest);
  assert.equal(result.tombstones.length, 300);
  assert.equal(result.deleteRanges.length, 300);
  assert.deepEqual(result, reader.readStateSync(store, 'account'));
  await assert.rejects(reader.readState(store, 'account', async () => { throw new Error('cancelled'); }), /cancelled/);
  assert.equal(openCursors, 0);
});


test('a gesture starting mid-transaction shrinks the next batch, preserving order without a timer', async t => {
  const f = await sqlFixture(t);
  const applyBatch = f.db.applyHistorySyncVisitBatch.bind(f.db);
  const sizes = [];
  f.db.applyHistorySyncVisitBatch = async (store, uid, batch, replace) => {
    sizes.push(batch.length);
    f.stats.scrolling = sizes.length === 1;
    return applyBatch(store, uid, batch, replace);
  };
  assert.equal(await f.apply(Array.from({ length: 72 }, (_, n) => visit(n))), 72);
  await f.settled();
  assert.deepEqual(sizes, [32, 8, 32]);
  assert.equal(f.stats.waitsInTransaction, 0);
});
