// Exercise the real candidate scheduler, automatic reader and generated page probe offline.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { test } = require('node:test');
const vm = require('node:vm');
const { JSDOM } = require('jsdom');
const ts = require('./lib/deveco-typescript.cjs');
const root = path.resolve(__dirname, '../AiraBrowser/entry/src/main/ets');
const modules = new Map();
const timers = new Map();
let id = 0;
function load(filename) {
  if (modules.has(filename)) return modules.get(filename);
  const exports = {};
  modules.set(filename, exports);
  const code = ts.transpileModule(fs.readFileSync(filename, 'utf8'), {
    compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 }
  }).outputText;
  vm.runInNewContext(code, {
    exports, URL, $r: key => key,
    setTimeout(fn) { timers.set(++id, fn); return id; },
    clearTimeout(key) { timers.delete(key); },
    require(name) {
      if (name === '@kit.PerformanceAnalysisKit') return { hilog: { warn() {}, info() {} } };
      if (name.endsWith('/AppResourceText')) return { resolveAppResourceText: key => key };
      if (name.endsWith('/NovelBookshelfOpenRequestCenter')) return { consumeNovelBookshelfTakeover() {} };
      const type = path.basename(name);
      if (['NovelReaderController', 'NovelReaderModels', 'NovelReadingSessionState', 'NovelExtractionService',
        'NovelRuleCatalog', 'NovelSiteRules', 'NovelDetectionPolicyCatalog', 'NovelSourceIdentityService',
        'ComicChapterAcquisitionEngine', 'NovelDetectionProbe',
        'WebDocumentInjectionPolicy'].includes(type)) {
        return load(path.resolve(path.dirname(filename), name + '.ets'));
      }
      return { [type]: class {} };
    }
  }, { filename });
  return exports;
}
const { NovelReaderController } = load(path.join(root, 'features/novel/NovelReaderController.ets'));
const { NovelReaderSessionCoordinator } = load(path.join(root, 'core/browser/NovelReaderSessionCoordinator.ets'));
const { NovelExtractionService } = load(path.join(root, 'services/novel/NovelExtractionService.ets'));
const feed = 'https://m.weibo.cn/';
const passport = 'https://passport.weibo.com/';
const flush = () => new Promise(resolve => setImmediate(resolve));

function fixture(t, automatic = false) {
  const dom = new JSDOM('<main></main>', { runScripts: 'outside-only', url: feed });
  t.after(() => { dom.window.close(); timers.clear(); });
  const { window } = dom;
  const scope = { tabId: 'a', privacyMode: 'regular', dataScope: 'profile_persistent' };
  const state = { url: feed, calls: 0, reads: 0, candidates: 0, scripts: [], enabled: true };
  const originalQuery = window.document.querySelectorAll.bind(window.document);
  window.document.querySelectorAll = (...args) => { state.reads++; return originalQuery(...args); };
  const web = {
    getUrl: () => state.url,
    async runJavaScript(body) {
      state.calls++;
      state.scripts.push(body);
      if (state.delay) await state.delay;
      const result = window.eval(body);
      if (state.pendingResponse) await state.pendingResponse;
      return result;
    }
  };
  const port = { resolveActiveController: () => web, isActiveWebTab: () => true,
    resolveActiveTabDataScope: () => scope, resolvePageUrl: () => state.url };
  const reader = () => new NovelReaderController({
    chapterArtifactCacheRepository: { async readChapter() {}, async readLatestForBook() {} }
  });
  const session = new NovelReaderSessionCoordinator(reader(), reader(), () => {
    state.candidates++;
    return reader();
  }, { async load() {} }, { subscribe(listener) { state.changed = listener; }, getPreferences: () => ({
    experiments: { novelModeEnabled: state.enabled, novelAutoTakeoverEnabled: automatic }
  }) });
  return { state, window, web, dom, session,
    fullProbes: () => state.scripts.filter(body => body.includes('function airaNovelClean(')).length,
    async retry() {
      assert.equal(timers.size, 1);
      const [key, retry] = timers.entries().next().value;
      timers.delete(key);
      retry();
      await flush();
    },
    async ready(url) {
      dom.reconfigure({ url });
      state.url = url;
      session.handlePageReadyForAutoDetection(port, {
        tabId: 'a', activeTabId: 'a', scope, pageUrl: url, webPageVisible: true
      });
      await flush();
    }
  };
}

for (const automatic of [false, true]) {
  test(`sign-in cancels queued probes and returning to the feed starts fresh (auto=${automatic})`, async t => {
    const p = fixture(t, automatic);
    await p.ready(feed);
    assert.equal(p.state.calls, 1);
    assert.equal(timers.size, 1);
    const staleCallback = [...timers.values()][0];
    for (const url of [passport, 'https://passport.weibo.cn.:443/login']) {
      await p.ready(url);
      assert.equal(p.state.calls, 1);
      assert.equal(timers.size, 0);
    }
    assert.equal(p.state.candidates, automatic ? 0 : 1);
    await p.ready(feed);
    staleCallback();
    await flush();
    assert.equal(p.state.calls, 2);
    assert.equal(timers.size, 1);
    await p.ready(passport);
    assert.equal(timers.size, 0, 'a stale callback must not clear the new retry handle');
  });

  test(`a queued probe sees a redirect before the tab URL changes (auto=${automatic})`, async t => {
    const p = fixture(t, automatic);
    let release;
    p.state.delay = new Promise(resolve => { release = resolve; });
    await p.ready(feed);
    assert.equal(p.state.calls, 1);
    p.dom.reconfigure({ url: passport });
    release();
    await flush();
    assert.equal(p.state.reads, 0);
    assert.deepEqual(Object.keys(p.window).filter(key => /^(?:__airaRule|airaNovel|airaComic)/.test(key)), []);
    assert.equal(timers.size, 0);
  });

  test(`an old response cannot restart work after a sign-in round trip (auto=${automatic})`, async t => {
    const p = fixture(t, automatic);
    let release;
    p.state.pendingResponse = new Promise(resolve => { release = resolve; });
    await p.ready(feed);
    p.state.pendingResponse = undefined;
    await p.ready(passport);
    await p.ready(feed);
    const retries = [...timers.keys()];
    assert.equal(retries.length, 1);
    release();
    await flush();
    assert.deepEqual([...timers.keys()], retries);
    assert.equal(p.state.calls, 2);
  });
}

test('ordinary lookalikes and explicit detection retain the page reader', async t => {
  const p = fixture(t);
  await p.ready('https://notpassport.weibo.com.example.test/?next=https://passport.weibo.cn');
  assert.equal(p.state.calls, 1);
  assert.equal(p.fullProbes(), 0);
  p.dom.reconfigure({ url: passport });
  p.state.reads = 0;
  await new NovelExtractionService().detectNovelPage(p.web, passport, false);
  assert.ok(p.state.reads > 0);
});

test('the scoped automatic detector still recognizes a chapter without exporting its helpers', async t => {
  const p = fixture(t);
  const url = 'https://books.example.test/1/2.html';
  p.dom.reconfigure({ url });
  p.window.document.body.innerHTML = '<main><h1>第一章 新的一天</h1><a href="/1/3.html">下一章</a>' +
    '<article id="content"><p>' + '今天清晨，清风轻抚过枝叶。'.repeat(64) + '</p></article></main>';
  assert.equal(await new NovelExtractionService().detectNovelPage(p.web, url, true), 'chapter');
  assert.equal(p.window.airaNovelClean, undefined);
});

test('a long feed gets only two bounded read-only checks, with no complete detector or URL parsing', async t => {
  const p = fixture(t);
  const { document, Element } = p.window;
  document.body.innerHTML = '<main>' + ('<article><a href="/example">动态</a><p>' +
    '今天晴朗。'.repeat(65) + '</p></article>').repeat(100) + '</main>';
  const elementQuery = Element.prototype.querySelectorAll;
  let urls = 0;
  let articleQueries = 0;
  let steps = 0;
  for (const method of ['nextNode', 'previousNode', 'lastChild']) {
    const walk = p.window.TreeWalker.prototype[method];
    p.window.TreeWalker.prototype[method] = function () { steps++; return walk.call(this); };
  }
  p.window.URL = class extends p.window.URL {
    constructor(...args) { super(...args); urls++; }
  };
  Element.prototype.querySelectorAll = function (selector) {
    if (this.tagName === 'ARTICLE') articleQueries++;
    return elementQuery.call(this, selector);
  };
  const before = document.body.outerHTML;
  const globals = Object.getOwnPropertyNames(p.window);
  await p.ready(feed);
  await p.retry();
  assert.equal(p.fullProbes(), 0);
  assert.equal(p.state.calls, 2);
  assert.equal(timers.size, 0);
  assert.equal(p.state.reads, 0);
  assert.equal(articleQueries, 0);
  assert.equal(urls, 0);
  assert.ok(steps <= 2 * (160 + 80 + 24));
  assert.ok(p.state.scripts.every(body => body.length < 6000));
  assert.equal(document.body.outerHTML, before);
  assert.deepEqual(Object.getOwnPropertyNames(p.window), globals);
});

test('comic navigation and a site-specific novel title still work in automatic and manual detection', async t => {
  const p = fixture(t);
  const service = new NovelExtractionService();
  for (const [url, html] of [
    ['https://comic.example.test/read', '<main><a href="/next">下一页</a>' +
      '<img src="/a.jpg"><img src="/b.jpg"><img src="/c.jpg"></main>'],
    ['https://bimidu.com/book/1/2.html', '<div class="play-title"><h1 class="chatit">清晨</h1></div>' +
      '<a href="/book/1/3.html">下一章</a><div id="nr">' + '山间溪水潺潺。'.repeat(90) + '</div>']
  ]) {
    p.dom.reconfigure({ url });
    p.window.document.body.innerHTML = html;
    assert.equal(await service.probeAutomaticPage(p.web, url), 'candidate', url);
    for (const automatic of [true, false]) {
      assert.equal(await service.detectNovelPage(p.web, url, automatic), 'chapter', url);
    }
  }
});

for (const automatic of [false, true]) {
  test(`a dynamic chapter and a new SPA route get independent checks (auto=${automatic})`, async t => {
    const p = fixture(t, automatic);
    await p.ready(feed);
    assert.equal(p.fullProbes(), 0);
    p.window.document.body.innerHTML = '<h1>第一章 春天</h1><a href="/next"><span>下一章</span></a>';
    await p.retry();
    assert.equal(p.fullProbes(), 1);
    p.window.document.body.innerHTML = '<main></main>';
    await p.ready(feed + '?route=2');
    await p.retry();
    assert.equal(p.fullProbes(), 1);
    assert.equal(timers.size, 0);
  });

  test(`positive evidence cannot cross a redirect or disabled preference (auto=${automatic})`, async t => {
    const p = fixture(t, automatic);
    p.window.document.body.innerHTML = '<a href="/next">下一章</a>';
    let release;
    p.state.pendingResponse = new Promise(resolve => { release = resolve; });
    await p.ready(feed);
    await p.ready(passport);
    p.state.pendingResponse = undefined;
    release();
    await flush();
    assert.equal(p.fullProbes(), 0);
    await p.ready(feed);
    assert.equal(p.fullProbes(), 1);
    p.state.enabled = false;
    p.state.changed({}, 'experiments');
    assert.equal(timers.size, 0);
  });
}

test('restricted documents stop before either detection stage, including a form on a neutral URL', async t => {
  const p = fixture(t);
  for (const url of [passport, 'https://example.test/login', 'https://example.test/captcha',
    'https://example.test/checkout']) {
    await p.ready(url);
    assert.equal(p.state.calls, 0, url);
  }
  p.window.document.body.innerHTML = '<a href="/next">下一章</a><form><input type="password"></form>';
  await p.ready(feed);
  assert.equal(p.state.calls, 1);
  assert.equal(p.fullProbes(), 0);
  assert.equal(timers.size, 0);
});

test('an intervening payment form stops an already dispatched full detector before DOM scanning', async t => {
  const p = fixture(t);
  p.window.document.body.innerHTML = '<a href="/next">下一章</a>';
  const run = p.web.runJavaScript;
  p.web.runJavaScript = body => {
    if (body.includes('function airaNovelClean(')) {
      p.window.document.body.innerHTML = '<form><input autocomplete="cc-number"></form>';
    }
    return run(body);
  };
  await p.ready(feed);
  assert.equal(p.fullProbes(), 1);
  assert.equal(p.state.reads, 0);
  assert.equal(p.window.airaNovelClean, undefined);
  assert.equal(timers.size, 0);
});

test('a requested recovery ignores a different page in the same tab and origin', async t => {
  const p = fixture(t);
  p.session.recoveryMarker = { sourceTabId: 'a', sourcePageUrl: feed + 'book', bookIdentity: 'book' };
  p.session.handleAction({ type: 'continue_reading' });
  await p.ready(feed + 'other');
  assert.equal(p.state.candidates, 0);
  assert.equal(p.state.calls, 0);
  await p.ready(feed + 'book');
  assert.equal(p.state.candidates, 1);
});

test('book metadata, a chapter list and late navigation can request the full detector', async t => {
  const p = fixture(t);
  const service = new NovelExtractionService();
  for (const html of [
    '<meta property="og:novel:book_name" content="清晨">',
    '<script type="application/ld+json">{"@type":"ComicSeries","name":"清晨"}</script>',
    '<a href="/1">第一章</a><a href="/2">第二章</a><a href="/3">第三章</a>',
    '<p>正文</p>'.repeat(1000) + '<a href="/next">下一话</a>'
  ]) {
    p.window.document.body.innerHTML = html;
    assert.equal(await service.probeAutomaticPage(p.web, feed), 'candidate');
  }
  assert.equal(p.fullProbes(), 0);
});
