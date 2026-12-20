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

function pair(responses, activeInstanceId = '') {
  class Request {
    async request(url) {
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
  return exports.AIRA_PERSONAL_SERVER_INSTANCE_SERVICE.pair('http://sync.example/base', '123', 'phone', 'Aira HarmonyOS', activeInstanceId);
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
