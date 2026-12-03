#!/usr/bin/env node
'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const { test } = require('node:test');
const ts = require('./lib/deveco-typescript.cjs');

function load(relative, modules) {
  const file = path.join(__dirname, '../AiraBrowser/entry/src/main/ets', relative + '.ets');
  const { outputText } = ts.transpileModule(fs.readFileSync(file, 'utf8'), {
    compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 }
  });
  const exports = {};
  vm.runInNewContext(outputText, {
    exports, setTimeout, $r: name => name,
    require(name) {
      assert.ok(name in modules, 'Unexpected dependency ' + name);
      return modules[name];
    }
  }, { filename: file });
  return exports;
}

function settings(scheme, username = '', password = '') {
  return { appProxyEnabled: true, appProxy: { scheme, host: 'proxy.invalid', port: 1080,
    username, password, bypassHosts: 'one.invalid, two.invalid', updatedAt: 1 } };
}

test('NetworkKit uses the selected transport, credentials, proxy DNS and exclusions', () => {
  const { NativeHttpProxyResolutionService } = load('services/network/NativeHttpProxyResolutionService', {
    '@kit.NetworkKit': { connection: { Socks5DnsStrategy: { PROXY_MODE: 1 } } }
  });
  const service = new NativeHttpProxyResolutionService();
  function request(config) {
    const options = {};
    service.applyToRequest(options, service.resolveFromExperimentSettings(config));
    return JSON.parse(JSON.stringify(options));
  }
  const route = { host: 'proxy.invalid', port: 1080, exclusionList: ['one.invalid', 'two.invalid'] };
  assert.deepEqual(request(settings('socks5')), { usingSocks5Proxy: { ...route, dnsStrategy: 1 } });
  assert.deepEqual(request(settings('socks5', 'u', 'p')), {
    usingSocks5Proxy: { ...route, dnsStrategy: 1, username: 'u', password: 'p' }
  });
  assert.deepEqual(request(settings('http', 'u', 'p')), { usingProxy: { ...route, username: 'u', password: 'p' } });
  assert.deepEqual(request(settings('https')), { usingProxy: route });
  assert.deepEqual(request({ ...settings('socks5'), appProxyEnabled: false }), {});
});

test('ArkWeb rotates the authenticated endpoint on password edits and closes unused relays', async () => {
  const rules = [], closed = [], starts = [];
  let failApply = false;
  const { ArkWebAppProxyService } = load('services/web/ArkWebAppProxyService', {
    '@kit.ArkWeb': { webview: {
      ProxyConfig: class {
        insertProxyRule(rule) { this.rule = rule; }
        insertBypassRule() {}
        bypassHostnamesWithoutPeriod() {}
      },
      ProxyController: {
        applyProxyOverride(config, done) {
          if (failApply) throw Error('Could not install proxy rule');
          rules.push(config.rule); done();
        },
        removeProxyOverride(done) { rules.push(null); done(); }
      },
      ProxySchemeFilter: { MATCH_ALL_SCHEMES: 0 },
      WebDataBase: { existHttpAuthCredentials: () => false, deleteHttpAuthCredentials() {} }
    } },
    '@kit.PerformanceAnalysisKit': { hilog: { info() {}, warn() {} } },
    './AppProxyHostResolutionService': { sharedAppProxyHostResolutionService: { refresh() {} } },
    'libaira_download.so': { default: {
      startSocks5Relay(host, port, username, password) {
        const local = 12001 + starts.length;
        starts.push([host, port, username, password]);
        return { port: local, close() { closed.push(local); } };
      }
    } }
  });
  const service = new ArkWebAppProxyService();
  const apply = async (config) => (await service.applyFromExperimentSettings(config)).status;
  assert.equal(await apply(settings('socks5')), 'applied');
  assert.deepEqual(rules, ['socks://proxy.invalid:1080']);
  const secret = settings('socks5', 'u', 'p');
  await Promise.all([apply(secret), apply(secret), service.forceApplyFromExperimentSettings(secret)]);
  assert.equal(starts.length, 1);
  assert.equal(rules.at(-1), 'socks://127.0.0.1:12001');
  const rotated = settings('socks5', 'u', 'changed');
  failApply = true;
  assert.equal(await apply(rotated), 'failed');
  assert.deepEqual(closed, [12002]);
  failApply = false;
  assert.equal(await apply(rotated), 'applied');
  assert.equal(rules.at(-1), 'socks://127.0.0.1:12003');
  assert.deepEqual(closed, [12002, 12001]);
  assert.equal(await apply(settings('http')), 'applied');
  assert.equal(rules.at(-1), 'http://proxy.invalid:1080');
  assert.deepEqual(closed, [12002, 12001, 12003]);
  await apply(secret);
  assert.equal(await apply({ ...secret, appProxyEnabled: false }), 'removed');
  assert.equal(closed.at(-1), 12004);
  assert.equal(rules.at(-1), null);
});

test('SOCKS5 credentials stay out of HTTP auth prompts and use RFC 1929 byte limits', () => {
  const { HttpAuthCredentialPolicyService } = load('services/password/HttpAuthCredentialPolicyService', {
    '../web/AppProxyHostResolutionService': { sharedAppProxyHostResolutionService: {
      matchesConfiguredProxyHost: () => true
    } }
  });
  const policy = new HttpAuthCredentialPolicyService();
  const config = settings('socks5', 'user', 'pass');
  const decision = policy.resolveProxyCredentialDecision(config.appProxy.host, 'site', config);
  assert.equal(decision.shouldAutoConfirm, false);
  assert.equal(decision.password, '');
  assert.equal(policy.buildSettingsWithConfirmedProxyCredential(config.appProxy.host, config, 'u', 'p'), undefined);

  const { AppProxySettingsViewModel } = load('core/settings/AppProxySettingsViewModel', {
    '@kit.ArkTS': { util: { TextEncoder: { create: () => ({ encodeInto: text => Buffer.from(text) }) } } },
    '../../data/preferences/PreferencesRepository': {}, '../resources/AppResourceText': {}
  });
  const model = new AppProxySettingsViewModel();
  const draft = { ...config.appProxy, name: 'test', portText: '1080' };
  const valid = (username, password) => model.validate({ ...draft, username, password }).valid;
  assert.equal(valid('', ''), true);
  assert.equal(valid('u', ''), false);
  assert.equal(valid('', 'p'), false);
  assert.equal(valid('u', '字'.repeat(85)), true);
  assert.equal(valid('u', '字'.repeat(86)), false);
});
