'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const { test } = require('node:test');
const ts = require('./lib/deveco-typescript.cjs');

const root = path.join(__dirname, '../AiraBrowser/entry/src/main/ets');
const now = { value: 10000000 };

function load(name, dependencies) {
  const source = fs.readFileSync(path.join(root, name + '.ets'), 'utf8');
  const code = ts.transpileModule(source, { compilerOptions: {
    module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2021
  } }).outputText;
  const exports = {};
  vm.runInNewContext(code, { exports, require: key => dependencies[key] ?? {},
    Date: { now: () => now.value }, AppStorage: { setOrCreate() {} } });
  return exports;
}

const policy = load('services/membership/MembershipRefreshPolicyService', {});
const emptyView = () => ({ uid: '', fetchedAt: 0 });
const hilog = {
  warn() {}, info() {},
  error(_domain, _tag, message, ...args) { throw new Error([message, ...args].join(' ')); }
};
const { MembershipFeature } = load('features/membership/MembershipFeature', {
  '../../services/membership/MembershipRefreshPolicyService': policy,
  '../../services/membership/HuaweiIapProductCatalog': { isAiraProLifetimeProductId: () => false },
  '../../common/models/MembershipModels': { buildEmptyLapsedProView: emptyView, buildEmptyNewUserGiftView: emptyView },
  '@kit.PerformanceAnalysisKit': { hilog }
});
const { AccountIdentityChangeCoordinator } = load('core/account/AccountIdentityChangeCoordinator', {});
const { RenewalReminderCoordinator } = load('core/membership/RenewalReminderCoordinator', {});
const regular = { privacyMode: 'regular' };

function fixture() {
  let uid = 'A';
  let state = {
    userId: uid, plan: 'club', accessFlags: ['club'],
    accountFirstSeenAt: 0, accountLastSeenAt: 0, lastSyncedAt: now.value
  };
  const calls = [];
  const entitlements = [];
  let notifications = 0;
  const repo = {
    initialize: async () => {}, getState: () => state,
    getEntitlementProof: () => '', getSnapshot: () => ({ state, quotas: [] }),
    async updateSnapshotAndClearEntitlementProofIf(guard, _uid, update) {
      if (!guard()) return;
      const snapshot = update(this.getSnapshot());
      state = snapshot.state;
      return snapshot;
    },
    async updateStateIf(guard, update) {
      if (!guard()) return;
      state = update(state);
      return state;
    }
  };
  const api = {
    async fetchEntitlementState(id) {
      entitlements.push(id);
      return { ok: true, membershipGrant: { uid: id, plan: 'club' } };
    },
    async fetchAccountProfile(id) {
      calls.push(id);
      return { ok: true, accountProfile: { uid: id, firstSeenAt: 1, lastSeenAt: 5 } };
    }
  };
  const config = { initialize: async () => {}, isInitialized: () => true };
  const feature = new MembershipFeature(repo, {}, {}, api, config, {}, {}, {}, {}, {}, {}, {});
  feature.getHuaweiUid = () => uid;
  feature.getState = () => state;
  feature.isEffectAllowed = (_intent, boundary) => boundary.privacyMode === 'regular';
  feature.setStateChangeHandler(() => { notifications++; });
  return {
    feature, api, calls, entitlements, state: () => state, notifications: () => notifications,
    switchTo(id) {
      uid = id;
      feature.activateAccountScope(uid);
      state = { ...state, userId: uid };
    }
  };
}
const read = f => f.feature.refreshAccountProfileForBoundary(regular);

test('login and sync settings reuse the in-flight and recently committed account profile', async () => {
  const f = fixture();
  await Promise.all([read(f), read(f), read(f)]);
  for (let i = 0; i < 10; i++) await read(f);
  assert.equal(f.calls.length, 1);
  assert.equal(f.state().accountFirstSeenAt, 1);
  assert.equal(f.notifications(), 0, 'seen timestamps do not change cloud sync permissions');
  now.value += policy.MEMBERSHIP_REFRESH_DEFAULT_FRESH_MS;
  await read(f);
  assert.equal(f.calls.length, 2);
});
test('a rejected profile can retry and a private caller cannot issue a request', async () => {
  const f = fixture();
  const success = f.api.fetchAccountProfile;
  f.api.fetchAccountProfile = async () => { throw new Error('offline'); };
  await read(f);
  f.api.fetchAccountProfile = success;
  await f.feature.refreshAccountProfileForBoundary({ privacyMode: 'private' });
  assert.equal(f.calls.length, 0);
  await read(f);
  assert.equal(f.calls.length, 1);
});
test('sign-out and returning to the same UID discard pending work from the previous login', async () => {
  const f = fixture();
  const success = f.api.fetchAccountProfile;
  let finish, started;
  const requested = new Promise(resolve => { started = resolve; });
  f.api.fetchAccountProfile = () => new Promise(resolve => { finish = resolve; started(); });
  const stale = read(f);
  await requested;
  f.switchTo('');
  f.switchTo('A');
  f.api.fetchAccountProfile = success;
  await read(f);
  finish({ ok: true, accountProfile: { uid: 'A', firstSeenAt: 1, lastSeenAt: 100 } });
  await stale;
  await read(f);
  assert.equal(f.state().accountLastSeenAt, 5);
  assert.equal(f.calls.length, 1);
});

test('account reconciliation, sync permission checks and reminders share a confirmed membership', async () => {
  const f = fixture();
  const signal = { bump() {} };
  const account = new AccountIdentityChangeCoordinator(f.feature, { async ensureAccountScope() {} }, signal,
    undefined, undefined, undefined, signal);
  const reminder = new RenewalReminderCoordinator(f.feature, {}, {}, {}, {});
  reminder.isDistributionEligible = () => true;
  reminder.canPresent = () => true;
  // A recent persisted grant still needs one full check on a new login.
  await account.handleHuaweiIdentityChanged('A');
  await f.feature.refreshState({ force: false });
  await account.handleHuaweiIdentityChanged('A');
  await reminder.evaluate(reminder.evaluationGeneration);
  assert.deepEqual(f.entitlements, ['A']);
  // A purchase or restore can explicitly re-read the server immediately.
  await f.feature.refreshState({ force: true });
  assert.deepEqual(f.entitlements, ['A', 'A']);
  f.switchTo('B');
  await f.feature.refreshSessionEntitlements();
  f.switchTo('A');
  await f.feature.refreshSessionEntitlements();
  assert.deepEqual(f.entitlements, ['A', 'A', 'B', 'A']);
  now.value += policy.MEMBERSHIP_REFRESH_DEFAULT_FRESH_MS;
  await f.feature.refreshSessionEntitlements();
  assert.equal(f.entitlements.length, 5);
});
