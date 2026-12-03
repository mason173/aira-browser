// Exercise the ArkWeb navigation callbacks without an installed app or a device.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const { test } = require('node:test');
const ts = require('./lib/deveco-typescript.cjs');
const root = path.resolve(__dirname, '../AiraBrowser/entry/src/main/ets');

function load(relative, imports = {}) {
  const filename = path.join(root, relative + '.ets');
  const exports = {};
  const code = ts.transpileModule(fs.readFileSync(filename, 'utf8'), {
    compilerOptions: { target: ts.ScriptTarget.ES2020, module: ts.ModuleKind.CommonJS }
  }).outputText;
  vm.runInNewContext(code, {
    exports, setTimeout, clearTimeout, $r: name => name, require: name => imports[name] || {}
  }, { filename });
  return exports;
}

const identity = load('services/web/SiteIdentityService', {
  '@ohos.url': { default: { URL: { parseURL: value => new URL(value) } } }
});
const { ExternalNavigationPolicyService } = load('services/web/ExternalNavigationPolicyService', {
  './SiteIdentityService': identity,
  './ExternalNavigationLaunchService': { ExternalNavigationLaunchService: class {
    resolveExternalAppScheme(url) { return new URL(url).protocol.replace(':', ''); }
  } },
  '../../core/resources/AppResourceText': { resolveAppResourceText: value => value }
});
const { BrowserUnifiedLinkLogic } = load('services/web/BrowserUnifiedLinkLogic');
const { BrowserUnifiedLinkNavigationCoordinator } = load('core/browser/BrowserUnifiedLinkNavigationCoordinator');
const { BrowserWebComponentController } = load('core/web/BrowserWebComponentController');
const { BrowserWebNavigationInterceptionCoordinator } = load('core/browser/BrowserWebNavigationInterceptionCoordinator', {
  '../../services/viewer/DocumentViewerHtmlFileTransport': { documentViewerHtmlFileTransport: { isTransportUrl: () => false } },
  '../../services/web/BrowserHttpsFirstNavigationService': { sharedBrowserHttpsFirstNavigationService: {
    beginMainFrameNavigation: () => false, resolveNavigationDecision: () => undefined
  } }
});

const article = 'https://www.zhihu.com/question/123?from=web#answer';
const publisher = 'https://publisher.example';
function fixture(policy = 'block', rules = [], contextOverrides = {}, adBlock = {}) {
  const context = { siteOrigin: publisher, profileId: 'profile-main', ...contextOverrides };
  const contexts = { resolveContext: id => id === 'opener' ? { tab: {}, siteOrigin: publisher } : context };
  const loads = [];
  const decisions = [];
  const settings = { appOpenPolicy: policy, siteRules: rules };
  const external = new ExternalNavigationPolicyService();
  const unified = new BrowserUnifiedLinkNavigationCoordinator({
    externalNavigationPolicyService: external, logic: new BrowserUnifiedLinkLogic(external),
    preferencesRepository: { getPreferences: () => ({ externalNavigation: settings }) },
    tabScopedEventContextCoordinator: contexts, recentActionManager: { isRecentAction: () => false },
    webRuntimeBridge: { canLoadInWebView: url => /^https?:/.test(url) },
    externalNavigationRuntimeStateCoordinator: {
      refreshSuppressionRecords: () => [], resolveDuplicateUrl: () => '', resolveDuplicateAt: () => 0
    }
  });
  const interception = new BrowserWebNavigationInterceptionCoordinator({
    tabScopedEventContextCoordinator: contexts, unifiedLinkNavigationCoordinator: unified,
    webLoadRuntimeCoordinator: { loadUrlForTab: (id, url) => loads.push([id, url]) },
    telegramWebCompatibilityService: { shouldRewriteMainFrameNavigation: () => false, resolveVisibleUrl: url => url },
    adBlockCoordinator: {
      cleanNavigationUrl: () => ({ changed: false }), shouldBlockMainFrameNavigation: () => false, ...adBlock
    }
  });
  const component = new BrowserWebComponentController('tab');
  const adHost = { isAdBlockCapabilitySupported: () => false, isControllerAttached: () => true,
    shouldStrengthenAdBlockingForSmoothScroll: () => false };
  const host = {
    handleSpecialNavigationAction: () => ({ action: 'allow_web' }),
    canLoadUrlInWebView: url => /^https?:/.test(url),
    resolveMainFrameWebUrlDecision: (tabId, targetUrl, request, source) =>
      interception.resolveMainFrameWebUrlDecision({ tabId, targetUrl, request, source }, adHost),
    executeSameWebNavigationRewrite: (...args) => interception.executeSameWebNavigationRewrite(...args),
    prepareMainFrameWebNavigation: () => true, observeMainFrameWebRequest() {}, recordRuntimeEvent() {},
    shouldBlockSubframeNavigation: () => false, handleWebAppScopeOutNavigation: () => false,
    evaluateUnifiedLinkNavigation: request => unified.evaluate(request, {
      readNavigationFacts: () => ({ tabVisible: true, windowVisible: true })
    }),
    applyUnifiedLinkNavigationResult: result => decisions.push(result.action)
  };
  function navigate(url, options = {}) {
    const request = {
      getRequestUrl: () => url, getRequestMethod: () => options.method || 'GET',
      isMainFrame: () => options.mainFrame !== false, isRedirect: () => !!options.redirect,
      isRequestGesture: () => options.gesture !== false
    };
    return options.override ? component.onOverrideUrlLoading(request, host) : component.onLoadIntercept({ data: request }, host);
  }
  return { navigate, loads, decisions };
}

test('block consumes the clicked HTTPS navigation and loads the intact article once in the same tab', async () => {
  const { navigate, loads, decisions } = fixture();
  assert.equal(navigate(article), true);
  assert.deepEqual(loads, []);
  await new Promise(resolve => setTimeout(resolve, 10));
  assert.deepEqual(loads, [['tab', article]]);
  assert.equal(navigate(article, { gesture: false }), false, 'controller load must not recurse');
  assert.deepEqual(decisions, []);
});

test('script navigation, subdomain app links and redirects stay in the browser under block', () => {
  const { navigate } = fixture('block', [], { siteOrigin: 'https://www.zhihu.com' });
  const appLink = 'https://link.zhihu.com/open?id=123';
  assert.equal(navigate(appLink, { override: true, gesture: false }), true);
  assert.equal(navigate(appLink, { redirect: true, gesture: false }), true);
});

test('both HTTPS and custom schemes use the initiating site and profile policy', () => {
  const rule = { primaryOrigin: publisher, profileId: 'profile-main', policy: 'block' };
  const kept = fixture('allow', [rule]);
  assert.equal(kept.navigate(article), true);
  assert.equal(kept.navigate('zhihu://question/123'), true);
  assert.deepEqual(kept.decisions, ['consume_security_block']);
  assert.equal(fixture('allow', [rule], { profileId: 'other' }).navigate(article), false);
  assert.equal(fixture('block', [{ ...rule, policy: 'allow' }]).navigate(article), false);
  const child = fixture('ask', [rule], { siteOrigin: 'https://www.zhihu.com', openerTabId: 'opener',
    tab: { openedByNewWindow: true, lastLoadedAt: 0 } });
  assert.equal(child.navigate(article), true);
  const loadedChild = fixture('ask', [rule], { siteOrigin: 'https://www.zhihu.com', openerTabId: 'opener',
    tab: { openedByNewWindow: true, lastLoadedAt: 1 } });
  assert.equal(loadedChild.navigate('https://link.zhihu.com/open'), false);
});

test('preserves ordinary navigation and non-block policies', () => {
  const { navigate, loads } = fixture();
  assert.equal(navigate(publisher + '/article'), false);
  assert.equal(navigate(article, { method: 'POST' }), false);
  assert.equal(navigate(article, { mainFrame: false }), false);
  assert.equal(fixture('allow').navigate(article), false);
  assert.equal(fixture('ask').navigate(article), false);
  assert.deepEqual(loads, []);
});

test('a blocked document never reaches the deferred web load', async () => {
  const { navigate, loads } = fixture('block', [], {}, { shouldBlockMainFrameNavigation: () => true });
  assert.equal(navigate(article), true);
  await new Promise(resolve => setTimeout(resolve, 10));
  assert.deepEqual(loads, []);
});
