// Run the real CSP response factory and HTTP wrapper against an offline NetworkKit.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { test } = require('node:test');
const vm = require('node:vm');
const ts = require('./lib/deveco-typescript.cjs');
const root = path.resolve(__dirname, '../AiraBrowser/entry/src/main/ets');
const compiled = new Map();

class WebResourceResponse {
  setResponseHeader(headers) { this.headers = headers; }
  setResponseData(data) { this.data = data; }
  setResponseCode(code) { this.code = code; }
  setReasonMessage(reason) { this.reason = reason; }
  setResponseEncoding(encoding) { this.encoding = encoding; }
  setResponseMimeType(mime) { this.mime = mime; }
  setResponseIsReady(ready) { this.ready = ready; }
  header(name) {
    return this.headers.find(item => item.headerKey.toLowerCase() === name)?.headerValue;
  }
}

function load(file, kits) {
  if (!compiled.has(file)) {
    const code = ts.transpileModule(fs.readFileSync(file, 'utf8'), {
      compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 }
    }).outputText;
    compiled.set(file, new vm.Script(code, { filename: file }));
  }
  const exports = {};
  compiled.get(file).runInNewContext({ exports, WebResourceResponse, require(name) {
    if (name in kits) return kits[name];
    if (name.startsWith('.')) return load(path.resolve(path.dirname(file), name + '.ets'), kits);
    throw new Error('Unexpected dependency: ' + name);
  } });
  return exports;
}

const input = {
  tabId: 'tab', profileId: 'profile-main', privacyMode: 'regular', dataScope: 'profile_persistent',
  url: 'https://first.invalid/start', requestHeaders: [], directives: ["object-src 'none'"]
};
const destination = 'https://second.invalid/landing';
const followed = {
  responseCode: 200, result: 'second page', header: {}, cookies: 'second=fixture; Secure',
  connectionExtraInfo: { redirectCount: 1 }
};

test('only GET documents and subdocuments request CSP rules from the filtering engine', async () => {
  const { AdBlockNativeAuthorityEngineService } = load(path.join(root,
    'services/adblock/AdBlockNativeAuthorityEngineService.ets'), {
    'libaira_adblock.so': { default: {
      buildEngine: async () => ({ handle: 1 }),
      checkRequest: (_handle, _url, _pageUrl, _type, _method, includeCsp) =>
        ({ cspDirectives: includeCsp ? "object-src 'none'" : '' })
    } }
  });
  const engine = new AdBlockNativeAuthorityEngineService();
  const { handle } = await engine.buildEngine('fixture');
  for (const [method, resourceType, expected] of [
    ['GET', 'document', true], ['GET', 'subdocument', true], ['GET', 'xmlhttprequest', false],
    ['POST', 'document', false], ['POST', 'subdocument', false], ['HEAD', 'document', false]
  ]) {
    const result = engine.evaluate(handle, {
      url: input.url, pageUrl: input.url, enabled: true, includeResponseEvaluation: true,
      isMainFrame: resourceType === 'document', method, resourceType
    });
    assert.equal(Boolean(result.cspDirectives), expected, method + ' ' + resourceType);
  }
});

async function replay(reply, context = input) {
  const writes = [], calls = [];
  let destroyed = 0, flushed = 0;
  const http = {
    RequestMethod: { GET: 'GET' }, HttpDataType: { ARRAY_BUFFER: 'bytes' },
    createHttp: () => ({
      async request(url, options) {
        calls.push({ url, options });
        return reply(options);
      },
      destroy() { destroyed++; }
    })
  };
  const WebCookieManager = {
    fetchCookieSync: (_url, incognito) => incognito ? 'private=fixture' : 'regular=fixture',
    configCookieSync: (url, value, incognito) => writes.push({ url, value, incognito }),
    saveCookieSync() { flushed++; }
  };
  const { AdBlockResponseFactoryService } = load(path.join(root, 'services/adblock/AdBlockResponseFactoryService.ets'), {
    '@kit.NetworkKit': { http }, '@kit.ArkWeb': { webview: { WebCookieManager } },
    '@kit.ArkTS': { util: { Base64Helper: class {} } }
  });
  const factory = new AdBlockResponseFactoryService();
  const response = factory.buildCspResponse(context);
  assert.equal(response.ready, false);
  await new Promise(resolve => setImmediate(resolve));
  assert.equal(response.ready, true);
  assert.equal(destroyed, 1);
  assert.equal(calls.length, 1);
  assert.equal(calls[0].url, context.url);
  assert.equal(calls[0].options.method, 'GET');
  return { factory, response, writes, flushed, options: calls[0].options };
}

test('ArkWeb receives the first redirect and only the issuing host receives its cookie', async () => {
  for (const code of [301, 302, 303, 307, 308]) {
    const location = code === 307 ? '../continue?step=2' : destination;
    const { response, writes, options, factory } = await replay(options =>
      options.maxRedirects === 0 ? {
        responseCode: code, result: '', header: { Location: location, 'set-cookie': 'first=fixture; Secure' },
        cookies: 'first=fixture; Secure', connectionExtraInfo: { redirectCount: 0 }
      } : followed);
    assert.equal(response.code, code);
    if (code === 303) assert.equal(response.reason, 'See Other');
    assert.equal(response.header('location'), location);
    assert.equal(response.header('set-cookie'), undefined);
    assert.equal(response.data, '');
    assert.deepEqual(writes, [{ url: input.url, value: 'first=fixture; Secure', incognito: false }]);
    assert.equal(options.usingCache, false);
    assert.equal(factory.consumeCspNativeFallback(input), false);
  }
});

const privateInput = { ...input, privacyMode: 'private', dataScope: 'session_ephemeral' };

function assertNativeFallback({ response, writes, flushed, factory }) {
  assert.equal(response.code, 302);
  assert.equal(response.header('location'), input.url);
  assert.equal(response.header('cache-control'), 'no-store');
  assert.equal(response.data, '');
  assert.deepEqual(writes, []);
  assert.equal(flushed, 0);
  assert.equal(factory.consumeCspNativeFallback(privateInput), false);
  assert.equal(factory.consumeCspNativeFallback({ ...input, tabId: 'other' }), false);
  assert.equal(factory.consumeCspNativeFallback(input), true);
  assert.equal(factory.consumeCspNativeFallback(input), false);
}

test('a response that unexpectedly followed a redirect cannot supply the original document or cookies', async () => {
  assertNativeFallback(await replay(() => followed));
  // Connection details are optional. On older runtimes only redirect timing is available.
  assertNativeFallback(await replay(() => ({
    ...followed, connectionExtraInfo: undefined, performanceTiming: { redirectTiming: 12 }
  })));
});

test('NetworkKit redirect limit error 2300047 grants only one native retry in the original tab', async () => {
  assertNativeFallback(await replay(() => { throw Object.assign(new Error('redirect limit'), { code: 2300047 }); }));
});

test('ordinary CSP responses preserve the page, directives and cookie partition', async () => {
  for (const context of [input, privateInput]) {
    const incognito = context === privateInput;
    const { response, writes, options, flushed, factory } = await replay(() => ({
      responseCode: 200, result: 'first page', cookies: 'first=fixture; Secure',
      header: { 'content-type': 'text/html; charset=utf-8' }, performanceTiming: { redirectTiming: 0 }
    }), context);
    assert.equal(options.header.Cookie, incognito ? 'private=fixture' : 'regular=fixture');
    assert.equal(response.code, 200);
    assert.equal(response.data, 'first page');
    assert.equal(response.header('content-security-policy'), "object-src 'none'");
    assert.deepEqual(writes, [{ url: input.url, value: 'first=fixture; Secure', incognito }]);
    assert.equal(flushed, incognito ? 0 : 1);
    assert.equal(factory.consumeCspNativeFallback(context), false);
  }
});
