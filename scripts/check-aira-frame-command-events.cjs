// Offline integration of the shipped frame probe and the native command queue.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { test } = require('node:test');
const vm = require('node:vm');
const { JSDOM, VirtualConsole } = require('jsdom');
const ts = require('./lib/deveco-typescript.cjs');
const root = path.resolve(__dirname, '../AiraBrowser/entry/src/main/ets');
const compiled = new Map();

function load(filename, globals) {
  if (!compiled.has(filename)) {
    const code = ts.transpileModule(fs.readFileSync(filename, 'utf8'), {
      compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 }
    }).outputText;
    compiled.set(filename, new vm.Script(code, { filename }));
  }
  const exports = {};
  compiled.get(filename).runInNewContext({ ...globals, exports, $r: key => key, require(name) {
    if (name.endsWith('/AppResourceText')) return { resolveAppResourceText: key => key };
    if (name === '@kit.PerformanceAnalysisKit') return { hilog: globals.hilog };
    if (name === '@kit.ArkWeb') return {};
    return load(path.resolve(path.dirname(filename), name + '.ets'), globals);
  } });
  return exports;
}

// Native timeouts, document timers and asynchronous message delivery share one clock.
function clock() {
  let now = 1700000000000, next = 0;
  const timers = new Map();
  function schedule(callback, delay = 0, interval = 0) {
    timers.set(++next, { callback, due: now + delay, interval });
    return next;
  }
  const cancel = id => timers.delete(id);
  return {
    globals: {
      Date: class extends Date { static now() { return now; } },
      setTimeout: (callback, ms) => schedule(callback, ms), clearTimeout: cancel,
      setInterval: (callback, ms) => schedule(callback, ms, ms), clearInterval: cancel
    },
    async advance(ms = 0) {
      const end = now + ms;
      for (let count = 0; count < 2000; count++) {
        await new Promise(setImmediate);
        const task = [...timers].sort((a, b) => a[1].due - b[1].due)[0];
        if (!task || task[1].due > end) {
          now = end;
          return;
        }
        const [id, timer] = task;
        now = timer.due;
        if (timer.interval) timer.due += timer.interval;
        else timers.delete(id);
        timer.callback();
      }
      assert.fail('unbounded timer loop');
    }
  };
}

const tab = 'test-tab';
const hostProtocol = 'aira.media_frame_host.v1';
function page(t, { depth = 1, privateMode = false } = {}) {
  const { globals, advance } = clock();
  const errors = [], logs = [], reads = [], results = [], notifications = [], executed = [];
  const virtualConsole = new VirtualConsole().on('jsdomError', error => errors.push(error.message));
  const { window: top } = new JSDOM('', {
    url: 'https://player.example.test/', runScripts: 'outside-only', pretendToBeVisual: true, virtualConsole
  });
  t.after(() => { top.close(); assert.deepEqual(errors, []); });
  const windows = [top];
  for (let i = 0; i < depth; i++) {
    const doc = windows[i].document;
    windows.push(doc.body.appendChild(doc.createElement('iframe')).contentWindow);
  }
  const frame = windows.at(-1);
  for (const target of windows.slice(1)) {
    const video = target.document.body.appendChild(target.document.createElement('video'));
    Object.defineProperty(video, 'paused', { value: true, writable: true });
  }

  // jsdom omits MessageEvent.source. Preserve the actual sender at each hop.
  let active;
  function inWindow(target, callback) {
    const previous = active;
    active = target;
    try { return callback(); } finally { active = previous; }
  }
  function deliver(target, source, data) {
    inWindow(target, () => target.dispatchEvent(new target.MessageEvent('message', { source, data })));
  }
  const transport = {
    drop: 0, bodies: [], controller: { async runJavaScript(body) {
      transport.bodies.push(body);
      return inWindow(top, () => top.eval(body));
    } }
  };
  const context = { ...globals, hilog: { info: () => logs.push('info'), warn: () => logs.push('warn') } };
  const { BrowserMediaFrameRuntimeCoordinator } =
    load(path.join(root, 'core/browser/media/BrowserMediaFrameRuntimeCoordinator.ets'), context);
  const { MEDIA_VIDEO_FRAME_COMMAND_KIND_PREFIX: prefix } =
    load(path.join(root, 'features/mediaDiscovery/MediaVideoFrameProbeScript.ets'), context);
  const native = new BrowserMediaFrameRuntimeCoordinator(id => id === tab ? transport.controller : undefined);
  native.beginDocument(tab, privateMode);
  const script = native.buildDocumentStartScriptItem().script;
  const readyByFrame = new Map();
  for (const target of windows) {
    Object.assign(target, globals);
    for (const method of ['setTimeout', 'setInterval']) {
      target[method] = (callback, ms, ...args) => globals[method](() => inWindow(target, () => callback(...args)), ms);
    }
    target.postMessage = data => {
      const source = active;
      const copy = structuredClone(data);
      if (copy.kind === 'command_available') {
        notifications.push({ source, target, data: copy });
        if (transport.drop > 0) { transport.drop--; return; }
      }
      globals.setTimeout(() => deliver(target, source, copy), 0);
    };
    target.recordCommand = name => { executed.push([windows.indexOf(target), name]); return name; };
    target.__airaPageBehaviorNativeBridge = {
      isVideoTakeoverEnabled: () => true,
      onSignal(raw) {
        const signal = JSON.parse(raw);
        if (!signal.channelId || !native.acceptsProbeChannel(tab, signal.channelId)) return;
        if (signal.kind === 'ready' && native.acceptReadyFrame(tab, signal.frameRuntimeId, signal.frameControlKey)) {
          readyByFrame.set(target, signal);
        }
        if (signal.kind === 'frame_ended') native.endReadyFrame(tab, signal.frameRuntimeId);
      }
    };
    target.__airaUserScriptNativeBridge = {
      webVideoReadSystemControl(kind) {
        if (kind.startsWith(prefix)) reads.push(kind);
        return native.readSystemControl(tab, kind);
      },
      webVideoSetSystemControl(raw) {
        const reply = native.setSystemControl(tab, raw);
        results.push(JSON.parse(reply).accepted);
        return reply;
      }
    };
    inWindow(target, () => target.eval(script));
  }
  function mediaEvent(kind, target = frame) {
    const video = target.document.querySelector('video');
    video.paused = kind === 'pause';
    inWindow(target, () => video.dispatchEvent(new target.Event(kind)));
  }
  return { top, frame, native, transport, reads, executed, results, logs, notifications, advance, deliver, prefix,
    async play(target = frame) {
      mediaEvent('playing', target);
      await advance();
      const ready = readyByFrame.get(target);
      assert.ok(ready && native.hasReadyFrame(tab, ready.frameRuntimeId), 'video handshake failed');
      return ready;
    },
    mediaEvent,
    disable() { inWindow(top, () => top.__airaDisableMediaFrameProbe()); },
    send(name, target = frame) {
      return native.executeFrameCommand({ tabId: tab, frameRuntimeId: readyByFrame.get(target).frameRuntimeId,
        action: 'test', script: 'recordCommand(' + JSON.stringify(name) + ')' });
    }
  };
}

test('idle, playing and paused frames never poll for commands', async t => {
  const p = page(t);
  await p.advance(60000);
  assert.equal(p.reads.length, 0);
  await p.play();
  for (let second = 0; second < 60; second++) {
    p.mediaEvent('timeupdate');
    await p.advance(1000);
  }
  assert.equal(p.reads.length, 0);
  const [result] = await Promise.all([p.send('first'), p.advance(5000)]);
  assert.equal(result, 'first');
  p.mediaEvent('pause');
  await p.advance(60000);
  assert.equal(p.reads.length, 1);
  const [paused] = await Promise.all([p.send('paused'), p.advance(60000)]);
  assert.equal(paused, 'paused');
  assert.equal(p.reads.length, 2);
  assert.deepEqual(p.executed, [[1, 'first'], [1, 'paused']]);
});

test('private nested playback routes each queued command once through both parents without logging', async t => {
  const p = page(t, { depth: 2, privateMode: true });
  const { frameRuntimeId, frameControlKey, channelId } = await p.play();
  const commands = ['first', 'second', 'third'];
  const response = Promise.all(commands.map(name => p.send(name)));
  const [values] = await Promise.all([response, p.advance(60000)]);
  assert.deepEqual(values, commands);
  assert.deepEqual(p.executed, commands.map(name => [2, name]));
  assert.deepEqual(p.results, [true, true, true]);
  assert.deepEqual(p.logs, []);
  assert.equal(p.transport.bodies.length, commands.length);
  assert.ok(p.transport.bodies.every(body => !body.includes('recordCommand') && !body.includes(frameControlKey)));
  assert.equal(p.notifications.length, commands.length * 2);
  const ids = new Set();
  for (const [index, { source, target, data }] of p.notifications.entries()) {
    assert.ok(source === target.parent);
    assert.ok(target === (index % 2 ? p.frame : p.frame.parent));
    const { requestId } = data;
    assert.deepEqual(data, { protocol: hostProtocol, kind: 'command_available', frameRuntimeId, channelId, requestId });
    assert.ok(typeof requestId === 'string' && requestId.length > 0);
    if (index % 2) assert.equal(requestId, p.notifications[index - 1].data.requestId);
    ids.add(requestId);
  }
  assert.equal(ids.size, commands.length);
  assert.deepEqual(p.reads, [...ids].map(id => p.prefix + frameControlKey + ':' + id));
});

test('a playing parent handles its own controls and relays only its child\'s controls', async t => {
  const p = page(t, { depth: 2 });
  const parent = p.frame.parent;
  const outer = await p.play(parent);
  const inner = await p.play();
  assert.notEqual(outer.frameRuntimeId, inner.frameRuntimeId);
  const commands = [p.send('inner'), p.send('outer', parent), p.send('inner again')];
  await Promise.all([...commands, p.advance(60000)]);
  assert.deepEqual(p.executed, [[2, 'inner'], [1, 'outer'], [2, 'inner again']]);
  assert.equal(p.notifications.length, 5);
  assert.equal(p.reads.length, 3);
  assert.ok(p.reads.every((kind, i) => kind.startsWith(p.prefix + (i === 1 ? outer : inner).frameControlKey + ':')));
});

test('a lost notice is retried until the first read and never runs twice', async t => {
  const p = page(t);
  await p.play();
  p.transport.drop = 1;
  const result = p.send('recover');
  await p.advance();
  assert.equal(p.notifications.length, 1);
  assert.equal(p.reads.length, 0);
  const [value] = await Promise.all([result, p.advance(60000)]);
  assert.equal(value, 'recover');
  assert.equal(p.notifications.length, 2);
  assert.deepEqual(p.notifications[1].data, p.notifications[0].data);
  assert.equal(p.reads.length, 1);
  p.deliver(p.frame, p.top, p.notifications[0].data);
  await p.advance(60000);
  assert.equal(p.reads.length, 1);
  assert.deepEqual(p.executed, [[1, 'recover']]);
  assert.deepEqual(p.results, [true]);
});

test('a read consumes the command and ends retries even while the result is in transit', async t => {
  const p = page(t);
  await p.play();
  const bridge = p.frame.__airaUserScriptNativeBridge;
  const complete = bridge.webVideoSetSystemControl;
  let held;
  bridge.webVideoSetSystemControl = raw => { held = raw; return '{}'; };
  const result = p.send('once');
  await p.advance(2000);
  assert.equal(typeof held, 'string');
  assert.equal(p.transport.bodies.length, 1);
  assert.equal(p.reads.length, 1);
  assert.equal(p.native.readSystemControl(tab, p.reads[0]), '{}');
  complete(held);
  complete(held);
  assert.equal(await result, 'once');
  assert.deepEqual(p.results, [true, false]);
  assert.deepEqual(p.executed, [[1, 'once']]);
});

test('a sign-in form appearing during delivery prevents even a valid command read', async t => {
  const p = page(t);
  await p.play();
  p.transport.drop = 1;
  const expired = assert.rejects(p.send('restricted'), /frame_command_timeout/);
  await p.advance();
  const doc = p.frame.document;
  doc.body.appendChild(doc.createElement('input')).type = 'password';
  p.deliver(p.frame, p.top, p.notifications[0].data);
  await Promise.all([expired, p.advance(60000)]);
  assert.equal(p.reads.length, 0);
  assert.deepEqual(p.executed, []);
});

test('only the immediate parent can wake a child and only the native queue supplies code', async t => {
  const p = page(t, { depth: 2 });
  const { frameControlKey } = await p.play();
  p.transport.drop = 1;
  const result = p.send('native');
  await p.advance();
  const { data } = p.notifications[0];
  const parent = p.frame.parent;
  p.deliver(p.frame, p.top, data);
  p.deliver(p.frame, p.frame, data);
  for (const extra of [{ script: 'recordCommand("page")' }, { frameControlKey }, { action: 'test' },
    { protocol: 'other' }, { channelId: 'stale' }, { frameRuntimeId: 'unknown' }, { requestId: '' }]) {
    p.deliver(p.frame, parent, { ...data, ...extra });
  }
  assert.equal(p.reads.length, 0);
  assert.deepEqual(p.executed, []);
  const oldRead = p.prefix + frameControlKey;
  assert.equal(p.native.readSystemControl(tab, oldRead), '{}');
  assert.equal(p.native.readSystemControl(tab, oldRead + ':unknown'), '{}');
  assert.equal(p.native.readSystemControl(tab, p.prefix + 'wrong:' + data.requestId), '{}');
  const spoof = { ...data, protocol: 'aira.media_frame_command.v1', frameControlKey, action: 'test', result: 'page' };
  assert.equal(JSON.parse(p.native.setSystemControl(tab, JSON.stringify(spoof))).accepted, false);
  p.deliver(p.frame, parent, data);
  p.deliver(p.frame, parent, data);
  const [value] = await Promise.all([result, p.advance(60000)]);
  assert.equal(value, 'native');
  assert.deepEqual(p.executed, [[2, 'native']]);
  assert.deepEqual(p.results, [true]);
});

test('unreachable frames time out after bounded retries and a late notice cannot consume the next command', async t => {
  const p = page(t);
  await p.play();
  p.transport.drop = Infinity;
  const timeout = assert.rejects(p.send('lost'), /frame_command_timeout/);
  await Promise.all([timeout, p.advance(60000)]);
  assert.equal(p.notifications.length, 4);
  assert.equal(p.reads.length, 0);
  const result = p.send('next');
  await p.advance();
  p.deliver(p.frame, p.top, p.notifications[0].data);
  assert.deepEqual(p.executed, []);
  p.transport.drop = 0;
  const [value] = await Promise.all([result, p.advance(60000)]);
  assert.equal(value, 'next');
  assert.deepEqual(p.executed, [[1, 'next']]);
});

test('an idle ready frame cannot dispatch into a replacement controller before the next navigation', async t => {
  const p = page(t);
  await p.play();
  p.transport.controller = { ...p.transport.controller };
  const refused = assert.rejects(p.send('obsolete'), /frame_controller_changed/);
  await Promise.all([refused, p.advance(60000)]);
  assert.equal(p.transport.bodies.length, 0);
  assert.equal(p.reads.length, 0);
  assert.deepEqual(p.executed, []);
});

for (const [reason, invalidate] of [
  ['document_changed', p => p.native.beginDocument(tab, false)],
  ['tab_cleared', p => p.native.clearTab(tab)],
  ['frame_ended', p => p.frame.dispatchEvent(new p.frame.PageTransitionEvent('pagehide'))],
  ['frame_controller_changed', p => { p.transport.controller = { ...p.transport.controller }; }]
]) {
  test(reason + ' cancels pending and queued work including delayed deliveries', async t => {
    const p = page(t);
    await p.play();
    p.transport.drop = 1;
    const pending = assert.rejects(p.send('pending'), new RegExp(reason));
    const queued = assert.rejects(p.send('queued'), new RegExp(reason));
    await p.advance();
    assert.equal(p.notifications.length, 1);
    invalidate(p);
    p.deliver(p.frame, p.top, p.notifications[0].data);
    await Promise.all([pending, queued, p.advance(60000)]);
    assert.deepEqual(p.executed, []);
    assert.equal(p.transport.bodies.length, 1);
  });
}

test('disabling takeover shuts down the full frame chain and prevents late command reads', async t => {
  const p = page(t, { depth: 2 });
  await p.play();
  p.transport.drop = 1;
  const pending = assert.rejects(p.send('stopped'), /tab_cleared/);
  await p.advance();
  p.disable();
  p.native.clearTab(tab);
  await p.advance();
  assert.ok([p.top, p.frame.parent, p.frame].every(frame => frame.__airaVideoTakeoverDisabled === true));
  assert.equal(typeof p.top.__airaMediaVideoFrameHostBridgeV1, 'undefined');
  p.deliver(p.frame, p.frame.parent, p.notifications[0].data);
  await Promise.all([pending, p.advance(60000)]);
  assert.equal(p.reads.length, 0);
  assert.deepEqual(p.executed, []);
});

async function playerFixture(t) {
  const p = page(t, { depth: 2 });
  const { WebVideoPresentationService } = load(path.join(root, 'services/video/WebVideoPresentationService.ets'), {});
  const player = new WebVideoPresentationService(p.native);
  const video = p.frame.document.querySelector('video');
  let layoutReads = 0;
  function prepare(video) {
    Object.defineProperties(video, {
      currentSrc: { value: 'https://media.example.test/fixture.mp4' },
      duration: { value: 120 }, readyState: { value: 4 }, videoWidth: { value: 640 }, videoHeight: { value: 360 }
    });
    // jsdom does not lay out video elements. Reflect the production player's
    // inline placement so its geometry checks can evaluate the applied styles.
    video.getBoundingClientRect = () => {
      layoutReads++;
      return new p.frame.DOMRect(
        parseFloat(video.style.left) || 0, parseFloat(video.style.top) || 0,
        parseFloat(video.style.width) || 640, parseFloat(video.style.height) || 360);
    };
    video.pause = () => p.mediaEvent('pause');
    video.play = () => { p.mediaEvent('playing'); return Promise.resolve(); };
  }
  prepare(video);
  const { frameRuntimeId } = await p.play();
  const target = { tabId: tab, frameRuntimeId, runtimeId: video.__airaPageBehaviorVideoRuntimeId,
    transport: 'frame_proxy', elementId: '', source: video.currentSrc };
  assert.ok(target.runtimeId);
  async function run(action, value) {
    const pending = player.executeLiveCommand(p.transport.controller, target, { action, value });
    await p.advance();
    const result = await pending;
    assert.ok(result.ok, action + ' failed: ' + result.reason);
    return result;
  }
  return { p, video, run, prepare, reads: () => layoutReads };
}

test('production player controls target the nested video and restore fullscreen without polling', async t => {
  const { p, run, reads } = await playerFixture(t);
  const layers = [p.top.document.querySelector('iframe'), p.frame.frameElement];
  await run('read_state');
  await run('enter_live_presentation');
  for (const layer of layers) assert.equal(layer.style.position, 'fixed');
  await p.advance(1000);
  const playing = reads();
  await p.advance(10000);
  assert.equal(reads(), playing, 'stable playback must stop layout checks');
  assert.equal((await run('pause')).paused, true);
  await p.advance(1000);
  const paused = reads();
  await p.advance(10000);
  assert.equal(reads(), paused, 'paused fullscreen must also be idle');
  assert.equal((await run('seek', 42)).currentTime, 42);
  assert.equal((await run('rate', 1.5)).playbackRate, 1.5);
  assert.equal((await run('play')).paused, false);
  await run('restore_presentation');
  for (const layer of layers) assert.equal(layer.getAttribute('style'), null);
  await p.advance(60000);
  assert.equal(p.reads.length, 7);
  assert.deepEqual(p.results, Array(7).fill(true));
});

test('a delayed player replacement recovers playback progress and returns to idle', async t => {
  const { p, video, run, prepare, reads } = await playerFixture(t);
  await run('enter_live_presentation');
  await p.advance(1000);
  video.currentTime = 39;
  video.playbackRate = 1.5;
  p.mediaEvent('timeupdate');
  const id = video.__airaPageBehaviorVideoRuntimeId;
  video.remove();
  await p.advance(250);
  const next = p.frame.document.createElement('video');
  Object.defineProperty(next, 'paused', { value: true, writable: true });
  p.frame.document.body.appendChild(next);
  await p.advance(250); // Present, but not ready to play yet.
  prepare(next);
  await p.advance(1000);
  assert.equal(next.__airaPageBehaviorVideoRuntimeId, id);
  assert.equal(next.currentTime, 39);
  assert.equal(next.playbackRate, 1.5);
  assert.equal(next.paused, false);
  const last = reads();
  await p.advance(10000);
  assert.equal(reads(), last);
  await run('restore_presentation');
  assert.equal(next.style.position, '');
});

test('unexpected playback interruptions recover with bounded retries and respect explicit pause', async t => {
  const { p, video, run } = await playerFixture(t);
  await run('enter_live_presentation');
  await p.advance(1000);
  let attempts = 0;
  const resume = video.play;
  video.play = () => ++attempts === 1 ? Promise.reject(new Error('transient')) : resume();
  p.mediaEvent('pause');
  await p.advance(2000);
  assert.equal(attempts, 2);
  assert.equal(video.paused, false);
  await run('pause');
  await p.advance(10000);
  assert.equal(attempts, 2);
  assert.equal(video.paused, true);
  video.play = resume;
  await run('play');
  await p.advance(1000);
  attempts = 0;
  video.play = () => { attempts++; return Promise.reject(new Error('unavailable')); };
  p.mediaEvent('pause');
  await p.advance(20000);
  assert.equal(attempts, 8);
  await run('restore_presentation');
  await p.advance(10000);
  assert.equal(attempts, 8);
});

test('replacement recovery sleeps at its limit and wakes on a new playable video', async t => {
  const { p, video, run, prepare } = await playerFixture(t);
  await run('enter_live_presentation');
  const state = video.__airaVideoAssistantLivePresentation;
  const id = video.__airaPageBehaviorVideoRuntimeId;
  video.remove();
  await p.advance(10000);
  assert.equal(state.watchdogTimer, -1);
  assert.equal(state.watchdogRecoveryFailures, 40);
  const next = p.frame.document.createElement('video');
  Object.defineProperty(next, 'paused', { value: true, writable: true });
  p.frame.document.body.appendChild(next);
  prepare(next);
  next.dispatchEvent(new p.frame.Event('canplay'));
  await p.advance(1000);
  assert.equal(next.__airaPageBehaviorVideoRuntimeId, id);
  assert.equal(state.watchdogTimer, -1);
  await run('restore_presentation');
});
