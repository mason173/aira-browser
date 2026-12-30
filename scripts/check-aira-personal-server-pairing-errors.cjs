const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const { test } = require('node:test');
const ts = require('./lib/deveco-typescript.cjs');

const root = path.resolve(__dirname, '../AiraBrowser/entry/src/main');
const file = path.join(root, 'ets/services/sync/AiraPersonalServerInstanceService.ets');
const code = ts.transpileModule(fs.readFileSync(file, 'utf8'), { compilerOptions: {
  module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2021
} }).outputText;
const resources = JSON.parse(fs.readFileSync(path.join(root, 'resources/en_US/element/string.json'))).string;
const strings = new Map(resources.map(entry => ['app.string.' + entry.name, entry.value]));
const discovery = { ok: true, product: 'aira-personal-server', instanceId: 'test', protocolVersion: 1,
  capabilities: { bookmarks: { version: 4, protocol: 'test-protocol' }, history: { version: 1 },
    personalization: { version: 2 }, novelBookshelf: { version: 2 }, pagePush: { version: 1 }, crossDeviceTabs: { version: 1 } } };
const response = (status, body, redirects = 0) => ({ responseCode: status, result: body,
  connectionExtraInfo: { redirectCount: redirects } });

function instanceService(responses, requests = []) {
  class Request {
    async request(url, options) {
      requests.push({ url, ...options });
      const next = responses.shift();
      if (next instanceof Error) throw next;
      assert.ok(next, 'unexpected request ' + url);
      return next;
    }
    destroy() {}
  }
  const dependencies = {
    '../network/AiraSystemHttpRequest': { AiraSystemHttpRequest: Request },
    '@kit.NetworkKit': { http: { RequestMethod: { GET: 'GET', POST: 'POST' }, HttpDataType: { STRING: 0 } } },
    '../../common/models/AiraSyncModels': { AIRA_CLOUD_BOOKMARK_SYNC_PROTOCOL_ID: 'test-protocol' },
    '../../core/resources/AppResourceText': { resolveAppResourceText: value => value }
  };
  const exports = {};
  vm.runInNewContext(code, { exports, require: key => dependencies[key] ?? {},
    $r: (key, ...args) => strings.get(key).replace(/%(\d+)\$[ds]/g, (_, index) => String(args[index - 1])) });
  return exports;
}

function pair(responses, activeInstanceId = '') {
  return instanceService(responses).AIRA_PERSONAL_SERVER_INSTANCE_SERVICE.pair(
    'http://sync.example/base', '123', 'phone', 'Aira HarmonyOS', activeInstanceId);
}

test('reports the specific path for discovery and pairing failures', async () => {
  await assert.rejects(pair([response(404, '<html>')]), /\/base\/\.well-known\/aira.*HTTP 404/);
  await assert.rejects(pair([response(200, JSON.stringify(discovery)), response(404, '<html>')]),
    /\/base\/v1\/pairing\/exchange.*HTTP 404/);
});
test('keeps HTTP status and usable server detail; malformed detail uses status fallback', async () => {
  await assert.rejects(pair([response(401, '{"message":"Code expired"}')]), /HTTP 401 \(\/base\/\.well-known\/aira\): Code expired/);
  await assert.rejects(pair([response(200, JSON.stringify(discovery)), response(404, '{"message":"Route not found"}')]),
    /HTTP 404.*pairing\/exchange.*Route not found/);
  await assert.rejects(pair([response(502, '{"message":{"detail":"bad"}}')]), /HTTP 502/);
  await assert.rejects(pair([response(304, '')]), /failed \(HTTP 304\)/);
});
test('distinguishes followed redirects and loops while accepting valid redirected discovery', async () => {
  await assert.rejects(pair([response(200, '<html>', 1)]), /redirect.*final HTTP 200/);
  await assert.rejects(pair([response(200, '<html>')]), /unreadable response \(HTTP 200\)/);
  await assert.rejects(pair([Object.assign(new Error(), { code: 2300047 })]), /redirected too many times/);
  const paired = await pair([response(200, JSON.stringify(discovery), 1), response(200, JSON.stringify({
    ok: true, instanceId: 'test', token: 'test-token', deviceId: 'phone', credentialId: 'test-credential'
  }))]);
  assert.equal(paired.config.credentialId, 'test-credential');
});

test('an active server cannot be silently replaced and a refused switch does not spend a pairing code', async () => {
  const responses = [response(200, JSON.stringify(discovery)), response(500, '')];
  await assert.rejects(pair(responses, 'another-instance'), /Disconnect/);
  assert.equal(responses.length, 1);
});

const { load } = require('./lib/sync-scenario-loader.cjs');
const { AiraSyncConfigStore, createDefaultAiraSyncSettings } = load('services/sync/AiraSyncConfigStore');
const coordinatorCode = ts.transpileModule(
  fs.readFileSync(path.join(root, 'ets/core/sync/SyncExperienceCoordinator.ets'), 'utf8'),
  { compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2021 } }
).outputText;
const address = 'https://sync.example/base';
const found = id => response(200, JSON.stringify({ ...discovery, instanceId: id }));
const exchanged = id => response(200, JSON.stringify({
  ok: true, instanceId: id, token: 'new-token', deviceId: 'phone', credentialId: 'new-credential'
}));

function recovery(responses, remoteKind = 'self_hosted') {
  const requests = [], events = [], exports = {};
  const initial = createDefaultAiraSyncSettings();
  initial.sourceId = 'phone';
  initial.remoteKind = remoteKind;
  initial.webdav.endpoint = 'https://dav.example';
  Object.assign(initial.selfHosted, { baseUrl: address, instanceId: 'original', deviceToken: 'old-token',
    credentialId: 'old-credential', protocolVersion: 1 });
  const store = new AiraSyncConfigStore({
    readSettings: async () => initial,
    writeSettings: async () => events.push('save')
  });
  const service = instanceService(responses, requests);
  vm.runInNewContext(coordinatorCode, { exports, $r: key => key, require(name) {
    if (name.endsWith('/AiraPersonalServerInstanceService')) return service;
    if (name.endsWith('/AiraSyncModels')) return load('common/models/AiraSyncModels');
    if (name.endsWith('/AppResourceText')) return { resolveAppResourceText: key => key };
    return {};
  } });
  const owner = Object.assign(Object.create(exports.SyncExperienceCoordinator.prototype), {
    automaticRuntime: {
      runProviderTransition: async action => {
        events.push('enter');
        try { return await action(); } finally { events.push('leave'); }
      },
      cancelBookmarkAutomaticSync: () => events.push('bookmarks'),
      cancelPersonalizationAutomaticSync: () => events.push('preferences')
    },
    reconcileHistoryAccountLifecycle: async () => events.push('history'),
    syncConfigStore: store
  });
  const attempt = (confirmation, url = address + '/') =>
    owner.pairPersonalServer(url, '123', 'Phone', confirmation);
  return { attempt, get settings() { return store.getSettings(); }, requests, events, owner };
}

test('a rebuilt server requires approval before exchange, then installs only the rediscovered identity', async () => {
  const s = recovery([found('new'), found('new'), exchanged('new')]);
  const pending = await s.attempt();
  assert.equal(pending.instanceId, 'new');
  assert.equal(pending.previousInstanceId, 'original');
  assert.equal(JSON.stringify(pending).includes('old-token'), false);
  assert.deepEqual(s.events, ['enter', 'leave']);
  assert.equal(s.requests.length, 1);
  assert.equal(s.settings.selfHosted.deviceToken, 'old-token');
  const result = await s.attempt(pending);
  assert.equal(result.config.deviceToken, 'new-token');
  assert.equal(s.settings.remoteKind, 'none');
  assert.equal(result.cleanupPending, false);
  assert.deepEqual(s.requests.map(r => r.method), ['GET', 'GET', 'POST']);
  assert.equal(JSON.parse(s.requests[2].extraData).code, '123');
  assert.equal(JSON.stringify(s.requests).includes('old-token'), false);
  assert.deepEqual(s.events, ['enter', 'leave', 'enter', 'save', 'bookmarks', 'preferences', 'history', 'leave']);
});

test('confirmation cannot follow a changed URL, a rotated credential or a third instance', async () => {
  for (const change of ['url', 'credential', 'instance']) {
    const s = recovery([found('new'), found('third'), exchanged('third')]);
    const pending = await s.attempt();
    if (change === 'credential') s.settings.selfHosted.credentialId = 'rotated';
    await assert.rejects(s.attempt(pending, change === 'url' ? 'https://other.example' : address));
    assert.equal(s.requests.some(r => r.method === 'POST'), false);
    assert.equal(s.settings.selfHosted.deviceToken, 'old-token');
    assert.equal(s.events.includes('save'), false);
  }
  const s = recovery([found('other')]);
  await assert.rejects(s.attempt(undefined, 'https://other.example'), /Disconnect/);
  assert.equal(s.requests.length, 1);
});

test('an incorrect code or inconsistent exchange cannot discard the existing pairing', async () => {
  for (const failure of [response(401, '{}'), exchanged('unexpected')]) {
    const s = recovery([found('new'), found('new'), failure]);
    const pending = await s.attempt();
    await assert.rejects(s.attempt(pending));
    assert.equal(s.settings.selfHosted.deviceToken, 'old-token');
    assert.deepEqual(s.events, ['enter', 'leave', 'enter', 'leave']);
  }
});

test('rotating a credential on the original instance does not disconnect sync', async () => {
  const s = recovery([found('original'), exchanged('original')]);
  const result = await s.attempt();
  assert.equal(result.config.deviceToken, 'new-token');
  assert.deepEqual(s.events, ['enter', 'save', 'leave']);
});

test('a saved but inactive pairing also requires confirmation and leaves the active provider alone', async () => {
  const s = recovery([found('new'), found('new'), exchanged('new')], 'webdav');
  const pending = await s.attempt();
  assert.equal(pending.previousInstanceId, 'original');
  await s.attempt(pending);
  assert.equal(s.settings.remoteKind, 'webdav');
  assert.deepEqual(s.events, ['enter', 'leave', 'enter', 'save', 'leave']);
});

test('history cleanup failure does not lose the newly saved pairing', async () => {
  const s = recovery([found('new'), found('new'), exchanged('new')]);
  s.owner.reconcileHistoryAccountLifecycle = async () => { throw new Error('interrupted'); };
  const result = await s.attempt(await s.attempt());
  assert.equal(result.cleanupPending, true);
  assert.equal(s.settings.selfHosted.deviceToken, 'new-token');
});
