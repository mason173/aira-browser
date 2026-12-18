'use strict';
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const { test } = require('node:test');
const ts = require('./lib/deveco-typescript.cjs');

const file = path.resolve(__dirname, '../AiraBrowser/entry/src/main/ets/data/database/BrowserDatabase.ets');
const ast = ts.createSourceFile(file, fs.readFileSync(file, 'utf8'), ts.ScriptTarget.Latest, true);
const methods = ast.statements.find(s => s.name?.text === 'BrowserDatabase').members.filter(m =>
  ['replaceTabRecords', 'listTabRecords', 'mapTabRows', 'readOptionalString', 'parseNavigationHistory',
    'toTabValues', 'sameStoredTab', 'createTabIdPredicates', 'createTabWindowPredicates'].includes(m.name?.text));
const declarations = ast.statements.filter(node => ts.isVariableStatement(node) &&
  node.declarationList.declarations.some(item => ['TAB_SESSION_COLUMNS','TAB_SESSIONS_TABLE'].includes(item.name.text)));
const code = ts.transpileModule(declarations.map(d => d.getText(ast)).join('\n') +
  '\nexport class Database {\n' + methods.map(m => m.getText(ast)).join('\n') + '\n}', {
  compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2021 }
}).outputText;

class Predicates {
  filters = [];
  equalTo(name, value) { this.filters.push(row => row[name] === value); }
  in(name, ids) { this.filters.push(row => ids.includes(row[name])); }
  orderByAsc() { return this; }
  matches(row) { return this.filters.every(check => check(row)); }
}
function fixture() {
  const disk = new Map();
  const stats = { queries: [], serialized: 0, writes: 0, deletes: 0, transactions: 0 };
  const context = {
    exports: {}, relationalStore: { RdbPredicates: Predicates },
    DOMAIN: 0, TAG: 'test', hilog: { error() {} },
    AiraTabSessionProbe: { logDbReplace() {}, logDbList() {}, describeError: String },
    JSON: {parse: JSON.parse, stringify(v) { stats.serialized++; return JSON.stringify(v); }}
  };
  vm.runInNewContext(code, context, { filename: file });
  const db = new context.exports.Database();
  let backup;
  const store = {
    beginTransaction() { stats.transactions++; backup = new Map(disk); },
    commit() { backup = undefined; },
    async query(p, cols) {
      const rows = Array.from(disk.values()).filter(row => p.matches(row));
      stats.queries.push(rows.length);
      let i = -1;
      return { goToNextRow: () => ++i < rows.length, getColumnIndex: k => cols.indexOf(k),
        getString: j => rows[i][cols[j]] ?? '', getLong: j => rows[i][cols[j]], close() {} };
    },
    async update(row, p) {
      stats.writes++;
      if (!disk.has(row.id) || !p.matches(disk.get(row.id))) return 0;
      disk.set(row.id, row);
      return 1;
    },
    async insert(_, row) { disk.set(row.id, row); },
    async delete(p) {
      for (const [key,row] of disk) if (p.matches(row)) { disk.delete(key); stats.deletes++; }
    }
  };
  db.getStore = async () => store;
  db.rollbackTabSessionTransaction = (_, active) => {
    if (active) { disk.clear(); for (const [k,v] of backup) disk.set(k,v); }
  };
  return { db, disk, store, stats, save: records => db.replaceTabRecords('w', records, 'profile-main') };
}
function tab(n) {
  return { id: String(n), windowId: 'w', title: 'Tab ' + n, url: 'https://example.test/' + n,
    lastActiveAt: 10, tabOrder: n, isPinned: false, isActive: n === 0, navigationHistory: ['a','b'] };
}
test('100 unchanged tabs cause no transaction and only changed rows are serialized and refreshed', async () => {
  const {save, stats, disk} = fixture();
  const tabs = Array.from({length: 100}, (_,i) => tab(i));
  await save(tabs);
  Object.assign(stats, { transactions: 0, serialized: 0, writes: 0, queries: [] });
  assert.equal((await save(tabs)).length, 100);
  assert.equal(stats.transactions, 0);
  tabs[50].navigationHistory.reverse();
  const saved = await save(tabs);
  assert.equal(saved.length, 100);
  assert.deepEqual(Array.from(saved.find(t => t.id === '50').navigationHistory), ['b','a']);
  assert.equal(stats.writes, 1);
  assert.equal(stats.serialized, 1);
  assert.deepEqual(stats.queries, [100,100,1]);
  disk.set('other', {id: 'other',window_id:'w',profile_id:'other'});
  await save(tabs.slice(1));
  assert.equal(stats.deletes, 1);
  assert.equal(stats.writes, 1);
  assert.equal((await save([])).length, 0);
  assert.deepEqual([...disk.keys()], ['other']);
});

test('every field that changes a stored value must invalidate the equality check', async () => {
  const {db,save} = fixture();
  const base = tab(1);
  const [saved] = await save([base]);
  const changed = { windowId:'z', profileId:'p', title:'x', url:'x', isActive:true, isPinned:true,
    lastActiveAt:2, tabOrder:2, isHome:true, pendingUrl:'x', navigationHistory:['a'], navigationIndex:1,
    runtimeState:'active', lastError:'x', lastLoadedAt:2, webStatePath:'x', webStateUpdatedAt:1,
    scrollOffsetY:2, lastGoodUrl:'x', lastGoodTitle:'x', lastRestorableUrl:'x', lastRestorableTitle:'x',
    lastRestoreType:'reload', lastRestoreReason:'tab_switch', lastDiscardReason:'manual_home',
    lastCrashReason:'unknown', privacyMode:'private', dataScope:'session_ephemeral', launchSourceType:'x',
    launchSourceId:'x', launchSourceUrl:'x', launchKey:'x' };
  assert.equal(Object.keys(changed).length, Object.keys(db.toTabValues(base)).length - 1);
  for (const [key,value] of Object.entries(changed)) {
    assert.equal(db.sameStoredTab(saved, {...base, [key]:value}), false, key);
  }
});
test('failed writes roll back the whole batch, including changes before the error', async () => {
  const {disk,store,save} = fixture();
  await save([tab(0),tab(1)]);
  store.delete = async () => { throw Error('injected delete failure'); };
  await assert.rejects(save([{...tab(0),title:'new'}]));
  assert.equal(disk.get('0').title, 'Tab 0');
  assert.equal(disk.size, 2);
});
