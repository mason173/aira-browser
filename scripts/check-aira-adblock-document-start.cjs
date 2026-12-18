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
    '../../services/adblock/AdBlockCosmeticDiscoveryRuntimeScriptService': {
      AdBlockCosmeticDiscoveryRuntimeScriptService: class {
        buildDocumentStartScriptItem() { return { script: '', scriptRules: ['*'] }; }
      }
    },
    '../../services/adblock/AdBlockPingRuntimeScriptService': {
      AdBlockPingRuntimeScriptService: class {
        buildDocumentStartScriptItem() { return { script: '', scriptRules: ['*'] }; }
      }
    },
    '../../services/adblock/AdBlockInteractionGuardRuntimeScriptService': {
      AdBlockInteractionGuardRuntimeScriptService: class {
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
  const context = { document, location: new URL(url), URL, window: {} };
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
  const { AdBlockInteractionGuardRuntimeScriptService } = load('services/adblock/AdBlockInteractionGuardRuntimeScriptService');
  const cosmetic = new runtimeModule.AdBlockCosmeticRuntimeScriptService();
  for (const earlyGuard of [true, false]) {
    const p = pageWithReports(t);
    if (earlyGuard) p.window.eval(new AdBlockInteractionGuardRuntimeScriptService().buildDocumentStartScript());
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
