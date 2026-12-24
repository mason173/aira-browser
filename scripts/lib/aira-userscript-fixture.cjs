// Regression replay of the real cold-start repositories. Only platform Preferences/files/hash APIs
// are replaced by deterministic in-memory storage; no user data or device access is performed.
// Measurements are host CPU observations, not phone startup timings. Counts expose work still
// performed for installed-but-disabled scripts before the first-paint readiness promise settles.
const assert = require('node:assert/strict');
const crypto = require('node:crypto');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const { performance } = require('node:perf_hooks');
const ts = require('./deveco-typescript.cjs');
const root = path.resolve(__dirname, '../../AiraBrowser/entry/src/main/ets');
const compiled = new Map();
const MiB = 1024 * 1024;
const platformRoot = '/fixture/userscript-values';
const startupStore = 'aira_browser_userscript_startup';
const startupKey = 'user_script_startup_hint';

function installed(id, enabled, sourceBytes, dependencyBytes, resourceBytes) {
  const header = '// ==UserScript==\n// @name Fixture\n// ==/UserScript==\n';
  return { id, name: id, namespace: 'fixture', version: '1', description: '', iconUrl: '',
    source: header + ' '.repeat(Math.max(0, sourceBytes - header.length)),
    sourceUrl: 'https://fixture.invalid/script.user.js', updateUrl: '', downloadUrl: '', enabled,
    matches: ['https://example.com/*'], includes: [], excludeMatches: [], excludes: [], grants: ['GM_getValue'],
    requireUrls: ['https://fixture.invalid/dependency.js'], requireSources: ['/'.repeat(dependencyBytes)],
    resources: [{ name: 'fixture', url: 'https://fixture.invalid/resource', text: 'r'.repeat(resourceBytes), mimeType: 'text/plain' }],
    connectRules: [], noframes: false, runAt: 'document-start', installSource: 'url',
    createdAt: 1, updatedAt: 1, lastCheckedAt: 0 };
}

function storage(options = {}) {
  const count = options.count ?? 4;
  const scripts = Array.from({ length: count }, (_, index) => installed('script-' + index,
    options.enabled !== false, options.sourceBytes ?? MiB, options.dependencyBytes ?? MiB,
    options.resourceBytes ?? MiB / 2));
  const entries = scripts.map(script => ({ scriptId: script.id,
    token: crypto.createHash('sha256').update(script.id).digest('hex') }));
  const manifest = { schemaVersion: 1, migrationState: 'complete', legacySource: 'none', entries,
    stateRevision: 1, stateUpdatedAt: 1, skippedScriptCount: 0, skippedUnattributedRecordCount: 0,
    unreadableLegacySnapshot: false, updatedAt: 1, completedAt: 1 };
  const files = new Map([[platformRoot + '/manifest.json', Buffer.from(JSON.stringify(manifest))]]);
  for (const entry of entries) {
    const values = [{ scriptId: entry.scriptId, key: 'fixture-value',
      valueJson: JSON.stringify('v'.repeat(options.valueBytes ?? 2 * MiB)), updatedAt: 1 }];
    files.set(platformRoot + '/scripts/' + entry.token + '.json', Buffer.from(JSON.stringify({
      schemaVersion: 1, scriptId: entry.scriptId, revision: 1, values, updatedAt: 1
    })));
    if (options.journalEntries) {
      const lines = Array.from({ length: options.journalEntries }, (_, index) => JSON.stringify({
        schemaVersion: 1, scriptId: entry.scriptId, revision: index + 2, updatedAt: index + 2,
        mutations: [{ operation: 'set', key: 'journal-value', valueJson: JSON.stringify('j'.repeat(1024)), updatedAt: index + 2 }]
      }));
      files.set(platformRoot + '/scripts/' + entry.token + '.journal', Buffer.from('\n' + lines.join('\n') + '\n'));
    }
  }
  const records = scripts.map(script => ({ scriptId: script.id, status: 'executed', lastUrl: 'https://example.com/',
    lastInjectionPhase: 'document-start', lastErrorMessage: '', lastSkipReason: '', lastBridgeCapability: '',
    lastBridgeRejectReason: '', lastRunAt: 1, lastSuccessAt: 1, lastFailureAt: 0, runCount: 1, failureCount: 0 }));
  const data = { scripts, files, preferences: new Map([
    ['aira_browser_userscripts', new Map([['user_script_settings', JSON.stringify({ scripts, autoUpdateEnabled: false, updatedAt: 1 })]])],
    ['aira_browser_userscript_risk_consent', new Map([['accepted_version', 1], ['accepted_version_at', 1]])],
    ['aira_browser_userscript_runtime_state', new Map([['user_script_runtime_state', JSON.stringify({ records, updatedAt: 1 })],
      ['user_script_value_diagnostics', '[]']])]
  ]) };
  if (options.hint !== undefined) data.preferences.set(startupStore, new Map([[startupKey,
    typeof options.hint === 'string' ? options.hint : JSON.stringify({ schemaVersion: 1, hasEnabledScripts: options.hint })]]));
  return data;
}

function environment(data, options = {}) {
  const cache = new Map();
  const metrics = { preferenceReads: [], fileReads: [], packageFileReads: [], json: {}, iconSourceChars: 0, metadataClones: 0,
    fileAccesses: 0, hashCalls: 0, scalarBufferReads: 0, writes: 0, preferenceOpens: [], persistenceEvents: [], fileWrites: [], logs: [], regexCompiles: {} };
  let fdSerial = 0;
  const handles = new Map();
  const handleModes = new Map();
  const dirs = new Set([platformRoot, platformRoot + '/scripts']);
  if (Array.from(data.files.keys()).some(name => name.startsWith('/fixture/userscript-packages/'))) dirs.add('/fixture/userscript-packages');
  const preferences = { async getPreferences(_context, name) {
    metrics.preferenceOpens.push(name);
    if (name === 'aira_browser_userscript_runtime_state' && options.diagnosticsGate) await options.diagnosticsGate;
    if (name === startupStore && !data.preferences.has(name)) data.preferences.set(name, new Map());
    const durableValues = data.preferences.get(name);
    assert.ok(durableValues, 'unexpected preference store: ' + name);
    const values = new Map(durableValues);
    return {
      getSync(key, fallback) {
        const value = values.get(key) ?? fallback;
        metrics.preferenceReads.push({ name, key, chars: typeof value === 'string' ? value.length : 0 });
        return value;
      },
      putSync(key, value) { metrics.writes += 1; values.set(key, value);
        metrics.persistenceEvents.push({ operation: 'put', name, key, value }); },
      async flush() { this.flushSync(); },
      flushSync() { metrics.writes += 1;
        options.beforeFlush?.(name, values, metrics);
        data.preferences.set(name, new Map(values));
        metrics.persistenceEvents.push({ operation: 'flush', name }); }
    };
  } };
  const fileIo = {
    OpenMode: { READ_ONLY: 0, WRITE_ONLY: 1, CREATE: 2, TRUNC: 4, SYNC: 8, APPEND: 16 },
    async access(filename) { if (filename.startsWith(platformRoot + '/') || filename === platformRoot) metrics.fileAccesses += 1; return dirs.has(filename) || data.files.has(filename); },
    async stat(filename) { return { size: data.files.get(filename).length }; },
    async open(filename, mode = 0) {
      if ((mode & 4) !== 0) data.files.set(filename, Buffer.alloc(0));
      const fd = ++fdSerial; handles.set(fd, filename); handleModes.set(fd, mode); return { fd };
    },
    async write(fd, text) {
      const filename = handles.get(fd);
      options.beforeWrite?.(filename);
      const bytes = Buffer.from(text);
      data.files.set(filename, (handleModes.get(fd) & 16) !== 0
        ? Buffer.concat([data.files.get(filename) ?? Buffer.alloc(0), bytes]) : bytes);
      metrics.fileWrites.push({ filename, bytes: bytes.length });
      return bytes.length;
    },
    async fsync(fd) {
      if (handles.get(fd).endsWith('/manifest.json.pending') && options.manifestWriteGate) {
        await options.manifestWriteGate;
      }
    },
    async rename(from, to) {
      assert.ok(data.files.has(from));
      data.files.set(to, data.files.get(from)); data.files.delete(from);
    },
    async unlink(filename) { options.beforeUnlink?.(filename); data.files.delete(filename); },
    async read(fd, target) {
      if (options.valuesGate && handles.get(fd).startsWith(platformRoot + '/')) await options.valuesGate;
      const filename = handles.get(fd), bytes = data.files.get(filename);
      options.beforeRead?.(filename);
      new Uint8Array(target).set(bytes);
      (filename.startsWith(platformRoot + '/') ? metrics.fileReads : metrics.packageFileReads).push({ filename: filename.slice(platformRoot.length + 1), bytes: bytes.length });
      return bytes.length;
    },
    async close(file) { handles.delete(file.fd); handleModes.delete(file.fd); },
    async mkdir(name) { assert.equal(name, '/fixture/userscript-packages'); dirs.add(name); },
    async listFile(name) { assert.equal(name, '/fixture/userscript-packages'); return Array.from(data.files.keys()).filter(p => p.startsWith(name + '/')).map(p => p.slice(name.length + 1)); }
  };
  // HarmonyOS Buffer indexing crosses a native boundary. Count those calls rather
  // than comparing V8 wall time with phone timings; bulk conversion must avoid them.
  const platformBuffer = options.countBufferIndexReads ? { from(...args) {
    const result = Buffer.from(...args);
    return new Proxy(result, { get(target, property) {
      if (typeof property === 'string' && /^\d+$/.test(property)) metrics.scalarBufferReads += 1;
      const value = Reflect.get(target, property, target);
      return typeof value === 'function' ? value.bind(target) : value;
    } });
  } } : Buffer;
  const native = {
    '@kit.ArkData': { preferences },
    '@ohos.buffer': { default: platformBuffer },
    '@ohos.url': { default: { URL: { parseURL: value => new URL(value) } } },
    '@kit.NetworkKit': { http: {}, connection: {} },
    '@kit.CoreFileKit': { fileIo },
    '@kit.ArkTS': { buffer: platformBuffer, util: { Base64Helper: class {}, TextDecoder: { create: () => new TextDecoder() }, generateRandomUUID: () => crypto.randomUUID(), TextEncoder: { create: () => ({ encodeInto: text => new Uint8Array(Buffer.from(text)) }) } } },
    '@kit.PerformanceAnalysisKit': { hilog: Object.fromEntries(['info', 'warn', 'error', 'debug'].map(level =>
      [level, (...args) => metrics.logs.push({ level, args })])) },
    '@kit.CryptoArchitectureKit': { cryptoFramework: { createRandom: () => ({ generateRandomSync: size => ({ data: new Uint8Array(crypto.randomBytes(size)) }) }), createMd() {
      metrics.hashCalls += 1;
      const hash = crypto.createHash('sha256');
      return { updateSync: blob => hash.update(blob.data), digestSync: () => ({ data: new Uint8Array(hash.digest()) }) };
    } } }
  };
  function load(relative) {
    const filename = path.resolve(root, relative.endsWith('.ets') ? relative : relative + '.ets');
    if (cache.has(filename)) return cache.get(filename).exports;
    const nativeService = path.basename(filename).match(/^(UserScriptNative(?:Clipboard|Download|XmlHttpRequest|Cookie)Service)\.ets$/);
    if (nativeService) return { [nativeService[1]]: class {} };
    if (filename.endsWith('/services/userscripts/UserScriptSourceFetchService.ets')) return { UserScriptSourceFetchService: class {} };
    if (filename.endsWith('/app/runtime/AppRuntimeContext.ets')) return { AppRuntimeContext: { getApplicationContext: () => ({ filesDir: '/fixture' }) } };
    if (filename.endsWith('/core/resources/AppResourceText.ets')) return { resolveAppResourceText: value => value };
    const module = { exports: {} }; cache.set(filename, module);
    if (!compiled.has(filename)) compiled.set(filename, ts.transpileModule(fs.readFileSync(filename, 'utf8'), {
      compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 }, fileName: filename
    }).outputText);
    const label = path.basename(filename, '.ets');
    const stat = metrics.json[label] = { parseCalls: 0, parseChars: 0, parseMs: 0, stringifyCalls: 0, stringifyChars: 0, stringifyMs: 0 };
    const trackedJson = {
      parse(value, reviver) {
        stat.parseCalls += 1; stat.parseChars += String(value).length;
        const start = performance.now();
        try { return JSON.parse(value, reviver); } finally { stat.parseMs += performance.now() - start; }
      },
      stringify(value, replacer, space) {
        stat.stringifyCalls += 1;
        const start = performance.now(), result = JSON.stringify(value, replacer, space);
        stat.stringifyMs += performance.now() - start; stat.stringifyChars += result?.length ?? 0;
        return result;
      }
    };
    vm.runInNewContext(compiled.get(filename), { module, exports: module.exports, JSON: trackedJson,
      Buffer, Uint8Array, ArrayBuffer, Error, Date, setTimeout, clearTimeout, $r: value => value,
      RegExp: new Proxy(RegExp, { construct(target, args) {
        metrics.regexCompiles[label] = (metrics.regexCompiles[label] || 0) + 1;
        return Reflect.construct(target, args);
      } }),
      require(name) {
        if (name in native) return native[name];
        if (name.startsWith('.')) return load(path.resolve(path.dirname(filename), name));
        throw new Error('unexpected native import: ' + name);
      }
    }, { filename });
    if (label === 'UserScriptMetadataModels') {
      const original = module.exports.cloneInstalledUserScriptState;
      module.exports.cloneInstalledUserScriptState = value => { metrics.metadataClones += 1; return original(value); };
    }
    if (label === 'UserScriptIconService') {
      const proto = module.exports.UserScriptIconService.prototype, original = proto.recoverIconUrl;
      proto.recoverIconUrl = function (source, ...rest) { metrics.iconSourceChars += source.length; return original.call(this, source, ...rest); };
    }
    return module.exports;
  }
  const { UserScriptRepository } = load('data/userscripts/UserScriptRepository');
  const { UserScriptRiskConsentRepository } = load('data/userscripts/UserScriptRiskConsentRepository');
  const { UserScriptValueFileAdapter } = load('data/userscripts/UserScriptValueFileAdapter');
  const { UserScriptValueStateStore } = load('data/userscripts/UserScriptValueStateStore');
  const { UserScriptRuntimeStateRepository } = load('data/userscripts/UserScriptRuntimeStateRepository');
  const { UserScriptRuntimeReadinessCoordinator } = load('core/userscripts/UserScriptRuntimeReadinessCoordinator');
  const risk = new UserScriptRiskConsentRepository();
  const adapter = new UserScriptValueFileAdapter(platformRoot + '/values.json');
  const values = new UserScriptValueStateStore(adapter), diagnostics = new UserScriptRuntimeStateRepository();
  const repository = new UserScriptRepository(values);
  const readiness = new UserScriptRuntimeReadinessCoordinator(repository, risk, values, diagnostics);
  function lifecycle() {
    const { UserScriptPackageLifecycleCoordinator } = load('core/userscripts/UserScriptPackageLifecycleCoordinator');
    return new UserScriptPackageLifecycleCoordinator(repository, values, undefined,
      { canUse: async () => ({ allowed: true }), recordUsage: async () => undefined }, {}, undefined,
      { materialize: async () => ({ dependencies: { requireSources: [], resources: [] }, warnings: [] }) });
  }
  function installSession(packages, signal) {
    const { UserScriptInstallSessionCoordinator } = load('core/userscripts/UserScriptInstallSessionCoordinator');
    return new UserScriptInstallSessionCoordinator(packages, {}, {}, signal);
  }
  function runtime() {
    const { UserScriptRuntimeCoordinator } = load('core/userscripts/UserScriptRuntimeCoordinator');
    const bridge = { tokenSuffix: '', setAutomaticDocumentSignalListener() {},
      resolveAutomaticDocumentSignalSecret: () => 'fixture-secret',
      registerScriptToken(id) { return 'fixture-token-' + id + this.tokenSuffix; } };
    return { bridge, coordinator: new UserScriptRuntimeCoordinator(values, diagnostics, bridge, {}, {}, readiness,
      { getPreferences: () => ({ general: { allowUserScriptsInPrivateMode: false } }) }) };
  }
  function nativeBridge() {
    const { UserScriptNativeBridgeCoordinator } = load('core/userscripts/UserScriptNativeBridgeCoordinator');
    return new UserScriptNativeBridgeCoordinator(values, { recordBridgeRejected: async () => {} }, readiness, { showMessage() {} });
  }
  const matchService = () => new (load('services/userscripts/UserScriptMatchService').UserScriptMatchService)();
  return { load, readiness, repository, values, metrics, lifecycle, installSession, runtime, nativeBridge, matchService,
    createValueStore: (adapter, limits) => new UserScriptValueStateStore(adapter, 0, () => 1, limits) };
}

function counts(metrics) {
  return {
    preferenceChars: metrics.preferenceReads.reduce((sum, item) => sum + item.chars, 0),
    gmFileBytes: metrics.fileReads.reduce((sum, item) => sum + item.bytes, 0),
    gmFiles: metrics.fileReads.length,
    jsonParseChars: Object.values(metrics.json).reduce((sum, item) => sum + item.parseChars, 0),
    jsonStringifyChars: Object.values(metrics.json).reduce((sum, item) => sum + item.stringifyChars, 0),
    jsonParseCalls: Object.values(metrics.json).reduce((sum, item) => sum + item.parseCalls, 0),
    iconSourceChars: metrics.iconSourceChars, metadataClones: metrics.metadataClones, hashCalls: metrics.hashCalls
  };
}

async function boot(options, nativeOptions = {}) {
  const data = storage(options), e = environment(data, nativeOptions);
  const start = performance.now();
  await e.readiness.initializeExecutionState();
  const elapsedMs = Math.round((performance.now() - start) * 100) / 100;
  return { ...e, data, elapsedMs, counts: counts(e.metrics) };
}

module.exports = { boot, environment, installed, storage, counts, platformRoot, startupKey, startupStore, MiB };
