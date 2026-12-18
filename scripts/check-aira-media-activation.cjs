'use strict';

// Exercise the actual coordinators offline. No browser, login, real request, or device is involved.
const assert = require('node:assert/strict');
const { test } = require('node:test');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const ts = require('./lib/deveco-typescript.cjs');
const root = path.resolve(__dirname, '../AiraBrowser/entry/src/main/ets');
const read = file => fs.readFileSync(path.join(root, file + '.ets'), 'utf8');
const inert = new Proxy({}, { get: () => class {} });
const compiled = new Map();
function load(file, modules = {}) {
  if (!compiled.has(file)) {
    compiled.set(file, ts.transpileModule(read(file), {
      compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2021 }
    }).outputText);
  }
  const exports = {};
  vm.runInNewContext(compiled.get(file), { exports, $r: key => key, clearTimeout, setTimeout,
    require(id) {
      if (id === '@kit.PerformanceAnalysisKit') return { hilog: { info() {}, warn() {} } };
      if (id.endsWith('/WebDocumentInjectionPolicy')) return load('services/web/WebDocumentInjectionPolicy');
      if (id.endsWith('/MediaDocumentPolicyScript')) return load('features/mediaDiscovery/MediaDocumentPolicyScript');
      if (id.endsWith('/AppResourceText')) return { resolveAppResourceText: key => key };
      if (id.endsWith('/MediaProbePolicyService')) return load('services/media/MediaProbePolicyService');
      return modules[id.split('/').pop()] ?? inert;
    }
  }, { filename: file });
  return exports;
}
const media = 'core/browser/media/';
const flags = (takeover = true, discovery = true) =>
  ({ AIRA_MEDIA_DISCOVERY_ENABLED: discovery, AIRA_VIDEO_TAKEOVER_ENABLED: takeover });
const ordinary = 'https://media.example.test/watch?v=42';
const blocked = ['https://passport.weibo.com/', 'https://loginmyseller.taobao.com/',
  'https://example.test/oauth2/authorize', 'https://example.test/verify', 'https://pay.example.test/',
  'https://mall.test/order/checkout', 'about:blank'];
const report = tag => ({ ok: true, sensitiveDocument: false, signals: [{ tag, pageUrl: ordinary }] });
function pending() {
  let resolve;
  const promise = new Promise(done => { resolve = done; });
  return { promise, resolve };
}
function fixture(takeover = true, discovery = true) {
  const { BrowserMediaDiscoveryCoordinator } = load(media + 'BrowserMediaDiscoveryCoordinator', {
    BuildVariantFlags: flags(takeover, discovery),
    AiraHttpRequestGate: { sharedAiraHttpRequestGate: { isBackgroundWorkAllowed: () => false } }
  });
  const state = { url: ordinary, tab: 'tab', open: true, visible: true, full: true, privacy: 'regular', epoch: 1 };
  const calls = [], commits = [], messages = [], busy = [];
  const host = {
    resolveActiveTabId: () => state.tab, isActiveTab: tab => tab === state.tab,
    resolvePageUrlForTab: () => state.url, resolvePageTitleForTab: () => 'Media',
    resolvePrivacyModeForTab: () => state.privacy, showToast: text => messages.push(text),
    buildRuntimeContext: () => ({ mediaResourcesPanelOpen: state.open, fullAppServiceMode: state.full,
      webPageVisible: state.visible, privateMode: state.privacy === 'private' }),
    applyMediaDiscoverySurfaceState: s => busy.push(s.resourceScanInProgress)
  };
  const bridge = {
    runResourceDomScan: async input => { calls.push(input.signalKind); return report('light'); },
    runVideoDomScan: async () => { calls.push('video'); return report('video'); },
    runDeepProbe: async input => { calls.push(input.intent); return report('deep'); },
    observeVideoIntercept: () => { calls.push('request'); return report('request').signals[0]; },
    observeResourceIntercept: () => assert.fail('classified twice')
  };
  const profiles = { resolve: () => ({ isProfileApplied: () => false }), getCurrentResolution() {} };
  const { BrowserMediaEvidenceCoordinator } = load(media + 'BrowserMediaEvidenceCoordinator');
  const evidence = new BrowserMediaEvidenceCoordinator();
  const coordinator = new BrowserMediaDiscoveryCoordinator(bridge, { resolveController: () => ({}) }, evidence, profiles);
  coordinator.surfaceCoordinator = { build: input => ({ state: { resourceScanInProgress: input.resourceScanInProgress, resourceTabCounts: { all: 0 } } }) };
  coordinator.logMediaSurface = () => {};
  evidence.mediaEvidenceIngressByTab.set('tab', {
    currentScope: () => ({ tabId: 'tab', generationId: 1, routeEpochId: state.epoch }),
    compatibilityReader: () => ({ projectResourceSnapshot: () => ({ records: [] }) }),
    observe(event) {
      commits.push(...event.signals.map(item => item.tag));
      return { disposition: 'committed', changes: { validationWork: true } };
    }, close() {}
  });
  const scan = deep => coordinator.runManualResourceScanForActiveTab(host, deep);
  const intercept = () => coordinator.handleInterceptRequest({
    runtime: host.buildRuntimeContext(), tabId: 'tab', pageUrl: state.url, request: {}
  }, host);
  return { coordinator, host, state, calls, commits, messages, busy, bridge, scan, intercept };
}

test('opening the panel lists once and an immediate tap requests exactly one deep scan, with either player setting', async () => {
  for (const takeover of [false, true]) {
    const f = fixture(takeover);
    f.intercept();
    await f.scan();
    assert.deepEqual(f.calls, ['dom_probe']);
    f.intercept();
    const first = f.scan(true);
    await f.scan(true);
    await first;
    assert.deepEqual(f.calls, ['dom_probe', 'request', 'user_intent']);
    assert.deepEqual(f.busy, [true, false, true, false]);
    assert.deepEqual(f.commits, ['light', 'request', 'deep']);
    f.coordinator.cancelResourceScan();
    f.intercept();
    assert.equal(f.calls.length, 3);
  }
});

test('no discovery work is admitted while closed, hidden, in basic mode or on a sensitive page', async () => {
  for (const patch of [{ open: false }, { visible: false }, { full: false }, ...blocked.map(url => ({ url }))]) {
    const f = fixture();
    Object.assign(f.state, patch);
    f.intercept();
    await f.scan();
    await f.scan(true);
    f.coordinator.runUserScriptMediaScanForTab('tab', ordinary, f.host);
    assert.deepEqual(f.calls, [], JSON.stringify(patch));
  }
  const disabled = fixture(true, false);
  await disabled.scan(true);
  await disabled.coordinator.runPlaybackDownloadScanForTab('tab', disabled.host);
  assert.deepEqual(disabled.calls, []);
});

test('a rejected live document or failed scan cannot authorize subsequent request observation', async () => {
  for (const deep of [false, true]) {
    for (const invalid of [{ ok: true, sensitiveDocument: true }, { ok: false }]) {
      const f = fixture();
      f.bridge[deep ? 'runDeepProbe' : 'runResourceDomScan'] = async () => ({ ...report('forbidden'), ...invalid });
      await f.scan(deep);
      f.intercept();
      assert.deepEqual(f.commits, []);
      assert.deepEqual(f.busy, [true, false]);
      if (deep) assert.deepEqual(f.messages, ['app.string.media_deep_scan_unavailable']);
    }
  }
});

test('closing, switching tabs, reloading the same URL and changing SPA route drop stale deep results', async () => {
  for (const change of [f => f.coordinator.cancelResourceScan(), f => { f.state.tab = 'other'; },
    f => f.coordinator.clearTabForNavigation('tab'), f => { f.state.epoch++; }, f => { f.state.visible = false; }]) {
    const f = fixture(), gate = pending();
    f.bridge.runDeepProbe = () => gate.promise;
    const scan = f.scan(true);
    change(f);
    gate.resolve(report('stale'));
    await scan;
    assert.deepEqual(f.commits, []);
    assert.deepEqual(f.messages, []);
  }
});

test('a previous scan cannot end a later scan after reopening the same panel', async () => {
  const f = fixture(), first = pending(), second = pending();
  f.bridge.runDeepProbe = () => first.promise;
  const old = f.scan(true);
  f.coordinator.cancelResourceScan();
  f.bridge.runDeepProbe = () => second.promise;
  const current = f.scan(true);
  first.resolve(report('old'));
  await old;
  assert.equal(f.busy.at(-1), true);
  second.resolve(report('current'));
  await current;
  assert.equal(f.busy.at(-1), false);
  assert.deepEqual(f.commits, ['current']);
});

test('an explicit player download never acquires a panel or deep scan lease', async () => {
  const f = fixture();
  f.state.open = false;
  await f.coordinator.runPlaybackDownloadScanForTab('tab', f.host);
  f.intercept();
  f.state.url = blocked[0];
  await f.coordinator.runPlaybackDownloadScanForTab('tab', f.host);
  assert.deepEqual(f.calls, ['video']);
  assert.deepEqual(f.commits, ['video']);
  assert.deepEqual(f.busy, []);
});

test('user scripts cannot escalate to deep scans or read private, other-tab or mismatched documents', async () => {
  const f = fixture();
  const run = (tab = 'tab', url = ordinary) => f.coordinator.runUserScriptMediaScanForTab(tab, url, f.host);
  run('other'); run('tab', blocked[0]);
  f.state.privacy = 'private'; run();
  assert.deepEqual(f.calls, []);
  f.state.privacy = 'regular'; run();
  await new Promise(done => setImmediate(done));
  assert.deepEqual(f.calls, ['userscript_request']);
  assert.deepEqual(f.commits, ['light']);
});

test('page end, route changes and player actions cannot schedule deep scans', () => {
  for (const filename of ['core/browser/BrowserWebPageFeatureEffectsCoordinator',
    'core/browser/BrowserWebPageLifecycleApplicationCoordinator', media + 'BrowserArkWebMediaTakeoverCoordinator',
    media + 'BrowserMediaRuntimeObservationApplicationCoordinator']) {
    assert.doesNotMatch(read(filename), /runDeepProbe|runManualResourceScan|runPageEndProbes|scheduleSpaRouteProbe/);
  }
  const source = read(media + 'BrowserMediaDiscoveryCoordinator');
  assert.doesNotMatch(read(media + 'BrowserMediaRuntimeObservationApplicationCoordinator'),
    /BrowserMediaDiscoveryCoordinator|BrowserMediaProbeBridge|runResourceScan/);
  assert.doesNotMatch(read(media + 'BrowserMediaEvidenceCoordinator'), /ProbeBridge|runJavaScript|setTimeout|setInterval/);
  assert.equal(source.match(/\.runDeepProbe\(/g)?.length, 1);
  assert.doesNotMatch(source, /webVideoTakeoverEnabled|AIRA_VIDEO_TAKEOVER_ENABLED|probeScheduler|scheduleDeepProbe/);
});

test('the hosted document script cache honors changes to the player switch and the pending destination', () => {
  const { BrowserHostedWebDocumentStartScriptCoordinator: Start } =
    load('core/web/BrowserHostedWebDocumentStartScriptCoordinator', {
      BuildVariantFlags: flags(true, false),
      AdBlockDocumentStartScriptProviderRegistry: { sharedAdBlockDocumentStartScriptProviderRegistry: {
        buildCacheKey: () => 'stable', buildForTab: () => []
      } }
    });
  const item = script => ({ script, scriptRules: ['*'] });
  const tab = { id: 'tab', url: ordinary, pendingUrl: '', profileId: 'regular' };
  let enabled = false;
  const start = new Start({ buildDocumentStartScriptBundle: () => ({ key: 'stable', items: [] }) }, {},
    { buildDocumentStartScriptItem: () => item('video') }, () => false, () => enabled);
  start.profileBoundaryService = { isSessionEphemeral: () => false };
  start.resolveClipboardPermissionRule = () => 'ask';
  start.backForwardCacheCoordinator = { buildCompatibilityDocumentStartScriptItem: () => item('cache') };
  start.mixedContentImageUpgradeScriptService = start.localScrollSignalService =
    start.clipboardPermissionScriptService = { buildDocumentStartScriptItem: () => item('base') };
  function check(expected) {
    const result = start.buildForTab(tab);
    assert.equal(result.videoTakeoverEnabled, expected);
    assert.equal(result.documentStartScripts.some(r => r.script === 'video'), expected);
  }
  check(false);
  enabled = true;
  check(true);
  check(true);
  for (const url of blocked) { tab.pendingUrl = url; check(false); }
  tab.pendingUrl = '';
  check(true);
  enabled = false;
  check(false);
});

test('disabling takeover preserves tab activity and PiP while stopping player callbacks on existing documents', () => {
  const events = [];
  let enabled = true, page = ordinary, commands;
  const { BrowserMediaRuntimeObservationApplicationCoordinator: Runtime } =
    load(media + 'BrowserMediaRuntimeObservationApplicationCoordinator', {
      BuildVariantFlags: flags(true, false),
      MediaVideoFrameProbeScript: { MEDIA_VIDEO_FRAME_PROBE_SOURCE: 'aira_frame_probe_v1' },
      WebVideoPictureInPictureBackgroundPolicy: load('services/video/WebVideoPictureInPictureBackgroundPolicy'),
      WebVideoPictureInPictureBackgroundKeeper: { sharedWebVideoPictureInPictureBackgroundKeeper: {
        observe: (_tab, value) => events.push('pip:' + value)
      } }
    });
  const runtime = new Runtime({}, {
    observe: () => { events.push('native'); return {}; },
    bindRuntimeEvidencePublisher() {}
  }, { handlePageBehaviorSignal: () => events.push('activity') }, {
    bindNativeActionHost: callbacks => { commands = callbacks; }, clearTab: () => events.push('stop')
  }, {
    isVideoTakeoverEnabled: () => enabled, resolvePageUrl: () => page,
    resolvePrivateMode: () => false, resolvePageTitle: () => '', invalidateTakeoverPresentation() {},
    requestWebActionToolbarFullscreen: () => events.push('fullscreen')
  }, {});
  runtime.sessionResolutionRuntimeService = runtime.playbackDiagnostics = { clearTab() {} };
  runtime.evidenceCaptureByTabId.set('tab', {});
  const player = () => { runtime.handleNativeMediaPlayerObserved('tab', {}); commands.requestFullscreen('tab', '{}'); };
  runtime.handlePageBehaviorSignal('tab', '{"isUserEditing":true}');
  player();
  enabled = false;
  runtime.disableVideoTakeover();
  player();
  runtime.handlePageBehaviorSignal('tab', '{"videoEvent":{"eventName":"playing"}}');
  runtime.handlePageBehaviorSignal('tab', '{"source":"picture_in_picture_enter"}');
  enabled = true;
  page = blocked[0];
  player();
  assert.deepEqual(events, ['activity', 'native', 'fullscreen', 'stop', 'activity', 'pip:true']);
});

function runtimeFixture(takeover = true) {
  const f = fixture(takeover);
  const evidence = f.coordinator.evidence;
  const events = [];
  const probe = {
    MEDIA_VIDEO_FRAME_PROBE_SOURCE: 'aira_frame_probe_v1', MEDIA_VIDEO_FRAME_PROBE_CHANNEL_KIND: 'channel',
    MEDIA_VIDEO_FRAME_COMMAND_KIND_PREFIX: 'command:', MediaVideoFrameProbeScript: class {}
  };
  const { BrowserMediaFrameRuntimeCoordinator: Frame } = load(media + 'BrowserMediaFrameRuntimeCoordinator',
    { MediaVideoFrameProbeScript: probe });
  const { BrowserMediaRuntimeObservationApplicationCoordinator: Runtime } =
    load(media + 'BrowserMediaRuntimeObservationApplicationCoordinator', {
      BuildVariantFlags: flags(takeover), MediaVideoFrameProbeScript: probe,
      WebVideoPictureInPictureBackgroundPolicy: load('services/video/WebVideoPictureInPictureBackgroundPolicy'),
      WebVideoPictureInPictureBackgroundKeeper: { sharedWebVideoPictureInPictureBackgroundKeeper: {
        observe: () => events.push('pip'), clearTab: () => events.push('pip-cleared')
      } }
    });
  const frames = new Frame();
  let generation = 0;
  evidence.mediaEvidenceIngressByTab.clear();
  evidence.mediaEvidenceGraph.beginGeneration = () => {
    const generationId = ++generation;
    let routeEpochId = 0;
    const currentScope = () => ({ tabId: 'tab', generationId, routeEpochId });
    return { currentScope, close() {}, advanceRouteEpoch() { routeEpochId++; return currentScope(); },
      observe() { return { disposition: 'committed', changes: {} }; },
      compatibilityReader: () => ({ projectResourceSnapshot: () => ({ records: [] }) }) };
  };
  let publisher;
  const runtime = new Runtime(evidence, {
    bindRuntimeEvidencePublisher(value) { publisher = value; },
    observe: () => { events.push('native'); return {}; }, handleSessionResolutionChanged: () => false
  }, { handlePageBehaviorSignal: () => events.push('activity') }, frames, {
    isVideoTakeoverEnabled: () => takeover, resolvePageUrl: () => f.state.url,
    resolvePrivateMode: () => false, resolvePageTitle: () => '', invalidateTakeoverPresentation() {},
    requestWebActionToolbarFullscreen: () => events.push('fullscreen')
  }, { activateRoute: () => events.push('profile'), clearTab() {} });
  runtime.sessionResolutionRuntimeService = runtime.playbackDiagnostics = { clearTab() {} };
  runtime.refreshSessionResolution = () => {};
  const channel = () => JSON.parse(frames.readSystemControl('tab', 'channel')).channelId;
  const route = url => runtime.advanceRoute('tab', url, '', 'route', Date.now());
  return { ...f, events, evidence, runtime, frames, publisher, channel, route };
}

test('the media URL considers a pending sign-in and the accepted main-frame destination', () => {
  const { resolveMediaPageUrl } = load(media + 'BrowserMediaRuntimeObservationApplicationCoordinator');
  assert.equal(resolveMediaPageUrl(ordinary, ''), ordinary);
  assert.equal(resolveMediaPageUrl(ordinary, ordinary + '&next=1'), ordinary);
  assert.equal(resolveMediaPageUrl(ordinary, blocked[0]), '');
  assert.equal(resolveMediaPageUrl(blocked[0], ordinary), '');
  const lifecycle = read('core/browser/BrowserWebPageLifecycleApplicationCoordinator');
  assert.match(lifecycle, /mediaRuntimeObservationCoordinator\.beginDocument\(tabId, visibleEventUrl\)/);
  assert.match(lifecycle, /if \(details\.isMainFrame\) \{\s*this\.dependencies\.mediaRuntimeObservationCoordinator\.reconcileDocumentUrl\(tabId, committedUrl\)/);
});

test('sensitive navigation retires frame commands and old callbacks even before the tab URL catches up', async () => {
  const f = runtimeFixture();
  f.runtime.beginDocument('tab', ordinary);
  const channel = f.channel();
  assert.ok(channel);
  assert.equal(f.frames.acceptReadyFrame('tab', 'child', 'key'), true);
  const command = () => f.frames.executeFrameCommand({
    tabId: 'tab', frameRuntimeId: 'child', action: 'test', script: 'test'
  });
  const waiting = [command(), command()].map(task => assert.rejects(task, /tab_cleared|document_changed/));
  const previous = f.publisher.capture('tab');
  assert.equal(previous.isCurrent(), true);
  f.runtime.beginDocument('tab', blocked[0]);
  await Promise.all(waiting);
  assert.equal(f.channel(), undefined, 'a late channel request cannot issue a new channel');
  assert.equal(f.frames.hasReadyFrame('tab', 'child'), false);
  assert.equal(previous.isCurrent(), false);
  assert.equal(previous.commit({}), false);
  assert.equal(f.publisher.capture('tab'), undefined);
  f.runtime.handleNativeMediaPlayerObserved('tab', {});
  f.frames.enterFullscreen('tab', '{}');
  f.runtime.handlePageBehaviorSignal('tab', '{"isUserEditing":true}');
  f.runtime.handlePageBehaviorSignal('tab', '{"source":"picture_in_picture_enter"}');
  assert.deepEqual(f.events, ['profile', 'activity', 'pip']);
  f.runtime.beginDocument('tab', ordinary);
  assert.ok(f.channel() && channel !== f.channel());
  assert.equal(f.frames.acceptsProbeChannel('tab', channel), false);
  assert.equal(previous.commit({}), false);
});

test('an accepted redirect can change admission without replacing an eligible channel twice', () => {
  const f = runtimeFixture();
  f.runtime.beginDocument('tab', ordinary);
  const initial = f.channel();
  f.runtime.reconcileDocumentUrl('tab', ordinary);
  assert.equal(f.channel(), initial);
  const old = f.runtime.evidenceCaptureByTabId.get('tab');
  f.runtime.reconcileDocumentUrl('tab', blocked[0]);
  assert.equal(f.channel(), undefined);
  assert.equal(f.evidence.isCurrent(old), false);
  f.runtime.reconcileDocumentUrl('tab', ordinary);
  const next = f.channel();
  f.runtime.reconcileDocumentUrl('tab', ordinary);
  assert.ok(next && next !== initial && f.channel() === next);
  assert.deepEqual(f.events, ['profile', 'profile']);
  f.runtime.clearTab('tab');
  assert.equal(f.channel(), undefined);
  f.runtime.handleNativeMediaPlayerObserved('tab', {});
  assert.deepEqual(f.events, ['profile', 'profile', 'pip-cleared']);
});

test('normal SPA routes keep the channel, sensitive routes close both scopes and ordinary routes can resume', async () => {
  for (const enabled of [false, true]) {
    const f = runtimeFixture(enabled);
    f.runtime.beginDocument('tab', ordinary);
    const channel = f.channel();
    const old = f.evidence.captureSemanticEvidence('tab');
    f.route(ordinary + '&next=1');
    assert.equal(f.channel(), channel);
    assert.equal(f.evidence.isCurrent(old), false);
    assert.deepEqual(f.events, ['profile', 'profile']);
    const pendingScan = pending();
    f.bridge.runDeepProbe = () => pendingScan.promise;
    const inFlight = f.scan(true);
    f.route(blocked[0]);
    pendingScan.resolve(report('stale'));
    await inFlight;
    await f.scan();
    f.intercept();
    f.coordinator.refreshActiveMediaDiscoverySurface(f.host);
    assert.deepEqual(f.calls, []);
    assert.equal(f.evidence.mediaEvidenceIngressByTab.size, 0);
    assert.equal(f.channel(), undefined);
    assert.deepEqual(f.events, ['profile', 'profile']);
    f.route(ordinary);
    assert.equal(Boolean(f.channel()), enabled);
    assert.deepEqual(f.events, ['profile', 'profile', 'profile']);
  }
});

test('a closed resource sheet does not prevent resolving a matching download from the player', () => {
  const f = fixture();
  f.state.open = false;
  const c = f.coordinator;
  c.evidence.projectSessionEvidence = () => ({ targets: [{ playbackTargetId: 'id', currentRoute: true,
    occurrences: [{ currentRoute: true, observedAt: 1, sourceLocators: [{ identity: 'current' }] }] }] });
  c.findCandidatesByLocatorIdentities = (_tab, ids) => [{ id: ids[0], family: 'video', kind: 'mp4' }];
  c.isSupportedActivePlaybackDownloadCandidate = () => true;
  c.surfaceCoordinator.projectPlaybackDownload = (_snapshot, id) => ({ id });
  c.buildResourceDownloadPromptRequest = candidate => candidate;
  const result = c.resolveActivePlaybackDownload({ tabId: 'tab', runtime: f.host.buildRuntimeContext() }, 'id');
  assert.equal(result.reason, 'ready');
  assert.equal(result.downloadRequest.id, 'current');
  assert.deepEqual(f.calls, []);
});

test('only a completed explicit deep scan queues a single validation batch', async () => {
  const f = fixture();
  const batches = [];
  f.coordinator.scheduleValidationForTab = tab => batches.push(tab);
  await f.scan();
  f.intercept();
  await f.coordinator.runPlaybackDownloadScanForTab('tab', f.host);
  assert.deepEqual(batches, []);
  await f.scan(true);
  f.intercept();
  assert.deepEqual(batches, ['tab']);
  f.bridge.runDeepProbe = async () => { throw new Error('lost controller'); };
  await f.scan(true);
  assert.equal(f.busy.at(-1), false);
  assert.deepEqual(batches, ['tab']);
});
