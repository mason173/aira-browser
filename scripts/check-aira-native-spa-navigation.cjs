// Replay ArkWeb's typed navigation facts without a history wrapper or a network.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const { test } = require('node:test');
const ts = require('./lib/deveco-typescript.cjs');
const root = path.resolve(__dirname, '../AiraBrowser/entry/src/main/ets');
const WebNavigationType = { MAIN_FRAME_NEW_ENTRY: 1, MAIN_FRAME_EXISTING_ENTRY: 2 };

function load(name, modules = {}) {
  const filename = path.join(root, 'core', name + '.ets');
  const exports = {};
  const code = ts.transpileModule(fs.readFileSync(filename, 'utf8'), {
    compilerOptions: { target: ts.ScriptTarget.ES2020, module: ts.ModuleKind.CommonJS }
  }).outputText;
  vm.runInNewContext(code, { exports, WebNavigationType, require: id => modules[id] ?? {} }, { filename });
  return exports;
}

const address = load('browser/AddressDisplayFormatter');
const { WebEventRouter } = load('web/WebEventRouter', {
  '../../app/debug/BrowserNewWindowTestPage': { isBrowserNewWindowTestUrl: () => false },
  '../../common/utils/HttpRequestUrl': load('../common/utils/HttpRequestUrl', {
    '@ohos.url': { default: { URL: { parseURL: value => new URL(value) } } }
  })
});

test('a serialized HTTPS error keeps its navigation id even without an earlier request callback', () => {
  const router = new WebEventRouter();
  const input = 'https://example.invalid:443/文章?q=中文#section';
  const serialized = new URL(input).href.split('#')[0];
  const id = router.beginNavigation('tab', input, true, true);
  assert.equal(router.resolveMainFrameEventDecision('tab', serialized + '2', 'error_receive').accepted, false);
  const error = router.resolveMainFrameEventDecision('tab', serialized, 'error_receive');
  assert.equal(error.accepted, true);
  assert.equal(error.navigationId, id);
  assert.notEqual(router.beginNavigation('tab', input, true, true), id);
});
const { WebSessionStateStore } = load('web/WebSessionStateStore');
const { BrowserHistoryApiBridgePolicy } = load('web/BrowserHistoryApiBridge');
const { BrowserWebEventCommitCoordinator } = load('browser/BrowserWebEventCommitCoordinator');
const { BrowserWebPageLifecycleApplicationCoordinator } = load('browser/BrowserWebPageLifecycleApplicationCoordinator', {
  './AddressDisplayFormatter': address
});
const { BrowserQuickSearchSwitchingCoordinator } = load('search/BrowserQuickSearchSwitchingCoordinator', {
  '../browser/AddressDisplayFormatter': address
});
const { TabManager } = load('tabs/TabManager', {
  '../browser/BrowserNativeTabSceneService': { browserNativeTabSceneService: { isNativeTabUrl: () => false } },
  '../../common/models/BrowserModels': load('../common/models/BrowserModels')
});
const initial = 'https://example.invalid/search?q=apple';
const next = 'https://example.invalid/search?q=pear';
const noop = () => {};

// Execute the two actual shell callbacks without evaluating ArkUI or starting an app.
function shellCallbacks(host) {
  const source = fs.readFileSync(path.join(root, 'app/pages/BrowserShellPage.ets'), 'utf8');
  function callback(name, nextName) {
    const begin = source.indexOf('      ' + name + ':', source.indexOf('private buildHostedWebNodeCallbacks('));
    const end = source.indexOf('      ' + nextName + ':', begin);
    assert.ok(begin >= 0 && end > begin);
    return source.slice(begin, end);
  }
  const callbacks = callback('onNavigationEntryCommitted', 'onTitleReceive') +
    callback('onHistoryApiUrlChange', 'onPageChromeThemeSignal');
  const code = ts.transpileModule('function create() { return {' + callbacks + '}; }', {
    compilerOptions: { target: ts.ScriptTarget.ES2020 }
  }).outputText;
  return vm.runInNewContext(code + 'create.call(host)', { host });
}

function fixture(active = true) {
  const tabManager = Object.create(TabManager.prototype);
  const shell = {
    activeTabId: active ? 'tab' : 'other', webPageVisible: true, pendingWebUrl: initial,
    currentUrl: active ? initial : 'https://other.invalid/',
    tabs: [{ id: 'tab', url: initial, pendingUrl: initial, title: 'Results', isHome: false, webStatePath: 'old',
      navigationHistory: [initial], navigationIndex: 0, privacyMode: 'regular', dataScope: 'profile_persistent' }]
  };
  const tab = () => shell.tabs[0];
  const entries = [initial];
  let index = 0;
  const controller = {
    getUrl: () => entries[index],
    getBackForwardEntries: () => ({
      currentIndex: index, size: entries.length, getItemAtIndex: i => ({ historyUrl: entries[i] })
    })
  };
  const routes = [], signals = [], translations = [], protections = [], nativeCommits = [], saved = [], memory = [];
  const syncs = [];
  const runtime = {
    resolveController: id => id === 'tab' ? controller : undefined,
    resolveActiveController: () => active ? controller : undefined,
    patchRuntimeNavigationState: (_id, url) => memory.push(url), rememberProvisionalNavigation: noop,
    publishAcceptedSpaRouteSignal: signal => signals.push(signal.url)
  };
  const quick = new BrowserQuickSearchSwitchingCoordinator(
    { listEngines: () => [{ id: 'bing', name: 'Bing' }, { id: 'google', name: 'Google' }] },
    { isEnabled: () => true }, runtime, {}, { refreshVisibleInset: noop },
    { resolveActiveTabId: () => shell.activeTabId, resolveTabIds: () => ['tab'], isWebPageVisible: () => true,
      isWebAppActive: () => false, publishPresentation: noop }, { resolveResultPageShape: () => undefined }
  );
  const router = new WebEventRouter();
  router.beginNavigation('tab', initial, false);
  router.resolveMainFrameEventDecision('tab', initial, 'navigation_entry_committed');
  router.releaseNavigation('tab');
  const chromeUpdates = [];
  const lifecycle = Object.create(BrowserWebPageLifecycleApplicationCoordinator.prototype);
  lifecycle.dependencies = {
    host: {
      resolveShellFacts: () => shell, applyActiveDocumentState: patch => Object.assign(shell, patch),
      applyTabs: tabs => { shell.tabs = tabs; }
    },
    tabManager, sessionStateStore: new WebSessionStateStore(), webEventRouter: router, runtimeLifecyclePort: runtime,
    commitCoordinator: new BrowserWebEventCommitCoordinator({}), historyApiBridgePolicy: new BrowserHistoryApiBridgePolicy(),
    addressDisplayCoordinator: { resolveCommittedDisplay: (_id, url) => url },
    visibleUrlService: { resolveVisibleUrl: url => url },
    tabSwitchCoordinator: { applyTabPatch: (_id, patch, options) => {
      Object.assign(tab(), patch);
      if (options.persistTabs) saved.push(tab().url);
    } },
    webLoadRuntimeCoordinator: { commitUserAgentNavigation: noop },
    webTabsController: { resolveHistoryTargetIntentUrl: () => '',
      onNavigationEntryCommitted: (_id, url, main) => { if (main) nativeCommits.push(url); } },
    downloadNavigationStateCoordinator: { shouldSkipTabStatePersistence: () => false,
      shouldBlockRuntimeNavigationCommit: () => false, sanitizeRuntimeNavigationState: noop },
    resolveWebScrollInteractionCoordinator: () => ({ suppressProgrammaticScroll: noop, getLastScrollY: () => 0 }),
    resolveBottomChromeScrollCoordinator: () => ({ reset: noop }),
    unifiedLinkApplicationCoordinator: { reconcileExternalNavigationPromptForPageContext: noop,
      buildExternalNavigationPromptPageContext: noop },
    pageChromeThemeSamplingCoordinator: {
      clearTab: () => chromeUpdates.push('clear'),
      refreshDocument: () => chromeUpdates.push('refresh')
    }, quickSearchSwitchingCoordinator: quick,
    navigationStateSyncCoordinator: { sync: () => syncs.push('now'), syncSoon: () => syncs.push('soon'),
      recordCurrentDocumentUrl: noop,
      resolveTitleForCommittedUrl: (_id, url) => url },
    mediaRuntimeObservationCoordinator: { reconcileDocumentUrl: noop, advanceRoute: (_id, url) => routes.push(url) },
    mediaDiscoveryHost: { isActiveTab: () => active, buildRuntimeContext: () => ({ mediaResourcesPanelOpen: false }) },
    webpageTranslationCoordinator: { handleSpaRouteChangedForRuntimeTab: (_id, _activeId, url) => translations.push(url) },
    runtimeMutationPort: { refresh: noop }, tabSessionPersistenceCoordinator: { persist: () => saved.push(tab().url) }
  };
  lifecycle.followupHost = lifecycle.buildFollowupEventHost();
  lifecycle.navigationHistoryMetadataHost = lifecycle.buildNavigationHistoryMetadataHost();
  lifecycle.nativeRouteHistoryHost = lifecycle.buildNavigationHistoryMetadataHost(false);
  lifecycle.errorDocumentLoadCoordinator = { shouldIgnoreCommittedUrl: () => false };
  lifecycle.featureEffectsCoordinator = { applyHistoryUrlRuntimeEffects: (_id, url) => protections.push(url) };
  function commit(url, overrides = {}) {
    return lifecycle.handleNavigationEntryCommitted('tab', {
      url, isMainFrame: true, isSameDocument: true, didReplaceEntry: false, navigationType: 1, ...overrides
    });
  }
  return { chromeUpdates, shell, lifecycle, quick, tab, commit, routes, signals, translations, protections, saved, memory, nativeCommits,
    syncs, controller,
    push(url) { entries.splice(++index, entries.length, url); return commit(url); },
    replace(url) { entries[index] = url; return commit(url, { navigationType: 2, didReplaceEntry: true }); },
    go(i) { index = i; return commit(entries[index], { navigationType: 2 }); },
    bridge(oldUrl, newUrl) {
      return lifecycle.handleHistoryApiUrlChange('tab', JSON.stringify({ kind: 'pushState', oldUrl, newUrl }));
    }
  };
}

test('one native same-document commit updates address, recovery and route effects once', () => {
  const f = fixture();
  assert.equal(f.push(next), true);
  assert.equal(f.commit(next), false);
  assert.equal(f.bridge(initial, next), false);
  assert.deepEqual(f.chromeUpdates, ['refresh'], 'never clear or duplicate a same-document update');
  assert.equal(f.shell.addressInput, next);
  assert.equal(f.tab().lastRestorableUrl, next);
  assert.equal(f.tab().webStatePath, '');
  assert.equal(f.tab().runtimeState, 'active');
  assert.equal(f.tab().lastRestorableTitle, 'Results');
  for (const records of [f.saved, f.memory, f.routes, f.protections, f.translations]) assert.deepEqual(records, [next]);
  assert.deepEqual(f.signals, [], 'BrowserShellPage already delivers native commits to the novel reader');
});

test('replace and Back/Forward reuse entries, including duplicate URLs and fragment changes', () => {
  const f = fixture();
  const replaced = next + '&page=2';
  f.push(next);
  f.replace(replaced);
  f.push(initial);
  f.push(initial + '#results');
  f.go(0);
  assert.equal(f.tab().navigationIndex, 0);
  f.go(1);
  f.go(2);
  assert.deepEqual([...f.tab().navigationHistory], [initial, replaced, initial, initial + '#results']);
  assert.equal(f.tab().navigationIndex, 2);
  assert.deepEqual(f.nativeCommits, [next, replaced, initial, initial + '#results', initial, replaced, initial]);
  assert.deepEqual(f.saved, f.nativeCommits);
  assert.deepEqual(f.syncs, f.nativeCommits.flatMap(() => ['now', 'soon']));
  f.push(next);
  assert.deepEqual([...f.tab().navigationHistory], [initial, replaced, initial, next]);
});

test('traversal to another occurrence of the current URL moves the cursor without replaying route effects', () => {
  const f = fixture();
  f.push(next);
  f.push(initial);
  assert.equal(f.go(0), false);
  assert.equal(f.tab().navigationIndex, 0);
  assert.deepEqual(f.routes, [next, initial]);
  f.push(next + '&new=1');
  assert.deepEqual([...f.tab().navigationHistory], [initial, next + '&new=1']);
});

test('an unavailable history snapshot cannot destroy the forward list during ambiguous traversal', () => {
  const f = fixture();
  f.push(next);
  f.push(initial);
  f.push(next + '&page=2');
  f.go(1);
  f.controller.getBackForwardEntries = () => { throw Error('controller detached'); };
  f.go(0);
  assert.deepEqual([...f.tab().navigationHistory], [initial, next, initial, next + '&page=2']);
  assert.equal(f.tab().lastRestorableUrl, initial);
});

test('an opaque initial replace preserves the owned search before its page finishes', () => {
  const f = fixture();
  f.quick.recordAddressSubmission({
    intent: 'search', query: 'apple', searchEngineId: 'bing', resolvedUrl: initial
  }, 'tab');
  f.quick.handlePageBegin('tab', initial, '');
  f.commit(initial, { isSameDocument: false });
  f.replace('https://example.invalid/results/42');
  f.quick.handleLoadFinished('tab');
  assert.equal(f.quick.getPresentation().query, 'apple');
});

test('search keeps initial replacements and follows proven page searches and history traversal', () => {
  const f = fixture();
  f.quick.recordAddressSubmission({
    intent: 'search', query: 'apple', searchEngineId: 'bing', resolvedUrl: initial
  }, 'tab');
  f.quick.handlePageBegin('tab', initial, '');
  f.commit(initial, { isSameDocument: false });
  f.replace(initial + '&page=1');
  assert.equal(f.quick.getPresentation().query, 'apple');
  f.quick.handleLoadFinished('tab');
  f.push(next);
  assert.equal(f.quick.getPresentation().query, 'pear');
  f.go(0);
  assert.equal(f.quick.getPresentation().query, 'apple');
  f.go(1);
  assert.equal(f.quick.getPresentation().query, 'pear');
  f.push('https://example.invalid/news?q=plum');
  assert.equal(f.quick.getPresentation().visible, false);
});

test('background route needs the owning controller and cannot replace the visible address', () => {
  const f = fixture(false);
  f.push(next);
  f.commit('https://example.invalid/stale');
  assert.equal(f.tab().url, next);
  assert.equal(f.shell.currentUrl, 'https://other.invalid/');
  assert.deepEqual(f.saved, [next]);
  assert.deepEqual(f.translations, [next]);
  f.lifecycle.dependencies.webEventRouter.beginNavigation('tab', 'https://example.invalid/pending', true);
  f.push('https://example.invalid/other-route');
  assert.equal(f.tab().url, next);
  assert.deepEqual(f.saved, [next]);
});

test('subframes, stale events, downloads and error pages never become SPA routes', () => {
  const f = fixture();
  f.commit(next, { isMainFrame: false });
  f.commit('https://example.invalid/stale');
  f.lifecycle.dependencies.downloadNavigationStateCoordinator.shouldSkipTabStatePersistence = () => true;
  f.push(next);
  f.lifecycle.dependencies.downloadNavigationStateCoordinator.shouldSkipTabStatePersistence = () => false;
  f.lifecycle.errorDocumentLoadCoordinator.shouldIgnoreCommittedUrl = () => true;
  f.push(next + '&error=1');
  assert.equal(f.tab().url, initial);
  assert.deepEqual(f.saved, []);
  assert.deepEqual(f.routes, []);
});

test('a compatibility callback arriving first retains its reader signal and is not replayed', () => {
  const f = fixture();
  assert.equal(f.bridge(initial, next), true);
  assert.equal(f.push(next), false);
  assert.deepEqual(f.signals, [next]);
  assert.deepEqual(f.saved, [next]);
  assert.deepEqual(f.routes, [next]);
  assert.deepEqual(f.nativeCommits, [next]);
});

test('the shell delivers reader and viewport work once regardless of callback ordering', () => {
  for (const nativeFirst of [true, false]) {
    const f = fixture();
    const insets = [], clearances = [], reader = [];
    const callbacks = shellCallbacks({
      activeTabId: 'tab', isWebPageVisible: () => true,
      browserWebSwipeNavigationCoordinator: { reset: noop },
      browserWebPageLifecycleApplicationCoordinator: f.lifecycle,
      browserWebBottomSafeAreaCoordinator: { requestCheck: id => insets.push(id) },
      browserWebToolbarClearanceCoordinator: { apply: id => clearances.push(id) },
      novelReaderApplication: { handleNavigationEntryCommitted: (_session, facts) => reader.push(facts.pageUrl) }
    });
    f.controller.getUrl = () => next;
    const native = () => callbacks.onNavigationEntryCommitted('tab', {
      url: next, isMainFrame: true, isSameDocument: true, didReplaceEntry: false, navigationType: 1
    });
    const legacy = () => callbacks.onHistoryApiUrlChange('tab', JSON.stringify({
      kind: 'pushState', oldUrl: initial, newUrl: next
    }));
    for (const fire of (nativeFirst ? [native, legacy] : [legacy, native])) fire();
    assert.deepEqual([...reader, ...f.signals], [next]);
    assert.deepEqual(insets, ['tab']);
    assert.deepEqual(clearances, ['tab']);
    assert.deepEqual(f.routes, [next]);
  }
});
