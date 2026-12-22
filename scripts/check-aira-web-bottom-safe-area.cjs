const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const ts = require('./lib/deveco-typescript.cjs');
const root = path.resolve(__dirname, '../AiraBrowser/entry/src/main/ets');
let now = 10000;
let timerId = 0;
const timers = new Map();
const cache = new Map();
class Clock extends Date { static now() { return now; } }
function load(relative) {
  const filename = path.resolve(root, relative);
  if (cache.has(filename)) return cache.get(filename);
  const module = { exports: {} };
  cache.set(filename, module.exports);
  const code = ts.transpileModule(fs.readFileSync(filename, 'utf8'), {
    compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 }, fileName: filename
  }).outputText;
  vm.runInNewContext(code, {
    module, exports: module.exports, Date: Clock,
    setTimeout(fn, delay) { const id = ++timerId; timers.set(id, { fn, due: now + delay }); return id; },
    clearTimeout(id) { timers.delete(id); },
    $r: value => value,
    require(specifier) {
      if (specifier === '@ohos.url') return { default: { URL: { parseURL: value => new URL(value) } } };
      if (specifier === '@kit.ArkWeb') return { webview: {} };
      if (specifier === '@kit.ArkData') return { preferences: {} };
      if (specifier === '@kit.PerformanceAnalysisKit') return { hilog: { info() {}, warn() {}, error() {} } };
      assert.ok(specifier.startsWith('.'), `Unexpected dependency ${specifier}`);
      return load(path.relative(root, path.resolve(path.dirname(filename), `${specifier}.ets`)));
    }
  }, { filename });
  return module.exports;
}
async function advance(ms) {
  const until = now + ms;
  for (;;) {
    const next = [...timers].filter(([, timer]) => timer.due <= until).sort((a, b) => a[1].due - b[1].due)[0];
    if (!next) break;
    const [id, timer] = next;
    now = timer.due;
    timers.delete(id);
    timer.fn();
    for (let i = 0; i < 6; i++) await Promise.resolve();
  }
  now = until;
}
const { WebBottomSafeAreaScriptService } = load('services/web/WebBottomSafeAreaScriptService.ets');
const script = WebBottomSafeAreaScriptService.buildSampleScript();
// Controlled geometry fixtures execute the production detector, not a duplicate algorithm.
function fixture({ position = 'fixed', width = 390, barWidth = width, bottom = 800,
  barHeight = 60, count = 5, role = '', cursorTabs = false, hidden = false, dialog = false,
  overlay = false, stickyBottom = '0px', viewportHeight = 800, nested = false,
  barPointerEvents = 'auto' } = {}) {
  const nodes = [];
  function node(tagName, left, top, w, h, parent, attrs = {}, style = {}) {
    const item = {
      tagName, nodeType: 1, isConnected: true, parentElement: parent, attrs, children: [], disabled: false,
      style: { position: 'static', display: 'block', visibility: 'visible', opacity: '1',
        pointerEvents: 'auto', cursor: 'auto', bottom: 'auto', ...style },
      getBoundingClientRect: () => ({ left, top, width: w, height: h, right: left + w, bottom: top + h }),
      getAttribute: key => attrs[key] ?? null,
      hasAttribute: key => key in attrs,
      contains(other) { for (; other; other = other.parentElement) if (other === this) return true; return false; },
      closest: () => dialog ? {} : null
    };
    if (parent) parent.children.push(item);
    nodes.push(item);
    return item;
  }
  const body = node('BODY', 0, 0, width, viewportHeight, null);
  const bar = node('NAV', 0, bottom - barHeight, barWidth, barHeight, body, { role },
    { position, bottom: stickyBottom, display: hidden ? 'none' : 'block', pointerEvents: barPointerEvents });
  for (let i = 0; i < count; i++) {
    const control = node(cursorTabs ? 'DIV' : 'A', i * barWidth / count, bottom - barHeight,
      barWidth / count, barHeight, bar, cursorTabs ? {} : { href: `/tab/${i}` },
      cursorTabs ? { cursor: 'pointer' } : {});
    if (nested) node('SPAN', i * barWidth / count + 4, bottom - barHeight + 4,
      barWidth / count - 8, barHeight - 8, control, {}, { cursor: 'pointer' });
  }
  if (overlay) node('DIV', 0, 0, width, viewportHeight, body);
  let hitTests = 0;
  const document = {
    hidden: false, fullscreenElement: null, body, documentElement: { clientWidth: width },
    elementFromPoint(x, y) {
      hitTests++;
      return [...nodes].reverse().find(item => {
        if (!item.isConnected || bar.contains(item) && (!bar.isConnected || bar.style.display === 'none')) return false;
        const r = item.getBoundingClientRect();
        return x >= r.left && x < r.right && y >= r.top && y < r.bottom;
      }) || null;
    },
    createTreeWalker(parent) {
      const list = nodes.filter(item => item !== parent && parent.contains(item));
      let index = 0;
      return { nextNode: () => list[index++] || null };
    }
  };
  const window = { innerHeight: viewportHeight, visualViewport: { scale: 1, height: viewportHeight } };
  const performance = { now: () => 0 };
  const run = () => vm.runInNewContext(script, { document, window, performance, getComputedStyle: node => node.style });
  return { run, document, window, performance, bar, body, node, hits: () => hitTests };
}
assert.equal(fixture().run(), 'detected', 'five-tab bottom navigation');
assert.equal(fixture({ barPointerEvents: 'none' }).run(), 'detected', 'pointer-events-none bottom capsule');
assert.equal(fixture({ nested: true }).run(), 'detected', 'nested icon/label targets are deduplicated');
assert.equal(fixture({ cursorTabs: true }).run(), 'detected', 'framework div tabs');
assert.equal(fixture({ viewportHeight: 699, bottom: 699 }).run(), 'detected', 'still detected after reserving 101vp');
assert.equal(fixture({ position: 'sticky' }).run(), 'detected');
assert.equal(fixture({ position: 'sticky', stickyBottom: 'auto' }).run(), 'absent');
for (const options of [
  { position: 'static' }, { position: 'absolute' }, { count: 1 }, { barWidth: 50 },
  { bottom: 60 }, { barHeight: 300 }, { hidden: true }, { dialog: true }, { overlay: true },
  { position: 'sticky', bottom: 750 }
]) assert.equal(fixture(options).run(), 'absent', JSON.stringify(options));
const zoom = fixture(); zoom.window.visualViewport.scale = 2;
assert.equal(zoom.run(), 'suspended');
const keyboard = fixture(); keyboard.window.visualViewport.height = 440;
assert.equal(keyboard.run(), 'suspended');
const background = fixture(); background.document.hidden = true;
assert.equal(background.run(), 'suspended');
const expensive = fixture();
let elapsed = 0; expensive.performance.now = () => (elapsed += 5);
assert.equal(expensive.run(), 'deferred', 'exhausted time budget yields without changing detection state');
const bounded = fixture({ position: 'static' }); bounded.run();
assert.ok(bounded.hits() <= 20, 'normal pages use a bounded number of hit-tests');

// Fullscreen editor: fixed shell, optional inner dialog, static submit row.
function editorFixture({
  width = 390, viewportHeight = 800, overlayHeight = 800, overlayBottom = 800,
  rowHeight = 44, rowGap = 6, count = 1, dialog = true, disabled = false,
  shellScroll = 0, midScroll = 0, cover = false, shellPosition = 'fixed',
  bodyPosition = 'static', bodyTop = 0, bodyHeight = viewportHeight,
  rowPosition = 'static', controlWidth = 120
} = {}) {
  const nodes = [];
  function node(tagName, left, top, w, h, parent, attrs = {}, style = {}) {
    const item = {
      tagName, nodeType: 1, isConnected: true, parentElement: parent, attrs, children: [],
      disabled: false, scrollTop: 0, scrollLeft: 0,
      style: { position: 'static', display: 'block', visibility: 'visible', opacity: '1',
        pointerEvents: 'auto', cursor: 'auto', bottom: 'auto', ...style },
      getBoundingClientRect: () => ({ left, top, width: w, height: h, right: left + w, bottom: top + h }),
      getAttribute: key => attrs[key] ?? null,
      hasAttribute: key => Object.prototype.hasOwnProperty.call(attrs, key),
      contains(other) { for (; other; other = other.parentElement) if (other === this) return true; return false; },
      closest() {
        for (let current = this; current; current = current.parentElement) {
          if (current.tagName === 'DIALOG' || current.attrs.role === 'dialog' ||
            current.attrs['aria-modal'] === 'true') return current;
        }
        return null;
      }
    };
    if (parent) parent.children.push(item);
    nodes.push(item);
    return item;
  }
  const body = node('BODY', 0, bodyTop, width, bodyHeight, null, {}, { position: bodyPosition });
  const shell = node('DIV', 0, overlayBottom - overlayHeight, width, overlayHeight, body,
    { id: 'reply-control' }, { position: shellPosition });
  shell.scrollTop = shellScroll;
  const sheet = node('DIV', 0, overlayBottom - overlayHeight, width, overlayHeight, shell,
    dialog ? { role: 'dialog' } : {});
  const mid = node('DIV', 0, overlayBottom - overlayHeight, width, overlayHeight, sheet);
  mid.scrollTop = midScroll;
  const rowBottom = overlayBottom - rowGap;
  const row = node('DIV', 0, rowBottom - rowHeight, width, rowHeight, mid, { class: 'submit-panel' },
    { position: rowPosition });
  for (let i = 0; i < count; i++) {
    const control = node('BUTTON', controlWidth >= width ? 0 : width - controlWidth - 16,
      rowBottom - rowHeight + 4, Math.min(controlWidth, width), Math.min(36, rowHeight), row);
    if (disabled) control.disabled = true;
  }
  if (cover) node('DIV', 0, rowBottom - rowHeight, width, rowHeight, body);
  const document = {
    hidden: false, fullscreenElement: null, body, documentElement: { clientWidth: width },
    elementFromPoint(x, y) {
      return [...nodes].reverse().find(item => {
        if (!item.isConnected || item.style.display === 'none') return false;
        const rect = item.getBoundingClientRect();
        return x >= rect.left && x < rect.right && y >= rect.top && y < rect.bottom;
      }) || null;
    },
    createTreeWalker(parent) {
      const list = nodes.filter(item => item !== parent && parent.contains(item));
      let index = 0;
      return { nextNode: () => list[index++] || null };
    }
  };
  const window = { innerHeight: viewportHeight, visualViewport: { scale: 1, height: viewportHeight } };
  const performance = { now: () => 0 };
  return { run: () => vm.runInNewContext(script, {
    document, window, performance, getComputedStyle: item => item.style
  }) };
}
assert.equal(editorFixture().run(), 'detected', 'fullscreen editor submit row inside an inner dialog');
assert.equal(editorFixture({ disabled: true }).run(), 'detected', 'disabled submit button is still covered');
assert.equal(editorFixture({ dialog: false }).run(), 'detected', 'overlay action row does not require a dialog');
assert.equal(editorFixture({ rowPosition: 'fixed' }).run(), 'detected', 'fixed single-button row inside a tall dialog');
assert.equal(editorFixture({ controlWidth: 390 }).run(), 'detected', 'full-width submit button');
assert.equal(editorFixture({ rowGap: 40 }).run(), 'detected', 'editor safe-area padding stays inside 48px');
for (const options of [
  { shellScroll: 24 }, { midScroll: 24 }, { count: 0 }, { overlayHeight: 160 },
  { bodyPosition: 'fixed', shellPosition: 'static', bodyTop: -1200, bodyHeight: 3000 },
  { rowGap: 64 }, { shellPosition: 'static' }, { cover: true },
  { overlayBottom: 700, overlayHeight: 700 }
]) assert.equal(editorFixture(options).run(), 'absent', `editor ${JSON.stringify(options)}`);
assert.equal(editorFixture({ bodyPosition: 'fixed', shellPosition: 'static' }).run(), 'detected',
  'body locked as the full-viewport shell still exposes its bottom action row');
assert.equal(editorFixture({ shellPosition: 'absolute' }).run(), 'detected',
  'absolute full-screen shell still exposes its bottom action row');

// Chat composer: absolute viewport shell, scrolled transcript, sticky footer taller than a bar.
function chatFixture({ shellPosition = 'absolute', listScroll = 480, pin = true,
  composerHeight = 180, rowHeight = 56, caveatHeight = 28, shellHeight = 800 } = {}) {
  const width = 390;
  const viewportHeight = 800;
  const nodes = [];
  function node(tagName, left, top, w, h, parent, attrs = {}, style = {}) {
    const item = {
      tagName, nodeType: 1, isConnected: true, parentElement: parent, attrs, children: [],
      disabled: false, scrollTop: 0, scrollLeft: 0,
      style: { position: 'static', display: 'block', visibility: 'visible', opacity: '1',
        pointerEvents: 'auto', cursor: 'auto', bottom: 'auto', ...style },
      getBoundingClientRect: () => ({ left, top, width: w, height: h, right: left + w, bottom: top + h }),
      getAttribute: key => attrs[key] ?? null,
      hasAttribute: key => Object.prototype.hasOwnProperty.call(attrs, key),
      contains(other) { for (; other; other = other.parentElement) if (other === this) return true; return false; },
      closest: () => null
    };
    if (parent) parent.children.push(item);
    nodes.push(item);
    return item;
  }
  const body = node('BODY', 0, 0, width, viewportHeight, null);
  const shell = node('DIV', 0, viewportHeight - shellHeight, width, shellHeight, body, {},
    { position: shellPosition });
  const column = node('DIV', 0, 0, width, viewportHeight, shell, {}, { position: 'relative' });
  const list = node('DIV', 0, 0, width, viewportHeight, column);
  list.scrollTop = listScroll;
  const composerTop = viewportHeight - composerHeight;
  const composer = node('DIV', 16, composerTop, width - 32, composerHeight, list, {},
    pin ? { position: 'sticky', bottom: '0px' } : {});
  const rowBottom = viewportHeight - caveatHeight;
  const row = node('DIV', 16, rowBottom - rowHeight, width - 32, rowHeight, composer);
  const send = node('BUTTON', width - 16 - 36 - 12, rowBottom - rowHeight + 10, 36, 36, row);
  send.disabled = true;
  node('DIV', 16, viewportHeight - caveatHeight, width - 32, caveatHeight, composer);
  const document = {
    hidden: false, fullscreenElement: null, body, documentElement: { clientWidth: width },
    elementFromPoint(x, y) {
      return [...nodes].reverse().find(item => {
        if (!item.isConnected || item.style.display === 'none') return false;
        const rect = item.getBoundingClientRect();
        return x >= rect.left && x < rect.right && y >= rect.top && y < rect.bottom;
      }) || null;
    },
    createTreeWalker(parent) {
      const listItems = nodes.filter(item => item !== parent && parent.contains(item));
      let index = 0;
      return { nextNode: () => listItems[index++] || null };
    }
  };
  const window = { innerHeight: viewportHeight, visualViewport: { scale: 1, height: viewportHeight } };
  return {
    run: () => vm.runInNewContext(script, {
      document, window, performance: { now: () => 0 }, getComputedStyle: item => item.style
    })
  };
}
assert.equal(chatFixture().run(), 'detected', 'scrolled chat keeps its sticky composer clear');
assert.equal(chatFixture({ shellPosition: 'static' }).run(), 'absent', 'static page with a scrolled footer');
assert.equal(chatFixture({ pin: false }).run(), 'absent', 'unpinned row only visible because the list is scrolled');
assert.equal(chatFixture({ shellHeight: 160 }).run(), 'absent', 'short absolute sheet is not a chat shell');

function composerFixture({
  position = 'fixed', width = 390, viewportHeight = 800, field = 'TEXTAREA',
  fieldWidth = 320, fieldHeight = 44, gap = 0, shell = false, scrolled = false
} = {}) {
  const nodes = [];
  function node(tagName, left, top, w, h, parent, attrs = {}, style = {}) {
    const item = {
      tagName, nodeType: 1, isConnected: true, parentElement: parent, attrs, children: [],
      disabled: false, scrollTop: 0, scrollLeft: 0,
      style: { position: 'static', display: 'block', visibility: 'visible', opacity: '1',
        pointerEvents: 'auto', cursor: 'auto', bottom: 'auto', ...style },
      getBoundingClientRect: () => ({ left, top, width: w, height: h, right: left + w, bottom: top + h }),
      getAttribute: key => attrs[key] ?? null,
      hasAttribute: key => Object.prototype.hasOwnProperty.call(attrs, key),
      contains(other) { for (; other; other = other.parentElement) if (other === this) return true; return false; },
      closest: () => null
    };
    if (parent) parent.children.push(item);
    nodes.push(item);
    return item;
  }
  const body = node('BODY', 0, 0, width, viewportHeight, null);
  const host = shell
    ? node('DIV', 0, 0, width, viewportHeight, body, {}, { position: 'static', height: '100vh' })
    : body;
  const top = viewportHeight - gap - fieldHeight;
  const fieldNode = node(field, (width - fieldWidth) / 2, top, fieldWidth, fieldHeight, host,
    field === 'DIV' ? { contenteditable: 'true' } : {},
    { position, bottom: position === 'static' ? 'auto' : '0px' });
  if (scrolled) host.scrollTop = 240;
  const document = {
    hidden: false, fullscreenElement: null, body, documentElement: { clientWidth: width },
    elementFromPoint(x, y) {
      return [...nodes].reverse().find(item => {
        const rect = item.getBoundingClientRect();
        return x >= rect.left && x < rect.right && y >= rect.top && y < rect.bottom;
      }) || null;
    },
    createTreeWalker(parent) {
      const list = nodes.filter(item => item !== parent && parent.contains(item));
      let index = 0;
      return { nextNode: () => list[index++] || null };
    }
  };
  const window = { innerHeight: viewportHeight, visualViewport: { scale: 1, height: viewportHeight } };
  return {
    run: () => vm.runInNewContext(script, {
      document, window, performance: { now: () => 0 }, getComputedStyle: item => item.style
    }),
    field: fieldNode
  };
}
assert.equal(composerFixture().run(), 'detected', 'fixed textarea composer');
assert.equal(composerFixture({ field: 'DIV' }).run(), 'detected', 'contenteditable composer');
assert.equal(composerFixture({ position: 'static', shell: true }).run(), 'detected',
  'normal-flow composer in a full-viewport shell');
assert.equal(composerFixture({ position: 'static', shell: true, scrolled: true }).run(), 'absent',
  'scrolled shell is not a pinned composer');
assert.equal(composerFixture({ gap: 180 }).run(), 'absent', 'editor away from the toolbar zone');
assert.equal(composerFixture({ fieldWidth: 40 }).run(), 'absent', 'tiny field is not a composer');

const { BrowserWebViewportCoordinator: Viewport } = load('core/browser/BrowserWebViewportCoordinator.ets');
const geometry = { hostHeightPx: 844, visualTopInsetPx: 40, visualBottomInsetPx: 101,
  fullViewport: false, largeScreenShellActive: false, nativeVideoTakeoverActive: false };
assert.equal(Viewport.resolvePresentation(geometry).contentHeightPx, 703);
assert.equal(Viewport.resolvePresentation({ ...geometry, visualBottomInsetPx: 0 }).contentHeightPx, 804);
assert.equal(Viewport.resolvePresentation({ ...geometry, fullViewport: true }).contentHeightPx, 844);
assert.equal(Viewport.resolvePresentation({ ...geometry, largeScreenShellActive: true }).fillParentHeight, true);
assert.equal(Viewport.resolvePresentation({ ...geometry, nativeVideoTakeoverActive: true }).fillParentHeight, true);

const { BrowserWebBottomSafeAreaCoordinator } = load('core/browser/BrowserWebBottomSafeAreaCoordinator.ets');
function events(target) {
  const listeners = new Map();
  target.addEventListener = (name, fn) => { if (!listeners.has(name)) listeners.set(name, new Set()); listeners.get(name).add(fn); };
  target.removeEventListener = (name, fn) => listeners.get(name)?.delete(fn);
  target.dispatch = (name, extra = {}) => { for (const fn of [...(listeners.get(name) || [])]) fn({ type: name, target, ...extra }); };
  target.listenerCount = () => [...listeners.values()].reduce((sum, set) => sum + set.size, 0);
}
function page(options) {
  const f = fixture(options);
  events(f.window); events(f.document); events(f.window.visualViewport);
  f.window.top = f.window;
  const signals = [];
  f.window.__airaPageBehaviorNativeBridge = { onSignal: payload => signals.push(JSON.parse(payload)) };
  let mutation;
  let resize;
  const context = vm.createContext({ document: f.document, window: f.window, performance: f.performance,
    getComputedStyle: node => node.style, Date: Clock,
    setTimeout(fn, delay) { const id = ++timerId; timers.set(id, { fn, due: now + delay }); return id; },
    clearTimeout(id) { timers.delete(id); },
    MutationObserver: class { constructor(fn) { this.fn = fn; mutation = this; } observe() { this.active = true; } disconnect() { this.active = false; } },
    ResizeObserver: class { constructor(fn) { this.fn = fn; resize = this; } observe() { this.active = true; } disconnect() { this.active = false; } }
  });
  const run = source => vm.runInContext(source, context);
  run(WebBottomSafeAreaScriptService.buildInstallScript('test-document'));
  return { ...f, signals, run,
    mutate(records) { if (mutation?.active) mutation.fn(records); },
    resize() { if (resize?.active) resize.fn([]); },
    command(name) { run(WebBottomSafeAreaScriptService.buildCommandScript('test-document', name)); }
  };
}
function runtime() {
  const scripts = [];
  const controller = { runJavaScript(script) { scripts.push(script); return Promise.resolve(''); } };
  const facts = { tabId: 'a', url: 'https://example.test/', controller, eligible: true,
    suspended: false, insetSuppressed: false, systemBottomInsetVp: 24 };
  const updates = [];
  const coordinator = new BrowserWebBottomSafeAreaCoordinator({ readFacts: () => facts,
    applyBottomInset: inset => updates.push(inset) });
  return { coordinator, facts, updates, scripts,
    token(tab = facts.tabId) { return coordinator.sessions.get(tab)?.token; },
    signal(result, overrides = {}) {
      const session = coordinator.sessions.get(facts.tabId);
      return coordinator.handleSignal(facts.tabId, JSON.stringify({ kind: 'bottom-safe-area',
        token: session.token, sequence: session.sequence + 1, result, ...overrides }));
    }
  };
}
(async () => {
  // A native inset protects controls without installing a page observer or a DOM spacer.
  const login = runtime();
  login.facts.url = 'https://passport.weibo.com/login';
  login.coordinator.setVisible(true);
  login.coordinator.setEnabled(true);
  login.coordinator.requestCheck('a');
  await advance(900);
  assert.equal(login.scripts.length, 0, 'no bottom bar observer on sign-in pages');
  assert.deepEqual(login.updates, [101]);
  login.facts.insetSuppressed = true;
  login.coordinator.reconcile();
  assert.equal(login.updates.at(-1), 0, 'keyboard still owns the bottom inset');
  login.facts.insetSuppressed = false;
  login.facts.url = 'https://m.weibo.cn/';
  login.coordinator.handleDocumentBegin('a');
  login.coordinator.requestCheck('a');
  assert.equal(login.scripts.length, 1, 'the next document resumes normal detection');
  login.coordinator.dispose();

  const { BrowserWebToolbarClearanceCoordinator } = load('core/browser/BrowserWebToolbarClearanceCoordinator.ets');
  const { JSDOM } = require('jsdom');
  const scheduled = [];
  let targetUrl = 'https://passport.weibo.cn/';
  const toolbar = new BrowserWebToolbarClearanceCoordinator({
    readFacts: () => ({ tabId: 'a', overlayActive: true, viewportReserved: false, bottomLiftVp: 0 }),
    resolvePageUrl: () => targetUrl,
    runScript: (id, code) => scheduled.push(code)
  });
  toolbar.apply('a', true);
  assert.equal(scheduled.length, 0, 'forced lifecycle callbacks also skip the sign-in document');
  targetUrl = 'https://m.weibo.cn/?next=https://passport.weibo.cn/';
  toolbar.apply('a');
  assert.equal(scheduled.length, 1);
  const { WebToolbarClearanceScriptService } = load('services/web/WebToolbarClearanceScriptService.ets');
  const remove = WebToolbarClearanceScriptService.buildApplyScript(0);
  const dom = new JSDOM('<body><main></main></body>', {
    url: 'https://passport.weibo.com/', runScripts: 'outside-only'
  });
  try {
    const w = dom.window;
    for (const source of [scheduled[0], remove]) {
      w.eval(source);
      assert.equal(w.__airaToolbarClearance, undefined, 'late apply and removal leave no runtime');
      assert.equal(w.document.getElementById('aira-toolbar-clearance'), null);
    }
    dom.reconfigure({ url: targetUrl });
    w.eval(remove);
    assert.equal(w.__airaToolbarClearance, undefined, 'nothing to remove on a fresh page');
    w.eval(scheduled[0]);
    assert.ok(w.document.getElementById('aira-toolbar-clearance'));
    w.eval(remove);
    assert.equal(w.document.getElementById('aira-toolbar-clearance'), null, 'existing spacers can still be removed');
  } finally {
    dom.window.close();
  }

  const feed = new JSDOM('<html><body><main></main></body></html>', {
    url: 'https://feed.example.test/', runScripts: 'outside-only'
  });
  try {
    const w = feed.window;
    const d = w.document;
    const getStyle = w.getComputedStyle.bind(w);
    let styles = 0, heights = 0;
    w.getComputedStyle = node => { styles++; return getStyle(node); };
    w.Date.now = () => now;
    w.setTimeout = (fn, delay) => { const id = ++timerId; timers.set(id, { fn, due: now + delay }); return id; };
    w.clearTimeout = id => timers.delete(id);
    for (const node of [d.documentElement, d.body]) {
      for (const property of ['scrollHeight', 'clientHeight']) {
        Object.defineProperty(node, property, { get() { heights++; return 800; } });
      }
    }
    d.documentElement.style.scrollPaddingBottom = '7px';
    w.eval(scheduled[0]);
    const spacer = () => d.getElementById('aira-toolbar-clearance');
    const original = spacer();
    assert.ok(original);
    heights = styles = 0;
    const overlay = d.createElement('aside');
    for (let i = 0; i < 120; i++) {
      if (i % 2) overlay.remove(); else d.body.append(overlay);
      await Promise.resolve();
      await advance(16);
    }
    assert.equal(spacer(), original);
    assert.equal(heights + styles, 0, 'unrelated body churn performs no synchronous layout reads');
    await advance(300);
    assert.ok(styles <= 2 && heights === 0, 'coalesce the layout check and skip unlocked height reads');
    console.log('120 toolbar mutation batches, styles=' + styles + ', height reads=' + heights);
    d.body.style.display = 'grid';
    await Promise.resolve(); await advance(300);
    assert.equal(spacer(), null, 'a grid must not gain a sibling column');
    assert.equal(d.documentElement.style.scrollPaddingBottom, '7px');
    d.body.style.cssText = 'display:flex;flex-direction:column;overflow-y:hidden';
    await Promise.resolve(); await advance(300);
    assert.equal(spacer(), null, 'a modal locked the viewport');
    d.body.style.overflowY = 'auto';
    await Promise.resolve(); await advance(300);
    assert.ok(spacer(), 'unlock restores the extra scroll range');
    const existing = spacer();
    d.body.style.overflowY = 'hidden';
    await Promise.resolve(); await advance(300);
    assert.equal(spacer(), existing, 'a transient scroll lock leaves existing scroll geometry intact');
    d.body.style.overflowY = 'auto';
    d.body.style.flexDirection = 'row';
    for (let i = 0; i < 160; i++) {
      if (i % 2) overlay.remove(); else d.body.append(overlay);
      await Promise.resolve(); await advance(16);
    }
    assert.equal(spacer(), null, 'continuous child churn cannot starve a layout change');
    d.body.style.flexDirection = 'column';
    await Promise.resolve(); await advance(300);
    assert.ok(spacer());
    spacer().remove();
    await Promise.resolve(); await advance(50);
    assert.ok(spacer(), 'recover promptly when the framework removed the spacer');
    d.body.replaceWith(d.createElement('body'));
    await Promise.resolve(); await advance(50);
    assert.equal(spacer()?.parentNode, d.body, 'follow replacement bodies');
    d.body.append(overlay);
    await Promise.resolve();
    w.eval(remove);
    await advance(500);
    assert.equal(spacer(), null);
    assert.equal(timers.size, 0, 'removal cancels pending verification');
  } finally {
    feed.window.close();
  }

  // Use actual mutation delivery. Counting only hit-tests misses the cost of
  // receiving every unrelated feed update and filtering it in JavaScript.
  const live = new JSDOM('<head><style>nav{bottom:0}</style></head><body><main>1</main><aside></aside></body>', {
    url: 'https://feed.example.test/', runScripts: 'outside-only', pretendToBeVisual: true
  });
  try {
    const w = live.window, d = w.document;
    const list = d.querySelector('main');
    const parent = d.querySelector('aside');
    const signals = [];
    let deliveries = 0, bounds = 0;
    w.MutationObserver = class extends w.MutationObserver {
      constructor(fn) { super(records => { deliveries++; fn(records); }); }
    };
    w.__airaPageBehaviorNativeBridge = { onSignal: raw => signals.push(JSON.parse(raw).result) };
    w.performance.now = () => 0;
    w.Date.now = () => now;
    w.setTimeout = (fn, delay) => { const id = ++timerId; timers.set(id, { fn, due: now + delay }); return id; };
    w.clearTimeout = id => timers.delete(id);
    Object.defineProperty(d.documentElement, 'clientWidth', { value: 390 });
    w.innerHeight = 800;
    let field = d.createElement('textarea');
    field.style.position = 'fixed';
    field.getBoundingClientRect = () => {
      bounds++;
      return { width: 350, height: 68, top: 732, bottom: 800, left: 20, right: 370 };
    };
    w.getComputedStyle = node => ({ position: node.style.position, opacity: '1',
      display: node.closest('[hidden]') ? 'none' : 'block', visibility: 'visible' });
    d.elementFromPoint = () => field.isConnected ? field : null;
    const tick = async ms => { await Promise.resolve(); await advance(ms); };
    w.eval(WebBottomSafeAreaScriptService.buildInstallScript('live'));
    await tick(300);
    assert.deepEqual(signals, ['absent']);
    for (let i = 0; i < 120; i++) { list.firstChild.data = String(i); await tick(16); }
    const textDeliveries = deliveries;
    parent.append(field);
    await tick(400);
    assert.equal(signals.at(-1), 'detected', 'late fixed input without a button or a class');
    const cachedDeliveries = deliveries;
    for (let i = 0; i < 120; i++) {
      list.style.transform = 'translateY(' + i + 'px)';
      list.append(d.createElement('a'));
      await tick(16);
    }
    console.log('120 text / 120 cached feed batches, observer callbacks=' +
      textDeliveries + '/' + (deliveries - cachedDeliveries));
    assert.equal(textDeliveries, 0);
    assert.equal(deliveries, cachedDeliveries);
    const cachedBounds = bounds;
    d.querySelector('style').firstChild.data = 'nav{bottom:2px}';
    await tick(400);
    assert.ok(bounds > cachedBounds, 'stylesheet text changes still invalidate the candidate');
    const replacement = d.createElement('div');
    d.body.append(replacement);
    replacement.append(field);
    await tick(400);
    replacement.hidden = true;
    await tick(750);
    assert.equal(signals.at(-1), 'absent', 'reparenting refreshes the watched ancestor chain');
    const beforeScroll = deliveries;
    d.dispatchEvent(new w.Event('touchstart'));
    for (let i = 0; i < 120; i++) { list.className = 'row-' + i; await tick(16); }
    replacement.hidden = false;
    await tick(100);
    assert.ok(deliveries - beforeScroll <= 1, 'one dirty notification covers the whole gesture');
    assert.equal(signals.at(-1), 'absent');
    d.dispatchEvent(new w.Event('touchend'));
    await tick(700);
    assert.equal(signals.at(-1), 'detected', 'recheck the final gesture state');
    replacement.remove();
    await tick(750);
    assert.equal(signals.at(-1), 'absent', 'removing an ancestor releases the reserve');
    parent.append(field);
    await tick(400);
    assert.equal(signals.at(-1), 'detected', 'discovery resumes after removal');
    const beforeRoute = signals.length;
    const nextRoot = parent.cloneNode(true);
    const nextField = nextRoot.querySelector('textarea');
    nextField.getBoundingClientRect = field.getBoundingClientRect;
    field = nextField;
    parent.replaceWith(nextRoot);
    await tick(700);
    assert.equal(signals.length, beforeRoute, 'SPA replacement keeps the existing reserve');
    nextRoot.hidden = true;
    await tick(750);
    assert.equal(signals.at(-1), 'absent', 'the new SPA subtree is observed independently');
    w.eval(WebBottomSafeAreaScriptService.buildCommandScript('live', 'dispose'));
  } finally {
    live.window.close();
  }

  const p = page();
  await advance(120);
  assert.deepEqual(p.signals.map(s => s.result), ['detected'], 'initial event finds a bar without waiting seconds');
  const initialHits = p.hits();
  await advance(120000);
  assert.equal(p.hits(), initialHits, 'idle documents perform zero recurring DOM scans');
  assert.equal(timers.size, 0, 'no idle polling timers');
  p.run(WebBottomSafeAreaScriptService.buildInstallScript('test-document'));
  await advance(300);
  assert.equal(p.signals.length, 1, 'duplicate lifecycle install must not republish the same result');
  const afterRecheck = p.hits();
  const news = p.node('ARTICLE', 0, 100, 390, 100, p.body);
  for (let i = 0; i < 100; i++) p.mutate([{ type: 'childList', target: news, addedNodes: [] }]);
  await advance(1000);
  assert.equal(p.hits(), afterRecheck, 'unrelated feed updates do not recheck a cached bar');
  p.document.dispatch('touchstart');
  p.bar.style.display = 'none';
  p.mutate([{ type: 'attributes', target: p.bar }]);
  await advance(5000);
  assert.equal(p.hits(), afterRecheck, 'held finger blocks page geometry reads');
  p.document.dispatch('touchend');
  for (let i = 0; i < 10; i++) { p.document.dispatch('scroll'); await advance(100); }
  assert.equal(p.hits(), afterRecheck, 'nested/inertial scroll postpones pending checks');
  await advance(1200);
  assert.deepEqual(p.signals.map(s => s.result), ['detected', 'absent'], 'confirmed hidden bar releases inset');
  p.bar.style.display = 'block';
  for (let i = 0; i < 100; i++) p.mutate([{ type: 'childList', target: p.body, addedNodes: [p.bar] }]);
  await advance(300);
  assert.deepEqual(p.signals.map(s => s.result), ['detected', 'absent', 'detected'], 'dynamic bar is found from coalesced mutations');
  const dynamicHits = p.hits();
  p.resize(); p.window.dispatch('resize'); await advance(300);
  assert.equal(p.signals.length, 3, 'native signals are deduplicated');
  assert.ok(p.hits() - dynamicHits < 10, 'cached element validation avoids repeating all bottom hit tests');
  p.command('pause');
  const pausedHits = p.hits();
  p.mutate([{ type: 'attributes', target: p.bar }]); p.window.dispatch('resize');
  await advance(60000);
  assert.equal(p.hits(), pausedHits, 'settings/background pauses observers and work');
  assert.equal(p.document.listenerCount(), 1, 'only lifecycle listener remains paused');
  p.command('resume'); await advance(120);
  assert.ok(p.hits() > pausedHits);
  p.document.hidden = true; p.document.dispatch('visibilitychange');
  const hiddenHits = p.hits(); await advance(60000); assert.equal(p.hits(), hiddenHits);
  p.document.hidden = false; p.document.dispatch('visibilitychange'); await advance(300);
  p.window.dispatch('pagehide');
  assert.equal(timers.size, 0);
  p.window.dispatch('pageshow'); await advance(300);
  p.command('dispose');
  assert.equal(p.document.listenerCount() + p.window.listenerCount() + p.window.visualViewport.listenerCount(), 0);
  assert.equal(timers.size, 0, 'disable removes timers and all listeners');

  const late = page({ hidden: true }); await advance(120);
  assert.equal(late.signals.at(-1).result, 'absent');
  let readAddedNodes = 0;
  const hugeTextBatch = new Proxy({ length: 1000000 }, { get(target, key) {
    if (key === 'length') return target.length;
    readAddedNodes++; return { nodeType: 3 };
  } });
  late.mutate([{ type: 'childList', target: late.body, addedNodes: hugeTextBatch }]);
  assert.ok(readAddedNodes <= 16, 'large text-only mutation batches have a strict callback work bound');
  late.bar.style.display = 'block';
  late.mutate([{ type: 'attributes', target: late.bar }]); await advance(300);
  assert.equal(late.signals.at(-1).result, 'detected', 'previously absent page reacts to a late bar');
  late.bar.isConnected = false;
  late.mutate([{ type: 'childList', target: late.body, addedNodes: [] }]); await advance(650);
  assert.equal(late.signals.at(-1).result, 'absent', 'removal of cached element is detected');
  late.command('dispose');

  const animated = page({ hidden: true });
  await advance(300);
  const article = animated.node('DIV', 0, 100, 390, 100, animated.body);
  const firstPass = animated.hits();
  for (let i = 0; i < 600; i++) {
    animated.mutate([{ type: 'attributes', attributeName: i % 2 ? 'style' : 'class', target: article }]);
    await advance(16);
  }
  const repeatHits = animated.hits() - firstPass;
  assert.ok(repeatHits <= firstPass * 6, 'avoid a full bottom scan every 300 ms of unrelated animation');
  console.log('600 animation batches, additional bottom hit tests=' + repeatHits);
  animated.bar.style.display = 'block';
  animated.mutate([{ type: 'attributes', target: animated.bar, attributeName: 'class' }]);
  await advance(320);
  assert.equal(animated.signals.at(-1).result, 'detected', 'a real bar preempts the fallback delay');
  animated.command('dispose');

  const anonymous = page({ hidden: true });
  await advance(300);
  const parent = anonymous.node('DIV', 0, 0, 390, 0, anonymous.body);
  anonymous.bar.parentElement = parent;
  anonymous.bar.tagName = 'DIV';
  anonymous.bar.style.display = 'block';
  anonymous.mutate([{ type: 'attributes', target: parent, attributeName: 'class' }]);
  await advance(350);
  assert.equal(anonymous.signals.at(-1).result, 'detected', 'unmarked overlays still get one quiet check');
  anonymous.command('dispose');

  const popup = page({ hidden: true });
  await advance(300);
  popup.bar.tagName = 'DIV';
  popup.bar.style.display = 'block';
  popup.mutate([{ type: 'attributes', target: popup.bar, attributeName: 'style' }]);
  const moving = popup.node('DIV', 0, 0, 160, 30, popup.body);
  for (let i = 0; i < 24; i++) {
    popup.mutate([{ type: 'attributes', target: moving, attributeName: 'style' }]);
    await advance(16);
  }
  assert.equal(popup.signals.at(-1).result, 'detected', 'a positioned popup preempts unrelated animation');
  popup.command('dispose');

  const exhausted = page();
  let cost = 0; exhausted.performance.now = () => (cost += 5);
  await advance(10000);
  assert.equal(exhausted.signals.length, 0, 'budget exhaustion does not discard prior state');
  assert.equal(timers.size, 0, 'budget retries end instead of becoming polling');
  exhausted.command('dispose');

  // Run both production layers together through the actual tagged bridge protocol.
  const integratedPage = page(); integratedPage.command('dispose');
  const integratedFacts = { tabId: 'integrated', url: 'https://example.test/',
    controller: { runJavaScript: source => Promise.resolve(integratedPage.run(source)) },
    eligible: true, suspended: false, systemBottomInsetVp: 24 };
  const integratedUpdates = [];
  const integrated = new BrowserWebBottomSafeAreaCoordinator({ readFacts: () => integratedFacts,
    applyBottomInset: value => integratedUpdates.push(value) });
  integratedPage.window.__airaPageBehaviorNativeBridge.onSignal = payload => integrated.handleSignal('integrated', payload);
  integrated.setVisible(true); integrated.setEnabled(true); await advance(120);
  assert.deepEqual(integratedUpdates, [101], 'page detection activates the native inset through the bridge');
  integrated.setVisible(false); integratedPage.bar.style.display = 'none'; await advance(1000);
  assert.deepEqual(integratedUpdates, [101]);
  integrated.setVisible(true);
  assert.deepEqual(integratedUpdates, [101], 'resume restores memory before async validation');
  await advance(1000);
  assert.deepEqual(integratedUpdates, [101, 0], 'quiet verification detects a bar removed while settings were open');
  integrated.dispose();
  assert.equal(integratedPage.document.listenerCount() + integratedPage.window.listenerCount(), 0);

  const a = runtime();
  a.coordinator.setVisible(true); await advance(60000);
  assert.equal(a.scripts.length, 0, 'default off installs nothing');
  a.coordinator.setEnabled(true);
  assert.equal(a.scripts.length, 1, 'enabling installs the runtime only once');
  a.signal('detected'); assert.deepEqual(a.updates, [101]);
  const idleCalls = a.scripts.length; await advance(120000);
  assert.equal(a.scripts.length, idleCalls, 'native coordinator never polls');
  a.coordinator.setVisible(false);
  assert.equal(a.updates.at(-1), 101, 'settings hide preserves geometry and detection');
  const settingsCalls = a.scripts.length; await advance(60000); assert.equal(a.scripts.length, settingsCalls);
  a.coordinator.setVisible(true);
  assert.equal(a.scripts.length, settingsCalls + 1, 'return from settings requests only one validation');
  assert.deepEqual(a.updates, [101], 'return from settings never briefly collapses safe area');
  // A cover that only hides the page pauses detection but keeps the reserved space, so dismissing
  // it cannot resize the Web viewport. Only a surface that owns the bottom edge releases the space.
  a.facts.suspended = true; a.coordinator.reconcile();
  assert.equal(a.updates.at(-1), 101, 'a cover pauses detection without releasing the reserved space');
  a.facts.suspended = false; a.coordinator.reconcile(); assert.equal(a.updates.at(-1), 101);
  a.facts.insetSuppressed = true; a.coordinator.reconcile(); assert.equal(a.updates.at(-1), 0);
  a.facts.insetSuppressed = false; a.coordinator.reconcile(); assert.equal(a.updates.at(-1), 101);
  a.coordinator.handleTouch('a', true); a.signal('absent'); await advance(10000);
  assert.equal(a.updates.at(-1), 101, 'late bridge result cannot resize during gesture');
  a.coordinator.handleTouch('a', false);
  for (let i = 0; i < 10; i++) { a.coordinator.handleScroll('a'); await advance(100); }
  assert.equal(a.updates.at(-1), 101);
  await advance(1300); assert.equal(a.updates.at(-1), 0);
  a.signal('detected');
  const token = a.token();
  a.facts.url += '#news'; a.coordinator.reconcile(); assert.equal(a.token(), token, 'same-document URL retains session');
  a.facts.tabId = 'b'; a.coordinator.reconcile(); assert.equal(a.updates.at(-1), 0);
  a.facts.tabId = 'a'; a.coordinator.reconcile(); assert.equal(a.updates.at(-1), 101, 'tab return reuses document result');
  a.coordinator.handleDocumentBegin('a'); assert.equal(a.updates.at(-1), 0);
  a.coordinator.requestCheck('a');
  a.signal('detected', { token }); assert.equal(a.updates.at(-1), 0, 'same-URL reload rejects old generation');
  a.signal('detected'); assert.equal(a.updates.at(-1), 101);
  a.signal('absent', { sequence: 0 }); assert.equal(a.updates.at(-1), 101, 'out-of-order bridge ignored');
  a.coordinator.retainTabs(['a']); assert.equal(a.coordinator.sessions.size, 1, 'closed tabs release cached controllers');
  a.facts.controller = { runJavaScript: () => Promise.resolve('') }; a.coordinator.reconcile();
  assert.equal(a.updates.at(-1), 0, 'controller replacement invalidates document memory');
  a.coordinator.setEnabled(false);
  assert.equal(a.coordinator.sessions.size, 0);
  assert.equal(a.updates.at(-1), 0);
  a.coordinator.dispose();
  assert.equal(timers.size, 0);

  const { DEFAULT_BROWSER_EXPERIMENT_SETTINGS, PreferencesRepository } = load('data/preferences/PreferencesRepository.ets');
  assert.equal(DEFAULT_BROWSER_EXPERIMENT_SETTINGS.webBottomSafeAreaEnabled, true);
  const repository = new PreferencesRepository();
  const legacy = { ...DEFAULT_BROWSER_EXPERIMENT_SETTINGS };
  delete legacy.webBottomSafeAreaEnabled;
  await repository.updateExperimentSettings(legacy);
  assert.equal(repository.getPreferences().experiments.webBottomSafeAreaEnabled, true, 'older settings default on');
  const { SettingsDetailActionResolver } = load('core/settings/SettingsDetailActionResolver.ets');
  const resolver = new SettingsDetailActionResolver();
  let settings = resolver.buildExperimentSettingsForAction('toggle_web_bottom_safe_area', true, legacy);
  await repository.updateExperimentSettings(settings);
  assert.equal(repository.getPreferences().experiments.webBottomSafeAreaEnabled, true);
  settings = resolver.buildExperimentSettingsForAction('toggle_pull_refresh', false, settings);
  assert.equal(settings.webBottomSafeAreaEnabled, true, 'other settings preserve opt-in');
  const { ArkPreferencesStorageAdapter } = load('data/preferences/ArkPreferencesStorageAdapter.ets');
  const stored = new Map();
  const store = { getSync: (key, fallback) => stored.get(key) ?? fallback,
    putSync: (key, value) => stored.set(key, value), flushSync() {} };
  const adapter = new ArkPreferencesStorageAdapter();
  adapter.store = store;
  await adapter.writeExperimentSettings(settings);
  const reopened = new ArkPreferencesStorageAdapter(); reopened.store = store;
  assert.equal((await reopened.readExperimentSettings(DEFAULT_BROWSER_EXPERIMENT_SETTINGS)).webBottomSafeAreaEnabled,
    true, 'opt-in survives storage serialization and a fresh adapter');
  await adapter.writeExperimentSettings(legacy);
  assert.equal((await reopened.readExperimentSettings(DEFAULT_BROWSER_EXPERIMENT_SETTINGS)).webBottomSafeAreaEnabled,
    true, 'legacy persisted settings default on');
  await adapter.writeExperimentSettings({ ...settings, webBottomSafeAreaEnabled: false });
  assert.equal((await reopened.readExperimentSettings(DEFAULT_BROWSER_EXPERIMENT_SETTINGS)).webBottomSafeAreaEnabled,
    false, 'an explicit off stays off');
  await adapter.writeExperimentSettings({ ...legacy, webBottomSafeAreaEnabled: 'true' });
  assert.equal((await reopened.readExperimentSettings(DEFAULT_BROWSER_EXPERIMENT_SETTINGS)).webBottomSafeAreaEnabled,
    true, 'a malformed value uses the default');

  // The tabs overview covers the page inside the same shell instead of navigating away, so nothing
  // else re-evaluates bottom avoidance on the way out. Without this callback the observer stays
  // paused and the page never regains its reserved space.
  const shellSource = fs.readFileSync(path.resolve(root, 'app/pages/BrowserShellPage.ets'), 'utf8');
  assert.match(shellSource, /@Watch\('handleTabsOverviewBottomSafeAreaChange'\)\s*showTabsSheet/,
    'the tabs overview must re-evaluate bottom avoidance when it opens or closes');
  const handlerStart = shellSource.indexOf('private handleTabsOverviewBottomSafeAreaChange(');
  assert.ok(handlerStart >= 0, 'the tabs overview change handler must exist');
  assert.match(shellSource.slice(handlerStart, handlerStart + 320),
    /browserWebBottomSafeAreaCoordinator\.requestCheck\(this\.activeTabId\)/,
    'the tabs overview change handler must re-request a bottom-safe-area check');
  assert.match(shellSource,
    /suspended: this\.resolveWebBottomSafeAreaInsetSuppressed\(\) \|\| this\.showTabsSheet,\s*\n\s*insetSuppressed: this\.resolveWebBottomSafeAreaInsetSuppressed\(\)/,
    'pausing detection and releasing the reserved space must stay separate facts');
  console.log('Web bottom safe area: event runtime, document memory, input budgets, viewport, and settings checks passed.');
})().catch(error => { console.error(error); process.exitCode = 1; });
