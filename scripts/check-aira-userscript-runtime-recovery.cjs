const assert = require('node:assert/strict');
const vm = require('node:vm');
const { test } = require('node:test');
const { environment, storage } = require('./lib/aira-userscript-fixture.cjs');

const diagnosticsName = 'aira_browser_userscript_runtime_state';

async function fixture(count = 1, options = {}) {
  const data = storage({ count, sourceBytes: 64, dependencyBytes: 2, resourceBytes: 0, valueBytes: 0 });
  data.preferences.get(diagnosticsName).set('user_script_runtime_state', JSON.stringify({ records: [], updatedAt: 1 }));
  const e = environment(data, options);
  await e.readiness.initializeExecutionState();
  await e.readiness.initializeDiagnostics();
  for (const script of e.repository.listScripts()) {
    await e.repository.saveInstalledState({ ...script, runAt: 'document-end' });
  }
  const { coordinator } = e.runtime();
  const calls = [];
  const record = (index = 0) => coordinator.runtimeStateRepository.findRecord('script-' + index);
  // Keep the real claim, document identity, injection and report scripts. Only interrupt the
  // controller where a test needs to simulate a lost response, a navigation or a submission error.
  function document(token, submit = (_ids, execute) => execute()) {
    const location = new URL('https://example.com/' + token);
    const context = vm.createContext({ URL, console, location, __airaUserScriptDocumentIdentity: token });
    vm.runInContext('var window = globalThis, top = window, self = window;', context);
    const controller = { async runJavaScript(source) {
      const execute = () => vm.runInContext(source, context);
      if (!source.includes('function airaUserScriptBatch()')) return execute();
      const ids = Array.from(source.matchAll(/sourceURL=aira-userscript-(script-\d+)\.js/g), match => match[1]);
      calls.push(ids);
      return submit(ids, execute);
    } };
    return () => coordinator.injectForCurrentPage('tab', location.href, controller, false, ['document-end'], () => true, token);
  }
  return { ...e, coordinator, document, calls, record };
}

test('temporary submission error retries on the next document only, without counting a duplicate claim', async () => {
  const e = await fixture();
  const first = e.document('first', () => { throw new Error('temporarily unavailable'); });
  assert.equal((await first()).failedScriptCount, 1);
  assert.match(e.record().lastErrorMessage, /temporarily unavailable/);
  const duplicate = await first();
  assert.equal(duplicate.executionReportCount, 0);
  assert.equal(e.record().runCount, 1);
  assert.equal((await e.document('second')()).failedScriptCount, 0);
  assert.deepEqual(e.calls, [['script-0'], ['script-0']]);
  assert.equal(e.record().status, 'success');
  assert.equal(e.record().runCount, 2);
  assert.equal(e.record().failureCount, 1);
});

test('repeated independent losses only pause that revision and preserve the actual failure on skips', async () => {
  const e = await fixture(2);
  const loseFirst = (ids, execute) => ids.includes('script-0') ? '[]' : execute();
  for (const token of ['one', 'two']) {
    const summary = await e.document(token, loseFirst)();
    assert.equal(summary.failedScriptCount, 1);
    assert.equal(e.record(1).status, 'success');
  }
  const failure = e.record();
  assert.equal(failure.failureCount, 2);
  const mixed = await e.document('three')();
  assert.equal(mixed.injectedScriptCount, 1);
  assert.equal(mixed.executionReportCount, 1);
  assert.equal(mixed.failedScriptCount, 0);
  assert.equal(e.record().status, 'skipped');
  assert.equal(e.record().lastSkipReason, 'execution_cooldown');
  for (const field of ['runCount', 'failureCount', 'lastRunAt', 'lastFailureAt', 'lastSuccessAt', 'lastErrorMessage']) {
    assert.equal(e.record()[field], failure[field], field);
  }
  assert.equal(e.record(1).runCount, 3);
  const edited = e.repository.findScript('script-0');
  await e.repository.saveInstalledState({ ...edited, updatedAt: edited.updatedAt + 1, source: edited.source + '\nvoid 0;' });
  assert.equal((await e.document('four')()).failedScriptCount, 0);
  assert.equal(e.record().status, 'success');
  assert.deepEqual(e.calls.slice(-2).sort(), [['script-0'], ['script-1']]);
});

test('an initially healthy script retries independently after the cooldown', async (t) => {
  const e = await fixture();
  let now = Date.now();
  t.mock.method(Date, 'now', () => now);
  await e.document('healthy')();
  for (const token of ['one', 'two']) await e.document(token, () => '[]')();
  now += 29_999;
  const paused = await e.document('three')();
  assert.equal(paused.failedScriptCount, 0);
  assert.equal(paused.skipReason, 'execution_cooldown');
  assert.equal(paused.injectedScriptCount, 0);
  assert.equal(e.calls.length, 3);
  now += 1;
  await e.document('four')();
  assert.equal(e.record().status, 'success');
  assert.equal(e.calls.length, 4);
});

test('losing a verified batch response never replays that document and forces an independent next attempt', async () => {
  const e = await fixture(2);
  await e.document('first')();
  const lost = await e.document('second', (_ids, execute) => { execute(); throw new Error('transport'); })();
  assert.equal(lost.failedScriptCount, 2);
  assert.deepEqual(e.calls, [['script-0'], ['script-1'], ['script-0', 'script-1']]);
  const next = await e.document('third')();
  assert.equal(next.failedScriptCount, 0);
  assert.deepEqual(e.calls.slice(-2), [['script-0'], ['script-1']]);
  assert.equal(e.record().failureCount, 1);
  assert.equal(e.record(1).failureCount, 1);
});

test('diagnostic text and script-reported errors cannot drive the execution policy', async () => {
  const e = await fixture();
  const message = 'javascript-execution-failed-without-report';
  await e.coordinator.runtimeStateRepository.recordFailure('script-0', 'https://example.com/', 'document-end', message);
  const report = JSON.stringify([{ scriptId: 'script-0', success: false, errorMessage: message }]);
  await e.document('first', () => report)();
  await e.document('second', () => report)();
  await e.document('third')();
  assert.equal(e.calls.length, 3);
  assert.equal(e.record().status, 'success');
});

test('an unavailable diagnostics store cannot turn a completed submission into a retry', async () => {
  const e = await fixture(1, { beforeFlush(name) {
    if (name === diagnosticsName) throw new Error('diagnostics unavailable');
  } });
  const summary = await e.document('first')();
  assert.equal(summary.executionReportCount, 1);
  assert.equal(summary.failedScriptCount, 0);
  assert.equal(e.calls.length, 1);
});

test('a stale document response cannot start or extend a pause', async () => {
  const e = await fixture();
  await e.document('first', () => '[]')();
  await assert.rejects(e.document('second', () => '{"staleDocument":true}')(), /userscript-stale-document/);
  assert.equal(e.record().runCount, 1);
  await e.document('third')();
  assert.equal(e.record().status, 'success');
  assert.equal(e.record().failureCount, 1);
});

test('skipping a page before any submission leaves run and success counters untouched', async () => {
  const e = await fixture();
  const summary = await e.coordinator.injectForCurrentPage('tab', 'https://example.com/', undefined, false);
  assert.equal(summary.skipReason, 'missing_controller');
  assert.equal(e.record().status, 'skipped');
  for (const field of ['runCount', 'failureCount', 'lastRunAt', 'lastFailureAt', 'lastSuccessAt']) {
    assert.equal(e.record()[field], 0, field);
  }
  assert.equal((await e.document('with-controller')()).failedScriptCount, 0);
  assert.equal(e.record().runCount, 1);
});
