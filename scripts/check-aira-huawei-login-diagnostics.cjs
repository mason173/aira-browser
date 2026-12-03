#!/usr/bin/env node
'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const { test } = require('node:test');
const ts = require('./lib/deveco-typescript.cjs');

// Run the native login, server exchange, credential store and provider activation.
function fixture(failure = '', nativeError = { code: 401 }) {
  const sourceRoot = path.resolve(__dirname, '../AiraBrowser/entry/src/main/ets');
  const modules = new Map();
  const logs = [];
  const calls = { requests: [], exchanges: [], revoked: [], saves: [], profiles: [] };
  const failAt = stage => { if (stage === failure) throw nativeError; };
  let secret, account = { uid: '', displayName: '', photoUrl: '' }, activeUid = 'fixture-user';
  let invalidState = false, lastCode = 0;
  const asset = { Tag: { ALIAS: 1, SECRET: 2, ACCESSIBILITY: 3, SYNC_TYPE: 4, CONFLICT_RESOLUTION: 5, RETURN_TYPE: 6 },
    Accessibility: {}, SyncType: {}, ConflictResolution: {}, ReturnType: {}, ErrorCode: { NOT_FOUND: -1 },
    async query() { return secret ? [new Map([[2, secret]])] : []; },
    async add(attributes) { failAt('session-storage'); secret = attributes.get(2); }, async remove() { secret = undefined; }
  };
  const sdk = { HuaweiIDProvider: class {
    createLoginWithHuaweiIDRequest() { return {}; }
    createAuthorizationWithHuaweiIDRequest() { return { profile: true }; }
  }, AuthenticationController: class {
    async executeRequest(req) {
      if (req.profile) {
        calls.profiles.push(req.forceAuthorization);
        assert.deepEqual(Array.from(req.scopes), ['openid', 'profile']);
        failAt('huawei-login');
        const data = { nickName: '昵称', avatarUri: 'https://example.test/avatar',
          unionID: failure === 'profile-mismatch' ? 'other-union' : 'union-' + activeUid };
        if (req.forceAuthorization) {
          assert.deepEqual(Array.from(req.permissions), ['serviceauthcode']);
          if (failure !== 'missing-code') data.authorizationCode = 'code-' + ++lastCode;
        } else {
          assert.equal(req.permissions, undefined);
        }
        return { state: invalidState ? 'different' : req.state, data };
      }
      calls.requests.push(req.forceLogin); failAt('huawei-login');
      return { state: invalidState ? 'different' : req.state, data: { authorizationCode: 'code-' + ++lastCode } };
    }
  } };
  const net = { RequestMethod: {}, HttpDataType: {}, createHttp() { return {
    async request(url, options) {
      const body = JSON.parse(options.extraData);
      if (url.endsWith('/logout')) { calls.revoked.push(body.authToken); return { responseCode: 200, result: '{}' }; }
      assert.ok(url.endsWith('/account/session/huawei'));
      calls.exchanges.push(body);
      failAt('session-exchange');
      const result = body.expectedUid && body.expectedUid !== activeUid ? { ok: false, code: 'uid_token_mismatch' } :
        { ok: true, uid: activeUid, unionId: 'union-' + activeUid, token: 'aira_session_' + lastCode,
          expiresAt: Date.now() + 86400000 };
      return { responseCode: 200, result: JSON.stringify(result) };
    }, destroy() {}
  }; } };
  const snapshot = () => ({ huaweiCloud: account, huaweiSpace: account });
  const mocks = {
    '@kit.AccountKit': { authentication: sdk }, '@kit.AssetStoreKit': { asset }, '@kit.NetworkKit': { http: net },
    '@kit.PerformanceAnalysisKit': { hilog: { warn(...args) { logs.push(args.join(' ')); } } },
    '@kit.ArkTS': { util: { generateRandomUUID: () => 'fixture-state',
      TextEncoder: { create: () => ({ encodeInto: text => new TextEncoder().encode(text) }) },
      TextDecoder: { create: () => ({ decodeToString: bytes => new TextDecoder().decode(bytes) }) } } },
    'app/runtime/AppRuntimeContext': { AppRuntimeContext: { getUIAbilityContext: () => ({}) } },
    'common/config/AiraDistributionCapabilityOwner': {
      AIRA_HOSTED_API_BASE_URL: 'https://test.invalid', AIRA_DISTRIBUTION_CAPABILITY_OWNER: { isAvailable: () => true }
    },
    'common/config/AiraLocalTestAuth': { resolveAiraLocalTestIdentity: () => undefined },
    'common/models/AiraSyncModels': { resolveAiraHuaweiAccountIdentity: cloud => cloud },
    'data/preferences/ArkAiraSyncConfigStorageAdapter': { appSyncConfigStore: { initialize: async () => snapshot() } },
    'services/sync/AiraSyncConfigStore': { AIRA_HUAWEI_SPACE_BOOKMARK_DATABASE_NAME: 'fixture' }
  };
  function load(relative) {
    if (mocks[relative]) return mocks[relative];
    if (modules.has(relative)) return modules.get(relative).exports;
    const filename = path.join(sourceRoot, relative + '.ets');
    const code = ts.transpileModule(fs.readFileSync(filename, 'utf8'), {
      compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 }
    }).outputText;
    const module = { exports: {} };
    modules.set(relative, module);
    vm.runInNewContext(code, { module, exports: module.exports, Uint8Array, require(name) {
      if (mocks[name]) return mocks[name];
      if (!name.startsWith('.')) throw new Error('Unexpected native import: ' + name);
      const resolved = path.posix.normalize(path.posix.join(path.posix.dirname(relative), name));
      return load(resolved);
    } }, { filename });
    return module.exports;
  }
  const { SyncExperienceProviderActivation } = load('core/sync/SyncExperienceProviderActivation');
  async function save(uid, displayName, photoUrl) {
    failAt('settings-save');
    account = { uid, displayName, photoUrl }; calls.saves.push(uid); return snapshot();
  }
  const activation = new SyncExperienceProviderActivation({
    async initializeAiraSyncSettings() { failAt('settings-initialize'); },
    saveHuaweiCloudConfig: save, saveHuaweiSpaceConfig: save,
    async checkHuaweiSpaceCapability() { failAt('huawei-space-capability'); },
    async clearHuaweiIdentity() { account = { uid: '' }; }
  }, async () => { failAt('identity-change'); });
  const { HuaweiAccountSyncAuthService } = load('services/sync/HuaweiAccountSyncAuthService');
  return { activation, auth: new HuaweiAccountSyncAuthService(), load, calls, logs,
    legacy(uid) { account = { uid, displayName: '已有昵称', photoUrl: '' }; },
    switchHuawei(uid) { activeUid = uid; }, invalidateState() { invalidState = true; } };
}

for (const stage of ['settings-initialize', 'huawei-login', 'session-exchange', 'session-storage',
  'settings-save', 'identity-change', 'huawei-space-capability']) {
  test('login diagnoses ' + stage + ' without logging credential fields', async () => {
    const f = fixture(stage, { code: 401, message: 'Parameter check failed. token=private-token' });
    const result = stage === 'huawei-space-capability' ? await f.activation.signInHuaweiSpaceAccountOnly() :
      await f.activation.signInHuaweiAccountOnly();
    assert.equal(result.type, 'failed');
    assert.ok(result.message.includes('stage=' + stage), result.message);
    assert.ok(result.message.includes('401'));
    assert.doesNotMatch(result.message + f.logs.join(' '), /private-token/);
  });
}
test('one Huawei authorization signs in with the chosen avatar and nickname; membership and sync reuse that session', async () => {
  const f = fixture();
  assert.equal((await f.activation.signInHuaweiAccountOnly()).type, 'saved');
  assert.deepEqual(f.calls.requests, []);
  assert.deepEqual(f.calls.saves, ['fixture-user']);
  const identity = await f.auth.getCurrentIdentity();
  assert.equal(identity.displayName, '昵称');
  assert.equal(identity.photoUrl, 'https://example.test/avatar');
  const token = await f.auth.getCurrentAccessToken(true);
  assert.equal(await f.auth.getCurrentAccessTokenForUid('fixture-user', true), token);
  assert.equal(f.calls.exchanges.length, 1);
  assert.deepEqual(f.calls.exchanges[0], { authorizationCode: 'code-1', expectedUid: '' });
  assert.deepEqual(f.calls.profiles, [true]);
  await assert.rejects(f.auth.getCurrentAccessTokenForUid('other'));
  await f.activation.clearHuaweiAccountIdentity();
  assert.deepEqual(f.calls.revoked, [token]);
  assert.equal(await f.auth.getCurrentAccessToken(), '');
});
test('declining the authorization or receiving no code cannot create a session', async () => {
  const cancelled = fixture('huawei-login', { code: 1001502012 });
  for (const f of [cancelled, fixture('missing-code')]) {
    const result = await f.activation.signInHuaweiAccountOnly();
    assert.equal(result.type, 'failed');
    if (f === cancelled) assert.equal(result.message, '已取消华为账号登录。');
    assert.deepEqual(f.calls.exchanges, []);
    assert.deepEqual(f.calls.saves, []);
    assert.deepEqual(f.calls.requests, []);
  }
});
test('profile information must match the server-verified Huawei identity', async () => {
  const f = fixture('profile-mismatch');
  const result = await f.activation.signInHuaweiAccountOnly();
  assert.equal(result.type, 'failed');
  assert.deepEqual(f.calls.saves, []);
  assert.equal(f.calls.revoked.length, 1);
});
test('Huawei Space sign-in saves the same profile and background refresh never requests consent', async () => {
  const f = fixture();
  assert.equal((await f.activation.signInHuaweiSpaceAccountOnly()).type, 'saved');
  assert.equal((await f.auth.getCurrentIdentity()).photoUrl, 'https://example.test/avatar');
  await f.auth.refreshCurrentIdentityProfile();
  assert.deepEqual(f.calls.profiles, [true, false]);
  assert.equal(f.calls.exchanges.length, 1);
});
test('old installations use one silent exchange matching the previously stored UID', async () => {
  const f = fixture();
  f.legacy('fixture-user');
  await Promise.all([f.auth.getCurrentAccessToken(), f.auth.getCurrentAccessTokenForUid('fixture-user')]);
  assert.deepEqual(f.calls.requests, [false]);
  assert.deepEqual(f.calls.profiles, []);
  assert.equal(f.calls.exchanges[0].expectedUid, 'fixture-user');
  assert.deepEqual(f.calls.saves, []);
});
test('switching the system Huawei account cannot migrate a different local UID', async () => {
  const f = fixture();
  f.legacy('prior-user');
  await assert.rejects(f.auth.getCurrentAccessTokenForUid('prior-user'));
  assert.deepEqual(f.calls.saves, []);
  assert.equal((await f.activation.signInHuaweiAccountOnly()).type, 'failed');
  await f.activation.clearHuaweiAccountIdentity();
  assert.equal((await f.activation.signInHuaweiAccountOnly()).type, 'saved');
  assert.deepEqual(f.calls.saves, ['fixture-user']);
});
test('a response from another native login request cannot reach the exchange', async () => {
  const f = fixture(); f.invalidateState();
  assert.equal((await f.activation.signInHuaweiAccountOnly()).type, 'failed');
  assert.equal(f.calls.exchanges.length, 0);
});
test('failed Huawei Space readiness preserves the current device session', async () => {
  const f = fixture('huawei-space-capability');
  await f.activation.signInHuaweiAccountOnly();
  const token = await f.auth.getCurrentAccessToken();
  const result = await f.activation.signInHuaweiSpaceAccountOnly();
  assert.equal(result.type, 'failed');
  assert.match(result.message, /stage=huawei-space-capability/);
  assert.equal(await f.auth.getCurrentAccessToken(), token);
  assert.deepEqual(f.calls.saves, ['fixture-user']);
});
test('a secure storage failure never publishes the new account in settings', async () => {
  const f = fixture('session-storage');
  assert.equal((await f.activation.signInHuaweiAccountOnly()).type, 'failed');
  assert.deepEqual(f.calls.saves, []);
  assert.equal(f.calls.revoked.length, 1);
});
test('logout queued during migration leaves no usable credential', async () => {
  const f = fixture();
  f.legacy('fixture-user');
  await Promise.all([f.auth.getCurrentAccessTokenForUid('fixture-user'), f.activation.clearHuaweiAccountIdentity()]);
  assert.equal(await f.auth.getCurrentAccessToken(), '');
  assert.equal(f.calls.revoked.length, 1);
});
test('a bare Huawei login error retains the stage without inventing a native message', async () => {
  const f = fixture('huawei-login');
  const result = await f.activation.signInHuaweiAccountOnly();
  assert.match(result.message, /stage=huawei-login, code=401, message=\(no native message\)/);
});
