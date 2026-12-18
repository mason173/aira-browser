#!/usr/bin/env node
'use strict';
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const { test } = require('node:test');
const ts = require('./lib/deveco-typescript.cjs');
const filename = path.resolve(__dirname, '../AiraBrowser/entry/src/main/ets/core/sync/SyncExperienceAutomaticRuntime.ets');
const moduleOutput = { exports: {} };
vm.runInNewContext(ts.transpileModule(fs.readFileSync(filename, 'utf8'), {
  compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 }
}).outputText, { module: moduleOutput, exports: moduleOutput.exports, require(name) {
  if (name === '@kit.PerformanceAnalysisKit') return { hilog: { warn() {} } };
  if (name.endsWith('/AiraAccountUnionLinkFunctionService')) return { AiraAccountUnionLinkFunctionService: class {} };
  if (name.endsWith('/AiraSyncJankProbe')) return { AiraSyncJankProbe: {
    beginRun() { return 1; }, endRun() {},
    beginStage() { return 1; }, markExtra() {}, endExtra() {}, endStage() {}
  } };
  return {};
} });

test('membership and local-change signals cannot replace a failed history retry with a five-second loop', async () => {
  // Run actual failure handling and scheduling, with only external services and the clock controlled.
  const runtime = Object.create(moduleOutput.exports.SyncExperienceAutomaticRuntime.prototype);
  let now = 100000;
  let id = 0;
  const timers = new Map();
  Object.assign(runtime, {
    historyChangeRevision: 0, historyConsecutiveFailureCount: 0, manualHistoryCoverageCount: 0,
    historyAutomaticNotBefore: 0, historyStartupQuietUntil: 0, historyTimerId: -1,
    clock: { now: () => now, setTimeout(fn, delay) { timers.set(++id, { fn, at: now + delay }); return id; },
      clearTimeout(key) { timers.delete(key); } },
    historySyncService: { async runNow() { return { ok: false, message: 'synthetic validation error' }; } },
    resolveHistoryProviderIdentity: () => 'huawei_space:test',
    isHistoryAutomaticSyncActive: () => true,
    stopNetworkRecoveryIfInactive() {}
  });
  for (const expectedDelay of [20000, 40000, 80000]) {
    await runtime.executeHistoryDomain(true, 'membership');
    const retryAt = [...timers.values()][0].at;
    assert.equal(retryAt, now + expectedDelay);
    now += 1000;
    for (const reason of ['membership', 'foreground', 'local_change', 'network_recovery']) {
      runtime.scheduleHistoryIfActive(reason, 5000);
      assert.equal(timers.size, 1);
      assert.ok([...timers.values()][0].at >= retryAt, `${reason} bypassed failure backoff`);
    }
    now = retryAt;
  }
  // A healthy local change must still bypass the normal periodic freshness delay.
  runtime.historyConsecutiveFailureCount = 0;
  runtime.historyAutomaticNotBefore = now + 180000;
  runtime.scheduleHistoryIfActive('local_change', 5000);
  assert.equal([...timers.values()][0].at, now + 5000);
});

// Exercise the actual serial execution tail, the 16 ms drain, domain splitting and timers.
// Only the external calls and clock are synthetic. The first request stays in flight.
function automaticQueueFixture(slowDomain) {
  let now = 1000000;
  let id = 0;
  const timers = new Map();
  const clock = { now: () => now, setTimeout(fn, delay) { timers.set(++id, { fn, at: now + delay }); return id; },
    clearTimeout(key) { timers.delete(key); } };
  const flush = () => new Promise(resolve => setImmediate(resolve));
  async function advance(ms) {
    const end = now + ms;
    for (;;) {
      await flush();
      const next = [...timers.entries()].sort((a, b) => a[1].at - b[1].at)[0];
      if (!next || next[1].at > end) break;
      now = next[1].at;
      timers.delete(next[0]);
      next[1].fn();
    }
    now = end;
  }
  const settings = { remoteKind: 'aira_cloud', account: 'first', bookmarkSyncEnabled: true,
    personalizationSyncEnabled: true, pendingBookmarkSyncAt: 1 };
  const sync = { getAiraSyncSettings: () => settings, initializeAiraSyncSettings: async () => settings };
  const config = { getSettings: () => settings,
    getProviderRuntimeIdentity: kind => kind + ':' + settings.account };
  const attempts = { bookmark: [], personalization: [], history: [] };
  let release;
  async function run(domain, success) {
    attempts[domain].push(now);
    if (domain !== slowDomain || attempts[domain].length > 1) return success;
    return new Promise(resolve => { release = () => resolve({ ok: false, type: 'failed', message: 'fixture failure' }); });
  }
  const runtime = new moduleOutput.exports.SyncExperienceAutomaticRuntime(
    sync, {}, config, {}, { runImmediateSync: () => run('bookmark', { type: 'completed' }) },
    { syncDomainNow: () => run('personalization', { type: 'sync-completed' }) },
    { runNow: () => run('history', { ok: true }), resolveCurrentIdentity: () => ({
      provider: settings.remoteKind, accountUid: settings.account, clientId: 'device'
    }) }, { getState: () => ({ suspended: false }) }, clock, {}, { bump() {} });
  Object.assign(runtime, { personalizationRepositoriesReady: true, isHistoryDomainEnabled: () => true,
    isBookmarkAutomaticSyncActive: () => true, startNetworkRecovery() {} });
  function queue(domain) {
    runtime.requestAutomaticRun(domain === 'bookmark', domain === 'personalization', 'periodic', 'periodic',
      domain === 'history', 'periodic');
  }
  function periodic(domain) {
    if (domain === 'bookmark') runtime.scheduleBookmarkPeriodicRun(100);
    if (domain === 'personalization') runtime.schedulePersonalizationPeriodicRun(100);
    if (domain === 'history') runtime.scheduleHistoryPeriodicRun(100);
  }
  function change(domain) {
    if (domain === 'bookmark') runtime.scheduleBookmarkLocalChangeRun();
    if (domain === 'personalization') runtime.notifyHomeShortcutsChanged();
    if (domain === 'history') runtime.notifyHistoryLocalChanged();
  }
  return { runtime, clock, settings, attempts, advance, queue, periodic, change,
    async fail() { assert.ok(release, 'first request is running'); release(); await flush(); } };
}

for (const [domain, delay] of [['history', 20000], ['personalization', 20000], ['bookmark', 40000]]) {
  test(domain + ' queued periodic and foreground work obeys the deadline established at failure', async () => {
    const f = automaticQueueFixture(domain);
    f.queue(domain);
    await f.advance(16);
    f.periodic(domain);
    f.runtime.scheduleHistoryIfActive('foreground', 5000);
    await f.advance(6000);
    assert.equal(f.attempts[domain].length, 1);
    const failedAt = f.clock.now();
    await f.fail();
    assert.equal(f.attempts[domain].length, 1, 'already queued work bypassed the retry deadline');
    if (domain !== 'history') assert.equal(f.attempts.history.length, 1, 'other domains must keep running');
    f.change(domain);
    f.queue(domain);
    await f.advance(delay - 1);
    assert.equal(f.attempts[domain].length, 1);
    await f.advance(17);
    assert.deepEqual(f.attempts[domain], [1000016, failedAt + delay + 16]);
    f.change(domain);
    await f.advance(({ bookmark: 20000, history: 5000, personalization: 800 })[domain] + 16);
    assert.equal(f.attempts[domain].length, 3, 'a healthy local change still uses its own debounce');
  });

  test(domain + ' manual sync and a new provider identity can each run during backoff', async () => {
    for (const action of ['manual', 'account', 'provider']) {
      const f = automaticQueueFixture(domain);
      f.queue(domain);
      await f.advance(16);
      await f.fail();
      if (action === 'manual') {
        await f.runtime.runManual('sync');
      } else {
        if (action === 'account') f.settings.account = 'second';
        else f.settings.remoteKind = 'self_hosted';
        f.change(domain);
        await f.advance(({ bookmark: 20000, history: 5000, personalization: 800 })[domain] + 16);
      }
      assert.equal(f.attempts[domain].length, 2, action);
    }
  });
}

test('a pre-existing shortcut timer cannot displace the retry after a slow personalization failure', async () => {
  const f = automaticQueueFixture('personalization');
  f.queue('personalization');
  await f.advance(16);
  f.change('personalization');
  await f.fail();
  await f.advance(19999);
  assert.equal(f.attempts.personalization.length, 1);
  await f.advance(17);
  assert.equal(f.attempts.personalization.length, 2);
});

test('a late failure from the previous account cannot delay the new account foreground work', async () => {
  for (const domain of ['history', 'personalization', 'bookmark']) {
    const f = automaticQueueFixture(domain);
    f.queue(domain);
    await f.advance(16);
    f.settings.account = 'second';
    await f.runtime.notifyAccountChanged();
    f.runtime.schedulePendingBookmarkSync();
    await f.fail();
    await f.advance(5100);
    assert.equal(f.attempts[domain].length, 2, domain);
  }
});

test('pending edits during a failed manual backup still get a regular automatic retry', async () => {
  for (const domain of ['bookmark', 'personalization']) {
    const f = automaticQueueFixture(domain);
    const backup = f.runtime.runManual('backup');
    await f.advance(1);
    f.change(domain);
    await f.fail();
    await backup;
    await f.advance((domain === 'bookmark' ? 40000 : 20000) + 16);
    assert.equal(f.attempts[domain].length, 2, domain);
  }
});

function cloudHistoryFixture(respond, initialized = true, provider = 'aira_cloud') {
  const calls = [];
  const waits = [];
  const boundaries = [];
  const settings = { remoteKind: provider };
  const identity = { accountUid: 'test', clientId: 'phone', provider };
  const pages = [];
  const journal = [];
  let now = 1700000000000;
  let confirmed = 0;
  let onWait = () => {};
  // A prior run wrote a page cursor after these visits arrived, then stopped.
  const state = { initialized, cursor: 8, bootstrapHead: 0, bootstrapAfterVisitId: '', updatedAt: now };
  const olderVisits = [{ mutationId: 'visit-1' }, { mutationId: 'visit-2' }];
  let pending = [];
  function load(relativePath) {
    const filename = path.resolve(__dirname, '../AiraBrowser/entry/src/main/ets', relativePath);
    const module = { exports: {} };
    vm.runInNewContext(ts.transpileModule(fs.readFileSync(filename, 'utf8'), {
      compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 }
    }).outputText, {
      module, exports: module.exports, Error,
      Date: class extends Date { static now() { return now; } },
      setTimeout(fn, ms) {
        waits.push(ms);
        const timer = { cancelled: false };
        queueMicrotask(() => {
          onWait(ms);
          if (!timer.cancelled) { now += ms; fn(); }
        });
        return timer;
      },
      clearTimeout(timer) { timer.cancelled = true; },
      require(name) {
        if (name === '@kit.PerformanceAnalysisKit') return { hilog: { warn() {}, error() {} } };
        if (name === '@kit.NetworkKit') return { http: { RequestMethod: { POST: 1 }, HttpDataType: { STRING: 1 } } };
        if (name.endsWith('/AiraSystemHttpRequest')) return { AiraSystemHttpRequest: class {
          async request(url, options) {
            const call = { path: url.split('/').pop(), body: JSON.parse(options.extraData), at: now };
            calls.push(call);
            const result = respond(call, calls.length);
            return { result: typeof result.body === 'string' ? result.body : JSON.stringify(result.body), responseCode: result.status ?? 200, header: result.headers ?? {} };
          }
          destroy() {}
        } };
        if (name.endsWith('/HistorySyncModels')) return { HISTORY_SYNC_EXCHANGE_BATCH_SIZE: 1,
          HISTORY_SYNC_BOOTSTRAP_PAGE_SIZE: 1, normalizeHistorySyncMutationForTransport: mutation => mutation };
        if (name === '@kit.ArkTS') return { taskpool: {
          Priority: { LOW: 2 }, Task: class { constructor(name, fn, ...args) { this.run = () => fn(...args); } },
          async execute(task, priority) { assert.equal(priority, 2); return task.run(); }
        } };
        if (name.endsWith('/AiraSyncSnapshotTask')) return load('services/sync/AiraSyncSnapshotTask.ets');
        if (name.endsWith('/AiraSyncSnapshotJson')) return load('services/sync/AiraSyncSnapshotJson.ets');
        if (name.endsWith('/AiraSyncWorkThrottleService')) return load('services/sync/AiraSyncWorkThrottleService.ets');
        if (name.endsWith('/BrowsingActivitySignal')) return load('common/activity/BrowsingActivitySignal.ets');
        if (name.endsWith('/AiraCloudHistoryRemoteStore')) return remote;
        if (name.endsWith('/AiraPersonalServerInstanceService')) return {
          AIRA_PERSONAL_SERVER_INSTANCE_SERVICE: { createHistoryStore() { return store; } }
        };
        if (name.endsWith('/SyncRecoveryJournal')) return { sharedSyncRecoveryJournal: {
          async open(_settings, owner, domain) {
            journal.push([owner, domain]);
            return { async complete() { journal.push('complete'); } };
          }
        } };
        if (name.endsWith('/AiraSyncJankProbe')) return { AiraSyncJankProbe: { markExtra() {}, endExtra() {} } };
        if (name.endsWith('/AiraDistributionCapabilityOwner')) return { AIRA_DISTRIBUTION_CAPABILITY_OWNER: { isAvailable: () => true } };
        return {};
      }
    }, { filename });
    return module.exports;
  }
  const remote = load('services/sync/AiraCloudHistoryRemoteStore.ets');
  const store = new remote.NetworkAiraCloudHistoryRemoteStore('https://test.invalid', 'test', {
    async getAuthorizationHeader() { return 'test'; }
  });
  const db = {
    async initialize() {}, async pruneHistorySyncProjection() { return 0; },
    async getHistorySyncLocalState() { return { ...state }; },
    async readAiraHistoryEnrollmentBoundary() { return confirmed; },
    async confirmAiraHistoryEnrollment(_uid, _client, at) { confirmed = at; },
    async prepareAiraHistorySyncProviderEnrollment(_uid, _client, after) {
      boundaries.push(after);
      pending = after === 0 ? olderVisits.slice() : [];
    },
    async listHistorySyncOutbox(_uid, limit) { return pending.slice(0, limit); },
    async prepareHistorySyncEnrollment() { return 0; },
    async applyHistorySyncExchange(_uid, _client, response) {
      pending = pending.filter(m => !response.acknowledgements.some(a => a.mutationId === m.mutationId));
      Object.assign(state, { cursor: response.nextCursor, updatedAt: now });
      return 0;
    },
    async applyHistorySyncBootstrap(_uid, _client, response, reset) {
      pages.push({ head: response.bootstrapHead, reset });
      Object.assign(state, {
        initialized: !response.hasMore, cursor: response.hasMore ? 0 : response.bootstrapHead,
        bootstrapHead: response.hasMore ? response.bootstrapHead : 0,
        bootstrapAfterUpdatedSeq: response.nextKey?.updatedSeq ?? 0,
        bootstrapAfterVisitId: response.nextKey?.visitId ?? ''
      });
      return 0;
    }
  };
  const { HistorySyncService } = load('services/sync/HistorySyncService.ets');
  const service = new HistorySyncService(db, { getSettings: () => settings, initialize: async () => settings },
    () => store, undefined, {}, () => identity.provider);
  service.resolveIdentity = () => identity;
  return { calls, waits, boundaries, state, service, pages, journal, db,
    enqueue(mutationId) { pending.push({ mutationId }); }, pending: () => pending.map(m => m.mutationId),
    onWait(fn) { onWait = fn; },
    run: () => service.runAiraCloud(identity, 0, 'target_transition') };
}

function exchangeReply(call) {
  const cursor = call.body.cursor + call.body.mutations.length;
  return { body: { ok: true, acknowledgements: call.body.mutations.map(m => ({ mutationId: m.mutationId })),
    changes: [], nextCursor: cursor, headCursor: cursor, hasMore: false } };
}

test('a hosted rate_limited response waits and retries the same history exchange', async () => {
  const s = cloudHistoryFixture((call, n) => n === 1 ?
    { status: 200, body: { ok: false, code: 'rate_limited', message: '请求过于频繁，请稍后再试。' } } : exchangeReply(call));
  assert.equal((await s.run()).ok, true);
  assert.deepEqual(s.calls[0].body, s.calls[1].body);
  assert.ok(s.calls[1].at - s.calls[0].at >= 60000);
  assert.ok(s.calls[2].at - s.calls[1].at >= 750);
});

test('bootstrap honors HTTP 429 Retry-After even with a non-JSON body', async () => {
  const s = cloudHistoryFixture((call, n) => {
    if (n === 1) return { status: 429, headers: { 'Retry-After': '75' }, body: 'slow down' };
    if (call.path === 'bootstrap') return { body: { ok: true, bootstrapHead: 8, headCursor: 8, hasMore: false,
      visits: [], deletedVisitIds: [], deleteRanges: [], clearBefore: 0 } };
    return exchangeReply(call);
  }, false);
  assert.equal((await s.run()).ok, true);
  assert.equal(s.calls[0].path, 'bootstrap');
  assert.deepEqual(s.calls[0].body, s.calls[1].body);
  assert.ok(s.calls[1].at - s.calls[0].at >= 75000);
});

test('only a completed enrollment advances the next switch boundary', async () => {
  let shouldFail = true;
  const s = cloudHistoryFixture(call => {
    if (shouldFail && call.body.mutations[0]?.mutationId === 'visit-2') {
      return { status: 403, body: { ok: false, code: 'forbidden', message: 'denied' } };
    }
    return exchangeReply(call);
  });
  await assert.rejects(s.run(), /denied/);
  assert.equal(s.state.cursor, 9);
  shouldFail = false;
  await s.run();
  await s.run();
  assert.deepEqual(s.boundaries.slice(0, 2), [0, 0]);
  assert.ok(s.boundaries[2] > 0);
  assert.ok(s.calls.some(c => c.body.cursor >= 9 && c.body.mutations[0]?.mutationId === 'visit-2'));
});

test('a changed account during cooldown sends no further request', async () => {
  const s = cloudHistoryFixture(() => ({ status: 429, body: { ok: false, code: 'rate_limited', message: 'slow down' } }));
  s.service.runAccountUid = 'test';
  let cancellation;
  s.onWait(() => { cancellation = s.service.cancelForIdentityChange('other-account'); });
  const attempt = s.run();
  s.service.runPromise = attempt.catch(() => {});
  await assert.rejects(attempt, /账号已切换/);
  await cancellation;
  assert.equal(s.calls.length, 1);
});

test('persistent rate limiting stops after bounded retries', async () => {
  const s = cloudHistoryFixture(() => ({ status: 429, body: { ok: false, code: 'rate_limited', message: 'slow down' } }));
  await assert.rejects(s.run(), /slow down/);
  assert.equal(s.calls.length, 3);
});

test('a long server cooldown is respected across manual attempts', async () => {
  const s = cloudHistoryFixture(() => ({ status: 429, headers: { 'retry-after': '300' },
    body: { code: 'rate_limited', message: 'slow down' } }));
  await assert.rejects(s.run(), /slow down/);
  await assert.rejects(s.run(), /请求过于频繁/);
  assert.equal(s.calls.length, 1);
  assert.equal(s.waits.length, 0);
});

test('an authentication rejection still refreshes once and resends the batch', async () => {
  const s = cloudHistoryFixture((call, n) => n === 1 ?
    { status: 401, body: { code: 'auth_required', message: 'refresh token' } } : exchangeReply(call));
  await s.run();
  assert.deepEqual(s.calls[0].body, s.calls[1].body);
  assert.equal(s.calls[0].at, s.calls[1].at);
});

test('a long pull completes below the hosted per-minute request budget', async () => {
  const times = [];
  const s = cloudHistoryFixture((call, n) => {
    times.push(call.at);
    assert.ok(times.filter(at => at > call.at - 60000).length <= 120);
    const result = exchangeReply(call);
    result.body.nextCursor = call.body.cursor + 1;
    result.body.headCursor = 158;
    result.body.hasMore = n < 150;
    return result;
  });
  assert.equal((await s.run()).ok, true);
  assert.equal(s.state.cursor, 158);
  assert.equal(s.calls.length, 150);
});

test('application-level limits honor a Retry-After HTTP date', async () => {
  const s = cloudHistoryFixture((call, n) => n === 1 ? {
    status: 200, headers: { 'retry-after': new Date(call.at + 85000).toUTCString() },
    body: { ok: false, code: 'rate_limited', message: 'slow down' }
  } : exchangeReply(call));
  assert.equal((await s.run()).ok, true);
  assert.equal(s.calls[1].at - s.calls[0].at, 85000);
});

function bootstrapPage(bootstrapHead, nextKey) {
  return { body: { ok: true, bootstrapHead, headCursor: bootstrapHead, hasMore: !!nextKey,
    visits: [], deletedVisitIds: [], deleteRanges: [], clearBefore: 0, nextKey } };
}

test('a rejected Personal Server bootstrap position restarts once, retaining outbox until the exchange commits', async () => {
  const s = cloudHistoryFixture((call, n) => {
    if (n === 1) return { status: 400, body: { code: 'invalid_bootstrap_head', message: 'stale head' } };
    if (call.path === 'bootstrap') return bootstrapPage(3);
    return exchangeReply(call);
  }, false, 'self_hosted');
  Object.assign(s.state, { bootstrapHead: 12, bootstrapAfterUpdatedSeq: 4, bootstrapAfterVisitId: 'saved' });
  s.enqueue('pending');
  assert.equal((await s.service.runNow()).ok, true);
  assert.equal(s.calls[0].body.bootstrapHead, 12);
  assert.equal(s.calls[0].body.afterVisitId, 'saved');
  assert.equal(s.calls[1].body.bootstrapHead, undefined);
  assert.equal(s.calls[1].body.afterVisitId, undefined);
  assert.deepEqual(s.pages, [{ head: 3, reset: true }]);
  assert.equal(s.calls[2].body.cursor, 3);
  assert.deepEqual(s.calls[2].body.mutations, [{ mutationId: 'pending' }]);
  assert.deepEqual(s.pending(), []);
  assert.deepEqual(s.journal, [['self_hosted', 'history'], 'complete']);
});

test('invalid bootstrap reset is bounded and never triggered by transport or authorization errors', async () => {
  for (const [code, head, count] of [['invalid_bootstrap_head', 12, 2], ['invalid_bootstrap_head', 0, 1],
    ['forbidden', 12, 1], ['network', 12, 1]]) {
    const s = cloudHistoryFixture(() => ({ status: 400, body: { code, message: 'rejected' } }), false, 'self_hosted');
    s.state.bootstrapHead = head;
    s.enqueue('pending');
    assert.equal((await s.service.runNow()).ok, false);
    assert.equal(s.calls.length, count);
    assert.deepEqual(s.pages, []);
    assert.equal(s.state.bootstrapHead, head);
    assert.deepEqual(s.pending(), ['pending']);
    assert.deepEqual(s.journal, [['self_hosted', 'history']]);
  }
});

for (const provider of ['aira_cloud', 'self_hosted']) {
  test(provider + ' replays the last durable bootstrap key and unacknowledged mutation after two interruptions', async () => {
    const s = cloudHistoryFixture((call, n) => {
      if (n === 1) return bootstrapPage(8, { updatedSeq: 3, visitId: 'saved' });
      if (n === 2 || n === 4) throw new Error('lost reply');
      if (call.path === 'bootstrap') return bootstrapPage(8);
      return exchangeReply(call);
    }, false, provider);
    s.enqueue('pending');
    assert.equal((await s.service.runNow()).ok, false);
    assert.equal(s.state.bootstrapAfterVisitId, 'saved');
    assert.equal((await s.service.runNow()).ok, false);
    assert.equal(s.state.cursor, 8);
    assert.deepEqual(s.pending(), ['pending']);
    assert.equal((await s.service.runNow()).ok, true);
    assert.deepEqual(s.calls[1].body, s.calls[2].body);
    assert.deepEqual(s.calls[3].body, s.calls[4].body);
    assert.deepEqual(s.pages, [{ head: 8, reset: true }, { head: 8, reset: false }]);
    assert.deepEqual(s.pending(), []);
    assert.deepEqual(s.journal, [[provider, 'history'], [provider, 'history'], [provider, 'history'], 'complete']);
  });
}

test('an unrelated receipt or an impossible exchange position cannot advance or clear pending work', async () => {
  for (const invalid of [{ acknowledgements: [{ mutationId: 'not-sent' }] }, { nextCursor: 10 },
    { nextCursor: 7 }, { hasMore: true, nextCursor: 8 }]) {
    const s = cloudHistoryFixture(call => ({ body: { ...exchangeReply(call).body, ...invalid } }));
    s.enqueue('sent');
    s.enqueue('not-sent');
    assert.equal((await s.service.runNow()).ok, false);
    assert.equal(s.state.cursor, 8);
    assert.deepEqual(s.pending(), ['sent', 'not-sent']);
    assert.deepEqual(s.journal, [['aira_cloud', 'history']]);
  }
});

test('a malformed or unrelated bootstrap page keeps the previous durable position for retry', async () => {
  for (const invalid of [{ bootstrapHead: 7 }, { hasMore: undefined }, { hasMore: true, nextKey: { updatedSeq: 3,
    visitId: 'saved' } }, { hasMore: true, nextKey: { updatedSeq: 11, visitId: 'bad' } }]) {
    const s = cloudHistoryFixture((call, n) => {
      if (n !== 1) throw new Error('unexpected continuation');
      return { body: { ...bootstrapPage(8).body, ...invalid } };
    }, false, 'self_hosted');
    Object.assign(s.state, { bootstrapHead: 8, bootstrapAfterUpdatedSeq: 3, bootstrapAfterVisitId: 'saved' });
    s.enqueue('pending');
    assert.equal((await s.service.runNow()).ok, false);
    assert.equal(s.calls.length, 1);
    assert.deepEqual(s.pages, []);
    assert.equal(s.state.bootstrapAfterVisitId, 'saved');
    assert.deepEqual(s.pending(), ['pending']);
  }
});

test('edits queued during a successful automatic run get one debounce after completion', async () => {
  const f = automaticQueueFixture('none');
  let finish;
  const attempts = [];
  f.runtime.historySyncService.runNow = async () => {
    attempts.push(f.clock.now());
    if (attempts.length === 1) await new Promise(resolve => { finish = resolve; });
    return { ok: true, appliedChangeCount: 0, uploadedMutationCount: 1 };
  };
  f.queue('history');
  await f.advance(16);
  f.change('history');
  await f.advance(6000);
  f.change('history');
  await f.advance(6000);
  finish();
  await f.advance(4999);
  assert.equal(attempts.length, 1, 'queued timer must not immediately start a second CPU burst');
  await f.advance(17);
  assert.equal(attempts.length, 2);
  await f.advance(20000);
  assert.equal(attempts.length, 2);
});

test('idle periodic history checks retain their long interval but local edits stay responsive', async () => {
  const f = automaticQueueFixture('none');
  f.runtime.historySyncService.runNow = async () => {
    f.attempts.history.push(f.clock.now());
    return { ok: true, appliedChangeCount: 0, uploadedMutationCount: 0 };
  };
  f.queue('history');
  await f.advance(16 + 180000 + 16);
  assert.equal(f.attempts.history.length, 2);
  await f.advance(180000 + 16);
  assert.equal(f.attempts.history.length, 2, 'the idle timer was replaced by the busy cadence');
  f.change('history');
  await f.advance(5016);
  assert.equal(f.attempts.history.length, 3);
});
