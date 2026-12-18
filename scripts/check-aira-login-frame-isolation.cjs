// Run the generated frame probe on local documents, including after a redirect.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { test } = require('node:test');
const vm = require('node:vm');
const { JSDOM } = require('jsdom');
const ts = require('./lib/deveco-typescript.cjs');
const root = path.resolve(__dirname, '../AiraBrowser/entry/src/main/ets/features/mediaDiscovery');

function load(filename) {
  const exports = {};
  const code = ts.transpileModule(fs.readFileSync(filename, 'utf8'), {
    compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 }
  }).outputText;
  vm.runInNewContext(code, { exports, $r: key => key, require(name) {
    if (name.endsWith('/AppResourceText')) return { resolveAppResourceText: key => key };
    if (name === '@kit.PerformanceAnalysisKit') return {};
    return load(path.resolve(path.dirname(filename), name + '.ets'));
  } }, { filename });
  return exports;
}

const { MediaVideoFrameProbeScript, MEDIA_VIDEO_FRAME_PROBE_PROTOCOL: protocol } =
  load(path.join(root, 'MediaVideoFrameProbeScript.ets'));
const script = new MediaVideoFrameProbeScript().buildDocumentStartScriptItem().script;
const hostProtocol = 'aira.media_frame_host.v1';
const registration = { protocol: hostProtocol, kind: 'register_frame_host', frameRuntimeId: 'inner',
  channelId: 'fixture', relayDepth: 0 };
const relay = { protocol, kind: 'signal_relay', payloadJson: JSON.stringify({
  protocol, source: 'aira_frame_probe_v1', kind: 'ready', channelId: 'fixture',
  frameRuntimeId: 'inner', frameControlKey: 'key'
}) };
function message(target, source, data) {
  target.dispatchEvent(new target.MessageEvent('message', { source, data }));
}
function countListeners(context) {
  const counts = {};
  for (const target of [context, context.document]) {
    const add = target.addEventListener.bind(target);
    target.addEventListener = (name, ...args) => {
      counts[name] = (counts[name] || 0) + 1;
      return add(name, ...args);
    };
  }
  return counts;
}

function page(t, url = 'https://video.example.test/') {
  const { window: top } = new JSDOM('<iframe></iframe>', {
    url, runScripts: 'outside-only', pretendToBeVisual: true
  });
  t.after(() => top.close());
  const frame = top.frames[0];
  const calls = [], timers = new Map();
  let id = 0;
  frame.setTimeout = callback => { timers.set(++id, callback); return id; };
  frame.clearTimeout = timer => timers.delete(timer);
  top.postMessage = data => calls.push(data.kind);
  const connect = () => {
    frame.__airaPageBehaviorNativeBridge = { onSignal: data => calls.push(JSON.parse(data).kind) };
    frame.__airaUserScriptNativeBridge = {
      webVideoReadSystemControl() {
        calls.push('read');
        return JSON.stringify({ protocol, channelId: 'fixture' });
      },
      webVideoSetSystemControl() {}
    };
  };
  const video = frame.document.body.appendChild(frame.document.createElement('video'));
  Object.defineProperty(video, 'paused', { value: true, writable: true });
  frame.document.querySelector('video'); // Initialize jsdom's selector engine before counting listeners.
  return { top, frame, video, calls, timers, connect,
    install() { frame.eval(script); },
    play() { video.paused = false; video.dispatchEvent(new frame.Event('play')); },
    tick() { for (const [key, callback] of [...timers]) if (timers.delete(key)) callback(); }
  };
}

test('a redirected sign-in document or a disabled bridge prevents child installation', t => {
  for (const mode of ['https://passport.weibo.com/', 'https://loginmyseller.taobao.com/', 'native', 'ancestor']) {
    const p = page(t, mode.startsWith('https:') ? mode : undefined);
    p.connect();
    if (mode === 'native') p.frame.__airaPageBehaviorNativeBridge.isVideoTakeoverEnabled = () => false;
    if (mode === 'ancestor') p.top.__airaVideoTakeoverDisabled = true;
    let listeners = 0;
    for (const target of [p.frame, p.frame.document]) {
      const add = target.addEventListener.bind(target);
      target.addEventListener = (...args) => { listeners++; return add(...args); };
    }
    p.install();
    p.play();
    assert.equal(p.frame.__airaMediaVideoFrameHostBridgeV1, undefined, mode);
    assert.equal(listeners, 0, mode);
    assert.deepEqual(p.calls, [], mode);
    assert.equal(p.timers.size, 0, mode);
  }
});

test('a cross-origin parent permits playback and cannot mask an accessible sign-in ancestor', t => {
  for (const sensitive of [false, true]) {
    const p = page(t);
    if (sensitive) p.top.document.body.insertAdjacentHTML('beforeend', '<input type="password">');
    p.frame.parent = {
      get document() { throw new p.frame.DOMException('Cross-origin', 'SecurityError'); },
      parent: p.top, postMessage: p.top.postMessage
    };
    p.connect();
    p.install();
    p.play();
    assert.equal(p.calls.includes('video_event'), !sensitive);
  }
});

test('a late sign-in form stops child reporting and pending handshakes', t => {
  for (const lateBridge of [true, false]) {
    const p = page(t);
    if (!lateBridge) p.connect();
    p.install();
    p.play();
    assert.equal(p.timers.size > 0, lateBridge, 'only bridge discovery can have outstanding retries');
    p.calls.length = 0;
    p.top.document.body.insertAdjacentHTML('beforeend', '<input autocomplete="one-time-code">');
    if (lateBridge) p.connect();
    p.tick();
    p.video.dispatchEvent(new p.frame.Event('waiting'));
    assert.deepEqual(p.calls, []);
    assert.equal(p.timers.size, 0);
    p.top.document.querySelector('input').remove();
    p.play();
    assert.ok(p.calls.includes('ready') && p.calls.includes('video_event'));
  }
});

test('an installed top or intermediate relay drops video signals on a sign-in route', t => {
  const p = page(t);
  p.top.__airaPageBehaviorNativeBridge = { onSignal: () => p.calls.push('signal') };
  p.top.eval(script);
  p.install();
  const nested = p.frame.document.body.appendChild(p.frame.document.createElement('iframe')).contentWindow;
  p.top.history.replaceState({}, '', '/login');
  for (const [context, source] of [[p.top, p.frame], [p.frame, nested]]) {
    message(context, source, relay);
  }
  assert.deepEqual(p.calls, []);
  p.top.history.replaceState({}, '', '/watch');
  message(p.top, p.frame, relay);
  assert.deepEqual(p.calls, ['signal']);
});

test('idle documents only install launch and lifecycle listeners, then handle the first play once', t => {
  const p = page(t);
  const child = countListeners(p.frame);
  p.connect();
  p.install();
  p.install();
  assert.deepEqual(child, { message: 1, pageshow: 1, pagehide: 1, play: 1, playing: 1 });
  assert.equal(p.frame.__airaMediaVideoFrameHostBridgeV1, undefined);
  p.video.dispatchEvent(new p.frame.Event('playing')); // still paused
  assert.equal(child.timeupdate, undefined);
  assert.deepEqual(p.calls, []);
  p.play();
  assert.deepEqual(p.calls, ['bootstrap', 'read', 'register_frame_host', 'ready', 'video_event']);
  p.video.dispatchEvent(new p.frame.Event('playing'));
  for (const kind of ['timeupdate', 'scroll', 'visibilitychange', 'waiting', 'playing', 'message']) {
    assert.equal(child[kind], 1, kind);
  }
  assert.equal(p.calls.filter(kind => kind === 'ready').length, 1);
});

test('only a direct child can request a channel or register and no message activates local playback', t => {
  const p = page(t);
  const nested = p.frame.document.body.appendChild(p.frame.document.createElement('iframe')).contentWindow;
  const request = { protocol, kind: 'channel_request', frameRuntimeId: 'inner' };
  const replies = [];
  for (const context of [p.frame, nested]) context.postMessage = data => replies.push(data);
  p.top.__airaUserScriptNativeBridge = { webVideoReadSystemControl() {
    p.calls.push('read');
    return JSON.stringify({ protocol, channelId: 'fixture' });
  } };
  p.top.__airaPageBehaviorNativeBridge = { onSignal: () => p.calls.push('signal') };
  const counts = countListeners(p.top);
  p.top.eval(script);
  for (const invalid of [p.top, nested]) {
    for (const payload of [request, relay, registration]) message(p.top, invalid, payload);
  }
  for (const payload of [{ ...relay, payloadJson: '{}' }, { ...registration, relayDepth: 32 },
    { ...request, frameRuntimeId: '' }, { ...registration, kind: 'execute_frame_host' }]) {
    message(p.top, p.frame, payload);
  }
  assert.deepEqual(p.calls, []);
  assert.equal(replies.length, 0);
  assert.equal(p.top.__airaMediaVideoFrameHostBridgeV1, undefined);
  message(p.top, p.frame, request);
  assert.deepEqual(p.calls, ['read']);
  assert.equal(replies[0].channelId, 'fixture');
  message(p.top, p.frame, registration);
  const host = p.top.__airaMediaVideoFrameHostBridgeV1;
  assert.ok(JSON.parse(host.execute({ ...registration, action: 'probe_frame_host' })).ok);
  assert.equal(counts.message, 1);
  assert.equal(counts.timeupdate, undefined);
  p.top.__airaDisableMediaFrameProbe();
  message(p.top, p.frame, registration);
  message(p.top, p.frame, request);
  assert.equal(p.top.__airaMediaVideoFrameHostBridgeV1, undefined);
  assert.deepEqual(p.calls, ['read']);
  assert.equal(replies.at(-1).kind, 'disable');
});

test('an idle intermediate frame can handle registration first and route replies without consuming playback', t => {
  const p = page(t);
  const nested = p.frame.document.body.appendChild(p.frame.document.createElement('iframe')).contentWindow;
  const counts = countListeners(p.frame);
  p.install();
  message(p.frame, nested, registration);
  message(p.frame, nested, relay);
  const request = { protocol, kind: 'channel_request', frameRuntimeId: 'inner' };
  message(p.frame, nested, request);
  const replies = [];
  nested.postMessage = data => replies.push(data.kind);
  const response = { ...request, kind: 'channel_response', channelId: 'fixture' };
  message(p.frame, nested, response);
  message(p.frame, p.top, response);
  message(p.frame, p.top, response);
  assert.deepEqual(p.calls, ['register_frame_host', 'signal_relay', 'channel_request']);
  assert.deepEqual(replies, ['channel_response']);
  assert.equal(counts.scroll, undefined);
  assert.equal(counts.timeupdate, undefined);
  assert.equal(p.timers.size, 0);
});

test('a playing grandchild reaches the native bridge through a cold relay and stops on disable', t => {
  const p = page(t);
  const nested = p.frame.document.body.appendChild(p.frame.document.createElement('iframe')).contentWindow;
  const queue = [];
  const signals = [];
  const pending = new Map();
  let id = 0;
  nested.setTimeout = fn => { pending.set(++id, fn); return id; };
  nested.clearTimeout = key => pending.delete(key);
  p.top.__airaPageBehaviorNativeBridge = { onSignal: json => signals.push(JSON.parse(json)) };
  p.top.__airaUserScriptNativeBridge = { webVideoReadSystemControl: () =>
    JSON.stringify({ protocol, channelId: 'fixture' }) };
  p.top.postMessage = data => queue.push([p.top, p.frame, data]);
  p.frame.postMessage = data => queue.push([p.frame,
    ['channel_response', 'disable'].includes(data.kind) ? p.top : nested, data]);
  nested.postMessage = data => queue.push([nested, p.frame, data]);
  function drain() {
    for (let i = 0; queue.length && i < 32; i++) message(...queue.shift());
    assert.equal(queue.length, 0);
  }
  p.top.eval(script);
  p.install();
  const video = nested.document.body.appendChild(nested.document.createElement('video'));
  Object.defineProperty(video, 'paused', { value: false });
  nested.eval(script);
  drain();
  assert.deepEqual(signals.map(item => item.kind), ['ready', 'video_event']);
  assert.equal(signals[1].videoEvent.eventName, 'playing');
  for (const context of [p.top, p.frame]) {
    const result = context.__airaMediaVideoFrameHostBridgeV1.execute({
      protocol: hostProtocol, action: 'probe_frame_host', frameRuntimeId: signals[0].frameRuntimeId
    });
    assert.equal(JSON.parse(result).ok, true);
  }
  assert.equal(pending.size, 0, 'no command polling after the handshake');
  nested.document.dispatchEvent(new nested.Event('scroll'));
  assert.equal(pending.size, 1, 'schedule a real geometry update to exercise cleanup');
  p.top.__airaDisableMediaFrameProbe();
  drain();
  assert.equal(nested.__airaVideoTakeoverDisabled, true);
  assert.equal(pending.size, 0);
});

test('only registered, live children get a command notification scoped to their channel', t => {
  const p = page(t);
  const other = p.top.document.body.appendChild(p.top.document.createElement('iframe')).contentWindow;
  const notices = [];
  p.frame.postMessage = payload => notices.push(JSON.parse(JSON.stringify(payload)));
  other.postMessage = () => assert.fail('unrelated frame notified');
  p.top.eval(script);
  message(p.top, p.frame, registration);
  const host = p.top.__airaMediaVideoFrameHostBridgeV1;
  const id = 'media-frame-command:abc:1';
  host.notify('other', 'fixture', id);
  host.notify('inner', 'stale', id);
  host.notify('inner', 'fixture', '');
  message(p.top, other, registration);
  assert.deepEqual(notices, []);
  host.notify('inner', 'fixture', id);
  assert.deepEqual(notices, [{ protocol: hostProtocol, kind: 'command_available',
    frameRuntimeId: 'inner', channelId: 'fixture', requestId: id }]);
  p.top.document.body.insertAdjacentHTML('beforeend', '<input type="password">');
  host.notify('inner', 'fixture', id);
  p.top.document.querySelector('input').remove();
  p.frame.frameElement.remove();
  host.notify('inner', 'fixture', id);
  assert.equal(notices.length, 1);
});

test('nested fullscreen coalesces resize and scroll, restores both layouts and cancels late writes', t => {
  const p = page(t);
  const inner = p.frame.document.body.appendChild(p.frame.document.createElement('iframe'));
  p.frame.frameElement.setAttribute('style', 'width: 65%; border: 1px solid;');
  p.frame.document.body.setAttribute('style', 'overflow: auto;');
  const layers = [p.top, p.frame];
  const elements = layers.flatMap(context => [context.document.documentElement,
    context.document.body, context.document.querySelector('iframe')]);
  const styles = () => elements.map(node => node.getAttribute('style'));
  const original = styles();
  const pending = new Map();
  let next = 0;
  for (const context of layers) {
    context.requestAnimationFrame = callback => { pending.set(++next, callback); return next; };
    context.cancelAnimationFrame = key => pending.delete(key);
    context.eval(script);
  }
  p.frame.postMessage = data => message(p.frame, p.top, data);
  p.top.postMessage = data => message(p.top, p.frame, data);
  inner.contentWindow.postMessage = () => {};
  message(p.frame, inner.contentWindow, registration);
  const execute = action => {
    const result = p.top.__airaMediaVideoFrameHostBridgeV1.execute({ ...registration, action });
    assert.equal(JSON.parse(result).ok, true, action);
  };
  execute('enter_frame_host_presentation');
  const pulse = () => {
    for (const context of layers) {
      context.innerWidth = 900;
      for (let i = 0; i < 200; i++) {
        context.dispatchEvent(new context.Event(i % 2 ? 'scroll' : 'resize'));
      }
    }
    assert.equal(pending.size, 2);
  };
  for (const context of layers) {
    assert.equal(context.document.querySelector('iframe').style.position, 'fixed');
    assert.equal(context.document.querySelectorAll('[data-aira-media-frame-host-backdrop]').length, 1);
  }
  pulse();
  for (const [id, callback] of [...pending]) { pending.delete(id); callback(); }
  assert.equal(inner.style.width, '900px');
  pulse();
  execute('restore_frame_host_presentation');
  assert.deepEqual(styles(), original);
  assert.equal(pending.size, 0);
  for (const context of layers) assert.equal(context.document.querySelector('[data-aira-media-frame-host-backdrop]'), null);
  execute('enter_frame_host_presentation');
  pulse();
  p.top.__airaDisableMediaFrameProbe();
  assert.deepEqual(styles(), original);
  assert.equal(pending.size, 0);
});
