// Execute the production injection text in a single page realm. All scripts, state and
// document hooks are fixtures. No device, external script or network access is needed.
const assert = require('node:assert/strict');
const { test } = require('node:test');
const vm = require('node:vm');
const { environment, installed, storage } = require('./lib/aira-userscript-fixture.cjs');

const optionsUrl = 'https://fishjar.github.io/kiss-translator/options.html';

function createPage(url = 'https://example.com/') {
  const injector = environment(storage({ count: 0 })).runtime().coordinator.injectionService;
  const page = vm.createContext({ URL, location: new URL(url), console, setTimeout, clearTimeout });
  vm.runInContext(`
    var window = globalThis, self = window, top = window, parent = window;
    var probes = {}, document = { defaultView: window, head: {}, documentElement: {} };
    window.requireWindow = { method() { if (this !== window) throw Error('wrong receiver'); } }.method;
  `, page);
  vm.runInContext(injector.buildRuntimeFactoryInstallScript(), page);
  function inject(id, source, { grants = ['GM_getValue'], requires = [], phase = 'end', name = id } = {}) {
    const script = { ...installed(id, true, 0, 0, 0), name, grants, source, requireSources: requires,
      matches: ['https://*/*'], runAt: phase === 'start' ? 'document-start' : 'document-end' };
    const requests = [{ script, valueSnapshotLiteral: JSON.stringify({ who: id }),
      valueRevision: 1, bridgeToken: 'fixture-' + id }];
    vm.runInContext(phase === 'api' ? injector.buildDocumentStartApiScript(requests) :
      phase === 'start' ? injector.buildDocumentStartScript(requests) :
        injector.buildDocumentEndScript(requests), page);
    if (phase !== 'api') {
      const report = page.__airaUserScriptReports.at(-1);
      assert.equal(report.scriptId, id);
      assert.equal(report.success, true, report.errorMessage);
    }
  }
  return { page, inject };
}

test('delayed callbacks from dependencies, main scripts and menu commands retain the same script in either order', async () => {
  for (const pair of [['A', 'B'], ['B', 'A']]) {
    const { page, inject } = createPage();
    for (const [i, id] of pair.entries()) {
      inject(id, `
        const target = window;
        const who = GM_info.script.name;
        probes[who] = async () => {
          await Promise.resolve();
          return [readFromLibrary(), GM_info.script.name, window.GM_info.script.name,
            self.GM_script.name, globalThis.GM.info.script.name, window['GM_' + 'getValue']('who'),
            target?.GM_getValue('who'), await self.GM.getValue('who')];
        };
        window.GM_registerMenuCommand('Read', () => self.GM_getValue('who'));
      `, { grants: ['GM_getValue', 'GM_registerMenuCommand'], phase: i ? 'end' : 'start',
        requires: ['const readFromLibrary = () => globalThis.GM_getValue("who");'] });
    }
    for (const id of pair) {
      assert.deepEqual(Array.from(await page.probes[id]()), Array(8).fill(id));
      assert.equal(Object.values(page.__airaUserScriptMenus[id])[0].callback(), id);
    }
    for (const name of ['GM', 'GM_info', 'GM_getValue', 'GM_cookie', 'unsafeWindow']) {
      assert.equal(Object.hasOwn(page, name), false, name + ' must not be exported to an ordinary page');
    }
  }
});

test('ungranted scripts cannot inherit a later binding and the page keeps its own globals', () => {
  const { page, inject } = createPage();
  const original = page.GM_info = { script: { name: 'host' } };
  const hostRead = page.GM_getValue = () => 'host';
  inject('denied', `window.denied = () => globalThis.GM_getValue('who');`, { grants: ['none'] });
  inject('owner', `
    window.probe = () => [self.GM_getValue('who'), window.GM_info.script.name,
      unsafeWindow.GM_info.script.name, GM_xmlHttpRequest === GM_xmlhttpRequest,
      self.GM_xmlHttpRequest === GM_xmlhttpRequest, window.GM_cookie === GM.cookie];
  `);
  assert.throws(() => page.denied(), /Missing userscript grant: GM_getValue/);
  assert.deepEqual(Array.from(page.probe()), ['owner', 'owner', 'host', true, true, true]);
  assert.equal(page.GM_info, original);
  assert.equal(page.GM_getValue, hostRead);
});

test('per-script polyfills stay local while window methods, hooks and constructors retain their receiver', () => {
  const { page, inject } = createPage();
  inject('first', `
    const read = self.GM_getValue;
    window.GM_getValue = key => 'local-' + read(key);
    const hook = () => 1;
    globalThis.fetch = hook;
    window.check = () => {
      window.requireWindow();
      return ['GM_getValue' in window, globalThis.GM_getValue('who'), self.GM_getValue('who'),
        window === top.window, window === window.top, window === self, window.fetch === hook,
        new window.URL('https://example.com/').hostname];
    };
  `);
  inject('second', 'window.other = () => window.GM_getValue("who");');
  assert.deepEqual(Array.from(page.check()), [true, 'local-first', 'local-first', true, true, true, true, 'example.com']);
  assert.equal(page.other(), 'second');
  assert.equal(page.GM_getValue, undefined);
});

test('self/globalThis lookups leave native event.source and document.defaultView comparisons intact', () => {
  const { page, inject } = createPage();
  inject('first', `
    window.read = event => [event.source === window, document.defaultView === window,
      globalThis.GM.info.script.name, self.GM_getValue('who')];
  `);
  inject('second', 'window.read2 = () => GM_info.script.name;');
  assert.deepEqual(Array.from(page.read(vm.runInContext('({source:window})', page))), [true, true, 'first', 'first']);
});

test('the explicit standalone options bridge survives later unrelated injections', async () => {
  const { page, inject } = createPage(optionsUrl + '?mode=test#settings');
  vm.runInContext(`
    const messages = new Set();
    window.addEventListener = (name, fn) => { if (name === 'message') messages.add(fn); };
    window.removeEventListener = (name, fn) => messages.delete(fn);
    window.postMessage = data => messages.forEach(fn => fn({data}));
    window.MutationObserver = class { observe() {} };
    document.createElement = () => ({});
    document.documentElement.appendChild = node => window.eval(node.textContent);
  `, page);
  const options = { grants: ['unsafeWindow', 'GM_info', 'GM_getValue'], name: 'KISS Translator' };
  const src = 'window.APP_INFO = {}; window.unexpectedMain = true;';
  inject('settings', src, { ...options, phase: 'api' });
  const firstInfo = page.GM_info;
  assert.equal(firstInfo.script.name, 'KISS Translator');
  inject('settings', src, options);
  inject('other', 'window.other = () => window.GM_info.script.name;');
  assert.equal(page.other(), 'other');
  assert.equal(page.GM_info, firstInfo);
  assert.equal(page.GM.info.script.name, 'KISS Translator');
  assert.equal((await page.KISS_GM.getInfo()).script.name, 'KISS Translator');
  assert.equal(page.unexpectedMain, undefined);
});

test('computed GM names and descriptors resolve against the same script after a second injection', () => {
  const { page, inject } = createPage();
  inject('one', `
    const key = 'GM_' + 'info';
    const alias = window;
    window.dynamic = () => [alias[key], self[key], globalThis[key],
      Object.getOwnPropertyDescriptor(self, key).value].map(info => info.script.name);
  `);
  inject('two', 'window.check = () => window.GM_info.script.name;');
  assert.deepEqual(Array.from(page.dynamic()), Array(4).fill('one'));
});

test('the KISS page-only bridge is not attached to the rest of the web', () => {
  const { page, inject } = createPage();
  inject('settings', 'window.APP_INFO = {}; window.actualMain = true;', {
    grants: ['unsafeWindow', 'GM_info', 'GM_getValue'], name: 'KISS Translator'
  });
  assert.equal(page.actualMain, true);
  assert.equal(page.GM, undefined);
  assert.equal(page.GM_info, undefined);
  assert.equal(page.KISS_GM, undefined);
});
