// Execute the generated page scripts: ArkTS compilation alone cannot catch broken
// escaping inside injected JavaScript. All fixtures are synthetic; no device capture.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const ts = require('./lib/deveco-typescript.cjs');
const root = path.resolve(__dirname, '../AiraBrowser/entry/src/main/ets');
const cache = new Map();
function load(relative) {
  const filename = path.resolve(root, relative);
  if (cache.has(filename)) return cache.get(filename);
  const exports = {};
  cache.set(filename, exports);
  const code = ts.transpileModule(fs.readFileSync(filename, 'utf8'), {
    compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 }
  }).outputText;
  vm.runInNewContext(code, { exports, $r: key => key, require(name) {
    if (name.endsWith('/AppResourceText')) return { resolveAppResourceText: key => key };
    if (name.startsWith('@')) return {};
    return load(path.resolve(path.dirname(filename), name + '.ets'));
  } }, { filename });
  return exports;
}
const feature = 'features/mediaDiscovery/';
const { MediaResourceDomProbeScript } = load(feature + 'MediaResourceDomProbeScript.ets');
const { MediaVideoDomProbeScript } = load(feature + 'MediaVideoDomProbeScript.ets');
const { MediaVideoDeepProbeScript } = load(feature + 'MediaVideoDeepProbeScript.ets');
const { normalizeMediaLocatorText, MEDIA_LOCATOR_TEXT_RUNTIME } = load(feature + 'MediaLocatorText.ets');
const scripts = [new MediaResourceDomProbeScript().build(), new MediaVideoDomProbeScript().build(),
  new MediaVideoDeepProbeScript().build(true)];
const signed = 'https://cdn.example.test/a%2Fb/movie.mp4?token=a%2Bb%26c%3Dd&path=%252F&expires=123#part';
function element(attrs = {}, fields = {}) {
  return { tagName: 'DIV', getAttribute: key => attrs[key] || '', querySelectorAll: () => [],
    getBoundingClientRect: () => ({ width: 640, height: 360 }), ...fields };
}
function page(options = {}) {
  const location = new URL(options.url || 'https://page.example.test/watch');
  let styles = 0, queries = 0;
  const document = {
    baseURI: options.baseURI || location.href,
    title: options.title || '',
    documentElement: {}, body: {},
    querySelector(selector) {
      queries++;
      return options.meta?.[selector] || null;
    },
    querySelectorAll(selector) {
      queries++;
      if (options.select) return options.select(selector);
      if (selector === 'video, audio' || selector === 'video') return options.media || [];
      if (selector === 'script:not([src])') return options.scripts || [];
      return [];
    },
    addEventListener() {}
  };
  class PageURL extends URL {}
  const context = {
    document, location, URL: PageURL, navigator: { userAgent: 'fixture-UA' },
    performance: { getEntriesByType: () => options.entries || [] },
    Date: options.Date || { now: () => 1000 },
    TextDecoder,
    atob: value => Buffer.from(value, 'base64').toString('binary'),
    getComputedStyle() { styles++; return { backgroundImage: 'none', display: 'block', visibility: 'visible' }; },
  };
  context.window = context; context.self = context; context.top = context;
  vm.createContext(context);
  return { context, stats: () => ({ styles, queries }), run(script = scripts[0]) {
    const payload = JSON.parse(vm.runInContext(script, context, { timeout: options.timeout || 2000 }));
    assert.equal(payload.ok, true, payload.error);
    return payload.results;
  } };
}
const checks = [];
function check(name, action) { checks.push([name, action]); }

function checkLoginDocument(p) {
  let reads = 0;
  const read = () => { reads++; throw new Error('sensitive contents were read'); };
  for (const prop of ['body', 'title', 'baseURI', 'querySelectorAll']) {
    Object.defineProperty(p.context.document, prop, { configurable: true, get: read });
  }
  for (const prop of ['performance', 'playerConfig', 'fetch', 'XMLHttpRequest']) {
    Object.defineProperty(p.context, prop, { configurable: true, get: read });
  }
  const initialKeys = Reflect.ownKeys(p.context);
  for (const script of scripts) {
    const payload = JSON.parse(vm.runInContext(script, p.context));
    assert.deepEqual(payload, { ok: true, sensitiveDocument: true, results: [] });
    assert.deepEqual(Reflect.ownKeys(p.context), initialKeys);
  }
  assert.equal(reads, 0);
}

check('sensitive hosts and paths return before inspecting the document', () => {
  for (const url of ['https://passport.weibo.com/', 'https://loginmyseller.taobao.com/',
    'https://shop.example.test/member/login?next=/watch', 'https://accounts.example.test/',
    'https://shop.example.test/checkout', 'https://page.example.test/captcha/']) {
    const p = page({ url });
    checkLoginDocument(p);
    assert.equal(p.stats().queries, 0);
  }
});

check('live form checks protect ordinary pages and same-origin child documents', () => {
  const { JSDOM } = require('jsdom');
  const { window } = new JSDOM();
  try {
    for (const html of ['<input autocomplete="one-time-code">', '<input type="password">',
      '<input autocomplete="cc-number">', '<input autocomplete="cc-csc">']) {
      const p = page({ url: 'https://shop.example.test/login-guide?next=/login' });
      p.context.document.querySelector = selector => window.document.querySelector(selector);
      window.document.body.innerHTML = html;
      checkLoginDocument(p);
      let reads = 0;
      const frame = { contentDocument: {
        location: p.context.location, querySelector: p.context.document.querySelector,
        querySelectorAll() { reads++; return [element({}, { tagName: 'VIDEO', currentSrc: signed })]; }
      } };
      const parent = page({ select: selector => selector === 'iframe,frame' ? [frame] : [] });
      for (const script of scripts.slice(1)) assert.deepEqual(parent.run(script), []);
      assert.equal(reads, 0);
    }
  } finally {
    window.close();
  }
});

check('deep discovery requires a click at the bridge, service and script boundaries', async () => {
  const { BrowserMediaProbeBridge } = load('core/browser/media/BrowserMediaProbeBridge.ets');
  const { MediaVideoDeepProbeService } = load('services/media/MediaVideoDeepProbeService.ets');
  const service = new MediaVideoDeepProbeService();
  const bridge = Object.create(BrowserMediaProbeBridge.prototype);
  bridge.videoDeepProbeService = service;
  bridge.signalClassifier = { buildResourceDomSignal: item => item, buildVideoDomSignal: () => undefined };
  const p = page({ scripts: [{ textContent: JSON.stringify({ url: signed }) }] });
  let calls = 0, builds = 0;
  const build = service.script.build.bind(service.script);
  service.script.build = (...args) => { builds++; return build(...args); };
  const input = { pageUrl: p.context.location.href, pageTitle: 'fixture', tabId: 'tab', privacyMode: 'regular',
    controller: { runJavaScript(script) { calls++; return vm.runInContext(script, p.context); } } };
  assert.deepEqual(p.run(new MediaVideoDeepProbeScript().build()), []);
  assert.deepEqual(p.run(new MediaVideoDeepProbeScript().build(false)), []);
  assert.equal(p.stats().queries, 0);
  for (const intent of [undefined, 'scheduled', 'page_end', 'userscript']) {
    assert.equal((await bridge.runDeepProbe({ ...input, intent })).ok, false);
  }
  assert.equal((await service.probe(input.controller)).ok, false);
  const click = { ...input, intent: 'user_intent' };
  const login = { ...click, pageUrl: 'https://shop.example.test/signin' };
  for (const method of ['runDeepProbe', 'runResourceDomScan', 'runVideoDomScan']) {
    const blocked = await bridge[method](login);
    assert.equal(blocked.sensitiveDocument, true);
    assert.equal(blocked.ok, false);
  }
  assert.deepEqual({ builds, calls }, { builds: 0, calls: 0 });
  const report = await bridge.runDeepProbe(click);
  assert.equal(report.ok, true);
  assert.equal(report.sensitiveDocument, false);
  assert.equal(report.resultCount, 1);
  assert.equal(report.signals[0].url, signed);
  assert.deepEqual({ builds, calls }, { builds: 1, calls: 1 });
  p.context.document.querySelector = () => element();
  const redirected = await bridge.runDeepProbe(click);
  assert.equal(redirected.sensitiveDocument, true);
  assert.equal(redirected.ok, false);
  assert.equal(redirected.signals.length, 0);
  assert.deepEqual({ builds, calls }, { builds: 2, calls: 2 });
});

check('failed panel and playback probes never authorize subsequent resource observation', async () => {
  const { BrowserMediaProbeBridge } = load('core/browser/media/BrowserMediaProbeBridge.ets');
  const bridge = Object.create(BrowserMediaProbeBridge.prototype);
  const input = { pageUrl: 'https://page.example.test/watch', controller: {} };
  for (const [method, property] of [['runResourceDomScan', 'resourceDomScanService'], ['runVideoDomScan', 'videoDomScanService']]) {
    for (const payload of [{ ok: false }, { ok: true, sensitiveDocument: true }, { ok: true }]) {
      bridge[property] = { scan: async () => ({ ...payload, results: [] }) };
      const result = await bridge[method](input);
      assert.equal(result.ok, payload.ok && !payload.sensitiveDocument);
      assert.equal(result.sensitiveDocument, !!payload.sensitiveDocument);
      assert.equal(result.signals.length, 0);
    }
  }
});

check('profile selectors also re-check the live document before querying any media', async () => {
  const { VideoCompatibilityProfileSelectorProbeService } = load('services/media/VideoCompatibilityProfileSelectorProbeService.ets');
  const service = new VideoCompatibilityProfileSelectorProbeService();
  service.resolveOrigin = value => new URL(value).origin;
  let calls = 0, reads = 0;
  const p = page({ select() { reads++; return [element({}, { tagName: 'VIDEO' })]; } });
  const controller = { runJavaScript(script) { calls++; return vm.runInContext(script, p.context); } };
  const scan = url => service.probe(controller, url, 'fixture', [
    { selector: 'video', mediaStructure: 'video', attribute: 'presence' }
  ]);
  assert.equal((await scan('https://accounts.example.test/')).length, 0);
  assert.equal(calls, 0);
  assert.equal((await scan(p.context.location.href)).length, 1);
  assert.equal(reads, 1);
  p.context.document.querySelector = () => element();
  assert.equal((await scan(p.context.location.href)).length, 0);
  assert.equal(reads, 1);
  assert.equal(calls, 2);
});

check('manual scans leave the page APIs, methods, listeners and globals untouched', () => {
  let touches = 0;
  const touch = () => { touches++; throw new Error('page API was touched'); };
  const p = page({ media: [element({}, { tagName: 'VIDEO', currentSrc: signed })] });
  const trap = { get: touch, set: touch };
  for (const name of ['fetch', 'XMLHttpRequest', 'MutationObserver', 'PerformanceObserver', 'setTimeout',
    'setInterval', 'requestAnimationFrame', 'addEventListener', 'player', 'jwplayer', 'videojs', 'Artplayer']) {
    Object.defineProperty(p.context, name, trap);
  }
  Object.defineProperty(p.context.URL, 'createObjectURL', trap);
  Object.defineProperty(p.context.document, 'addEventListener', trap);
  p.context.playerConfig = { get src() { return touch(); }, toJSON: touch, load: touch, sources: [] };
  Object.defineProperty(p.context, 'videoConfig', trap);
  const keys = Reflect.ownKeys(p.context);
  for (const script of [...scripts, scripts[2]]) {
    const payload = JSON.parse(vm.runInContext(script, p.context));
    assert.equal(payload.ok, true);
    assert.ok(payload.results.some(item => item.url === signed));
    assert.equal(payload.pendingAsyncWork, undefined);
    assert.deepEqual(Reflect.ownKeys(p.context), keys);
  }
  assert.equal(touches, 0);
});

check('panel and download fallback never read script text or player configuration', () => {
  let scriptsRead = 0;
  const text = JSON.stringify({ file: signed });
  const p = page({ select(selector) {
    if (selector.includes('script') || selector.includes('data-config')) scriptsRead++;
    return selector === 'script:not([src])' ? [{ textContent: text }] : [];
  } });
  const config = 'https://media.example.test/playlist.m3u8';
  p.context.playerConfig = { sources: [{ file: config }] };
  for (const script of scripts.slice(0, 2)) assert.deepEqual(p.run(script), []);
  assert.equal(scriptsRead, 0);
  const results = p.run(scripts[2]);
  assert.ok(results.some(item => item.url === config));
  assert.ok(results.some(item => item.url === signed));
  assert.equal(scriptsRead, 2);
  assert.equal(p.stats().styles, 0);
});

check('the live DOM separates visible resources, declared media and embedded configuration', () => {
  const { JSDOM } = require('jsdom');
  const { window } = new JSDOM(`
    <video src="/clip.mp4" data-hls="/hls/opaque"></video>
    <script type="application/ld+json">{"contentUrl":"${signed}"}</script>
    <div data-config='{"url":"https://page.example.test/another.mp4"}'></div>
    <img data-src="/lazy.png"><a href="/archive.zip"></a>
    <div style="background-image:url(/image.png)"></div>`, {
    url: 'https://page.example.test/watch', runScripts: 'outside-only'
  });
  try {
    window.Date.now = () => 1000;
    const urls = script => {
      const result = JSON.parse(window.eval(script));
      assert.equal(result.ok, true, result.error);
      return result.results.map(item => item.url);
    };
    const origin = window.location.origin;
    assert.deepEqual(urls(scripts[0]), ['/clip.mp4', '/hls/opaque', '/archive.zip', '/lazy.png', '/image.png']
      .map(path => origin + path));
    assert.deepEqual(urls(scripts[1]), [origin + '/clip.mp4']);
    assert.deepEqual(urls(scripts[2]), [origin + '/clip.mp4', origin + '/hls/opaque', origin + '/another.mp4', signed]);
    window.document.body.insertAdjacentHTML('beforeend', '<input type="password">');
    for (const script of scripts) assert.deepEqual(urls(script), []);
  } finally {
    window.close();
  }
});

check('video probes measure each candidate once, preserve ranking and refresh on the next run', () => {
  for (const script of scripts.slice(1)) {
    let reads = 0;
    let featured = 31;
    const media = Array.from({ length: 48 }, (_, index) => element({}, {
      tagName: 'VIDEO', src: 'https://media.example.test/' + index + '.mp4', paused: true,
      getBoundingClientRect() {
        reads++;
        const width = index === featured ? 240 : 20 + (index * 37) % 110;
        return { width, height: 40, left: 0, right: width, top: 10, bottom: 50 };
      }
    }));
    const p = page({ media });
    p.context.innerWidth = 400;
    p.context.innerHeight = 800;
    for (const index of [31, 47]) {
      featured = index;
      reads = 0;
      const payload = JSON.parse(vm.runInContext(script, p.context));
      assert.equal(payload.ok, true, payload.error);
      assert.equal(payload.results[0].url, media[index].src);
      if (script === scripts[1]) assert.equal(payload.results[0].visible, true);
      assert.ok(reads <= media.length, 'read ' + reads + ' rectangles for ' + media.length + ' elements');
    }
  }
});

function withMixedContentPage(html, checkPage, url = 'https://gallery.example.test/') {
  const { JSDOM } = require('jsdom');
  const { WebMixedContentImageUpgradeScriptService } = load('services/web/WebMixedContentImageUpgradeScriptService.ets');
  // No resource loader. Simulate the browser's non-bubbling error at the capture listener.
  const { window } = new JSDOM(html, { url, runScripts: 'outside-only' });
  try {
    const { document } = window;
    const listeners = [];
    const add = document.addEventListener.bind(document);
    document.addEventListener = (name, handler, options) => {
      if (name === 'error' && (options === true || options?.capture)) listeners.push(handler);
      return add(name, handler, options);
    };
    const install = () => window.eval(new WebMixedContentImageUpgradeScriptService().buildDocumentStartScriptItem().script);
    const fail = (target, currentSrc = '') => {
      Object.defineProperty(target, 'currentSrc', { value: currentSrc, configurable: true });
      for (const listener of listeners) listener({ target, isTrusted: true });
    };
    checkPage({ window, document, install, fail, listeners });
  } finally {
    window.close();
  }
}

check('mixed-content repair leaves page APIs, existing markup and successful loads alone', () => {
  withMixedContentPage('<img src="http://cdn.example.test/1.png">', ({ window, document, install, listeners }) => {
    const apis = () => [window.Element.prototype.setAttribute, window.CSSStyleDeclaration.prototype.setProperty,
      ...[[window.HTMLImageElement, 'src'], [window.HTMLSourceElement, 'srcset'], [window.HTMLMediaElement, 'src'],
        [window.HTMLVideoElement, 'poster'], [window.CSSStyleDeclaration, 'backgroundImage']]
        .map(([type, key]) => Object.getOwnPropertyDescriptor(type.prototype, key).set)];
    const before = apis();
    let observations = 0, scans = 0;
    window.MutationObserver = class { observe() { observations++; } };
    window.Element.prototype.querySelectorAll = document.querySelectorAll = () => { scans++; return []; };
    install();
    document.dispatchEvent(new window.Event('DOMContentLoaded'));
    window.dispatchEvent(new window.Event('load'));
    assert.deepEqual(apis(), before);
    assert.equal(observations + scans, 0);
    assert.equal(listeners.length, 1);
    assert.equal(document.images[0].getAttribute('src'), 'http://cdn.example.test/1.png');
    const img = document.body.appendChild(document.createElement('img'));
    img.src = 'http://cdn.example.test/late.png';
    img.dispatchEvent(new window.Event('error'));
    assert.equal(img.src, 'http://cdn.example.test/late.png');
  });
});

check('only a failed HTTP image on HTTPS is retried once, without changing its signed suffix', () => {
  withMixedContentPage('<img><img><script></script>', ({ document, install, fail }) => {
    install();
    const [failed, sibling] = document.images;
    const script = document.scripts[0];
    const src = 'http://cdn.example.test/a%2Fb.jpg?token=a%2Bb%3D&size=2#x';
    failed.src = sibling.src = script.src = src;
    fail(script, src);
    fail(failed, src);
    assert.equal(failed.getAttribute('src'), 'https' + src.slice(4));
    assert.equal(script.src, src);
    assert.equal(sibling.src, src);
    fail(sibling, 'https://cdn.example.test/other.png');
    assert.equal(sibling.src, src);
    failed.src = src;
    fail(failed, src);
    assert.equal(failed.src, src);
  });
});

check('responsive image errors upgrade the selected candidate only, including picture sources', () => {
  withMixedContentPage('<picture><source><img></picture><img>', ({ document, install, fail }) => {
    install();
    const [picture, img] = document.images;
    const source = document.querySelector('source');
    const safe = 'https://cdn.example.test/1.jpg 1x, /large.jpg 2x, //cdn.example.test/3.jpg 3x';
    const raw = 'HtTp://cdn.example.test/2.jpg?key=1,2&nested=http://keep.test/x';
    const candidates = 'data:image/png;base64,AAAA 1x, ' + raw + ' 2x, http://cdn.example.test/other.jpg 3x';
    source.srcset = img.srcset = candidates;
    picture.srcset = safe;
    assert.equal(source.srcset, candidates);
    const selected = new URL(raw).href;
    fail(picture, selected);
    fail(img, selected);
    assert.equal(source.srcset, candidates.replace('HtTp:', 'https:'));
    assert.equal(img.srcset, source.srcset);
    assert.equal(picture.srcset, safe);
  });
});

check('media repair respects working fallbacks and reselects an exhausted source only once', () => {
  withMixedContentPage('<audio></audio><video></video><video><source></video>', ({ document, install, fail }) => {
    install();
    const src = 'http://cdn.example.test/stream?token=%2B%3D';
    for (const media of [document.querySelector('audio'), document.querySelector('video')]) {
      media.src = src;
      fail(media, src);
      assert.equal(media.src, 'https' + src.slice(4));
    }
    const source = document.querySelector('source'), media = source.parentElement;
    let loads = 0;
    media.load = () => { loads++; };
    source.src = src;
    Object.defineProperty(media, 'networkState', { value: media.NETWORK_LOADING, configurable: true });
    fail(source);
    assert.equal(source.src, src);
    assert.equal(loads, 0);
    Object.defineProperty(media, 'networkState', { value: media.NETWORK_NO_SOURCE });
    fail(source);
    fail(source);
    assert.equal(source.src, 'https' + src.slice(4));
    assert.equal(loads, 1);
  });
});

check('mixed-content repair stays off on HTTP, restricted routes and late sign-in forms', () => {
  for (const url of ['http://gallery.example.test/', 'https://passport.weibo.com/',
    'https://gallery.example.test/checkout']) {
    withMixedContentPage('<img>', ({ install, listeners }) => {
      install();
      assert.equal(listeners.length, 0);
    }, url);
  }
  withMixedContentPage('<img>', ({ document, install, fail }) => {
    install();
    const img = document.images[0];
    const src = 'http://cdn.example.test/ordinary.png';
    img.src = src;
    document.body.appendChild(document.createElement('input')).type = 'password';
    fail(img, src);
    assert.equal(img.src, src);
  });
});

check('a burst of image requests keeps the ranked limit without full sorts or validation sweeps', () => {
  const { MediaEvidenceGraph } = load('services/media/MediaEvidenceGraph.ets');
  const { MediaSignalClassificationService } = load('services/media/MediaSignalClassificationService.ets');
  const classifier = new MediaSignalClassificationService();
  const tabId = 'gallery';
  const pageUrl = 'https://gallery.example.test/';
  const ingress = new MediaEvidenceGraph().beginGeneration({ tabId, pageUrl, pageTitle: 'Gallery',
    navigationKey: pageUrl, startedAt: 1 });
  const scope = ingress.currentScope();
  const reader = ingress.compatibilityReader();
  const signal = (name, time, confidence) => ({
    ...classifier.buildResourceNetworkSignal({ tabId, pageUrl, pageTitle: 'Gallery', privacyMode: 'regular',
      requestUrl: pageUrl + name, requestHeaders: { Referer: pageUrl } }), observedAt: time, confidence
  });
  const ingest = (...signals) => ingress.observe({ scope, observedAt: signals[0].observedAt,
    producer: 'legacy_signal_adapter', signals });
  const snapshot = () => reader.projectResourceSnapshot().records;
  const arrayPrototype = Object.getPrototypeOf(snapshot());
  const sort = arrayPrototype.sort;
  let fullSorts = 0;
  let validationSweeps = 0;
  try {
    arrayPrototype.sort = function (...args) {
      if (this.length > 1 && this[0]?.candidate) fullSorts++;
      return sort.apply(this, args);
    };
    for (let i = 0; i < 300; i++) {
      if (ingest(signal(i + '.jpg', i + 1, 50)).changes.validationWork) {
        validationSweeps++;
        reader.listValidationTargets(i + 1);
      }
    }
  } finally {
    arrayPrototype.sort = sort;
  }
  assert.deepEqual({ fullSorts, validationSweeps }, { fullSorts: 0, validationSweeps: 0 });
  assert.deepEqual(Array.from(snapshot(), r => r.candidate.url),
    Array.from({ length: 192 }, (_, i) => pageUrl + (299 - i) + '.jpg'));
  const id = snapshot()[191].candidate.id;
  assert.equal(ingest(signal('108.jpg#same', 500, 70)).changes.validationWork, false);
  assert.equal(snapshot()[0].candidate.id, id);
  assert.equal(snapshot()[0].candidate.authContext.requestHeaders.Referer, pageUrl);
  // A record outside the retained set can gain stronger evidence later in the same batch.
  const receipt = ingest(signal('clip.mp4', 1, 1), signal('clip.mp4', 600, 90));
  assert.equal(receipt.changes.validationWork, true);
  assert.deepEqual(Array.from(reader.listValidationTargets(600), c => c.url), [pageUrl + 'clip.mp4']);
  assert.equal(snapshot()[0].candidate.url, pageUrl + 'clip.mp4');
  assert.equal(snapshot().length, 192);
});

check('all generated scripts parse and execute, including deep probe with user intent', () => {
  for (const script of [...scripts, new MediaVideoDeepProbeScript().build()]) {
    new vm.Script(script);
    page().run(script);
  }
});
check('signed URLs survive plain, escaped, percent-wrapped, and base64 script sources', () => {
  const texts = [JSON.stringify({ url: signed }), JSON.stringify({ url: signed }).replaceAll('/', '\\/'),
    JSON.stringify({ url: encodeURIComponent(signed) }),
    JSON.stringify({ url: encodeURIComponent(encodeURIComponent(signed)) }),
    JSON.stringify({ url: Buffer.from(signed).toString('base64') })];
  for (const text of texts) {
    const found = page({ scripts: [{ textContent: text }] }).run(scripts[2]);
    assert.ok(found.some(item => item.url === signed), text);
    assert.ok(!found.some(item => item.url.includes('token=a+b&c=d')), 'signed query was decoded');
  }
});
check('native and injected locator normalization agree; raw nested URLs stay intact', () => {
  const normalize = vm.runInNewContext(MEDIA_LOCATOR_TEXT_RUNTIME + '\nnormalizeMediaLocatorText');
  for (const value of [signed, encodeURIComponent(signed), encodeURIComponent(encodeURIComponent(signed)),
    'https://cdn.example.test/file.mp4?redirect=' + encodeURIComponent(signed),
    JSON.stringify({ raw: signed, encoded: encodeURIComponent(signed) }),
    'https://cdn.example.test/a%ZZ/movie.mp4?token=%2F', '//cdn.example.test/a.mp4?q=%2526']) {
    assert.equal(normalize(value), normalizeMediaLocatorText(value));
  }
  assert.equal(normalize(signed), signed);
  const wrapper = 'https://page.example.test/player?url=' + encodeURIComponent(signed);
  assert.equal(normalize(wrapper), wrapper);
});
check('embedded player query unwraps only its URL value and keeps the full signature', () => {
  const wrapper = 'https://page.example.test/player?url=' + encodeURIComponent(signed) + '&autoplay=1';
  const text = JSON.stringify({ player: wrapper });
  assert.ok(page({ scripts: [{ textContent: text }] }).run(scripts[2]).some(item => item.url === signed));
  const relative = 'movie.mp4?token=' + encodeURIComponent(signed);
  assert.equal(normalizeMediaLocatorText(relative), relative);
});
check('configured player query fields still work and overlong values are not truncated', () => {
  const { mediaLocatorQueryValues } = load(feature + 'MediaLocatorText.ets');
  const wrapper = 'https://page.example.test/player?Asset=' + encodeURIComponent(signed);
  const configured = new MediaVideoDeepProbeScript().build(true, {
    strategyIds: ['inline_scripts'], globalConfigNames: [], mediaFieldNames: [],
    mediaQueryParameterNames: ['Asset'], playerMethodNames: []
  });
  assert.ok(page({ scripts: [{ textContent: JSON.stringify({ player: wrapper }) }] }).run(configured)
    .some(item => item.url === signed));
  const overlong = 'url=' + encodeURIComponent(signed) + 'x'.repeat(20000);
  assert.equal(mediaLocatorQueryValues(overlong).length, 0);
  const query = vm.runInNewContext(MEDIA_LOCATOR_TEXT_RUNTIME + '\nmediaLocatorQueryValues');
  assert.equal(query(overlong).length, 0);
});
check('relative sources use the document base and preserve signed values', () => {
  const media = element({}, { tagName: 'VIDEO', currentSrc: '../movie.mp4?token=%2B%252F', duration: 60 });
  for (const script of scripts) {
    const found = page({ baseURI: 'https://cdn.example.test/folder/sub/', media: [media] }).run(script);
    assert.ok(found.some(item => item.url === 'https://cdn.example.test/folder/movie.mp4?token=%2B%252F'));
  }
});
check('bounded title reads keep distinct player titles attached to their own sources', () => {
  const first = element({ title: '海边日落' }, { tagName: 'VIDEO', currentSrc: signed, duration: 60 });
  const secondUrl = 'https://cdn.example.test/123456789.mp4';
  const second = element({ 'aria-label': 'Video player', 'data-title': '山间清晨' },
    { tagName: 'VIDEO', currentSrc: secondUrl, duration: 60 });
  const unrelated = 'https://cdn.example.test/987654321.mp4';
  for (const script of scripts.slice(0, 2)) {
    const p = page({ media: [first, second], title: '站点标题',
      meta: { 'meta[property="og:title"]': element({ content: '页面视频的标题' }) },
      scripts: [{ textContent: JSON.stringify({ url: unrelated }) }] });
    const payload = JSON.parse(vm.runInContext(script, p.context));
    assert.equal(payload.pageTitle, '页面视频的标题');
    assert.equal(payload.results.find(item => item.url === signed).mediaTitle, '海边日落');
    assert.equal(payload.results.find(item => item.url === secondUrl).mediaTitle, '山间清晨');
    assert.ok(!payload.results.some(item => item.url === unrelated));
    const fallback = page({ title: '文'.repeat(2000) });
    const fallbackPayload = JSON.parse(vm.runInContext(script, fallback.context));
    assert.equal(fallbackPayload.pageTitle.length, 512);
  }
});
check('a 42-second player cannot lend its duration to another playlist or inactive source', () => {
  const previewUrl = 'https://cdn.example.test/preview.mp4';
  const fullUrl = 'https://cdn.example.test/complete.m3u8';
  const alternateUrl = 'https://cdn.example.test/alternate.mp4';
  const source = element({ src: alternateUrl, type: 'video/mp4' }, { src: alternateUrl });
  const media = element({ 'data-hls': fullUrl }, { tagName: 'VIDEO', currentSrc: previewUrl, duration: 42,
    querySelectorAll: selector => selector === 'source' ? [source] : [] });
  for (const script of scripts) {
    const found = page({ media: [media], scripts: [{ textContent: JSON.stringify({ url: fullUrl }) }] }).run(script);
    assert.equal(found.find(item => item.url === previewUrl).durationMs, 42000);
    assert.equal(found.find(item => item.url === alternateUrl).durationMs, undefined);
    assert.equal(found.find(item => item.url === fullUrl)?.durationMs, undefined);
    if (script === scripts[2]) assert.ok(found.some(item => item.url === fullUrl));
  }
});
check('recent network media and inline player URLs survive image-heavy pages', () => {
  const images = Array.from({ length: 1000 }, (_, i) => element({ src: `https://img.example.test/${i}.png`,
    'data-original': `https://img.example.test/original-${i}.png` }));
  const entries = Array.from({ length: 800 }, (_, i) => ({ name: `https://site.example.test/${i}.js`, initiatorType: 'script' }));
  entries.push({ name: signed, initiatorType: 'fetch', encodedBodySize: 456 });
  const p = page({ entries, select: selector => {
    if (selector === 'script:not([src])') return [{ textContent: 'var file="https://cdn.example.test/second.m3u8?key=%26";' }];
    return selector.startsWith('img') || selector.startsWith('iframe') ? images : [];
  } });
  const found = p.run();
  assert.ok(found.some(item => item.url === signed && item.totalBytes === 456));
  assert.ok(!found.some(item => item.url.endsWith('second.m3u8?key=%26')));
  assert.ok(p.run(scripts[2]).some(item => item.url.endsWith('second.m3u8?key=%26')));
  assert.ok(found.length <= 160);
});
check('extensionless MIME observations, lazy images, and named HLS attributes are collected', () => {
  const p = page({ entries: [{ name: 'https://cdn.example.test/opaque?id=1', contentType: 'video/mp4', initiatorType: 'fetch', transferSize: 500 }],
    select: selector => selector.startsWith('iframe') ? [element({ 'data-hls': '/opaque?key=%26' })] :
      selector.startsWith('img') ? [element({ 'data-src': '/image?id=8' })] : [] });
  const found = p.run();
  assert.ok(found.some(item => item.url.includes('/opaque?id=1') && item.mimeType === 'video/mp4' && !item.totalBytes));
  assert.ok(found.some(item => item.url.endsWith('/opaque?key=%26') && item.mimeType === 'application/vnd.apple.mpegurl'));
  assert.ok(found.some(item => item.url.endsWith('/image?id=8') && item.signal === 'image_element'));
});
check('long malformed URL tokens cannot trap the probe in suffix-regex backtracking', () => {
  const malformed = 'https://'.repeat(16000);
  const text = `var payload = "${malformed}";`;
  const p = page({ timeout: 1000, scripts: [{ textContent: text }, { textContent: JSON.stringify({ url: signed }) }] });
  assert.ok(p.run(scripts[2]).some(item => item.url === signed));
});
check('deep discovery reads inline script text once and keeps quoted, bare and assigned player fields', () => {
  let reads = 0;
  const text = 'const config = {"hls":"/stream/quoted", hls: "/stream/bare"}; player.hls = "/stream/assigned";';
  const results = page({ scripts: [{ get textContent() { reads++; return text; } }] }).run(scripts[2]);
  for (const suffix of ['quoted', 'bare', 'assigned']) {
    assert.ok(results.some(item => item.url === 'https://page.example.test/stream/' + suffix));
  }
  assert.equal(reads, 1);
});
check('long inline images and escaped data do not stall signed URL discovery', () => {
  const encoded = encodeURIComponent(signed);
  const wrapper = 'player.html?url=' + encoded;
  for (const data of ['A'.repeat(65536), '\\'.repeat(65536)]) {
    const text = JSON.stringify({ image: 'data:image/webp;base64,' + data, width: '50%', wrapper, file: encoded });
    const normalized = vm.runInNewContext(MEDIA_LOCATOR_TEXT_RUNTIME + '\nnormalizeMediaLocatorText(text)',
      { text }, { timeout: 500 });
    assert.equal(normalized, JSON.stringify({ image: 'data:image/webp;base64,' + data, width: '50%', wrapper, file: signed }));
    assert.equal(normalizeMediaLocatorText(text), normalized);
    const p = page({ timeout: 1000, scripts: [{ textContent: text }] });
    assert.ok(p.run(scripts[2]).some(item => item.url === signed));
  }
});
check('one click snapshots recent performance entries and never replays stale observations', () => {
  const entries = Array.from({ length: 500 }, (_, i) => ({ name: 'https://assets.example.test/' + i + '.js' }));
  entries.push({ name: signed }, { name: 'https://cdn.example.test/opaque', contentType: 'video/mp4' },
    { name: 'https://cdn.example.test/part.m4s', contentType: 'video/mp4' },
    { name: 'https://cdn.example.test/error.mp4', responseStatus: 404 });
  const p = page({ entries });
  assert.deepEqual(p.run(scripts[1]), []);
  const results = p.run(scripts[2]);
  assert.equal(results.length, 2);
  assert.ok(results.some(item => item.url === signed));
  assert.ok(results.some(item => item.url.endsWith('opaque') && item.mimeType === 'video/mp4'));
  entries.length = 0;
  assert.deepEqual(p.run(scripts[2]), []);
  entries.push({ name: 'https://cdn.example.test/late.m3u8?key=%26' });
  assert.equal(p.run(scripts[2])[0].url, entries[0].name);
});

check('a complete inline playlist uses only its declared URL or named variants', () => {
  const url = 'https://cdn.example.test/dir/playlist?sig=%26%2B%252F';
  const manifest = '#EXTM3U\n#EXTINF:1,\npart.ts\n#EXT-X-ENDLIST';
  const p = page({ scripts: [{ textContent: JSON.stringify({ url, manifestText: manifest }) }] });
  const found = p.run(scripts[2]);
  assert.equal(found.length, 1);
  assert.equal(found[0].url, url);
  assert.equal(found[0].manifestBaseUrl, url);
  assert.equal(found[0].manifestText, manifest);
  const master = '#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=200000\n../child.m3u8?sig=%26';
  const playlist = page({ scripts: [element({ 'data-url': url }, { textContent: master })] });
  assert.ok(playlist.run(scripts[2]).some(item => item.url === 'https://cdn.example.test/child.m3u8?sig=%26'));
  assert.deepEqual(page({ scripts: [{ textContent: manifest }] }).run(scripts[2]), []);
});

check('all three scripts stop before a DOM query when the work budget expires', () => {
  for (const script of scripts) {
    let now = 0, reads = 0;
    const p = page({ Date: { now: () => now++ * 40 }, select() { reads++; return []; } });
    p.context.performance.getEntriesByType = () => { reads++; return []; };
    assert.deepEqual(p.run(script), []);
    assert.equal(reads, 0);
  }
});

check('large scripts are sampled once, never exposing a partial signed URL or manifest', () => {
  let reads = 0;
  const prefix = ' '.repeat(163768);
  const large = Array.from({ length: 100 }, () => ({ get textContent() {
    reads++;
    return prefix + '"https://cdn.example.test/truncated.mp4?token=' + 'x'.repeat(2000) + '"';
  } }));
  const p = page({ scripts: large });
  assert.deepEqual(p.run(scripts[0]), []);
  assert.equal(reads, 0);
  assert.deepEqual(p.run(scripts[2]), []);
  assert.equal(reads, 2);
  const largeManifest = element({ 'data-url': 'https://cdn.example.test/list.m3u8' }, {
    textContent: '#EXTM3U\n#EXTINF:1,\npart.ts\n'.repeat(10000)
  });
  assert.ok(!page({ scripts: [largeManifest] }).run(scripts[2]).some(item => item.manifestText));
  const full = page({ entries: Array.from({ length: 500 }, (_, i) => ({ name: 'https://cdn.example.test/' + i + '.mp4' })) });
  assert.equal(full.run(scripts[2]).length, 80);
  assert.equal(full.run(scripts[0]).length, 160);
});

check('same-origin frame traversal has one budget for the entire document', () => {
  let visited = 0;
  const frames = Array.from({ length: 100 }, () => ({
    get contentDocument() {
      visited++;
      return { location: new URL('https://site.example.test/child'), querySelector: () => null,
        querySelectorAll: selector => selector === 'iframe,frame' ? frames : [] };
    }
  }));
  for (const script of scripts.slice(1)) {
    const p = page({ select: selector => selector === 'iframe,frame' ? frames : [] });
    visited = 0;
    assert.deepEqual(p.run(script), []);
    assert.equal(visited, 12);
  }
});

check('DOM discovery keeps page UA/referer and request observation reads native headers once', async () => {
  const { BrowserMediaProbeBridge } = load('core/browser/media/BrowserMediaProbeBridge.ets');
  const { MediaResourceTypeRules } = load(feature + 'MediaResourceTypeRules.ets');
  const bridge = Object.create(BrowserMediaProbeBridge.prototype);
  bridge.resourceTypeRules = new MediaResourceTypeRules();
  bridge.signalClassifier = { buildResourceDomSignal: input => input, buildResourceNetworkSignal: input => input };
  bridge.resourceDomScanService = { scan: async () => ({ ok: true, pageTitle: '当前页面标题',
    results: [{ url: signed, mediaTitle: '播放器标题', frameUrl: 'https://frame.example.test/player', fromBlob: false }] }) };
  const input = { tabId: 'tab', pageUrl: 'https://page.example.test/watch', pageTitle: 'fixture', privacyMode: 'normal',
    controller: { getCustomUserAgent: () => 'site-UA', getUserAgent: () => 'default-UA' } };
  let result = await bridge.runResourceDomScan(input);
  assert.equal(result.signals[0].userAgent, 'site-UA');
  assert.equal(result.signals[0].pageTitle, '当前页面标题');
  assert.equal(result.signals[0].mediaTitle, '播放器标题');
  assert.equal(result.signals[0].referer, 'https://frame.example.test/player');
  result = await bridge.runResourceDomScan({ ...input, controller: { getCustomUserAgent() { throw new Error(); }, getUserAgent: () => 'fallback-UA' } });
  assert.equal(result.signals[0].userAgent, 'fallback-UA');
  let reads = 0;
  const observation = bridge.observeResourceIntercept({ ...input, request: { getRequestUrl: () => signed, isMainFrame: () => false,
    getRequestHeader() { reads++; return [{ headerKey: 'rEfErEr', headerValue: 'https://frame.example.test/' },
      { headerKey: 'User-Agent', headerValue: 'captured-UA' }, { headerKey: 'Authorization', headerValue: 'Bearer fixture' }]; } } });
  assert.equal(reads, 1); assert.equal(observation.userAgent, 'captured-UA');
  assert.equal(observation.referer, 'https://frame.example.test/');
  assert.equal(observation.requestHeaders.Authorization, 'Bearer fixture');
});
(async () => {
  for (const [name, action] of checks) { await action(); console.log('PASS ' + name); }
  console.log(`Media discovery: ${checks.length} executable regression groups passed.`);
})().catch(error => { console.error(error); process.exitCode = 1; });
