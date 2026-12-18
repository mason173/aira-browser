// Replay element scrolls through the document-start script and the native payload parser.
const assert = require('node:assert/strict');
const { test } = require('node:test');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const { JSDOM } = require('jsdom');
const ts = require('./lib/deveco-typescript.cjs');

function load(name) {
  const filename = path.resolve(__dirname, '../AiraBrowser/entry/src/main/ets/services/web', name + '.ets');
  const exports = {};
  const code = ts.transpileModule(fs.readFileSync(filename, 'utf8'), {
    compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 }, fileName: filename
  }).outputText;
  vm.runInNewContext(code, { exports, require: id => load(id) }, { filename });
  return exports;
}

const { BrowserWebLocalScrollSignalService } = load('BrowserWebLocalScrollSignalService');
const service = new BrowserWebLocalScrollSignalService();
const script = service.buildDocumentStartScriptItem().script;

function fixture(t, pointer = true) {
  const { window: w } = new JSDOM('<main><aside></aside></main>', {
    url: 'https://news.example.test/feed', runScripts: 'outside-only', pretendToBeVisual: true
  });
  t.after(() => w.close());
  if (pointer) w.PointerEvent = w.Event;
  else delete w.PointerEvent;
  let now = 10000;
  let next = 0;
  const tasks = new Map();
  const queued = [];
  const counts = { heights: 0, styles: 0, offsets: 0 };
  w.Date.now = () => now;
  w.setTimeout = (fn, delay) => { tasks.set(++next, { fn, due: now + delay }); return next; };
  w.requestAnimationFrame = fn => w.setTimeout(fn, 16);
  w.clearTimeout = w.cancelAnimationFrame = id => tasks.delete(id);
  function advance(ms) {
    const end = now + ms;
    for (;;) {
      const task = [...tasks].filter(([, entry]) => entry.due <= end).sort((a, b) => a[1].due - b[1].due)[0];
      if (!task) break;
      tasks.delete(task[0]);
      now = task[1].due;
      task[1].fn(now);
    }
    now = end;
  }
  const outer = w.document.querySelector('main');
  const inner = w.document.querySelector('aside');
  let leaf = inner;
  for (let i = 0; i < 14; i++) leaf = leaf.appendChild(w.document.createElement('div'));
  const tops = new Map();
  for (let node = leaf; node !== w.document.body; node = node.parentNode) {
    tops.set(node, 0);
    Object.defineProperties(node, {
      scrollTop: { get() { counts.offsets++; return tops.get(node); } },
      scrollHeight: { get() { counts.heights++; return 10000; } },
      clientHeight: { get() { counts.heights++; return 400; } }
    });
  }
  w.getComputedStyle = node => { counts.styles++; return { overflowY: node === inner || node === outer ? 'auto' : 'hidden' }; };
  w.__airaWebLocalScrollNativeBridge = { onScroll(payload) { queued.push(service.parseSignal(payload)); } };
  w.eval(script);
  function prime() {
    if (pointer) leaf.dispatchEvent(new w.Event('pointerdown', { bubbles: true }));
    leaf.dispatchEvent(new w.Event('touchstart', { bubbles: true }));
  }
  function scroll(node, top) {
    tops.set(node, top);
    node.dispatchEvent(new w.Event('scroll'));
  }
  return { w, outer, inner, leaf, prime, scroll, advance, counts, tasks, queued };
}

test('one gesture samples offsets once and defers eligibility checks to a real element scroll', t => {
  const p = fixture(t);
  p.prime();
  assert.ok(p.counts.offsets <= 16);
  assert.equal(p.counts.heights + p.counts.styles, 0);
  for (let i = 0; i < 120; i++) p.scroll(p.w.document, i);
  p.scroll(p.leaf, 3);
  p.advance(300);
  assert.equal(p.queued.length, 0);
  assert.equal(p.tasks.size, 0);
});

for (const hz of [60, 120]) {
  test('two seconds of nested scrolling at ' + hz + ' Hz share a wakeup and retain both displacements', t => {
    const p = fixture(t);
    p.prime();
    for (let i = 1; i <= hz * 2; i++) {
      p.scroll(p.inner, i * 3);
      p.scroll(p.outer, i * 5);
      assert.ok(p.tasks.size <= 1);
      p.advance(1000 / hz);
    }
    p.advance(60);
    assert.equal(p.tasks.size, 0);
    assert.equal(p.counts.styles, 2);
    const ids = [...new Set(p.queued.map(s => s.sourceId))];
    assert.equal(ids.length, 2);
    for (const [index, id] of ids.entries()) {
      const signals = p.queued.filter(s => s.sourceId === id);
      const total = hz * 2 * [3, 5][index];
      assert.ok(signals.length <= 64, signals.length + ' bridge calls');
      assert.equal(signals.at(-1).scrollTop, total);
      assert.equal(signals.reduce((sum, s) => sum + s.deltaY, 0), total);
    }
    console.log(hz + 'Hz, two elements, ' + hz * 4 + ' events -> ' + p.queued.length + ' bridge calls');
  });
}

test('touch-only short scroll, fast turn and trailing move keep their actual direction and threshold', t => {
  const p = fixture(t, false);
  p.prime();
  p.scroll(p.inner, 3);
  p.advance(16);
  assert.deepEqual(p.queued.map(s => s.deltaY), [3]);
  p.scroll(p.inner, 28);
  p.scroll(p.inner, 4);
  p.advance(16);
  assert.deepEqual(p.queued.map(s => s.deltaY), [3, 25, -24]);
  p.scroll(p.inner, 2);
  p.advance(55);
  assert.equal(p.queued.at(-1).scrollTop, 2);
  p.prime();
  p.scroll(p.inner, 2.25);
  p.scroll(p.inner, 2.75);
  p.advance(16);
  assert.equal(p.queued.at(-1).deltaY, 0.5);
  assert.equal(p.tasks.size, 0);
});

test('no stale trailing delivery after pagehide and a fresh gesture works on restore', t => {
  const p = fixture(t);
  p.prime();
  p.scroll(p.outer, 20);
  p.advance(16);
  p.scroll(p.outer, 30);
  p.w.dispatchEvent(new p.w.Event('pagehide'));
  p.advance(500);
  assert.deepEqual(p.queued.map(s => s.scrollTop), [20]);
  p.w.dispatchEvent(new p.w.Event('pageshow'));
  p.prime();
  p.scroll(p.outer, 36);
  p.advance(16);
  assert.deepEqual(p.queued.map(s => s.deltaY), [20, 6]);
});

test('preserve the old baseline for unprimed scrolls and avoid native clamping of coalesced deltas', t => {
  const p = fixture(t);
  p.scroll(p.outer, 500);
  p.advance(60);
  assert.equal(p.queued.length, 0);
  p.scroll(p.outer, 3500);
  p.scroll(p.outer, 6500);
  p.advance(16);
  assert.deepEqual(p.queued.map(s => s.deltaY), [3000, 3000]);
  p.scroll(p.outer, 6505);
  p.prime();
  p.scroll(p.outer, 6510);
  p.advance(16);
  assert.deepEqual(p.queued.map(s => s.deltaY), [3000, 3000, 5, 5]);
});
