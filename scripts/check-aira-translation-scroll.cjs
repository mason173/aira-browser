'use strict';
const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const { JSDOM } = require('jsdom');
const ts = require('./lib/deveco-typescript.cjs');

function load(name) {
  const filename = path.resolve(__dirname, '../AiraBrowser/entry/src/main/ets/services/web', name + '.ets');
  const exports = {};
  const code = ts.transpileModule(fs.readFileSync(filename, 'utf8'), {
    compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 }
  }).outputText;
  vm.runInNewContext(code, { exports, $r: key => key, require(dep) {
    if (dep.endsWith('/AppResourceText')) return { resolveAppResourceText: key => key };
    return load(dep);
  } }, { filename });
  return exports;
}
const { WebpageTranslationRuntimeScriptService } = load('WebpageTranslationRuntimeScriptService');
const install = new WebpageTranslationRuntimeScriptService().buildInstallScript();

function article(t, count) {
  const html = Array.from({length: count}, (_, i) => '<p>English paragraph number ' + i + ' in this article.</p>').join('');
  const { window: w } = new JSDOM('<main>' + html + '</main>', {
    url: 'https://article.example.test/', runScripts: 'outside-only'
  });
  t.after(() => w.close());
  let now = 1000, timer = 0, io;
  const jobs = new Map();
  w.Date.now = () => now;
  w.setTimeout = (fn, delay) => { jobs.set(++timer, {fn, due:now + delay}); return timer; };
  w.clearTimeout = id => jobs.delete(id);
  w.requestIdleCallback = fn => w.setTimeout(() => fn({timeRemaining: () => 8}), 10);
  w.cancelIdleCallback = w.clearTimeout;
  const blocks = Array.from(w.document.querySelectorAll('p'));
  const observed = new Set();
  const cost = { text: 0, styles: 0, rects: 0, queries: 0, peak: 0 };
  w.IntersectionObserver = class {
    constructor(callback) { this.callback = callback; io = this; }
    observe(el) { observed.add(el); }
    unobserve(el) { observed.delete(el); }
    disconnect() { observed.clear(); }
  };
  const content = Object.getOwnPropertyDescriptor(w.Node.prototype, 'textContent');
  Object.defineProperty(w.Node.prototype, 'textContent', {
    ...content, get() { cost.text++; return content.get.call(this); }
  });
  w.getComputedStyle = el => { cost.styles++; return {display: el.style.display || 'block'}; };
  w.Element.prototype.getBoundingClientRect = function () {
    cost.rects++;
    const top = this.offscreen ? 5000 : 50;
    return {top, left: 10, bottom: top + 20, right: 240, width: 230, height: 20};
  };
  for (const node of [w.document, w.document.body]) {
    const query = node.querySelectorAll.bind(node);
    node.querySelectorAll = selector => { cost.queries++; return query(selector); };
  }
  w.eval(install);
  const runtime = w.__aira_translation__;
  const work = () => cost.text + cost.styles + cost.rects;
  function tick(ms) {
    const end = now + ms;
    for (let step = 0; step < 5000; step++) {
      const job = [...jobs.entries()].filter(([, j]) => j.due <= end).sort((a,b) => a[1].due - b[1].due)[0];
      if (!job) { now = end; return; }
      jobs.delete(job[0]);
      now = job[1].due;
      const before = work();
      job[1].fn();
      cost.peak = Math.max(cost.peak, work() - before);
    }
    assert.fail('translation timers failed to settle');
  }
  return {
    w, blocks, runtime, cost, tick, observed, work,
    scroll() { w.dispatchEvent(new w.Event('scroll')); },
    intersect(nodes, visible = true) {
      io.callback(nodes.map(target => ({ target, isIntersecting: visible })), io);
    },
    pending(limit = 80) { return JSON.parse(runtime.extractPendingBatch(limit, 16000)).items; }
  };
}

test('flinging through visible paragraphs does no translation DOM reads until scrolling settles', t => {
  const p = article(t, 96);
  p.runtime.startObserver(300);
  p.tick(1200);
  assert.equal(p.observed.size, 96);
  const before = p.work();
  for (let frame = 0; frame < 48; frame++) {
    p.scroll();
    const pair = p.blocks.slice(frame * 2, frame * 2 + 2);
    p.intersect(pair);
    if (frame < 47) p.intersect(pair, false);
    p.tick(16);
  }
  assert.equal(p.work() - before, 0, 'DOM reads during scroll');
  assert.equal(p.pending().length, 0);
  p.tick(1300);
  assert.deepEqual(p.pending().map(item => item.text), p.blocks.slice(-2).map(e => e.textContent));
});

test('startup uses bounded idle slices and never restarts the article from the top', t => {
  const p = article(t, 1000);
  p.runtime.startObserver(250);
  p.tick(5000);
  assert.equal(p.observed.size, 1000);
  assert.ok(p.cost.peak <= 128, 'single idle slice cost = ' + p.cost.peak);
  assert.ok(p.cost.text <= 1000, 'repeated paragraph reads = ' + p.cost.text);
  assert.equal(p.cost.queries, 0);
  const before = p.work();
  p.w.document.dispatchEvent(new p.w.Event('click'));
  p.tick(1000);
  assert.equal(p.work(), before, 'ordinary click rescanned the document');
});

test('startup and visibility callbacks from a stopped session cannot revive in a new one', t => {
  const p = article(t, 120);
  p.runtime.startObserver(200);
  p.scroll();
  p.tick(100);
  p.runtime.stopObserver();
  p.runtime.startObserver(200);
  p.tick(2000);
  assert.equal(p.observed.size, 120);
  p.intersect([p.blocks[0]]);
  p.runtime.stopObserver();
  p.tick(1000);
  assert.equal(p.pending().length, 0);
  assert.equal(p.observed.size, 0);
});

test('loading and applying a batch need no perpetual paragraph animations or document-wide queries', t => {
  const p = article(t, 16);
  p.runtime.configureCache('test|zh');
  const items = JSON.parse(p.runtime.extractVisibleBatch(16, 6000)).items;
  assert.equal(items.length, 16);
  const queries = p.cost.queries;
  p.runtime.configureCache('test|zh');
  assert.equal(JSON.parse(p.runtime.markLoading(JSON.stringify({runId:1, items}))).markedCount, 16);
  assert.equal(p.w.document.querySelectorAll('animateTransform').length, 0);
  const applied = JSON.parse(p.runtime.applyTranslations(JSON.stringify({
    items: items.map(item => ({id:item.id, translatedText:'译文'}))
  })));
  assert.equal(applied.appliedCount, 16);
  assert.equal(p.cost.queries, queries + 1);
  assert.equal(p.w.document.querySelectorAll('[aria-busy="true"]').length, 0);
  assert.equal(Number(p.runtime.restoreOriginals()), 16);
});

test('initial extraction leaves offscreen paragraphs unread and unregistered', t => {
  const p = article(t, 400);
  p.blocks.slice(5).forEach(e => { e.offscreen = true; });
  const items = JSON.parse(p.runtime.extractVisibleBatch(30, 6000)).items;
  assert.equal(items.length, 5);
  assert.equal(p.cost.text, 5);
  assert.ok(p.cost.styles < 20, 'style reads on initial extraction = ' + p.cost.styles);
  assert.equal(p.blocks.filter(e => e.__airaTranslationBlockId).length, 5);
});

test('visible text arriving during a fling is coalesced, filtered, and drained across batches', async t => {
  const p = article(t, 1);
  p.runtime.startObserver(200);
  p.tick(1200);
  p.scroll();
  const section = p.w.document.createElement('section');
  section.innerHTML = '<div translate="no"><p>Ignore this fragment</p></div>' +
    '<p>First new paragraph</p><p>Second new paragraph</p><p>Third new paragraph</p>';
  p.w.document.body.append(section);
  const text = p.blocks[0].firstChild;
  text.data = 'Early text';
  text.data = 'Latest text';
  await Promise.resolve();
  const before = p.work();
  p.tick(150);
  assert.equal(p.work(), before);
  p.tick(900);
  const added = [...section.querySelectorAll('p')];
  assert.equal(p.observed.has(added[0]), false);
  assert.ok(added.slice(1).every(e => p.observed.has(e)));
  p.intersect(added.slice(1));
  p.tick(500);
  const first = p.pending(2);
  const signal = p.runtime.getPageSignalVersion();
  p.tick(500);
  assert.notEqual(p.runtime.getPageSignalVersion(), signal);
  const second = p.pending(2);
  assert.deepEqual([...first, ...second].map(e => e.text).sort(),
    ['First new paragraph', 'Latest text', 'Second new paragraph', 'Third new paragraph']);
  assert.equal(p.pending().length, 0);
});

test('an empty light DOM does not hide existing or newly inserted shadow paragraphs', async t => {
  const p = article(t, 0);
  const host = p.w.document.createElement('article-item');
  p.w.document.querySelector('main').append(host);
  const shadow = host.attachShadow({mode: 'open'});
  shadow.innerHTML = '<p>First shadow paragraph.</p>';
  p.runtime.startObserver(200);
  p.tick(500);
  assert.ok(p.observed.has(shadow.firstElementChild), 'initial shadow content was skipped');
  const added = p.w.document.createElement('p');
  added.textContent = 'New shadow paragraph.';
  shadow.append(added);
  await Promise.resolve();
  p.tick(500);
  assert.ok(p.observed.has(added), 'the shadow tree is missing a mutation observer');
  p.intersect([shadow.firstElementChild, added]);
  p.tick(500);
  assert.deepEqual(p.pending().map(item => item.text), ['First shadow paragraph.', 'New shadow paragraph.']);
});

test('a paragraph with consecutive line breaks stays eligible when it scrolls into view', t => {
  const p = article(t, 1);
  const paragraph = p.blocks[0];
  paragraph.innerHTML = 'First line.<br><br>Second line.';
  p.runtime.startObserver(200);
  p.tick(500);
  assert.ok(p.observed.has(paragraph));
  p.intersect([paragraph]);
  p.tick(500);
  const items = p.pending();
  assert.equal(items.length, 1);
  assert.match(items[0].text, /First line\..*Second line\./);
});

test('a wide group of empty custom elements cannot exhaust an idle slice inspecting children', t => {
  const p = article(t, 1);
  p.blocks[0].innerHTML = '<x-item></x-item>'.repeat(500);
  p.runtime.startObserver(200);
  p.tick(2000);
  assert.ok(p.cost.peak <= 128, 'single idle slice cost = ' + p.cost.peak);
});

test('removing the next list row between idle slices preserves the remaining traversal', async t => {
  const p = article(t, 500);
  p.runtime.startObserver(200);
  p.tick(10);
  const cursor = p.blocks.findIndex(row => !p.observed.has(row));
  assert.ok(cursor > 0 && cursor < p.blocks.length - 1, 'expected a partially observed list');
  p.blocks[cursor].remove();
  await Promise.resolve();
  p.tick(2000);
  assert.ok(p.blocks.slice(cursor + 1).every(row => p.observed.has(row)), 'lost rows after a removed sibling');
});
