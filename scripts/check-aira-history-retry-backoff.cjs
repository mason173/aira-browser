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
  if (name.endsWith('/AiraSyncJankProbe')) return { AiraSyncJankProbe: {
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

function cloudHistoryFixture(respond, initialized = true) {
  const calls = [];
  const waits = [];
  const boundaries = [];
  const settings = { provider: 'aira_cloud' };
  const identity = { accountUid: 'test', clientId: 'phone', provider: 'aira_cloud' };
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
        if (name.endsWith('/AiraCloudHistoryRemoteStore')) return remote;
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
    async applyHistorySyncBootstrap() { state.initialized = true; return 0; }
  };
  const { HistorySyncService } = load('services/sync/HistorySyncService.ets');
  const service = new HistorySyncService(db, { getSettings: () => settings }, () => store, undefined, {}, () => identity.provider);
  service.resolveIdentity = () => identity;
  return { calls, waits, boundaries, state, service, onWait(fn) { onWait = fn; },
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
