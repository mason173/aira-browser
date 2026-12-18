'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const { test } = require('node:test');
const ts = require('./lib/deveco-typescript.cjs');
const root = path.resolve(__dirname, '../AiraBrowser/entry/src/main/ets');
const idle = () => new Promise(resolve => setImmediate(resolve));
const inert = new Proxy({}, { get: () => class {} });
const compiled = new Map();

function load(file, modules = {}) {
  if (!compiled.has(file)) {
    const src = fs.readFileSync(path.join(root, file + '.ets'), 'utf8');
    compiled.set(file, ts.transpileModule(src, {
      compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 }
    }).outputText);
  }
  const exports = {};
  vm.runInNewContext(compiled.get(file), { exports, $r: name => name, require: id => {
    if (id.endsWith('/WebDocumentInjectionPolicy')) return load('services/web/WebDocumentInjectionPolicy');
    if (id.endsWith('/AiraSystemHttpRequest')) return load('services/network/AiraSystemHttpRequest', modules);
    return modules[id] ?? inert;
  } }, { filename: file });
  return exports;
}

function pending() {
  let resolve, reject;
  const promise = new Promise((yes, no) => { resolve = yes; reject = no; });
  return { promise, resolve, reject };
}

function mediaRuntime(limit = load('common/config/BuildVariantFlags').AIRA_LIMIT_MEDIA_VALIDATION) {
  const gateModule = load('services/network/AiraHttpRequestGate', {
    '../../common/config/BuildVariantFlags': { AIRA_LIMIT_MEDIA_VALIDATION: limit }
  });
  const { BrowserMediaDiscoveryCoordinator } = load('core/browser/media/BrowserMediaDiscoveryCoordinator', {
    '../../../common/config/BuildVariantFlags': { AIRA_MEDIA_DISCOVERY_ENABLED: true, AIRA_VIDEO_TAKEOVER_ENABLED: true },
    '../../../services/media/MediaProbePolicyService': load('services/media/MediaProbePolicyService', {
      '../../features/mediaDiscovery/MediaDocumentPolicyScript': load('features/mediaDiscovery/MediaDocumentPolicyScript')
    }),
    '../../../services/network/AiraHttpRequestGate': gateModule
  });
  const gate = gateModule.sharedAiraHttpRequestGate;
  function window() {
    const { BrowserMediaEvidenceCoordinator } = load('core/browser/media/BrowserMediaEvidenceCoordinator');
    const evidence = new BrowserMediaEvidenceCoordinator();
    const coordinator = new BrowserMediaDiscoveryCoordinator({}, {}, evidence, { getCurrentResolution() {} });
    const calls = [];
    let tab = 'video';
    const host = { isActiveTab: id => id === tab, resolveActiveTabId: () => tab,
      resolvePageUrlForTab: id => 'https://example.invalid/' + id, resolvePrivacyModeForTab: () => 'regular',
      buildRuntimeContext: () => ({ fullAppServiceMode: true, mediaResourcesPanelOpen: true, webPageVisible: true }) };
    coordinator.refreshMediaDiscoverySurface = coordinator.requestMediaDiscoverySurfaceRefresh = () => {};
    evidence.mediaEvidenceGraph.closeTab = () => {};
    coordinator.validationService = {
      shouldValidate: () => true, buildFingerprint: item => item.id,
      validate(item) {
        const response = pending();
        calls.push({ id: item.id, complete: () => response.resolve({ candidateId: item.id }) });
        return response.promise;
      }
    };
    function page(tabId, count) {
      const items = Array.from({ length: count }, (_, i) => ({
        id: tabId + '-' + i, tabId, family: 'video', kind: 'mp4', url: 'https://example.invalid/' + i + '.mp4'
      }));
      const started = new Set(), results = [];
      let epoch = 0, closed = false;
      evidence.mediaEvidenceIngressByTab.set(tabId, {
        currentScope: () => ({ routeEpochId: epoch }),
        advanceRouteEpoch: () => ({ routeEpochId: ++epoch }),
        compatibilityReader: () => ({ listValidationTargets: () => items.filter(item => !started.has(item.id)) }),
        markValidationInProgress(scope, id) {
          if (closed || scope.routeEpochId !== epoch || started.has(id)) return false;
          started.add(id);
          return true;
        },
        applyValidationResult(scope, result) {
          if (closed || scope.routeEpochId !== epoch) return false;
          results.push(result.candidateId);
          return true;
        },
        close() { closed = true; }
      });
      return results;
    }
    return { calls, page, coordinator, evidence, discover() {
      coordinator.resourceDomScanState = { tabId: tab, pageUrl: host.resolvePageUrlForTab(tab), documentAllowed: true, deep: true, inProgress: false };
      coordinator.scheduleValidationForTab(tab, host);
    },
      select(id) { tab = id; coordinator.setVisibleValidationTab(id, host); } };
  }
  return { gate, window };
}

test('eight eligible video URLs start two native HTTP requests, or eight in the control cohort', async () => {
  for (const [limit, expected] of [[undefined, 2], [false, 8]]) {
    const { window } = mediaRuntime(limit);
    const w = window(), network = [];
    const http = { RequestMethod: { GET: 'GET' }, HttpDataType: { ARRAY_BUFFER: 1 }, createHttp: () => ({
      request() { const result = pending(); network.push(result); return result.promise; }, destroy() {}
    }) };
    const { MediaCandidateHttpProbeService } = load('services/media/MediaCandidateHttpProbeService', {
      '@kit.NetworkKit': { http }
    });
    const { MediaCandidateValidationService } = load('services/media/MediaCandidateValidationService', {
      './MediaCandidateValidationFingerprintService': load('services/media/MediaCandidateValidationFingerprintService')
    });
    const cookies = { putCookieHeaderIfAbsent() {} };
    w.coordinator.validationService = new MediaCandidateValidationService({}, new MediaCandidateHttpProbeService(cookies), cookies);
    w.page('video', 8); w.discover(); await idle();
    assert.equal(network.length, expected);
    w.coordinator.clearTab('video');
    network.forEach(result => result.reject(Error('offline fixture')));
    await idle();
    assert.equal(network.length, expected);
  }
});

test('two windows share two concurrent deep-scan validations; a manual request has its own slot', async () => {
  const { gate, window } = mediaRuntime();
  const a = window(), b = window();
  a.page('video', 8); b.page('video', 8);
  a.discover(); b.discover(); a.discover();
  await idle();
  assert.equal(a.calls.length + b.calls.length, 2);
  assert.equal(gate.pendingCount(), 14);
  let manualRan = false;
  await gate.run('user', 'interactive', async () => { manualRan = true; });
  assert.equal(manualRan, true);
  a.coordinator.clearTab('video');
  assert.equal(gate.pendingCount(), 8, 'closing one window’s tab must preserve the other window’s queue');
  a.calls.forEach(call => call.complete());
  await idle();
  assert.equal(b.calls.length, 2);
  for (let i = 0; i < 8; i++) {
    b.calls[i].complete();
    await idle();
    assert.ok(gate.inFlightCount('media_validation') <= 2);
  }
  assert.equal(gate.hasInFlightWork(), false);
});

test('switching tabs drops waiting work until the next resource panel scan', async () => {
  const { gate, window } = mediaRuntime();
  const w = window();
  const results = w.page('video', 4);
  w.page('other', 1);
  w.discover(); await idle(); w.select('other');
  assert.equal(gate.pendingCount(), 0);
  w.discover();
  assert.equal(gate.pendingCount(), 1);
  w.calls.slice(0, 2).forEach(call => call.complete());
  await idle();
  assert.deepEqual(w.calls.map(call => call.id), ['video-0', 'video-1', 'other-0']);
  w.select('video'); w.calls[2].complete(); await idle();
  assert.equal(w.calls.length, 3);
  w.discover(); await idle();
  assert.deepEqual(w.calls.slice(3).map(call => call.id), ['video-2', 'video-3']);
  w.calls.slice(3).forEach(call => call.complete()); await idle();
  assert.equal(results.length, 4);
});

for (const transition of ['navigation', 'SPA route']) {
  test(transition + ' invalidates queued and already-granted work before the network callback', async () => {
    const { gate, window } = mediaRuntime();
    const w = window();
    w.page('video', 8); w.discover();
    if (transition === 'navigation') w.coordinator.clearTabForNavigation('video');
    else w.evidence.advanceSemanticEvidenceRoute({ capture: w.evidence.captureSemanticEvidence('video'),
      transitionKey: 'next', pageUrl: '', pageTitle: '', observedAt: 1 });
    assert.equal(gate.pendingCount(), 0);
    await idle();
    assert.equal(w.calls.length, 0);
    assert.equal(gate.hasInFlightWork(), false);
  });
}

test('background cancellation leaves queued candidates eligible; control build only changes the ceiling', async () => {
  for (const limit of [true, false]) {
    const { gate, window } = mediaRuntime(limit);
    const w = window();
    w.page('video', 8); w.discover(); gate.suspendBackgroundWork(); gate.resumeBackgroundWork();
    await idle();
    assert.equal(w.calls.length, 0);
    w.discover(); await idle();
    assert.equal(w.calls.length, limit ? 2 : 8);
    w.coordinator.clearTab('video');
    w.calls.forEach(call => call.complete()); await idle();
    assert.equal(gate.hasInFlightWork(), false);
  }
});

function xhrFixture(throwOnStart = false) {
  const handles = [], events = [], cookies = [];
  const http = {
    HttpDataType: { STRING: 0 }, RequestMethod: { GET: 'GET' },
    createHttp() {
      const result = pending();
      const handle = { result, releases: 0, destroy() { this.releases++; },
        request() { if (throwOnStart) throw Error('start failed'); return result.promise; } };
      handles.push(handle);
      return handle;
    }
  };
  const { UserScriptNativeXmlHttpRequestService } = load('services/userscripts/UserScriptNativeXmlHttpRequestService', {
    '@kit.NetworkKit': { http }, '@kit.ArkTS': { util: { Base64Helper: class {}, TextDecoder: { create: () => ({}) } } },
    '@kit.ArkWeb': { webview: { WebCookieManager: { configCookieSync: (...args) => cookies.push(args), saveCookieSync() {} } } }
  });
  const service = new UserScriptNativeXmlHttpRequestService();
  const controller = { runJavaScript(script) { events.push(script); return Promise.resolve(''); } };
  function start(source = controller) {
    service.request(JSON.stringify({ id: 'same', url: 'https://example.invalid/', anonymous: true }), source);
  }
  return { handles, events, cookies, start, abort: () => service.abort('same', controller) };
}
const response = { result: 'ok', responseCode: 200, cookies: 'a=b' };

for (const outcome of ['response', 'timeout']) {
  test('script abort followed by ' + outcome + ' releases only after settlement without affecting a reused ID', async () => {
    const f = xhrFixture();
    f.start(); f.abort(); f.abort(); f.start();
    assert.equal(f.handles[0].releases, 0);
    if (outcome === 'response') f.handles[0].result.resolve(response);
    else f.handles[0].result.reject(Object.assign(Error('timeout'), { code: 2300028 }));
    await idle();
    assert.deepEqual(f.handles.map(h => h.releases), [1, 0]);
    assert.equal(f.events.length, 0); assert.equal(f.cookies.length, 0);
    f.handles[1].result.resolve(response); await idle(); f.abort();
    assert.deepEqual(f.handles.map(h => h.releases), [1, 1]);
    assert.equal(f.cookies.length, 1); assert.equal(f.events.length, 1);
    assert.match(f.events[0], /"type":"load"/);
  });
}

test('synchronous request failure emits one error and releases the handle once', async () => {
  const f = xhrFixture(true);
  f.start(); await idle(); f.abort();
  assert.equal(f.handles[0].releases, 1); assert.equal(f.events.length, 1);
  assert.match(f.events[0], /"type":"error"/);
});

test('the same script running in two tabs owns independent requests with the same ID', async () => {
  const f = xhrFixture(), otherEvents = [];
  f.start();
  f.start({ runJavaScript(script) { otherEvents.push(script); return Promise.resolve(''); } });
  f.abort();
  f.handles.forEach(handle => handle.result.resolve(response));
  await idle();
  assert.deepEqual(f.handles.map(handle => handle.releases), [1, 1]);
  assert.equal(f.events.length, 0); assert.equal(otherEvents.length, 1);
});

test('HTTP crash trace correlates foreground transitions and early release without request data', async () => {
  const result = pending(), rows = [];
  let destroys = 0;
  const response = { result: 'private body' };
  const trace = load('services/network/AiraSystemHttpRequest', {
    '@kit.NetworkKit': { http: { createHttp: () => ({
      request: () => result.promise, destroy() { destroys++; }
    }) } }
  });
  trace.installAiraHttpTrace((...row) => rows.push(row), () => {});
  trace.markAiraHttpVisibility(true);
  const handle = new trace.AiraSystemHttpRequest('media_probe');
  const pendingResponse = handle.request('https://private.example/secret', { header: { Cookie: 'private cookie' } });
  trace.markAiraHttpVisibility(false);
  trace.markAiraHttpVisibility(false);
  handle.markAbandoned();
  handle.destroy();
  handle.destroy();
  assert.equal(destroys, 0);
  trace.markAiraHttpVisibility(true);
  result.resolve(response);
  assert.equal(await pendingResponse, response);
  handle.destroy();
  assert.equal(destroys, 1);
  assert.deepEqual(rows, [
    [0, 'process', 'init', 0], [0, 'process', 'foreground', 0],
    [1, 'media_probe', 'start', 1], [0, 'process', 'background', 1],
    [1, 'media_probe', 'still_active', 1], [1, 'media_probe', 'abandon', 1],
    [1, 'media_probe', 'defer_release', 1], [0, 'process', 'foreground', 1],
    [1, 'media_probe', 'still_active', 1], [1, 'media_probe', 'ok', 0], [1, 'media_probe', 'release', 0]
  ]);
});

test('a failed trace sink or deferred cleanup preserves the native rejection and independent request IDs', async () => {
  const result = pending(), rows = [];
  let destroys = 0;
  const trace = load('services/network/AiraSystemHttpRequest', {
    '@kit.NetworkKit': { http: { createHttp: () => ({
      request: () => result.promise, destroy() { destroys++; throw Error('cleanup'); }
    }) } }
  });
  trace.installAiraHttpTrace((...row) => { rows.push(row); if (row[2] === 'error') throw Error('sink'); }, () => {});
  const first = new trace.AiraSystemHttpRequest('site_icon');
  const second = new trace.AiraSystemHttpRequest('script_xhr');
  const a = first.request('a', {}), b = second.request('b', {});
  first.destroy();
  second.destroy();
  const reason = Error('native timeout');
  result.reject(reason);
  const outcomes = await Promise.allSettled([a, b]);
  assert.ok(outcomes.every(item => item.status === 'rejected' && item.reason === reason));
  assert.equal(destroys, 2);
  assert.deepEqual(rows.filter(row => row[2] === 'start').map(row => [row[0], row[3]]), [[1, 1], [2, 2]]);
  assert.equal(rows.find(row => row[2] === 'error')[3], 1);
});

test('production system HTTP handles are created through the traced owner', () => {
  const owner = path.join(root, 'services/network/AiraSystemHttpRequest.ets');
  const bypasses = [];
  function visit(dir) {
    for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
      const file = path.join(dir, entry.name);
      if (entry.isDirectory()) { visit(file); continue; }
      if (file === owner || !file.endsWith('.ets')) continue;
      const text = fs.readFileSync(file, 'utf8');
      if (!text.includes('createHttp')) continue;
      const source = ts.createSourceFile(file, text, ts.ScriptTarget.Latest, false, ts.ScriptKind.TS);
      function check(node) {
        if (ts.isCallExpression(node) && ts.isPropertyAccessExpression(node.expression) &&
            node.expression.name.text === 'createHttp') bypasses.push(file);
        ts.forEachChild(node, check);
      }
      check(source);
    }
  }
  visit(root);
  assert.deepEqual(bypasses, []);
});

test('entering a private session clears previous rows and suppresses queued completions across windows', async () => {
  const result = pending(), rows = [];
  let clears = 0, released = 0;
  const trace = load('services/network/AiraSystemHttpRequest', {
    '@kit.NetworkKit': { http: { createHttp: () => ({
      request: () => result.promise, destroy() { released++; }
    }) } }
  });
  const clear = () => { clears++; rows.length = 0; };
  const sink = (...row) => rows.push(row);
  trace.installAiraHttpTrace(sink, clear);
  const before = new trace.AiraSystemHttpRequest('media_probe');
  const existing = before.request('first', {});
  assert.ok(rows.length > 0);
  const { TabManager } = load('core/tabs/TabManager', {
    '../../common/models/BrowserModels': load('common/models/BrowserModels')
  });
  const tabs = new TabManager('aira://home', 'other-window', trace.suppressAiraHttpTraceForProcess);
  tabs.createHomeTab('normal');
  assert.equal(clears, 0);
  tabs.createHomeTab('private', Date.now(), { privacyMode: 'private' });
  tabs.createHomeTab('private-again', Date.now(), { privacyMode: 'private' });
  assert.equal(clears, 1);
  trace.installAiraHttpTrace(sink, clear);
  trace.markAiraHttpVisibility(true);
  const after = new trace.AiraSystemHttpRequest('media_manifest');
  const later = after.request('second', {});
  result.resolve({ responseCode: 200 });
  await Promise.all([existing, later]);
  before.destroy();
  after.destroy();
  assert.deepEqual(rows, []);
  assert.equal(released, 2);
});

test('crash report reader orders wrapped rows and rejects a mismatched process', () => {
  const { inspectHttpCrash } = require('./inspect-aira-http-crash.cjs');
  const report = 'Pid:22\nMergeLog:\nAIRA_HTTP_TRACE v1 pid=22 | fields\n' +
    '130 1200 4 media_probe start 1\n128 1100 3 script_xhr ok 0\n129 1110 3 script_xhr release 0\n';
  const result = inspectHttpCrash(report);
  assert.ok(result.indexOf('#128 ') < result.indexOf('#130 '));
  assert.match(result, /1 笔系统 HTTP 请求在途/);
  assert.match(result, /#4 media_probe。/);
  assert.match(result, /较早的事件已被覆盖/);
  assert.match(inspectHttpCrash(report.replace('Pid:22', 'Pid:33')), /PID 不同/);
  assert.match(inspectHttpCrash('Reason:SIGSEGV'), /没有 AIRA_HTTP_TRACE/);
});

test('foreground icon lookups across windows share two slots and leave cancelled domains retryable', async () => {
  const gate = load('services/network/AiraHttpRequestGate');
  const calls = [];
  const http = { RequestMethod: { GET: 'GET' }, HttpDataType: { STRING: 0, ARRAY_BUFFER: 1 },
    createHttp() {
      return { request(url, options) {
        const reply = pending();
        calls.push({ url, options, reply });
        return reply.promise;
      }, destroy() {} };
    } };
  const { SiteIconService } = load('services/siteicons/SiteIconService', {
    '../network/AiraHttpRequestGate': gate, '@kit.NetworkKit': { http }, '@ohos.net.http': { default: http }
  });
  const windows = [new SiteIconService(), new SiteIconService()];
  for (const w of windows) {
    w.extractDomainFromUrl = url => new URL(url).hostname;
    w.shouldProbeRemoteFavicon = () => true;
    w.resolveCachedIcon = async () => undefined;
    w.toNavigableUrl = url => url;
    w.discoveryService = { buildFallbackCandidates: () => [], discoverFromDocument: () => ({ iconCandidates: [], manifestUrls: [] }) };
    w.resolutionPolicyService = { rankCandidates: items => items };
  }
  const urls = Array.from({ length: 8 }, (_, n) => 'https://icon-' + n + '.invalid/');
  const lookups = urls.map((url, i) => windows[i % 2].resolve(url));
  await idle();
  const pageIcon = windows[1].ingestPageCandidates(urls[0], []);
  assert.equal(calls.length, 2);
  assert.equal(gate.sharedAiraHttpRequestGate.pendingCount(), 7);
  assert.equal(calls[0].options.maxLimit, 512 * 1024);
  gate.sharedAiraHttpRequestGate.suspendBackgroundWork();
  gate.sharedAiraHttpRequestGate.resumeBackgroundWork();
  calls.forEach(call => call.reply.resolve({ responseCode: 200, result: '' }));
  await Promise.all([...lookups, pageIcon]);
  assert.equal(calls.length, 2);
  assert.equal(SiteIconService.sharedFailedDomains.length, 0);
  const retry = windows[0].resolve(urls[0]);
  await idle();
  assert.equal(calls.length, 3);
  calls[2].reply.resolve({ responseCode: 200, result: '' });
  await retry;
  gate.sharedAiraHttpRequestGate.suspendBackgroundWork();
  const manual = windows[1].refresh(urls[1]);
  await idle();
  assert.equal(calls.length, 4);
  calls[3].reply.resolve({ responseCode: 200, result: '' });
  await manual;
});

test('crash reader selects the faulting session after restarts and excludes later events despite PID reuse', () => {
  const { inspectHttpCrash } = require('./inspect-aira-http-crash.cjs');
  const report = 'Pid:22\nTimestamp:2026-12-05 10:00:05.000\nMergeLog:\n' +
    'AIRA_HTTP_TRACE v2 pid=22 start_ms=1796436000000 tz=+0800 | fields\n' +
    '1 1796436002000 1 site_icon start 1\n2 1796436006000 1 site_icon ok 0\n' +
    'AIRA_HTTP_TRACE v2 pid=22 start_ms=1796436010000 tz=+0800 | fields\n1 1796436010000 1 update start 1\n';
  const result = inspectHttpCrash(report);
  assert.match(result, /#1 site_icon/);
  assert.doesNotMatch(result, /site_icon  ok|update/);
});

test('native journal survives process death and two relaunches with or without a system report', t => {
  const { execFileSync, spawnSync } = require('node:child_process');
  const dir = fs.mkdtempSync(path.join(require('node:os').tmpdir(), 'aira-http-journal-'));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  const cpp = path.resolve(root, '../cpp');
  const bin = path.join(dir, 'writer');
  const source = path.join(dir, 'writer.cpp');
  fs.writeFileSync(source, `#include "http_trace_journal.h"
#include <cstdio>
#include <cstring>
#include <signal.h>
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>
int main(int argc, char** argv) {
    if (!aira::http_trace::Open(argv[1], argv[2], strcmp(argv[3], "offline") != 0)) return 1;
    if (!strcmp(argv[3], "clear")) {
        const int held = open(argv[2], O_RDONLY);
        aira::http_trace::Clear();
        aira::http_trace::Record(1, "reader", "start", 1);
        struct stat status{};
        return held >= 0 && fstat(held, &status) == 0 && status.st_size == 0 &&
            aira::http_trace::Snapshot().empty() ? 0 : 2;
    }
    for (int i = 0; i < 140; ++i) aira::http_trace::Record(i, argv[3], "start", 1);
    if (!strcmp(argv[3], "reader")) kill(getpid(), SIGKILL);
    return 0;
}`);
  execFileSync('c++', ['-std=c++17', '-I', cpp, source, path.join(cpp, 'http_trace_journal.cpp'), '-o', bin]);
  const local = path.join(dir, 'app.log'), merge = path.join(dir, 'merge.log');
  const run = name => spawnSync(bin, [local, merge, name]);
  const first = run('reader');
  assert.equal(first.signal, 'SIGKILL');
  fs.unlinkSync(merge);
  assert.equal(run('offline').status, 0);
  assert.equal(fs.existsSync(merge), false);
  assert.equal(run('site_icon').status, 0);
  const report = fs.readFileSync(merge, 'utf8');
  assert.equal(fs.readFileSync(local, 'utf8'), report);
  assert.match(require('./inspect-aira-http-crash.cjs').inspectHttpCrash('Pid:' + first.pid + '\n' + report),
    /#140 .*reader  start/);
  assert.equal((report.match(/^AIRA_HTTP_TRACE/gm) || []).length, 3);
  assert.equal((report.match(/ reader start /g) || []).length, 128);
  assert.equal(run('update').status, 0);
  assert.doesNotMatch(fs.readFileSync(local, 'utf8'), / reader start /);
  assert.equal(run('clear').status, 0);
  assert.equal(fs.existsSync(local) || fs.existsSync(merge), false);
  assert.equal(run('update').status, 0);
  assert.doesNotMatch(fs.readFileSync(local, 'utf8'), /site_icon|offline/);
});

test('a local export identifies a previous native crash using the exit PID and time provided at launch', () => {
  const { inspectHttpCrash } = require('./inspect-aira-http-crash.cjs');
  const sessions = 'AIRA_HTTP_TRACE v2 pid=31 start_ms=1000 tz=+0800 |\n1 1100 1 reader start 1\n' +
    'AIRA_HTTP_TRACE v2 pid=32 start_ms=2000 tz=+0800 | cpp=31@1800\n1 2100 1 update start 1\n';
  assert.match(inspectHttpCrash(sessions), /进程 31（本地确认的原生崩溃/);
  for (const invalid of ['31@900', '35@1800', '31@3000']) {
    assert.doesNotMatch(inspectHttpCrash(sessions.replace('31@1800', invalid)), /本地确认的原生崩溃/);
  }
});

test('export only writes the selected local file and rechecks privacy after the picker returns', async () => {
  let snapshot = 'journal', opened = 0, closed = 0, payload = '';
  const picker = { DocumentViewPicker: class { async save() { return ['chosen']; } } };
  const fileIo = { OpenMode: {}, open(uri) { assert.equal(uri, 'chosen'); opened++; return { fd: 12 }; },
    write(fd, chunk) { assert.equal(fd, 12); payload += chunk.slice(0, 2); return Math.min(2, chunk.length); },
    close() { closed++; } };
  const { exportHttpDiagnostics } = load('services/diagnostics/AppCrashDiagnosticsService', {
    'libaira_http_trace.so': { default: { snapshot: () => snapshot } },
    '@kit.CoreFileKit': { fileIo, picker }
  });
  assert.match(await exportHttpDiagnostics({}), /saved$/);
  assert.equal(payload, snapshot); assert.equal(opened, 1); assert.equal(closed, 1);
  picker.DocumentViewPicker = class { async save() { snapshot = ''; return ['chosen']; } };
  assert.match(await exportHttpDiagnostics({}), /empty$/);
  assert.equal(opened, 1);
});
