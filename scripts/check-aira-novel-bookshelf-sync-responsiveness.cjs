const assert = require('node:assert/strict');
const { test } = require('node:test');
const { createHash } = require('node:crypto');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const ts = require('./lib/deveco-typescript.cjs');
const root = path.resolve(__dirname, '../AiraBrowser/entry/src/main/ets');
const now = 1700000000000;
const clone = value => JSON.parse(JSON.stringify(value));

// Execute the actual @Concurrent functions with structured-cloned arguments. Instrument
// the service's own JSON and digest calls, not transport or fixture construction.
function runtime() {
  const counts = { tasks: 0, yieldChecks: 0, fallback: 0, workerJson: 0, mainJson: 0, mainDigest: 0 };
  let worker = false;
  const pool = {
    LOW: 2, Priority: { LOW: 2 }, unavailable: false,
    Task: class {
      constructor(fn, ...args) {
        this.fn = typeof fn === 'string' ? args.shift() : fn;
        this.args = structuredClone(args);
      }
    },
    async execute(task, priority) {
      assert.equal(priority, pool.LOW);
      counts.tasks++;
      if (pool.unavailable) throw new Error('no worker');
      worker = true;
      let result;
      try { result = structuredClone(task.fn(...task.args)); } finally { worker = false; }
      if (pool.afterTask) await pool.afterTask(task.fn.name);
      return result;
    }
  };
  const kit = {
    '@kit.ArkData': {},
    '@kit.ArkTS': { taskpool: pool, util: { TextEncoder: { create: () => ({ encodeInto: str => Buffer.from(str) }) } } },
    '@kit.CryptoArchitectureKit': { cryptoFramework: { createMd() {
      if (!worker) counts.mainDigest++;
      const hash = createHash('sha256');
      return { updateSync({ data }) { hash.update(data); }, digestSync() { return { data: hash.digest() }; } };
    } } },
    AiraSyncWorkThrottleService: { AiraSyncWorkThrottleService: class {
      async afterBatchItem() { counts.yieldChecks++; }
      async afterStage() { counts.fallback++; }
    } },
    AiraDistributionCapabilityOwner: { AIRA_DISTRIBUTION_CAPABILITY_OWNER: { isAvailable: () => true } },
    AiraPersonalServerInstanceService: { AIRA_PERSONAL_SERVER_INSTANCE_SERVICE: { requireConfigured: () => ({ instanceId: 'i', baseUrl: 'https://server.test' }) } },
    AiraSyncModels: { resolveAiraHuaweiAccountIdentity: () => ({ uid: 'fixture' }) },
    AiraSyncConfigStore: {}, HuaweiSpaceRdbStoreOwner: {}, AiraCloudNovelBookshelfRemoteStore: {}, AppRuntimeContext: {},
    SyncFlowErrorCodes: { NOVEL_BOOKSHELF_SYNC_WRITE_CONFLICT: 'write-conflict' },
    HuaweiSpaceConditionalSnapshotStore: { HuaweiSpaceConditionalSnapshotStore: class { constructor(uid, options) { this.options = options; } } },
    WebdavConditionalJsonSnapshotStore: { WebdavConditionalJsonSnapshotStore: class { constructor(config, options) { this.options = options; } } }
  };
  const trackedJSON = {};
  for (const key of ['stringify', 'parse']) trackedJSON[key] = (...args) => {
    counts[worker ? 'workerJson' : 'mainJson']++;
    return JSON[key](...args);
  };
  const cache = new Map();
  function load(name) {
    const filename = path.resolve(root, name + '.ets');
    if (cache.has(filename)) return cache.get(filename);
    const exports = {};
    cache.set(filename, exports);
    const script = ts.transpileModule(fs.readFileSync(filename, 'utf8'), {
      compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 }, fileName: filename
    }).outputText;
    vm.runInNewContext(script, {
      exports, SyntaxError, JSON: trackedJSON, Date: class extends Date { static now() { return now; } },
      require(id) { return kit[id] || kit[path.basename(id)] || load(path.resolve(path.dirname(filename), id)); }
    }, { filename });
    return exports;
  }
  const { NovelBookshelfSyncModule } = load('services/sync/NovelBookshelfSyncModule');
  const { NovelBookshelfSyncSnapshotService } = load('services/sync/NovelBookshelfSyncSnapshotService');
  const snapshots = new NovelBookshelfSyncSnapshotService();
  const reset = () => { for (const key in counts) counts[key] = 0; };
  function session(local, remote, checkpoints = [], repository) {
    const calls = [];
    const store = {
      async readState() { calls.push('read'); return remote.state; },
      async writeSnapshot(_deviceId, snapshot, revision) {
        calls.push('write-' + revision);
        if (remote.conflict) { remote.conflict = false; throw new Error('write-conflict'); }
        if (!remote.rejectConfirmation) remote.state = { snapshot: clone(snapshot), revision: 'next' };
        return { revision: 'next' };
      }
    };
    const module = new NovelBookshelfSyncModule(repository || {
      async readSyncLocalState() { calls.push('local'); return local; },
      async applySyncedBookshelf() { calls.push('apply'); }
    }, {
      async initialize() {}, async saveLineage(_provider, role, _id, revision) { calls.push(role + '-' + revision); }
    }, {
      async listSyncable() { return checkpoints; }, async applySynced() { calls.push('progress'); }
    }, undefined, undefined, () => store);
    return { module, calls };
  }
  return { load, counts, reset, pool, snapshots, session };
}

const settings = { huaweiSpace: { databaseName: 'db' }, webdav: { endpoint: 'https://dav.test', username: 'fixture' } };
function book(i) {
  const id = 'https://books.test/book/' + i;
  return { id, detailUrl: id, title: 'Book ' + i, author: 'A', coverUrl: '', addedAt: 1, updatedAt: 10 };
}
const empty = { books: [], tombstones: [] };

test('all four providers keep ordinary deletion and switch preservation across multiple heads', async () => {
  const r = runtime();
  const local = { books: [book(1)], tombstones: [] };
  const first = r.snapshots.buildSnapshot('first', [book(2)], [], []);
  const second = r.snapshots.buildSnapshot('second', [], [], [{ id: book(1).id, deletedAt: 12 }]);
  for (const provider of ['aira_cloud', 'self_hosted', 'webdav', 'huawei_space']) {
    for (const intent of ['ordinary', 'provider-switch']) {
      const remote = { state: { snapshot: first, headSnapshots: [first, second], revision: 'initial' }, conflict: true };
      const { module, calls } = r.session(local, remote);
      r.reset();
      const result = await module.sync(provider, settings, 'local', 'active', intent);
      assert.deepEqual(clone(result.snapshot.books), intent === 'ordinary' ? [book(2)] : [book(1), book(2)]);
      assert.equal(result.snapshot.tombstones.length, intent === 'ordinary' ? 1 : 0);
      assert.deepEqual(calls, ['read', 'local', 'write-initial', 'read', 'local', 'write-initial',
        'read', 'apply', 'progress', 'active-next']);
      assert.equal(result.revision, 'next');
      assert.equal(result.uploaded, true);
      assert.ok(r.counts.tasks > 0 && r.counts.yieldChecks > 0);
      assert.equal(r.counts.mainDigest + r.counts.mainJson, 0);
    }
  }
});

test('large shelf, progress, validation, equality and backup run off the caller and retain exact content', async () => {
  const r = runtime();
  const local = {
    books: Array.from({ length: 500 }, (_, i) => ({ ...book(i), title: '书'.repeat(230) })),
    tombstones: Array.from({ length: 2000 }, (_, i) => ({ id: book(i + 1000).id, deletedAt: i + 20 }))
  };
  const progress = local.books.slice(0, 200).map((b, i) => ({ bookDetailUrl: b.id, bookId: 'b' + i,
    chapterId: 'c' + i, canonicalUrl: b.id + '/chapter', chapterTitle: '章', characterOffset: 33, updatedAt: 15 }));
  const expected = r.snapshots.buildLocalSnapshot('local', local, progress);
  const before = r.counts.mainJson;
  const remote = { state: { snapshot: clone(expected), revision: 'unchanged' } };
  const { module, calls } = r.session(local, remote, progress);
  r.reset();
  const result = await module.sync('webdav', settings, 'local');
  assert.deepEqual(clone(result.snapshot), clone(expected));
  assert.equal(result.uploaded, false);
  await module.writeBackup('webdav', settings, 'local', expected);
  assert.deepEqual(calls, ['read', 'local', 'active-unchanged', 'read', 'backup-unchanged']);
  assert.equal(r.counts.mainJson + r.counts.mainDigest, 0);
  assert.ok(r.counts.workerJson >= before && r.counts.tasks > 0);
  console.log('Bookshelf fixture', Buffer.byteLength(JSON.stringify(expected)), 'bytes', r.counts);
});

test('invalid heads and failed confirmations never apply or advance lineage', async () => {
  const r = runtime();
  const valid = r.snapshots.buildSnapshot('remote', [book(2)], [], []);
  const invalid = { ...valid, checksum: 'wrong' };
  const broken = r.session(empty, { state: { snapshot: valid, headSnapshots: [valid, invalid], revision: 'bad' } });
  r.reset();
  await assert.rejects(broken.module.sync('webdav', settings, 'device'), /小说书架同步快照内容无效/);
  assert.deepEqual(broken.calls, ['read']);
  assert.equal(r.counts.mainDigest, 0);
  const stale = r.session({ books: [book(1)], tombstones: [] },
    { state: { snapshot: valid, revision: 'next' }, rejectConfirmation: true });
  await assert.rejects(stale.module.sync('webdav', settings, 'device'), /未能回读确认/);
  assert.deepEqual(stale.calls, ['read', 'local', 'write-next', 'read']);
});

test('worker rejection yields before the same local computation', async () => {
  const r = runtime();
  r.pool.unavailable = true;
  const { module, calls } = r.session(empty, { state: { snapshot: null, revision: '' } });
  const result = await module.sync('webdav', settings, 'device');
  assert.equal(result.uploaded, true);
  assert.ok(r.counts.fallback > 0 && r.counts.mainDigest > 0);
  assert.deepEqual(calls, ['read', 'local', 'write-', 'read', 'active-next']);
});

test('Huawei and WebDAV transport callbacks parse and validate in one background job', async () => {
  const r = runtime();
  const { HuaweiSpaceNovelBookshelfSyncStore } = r.load('data/sync/HuaweiSpaceNovelBookshelfSyncStore');
  const { WebdavNovelBookshelfSyncStore } = r.load('data/sync/WebdavNovelBookshelfSyncStore');
  const expected = r.snapshots.buildSnapshot('remote', [book(2)], [], []);
  for (const provider of [new HuaweiSpaceNovelBookshelfSyncStore('uid', 'db'), new WebdavNovelBookshelfSyncStore({})]) {
    const parse = payload => provider.store.options.parse(payload, 'WebDAV ');
    r.reset();
    assert.deepEqual(clone(await parse(JSON.stringify(expected))), clone(expected));
    assert.equal(r.counts.tasks, 1);
    assert.equal(r.counts.mainJson + r.counts.mainDigest, 0);
    await assert.rejects(parse(JSON.stringify({ ...expected, checksum: 'wrong' })), /快照内容无效/);
    await assert.rejects(parse('{'), provider instanceof WebdavNovelBookshelfSyncStore ? /WebDAV 小说书架同步快照无法解析/ : /JSON/);
    assert.equal(r.counts.mainJson + r.counts.mainDigest, 0, 'bad input is never retried on caller');
  }
});

test('an account or pairing change stops upload, local apply and lineage, including backups', async () => {
  for (const phase of ['upload', 'apply', 'backup']) {
    const r = runtime();
    const snapshot = r.snapshots.buildSnapshot('remote', [book(2)], [], []);
    const { module, calls } = r.session(phase === 'apply' ? empty : { books: [book(1)], tombstones: [] },
      { state: { snapshot, revision: 'old' } });
    let current = true;
    r.pool.afterTask = () => { current = false; };
    const guard = () => { if (!current) throw new Error('identity changed'); };
    const operation = phase === 'backup'
      ? module.writeBackup('webdav', settings, 'device', snapshot, guard)
      : module.sync('self_hosted', settings, 'device', 'active', 'provider-switch', guard);
    await assert.rejects(operation, /identity changed/);
    assert.ok(calls.every(name => name === 'read' || name === 'local'));
  }
});

test('a deletion during a merge is preserved on retry and never resurrected by provider switching', async () => {
  for (const intent of ['ordinary', 'provider-switch']) {
    const r = runtime();
    const { NovelLibraryRepository } = r.load('data/novel/NovelLibraryRepository');
    const repository = new NovelLibraryRepository();
    repository.document = { schemaVersion: 3, books: [book(1)], tombstones: [], palettes: [] };
    repository.persistDocument = async () => {};
    const snapshot = r.snapshots.buildSnapshot('remote', [book(1), book(2)], [], []);
    const { module, calls } = r.session(empty, { state: { snapshot, revision: 'initial' } }, [], repository);
    r.pool.afterTask = async name => {
      if (name !== 'mergeBookshelf') return;
      r.pool.afterTask = undefined;
      await repository.removeFromBookshelf(book(1).id);
    };
    const run = module.sync('webdav', settings, 'device', 'active', intent);
    if (intent === 'ordinary') {
      const result = await run;
      assert.equal(result.uploaded, true);
      assert.deepEqual(clone(result.snapshot.books), [book(2)]);
      assert.ok(calls.includes('active-next'));
    } else {
      await assert.rejects(run, /本机小说书架/);
      assert.deepEqual(calls, ['read']);
    }
    const local = await repository.readSyncLocalState();
    assert.equal(local.books.some(item => item.id === book(1).id), false);
    assert.equal(local.tombstones[0].id, book(1).id);
  }
});

test('a queued local addition cannot be overwritten between the preflight and repository write', async () => {
  const r = runtime();
  const { NovelLibraryRepository } = r.load('data/novel/NovelLibraryRepository');
  const repository = new NovelLibraryRepository();
  repository.document = { schemaVersion: 3, books: [], tombstones: [], palettes: [] };
  repository.persistDocument = async () => {};
  const snapshot = r.snapshots.buildSnapshot('remote', [book(2)], [], []);
  const { module } = r.session(empty, { state: { snapshot, revision: 'first' } }, [], repository);
  const apply = repository.applySyncedBookshelf.bind(repository);
  repository.applySyncedBookshelf = (...args) => {
    repository.applySyncedBookshelf = apply;
    void repository.addToBookshelf(book(1));
    return apply(...args);
  };
  await module.sync('webdav', settings, 'device');
  const local = await repository.readSyncLocalState();
  assert.deepEqual(Array.from(local.books, item => item.id).sort(), [book(1).id, book(2).id]);
});

test('recheck the provider inside the queued lineage write after storage becomes available', async () => {
  const r = runtime();
  const { NovelBookshelfSyncStateStore } = r.load('data/sync/NovelBookshelfSyncStateStore');
  const state = new NovelBookshelfSyncStateStore();
  let current = true, writes = 0;
  state.initialized = true;
  state.getStore = async () => {
    current = false;
    return { putSync() { writes++; }, async flush() {} };
  };
  const snapshot = r.snapshots.buildSnapshot('device', [], [], []);
  const { module } = r.session(empty, { state: { snapshot, revision: 'r' } });
  module.stateStore = state;
  await assert.rejects(module.writeBackup('webdav', settings, 'device', snapshot,
    () => { if (!current) throw new Error('identity changed'); }), /identity changed/);
  assert.equal(writes, 0);
});

test('real shelf application preserves local metadata and writes only changed content without caller JSON', async () => {
  const r = runtime();
  const { NovelLibraryRepository } = r.load('data/novel/NovelLibraryRepository');
  const repo = new NovelLibraryRepository();
  const books = Array.from({ length: 500 }, (_, i) => ({
    ...book(i), sourceHost: 'books.test', category: 'local', latestChapter: '12', synopsis: 'retained'
  }));
  const markers = Array.from({ length: 2000 }, (_, i) => ({ id: book(i + 1000).id, deletedAt: 3000 - i }));
  repo.document = { schemaVersion: 3, books, tombstones: markers, palettes: [] };
  const writes = [];
  repo.store = { putSync(_, body) { writes.push(body); }, async flush() {} };
  r.reset();
  await repo.applySyncedBookshelf(books, markers);
  assert.equal(writes.length, 0);
  const changed = clone(books);
  changed[4].title = 'New title';
  changed[4].category = 'remote';
  await repo.applySyncedBookshelf(changed, markers);
  assert.equal(writes.length, 1);
  const persisted = JSON.parse(writes[0]);
  assert.equal(persisted.books[4].category, 'local');
  assert.equal(persisted.books[4].title, 'New title');
  assert.equal(persisted.tombstones.length, 2000);
  assert.equal(r.counts.mainJson, 0);
  assert.equal(r.counts.workerJson, 1);
});

test('a prepared companion backup binds its conditional write to the observed validated revision', async () => {
  const r = runtime();
  const original = r.snapshots.buildSnapshot('remote', [book(1)], [], []);
  const target = r.snapshots.buildSnapshot('local', [book(2)], [], []);
  const remote = { state: { snapshot: original, revision: 'old' } };
  const { module, calls } = r.session(empty, remote);
  const pending = await module.prepareBackup('webdav', settings, 'device', target);
  assert.equal(pending.revision, 'old');
  assert.equal(pending.checksum, original.checksum);
  assert.deepEqual(calls, ['read']);
  remote.conflict = true;
  await assert.rejects(pending.write(), /write-conflict/);
  assert.deepEqual(calls, ['read', 'write-old']);
});
