// Replay the actual document claim and submitted JavaScript. Character counts
// measure bridge payloads and do not infer on-device parse or execution times.
const assert = require('node:assert/strict');
const { test } = require('node:test');
const vm = require('node:vm');
const { boot } = require('./lib/aira-userscript-fixture.cjs');

const factoryCount = source => source.split('function airaInstallUserScriptRuntimeFactory()').length - 1;
const matcherCount = source => source.split('function airaInstallUserScriptUrlMatcher()').length - 1;
const sample = 'window.fixture = true;';

// Mutate the page global from its own realm. DevEco's Node 24 can retain the
// binding inside the VM when a host deletes it from the context object.
function removeGlobal(page, name) {
  vm.runInContext('delete window[' + JSON.stringify(name) + ']', page);
  assert.equal(vm.runInContext('typeof window[' + JSON.stringify(name) + ']', page), 'undefined');
}

async function fixture(phases = ['document-end']) {
  const e = await boot({ count: phases.length, sourceBytes: 64, dependencyBytes: 2, resourceBytes: 0, valueBytes: 0 });
  for (const [i, script] of e.repository.listScripts().entries()) {
    await e.repository.saveInstalledState({ ...script, runAt: phases[i], grants: ['GM_info'],
      requireSources: [], requireUrls: [], resources: [],
      source: phases.length === 1 ? sample : 'window.runs.push(GM_info.script.name);' });
  }
  const { coordinator } = e.runtime();
  const bundle = coordinator.buildDocumentStartScriptBundle(false);
  function document(token, preload = true, intercept = () => {}) {
    const location = new URL('https://example.com/');
    const page = vm.createContext({ URL, console, location, __airaUserScriptDocumentIdentity: token, runs: [] });
    vm.runInContext('var window = globalThis, top = window, self = window;', page);
    if (preload) {
      for (const item of bundle.items.slice(1)) vm.runInContext(item.script, page);
    }
    const calls = [], batches = [];
    const controller = { async runJavaScript(source) {
      calls.push(source);
      if (source.includes('function airaUserScriptBatch()')) batches.push(source);
      const execute = () => vm.runInContext(source, page);
      return intercept(source, page, execute) ?? execute();
    } };
    const run = (current = () => true) => coordinator.injectForCurrentPage('tab', location.href, controller, false, phases, current, token);
    return { page, calls, batches, run };
  }
  return { bundle, document };
}

test('document-end reuses the claimed runtime without extra bridge calls or duplicate matchers', async () => {
  const f = await fixture();
  const ready = f.document('ready');
  const cold = f.document('other', false);
  for (const d of [ready, cold]) {
    assert.equal((await d.run()).failedScriptCount, 0);
    assert.equal(d.page.fixture, true);
    assert.equal(d.calls.length, 3, 'only read, claim and submission');
    assert.equal(d.batches.length, 1);
  }
  console.log(JSON.stringify({ scriptChars: sample.length, runtimeChars: f.bundle.items[1].script.length,
    readyBatch: ready.batches[0].length, coldBatch: cold.batches[0].length,
    readyMatchers: matcherCount(ready.batches[0]), coldMatchers: matcherCount(cold.batches[0]),
    readyAllCalls: ready.calls.reduce((n, s) => n + s.length, 0), coldAllCalls: cold.calls.reduce((n, s) => n + s.length, 0) }));
  assert.equal(f.bundle.items.length, 2);
  assert.equal(matcherCount(f.bundle.items[1].script), 1);
  assert.equal(factoryCount(ready.batches[0]), 0);
  assert.equal(matcherCount(ready.batches[0]), 0);
  assert.equal(factoryCount(cold.batches[0]), 1);
  assert.equal(matcherCount(cold.batches[0]), 1);
  assert.ok(ready.batches[0].length < 15000);
  assert.ok(cold.batches[0].length < f.bundle.items[1].script.length + 15000);
});

test('start-only, mixed and idle phases keep their bootstrap and never duplicate script effects', async () => {
  for (const phases of [['document-start'], ['document-start', 'document-end', 'document-idle'], ['document-idle']]) {
    const f = await fixture(phases);
    const d = f.document('start');
    assert.equal((await d.run()).failedScriptCount, 0);
    assert.equal(d.batches.length, phases.filter(phase => phase !== 'document-start').length);
    assert.deepEqual(d.page.runs, phases.length === 1 ? [] : ['script-0', 'script-1', 'script-2']);
    if (phases.length === 1) assert.equal(d.page.fixture, true);
    for (const source of d.batches) assert.equal(factoryCount(source) + matcherCount(source), 0);
  }
});

test('unverified scripts install the runtime at most once, then a new document can run a verified batch', async () => {
  const f = await fixture(['document-end', 'document-end']);
  const first = f.document('first', false);
  const second = f.document('second');
  for (const d of [first, second]) {
    assert.equal((await d.run()).failedScriptCount, 0);
    assert.deepEqual(d.page.runs, ['script-0', 'script-1']);
  }
  assert.deepEqual(first.batches.map(factoryCount), [1, 0]);
  assert.deepEqual(second.batches.map(factoryCount), [0]);
  await second.run();
  assert.deepEqual(second.batches.map(factoryCount), [0], 'existing reports prevent another submission');
});

test('a runtime lost between claim and submission is rebuilt before any script body runs', async () => {
  for (const key of ['__airaUserScriptIsExcludedV1', '__airaUserScriptMatchesV1', '__airaUserScriptRuntimeFactoryV1']) {
    const f = await fixture();
    const doc = f.document('current', true, (source, page, execute) => {
      if (source.includes('function airaUserScriptClaimDocumentExecution()')) {
        const result = execute();
        removeGlobal(page, key);
        return JSON.stringify(result);
      }
    });
    assert.equal((await doc.run()).failedScriptCount, 0);
    assert.equal(doc.page.fixture, true);
    assert.equal(doc.page.__airaUserScriptReports.length, 1);
    assert.deepEqual(doc.batches.map(factoryCount), [0, 1]);
  }
});

test('a missing token, incomplete runtime or unreadable claim keeps the self-contained path', async () => {
  const f = await fixture();
  for (const reason of ['token', 'matcher', 'unreadable']) {
    const d = f.document(reason === 'token' ? '' : reason, true, (source, page, execute) => {
      if (!source.includes('function airaUserScriptClaimDocumentExecution()')) return;
      if (reason === 'matcher') removeGlobal(page, '__airaUserScriptMatchesV1');
      if (reason === 'unreadable') { execute(); return 'bad response'; }
    });
    assert.equal((await d.run()).failedScriptCount, 0);
    assert.equal(d.page.fixture, true);
    assert.deepEqual(d.batches.map(factoryCount), [1]);
    assert.deepEqual(d.batches.map(matcherCount), [1]);
  }
});

test('navigation wins over a missing runtime and a lost result never triggers replay', async () => {
  const f = await fixture();
  const stale = f.document('old', true, (source, page) => {
    if (source.includes('function airaUserScriptBatch()')) {
      page.__airaUserScriptDocumentIdentity = 'new';
      removeGlobal(page, '__airaUserScriptRuntimeFactoryV1');
    }
  });
  await assert.rejects(stale.run(), /userscript-stale-document/);
  assert.equal(stale.page.fixture, undefined);
  assert.deepEqual(stale.batches.map(factoryCount), [0]);
  const lost = f.document('lost', true, (source, page, execute) => {
    if (source.includes('function airaUserScriptBatch()')) {
      execute();
      throw new Error('transport');
    }
  });
  assert.equal((await lost.run()).failedScriptCount, 1);
  assert.equal(lost.page.fixture, true);
  assert.deepEqual(lost.batches.map(factoryCount), [0]);
});

test('the compact batch cannot recover into another document after it reports a missing runtime', async () => {
  const f = await fixture();
  let current = true;
  const d = f.document('old', true, (source, page, execute) => {
    if (!source.includes('function airaUserScriptBatch()')) return;
    removeGlobal(page, '__airaUserScriptMatchesV1');
    const result = execute();
    current = false;
    return result;
  });
  await assert.rejects(d.run(() => current), /userscript-stale-document/);
  assert.equal(d.page.fixture, undefined);
  assert.deepEqual(d.batches.map(factoryCount), [0]);
});
