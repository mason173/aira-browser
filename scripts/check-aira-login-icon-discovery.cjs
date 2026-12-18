// Run page-ready events and the actual icon scripts entirely offline.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { test } = require('node:test');
const vm = require('node:vm');
const ts = require('./lib/deveco-typescript.cjs');
const root = path.resolve(__dirname, '../AiraBrowser/entry/src/main/ets');

const modules = {
  SiteIconService: { SiteIconService: class {} },
  SiteIconDiscoveryService: { SiteIconDiscoveryService: class {} },
  SiteIconResolutionPolicyService: { SiteIconResolutionPolicyService: class {} }
};
function load(file, timer = setImmediate) {
  const filename = path.join(root, file + '.ets');
  const exports = {};
  const js = ts.transpileModule(fs.readFileSync(filename, 'utf8'), {
    compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2021 }
  }).outputText;
  vm.runInNewContext(js, { exports, setTimeout: timer, clearTimeout: clearImmediate,
    require: id => modules[path.basename(id)] ?? {}
  }, { filename });
  return exports;
}

modules.WebDocumentInjectionPolicy = load('services/web/WebDocumentInjectionPolicy');
modules.SiteIconCurrentPageDiscoveryService = load('services/siteicons/SiteIconCurrentPageDiscoveryService');
const login = 'https://passport.weibo.com/login';
const normal = 'https://weibo.com/?next=https://passport.weibo.com/';

function discovery() {
  const { SiteIconCurrentPageDiscoveryService } = modules.SiteIconCurrentPageDiscoveryService;
  return new SiteIconCurrentPageDiscoveryService({
    resolveDomain: url => url && new URL(url).hostname,
    async ingestPageCandidates() {}
  }, { buildDeclaredCandidate: (url, source) => ({ url, source }) },
  { rankCandidates: candidates => candidates });
}

test('page end and load finished skip automatic icon work only for the sign-in host', () => {
  const timers = [], collected = [];
  const { BrowserWebPageFeatureEffectsCoordinator } = load('core/browser/BrowserWebPageFeatureEffectsCoordinator',
    callback => timers.push(callback));
  const tab = { url: login, pendingUrl: '', navigationIndex: 0 };
  const host = { resolveShellFacts: () => ({ tabs: [tab] }), shouldDeferFaviconVisualUpdate: () => false };
  const effects = new BrowserWebPageFeatureEffectsCoordinator({
    tabManager: { getTab: () => tab },
    tabScopedEventContextCoordinator: { resolvePrivacyMode: () => 'regular' },
    runtimeLifecyclePort: { resolveController: () => ({}) },
    preferencesRepository: { getPreferences: () => ({ appServiceMode: 'basic' }) },
    manualElementHideRuntimeCoordinator: { applyForPage() {} },
    privateProfileLifecycleCoordinator: { savePreservedCookiesForTabIfNeeded() {} },
    backgroundTabPreviewRuntimeCoordinator: { schedulePageReadyCapture() {} },
    faviconCoordinator: { handleCurrentPageReady: input => collected.push(input.documentUrl) }
  });
  const ready = () => {
    effects.applyPageEndEffects('tab', tab.url, host);
    effects.applyLoadFinishedEffects('tab', tab.url, host);
  };
  ready();
  assert.equal(timers.length, 0);
  tab.url = normal;
  ready();
  assert.equal(timers.length, 1);
  tab.pendingUrl = login;
  timers.shift()();
  assert.deepEqual(collected, []);
  tab.pendingUrl = '';
  ready();
  timers.shift()();
  assert.deepEqual(collected, [normal]);
});

test('a known sign-in URL never reaches the Web controller', async () => {
  let calls = 0;
  const controller = { async runJavaScript() { calls++; return ''; } };
  assert.equal(await discovery().collect(controller, 'https://PASSPORT.weibo.cn.:443/'), undefined);
  assert.equal(calls, 0);
});

function page(url) {
  const calls = [];
  const window = { location: new URL(url) };
  window.parent = window;
  const context = {
    window, URL,
    document: {
      querySelectorAll() {
        calls.push('icons');
        return [{ href: 'https://example.test/icon.png', getAttribute: key => key === 'rel' ? 'icon' : '' }];
      },
      querySelector() { calls.push('manifest'); return { href: 'https://example.test/app.json' }; }
    },
    async fetch() {
      calls.push('fetch');
      return { ok: true, text: () => JSON.stringify({ icons: [{ src: '/app.png' }] }) };
    }
  };
  return { calls, window, run: code => vm.runInNewContext(code, context) };
}

test('redirect before script dispatch leaves the sign-in DOM, manifest and window untouched', async () => {
  const redirected = page(login);
  assert.equal(await discovery().collect({ runJavaScript: redirected.run }, normal), undefined);
  assert.deepEqual(redirected.calls, []);
  assert.equal('__airaFaviconManifestProbe' in redirected.window, false);
});

test('an ordinary page keeps both declared and manifest icons', async () => {
  const ordinary = page(normal);
  const result = await discovery().collect({ runJavaScript: ordinary.run }, normal);
  assert.deepEqual(ordinary.calls, ['icons', 'manifest', 'fetch']);
  assert.equal(result.candidateCount, 2);
});

test('a pending manifest poll never reads state on a new sign-in document', async () => {
  const first = page(normal), redirected = page(login);
  let reads = 0, runs = 0;
  Object.defineProperty(redirected.window, '__airaFaviconManifestProbe', { get() { reads++; } });
  const result = await discovery().collect({
    runJavaScript: code => (++runs === 1 ? first : redirected).run(code)
  }, normal);
  assert.equal(result.candidateCount, 1);
  assert.equal(runs, 2);
  assert.equal(reads, 0);
});

test('ArkWeb favicons remain available on sign-in documents', () => {
  const { BrowserFaviconCoordinator } = load('core/browser/BrowserFaviconCoordinator');
  const received = [];
  const coordinator = new BrowserFaviconCoordinator({
    async ingestArkWebFavicon(url) { received.push(url); }
  });
  const favicon = { getImageInfoSync: () => ({ size: { width: 32, height: 32 } }) };
  assert.equal(coordinator.handleFaviconReceived({
    documentUrl: login, tabId: 'tab', privateMode: false, favicon
  }, { updatePreviewFavicon: () => true, notifyPreviewChanged() {} }), true);
  assert.deepEqual(received, [login]);
});
