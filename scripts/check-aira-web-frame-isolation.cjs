// Run the generated document-start scripts in child documents without a device or network.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { test } = require('node:test');
const vm = require('node:vm');
const { JSDOM } = require('jsdom');
const ts = require('./lib/deveco-typescript.cjs');
const root = path.resolve(__dirname, '../AiraBrowser/entry/src/main/ets');
const WebDarkMode = { Off: 0, On: 1, Auto: 2 };

function load(filename) {
  const exports = {};
  const code = ts.transpileModule(fs.readFileSync(filename, 'utf8'), {
    compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 }
  }).outputText;
  vm.runInNewContext(code, { exports, WebDarkMode, $r: key => key, require(name) {
    if (name.endsWith('/AppResourceText')) return { resolveAppResourceText: key => key };
    if (name === '@kit.PerformanceAnalysisKit' || name === '@kit.ArkWeb') return {};
    return load(path.resolve(path.dirname(filename), name + '.ets'));
  } }, { filename });
  return exports;
}
const { MediaVideoFrameProbeScript } = load(path.join(root, 'features/mediaDiscovery/MediaVideoFrameProbeScript.ets'));
const script = new MediaVideoFrameProbeScript().buildDocumentStartScriptItem().script;

function behaviorScript(enabled) {
  const hosted = fs.readFileSync(path.join(root, 'core/web/HostedWebNode.ets'), 'utf8');
  const template = hosted.match(/function buildPageBehaviorSignalScript[^{]+\{\s*return (`[\s\S]+?\n`);/)[1];
  const bindings = {
    videoTakeoverEnabled: enabled,
    ...load(path.join(root, 'services/web/WebDocumentActivityScript.ets')),
    ...load(path.join(root, 'services/video/WebVideoPlaybackDiagnosticsService.ets')),
    ...load(path.join(root, 'services/web/WebDocumentInjectionPolicy.ets')),
    ...load(path.join(root, 'features/mediaDiscovery/MediaDocumentPolicyScript.ets'))
  };
  for (const [, name] of template.matchAll(/\$\{(HOSTED_WEB_\w+_LITERAL)\}/g)) bindings[name] = JSON.stringify(name);
  return vm.runInNewContext(template, bindings);
}

function playbackPage(t, enabled, host = 'video.example.test') {
  const { window } = new JSDOM('<input><main></main>', {
    url: 'https://' + host + '/', runScripts: 'outside-only'
  });
  t.after(() => window.close());
  const { document } = window;
  const media = window.HTMLMediaElement.prototype;
  const { play, pause } = media;
  class AudioContext {}
  window.AudioContext = AudioContext;
  const signals = [];
  window.__airaPageBehaviorNativeBridge = { onSignal: value => signals.push(JSON.parse(value)) };
  const track = new window.EventTarget();
  const stream = { getTracks: () => [track] };
  window.navigator.mediaDevices = { getDisplayMedia: () => stream };
  window.eval(behaviorScript(enabled));
  assert.equal(media.play, play);
  assert.equal(media.pause, pause);
  assert.equal(window.AudioContext, AudioContext);
  function sample() {
    window.__airaPageBehaviorSignalForceSample('fixture');
    return signals.at(-1);
  }
  function addPlaying(tag = 'video') {
    const element = document.createElement(tag);
    Object.defineProperties(element, {
      paused: { value: false, writable: true }, readyState: { value: 4 }
    });
    document.body.appendChild(element);
    element.dispatchEvent(new window.Event('play'));
    return element;
  }
  return { window, document, sample, signals, addPlaying, track, stream };
}

test('basic playback, PiP and editing survive disabling enhancements and sensitive documents', t => {
  for (const [enabled, host] of [[false], [true, 'passport.weibo.com'], [true, 'loginmyseller.taobao.com']]) {
    const { window, document, signals, sample, addPlaying, track, stream } = playbackPage(t, enabled, host);
    assert.equal(window.navigator.mediaDevices.getDisplayMedia(), stream);
    assert.equal(sample().isScreenCapture, false);
    track.dispatchEvent(new window.Event('ended'));
    assert.equal(sample().isScreenCapture, false);
    const video = addPlaying();
    assert.equal(sample().isMediaPlaying, true);
    assert.equal(sample().isVideoPlaying, true);
    video.dispatchEvent(new window.Event('enterpictureinpicture'));
    assert.equal(signals.at(-1).isPictureInPicture, true);
    video.dispatchEvent(new window.Event('leavepictureinpicture'));
    assert.equal(signals.at(-1).isPictureInPicture, false);
    video.paused = true;
    video.dispatchEvent(new window.Event('pause'));
    assert.equal(sample().isMediaPlaying, false);
    addPlaying('audio');
    const input = document.querySelector('input');
    input.value = 'fixture';
    input.dispatchEvent(new window.Event('input', { bubbles: true }));
    assert.equal(sample().isUserEditing, true);
    assert.equal(sample().isMediaPlaying, true);
    assert.equal(sample().isVideoPlaying, false);
    assert.ok(signals.every(s => !s.videoEvent));
  }
  assert.doesNotMatch(behaviorScript(false), /readVideoViewportRect|readAiraVideoPlaybackHealth/);
});

test('no mutation scans, media API patches or failed-image work, dynamic first play reaches takeover', async t => {
  const { window, document, addPlaying, signals } = playbackPage(t, true);
  assert.doesNotMatch(behaviorScript(true), /MutationObserver|createTreeWalker|HTMLMediaElement|AudioContext/);
  await new Promise(resolve => window.addEventListener('load', resolve, { once: true }));
  let timers = 0;
  window.setTimeout = () => ++timers;
  const main = document.querySelector('main');
  main.innerHTML = '<article><img><section><p>x</p></section></article>'.repeat(600);
  for (const img of document.images) img.dispatchEvent(new window.Event('error'));
  await Promise.resolve();
  assert.equal(timers, 0);
  const video = addPlaying();
  assert.deepEqual(signals.map(s => s.videoEvent?.eventName).filter(Boolean), ['play']);
  window.dispatchEvent(new window.PageTransitionEvent('pagehide', { persisted: true }));
  window.dispatchEvent(new window.PageTransitionEvent('pageshow', { persisted: true }));
  window.__airaPageBehaviorSignalForceSample('pageshow');
  assert.ok(signals.some(s => s.videoEvent?.eventName === 'playing'));
  video.paused = true;
  video.dispatchEvent(new window.Event('pause'));
  assert.equal(signals.at(-1).videoEvent.eventName, 'pause');
});

function frameSignal() {
  return JSON.stringify({ protocol: 'aira.media_frame_probe.v1', source: 'aira_frame_probe_v1',
    kind: 'ready', frameRuntimeId: 'inner', channelId: 'fixture', frameControlKey: 'key' });
}

test('the playback runtime and document-start scripts install one top-level frame relay', t => {
  const { window, document, signals } = playbackPage(t, true);
  const source = document.body.appendChild(document.createElement('iframe')).contentWindow;
  let reads = 0, replies = 0;
  source.postMessage = () => replies++;
  window.__airaUserScriptNativeBridge = { webVideoReadSystemControl() { reads++; return '{"channelId":"fixture"}'; } };
  window.eval(script);
  for (const kind of ['channel_request', 'signal_relay']) window.dispatchEvent(new window.MessageEvent('message', {
    data: { protocol: 'aira.media_frame_probe.v1', kind, frameRuntimeId: 'test', payloadJson: frameSignal() }, source
  }));
  assert.deepEqual({ reads, replies, signals: signals.length }, { reads: 1, replies: 1, signals: 1 });
});

test('embedded verification history never replaces the tab URL, while top-level navigation still works', t => {
  const items = hostedRuntime(true).buildHostedWebDocumentStartScripts({ videoTakeoverEnabled: true });
  const { window } = new JSDOM('<iframe src="https://frame.example.test/verify"></iframe>', {
    url: 'https://login.example.test/', runScripts: 'outside-only'
  });
  t.after(() => window.close());
  const changes = [];
  const bridge = { onUrlChange: value => changes.push(JSON.parse(value).newUrl) };
  const child = window.frames[0];
  const replaceState = child.history.replaceState;
  for (const context of [window, child]) {
    context.__airaHistoryApiNativeBridge = bridge;
    const { pushState, replaceState } = context.history;
    for (const item of items) context.eval(item.script);
    assert.equal(context.history.pushState, pushState);
    assert.equal(context.history.replaceState, replaceState);
  }
  child.history.replaceState({}, '', '/retry');
  window.history.pushState({}, '', '/complete');
  assert.equal(child.location.pathname, '/retry');
  assert.equal(window.location.pathname, '/complete');
  assert.deepEqual(changes, []);
  assert.equal(child.history.replaceState, replaceState);
});

function fixture(t) {
  const { window: host } = new JSDOM('<iframe></iframe>', {
    url: 'https://embed.example.test/', runScripts: 'outside-only', pretendToBeVisual: true
  });
  t.after(() => host.close());
  const frame = host.frames[0];
  const messages = [], signals = [], reads = [];
  const timers = new Map();
  let id = 0;
  frame.setTimeout = fn => { timers.set(++id, fn); return id; };
  frame.clearTimeout = key => timers.delete(key);
  host.postMessage = data => messages.push(data);
  function connect(channelId = 'first') {
    frame.__airaPageBehaviorNativeBridge = { onSignal: json => signals.push(JSON.parse(json)) };
    frame.__airaUserScriptNativeBridge = {
      webVideoReadSystemControl(kind) {
        reads.push(kind);
        return JSON.stringify({ protocol: 'aira.media_frame_probe.v1', channelId });
      },
      webVideoSetSystemControl() {}
    };
  }
  function addVideo() {
    const video = frame.document.createElement('video');
    Object.defineProperty(video, 'paused', { value: false, writable: true });
    return frame.document.body.appendChild(video);
  }
  return { frame, messages, signals, reads, timers, connect, addVideo,
    install: () => frame.eval(script),
    tick() {
      for (const [key, fn] of [...timers]) if (timers.delete(key)) fn();
    }
  };
}

test('a non-video iframe stays silent during load, scroll, visibility changes and restoration', t => {
  const p = fixture(t);
  const { frame } = p;
  p.install();
  frame.document.dispatchEvent(new frame.Event('DOMContentLoaded'));
  frame.dispatchEvent(new frame.Event('pageshow'));
  p.tick();
  p.connect();
  frame.document.dispatchEvent(new frame.Event('scroll'));
  frame.document.dispatchEvent(new frame.Event('visibilitychange'));
  frame.dispatchEvent(new frame.PageTransitionEvent('pagehide', { persisted: true }));
  frame.dispatchEvent(new frame.PageTransitionEvent('pageshow', { persisted: true }));
  p.tick();
  assert.deepEqual(p.messages, []);
  assert.deepEqual(p.reads, []);
  assert.deepEqual(p.signals, []);
  assert.equal(p.timers.size, 0);
});

test('first play after late insertion sends ready before the event and restarts after BFCache', t => {
  const p = fixture(t);
  const { frame } = p;
  p.connect();
  p.install();
  p.tick();
  assert.equal(p.messages.length, 0);
  const video = p.addVideo();
  video.dispatchEvent(new frame.Event('play'));
  assert.deepEqual(p.signals.map(s => s.videoEvent?.eventName || s.kind), ['bootstrap', 'ready', 'play']);
  assert.equal(p.messages[0].kind, 'register_frame_host');
  frame.dispatchEvent(new frame.PageTransitionEvent('pagehide', { persisted: true }));
  assert.equal(p.timers.size, 0);
  p.connect('restored');
  frame.dispatchEvent(new frame.PageTransitionEvent('pageshow', { persisted: true }));
  assert.equal(p.signals.at(-2).kind, 'ready');
  assert.equal(p.signals.at(-1).channelId, 'restored');
  assert.equal(p.signals.at(-1).videoEvent.eventName, 'playing');
  frame.dispatchEvent(new frame.PageTransitionEvent('pagehide'));
  assert.equal(p.signals.at(-1).kind, 'frame_ended');
});

test('a playing video present on load still discovers a late bridge without scheduling command reads', t => {
  const p = fixture(t);
  p.addVideo();
  p.install();
  p.frame.dispatchEvent(new p.frame.Event('pageshow'));
  assert.equal(p.messages[0].kind, 'channel_request');
  p.connect();
  p.tick();
  assert.ok(p.signals.some(s => s.kind === 'ready'));
  assert.ok(p.signals.some(s => s.videoEvent?.eventName === 'playing'));
  p.tick();
  assert.deepEqual(p.reads, ['aira_media_frame_probe_v1']);
  assert.equal(p.timers.size, 0);
});

test('a video without its own bridge can use the parent channel, except while suspended', t => {
  const p = fixture(t);
  const { frame } = p;
  p.install();
  p.addVideo().dispatchEvent(new frame.Event('play'));
  const request = p.messages.shift();
  assert.equal(request.kind, 'channel_request');
  const reply = () => frame.dispatchEvent(new frame.MessageEvent('message', {
    data: { ...request, kind: 'channel_response', channelId: 'parent' }, source: frame.parent
  }));
  reply();
  assert.equal(p.messages[0].kind, 'register_frame_host');
  assert.deepEqual(p.messages.slice(1).map(m => JSON.parse(m.payloadJson).kind), ['ready', 'video_event']);
  frame.dispatchEvent(new frame.PageTransitionEvent('pagehide', { persisted: true }));
  p.messages.length = 0;
  reply();
  p.tick();
  assert.deepEqual(p.messages, []);
});

test('an idle intermediate iframe still relays a nested video frame', t => {
  const p = fixture(t);
  p.install();
  const nested = p.frame.document.createElement('iframe');
  p.frame.document.body.appendChild(nested);
  const source = nested.contentWindow;
  const registration = { protocol: 'aira.media_frame_host.v1', kind: 'register_frame_host',
    frameRuntimeId: 'inner', channelId: 'fixture', relayDepth: 0 };
  const relay = { protocol: 'aira.media_frame_probe.v1', kind: 'signal_relay', payloadJson: frameSignal() };
  for (const data of [registration, relay]) {
    p.frame.dispatchEvent(new p.frame.MessageEvent('message', { data, source }));
  }
  assert.deepEqual(p.messages.map(m => m.kind), ['register_frame_host', 'signal_relay']);
  assert.equal(p.messages[0].frameRuntimeId, 'inner');
  assert.equal(p.messages[0].relayDepth, 1);
});

test('idle media stays dormant, playback uses one handshake, pausing stops scroll work', t => {
  const p = fixture(t);
  p.connect();
  const video = p.addVideo();
  video.paused = true;
  const { frame } = p;
  p.install();
  frame.document.dispatchEvent(new frame.Event('DOMContentLoaded'));
  frame.dispatchEvent(new frame.Event('pageshow'));
  video.dispatchEvent(new frame.Event('loadedmetadata'));
  p.tick();
  assert.equal(p.reads.length + p.signals.length + p.messages.length + p.timers.size, 0);
  video.paused = false;
  for (const event of ['play', 'playing']) video.dispatchEvent(new frame.Event(event));
  frame.dispatchEvent(new frame.Event('pageshow'));
  frame.document.dispatchEvent(new frame.Event('visibilitychange'));
  p.tick();
  assert.equal(p.signals.filter(s => s.kind === 'ready').length, 1);
  assert.equal(p.messages.filter(m => m.kind === 'register_frame_host').length, 1);
  assert.equal(p.reads.filter(kind => kind === 'aira_media_frame_probe_v1').length, 1);
  video.paused = true;
  video.dispatchEvent(new frame.Event('pause'));
  let armed = 0;
  frame.setTimeout = () => ++armed;
  for (let i = 0; i < 600; i++) frame.document.dispatchEvent(new frame.Event('scroll'));
  assert.equal(armed, 0);
  assert.equal(p.timers.size, 0);
});

test('an intermediate frame routes the parent reply only to the requesting nested player', t => {
  const p = fixture(t);
  const { frame } = p;
  p.install();
  const child = frame.document.body.appendChild(frame.document.createElement('iframe')).contentWindow;
  const replies = [];
  child.postMessage = data => replies.push(data);
  const request = { protocol: 'aira.media_frame_probe.v1', kind: 'channel_request', frameRuntimeId: 'nested' };
  frame.dispatchEvent(new frame.MessageEvent('message', { source: child, data: request }));
  assert.equal(p.messages.at(-1).kind, 'channel_request');
  const data = { ...request, kind: 'channel_response', channelId: 'nested-channel' };
  frame.dispatchEvent(new frame.MessageEvent('message', { source: frame.parent, data }));
  frame.dispatchEvent(new frame.MessageEvent('message', { source: frame.parent, data }));
  assert.deepEqual(replies, [data]);
  assert.equal(p.timers.size, 0);
});

test('sensitive forms and an off switch at BFCache restore keep child playback unenhanced', t => {
  const sensitive = fixture(t);
  sensitive.connect();
  sensitive.install();
  sensitive.frame.document.body.innerHTML = '<input autocomplete="one-time-code">';
  sensitive.addVideo().dispatchEvent(new sensitive.frame.Event('play'));
  assert.equal(sensitive.signals.length + sensitive.reads.length + sensitive.timers.size, 0);
  const p = fixture(t);
  const { frame } = p;
  p.connect();
  p.install();
  const video = p.addVideo();
  video.dispatchEvent(new frame.Event('playing'));
  frame.dispatchEvent(new frame.PageTransitionEvent('pagehide', { persisted: true }));
  frame.__airaPageBehaviorNativeBridge.isVideoTakeoverEnabled = () => false;
  const count = p.signals.length;
  frame.dispatchEvent(new frame.PageTransitionEvent('pageshow', { persisted: true }));
  video.dispatchEvent(new frame.Event('playing'));
  assert.equal(p.signals.length, count);
  assert.equal(p.timers.size, 0);
  assert.equal(frame.__airaWebVideoControllerBridge, undefined);
});

const appearance = load(path.join(root, 'core/web/WebAppearancePolicy.ets'));

// Exercise the actual tracked configuration and bridge binding without the ArkUI builder DSL.
function hostedRuntime(buildEnabled) {
  const source = fs.readFileSync(path.join(root, 'core/web/HostedWebNode.ets'), 'utf8');
  function section(start, end) {
    const left = source.indexOf(start), right = source.indexOf(end, left);
    assert.ok(left >= 0 && right > left, start);
    return source.slice(left, right);
  }
  const code = [
    section('const HOSTED_WEB_VIDEO_RUNTIME_ID_PROPERTY_LITERAL:', 'export interface HostedWebNodeCallbacks'),
    section('const HOSTED_WEB_NATIVE_BRIDGE_METHODS:', 'class HostedWebNodeNoopUserScriptBridge'),
    section('class HostedWebNodePageBehaviorBridge', 'const HOSTED_WEB_NODE_NOOP_NATIVE_BRIDGE:'),
    section('function resolveHostedWebAppearancePolicy(', 'function registerHostedWebNativeMediaObservation('),
    section('const DISABLE_HOSTED_WEB_VIDEO_TAKEOVER_SCRIPT:', 'function resolveHostedWebNestedScrollOptions('),
    'export { buildTrackedHostedWebNodeConfig, buildHostedWebDocumentStartScripts };'
  ].join('\n');
  const exports = {};
  vm.runInNewContext(ts.transpileModule(code, {
    compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 }
  }).outputText, {
    exports, setTimeout, clearTimeout, AIRA_VIDEO_TAKEOVER_ENABLED: buildEnabled,
    ...load(path.join(root, 'services/video/WebVideoPictureInPictureBackgroundPolicy.ets')),
    ...load(path.join(root, 'services/video/WebVideoRuntimeProtocol.ets')),
    ...load(path.join(root, 'services/video/WebVideoPlaybackDiagnosticsService.ets')),
    ...load(path.join(root, 'core/web/WebDocumentScriptPlan.ets')),
    ...load(path.join(root, 'services/web/WebDocumentActivityScript.ets')),
    ...load(path.join(root, 'services/web/WebDocumentInjectionPolicy.ets')),
    ...load(path.join(root, 'features/mediaDiscovery/MediaDocumentPolicyScript.ets')),
    NodeController: class {}, WebTextSelectionMenuController: class { clearSelection() {} bindSearch() {} },
    ...load(path.join(root, 'core/web/BrowserHistoryApiBridge.ets')),
    ...appearance,
    HOSTED_WEB_DOCUMENT_SCRIPT_KEY_VERSION: 'fixture', HOSTED_WEB_NODE_NOOP_USER_SCRIPT_BRIDGE: {},
    ...load(path.join(root, 'services/web/WebPageChromeThemeScript.ets'))
  });
  return exports;
}

test('websites follow the browser theme independently of forced dark conversion', t => {
  const runtime = hostedRuntime(true);
  const { PAGE_CHROME_THEME_SNAPSHOT_SCRIPT } = load(path.join(root, 'services/web/WebPageChromeThemeScript.ets'));
  const { BrowserChromeRuntimeCoordinator } = load(path.join(root, 'core/browser/BrowserChromeRuntimeCoordinator.ets'));
  const chrome = new BrowserChromeRuntimeCoordinator();
  const tab = new runtime.HostedWebNodeController('tab');
  for (const [mode, enabled, needsUpdate] of [
    ['dark', true, false], ['dark', false, true], ['light', false, true],
    ['dark', false, true], ['light', true, true], ['dark', true, true]
  ]) {
    const policy = appearance.resolveWebAppearancePolicyForTheme({
      paletteId: 'default', resolvedThemeMode: mode, forceDarkWebContentEnabled: enabled
    });
    const prefersDark = mode === 'dark';
    const force = prefersDark && enabled;
    assert.equal(policy.darkMode, prefersDark ? WebDarkMode.On : WebDarkMode.Off);
    assert.equal(policy.prefersDarkColorScheme, prefersDark);
    assert.equal(policy.forceDarkAccess, force);
    const config = { appearancePolicy: policy, documentStartScriptKey: 'start', documentEndScriptKey: 'end' };
    assert.equal(tab.needsAppearancePolicyRebuild(config), needsUpdate);
    tab.rememberAppearancePolicy(config);
    assert.equal(tab.needsAppearancePolicyRebuild(config), false);
    assert.equal(tab.needsDocumentStartScriptRebuild(config), false);
    tab.rememberDocumentScripts(config);
    const items = runtime.buildHostedWebDocumentStartScripts(config);
    for (const scheme of ['', 'light', 'light dark']) {
      const { window } = new JSDOM('<body style="background: white; color: black">text</body>', {
        url: 'https://article.example.test/', runScripts: 'outside-only'
      });
      t.after(() => window.close());
      const doc = window.document;
      window.matchMedia = query => ({
        matches: query === '(prefers-color-scheme: dark)' && policy.darkMode === WebDarkMode.On
      });
      doc.elementFromPoint = () => doc.body;
      doc.documentElement.style.colorScheme = scheme;
      for (const item of items) window.eval(item.script);
      // ArkWeb skips forced conversion on documents claiming global dark support.
      const snapshot = window.eval('(function(){' + PAGE_CHROME_THEME_SNAPSHOT_SCRIPT +
        '\nreturn buildSnapshot(); })()');
      assert.equal(snapshot.prefersDarkScheme, prefersDark);
      assert.equal(snapshot.supportsDarkAppearance, scheme.includes('dark'), 'site dark support changed at startup');
      assert.equal(doc.documentElement.style.colorScheme, scheme);
      assert.equal(doc.getElementById('__airaWebAppearanceBootstrapStyle'), null);
      if (force && !scheme.includes('dark')) {
        assert.equal(snapshot.pageBackgroundColor.toUpperCase(), '#FFFFFF');
        const state = chrome.applyPageChromeTheme(chrome.createState(), 'tab', snapshot);
        assert.equal(chrome.resolveWebTopSafeAreaBackdropColor({
          state, activeTabId: 'tab', webPageVisible: true, pageDrawnUnderTopSafeArea: false, resolvedThemeMode: mode
        }), '#000000');
      }
    }
  }
});

test('only the enabled build and preference install the controller, disabling a live tab preserves playback', t => {
  for (const build of [false, true]) {
    const runtime = hostedRuntime(build);
    const tab = new runtime.HostedWebNodeController('tab');
    const { window, document, signals, sample, addPlaying } = playbackPage(t, true);
    let observed = 0;
    const config = {
      tabId: 'tab', pageUrl: 'https://video.example.test/', videoTakeoverEnabled: true,
      documentStartScriptKey: 'start', documentEndScriptKey: 'end',
      controller: { runJavaScript(body) { window.eval(body); return Promise.resolve(''); } },
      callbacks: { onNativeMediaPlayerObserved() { observed++; } },
      webVideoControllerBridge: { readSystemControl: () => 'enabled' }
    };
    const bind = () => runtime.buildTrackedHostedWebNodeConfig(config, tab);
    const installed = bind();
    tab.markWebControllerAttached();
    window.__airaUserScriptNativeBridge = installed.hostedNativeBridge;
    const scripts = runtime.buildHostedWebDocumentStartScripts(installed);
    window.eval(scripts[0].script);
    assert.equal(window.__airaWebVideoControllerBridge, undefined);
    assert.equal(scripts.some(item => item.script?.includes('readVideoViewportRect')), false);
    assert.equal(!!installed.callbacks.onNativeMediaPlayerObserved, build);
    assert.equal(installed.hostedNativeBridge.webVideoReadSystemControl('fixture'), build ? 'enabled' : '{}');
    if (!build) continue;
    window.eval(script);
    const video = addPlaying();
    installed.callbacks.onNativeMediaPlayerObserved('tab', {});
    assert.equal(observed, 1);
    document.querySelector('input').value = 'unsaved';
    config.videoTakeoverEnabled = false;
    assert.equal(tab.needsDocumentStartScriptRebuild(config), true);
    const disabled = bind();
    installed.callbacks.onNativeMediaPlayerObserved('tab', {});
    assert.equal(observed, 1, 'an old native callback must respect the new setting');
    assert.equal(window.__airaWebVideoControllerBridge, undefined);
    assert.equal(disabled.hostedNativeBridge.webVideoReadSystemControl('fixture'), '{}');
    assert.equal(disabled.callbacks.onNativeMediaPlayerObserved, undefined);
    assert.equal(document.querySelector('input').value, 'unsaved');
    const before = signals.filter(s => s.videoEvent).length;
    video.dispatchEvent(new window.Event('playing'));
    assert.equal(sample().isMediaPlaying, true);
    assert.equal(signals.filter(s => s.videoEvent).length, before);
    config.videoTakeoverEnabled = true;
    config.pageUrl = 'https://example.test/verify';
    assert.equal(bind().videoTakeoverEnabled, false);
  }
});

test('the live passport document keeps its browser APIs through redirects and page-end injections', t => {
  const runtime = hostedRuntime(true);
  const { WebMixedContentImageUpgradeScriptService } =
    load(path.join(root, 'services/web/WebMixedContentImageUpgradeScriptService.ets'));
  const { window } = new JSDOM('<form><input type="tel"><input autocomplete="one-time-code"></form>', {
    url: 'https://passport.weibo.com/signin?from=feed', runScripts: 'outside-only'
  });
  t.after(() => window.close());
  const { document } = window;
  window.navigator.mediaDevices = { getDisplayMedia() {} };
  window.showSaveFilePicker = function picker() {};
  const inspect = () => ({
    open: window.open,
    replaceState: window.history.replaceState, pushState: window.history.pushState,
    setAttribute: window.Element.prototype.setAttribute,
    mediaSrc: Object.getOwnPropertyDescriptor(window.HTMLMediaElement.prototype, 'src').set,
    imageSrc: Object.getOwnPropertyDescriptor(window.HTMLImageElement.prototype, 'src').set,
    setProperty: window.CSSStyleDeclaration.prototype.setProperty,
    picker: window.showSaveFilePicker, display: window.navigator.mediaDevices.getDisplayMedia,
    fetch: window.fetch, xhr: window.XMLHttpRequest.prototype.send
  });
  const before = inspect(), listeners = [];
  const add = document.addEventListener.bind(document);
  document.addEventListener = (name, ...args) => { listeners.push(name); return add(name, ...args); };
  const scripts = runtime.buildHostedWebDocumentStartScripts({
    videoTakeoverEnabled: true, documentStartScripts: [
      new WebMixedContentImageUpgradeScriptService().buildDocumentStartScriptItem(), {script}
    ]
  });
  window.__airaUserScriptNativeBridge = {};
  const signals = [];
  window.__airaPageBehaviorNativeBridge = { onSignal: s => signals.push(JSON.parse(s)) };
  for (const item of scripts) if (item.script) window.eval(item.script);
  const after = inspect();
  assert.deepEqual(Object.keys(before).filter(key => before[key] !== after[key]), []);
  assert.equal(window.__airaWebVideoControllerBridge, undefined);
  assert.equal(window.__airaMediaVideoFrameProbeInstalled, undefined);
  assert.equal(window.__airaWebFileSavePickerCompatTimerInstalled, undefined);
  assert.equal(listeners.includes('timeupdate'), false);
  assert.equal(listeners.includes('volumechange'), false);
});

test('an attached tab drops native access before reporting a sensitive navigation, even with stale configuration', () => {
  const runtime = hostedRuntime(true);
  const tab = new runtime.HostedWebNodeController('tab');
  const events = [];
  const config = {
    tabId: 'tab', pageUrl: 'https://m.weibo.cn/', videoTakeoverEnabled: true,
    documentStartScriptKey: 'start', documentEndScriptKey: 'end',
    controller: { runJavaScript() { events.push('injection'); return Promise.resolve(''); } },
    callbacks: {
      onPageBegin() { events.push(tab.isVideoTakeoverEnabled()); },
      onNavigationEntryCommitted() { events.push(tab.isVideoTakeoverEnabled()); },
      onNativeMediaPlayerObserved() { events.push('observation'); }
    },
    webVideoControllerBridge: { readSystemControl: () => 'enabled' }
  };
  const tracked = runtime.buildTrackedHostedWebNodeConfig(config, tab);
  tab.markWebControllerAttached();
  assert.equal(tracked.hostedNativeBridge.webVideoReadSystemControl('fixture'), 'enabled');
  tracked.callbacks.onPageBegin('tab', {url:'https://passport.weibo.com/'});
  tracked.callbacks.onNativeMediaPlayerObserved('tab', {});
  tab.pageBehaviorNativeBridge.requestPlayback('abc-def');
  assert.equal(tab.playbackTimer, -1);
  assert.deepEqual(events, [false]);
  assert.equal(tracked.hostedNativeBridge.webVideoReadSystemControl('fixture'), '{}');
  assert.equal(runtime.buildTrackedHostedWebNodeConfig(config, tab).videoTakeoverEnabled, false);
  tracked.callbacks.onPageBegin('tab', {url:'https://m.weibo.cn/feed'});
  assert.equal(tab.playbackBlocked, false);
  const restored = runtime.buildTrackedHostedWebNodeConfig(config, tab);
  assert.equal(restored.hostedNativeBridge.webVideoReadSystemControl('fixture'), 'enabled');
  for (const isMainFrame of [false, true]) {
    restored.callbacks.onNavigationEntryCommitted('tab', { isMainFrame, url: 'https://passport.weibo.com/' });
    assert.equal(tab.playbackBlocked, isMainFrame);
    assert.equal(events.at(-1), !isMainFrame, 'only the committed main frame can change the tab policy');
  }
  const replacement = { ...config, controller: {} };
  const next = runtime.buildTrackedHostedWebNodeConfig(replacement, tab);
  tracked.callbacks.onPageBegin('tab', {url:'https://passport.weibo.com/'});
  assert.equal(tab.playbackBlocked, false);
  assert.equal(tab.ownsController(config.controller), false, 'discard work for the retired controller');
  assert.equal(tab.isVideoTakeoverEnabled(), true, 'the retired controller cannot suspend its replacement');
});

test('editing signals on passport never read form values, including after blur and heartbeat', t => {
  for (const enabled of [false, true]) {
    const { window, document, sample } = playbackPage(t, enabled, 'passport.weibo.com');
    let reads = 0;
    for (const type of ['tel', 'password', 'text']) {
      const input = document.createElement('input');
      input.type = type;
      if (type === 'text') input.autocomplete = 'one-time-code';
      document.body.appendChild(input);
      Object.defineProperty(input, 'value', { get() { reads++; return 'synthetic'; } });
      input.focus();
      input.dispatchEvent(new window.Event('input', { bubbles: true }));
      assert.equal(sample().isUserEditing, true);
      input.blur();
      assert.equal(sample().isUserEditing, true);
    }
    assert.equal(reads, 0);
    document.dispatchEvent(new window.Event('reset'));
    assert.equal(sample().isUserEditing, false);
  }
});

test('a sign-in dialog appearing during video playback stops subsequent video reports', t => {
  const { document, signals, addPlaying, window } = playbackPage(t, true);
  const video = addPlaying();
  const count = signals.filter(s => s.videoEvent).length;
  assert.equal(count, 1);
  const otp = document.createElement('input');
  otp.autocomplete = 'one-time-code';
  document.body.appendChild(otp);
  video.dispatchEvent(new window.Event('waiting'));
  video.dispatchEvent(new window.Event('volumechange'));
  assert.equal(signals.filter(s => s.videoEvent).length, count);
});

test('native popups remain untouched everywhere, with explicit clipboard blocks still in force', async t => {
  const runtime = hostedRuntime(true);
  const { WebClipboardPermissionScriptService } =
    load(path.join(root, 'services/web/WebClipboardPermissionScriptService.ets'));
  for (const host of ['passport.weibo.cn', 'passport.weibo.com.', 'm.weibo.cn', 'passport.weibo.com.example.test']) {
    const { window } = new JSDOM('', {
      url: 'https://' + host + '/?next=https://passport.weibo.com', runScripts: 'outside-only'
    });
    t.after(() => window.close());
    const initial = window.open;
    window.__airaUserScriptNativeBridge = {};
    window.navigator.clipboard = { readText() { throw new Error('must be blocked'); } };
    for (const item of runtime.buildHostedWebDocumentStartScripts({
      videoTakeoverEnabled: false,
      documentStartScripts: [new WebClipboardPermissionScriptService().buildDocumentStartScriptItem('block')]
    })) if (item.script) window.eval(item.script);
    assert.equal(window.open, initial, host);
    await assert.rejects(window.navigator.clipboard.readText(), { name: 'NotAllowedError' });
  }
});

test('a protected edit on an ordinary page keeps the tab awake without reading credentials', t => {
  const { window, document, sample } = playbackPage(t, false);
  const input = document.querySelector('input');
  input.type = 'password';
  let reads = 0;
  Object.defineProperty(input, 'value', { get() { reads++; return 'fixture'; } });
  input.focus();
  input.dispatchEvent(new window.Event('input', { bubbles: true }));
  input.blur();
  assert.equal(sample().isUserEditing, true);
  assert.equal(reads, 0);
  input.remove();
  document.dispatchEvent(new window.Event('reset'));
  assert.equal(sample().isUserEditing, false);
});

test('native scheduling checks sensitive hosts and routes without matching redirects or user info', () => {
  const { isRestrictedWebDocument } = load(path.join(root, 'services/web/WebDocumentInjectionPolicy.ets'));
  for (const url of ['https://example.test/checkout', 'https://example.test/otp/v1', 'https://login.example.test',
    'https://passport.weibo.com', 'https://PASSPORT.WEIBO.CN.:443/?a=1',
    'https://passport.weibo.cn/#callback', 'https://user@passport.weibo.com/']) {
    assert.equal(isRestrictedWebDocument(url), true, url);
  }
  for (const url of ['', 'https://weibo.com/', 'https://m.weibo.cn/?next=https://passport.weibo.com/',
    'https://passport.weibo.com@other.example/', 'https://notpassport.weibo.com.example/',
    'https://notpassport.weibo.com', 'file:///passport.weibo.com']) {
    assert.equal(isRestrictedWebDocument(url), false, url);
  }
});

test('a stale ordinary tab installs no optional page runtime on login, including subframes and late layout probes', async t => {
  const runtime = hostedRuntime(true);
  const webService = name => new (load(path.join(root, 'services/web/' + name + '.ets'))[name])();
  const { WebBottomSafeAreaScriptService } = load(path.join(root, 'services/web/WebBottomSafeAreaScriptService.ets'));
  const items = runtime.buildHostedWebDocumentStartScripts({
    pageUrl: 'https://m.weibo.cn/',
    videoTakeoverEnabled: true,
    documentStartScripts: [
      webService('WebMixedContentImageUpgradeScriptService').buildDocumentStartScriptItem(),
      webService('BrowserWebLocalScrollSignalService').buildDocumentStartScriptItem(),
      webService('WebSwipeNavigationScriptService').buildDocumentStartScriptItem(),
      webService('WebClipboardPermissionScriptService').buildDocumentStartScriptItem('ask'),
      { script }
    ]
  });
  for (const hostname of ['passport.weibo.com', 'passport.weibo.cn', 'pay.example.test', 'loginmyseller.taobao.com']) {
    const { window } = new JSDOM('<form><input type="tel"></form><iframe></iframe>', {
      url: 'https://' + hostname + '/', runScripts: 'outside-only'
    });
    t.after(() => window.close());
    for (const target of [window, window.frames[0]]) {
      let calls = 0;
      target.__airaUserScriptNativeBridge = { historyApiUrlChange() { calls++; } };
      target.__airaPageBehaviorNativeBridge = { onSignal() { calls++; } };
      target.setTimeout = target.setInterval = target.requestAnimationFrame = () => { calls++; return 1; };
      const before = new Set(Object.getOwnPropertyNames(target));
      for (const item of items) target.eval(item.script);
      target.eval(WebBottomSafeAreaScriptService.buildInstallScript('fixture'));
      await new Promise(resolve => setImmediate(resolve));
      const globals = Object.getOwnPropertyNames(target).filter(n => n.startsWith('__aira') && !before.has(n));
      assert.deepEqual(globals, [], hostname);
      assert.equal(calls, 0);
      assert.equal(target.__airaPageBehaviorSignalInstalled, undefined);
    }
  }
});

function liveTab(t, takeover = true) {
  const runtime = hostedRuntime(true);
  const tab = new runtime.HostedWebNodeController('tab');
  const signals = [], delivered = [];
  const { window } = new JSDOM('<main><input><video></video></main>', {
    url: 'https://ordinary.example.test/watch', runScripts: 'outside-only'
  });
  t.after(() => window.close());
  const controller = {
    runJavaScript(body) {
      delivered.push(body);
      return Promise.resolve(window.eval(body));
    }
  };
  const config = {
    tabId: 'tab', pageUrl: window.location.href, controller, videoTakeoverEnabled: takeover,
    documentStartScripts: takeover ? [{ script }] : [],
    callbacks: {
      onPageBegin() {}, onNavigationEntryCommitted() {},
      onPageBehaviorSignal(_, json) { signals.push(JSON.parse(json)); }
    }
  };
  const tracked = runtime.buildTrackedHostedWebNodeConfig(config, tab);
  tab.markWebControllerAttached();
  window.__airaPageBehaviorNativeBridge = tab.pageBehaviorNativeBridge;
  window.__airaUserScriptNativeBridge = tracked.hostedNativeBridge;
  const video = window.document.querySelector('video');
  Object.defineProperties(video, { paused: { value: false, writable: true }, readyState: { value: 4 } });
  const start = () => video.dispatchEvent(new window.Event('playing'));
  return { runtime, tab, window, video, start, config, tracked, delivered, signals,
    install() {
      for (const item of runtime.buildHostedWebDocumentStartScripts(tracked)) window.eval(item.script);
    } };
}

const tick = () => new Promise(resolve => setTimeout(resolve, 10));
test('normal documents install no media runtime until playback, then hand over editing and first play once', async t => {
  for (const takeover of [false, true]) {
    const p = liveTab(t, takeover);
    const w = p.window;
    w.navigator.mediaDevices = { getDisplayMedia() {} };
    const apis = () => [w.open, w.history.pushState, w.history.replaceState, w.showSaveFilePicker,
      w.navigator.mediaDevices.getDisplayMedia, w.Element.prototype.setAttribute,
      w.fetch, w.XMLHttpRequest.prototype.send, w.HTMLMediaElement.prototype.play];
    const before = apis();
    p.install();
    await tick();
    assert.equal(p.delivered.length, 0);
    assert.equal(p.signals.length, 0);
    assert.equal(w.__airaPageBehaviorSignalInstalled, undefined);
    assert.equal(w.__airaPendingPlayback, undefined);
    const input = w.document.querySelector('input');
    let reads = 0;
    Object.defineProperty(input, 'value', { get() { reads++; return 'synthetic'; } });
    input.dispatchEvent(new w.Event('input'));
    assert.equal(p.signals.at(-1).isUserEditing, true);
    p.video.dispatchEvent(new w.Event('play'));
    p.start();
    assert.equal(p.delivered.length, 0, 'no synchronous reentry through the ArkWeb proxy');
    await tick();
    assert.equal(p.delivered.length, 1);
    assert.equal(p.delivered[0].includes('readVideoViewportRect'), takeover);
    assert.equal(w.__airaPendingPlayback, undefined);
    assert.equal(w.__airaPageBehaviorSignalInstalled, true);
    assert.equal(p.signals.filter(s => s.videoEvent?.eventName === 'playing').length, takeover ? 1 : 0);
    w.__airaPageBehaviorSignalForceSample('fixture');
    assert.equal(p.signals.at(-1).isUserEditing, true);
    assert.equal(p.signals.at(-1).isMediaPlaying, true);
    assert.equal(reads, 0);
    p.start();
    await tick();
    assert.equal(p.delivered.length, 1);
    assert.deepEqual(apis(), before);
  }
});

test('stale activation cannot start playback after pause, page hide, redirect, late password form or replacement', async t => {
  for (const reason of ['pause', 'hide', 'replace', 'redirect', 'form', 'reload']) {
    const p = liveTab(t);
    p.install();
    p.start();
    const w = p.window;
    if (reason === 'pause') p.video.paused = true;
    if (reason === 'hide') w.dispatchEvent(new w.PageTransitionEvent('pagehide', { persisted: true }));
    if (reason === 'form') w.document.querySelector('input').type = 'password';
    if (reason === 'replace') p.runtime.buildTrackedHostedWebNodeConfig({ ...p.config, controller: {} }, p.tab);
    if (reason === 'redirect') p.tracked.callbacks.onPageBegin('tab', { url: 'https://example.test/checkout' });
    if (reason === 'reload') delete w.__airaPendingPlayback;
    await tick();
    if (reason === 'replace' || reason === 'redirect') assert.equal(p.delivered.length, 0, reason);
    assert.equal(w.__airaPageBehaviorSignalInstalled, undefined, reason);
    assert.equal(p.signals.length, 0, reason);
  }
});

// Use the real plan and generators. Stub only native services and the user's
// stores, which here represent a ready profile with no scripts or filters.
function startupItems(takeover, rule = 'ask') {
  const filename = path.join(root, 'core/web/BrowserHostedWebDocumentStartScriptCoordinator.ets');
  const exports = {};
  const moduleStubs = {
    BuildVariantFlags: { AIRA_VIDEO_TAKEOVER_ENABLED: true },
    BrowserProfileBoundaryService: { BrowserProfileBoundaryService: class { isSessionEphemeral() { return false; } } },
    SiteInteractionLogicService: { SiteInteractionLogicService: class { resolveOrigin(url) { return new URL(url).origin; } } },
    AdBlockDocumentStartScriptProviderRegistry: { sharedAdBlockDocumentStartScriptProviderRegistry: {
      buildCacheKey: () => 'off', buildForTab: () => []
    } }
  };
  const code = ts.transpileModule(fs.readFileSync(filename, 'utf8'), {
    compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 }
  }).outputText;
  vm.runInNewContext(code, { exports, require(module) {
    if (module === '@kit.PerformanceAnalysisKit') return { hilog: { info() {} } };
    return moduleStubs[path.basename(module)] || load(path.resolve(path.dirname(filename), module + '.ets'));
  } }, { filename });
  const coordinator = new exports.BrowserHostedWebDocumentStartScriptCoordinator(
    { buildDocumentStartScriptBundle: () => ({ items: [], key: 'empty' }) },
    { getEffectiveSitePermissionSettings: () => ({}), getSitePermissionRule: () => rule },
    new MediaVideoFrameProbeScript(), () => false, () => takeover);
  const config = coordinator.buildForTab({ id: 't', profileId: 'regular', url: 'https://m.weibo.cn/', pendingUrl: '' });
  return hostedRuntime(true).buildHostedWebDocumentStartScripts(config);
}

test('complete ordinary startup stays within budget and a stale plan remains dormant across sign-in redirects', t => {
  for (const enabled of [true, false]) {
    const items = startupItems(enabled);
    assert.equal(items.some(item => item.script.includes('airaClipboardPermissionBootstrap')), false);
    assert.ok(items.length <= (enabled ? 6 : 5));
    const chars = items.reduce((total, item) => total + item.script.length, 0);
    assert.ok(chars <= (enabled ? 48000 : 24000), 'registered characters: ' + chars);
    for (const url of ['https://m.weibo.cn/', 'https://passport.weibo.com/login', 'https://shop.test/checkout']) {
      const { window: w } = new JSDOM('<main></main>', { url, runScripts: 'outside-only' });
      t.after(() => w.close());
      w.document.querySelector('meta');
      let listeners = 0, scheduled = 0, observers = 0, signals = 0;
      for (const owner of [w, w.document]) {
        const add = owner.addEventListener.bind(owner);
        owner.addEventListener = (...args) => { listeners++; return add(...args); };
      }
      w.setTimeout = w.setInterval = w.requestAnimationFrame = () => ++scheduled;
      w.MutationObserver = w.ResizeObserver = class { constructor() { observers++; } observe() {} disconnect() {} };
      w.__airaPageBehaviorNativeBridge = { isVideoTakeoverEnabled: () => enabled, onSignal() { signals++; } };
      w.__airaUserScriptNativeBridge = { historyApiUrlChange() { signals++; }, pageChromeThemeSignal() { signals++; } };
      const before = new Set(Object.getOwnPropertyNames(w));
      // Run even origin-scoped entries to exercise their in-document guards.
      for (const item of items) w.eval(item.script);
      const added = Object.getOwnPropertyNames(w).filter(key => key.startsWith('__aira') && !before.has(key));
      assert.deepEqual({ scheduled, observers, signals }, { scheduled: 0, observers: 0, signals: 0 });
      const ordinary = url === 'https://m.weibo.cn/';
      assert.ok(listeners <= (ordinary ? (enabled ? 14 : 11) : 0), url + ' listeners: ' + listeners);
      assert.ok(added.length <= (ordinary ? (enabled ? 3 : 1) : 0), url + ' globals: ' + added);
    }
  }
  const blocks = startupItems(false, 'block').filter(item => item.script.includes('airaClipboardPermissionBootstrap'));
  assert.equal(blocks.length, 1);
  assert.deepEqual(Array.from(blocks[0].scriptRules), ['*']);
});

test('frame activity uses media events for a throttled heartbeat, never a command timer', t => {
  const p = fixture(t);
  let now = 100000;
  p.frame.Date.now = () => now;
  p.connect();
  p.install();
  const video = p.addVideo();
  video.dispatchEvent(new p.frame.Event('playing'));
  const startCount = p.signals.length;
  for (let i = 0; i < 600; ++i) {
    now += 100;
    video.dispatchEvent(new p.frame.Event('timeupdate'));
    assert.equal(p.timers.size, 0);
  }
  const heartbeats = p.signals.slice(startCount);
  assert.equal(heartbeats.length, 7);
  assert.ok(heartbeats.every(signal => signal.videoEvent.eventName === 'playing'));
  video.paused = true;
  video.dispatchEvent(new p.frame.Event('pause'));
  const paused = p.signals.length;
  now += 10000;
  video.dispatchEvent(new p.frame.Event('timeupdate'));
  assert.equal(p.signals.length, paused);
  assert.equal(p.timers.size, 0);
  assert.deepEqual(p.reads, ['aira_media_frame_probe_v1']);
});

test('site exceptions preserve native dark CSS, follow redirects and never leak from previews', () => {
  let reads = 0;
  let lookups = 0;
  const rules = new Set();
  const coordinator = new appearance.BrowserWebAppearanceCoordinator({
    resolvePageBackground(id, mode) { reads++; return id + '-' + mode; }
  }, {
    hasForceDarkExceptions() { return rules.size > 0; },
    isForceDarkDisabled(url, profile) {
      lookups++;
      return rules.has(profile + ':' + new URL(url).origin);
    }
  });
  const tab = { id: 'one', profileId: 'main', url: 'https://one.test/home', pendingUrl: '' };
  const request = { paletteId: 'default', resolvedThemeMode: 'dark', forceDarkWebContentEnabled: true };
  const normal = coordinator.resolve(request, tab, true);
  assert.equal(appearance.resolveWebAppearancePolicy(normal), normal);
  assert.equal(coordinator.tracksSiteAppearance(), false);
  for (let i = 0; i < 100; i++) {
    assert.equal(coordinator.resolve({ ...request }, tab, true), normal);
    assert.equal(coordinator.needsNavigationRefresh(tab), false);
  }
  assert.equal(lookups, 0);
  assert.equal(reads, 1);
  rules.add('main:https://two.test');
  assert.equal(coordinator.needsNavigationRefresh(tab), false);
  tab.pendingUrl = 'https://two.test/login';
  assert.equal(coordinator.needsNavigationRefresh(tab), true);
  const excepted = coordinator.resolve(request, tab, true);
  assert.equal(excepted.forceDarkAccess, false);
  assert.equal(excepted.prefersDarkColorScheme, true);
  assert.equal(excepted.darkMode, WebDarkMode.On);
  assert.equal(coordinator.resolve(request, { ...tab, id: 'preview', profileId: 'other' }, false).forceDarkAccess, true);
  tab.url = tab.pendingUrl;
  tab.pendingUrl = '';
  assert.equal(coordinator.needsNavigationRefresh(tab), false);
  rules.clear();
  assert.equal(coordinator.tracksSiteAppearance(), true, 'last exception may be removed in a different window');
  assert.equal(coordinator.needsNavigationRefresh(tab), true);
  rules.add('main:https://two.test');
  tab.url = 'https://three.test/';
  assert.equal(coordinator.needsNavigationRefresh(tab), true);
  assert.equal(coordinator.resolve(request, tab, true).forceDarkAccess, true);
  assert.equal(reads, 1, 'a site exception never requires a new palette');
  const off = coordinator.resolve({ ...request, forceDarkWebContentEnabled: false }, tab, true);
  assert.deepEqual(off, excepted, 'disabling conversion globally must preserve native dark CSS just like a site exception');
  assert.equal(coordinator.tracksSiteAppearance(), false);
  assert.equal(coordinator.resolve(request, tab, true).forceDarkAccess, true);
  assert.equal(coordinator.resolve({ ...request, resolvedThemeMode: 'light' }, tab, true).forceDarkAccess, false);
  assert.equal(coordinator.resolve({ ...request, paletteId: 'other' }, tab, true).backgroundColor, 'other-dark');
  assert.equal(reads, 3);
});

test('a prepared local home alone gets appearance CSS and the same style updates in place', t => {
  const { CustomHomepagePresentationViewModel } = load(path.join(root, 'core/customhome/CustomHomepagePresentationViewModel.ets'));
  const { buildHomepageDocumentScripts, buildImportedHomepageAppearanceScript, resolveDocumentStartScriptRule } =
    load(path.join(root, 'core/customhome/CustomHomepageAppearanceScript.ets'));
  const view = new CustomHomepagePresentationViewModel();
  const make = (mode, force) => view.buildWebAppearancePolicy({
    state: { shouldForceDarkWebContent: force }, resolvedThemeMode: mode,
    backgroundColor: mode === 'dark' ? '#121212' : '#FFFFFF'
  });
  const local = make('dark', false);
  assert.equal(local.darkMode, WebDarkMode.Auto);
  assert.equal(local.prefersDarkColorScheme, true);
  assert.equal(local.forceDarkAccess, false);
  const bridge = { script: 'bridge' };
  const scripts = buildHomepageDocumentScripts(bridge, local, false);
  assert.equal(scripts.length, 2);
  assert.equal(scripts[1], bridge);
  assert.equal(scripts[0].scriptRules[0], resolveDocumentStartScriptRule('file:///prepared/index.html'));
  const { window } = new JSDOM('<html><body><input value="retained"></body></html>', {
    url: 'file:///prepared/index.html', runScripts: 'outside-only'
  });
  t.after(() => window.close());
  window.eval(scripts[0].script);
  assert.equal(window.document.documentElement.style.colorScheme, 'dark');
  window.eval(buildImportedHomepageAppearanceScript(make('light', false)));
  assert.equal(window.document.documentElement.style.colorScheme, 'light');
  assert.equal(window.document.querySelectorAll('style').length, 1);
  assert.equal(window.document.querySelector('input').value, 'retained');
  for (const force of [true, false]) {
    const remote = make('dark', force);
    assert.equal(remote.darkMode, force ? WebDarkMode.On : WebDarkMode.Auto);
    assert.equal(remote.forceDarkAccess, force);
    const remoteScripts = buildHomepageDocumentScripts(bridge, remote, true);
    assert.equal(remoteScripts.length, 1);
    assert.equal(remoteScripts[0], bridge);
  }
  const other = new JSDOM('<html><body></body></html>', {
    url: 'https://example.test/', runScripts: 'outside-only'
  });
  t.after(() => other.window.close());
  other.window.eval(scripts[0].script);
  assert.equal(other.window.document.documentElement.style.colorScheme, '');
  assert.equal(other.window.document.querySelector('style'), null);
  const offline = fs.readFileSync(path.join(root, 'app/components/offline/OfflinePageViewerScreen.ets'), 'utf8');
  assert.match(offline, /\.darkMode\(this.offlineWebAppearancePolicy.darkMode\)/);
  assert.match(offline, /\.forceDarkAccess\(this.offlineWebAppearancePolicy.forceDarkAccess\)/);
  assert.doesNotMatch(offline, /applyOfflineWebAppearanceBootstrap|buildWebAppearanceDocumentStartScript/);
});
