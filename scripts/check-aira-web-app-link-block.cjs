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

test('app requests sit above the largest bottom obstruction without adding overlapping insets', () => {
  const { BrowserTopFloatingPromptLayoutViewModel, EXTERNAL_NAVIGATION_PROMPT_HEIGHT_VP: height } =
    load('core/browser/BrowserTopFloatingPromptLayoutViewModel');
  const layout = new BrowserTopFloatingPromptLayoutViewModel();
  const placement = { viewportHeightVp: 820, safeBottomVp: 24, keyboardVp: 0, reservedBottomVp: 0, toolbarOverlapVp: 0 };
  const bottom = changes => layout.resolveExternalNavigationTopVp({ ...placement, ...changes }, 36) + height;
  assert.equal(bottom({}), 820 - 24 - 12);
  assert.equal(bottom({ toolbarOverlapVp: 76, reservedBottomVp: 60 }), 820 - 76 - 12);
  assert.equal(bottom({ toolbarOverlapVp: 68, reservedBottomVp: 84 }), 820 - 84 - 12);
  assert.equal(bottom({ toolbarOverlapVp: 76, keyboardVp: 308 }), 820 - 308 - 12);
  assert.equal(bottom({ toolbarOverlapVp: 308 + 76, keyboardVp: 308 }), 820 - 308 - 76 - 12);
  assert.equal(bottom({ viewportHeightVp: 120, keyboardVp: 110 }), 36 + height);
  assert.equal(bottom({ keyboardVp: NaN, reservedBottomVp: -1 }), bottom({}));
  const desktop = layout.resolve({ containerWidthVp: 1024, horizontalMarginVp: 14 });
  assert.equal(desktop.surfaceWidthVp, 480);
  assert.equal(desktop.surfaceLeftVp, (1024 - 480) / 2);
  assert.equal(layout.resolve({ containerWidthVp: 360, horizontalMarginVp: 14 }).surfaceWidthVp, 332);
});

function promptFixture() {
  const resources = JSON.parse(fs.readFileSync(path.join(root, '../resources/base/element/string.json'), 'utf8'));
  const prompt = load('core/browser/ExternalNavigationPromptViewModel', {
    '../../services/search/ExternalAppSearchService': load('services/search/ExternalAppSearchService'),
    '../resources/AppResourceText': {
      resolveAppResourceText: key => resources.string.find(item => 'app.string.' + item.name === key).value
    }
  });
  const { BrowserInfoBarQueue } = load('core/browser/BrowserInfoBarQueue', {
    './ExternalNavigationPromptViewModel': prompt
  });
  const queue = new BrowserInfoBarQueue();
  const show = (url, appName = '测试应用') => queue.enqueueExternalNavigationPrompt({
    tabId: 'a', url, appName, sourcePageUrl: article, createdAt: 123, originLabel: publisher,
    dataScopeLabel: '', iconUri: 'file://cached-site-icon', trigger: 'user_gesture'
  }).promptState;
  return { show, queue, viewModel: new prompt.ExternalNavigationPromptViewModel() };
}

test('the app request uses known app identities without trusting lookalike store links or URL parameters', () => {
  const { show } = promptFixture();
  const store = show('store://appgallery.huawei.com/app/detail?id=example', 'store 应用');
  assert.equal(store.appName, '应用市场');
  assert.equal(store.appIconId, 'appgallery');
  assert.equal(show('BILIBILI://video/123', '哔哩哔哩 App').appIconId, 'bilibili');
  assert.equal(show('qklink://open', '夸克 App').appIconId, 'quark');
  assert.equal(show('quark://open').appIconId, 'quark');
  assert.equal(show('zhihu://question/123').appIconId, 'zhihu');
  for (const url of ['store://appgallery.huawei.com.fake.test/app', 'store://appgallery.huawei.com@fake.test/',
    'https://example.test/?url=store://appgallery.huawei.com', 'other://open']) {
    const fallback = show(url);
    assert.equal(fallback.appIconId, undefined);
    assert.equal(fallback.appName, '测试应用');
    assert.equal(fallback.iconUri, 'file://cached-site-icon');
  }
});

test('the app prompt follows the source page and only an explicit open consumes the link for launching', () => {
  const { show, queue, viewModel } = promptFixture();
  const url = 'store://appgallery.huawei.com/app/detail?id=example';
  const state = show(url);
  const context = { activeTabId: 'a', currentPageUrl: article, pageVisible: true };
  assert.equal(viewModel.resolveForPageContext(state, context), state);
  for (const changes of [{ activeTabId: 'b' }, { currentPageUrl: publisher }, { pageVisible: false }]) {
    assert.equal(viewModel.resolveForPageContext(state, { ...context, ...changes }).visible, false);
  }
  assert.equal(queue.consumeExternalNavigationDismiss().action, 'suppress_after_cancel');
  assert.equal(queue.consumeExternalNavigationConfirm().action, 'none');
  show(url);
  const plan = queue.consumeExternalNavigationConfirm();
  assert.equal(plan.action, 'open_external');
  assert.equal(plan.url, url);
  assert.equal(queue.consumeExternalNavigationConfirm().action, 'none');
});
