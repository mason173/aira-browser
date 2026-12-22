// Exercise the production document-start provider and its generated page script. This verifies
// early stylesheet availability; first-paint timing in ArkWeb still needs device validation.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const { test } = require('node:test');
const { JSDOM } = require('jsdom');
const ts = require('./lib/deveco-typescript.cjs');
const root = path.resolve(__dirname, '../AiraBrowser/entry/src/main/ets');

function load(relative, dependencies = {}) {
  const filename = path.join(root, relative + '.ets');
  const code = ts.transpileModule(fs.readFileSync(filename, 'utf8'), {
    compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 }, fileName: filename
  }).outputText;
  const module = { exports: {} };
  vm.runInNewContext(code, {
    module, exports: module.exports,
    require(name) {
      if (name in dependencies) return dependencies[name];
      if (name.startsWith('.')) return load(path.relative(root, path.resolve(path.dirname(filename), name)));
      throw new Error('Unexpected dependency: ' + name);
    }
  }, { filename });
  return module.exports;
}

const runtimeModule = load('services/adblock/AdBlockCosmeticRuntimeScriptService');
const adapterModule = load('services/adblock/AdBlockRustCosmeticResourceAdapterService');

function loadInjectionModule() {
  return load('services/adblock/AdBlockCosmeticInjectionService', {
    './AdBlockCosmeticRuntimeScriptService': runtimeModule,
    './AdBlockCosmeticDiscoveryRuntimeScriptService': load('services/adblock/AdBlockCosmeticDiscoveryRuntimeScriptService')
  });
}

function fixture(options = {}) {
  const queries = [];
  const resources = {
    hideSelectorsJson: JSON.stringify(['.banner-ad', '#sponsor']),
    proceduralActionsJson: '[]', injectedScript: 'window.scriptletInstalled = true;', ...options.resources
  };
  const settings = { preferences: { enabled: options.enabled !== false }, updatedAt: 1, lastRuleUpdateAt: 1 };
  const generation = {
    resolveNativeCosmeticResources(url) {
      queries.push(url);
      return options.unavailable ? undefined : resources;
    },
    getRuntimeRefreshGeneration: () => 1
  };
  const module = load('core/adblock/AdBlockDocumentStartCoordinator', {
    '@ohos.url': { default: { URL: { parseURL: value => new URL(value) } } },
    '../../services/adblock/AdBlockCosmeticInjectionService': options.injectionModule ?? loadInjectionModule(),
    '../../services/adblock/AdBlockCosmeticRuntimeScriptService': runtimeModule,
    '../../services/adblock/AdBlockRustCosmeticResourceAdapterService': adapterModule,
    '../../services/adblock/AdBlockCosmeticDiscoveryRuntimeScriptService': options.real ?
      load('services/adblock/AdBlockCosmeticDiscoveryRuntimeScriptService') : {
      AdBlockCosmeticDiscoveryRuntimeScriptService: class {
        buildDocumentStartScriptItem() { return { script: '', scriptRules: ['*'] }; }
      }
    },
    '../../services/adblock/AdBlockPolicyService': {
      AdBlockPolicyService: class { isHostAllowlisted() { return options.allowlisted === true; } }
    },
    './AdBlockRuntimeGenerationCoordinator': { AdBlockRuntimeGenerationCoordinator: {
      forRepository: () => generation
    } }
  });
  const provider = new module.AdBlockDocumentStartCoordinator({ getSettings: () => settings });
  const tab = { url: 'https://example.com/article', pendingUrl: '', profileId: 'default', ...options.tab };
  return { provider, tab, queries };
}

function documentAtStart(url) {
  const nodes = new Map();
  const root = { appendChild(node) { nodes.set(node.id, node); node.parentNode = root; } };
  const document = {
    head: null, documentElement: root,
    getElementById: id => nodes.get(id),
    createElement: () => ({ id: '', textContent: '', setAttribute() {} })
  };
  const context = { document, location: new URL(url), URL };
  context.window = context.top = context;
  return { context, style: () => nodes.get('aira-adblock-cosmetic-style') };
}

function runStart(fixture, pageUrl = fixture.tab.pendingUrl || fixture.tab.url) {
  const page = documentAtStart(pageUrl);
  const scripts = fixture.provider.buildForTab(fixture.tab);
  for (const item of scripts) vm.runInNewContext(item.script, page.context);
  return { ...page, scripts };
}

test('domain CSS is present before page-end and before head/body exists', () => {
  const page = runStart(fixture());
  assert.ok(page.style(), 'matching ads currently stay visible until the page-end injection');
  assert.match(page.style().textContent, /\.banner-ad\{display:none!important/);
  assert.match(page.style().textContent, /#sponsor\{display:none!important/);
  assert.equal(page.context.window.scriptletInstalled, true);
  const cssScript = page.scripts.find(item => item.script.includes('airaAdBlockDocumentStartCss'));
  assert.deepEqual(Array.from(cssScript.scriptRules), ['https://example.com']);
});

function filteringPage(t, { url = 'https://example.test/story', initialUrl = url, enabled = true,
  frame = false, allowlisted = false, ready = true, html = '<main></main>' } = {}) {
  const dom = new JSDOM(html, { url, runScripts: 'outside-only' });
  if (frame) dom.reconfigure({ windowTop: {} });
  const { window } = dom;
  t.after(() => { window.__airaAdBlockDiscoveryRuntime?.stop(); window.close(); });
  const marked = [], sent = [], queries = [];
  const native = function (...args) { sent.push([this, ...args]); return false; };
  Object.defineProperty(window.Navigator.prototype, 'sendBeacon',
    { value: native, writable: true, configurable: true, enumerable: true });
  const original = Object.getOwnPropertyDescriptor(window.Navigator.prototype, 'sendBeacon');
  window.__airaAdBlockPingNativeBridge = { mark: url => marked.push(url) };
  window.__airaUserScriptNativeBridge = { adBlockCosmeticQuery: raw => {
    const query = JSON.parse(raw);
    queries.push(query);
    return JSON.stringify({ ready, enabled, pageUrl: window.location.href,
      cssSelectors: ['.ad'], injectedScript: 'window.scriptletInstalled = true;' });
  } };
  const f = fixture({ real: true, tab: { url: initialUrl }, allowlisted, unavailable: !ready });
  const scripts = f.provider.buildForTab(f.tab);
  const start = () => scripts.forEach(item => window.eval(item.script));
  start();
  const unchanged = () => assert.deepEqual(
    Object.getOwnPropertyDescriptor(window.Navigator.prototype, 'sendBeacon'), original);
  return { window, marked, sent, queries, start, unchanged, native, lookups: f.queries };
}

test('sensitive and allowlisted documents leave native sendBeacon, clicks and automatic CSS alone', t => {
  for (const options of [
    { url: 'https://passport.weibo.com/' },
    { url: 'https://loginmyseller.taobao.com/' },
    { url: 'https://example.test/checkout' },
    { url: 'https://example.test/verify', initialUrl: 'https://example.test/story' },
    { html: '<input autocomplete="one-time-code">' },
    { allowlisted: true, enabled: false },
    { initialUrl: 'https://other.test/', enabled: false }
  ]) {
    const p = filteringPage(t, options);
    p.unchanged();
    assert.equal(p.window.__airaAdBlockDiscoveryRuntime, undefined);
    p.window.__airaAdBlockCosmeticRuntime = { hiddenClickRects: [{ left: 0, top: 0, right: 20, bottom: 20 }] };
    assert.ok(p.window.document.body.dispatchEvent(new p.window.MouseEvent('click', {
      bubbles: true, cancelable: true, clientX: 5, clientY: 5
    })));
    assert.equal(p.window.scriptletInstalled, undefined);
    assert.equal(p.window.document.querySelector('style'), null);
    p.window.navigator.sendBeacon('/beacon');
    assert.deepEqual(p.marked, []);
    if (!options.initialUrl && !options.html) assert.deepEqual(p.lookups, []);
  }
});

test('ordinary redirects, frames and BFCache preserve ping classification and native arguments', t => {
  for (const options of [{}, { initialUrl: 'https://login.example.test/', allowlisted: true }, { frame: true }]) {
    const p = filteringPage(t, options);
    const w = p.window;
    assert.equal(p.queries.length, 1);
    p.start();
    const body = {};
    assert.equal(w.navigator.sendBeacon('/beacon', body), false);
    assert.equal(p.sent.length, 1);
    assert.equal(p.sent[0][0], w.navigator);
    assert.equal(p.sent[0][2], body);
    assert.deepEqual(p.marked, ['https://example.test/beacon']);
    w.dispatchEvent(new w.PageTransitionEvent('pagehide', { persisted: true }));
    w.dispatchEvent(new w.PageTransitionEvent('pageshow', { persisted: true }));
    w.navigator.sendBeacon(new w.URL('/second', w.location.href));
    assert.equal(p.sent[1].length, 2);
    assert.deepEqual(p.marked, ['https://example.test/beacon', 'https://example.test/second']);
    if (options.frame) {
      assert.equal(p.queries[0].policyOnly, true);
      assert.equal(w.document.querySelector('style'), null);
    }
  }
  filteringPage(t, { frame: true, enabled: false, initialUrl: 'https://other.test/' }).unchanged();
});

test('a slow engine can classify pings, and its queued retry cannot run scripts over a new form', async t => {
  const p = filteringPage(t, { ready: false });
  const w = p.window;
  w.navigator.sendBeacon('/first');
  assert.deepEqual(p.marked, ['https://example.test/first']);
  const input = w.document.createElement('input');
  input.type = 'password';
  Object.defineProperty(input, 'value', { get() { assert.fail('form values must not be read'); } });
  w.document.body.append(input);
  await new Promise(resolve => w.setTimeout(resolve, 70));
  p.unchanged();
  assert.equal(p.queries.length, 1);
  const service = new runtimeModule.AdBlockCosmeticRuntimeScriptService();
  assert.equal(w.eval(service.buildSelectorCandidateCollectionScript()), '');
  w.eval(service.buildInjectedScriptExecutionScript('window.scriptletInstalled = true;'));
  w.eval(service.buildInjectionScript([], ['.ad'], w.location.href));
  assert.equal(w.scriptletInstalled, undefined);
  assert.equal(w.document.querySelector('style'), null);
});

test('a late sign-in frame preserves browser functions and never reports stale pings', t => {
  const p = filteringPage(t, { frame: true });
  const w = p.window;
  w.document.body.innerHTML = '<input type=password>';
  w.navigator.sendBeacon('/form');
  p.unchanged();
  assert.deepEqual(p.marked, []);
  assert.equal(p.sent.length, 1);
});

test('late credentials and sensitive SPA transitions release hooks without replacing later site code', async t => {
  for (const change of ['path', 'field', 'type', 'replacement']) {
    const p = filteringPage(t);
    const w = p.window;
    const field = w.document.createElement('input');
    w.document.body.append(field);
    await Promise.resolve();
    const wrapper = w.navigator.sendBeacon;
    assert.notEqual(wrapper, p.native);
    const site = () => true;
    if (change === 'replacement') w.Navigator.prototype.sendBeacon = site;
    if (change === 'path') w.history.pushState({}, '', '/login');
    else if (change === 'type') field.type = 'password';
    else w.document.body.innerHTML = '<section><input autocomplete="cc-number"></section>';
    if (change === 'path') w.navigator.sendBeacon('/after-transition');
    await new Promise(resolve => w.setTimeout(resolve, 20));
    if (change === 'replacement') assert.equal(w.navigator.sendBeacon, site);
    else p.unchanged();
    wrapper.call(w.navigator, '/stale');
    assert.deepEqual(p.marked, []);
    assert.equal(w.document.querySelector('style'), null);
  }
});

test('disabled, allowlisted and unready pages receive no early hiding stylesheet', () => {
  for (const options of [{ enabled: false }, { allowlisted: true }, { unavailable: true },
    { resources: { hideSelectorsJson: '[]' } }]) {
    assert.equal(runStart(fixture(options)).style(), undefined);
  }
});

test('a pending navigation selects its own rules and cannot hide a different document', () => {
  const f = fixture({ tab: { pendingUrl: 'https://next.example/article?q=one' } });
  assert.ok(runStart(f).style());
  assert.equal(f.queries[0], f.tab.pendingUrl);
  for (const url of ['https://example.com/article', 'https://next.example/other',
    'https://next.example/article?q=two']) {
    assert.equal(runStart(f, url).style(), undefined);
    assert.equal(runStart(f, url).context.window.scriptletInstalled, undefined);
  }
  assert.ok(runStart(f, f.tab.pendingUrl + '#section').style());
});

test('early CSS does not install the procedural observer or reset an existing runtime', () => {
  const f = fixture({ resources: { proceduralActionsJson: JSON.stringify([
    JSON.stringify({ selector: [{ type: 'css-selector', arg: '.deferred' }], action: { type: 'remove' } })
  ]) } });
  const page = documentAtStart(f.tab.url);
  const runtime = { marker: 'preserved' };
  page.context.window.__airaAdBlockCosmeticRuntime = runtime;
  for (const item of f.provider.buildForTab(f.tab)) vm.runInNewContext(item.script, page.context);
  assert.ok(page.style());
  assert.equal(page.context.window.__airaAdBlockCosmeticRuntime, runtime);
  assert.doesNotMatch(page.style().textContent, /deferred/);
});

test('cleanup leaves fresh documents untouched and restores an existing runtime once', () => {
  const service = new runtimeModule.AdBlockCosmeticRuntimeScriptService();
  for (const url of ['https://passport.weibo.com/login', 'https://example.com/']) {
    const page = documentAtStart(url);
    const clear = () => vm.runInNewContext(service.buildClearScript(url), page.context);
    clear();
    assert.equal('__airaAdBlockCosmeticRuntime' in page.context.window, false);
    let cleaned = 0;
    page.context.window.__airaAdBlockCosmeticRuntime = { restore() { cleaned++; } };
    clear();
    clear();
    assert.equal(cleaned, 1);
    assert.equal(page.context.window.__airaAdBlockCosmeticRuntime, null);
  }
});

test('late completion from the previous URL cannot replace or clear the new page runtime', () => {
  const service = new runtimeModule.AdBlockCosmeticRuntimeScriptService();
  const page = documentAtStart('https://example.com/new');
  const runtime = { marker: 'preserved' };
  page.context.window.__airaAdBlockCosmeticRuntime = runtime;
  for (const script of [service.buildInjectionScript([], ['.old-ad'], 'https://example.com/old'),
    service.buildInjectionScript([{ selector: '.old-ad', action: 'remove', value: '', procedural: true }], [],
      'https://example.com/old'), service.buildClearScript('https://example.com/old')]) {
    vm.runInNewContext(script, page.context);
    assert.equal(page.style(), undefined);
    assert.equal(page.context.window.__airaAdBlockCosmeticRuntime, runtime);
  }
});

test('a failed scriptlet remains eligible for the native page-end fallback', () => {
  const service = new runtimeModule.AdBlockCosmeticRuntimeScriptService();
  const page = documentAtStart('https://example.com/article');
  assert.throws(() => vm.runInNewContext(service.buildInjectedScriptExecutionScript('throw new Error("failed")'), page.context));
  assert.notEqual(page.context.window.__airaAdBlockRustScriptletsInstalled, true);
  vm.runInNewContext(service.buildInjectedScriptExecutionScript('window.ok = true'), page.context);
  assert.equal(page.context.window.__airaAdBlockRustScriptletsInstalled, true);
});

function pageWithReports(t) {
  const url = 'https://example.test/article';
  const { window } = new JSDOM('<main></main>', { url, runScripts: 'outside-only' });
  t.after(() => {
    window.__airaManualElementHideObserver?.disconnect();
    window.__airaAdBlockCosmeticRuntime?.observer?.disconnect();
    window.close();
  });
  const reports = [], timers = [];
  window.setTimeout = callback => timers.push(callback);
  const send = type => payload => reports.push({ type, ...JSON.parse(payload) });
  return { window, url, reports,
    attach() {
      window.__airaUserScriptNativeBridge = {
        adBlockCosmeticHidden: send('cosmetic'), adBlockManualHidden: send('manual')
      };
    },
    async addSlot() {
      const slot = window.document.createElement('aside');
      slot.className = 'slot';
      window.document.body.appendChild(slot);
      await Promise.resolve();
      for (const callback of timers.splice(0)) callback();
      return slot;
    }
  };
}

test('manual and cosmetic mutations report directly to the bridge available at event time', async t => {
  const { ManualElementHideRuntimeScriptService } = load('services/adblock/ManualElementHideRuntimeScriptService');
  const cosmetic = new runtimeModule.AdBlockCosmeticRuntimeScriptService();
  for (const type of ['manual', 'cosmetic']) {
    const p = pageWithReports(t);
    p.window.eval(type === 'manual' ?
      new ManualElementHideRuntimeScriptService().buildApplyRulesScript(['.slot'], p.url) :
      cosmetic.buildInjectionScript([{ action: 'hide', selector: '.slot', value: '', procedural: false }], [], p.url));
    p.attach();
    const slot = await p.addSlot();
    assert.equal(slot.style.display, 'none');
    assert.deepEqual(p.reports.map(r => [r.type, r.phase, r.count, r.pageUrl]), [[type, 'mutation', 1, p.url]]);
    if (type === 'cosmetic') {
      p.window.eval(cosmetic.buildClearScript(p.url));
      assert.equal(slot.style.display, '');
    }
  }
});

test('both click guards report hidden rectangles and stop guarding after cleanup', t => {
  const { AD_BLOCK_INTERACTION_GUARD_INSTALLER } = load('services/adblock/AdBlockInteractionGuardRuntimeScriptService');
  const cosmetic = new runtimeModule.AdBlockCosmeticRuntimeScriptService();
  for (const earlyGuard of [true, false]) {
    const p = pageWithReports(t);
    if (earlyGuard) p.window.eval(AD_BLOCK_INTERACTION_GUARD_INSTALLER + '\ninstallInteractionGuard(() => true);');
    p.window.eval(cosmetic.buildInjectionScript([{ action: 'hide', selector: '.slot', value: '', procedural: false }], [], p.url));
    p.window.__airaAdBlockCosmeticRuntime.hiddenClickRects.push({ left: 0, top: 0, right: 30, bottom: 30 });
    const click = () => p.window.document.body.dispatchEvent(new p.window.MouseEvent('click', {
      bubbles: true, cancelable: true, clientX: 10, clientY: 10
    }));
    p.attach();
    assert.equal(click(), false);
    assert.deepEqual(p.reports.map(r => [r.type, r.phase, r.hiddenClickRectCount]), [['cosmetic', 'guarded_click', 1]]);
    p.window.eval(cosmetic.buildClearScript(p.url));
    assert.equal(click(), true);
    assert.equal(p.reports.length, 1);
  }
});

test('disabled filtering skips empty dispatches only until the first possible document-start installation', async t => {
  const injectionModule = loadInjectionModule();
  const p = pageWithReports(t);
  const service = new injectionModule.AdBlockCosmeticInjectionService();
  let dispatches = 0;
  const controller = { async runJavaScript(script) { dispatches++; return p.window.eval(script); } };
  const start = enabled => {
    const f = fixture({ enabled, injectionModule, tab: { url: p.url } });
    for (const item of f.provider.buildForTab(f.tab)) p.window.eval(item.script);
  };
  const style = () => p.window.document.getElementById('aira-adblock-cosmetic-style');
  start(false);
  await service.clearForPage(controller, p.url);
  await service.clearForPage(controller, p.url);
  assert.equal(dispatches, 0);
  for (let cycle = 0; cycle < 2; cycle++) {
    start(true);
    assert.ok(style());
    start(false);
    await service.clearForPage(controller, p.url);
    assert.equal(style(), null);
  }
});

test('late filtering can be cleared after controller handoff, without a document-start registration', async t => {
  for (const mode of ['rules', 'discovery']) {
    const { AdBlockCosmeticInjectionService } = loadInjectionModule();
    const injection = new AdBlockCosmeticInjectionService();
    const cleanup = new AdBlockCosmeticInjectionService();
    const p = pageWithReports(t);
    const controller = { async runJavaScript(script) { return p.window.eval(script); } };
    p.window.document.querySelector('main').className = 'slot';
    if (mode === 'rules') {
      await injection.injectForPage(controller, p.url, { rules: [], cssSelectors: ['.slot'], skipped: false }, true);
    } else {
      p.window.__airaUserScriptNativeBridge = { adBlockCosmeticQuery: () => JSON.stringify({
        ready: true, enabled: true, pageUrl: p.url, cssSelectors: ['.slot'], injectedScript: ''
      }) };
      await injection.installDiscoveryForPage(controller);
    }
    assert.match(p.window.document.querySelector('style').textContent, /\.slot/);
    await cleanup.clearForPage(controller, p.url);
    assert.equal(p.window.document.querySelector('style'), null);
  }
});
