const assert = require('node:assert/strict');
const crypto = require('node:crypto');
const vm = require('node:vm');
const { test } = require('node:test');
const { boot, environment, installed, storage, counts, platformRoot, startupKey, startupStore, MiB } =
  require('./lib/aira-userscript-fixture.cjs');

const small = { count: 1, sourceBytes: 64, dependencyBytes: 1, resourceBytes: 0, valueBytes: 0 };
const turns = async () => { for (let turn = 0; turn < 300; turn += 1) await Promise.resolve(); };

function assertNoExecutionPayload(e) {
  assert.equal(e.metrics.fileAccesses, 0, 'disabled startup must not touch GM manifest, values or journals');
  assert.equal(e.metrics.preferenceOpens.includes('aira_browser_userscripts'), false,
    'a separate disabled hint avoids opening the large package Preferences store');
  assert.equal(e.metrics.preferenceOpens.includes('aira_browser_userscript_runtime_state'), false,
    'execution readiness does not initialize diagnostics');
  assert.equal(e.values.readReadiness().status, 'idle');
  assert.equal(e.readiness.listExecutionReadyScripts().length, 0);
}

test('indexed disabled cold boot reads no package payload or GM values while enabled scripts keep their first execution data', async () => {
  const enabled = await boot({ enabled: true, hint: true });
  const disabled = await boot({ enabled: false, hint: false });
  const clean = await boot({ count: 0, hint: false });
  assertNoExecutionPayload(disabled); assertNoExecutionPayload(clean);
  assert.ok(enabled.counts.preferenceChars > 10 * MiB && enabled.metrics.preferenceReads.every(item => item.chars < 16 * MiB) &&
    enabled.counts.gmFileBytes > 8 * MiB, 'fixture respects the platform 16 MiB per-value Preferences limit');
  assert.equal(enabled.values.readReadiness().status, 'ready');
  assert.equal(enabled.readiness.listExecutionReadyScripts().length, 4);
  assert.equal(enabled.values.readCommittedValueJson('script-0', 'fixture-value'), JSON.stringify('v'.repeat(2 * MiB)));
  assert.ok(disabled.counts.preferenceChars < 1024);
  for (const [scenario, result] of Object.entries({ enabled, disabled, clean })) {
    console.log(JSON.stringify({ scenario, hostElapsedMs: result.elapsedMs, ...result.counts }));
  }
});

test('legacy disabled startup migrates only metadata once and does not replay retained journals', async () => {
  const result = await boot({ ...small, enabled: false, journalEntries: 2000 });
  assert.equal(result.repository.listScripts().length, 1);
  assert.equal(result.metrics.fileAccesses, 0);
  assert.equal(result.values.readReadiness().status, 'idle');
  const hint = JSON.parse(result.data.preferences.get(startupStore).get(startupKey));
  assert.equal(hint.hasEnabledScripts, false);
  const second = environment(result.data);
  await second.readiness.initializeExecutionState();
  assertNoExecutionPayload(second);
});

test('unknown, malformed and unsupported startup hints fall back to authoritative metadata', async () => {
  for (const hint of ['{', '{}', '{"schemaVersion":2,"hasEnabledScripts":false}',
    '{"schemaVersion":1,"hasEnabledScripts":"false"}']) {
    const result = await boot({ ...small, enabled: true, hint });
    assert.equal(result.readiness.findExecutionReadyScript('script-0').enabled, true);
    assert.equal(result.values.readReadiness().status, 'ready');
  }
});

test('slow diagnostics are independent of enabled or disabled execution readiness', async () => {
  const diagnosticsGate = new Promise(() => {});
  for (const enabled of [false, true]) {
    const e = environment(storage({ ...small, enabled, hint: enabled }), { diagnosticsGate });
    let settled = false;
    e.readiness.initializeExecutionState().then(() => { settled = true; });
    await turns();
    assert.equal(settled, true, 'unresolved diagnostics must not hold execution readiness');
    assert.equal(e.metrics.preferenceOpens.includes('aira_browser_userscript_runtime_state'), false);
  }
});

test('enabling a lazily loaded package restores committed GM values before publishing enabled state', async () => {
  let release;
  const valuesGate = new Promise(resolve => { release = resolve; });
  const e = environment(storage({ ...small, enabled: false, hint: false, journalEntries: 20 }), { valuesGate });
  await e.readiness.initializeExecutionState();
  const lifecycle = e.lifecycle();
  let settled = false;
  const pending = lifecycle.setScriptEnabled('script-0', true).then(() => { settled = true; });
  await turns();
  assert.equal(e.repository.findScript('script-0').enabled, false);
  assert.equal(settled, false);
  release(); await pending;
  await e.readiness.initializeExecutionState();
  assert.equal(e.repository.findScript('script-0').enabled, true);
  assert.equal(e.readiness.findExecutionReadyScript('script-0').enabled, true);
  assert.equal(e.values.readCommittedValueJson('script-0', 'journal-value'), JSON.stringify('j'.repeat(1024)));
  const fileReadCount = e.metrics.fileReads.length;
  await lifecycle.setScriptEnabled('script-0', false);
  await e.readiness.initializeExecutionState();
  await lifecycle.setScriptEnabled('script-0', true);
  await e.readiness.initializeExecutionState();
  assert.equal(e.metrics.fileReads.length, fileReadCount, 'same authoritative store is retained across toggles');
});

test('readiness rechecks a previously empty execution state after repository changes', async () => {
  const e = environment(storage({ ...small, enabled: false, hint: false }));
  await e.readiness.initializeExecutionState();
  await e.repository.initialize();
  const script = e.repository.findScript('script-0'); script.enabled = true;
  await e.repository.saveInstalledState(script);
  const first = e.readiness.initializeExecutionState(), second = e.readiness.initializeExecutionState();
  assert.equal(first, second, 'concurrent execution initialization is coalesced');
  await first;
  assert.equal(e.values.readReadiness().status, 'ready');
  assert.equal(e.readiness.findExecutionReadyScript('script-0').enabled, true);
});

test('payload persistence invalidates the hint before commit and a failed final hint remains safely unknown', async () => {
  const data = storage({ ...small, enabled: false, hint: false });
  let failFinal = false;
  const e = environment(data, { beforeFlush(name, values) {
    if (failFinal && name === startupStore && JSON.parse(values.get(startupKey)).hasEnabledScripts === true) {
      throw new Error('synthetic hint flush failure');
    }
  } });
  await e.repository.initialize();
  const script = e.repository.findScript('script-0'); script.enabled = true;
  failFinal = true;
  await e.repository.saveInstalledState(script);
  const hint = JSON.parse(data.preferences.get(startupStore).get(startupKey));
  assert.equal(hint.hasEnabledScripts, undefined);
  const writes = e.metrics.persistenceEvents.filter(event => event.operation === 'put');
  const payloadIndex = writes.findIndex(event => event.name === 'aira_browser_userscripts');
  assert.ok(payloadIndex > 0);
  assert.equal(JSON.parse(writes[payloadIndex - 1].value).hasEnabledScripts, undefined);
  const second = environment(data); await second.readiness.initializeExecutionState();
  assert.equal(second.readiness.findExecutionReadyScript('script-0').enabled, true);
});

test('failed hint invalidation leaves package and durable disabled hint unchanged', async () => {
  const data = storage({ ...small, enabled: false, hint: false });
  let failUnknown = false;
  const e = environment(data, { beforeFlush(name, values) {
    if (failUnknown && name === startupStore && JSON.parse(values.get(startupKey)).hasEnabledScripts === undefined) {
      throw new Error('synthetic invalidation flush failure');
    }
  } });
  await e.repository.initialize();
  const script = e.repository.findScript('script-0'); script.enabled = true;
  failUnknown = true;
  await assert.rejects(e.repository.saveInstalledState(script), /invalidation/);
  assert.equal(e.repository.findScript('script-0').enabled, false);
  assert.equal(JSON.parse(data.preferences.get('aira_browser_userscripts').get('user_script_settings')).packages[0].metadata.enabled, false);
  assert.equal(JSON.parse(data.preferences.get(startupStore).get(startupKey)).hasEnabledScripts, false);
});

test('invalid authoritative metadata is preserved and never cached as all-disabled', async () => {
  const data = storage({ ...small, enabled: true });
  const broken = '{"scripts":';
  data.preferences.get('aira_browser_userscripts').set('user_script_settings', broken);
  const e = environment(data);
  await assert.rejects(e.readiness.initializeExecutionState(), /userscript-metadata-invalid-state/);
  assert.equal(data.preferences.get('aira_browser_userscripts').get('user_script_settings'), broken);
  assert.equal(data.preferences.get(startupStore).has(startupKey), false);
  assert.equal(e.metrics.fileAccesses, 0);
  assert.equal(e.readiness.listExecutionReadyScripts().length, 0);
});

test('failed package flush leaves the startup hint unknown and preserves the previous durable packages', async () => {
  const data = storage({ ...small, enabled: false, hint: false });
  let failPayload = false;
  const e = environment(data, { beforeFlush(name) {
    if (failPayload && name === 'aira_browser_userscripts') throw new Error('synthetic package flush failure');
  } });
  await e.repository.initialize();
  const script = e.repository.findScript('script-0'); script.enabled = true;
  failPayload = true;
  await assert.rejects(e.repository.saveInstalledState(script), /package flush/);
  assert.equal(e.repository.findScript('script-0').enabled, false);
  assert.equal(JSON.parse(data.preferences.get(startupStore).get(startupKey)).hasEnabledScripts, undefined);
  const second = environment(data); await second.readiness.initializeExecutionState();
  assert.equal(second.repository.findScript('script-0').enabled, false);
  assert.equal(second.metrics.fileAccesses, 0);
});

test('an unreadable retained GM document is preserved and cannot become an empty executable state', async () => {
  const data = storage({ ...small, enabled: true, hint: true });
  const filename = Array.from(data.files.keys()).find(name => name.endsWith('.json') && name.includes('/scripts/'));
  const broken = Buffer.from('{"schemaVersion":');
  data.files.set(filename, broken);
  const e = environment(data); await e.readiness.initializeExecutionState();
  assert.equal(e.readiness.findExecutionReadyScript('script-0'), undefined);
  assert.equal(e.readiness.listExecutionReadyScripts().length, 0);
  assert.equal(data.files.get(filename), broken);
});

test('install and overwrite load retained disabled metadata before duplicate checks or first enabled execution', async () => {
  const data = storage({ ...small, enabled: false, hint: false, valueBytes: 32 });
  const e = environment(data); await e.readiness.initializeExecutionState();
  const source = name => '// ==UserScript==\n// @name ' + name + '\n// @namespace fixture\n' +
    '// @match https://example.com/*\n// @run-at document-start\n// @grant GM_getValue\n// ==/UserScript==\nvoid 0;';
  const lifecycle = e.lifecycle();
  const overwrite = await lifecycle.saveInteractiveSource({ source: source('script-0'), sourceUrl: '',
    installSource: 'paste', existingScriptId: '' });
  assert.equal(overwrite.status, 'updated');
  assert.equal(overwrite.scriptId, 'script-0');
  assert.equal(e.repository.listScripts().length, 1);
  assert.equal(e.repository.findScript('script-0').enabled, false);
  assert.equal(e.metrics.fileAccesses, 0, 'overwriting a disabled package does not initialize GM values');
  const installed = await lifecycle.saveInteractiveSource({ source: source('new-script'), sourceUrl: '',
    installSource: 'paste', existingScriptId: '' });
  assert.equal(installed.status, 'installed');
  assert.equal(e.repository.listScripts().length, 2);
  assert.equal(e.readiness.findExecutionReadyScript(installed.scriptId).runAt, 'document-start');
  assert.equal(e.values.readCommittedValueJson('script-0', 'fixture-value'), JSON.stringify('v'.repeat(32)));
});


function sourceEditor(e, surface = 'page') {
  const signal = { count: 0, bump() { return ++this.count; } };
  const packages = e.lifecycle(), session = e.installSession(packages, signal);
  const owner = { windowId: 'fixture', surface, dataScope: 'profile_persistent',
    privacyMode: 'regular', boundarySource: 'fixture', hostSessionId: '' };
  owner.hostSessionId = session.registerManualSourceInstallHost(owner);
  return { packages, session, owner, signal };
}

const editableSource = name => '// ==UserScript==\n// @name ' + name + '\n// @namespace fixture\n' +
  '// @match https://example.com/*\n// @grant GM_getValue\n// @require https://fixture.invalid/dependency.js\n' +
  '// @resource fixture https://fixture.invalid/resource\n// ==/UserScript==\nvoid 0;';

test('editing installed source preserves identity, origin, dependencies and GM values across restart', async () => {
  for (const installSource of ['url', 'file', 'paste', 'gallery']) {
    const e = await boot({ ...small, valueBytes: 8 });
    const script = e.repository.findScript('script-0');
    script.source = editableSource(script.id) + ' '.repeat(8192) + '// tail';
    script.installSource = installSource;
    if (installSource === 'paste') script.sourceUrl = '';
    if (installSource === 'file') script.sourceUrl = 'file://fixture/script.user.js';
    script.enabled = installSource !== 'url';
    script.updateUrl = 'https://fixture.invalid/check.meta.js';
    script.lastCheckedAt = 42;
    await e.repository.saveInstalledState(script);
    const { session, owner, packages, signal } = sourceEditor(e, installSource === 'file' ? 'native_tab' : 'page');
    packages.dependencyFetchService.materialize = () => assert.fail('unchanged dependencies must work offline');
    const token = session.beginManualSourceEdit(owner, script.id);
    assert.ok(token);
    assert.equal(session.getManualSourceEditSource(token), script.source);
    const edited = '  \n' + script.source.replace(script.id, 'Renamed').replace('GM_getValue', 'GM_setValue') + '\r\n';
    assert.equal(session.prepareInstalledSourceEditPreview(owner, token, edited), '');
    assert.equal(signal.count, 0);
    assert.equal(session.consumeManualSourceEditCompletion(owner), '');
    assert.equal(session.resumeManualSourceInstall(owner), '');
    const state = session.getStateForInstallSurface(owner, token);
    assert.equal(state.editingInstalledSource, true);
    assert.equal(state.existingTarget.scriptId, script.id);
    assert.equal(state.preview.status, 'ready');
    assert.equal(state.preview.candidate.grants[0], 'GM_setValue');
    assert.equal(state.preview.candidate.updateUrl, script.updateUrl);
    assert.equal(e.repository.findScript(script.id).source, script.source);
    assert.equal((await session.commit()).status, 'failed');
    assert.equal((await session.commit(undefined, owner, token)).status, 'updated');
    assert.equal(session.getStateForInstallSurface(owner, token).preview.status, 'ready');
    assert.equal(session.releaseManualSourceInstall(owner, token), true);
    const reopened = environment(e.data);
    await reopened.repository.initialize();
    await reopened.values.initialize();
    assert.equal(reopened.repository.listScripts().length, 1);
    const saved = reopened.repository.findScript(script.id);
    for (const key of ['enabled', 'installSource', 'sourceUrl', 'updateUrl', 'createdAt', 'lastCheckedAt']) {
      assert.equal(saved[key], script[key], key);
    }
    assert.equal(saved.name, 'Renamed');
    assert.equal(saved.source, edited);
    assert.equal(saved.requireSources[0], script.requireSources[0]);
    assert.equal(saved.resources[0].url, script.resources[0].url);
    assert.equal(reopened.values.readCommittedValueJson(script.id, 'fixture-value'), JSON.stringify('v'.repeat(8)));
  }
});

test('invalid, conflicting, cancelled and stale source edits cannot replace another package or recreate one', async () => {
  const e = await boot({ ...small, count: 2 });
  const script = e.repository.findScript('script-0');
  script.source = editableSource(script.id);
  script.sourceUrl = 'https://fixture.invalid/first.user.js';
  await e.repository.saveInstalledState(script);
  const { session, owner } = sourceEditor(e);
  assert.equal(session.beginManualSourceEdit(owner, 'missing'), '');
  const cancelled = session.beginManualSourceEdit(owner, script.id);
  assert.ok(session.prepareInstalledSourceEditPreview(owner, cancelled, 'invalid'));
  assert.equal(session.prepareInstalledSourceEditPreview(owner, cancelled, editableSource('script-1')),
    'app.string.user_script_edit_identity_conflict');
  assert.equal(session.cancelManualSourceEdit(cancelled), true);
  assert.equal(session.consumeManualSourceEditCompletion(owner), '');
  assert.equal(e.repository.findScript(script.id).source, script.source);
  const token = session.beginManualSourceEdit(owner, script.id);
  const edited = script.source + '\n// edited';
  const other = { ...owner, windowId: 'other' };
  assert.ok(session.prepareInstalledSourceEditPreview(other, token, edited));
  assert.equal(session.prepareInstalledSourceEditPreview(owner, token, edited), '');
  assert.equal(session.returnToInstalledSourceEdit(other, token), false);
  assert.equal(session.returnToInstalledSourceEdit(owner, token), true);
  assert.equal(session.hasManualSourceInstallClaim(), false);
  assert.equal(session.getManualSourceEditSource(token), edited);
  assert.equal(session.prepareInstalledSourceEditPreview(owner, token, edited), '');
  script.source += '\n// newer copy';
  await e.repository.saveInstalledState(script);
  assert.equal((await session.commit(undefined, owner, token)).errorMessage, 'app.string.user_script_edit_stale');
  assert.equal(e.repository.findScript(script.id).source, script.source);
  assert.equal(session.returnToInstalledSourceEdit(owner, token), true);
  assert.equal(session.prepareInstalledSourceEditPreview(owner, token, edited), 'app.string.user_script_edit_stale');
  await e.repository.deleteScript(script.id);
  assert.ok(session.prepareInstalledSourceEditPreview(owner, token, edited));
  assert.equal(e.repository.findScript(script.id), undefined);
  assert.equal(e.repository.findScript('script-1').name, 'script-1');
});

test('editor preview and save remove declared update URLs but keep inherited addresses independently', async () => {
  for (const declared of ['update', 'download', 'both']) {
    const e = await boot(small);
    const script = e.repository.findScript('script-0');
    script.updateUrl = 'https://fixture.invalid/check.meta.js';
    script.downloadUrl = 'https://fixture.invalid/download.user.js';
    const update = declared !== 'download', download = declared !== 'update';
    const header = (update ? '// @updateURL ' + script.updateUrl + '\n' : '') +
      (download ? '// @downloadURL ' + script.downloadUrl + '\n' : '');
    const edited = editableSource(script.id);
    script.source = edited.replace('// ==/UserScript==', header + '// ==/UserScript==');
    await e.repository.saveInstalledState(script);
    const { session, owner } = sourceEditor(e);
    const token = session.beginManualSourceEdit(owner, script.id);
    assert.equal(session.prepareInstalledSourceEditPreview(owner, token, edited), '');
    const preview = session.getStateForInstallSurface(owner, token).preview.candidate;
    assert.equal(preview.updateUrl, update ? '' : script.updateUrl);
    assert.equal(preview.downloadUrl, download ? '' : script.downloadUrl);
    assert.equal((await session.commit(undefined, owner, token)).status, 'updated');
    const saved = e.repository.findScript(script.id);
    assert.equal(saved.updateUrl, preview.updateUrl);
    assert.equal(saved.downloadUrl, preview.downloadUrl);
  }
});

test('an unchanged @require with a missing cached script is downloaded again during an edit', async () => {
  const e = await boot(small);
  const script = e.repository.findScript('script-0');
  script.source = editableSource(script.id);
  script.requireSources = [];
  await e.repository.saveInstalledState(script);
  const { packages, session, owner } = sourceEditor(e);
  const token = session.beginManualSourceEdit(owner, script.id);
  assert.equal(session.prepareInstalledSourceEditPreview(owner, token, script.source + '\n// edit'), '');
  packages.dependencyFetchService.materialize = async () => ({
    dependencies: { requireSources: ['// restored'], resources: script.resources }, warnings: []
  });
  assert.equal((await session.commit(undefined, owner, token)).status, 'updated');
  assert.equal(e.repository.findScript(script.id).requireSources[0], '// restored');
});

test('edits refresh changed dependencies and keep the previous package on network failure', async () => {
  const e = await boot(small);
  const script = e.repository.findScript('script-0');
  script.source = editableSource(script.id);
  await e.repository.saveInstalledState(script);
  const { packages, session, owner } = sourceEditor(e);
  const token = session.beginManualSourceEdit(owner, script.id);
  const edited = script.source.replace('dependency.js', 'replacement.js');
  assert.equal(session.prepareInstalledSourceEditPreview(owner, token, edited), '');
  packages.dependencyFetchService.materialize = async candidate => {
    assert.equal(candidate.requireUrls[0], 'https://fixture.invalid/replacement.js');
    return { dependencies: { requireSources: [], resources: [] }, warnings: ['offline'] };
  };
  assert.equal((await session.commit(undefined, owner, token)).status, 'failed');
  assert.equal(e.repository.findScript(script.id).source, script.source);
  assert.equal(session.returnToInstalledSourceEdit(owner, token), true);
  assert.equal(session.getManualSourceEditSource(token), edited);
  assert.equal(session.prepareInstalledSourceEditPreview(owner, token, edited), '');
  packages.dependencyFetchService.materialize = async () => ({
    dependencies: { requireSources: ['// replacement'], resources: script.resources }, warnings: []
  });
  assert.equal((await session.commit(undefined, owner, token)).status, 'updated');
  assert.equal(e.repository.findScript(script.id).requireSources[0], '// replacement');
});

test('an update check finishing late cannot restore the source from before an edit', async () => {
  const e = await boot(small);
  const script = e.repository.findScript('script-0');
  script.source = editableSource(script.id);
  await e.repository.saveInstalledState(script);
  const { packages, session, owner } = sourceEditor(e);
  let finish;
  packages.updateService.checkScript = () => new Promise(resolve => { finish = resolve; });
  const pending = packages.checkScriptUpdate(script.id);
  await turns();
  const token = session.beginManualSourceEdit(owner, script.id);
  const edited = script.source + '\n// newest';
  assert.equal(session.prepareInstalledSourceEditPreview(owner, token, edited), '');
  assert.equal((await session.commit(undefined, owner, token)).status, 'updated');
  finish({ status: 'up-to-date', checkedAt: 123 });
  await pending;
  assert.equal(e.repository.findScript(script.id).source, edited);
});

test('new manual source still returns to the original management surface for confirmation', async () => {
  const e = await boot(small);
  const { session, owner, signal } = sourceEditor(e);
  const token = session.beginManualSourceEdit(owner);
  assert.equal(session.getManualSourceEditSource(token), '');
  const source = editableSource('New');
  assert.ok(session.prepareInstalledSourceEditPreview(owner, token, source));
  assert.equal(session.completeManualSourceEdit(token, source), true);
  assert.equal(signal.count, 1);
  assert.equal(session.consumeManualSourceEditCompletion(owner), token);
  const draft = session.getStateForInstallSurface(owner, token);
  assert.equal(draft.editingInstalledSource, false);
  assert.equal(draft.installSource, 'paste');
  assert.equal(draft.existingTarget.scriptId, '');
  assert.equal(session.returnToInstalledSourceEdit(owner, token), false);
  assert.equal(session.releaseManualSourceInstall(owner, token), true);
});

test('a newer host cannot adopt a private edit preview or be blocked by a dismissed editor', async () => {
  const e = await boot(small);
  const { session, owner } = sourceEditor(e);
  const token = session.beginManualSourceEdit(owner, 'script-0');
  assert.equal(session.prepareInstalledSourceEditPreview(owner, token, editableSource('Edited')), '');
  const newer = { ...owner, hostSessionId: session.registerManualSourceInstallHost(owner) };
  assert.equal(session.resumeManualSourceInstall(newer), '');
  assert.equal(session.getStateForInstallSurface(newer, token), undefined);
  assert.equal(session.unregisterManualSourceInstallHost(owner), true);
  assert.equal(session.hasManualSourceInstallClaim(), false);
  assert.ok(session.beginManualSourceEdit(newer, 'script-0'));
});

test('large retained GM cache reaches first execution without per-byte native Buffer reads', async () => {
  const data = storage({ ...small, enabled: true, hint: true, valueBytes: 5 * MiB });
  const filename = Array.from(data.files.keys()).find(name => name.includes('/scripts/'));
  const document = JSON.parse(data.files.get(filename).toString());
  // JSON includes CJK, astral Unicode, NUL, escapes and an unpaired surrogate.
  const expected = JSON.stringify('中文🌏\u0000\n\"\\\ud800' + 'v'.repeat(5 * MiB));
  document.values[0].valueJson = expected;
  data.files.set(filename, Buffer.from(JSON.stringify(document)));
  const originalBytes = data.files.get(filename);
  const e = environment(data, { countBufferIndexReads: true });
  await e.readiness.initializeExecutionState();
  assert.equal(e.values.readReadiness().status, 'ready');
  assert.equal(e.readiness.findExecutionReadyScript('script-0').runAt, 'document-start');
  assert.equal(e.values.readCommittedValueJson('script-0', 'fixture-value'), expected);
  assert.equal(data.files.get(filename), originalBytes, 'startup must not rewrite retained state');
  assert.equal(e.metrics.scalarBufferReads, 0,
    'cold startup must not copy the retained cache through millions of native Buffer index reads');
});


test('GM commits keep exact UTF-8 bytes and byte capacity without per-byte native Buffer reads', async () => {
  const e = environment(storage({ count: 0 }), { countBufferIndexReads: true });
  let committed;
  const adapter = {
    readCommitted: async () => committed,
    replaceCommitted: async bytes => { committed = bytes; }
  };
  const store = e.createValueStore(adapter);
  await store.initialize();
  const expected = JSON.stringify('中文🌏\u0000\n\"\\\ud800'.repeat(10000));
  await store.commitMutations('fixture', [{ operation: 'set', key: 'cache', valueJson: expected }]);
  const document = JSON.parse(Buffer.from(committed).toString('utf8'));
  assert.equal(document.values[0].valueJson, expected);
  assert.deepEqual(Buffer.from(committed), Buffer.from(JSON.stringify(document), 'utf8'));
  const reopened = e.createValueStore(adapter);
  await reopened.initialize();
  assert.equal(reopened.readCommittedValueJson('fixture', 'cache'), expected);
  assert.equal(e.metrics.scalarBufferReads, 0);

  const limited = e.createValueStore(adapter, { maxValueBytes: MiB, maxStateBytes: committed.byteLength });
  await limited.initialize();
  const before = committed;
  await assert.rejects(limited.commitMutations('fixture', [
    { operation: 'set', key: 'extra', valueJson: JSON.stringify('中文🌏'.repeat(20)) }
  ]), /state-too-large/);
  assert.equal(committed, before, 'byte-limit rejection preserves the committed document');
});


test('deleting one package does not serialize or reparse another script large GM cache', async () => {
  const data = storage({ ...small, count: 2, enabled: true, hint: true, valueBytes: 5 * MiB });
  const e = environment(data);
  await e.readiness.initializeExecutionState();
  const retainedFile = platformRoot + '/scripts/' + crypto.createHash('sha256').update('script-1').digest('hex') + '.json';
  const retainedBytes = data.files.get(retainedFile);
  const before = counts(e.metrics);
  await e.lifecycle().deleteScript('script-0');
  const after = counts(e.metrics);
  assert.equal(e.repository.findScript('script-0'), undefined);
  assert.equal(e.values.readCommittedKeys('script-0').length, 0);
  assert.equal(e.values.readCommittedValueJson('script-1', 'fixture-value'), JSON.stringify('v'.repeat(5 * MiB)));
  assert.equal(data.files.get(retainedFile), retainedBytes);
  const reopened = environment(data);
  await reopened.readiness.initializeExecutionState();
  assert.equal(reopened.repository.findScript('script-0'), undefined);
  assert.equal(reopened.values.readCommittedKeys('script-0').length, 0);
  assert.equal(reopened.values.readCommittedValueJson('script-1', 'fixture-value'), JSON.stringify('v'.repeat(5 * MiB)));
  const work = { parseChars: after.jsonParseChars - before.jsonParseChars,
    stringifyChars: after.jsonStringifyChars - before.jsonStringifyChars };
  console.log(JSON.stringify({ scenario: 'delete-with-unrelated-5MiB-cache', ...work }));
  assert.ok(work.parseChars < 64 * 1024 && work.stringifyChars < 64 * 1024,
    'deleting a package must not encode or decode unrelated GM payloads: ' + JSON.stringify(work));
});


test('package deletion waits for durable manifest ACK before publishing and survives reopening', async () => {
  let release;
  const manifestWriteGate = new Promise(resolve => { release = resolve; });
  const data = storage({ ...small, count: 2, enabled: true, hint: true, valueBytes: 8 });
  const e = environment(data, { manifestWriteGate });
  await e.readiness.initializeExecutionState();
  let completed = false;
  const pending = e.lifecycle().deleteScript('script-0').then(() => { completed = true; });
  await new Promise(resolve => setTimeout(resolve, 25));
  await turns();
  assert.equal(completed, false);
  assert.ok(e.metrics.fileWrites.some(write => write.filename.endsWith('/manifest.json.pending')));
  assert.ok(e.repository.findScript('script-0'));
  assert.equal(e.values.readCommittedValueJson('script-0', 'fixture-value'), JSON.stringify('v'.repeat(8)));
  release(); await pending;
  const reopened = environment(data); await reopened.readiness.initializeExecutionState();
  assert.equal(reopened.repository.findScript('script-0'), undefined);
  assert.equal(reopened.values.readCommittedKeys('script-0').length, 0);
  assert.equal(reopened.values.readCommittedValueJson('script-1', 'fixture-value'), JSON.stringify('v'.repeat(8)));
});

test('failed manifest write keeps package and GM values available for retry', async () => {
  const data = storage({ ...small, count: 2, enabled: true, hint: true, valueBytes: 8 });
  let rejectWrites = true;
  const e = environment(data, { beforeWrite(filename) { if (rejectWrites && filename.startsWith(platformRoot + '/')) throw new Error('fixture-write-failed'); } });
  await e.readiness.initializeExecutionState();
  await assert.rejects(e.lifecycle().deleteScript('script-0'));
  assert.ok(e.repository.findScript('script-0'));
  assert.equal(e.values.readCommittedKeys('script-0').length, 1);
  const reopened = environment(data); await reopened.readiness.initializeExecutionState();
  assert.ok(reopened.repository.findScript('script-0'));
  assert.equal(reopened.values.readCommittedKeys('script-0').length, 1);
  rejectWrites = false;
  await e.lifecycle().deleteScript('script-0');
  assert.equal(e.repository.findScript('script-0'), undefined);
});

test('deleting a package with an empty GM document removes its manifest entry without a value revision bump', async () => {
  const data = storage({ ...small, enabled: true, hint: true });
  const filename = Array.from(data.files.keys()).find(name => name.includes('/scripts/'));
  const document = JSON.parse(data.files.get(filename).toString()); document.values = [];
  data.files.set(filename, Buffer.from(JSON.stringify(document)));
  const e = environment(data); await e.readiness.initializeExecutionState();
  const revision = e.values.readReadiness().revision;
  await e.lifecycle().deleteScript('script-0');
  assert.equal(e.values.readReadiness().revision, revision);
  assert.equal(JSON.parse(data.files.get(platformRoot + '/manifest.json')).entries.length, 0);
  assert.equal(data.files.has(filename), false);
});

test('the document bundle stays empty until the first enable and empties again on last disable or deletion', async () => {
  for (const options of [{ count: 0 }, { ...small, enabled: false, hint: false }]) {
    const e = await boot(options);
    const { coordinator } = e.runtime();
    const empty = coordinator.buildDocumentStartScriptBundle(false);
    assert.equal(empty.items.length, 0);
    assert.deepEqual(coordinator.buildDocumentStartScriptBundle(false), empty);
    assert.equal(e.metrics.fileAccesses, 0);
    if (options.count === 0) continue;
    const lifecycle = e.lifecycle();
    await lifecycle.setScriptEnabled('script-0', true);
    const active = coordinator.buildDocumentStartScriptBundle(false);
    assert.notEqual(active.key, empty.key);
    assert.equal(active.items.length, 3);
    assert.match(active.items[2].script, /fixture-token-script-0/);
    await lifecycle.setScriptEnabled('script-0', false);
    assert.deepEqual(coordinator.buildDocumentStartScriptBundle(false), empty);
    await lifecycle.setScriptEnabled('script-0', true);
    assert.match(coordinator.buildDocumentStartScriptBundle(false).items[2].script, /fixture-token-script-0/);
    await lifecycle.deleteScript('script-0');
    assert.deepEqual(coordinator.buildDocumentStartScriptBundle(false), empty);
  }
});

test('startup keeps lifecycle retries until readiness and late-only scripts still receive document signals', async () => {
  function runBootstrap(bundle) {
    const phases = [];
    const window = {
      location: { href: 'https://example.com/' },
      requestAnimationFrame: callback => callback(),
      __airaUserScriptNativeBridge: { request: payload => phases.push(JSON.parse(payload).name) }
    };
    window.top = window;
    const document = Object.create({ get readyState() { return 'complete'; } });
    for (const item of bundle.items) vm.runInNewContext(item.script, { window, document });
    assert.deepEqual(phases, ['document_start', 'document_end', 'post_paint']);
    return typeof window.__airaUserScriptRuntimeFactoryV1 === 'function';
  }

  const e = environment(storage({ ...small, enabled: false, hint: false }));
  const { coordinator } = e.runtime();
  const initializing = e.readiness.initializeExecutionState();
  const pending = coordinator.buildDocumentStartScriptBundle(false);
  assert.equal(runBootstrap(pending), false);
  assert.equal(coordinator.buildDocumentStartScriptBundle(true).items.length, 0);
  await initializing;
  const empty = coordinator.buildDocumentStartScriptBundle(false);
  assert.notEqual(empty.key, pending.key);
  assert.equal(empty.items.length, 0);
  assertNoExecutionPayload(e);

  await e.repository.initialize();
  const script = e.repository.findScript('script-0');
  script.runAt = 'document-idle';
  await e.repository.saveInstalledState(script);
  await e.lifecycle().setScriptEnabled(script.id, true);
  const late = coordinator.buildDocumentStartScriptBundle(false);
  assert.notEqual(late.key, empty.key);
  assert.notEqual(late.key, pending.key);
  assert.equal(runBootstrap(late), true);
});

test('unchanged document-start bundle reuses its GM snapshot without rescanning a large value', async () => {
  const e = environment(storage({ ...small, enabled: true, hint: true, valueBytes: 5 * MiB }));
  await e.readiness.initializeExecutionState();
  let snapshots = 0;
  const readSnapshot = e.values.readCommittedRuntimeView.bind(e.values);
  e.values.readCommittedRuntimeView = id => { snapshots += 1; return readSnapshot(id); };
  const { coordinator } = e.runtime();
  const first = coordinator.buildDocumentStartScriptBundle(false);
  const coldSnapshots = snapshots;
  let scannedChars = 0;
  const fingerprint = coordinator.buildStringFingerprint.bind(coordinator);
  coordinator.buildStringFingerprint = value => { scannedChars += value.length; return fingerprint(value); };
  for (let n = 0; n < 3; n += 1) assert.deepEqual(coordinator.buildDocumentStartScriptBundle(false), first);
  console.log(JSON.stringify({ scenario: 'warm-document-start', snapshotReads: snapshots - coldSnapshots, scannedChars }));
  assert.equal(snapshots, coldSnapshots, 'cache hits must not rebuild the committed GM snapshot');
  assert.equal(scannedChars, 0, 'cache hits must not hash megabytes of unchanged values');
});

test('document-start cache refreshes committed values, equal-length source changes, token rotation and deletion', async () => {
  const e = environment(storage({ ...small, count: 2, enabled: true, hint: true, valueBytes: 8 }));
  await e.readiness.initializeExecutionState();
  const { coordinator, bridge } = e.runtime();
  let snapshots = 0;
  const readSnapshot = e.values.readCommittedRuntimeView.bind(e.values);
  e.values.readCommittedRuntimeView = id => { snapshots += 1; return readSnapshot(id); };
  const first = coordinator.buildDocumentStartScriptBundle(false);
  await e.values.commitMutations('script-1', [{ operation: 'set', key: 'fixture-value', valueJson: '"updated"' }]);
  const changed = coordinator.buildDocumentStartScriptBundle(false);
  assert.notEqual(changed.key, first.key);
  assert.ok(changed.items.some(item => item.script.includes('"fixture-value":"updated"')));
  assert.equal(changed.items[2].script, first.items[2].script, 'unrelated script keeps its prepared bytes');
  const afterRefresh = snapshots;
  assert.deepEqual(coordinator.buildDocumentStartScriptBundle(false), changed);
  assert.equal(snapshots, afterRefresh, 'an unrelated revision must not force repeated snapshot checks');

  const script = e.repository.findScript('script-0');
  script.source = script.source.slice(0, -1) + ';';
  await e.repository.saveInstalledState(script);
  const sourceChanged = coordinator.buildDocumentStartScriptBundle(false);
  assert.notEqual(sourceChanged.items[2].script, changed.items[2].script);
  bridge.tokenSuffix = '-rotated';
  const rotated = coordinator.buildDocumentStartScriptBundle(false);
  assert.notEqual(rotated.key, sourceChanged.key);
  assert.ok(rotated.items[2].script.includes('-rotated'));

  assert.equal(coordinator.buildDocumentStartScriptBundle(true).items.length, 0);
  assert.deepEqual(coordinator.buildDocumentStartScriptBundle(false), rotated);
  await e.lifecycle().deleteScript('script-0');
  const deleted = coordinator.buildDocumentStartScriptBundle(false);
  assert.equal(deleted.items.length, rotated.items.length - 1);
  assert.equal(deleted.items.some(item => item.script.includes('fixture-token-script-0')), false);
});

test('failed GM commit leaves the cached document-start snapshot at its committed revision', async () => {
  let failWrite = false;
  const e = environment(storage({ ...small, enabled: true, hint: true }), {
    beforeWrite() { if (failWrite) throw new Error('fixture-write-failed'); }
  });
  await e.readiness.initializeExecutionState();
  const { coordinator } = e.runtime();
  const first = coordinator.buildDocumentStartScriptBundle(false);
  failWrite = true;
  await assert.rejects(e.values.commitMutations('script-0', [
    { operation: 'set', key: 'fixture-value', valueJson: '"must-not-publish"' }
  ]));
  assert.deepEqual(coordinator.buildDocumentStartScriptBundle(false), first);
  failWrite = false;
  await e.values.commitMutations('script-0', [{ operation: 'set', key: 'fixture-value', valueJson: '"committed"' }]);
  assert.notEqual(coordinator.buildDocumentStartScriptBundle(false).key, first.key);
});

test('document-end preparation does not materialize unused GM snapshots', async () => {
  const e = environment(storage({ ...small, valueBytes: 5 * MiB }));
  await e.readiness.initializeExecutionState();
  let reads = 0;
  const read = e.values.readCommittedRuntimeView.bind(e.values);
  e.values.readCommittedRuntimeView = id => { reads++; return read(id); };
  const { coordinator } = e.runtime();
  assert.ok(coordinator.buildPreparedDocumentEndSource(e.repository.listScripts()).length > 0);
  assert.equal(reads, 0);
  const manual = coordinator.buildInjectionRequests(e.repository.listScripts(), true);
  assert.equal(reads, 1);
  assert.ok(manual[0].valueSnapshotLiteral.length > 5 * MiB);
});

test('repeated large GM writes keep journal replay bounded and preserve latest values', async () => {
  const data = storage(small), e = environment(data);
  await e.readiness.initializeExecutionState();
  for (let n = 0; n < 20; n++) await e.values.commitMutations('script-0', [
    { operation: 'set', key: 'cache', valueJson: JSON.stringify('x'.repeat(200 * 1024) + n) }
  ]);
  const bytes = Array.from(data.files).filter(([name]) => name.endsWith('.journal')).reduce((sum, [, b]) => sum + b.length, 0);
  assert.ok(bytes <= MiB, 'journal must not grow with total historical writes: ' + bytes);
  const reopened = environment(data); await reopened.readiness.initializeExecutionState();
  assert.equal(reopened.values.readCommittedValueJson('script-0', 'cache'), JSON.stringify('x'.repeat(200 * 1024) + 19));
});

function runtimeValueFixture(e) {
  const calls = [], saved = new Map(), pending = [];
  const window = {};
  let rejectWrites = false, deferWrites = false;
  const respond = payload => {
    if (payload.kind === 'getValues' || payload.kind === 'getValue') {
      const values = {};
      (payload.keys || [payload.key]).forEach(key => { if (saved.has(key)) values[key] = saved.get(key); });
      return { success: true, found: payload.kind === 'getValues' || saved.has(payload.key),
        valueJson: JSON.stringify(payload.kind === 'getValues' ? values : saved.get(payload.key)) };
    }
    if (rejectWrites) return { success: false, error: 'fixture-write-failed' };
    const mutations = payload.mutations || [{ key: payload.key, valueJson: payload.valueJson }];
    const transitions = mutations.map(m => ({ key: m.key, oldValueJson: saved.has(m.key) ? JSON.stringify(saved.get(m.key)) : undefined,
      newValueJson: m.valueJson, hasNewValue: true, hasOldValue: saved.has(m.key), scriptId: 'script-0' }));
    mutations.forEach(m => saved.set(m.key, JSON.parse(m.valueJson)));
    return { success: true, commit: { revision: calls.length, transitions } };
  };
  window.__airaUserScriptNativeBridge = {
    readValue(json) { const p = JSON.parse(json); calls.push(p); return JSON.stringify(respond(p)); },
    request(json) { const p = JSON.parse(json); calls.push(p);
      const ack = () => window.__airaUserScriptValueDispatch({ id: p.id, ...respond(p) });
      if (deferWrites && p.kind.startsWith('set')) pending.push(ack); else queueMicrotask(ack);
    }
  };
  let timerSerial = 0; const timers = new Map();
  const context = vm.createContext({ window, console, URL, setTimeout: (fn, ms) => {
    const id = ++timerSerial; timers.set(id, setTimeout(fn, ms)); return id;
  }, clearTimeout: id => { clearTimeout(timers.get(id)); timers.delete(id); } });
  const injection = e.runtime().coordinator.injectionService;
  vm.runInContext(injection.buildRuntimeFactoryInstallScript(), context);
  const routes = {};
  for (const name of ['getValue', 'getValues', 'setValue', 'setValues']) routes[name] = {
    requestKind: name, capability: 'GM_' + name
  };
  const api = window.__airaUserScriptRuntimeFactoryV1({ scriptId: 'script-0', nativeBridgeToken: 'token',
    grants: { getValue: true, getValues: true, setValue: true, setValues: true }, nativeRoutes: routes });
  return { api, calls, saved, pending, reject: value => { rejectWrites = value; }, defer: value => { deferWrites = value; } };
}

test('bulk GM APIs cross the bridge once and preserve defaults, cache, provisional writes and rollback', async () => {
  const e = environment(storage(small)), f = runtimeValueFixture(e);
  const keys = Array.from({ length: 20 }, (_, i) => 'key-' + i);
  keys.forEach((key, i) => f.saved.set(key, i));
  assert.equal(Object.keys(await f.api.GM.getValues(keys)).length, 20);
  assert.equal(f.calls.length, 1, 'one bulk native read');
  f.calls.length = 0;
  const values = Object.fromEntries(keys.map(key => [key, 'new-' + key]));
  f.defer(true);
  let settled = false;
  const write = f.api.GM.setValues(values).then(() => { settled = true; });
  assert.equal(f.calls.length, 1, 'one bulk native write');
  assert.equal(f.api.GM_getValue(keys[0]), values[keys[0]], 'provisional state is visible');
  await turns(); assert.equal(settled, false, 'wait for durable ack');
  f.pending.shift()(); await write;
  f.defer(false); f.reject(true);
  await assert.rejects(f.api.GM.setValues({ 'key-0': 'rejected', extra: true }));
  assert.equal(f.api.GM_getValue('key-0'), values['key-0']);
  assert.equal(f.api.GM_getValue('extra', 'absent'), 'absent');
  const defaults = await f.api.GM.getValues({ 'key-0': 0, absent: 'fallback' });
  assert.equal(defaults.absent, 'fallback');
  assert.equal(defaults['key-0'], values['key-0']);
  f.calls.length = 0;
  const g = runtimeValueFixture(e); keys.forEach(key => g.saved.set(key, 7));
  assert.equal(Object.keys(g.api.GM_getValues(keys)).length, 20);
  assert.equal(g.calls.length, 1, 'sync batch reads all missing keys in one request');
  g.api.GM_getValues(keys); assert.equal(g.calls.length, 1, 'sync batch reuses loaded keys');
});

test('metadata-only toggle and deletion do not serialize or rewrite installed source payloads', async () => {
  const data = storage({ ...small, count: 2, sourceBytes: 2 * MiB, dependencyBytes: MiB });
  const e = environment(data); await e.repository.initialize();
  const before = counts(e.metrics), filesBefore = e.metrics.fileWrites.length;
  const script = e.repository.findScript('script-0'); script.enabled = false;
  await e.repository.saveInstalledState(script);
  await e.repository.deleteScript('script-1');
  const chars = counts(e.metrics).jsonStringifyChars - before.jsonStringifyChars;
  assert.ok(chars < 64 * 1024, 'small settings must not encode megabytes of source: ' + chars);
  assert.deepEqual(e.metrics.fileWrites.slice(filesBefore).map(write => write.filename),
    [platformRoot + '/manifest.json.pending'], 'only the deleted script’s GM manifest changes');
  const reopened = environment(data); await reopened.repository.initialize();
  assert.equal(reopened.repository.listScripts().length, 1);
  assert.equal(reopened.repository.findScript('script-0').enabled, false);
  assert.equal(reopened.repository.findScript('script-0').source, script.source);
  assert.equal(reopened.repository.findScript('script-0').requireSources[0], script.requireSources[0]);
});

test('journal compaction survives interrupted cleanup and rejects a snapshot write failure without losing the previous commit', async () => {
  for (const failure of ['snapshot', 'cleanup']) {
    const data = storage(small);
    let armed = false;
    const e = environment(data, {
      beforeWrite(name) { if (armed && failure === 'snapshot' && name.endsWith('.json.pending') && name.includes('/scripts/')) throw new Error('snapshot-failed'); },
      beforeUnlink(name) { if (armed && failure === 'cleanup' && name.endsWith('.journal')) throw new Error('cleanup-interrupted'); }
    });
    await e.readiness.initializeExecutionState();
    for (let n = 0; n < 5; n++) await e.values.commitMutations('script-0', [
      { operation: 'set', key: 'cache', valueJson: JSON.stringify('x'.repeat(200 * 1024) + n) }
    ]);
    armed = true;
    const write = e.values.commitMutations('script-0', [
      { operation: 'set', key: 'cache', valueJson: JSON.stringify('x'.repeat(200 * 1024) + 'latest') }
    ]);
    if (failure === 'snapshot') await assert.rejects(write); else await write;
    const reopened = environment(data); await reopened.readiness.initializeExecutionState();
    assert.equal(reopened.values.readCommittedValueJson('script-0', 'cache'),
      JSON.stringify('x'.repeat(200 * 1024) + (failure === 'snapshot' ? 4 : 'latest')));
    assert.equal(reopened.metrics.logs.some(log => log.args.some(arg => String(arg).includes('ignored invalid records'))), false);
    await reopened.values.commitMutations('script-0', [{ operation: 'set', key: 'after', valueJson: 'true' }]);
    const again = environment(data); await again.readiness.initializeExecutionState();
    assert.equal(again.values.readCommittedValueJson('script-0', 'after'), 'true');
  }
});

test('legacy package migration keeps its original document when payload or index persistence fails', async () => {
  for (const failure of ['payload', 'index']) {
    const data = storage(small), legacy = data.preferences.get('aira_browser_userscripts').get('user_script_settings');
    const e = environment(data, {
      beforeWrite(name) { if (failure === 'payload' && name.includes('/userscript-packages/')) throw new Error('payload-failed'); },
      beforeFlush(name) { if (failure === 'index' && name === 'aira_browser_userscripts') throw new Error('index-failed'); }
    });
    await assert.rejects(e.repository.initialize());
    assert.equal(data.preferences.get('aira_browser_userscripts').get('user_script_settings'), legacy);
    const reopened = environment(data); await reopened.repository.initialize();
    assert.equal(reopened.repository.findScript('script-0').source, data.scripts[0].source);
    assert.equal(JSON.parse(data.preferences.get('aira_browser_userscripts').get('user_script_settings')).schemaVersion, 2);
  }
});

test('failed source replacement keeps old payload authoritative and restart reclaims only orphan files', async () => {
  const data = storage(small);
  let failIndex = false;
  const e = environment(data, { beforeFlush(name) {
    if (failIndex && name === 'aira_browser_userscripts') throw new Error('index-failed');
  } });
  await e.repository.initialize();
  const original = e.repository.findScript('script-0');
  const changed = { ...original, source: original.source + '\n// newer' };
  failIndex = true;
  await assert.rejects(e.repository.saveInstalledState(changed));
  assert.equal(e.repository.findScript('script-0').source, original.source);
  assert.equal(Array.from(data.files.keys()).filter(name => name.includes('/userscript-packages/')).length, 2);
  const reopened = environment(data); await reopened.repository.initialize(); await turns();
  assert.equal(reopened.repository.findScript('script-0').source, original.source);
  assert.equal(Array.from(data.files.keys()).filter(name => name.includes('/userscript-packages/')).length, 1);
  await reopened.repository.saveInstalledState(changed); await turns();
  const again = environment(data); await again.repository.initialize();
  assert.equal(again.repository.findScript('script-0').source, changed.source);
});

test('invalid split package payload fails closed without deleting files or falling back to stale packages', async () => {
  const data = storage(small), e = environment(data); await e.repository.initialize();
  const path = Array.from(data.files.keys()).find(name => name.includes('/userscript-packages/'));
  const broken = Buffer.from('{"schemaVersion":1,"source":false}'); data.files.set(path, broken);
  const reopened = environment(data); await assert.rejects(reopened.repository.initialize());
  assert.deepEqual(data.files.get(path), broken);
});

test('concurrent package updates preserve independent scripts and auto-update settings', async () => {
  const data = storage({ ...small, count: 2 }), e = environment(data); await e.repository.initialize();
  const first = e.repository.findScript('script-0'); first.enabled = false;
  const second = e.repository.findScript('script-1'); second.source += '\n// changed';
  await Promise.all([e.repository.saveInstalledState(first), e.repository.saveInstalledState(second), e.repository.setAutoUpdateEnabled(true)]);
  const reopened = environment(data); await reopened.repository.initialize();
  assert.equal(reopened.repository.findScript('script-0').enabled, false);
  assert.equal(reopened.repository.findScript('script-1').source, second.source);
  assert.equal(reopened.repository.getSettings().autoUpdateEnabled, true);
});

test('native bulk routes enforce token, grant and page checks and commit the entire batch once', async () => {
  const data = storage(small), e = environment(data); await e.readiness.initializeExecutionState();
  const script = e.repository.findScript('script-0'); script.grants = ['GM_getValues', 'GM_setValues'];
  await e.repository.saveInstalledState(script);
  const bridge = e.nativeBridge(), token = bridge.registerScriptToken('script-0');
  assert.ok(token);
  const payload = { id: 'batch', scriptId: 'script-0', token, kind: 'getValues', capability: 'GM_getValues', keys: ['fixture-value', 'missing'] };
  const read = (overrides = {}, url = 'https://example.com/') => JSON.parse(bridge.handleSynchronousValueRead(JSON.stringify({ ...payload, ...overrides }), url));
  assert.equal(read().success, true);
  assert.deepEqual(JSON.parse(read().valueJson), { 'fixture-value': '' });
  assert.equal(read({ token: 'invalid' }).success, false);
  assert.equal(read({}, 'https://unmatched.invalid/').success, false);
  assert.equal(read({ keys: 'invalid' }).success, false);
  assert.equal(read({ capability: 'GM_getValue' }).success, false, 'bulk route cannot borrow the single-read grant');
  const send = (overrides = {}) => new Promise(resolve => {
    const controller = { runJavaScript(source) {
      vm.runInNewContext(source, { window: { __airaUserScriptValueDispatch: resolve } });
      return Promise.resolve('');
    } };
    bridge.handleRequest(JSON.stringify({ ...payload, kind: 'setValues', capability: 'GM_setValues',
      mutations: [{ operation: 'set', key: 'one', valueJson: '1' }, { operation: 'set', key: 'two', valueJson: '2' }], ...overrides
    }), controller, 'tab', 'https://example.com/');
  });
  const before = e.values.readReadiness().revision;
  assert.equal((await send()).success, true);
  assert.equal(e.values.readReadiness().revision, before + 1);
  assert.equal(e.values.readCommittedValueJson('script-0', 'two'), '2');
  assert.equal((await send({ mutations: [{ operation: 'set', key: 'one', valueJson: '9' },
    { operation: 'set', key: 'two', valueJson: 'broken-json' }] })).success, false);
  assert.equal(e.values.readCommittedValueJson('script-0', 'one'), '1');
  assert.equal((await send({ mutations: [{ operation: 'delete', key: 'one' }] })).success, false);
  script.grants = ['GM_getValue']; await e.repository.saveInstalledState(script);
  assert.equal(read().success, false, 'revoked bulk grant is rejected');
  assert.equal((await send()).success, false);
});

test('repeated native URL matching reuses compiled rules including invalid regex rules', () => {
  const e = environment(storage(small)), matcher = e.matchService();
  const script = installed('script-0', true, 64, 1, 0);
  script.matches = [];
  script.includes = Array.from({ length: 200 }, (_, i) => 'https://example.com/miss-' + i + '/*');
  script.includes.push('/[/g', 'https://example.com/actual/*');
  for (let n = 0; n < 20; n++) assert.equal(matcher.matchesScript(script, 'https://example.com/actual/' + n), true);
  const compiles = e.metrics.regexCompiles.UserScriptMatchService;
  console.log(JSON.stringify({ scenario: 'repeat-native-url-match', compiles }));
  assert.equal(compiles, 202, 'each distinct rule is compiled once rather than on every check');
});

test('GM reads and key listing do not traverse unrelated committed records', async () => {
  const e = environment(storage(small));
  const values = Array.from({ length: 5000 }, (_, i) => ({ scriptId: 'unrelated', key: 'key-' + i, valueJson: '1', updatedAt: 1 }));
  values.push({ scriptId: 'target', key: 'wanted', valueJson: '42', updatedAt: 1 });
  const bytes = Buffer.from(JSON.stringify({ schemaVersion: 1, revision: 1, values, updatedAt: 1 }));
  const store = e.createValueStore({ readCommitted: async () => bytes, replaceCommitted: async () => {} });
  await store.initialize();
  let visited = 0;
  store.document.values = new Proxy(store.document.values, { get(target, key, receiver) {
    if (typeof key === 'string' && /^\d+$/.test(key)) visited++;
    return Reflect.get(target, key, receiver);
  } });
  for (let n = 0; n < 100; n++) assert.equal(store.readCommittedValueJson('target', 'wanted'), '42');
  assert.deepEqual(Array.from(store.readCommittedKeys('target')), ['wanted']);
  assert.equal(store.readCommittedRuntimeView('target').snapshotLiteral, '{"wanted":42}');
  console.log(JSON.stringify({ scenario: 'indexed-gm-reads', visited }));
  assert.equal(visited, 0, 'read indexes must avoid scans of the full committed document');
});

test('one script writing a value does not rebuild another script large prepared snapshot', async () => {
  const data = storage({ ...small, count: 2, valueBytes: 5 * MiB });
  const e = environment(data); await e.readiness.initializeExecutionState();
  const { coordinator } = e.runtime(); coordinator.buildDocumentStartScriptBundle(false);
  const reads = [];
  const original = e.values.readCommittedRuntimeView.bind(e.values);
  e.values.readCommittedRuntimeView = id => { reads.push(id); return original(id); };
  await e.values.commitMutations('script-0', [{ operation: 'set', key: 'small', valueJson: '1' }]);
  coordinator.buildDocumentStartScriptBundle(false);
  console.log(JSON.stringify({ scenario: 'per-script-prepared-invalidation', reads }));
  assert.deepEqual(reads, ['script-0']);
});

test('a small GM mutation computes transitions with linear work as saved key count grows', async () => {
  const e = environment(storage(small));
  const records = Array.from({ length: 1000 }, (_, i) => ({ scriptId: 'script', key: 'key-' + i, valueJson: String(i), updatedAt: 1 }));
  const store = e.createValueStore({
    readCommitted: async () => Buffer.from(JSON.stringify({ schemaVersion: 1, revision: 1, values: records, updatedAt: 1 })),
    replaceCommitted: async () => {}
  });
  await store.initialize();
  let identities = 0;
  const original = store.buildRecordIdentity.bind(store);
  store.buildRecordIdentity = (...args) => { identities++; return original(...args); };
  const result = await store.commitMutations('script', [
    { operation: 'set', key: 'key-10', valueJson: '42' }, { operation: 'delete', key: 'key-20', valueJson: '' },
    { operation: 'set', key: 'key-30', valueJson: '30' }
  ]);
  assert.deepEqual(Array.from(result.transitions, t => [t.key, t.hasNewValue, t.newValueJson]), [
    ['key-10', true, '42'], ['key-20', false, '']
  ]);
  console.log(JSON.stringify({ scenario: 'small-write-with-1000-keys', identities }));
  assert.ok(identities <= records.length * 20, 'transition calculation must not scan every key for every record: ' + identities);
});

test('cached native rules preserve exclusions, global/sticky flags, edits and bounded eviction', () => {
  const e = environment(storage(small)), matcher = e.matchService();
  const script = installed('script-0', true, 64, 1, 0);
  const window = {};
  vm.runInNewContext(e.runtime().coordinator.injectionService.buildUrlMatcherInstallScript(), { window, URL });
  const cases = [
    { matches: ['*://*.example.com/*'], url: 'https://child.example.com/a?b=1#c', expected: true },
    { matches: ['*://*.example.com/*'], excludeMatches: ['*://child.example.com/private/*'], url: 'https://child.example.com/private/a', expected: false },
    { includes: ['/https:\\/\\/example\\.com\\/a/g'], url: 'https://example.com/a', expected: true },
    { includes: ['/https:\\/\\/example\\.com\\/a/y'], url: 'https://example.com/a', expected: true },
    { includes: ['https://example.com/*'], excludes: ['/private/g'], url: 'https://example.com/private', expected: false },
    { includes: ['/[/g'], url: 'https://example.com/a', expected: false },
    { matches: ['<all_urls>'], url: 'file://example.com/a', expected: false },
    { matches: ['*://wk.baidu.com/view/*'], url: 'https://wk.baidu.com/tfview/a', expected: true },
    { matches: ['*://example.com/new/*'], url: 'https://example.com/old/a', expected: false },
    { matches: ['*://example.com/old/*'], url: 'https://example.com/old/a', expected: true }
  ];
  for (const sample of cases) {
    Object.assign(script, { matches: [], includes: [], excludeMatches: [], excludes: [] }, sample);
    for (let n = 0; n < 3; n++) {
      assert.equal(matcher.matchesScript(script, sample.url), sample.expected);
      const web = !window.__airaUserScriptIsExcludedV1(sample.url, script.excludeMatches, script.excludes) &&
        window.__airaUserScriptMatchesV1(sample.url, script.matches, script.includes);
      assert.equal(web, sample.expected);
    }
  }
  for (let n = 0; n < 700; n++) {
    script.matches = []; script.includes = ['https://example.com/path-' + n];
    assert.equal(matcher.matchesScript(script, script.includes[0]), true);
  }
  assert.ok(matcher.regexCache.size <= 512);
  script.includes = ['https://example.com/path-0'];
  assert.equal(matcher.matchesScript(script, script.includes[0]), true, 'evicted rule can compile again');
  let parsed = 0;
  const parse = matcher.parseUrl.bind(matcher);
  matcher.parseUrl = url => { parsed++; return parse(url); };
  assert.equal(matcher.resolveMatchingScripts([script, { ...script, enabled: false }, { ...script, id: 'second' }], script.includes[0]).length, 2);
  assert.equal(parsed, 1, 'one URL parse per matching batch');
});

test('GM read indexes and per-script versions publish only after durable ACK, including deletion and recreation', async () => {
  const e = environment(storage(small));
  let release, rejectWrite, persist;
  const ready = Buffer.from(JSON.stringify({ schemaVersion: 1, revision: 5, updatedAt: 1, values: [
    { scriptId: 'target', key: 'key', valueJson: '1', updatedAt: 1 },
    { scriptId: 'other', key: 'same', valueJson: '2', updatedAt: 1 }
  ] }));
  const store = e.createValueStore({ readCommitted: async () => ready, replaceCommitted: bytes => persist(bytes) });
  await store.initialize();
  const oldVersion = store.readCommittedScriptRevision('target');
  let entered;
  const enteredWrite = new Promise(resolve => { entered = resolve; });
  persist = () => { entered(); return new Promise((yes, no) => { release = yes; rejectWrite = no; }); };
  const pending = store.commitMutations('target', [{ operation: 'set', key: 'key', valueJson: '3' }]);
  await enteredWrite;
  assert.equal(store.readCommittedValueJson('target', 'key'), '1');
  assert.equal(store.readCommittedScriptRevision('target'), oldVersion);
  rejectWrite(new Error('not durable')); await assert.rejects(pending);
  assert.equal(store.readCommittedValueJson('target', 'key'), '1');
  assert.equal(store.readCommittedScriptRevision('target'), oldVersion);
  persist = async () => {};
  await store.commitMutations('target', [{ operation: 'set', key: 'key', valueJson: '3' }]);
  assert.equal(store.readCommittedValueJson('target', 'key'), '3');
  assert.equal(store.readCommittedScriptRevision('target'), 6);
  assert.equal(store.readCommittedScriptRevision('other'), 5);
  await store.deletePackageValues('target');
  assert.equal(store.readCommittedRuntimeView('target').snapshotLiteral, '{}');
  assert.equal(store.readCommittedKeys('target').length, 0);
  await store.commitMutations('target', [{ operation: 'set', key: '__proto__', valueJson: '4' }]);
  assert.equal(store.readCommittedValueJson('target', '__proto__'), '4');
  assert.equal(store.readCommittedValueJson('target', 'key'), undefined);
  assert.equal(store.readCommittedScriptRevision('other'), 5);
  const projection = store.readScriptManagementProjection('other'); projection.records[0].valueJson = '999';
  assert.equal(store.readCommittedValueJson('other', 'same'), '2', 'management must receive detached records');
});

test('synchronous GM commits update the same indexed read projections and preserve them on failure', async () => {
  const e = environment(storage(small));
  let fail = false;
  const store = e.createValueStore({
    readCommitted: async () => Buffer.from('{"schemaVersion":1,"revision":0,"updatedAt":0,"values":[]}'),
    replaceCommitted: async () => {}, replaceCommittedSync: () => { if (fail) throw new Error('failed'); }
  });
  await store.initialize();
  await store.commitMutations('script', [{ operation: 'set', key: 'one', valueJson: '1' }]);
  assert.equal(store.readCommittedValueJson('script', 'one'), '1');
  fail = true;
  await assert.rejects(store.commitMutations('script', [{ operation: 'set', key: 'one', valueJson: '2' }]));
  assert.equal(store.readCommittedScriptRevision('script'), 1);
  assert.equal(store.readCommittedValueJson('script', 'one'), '1');
  fail = false;
  await store.deletePackageValues('script');
  assert.equal(store.readCommittedRuntimeView('script').snapshotLiteral, '{}');
});

test('clearing imported revision-zero values invalidates their snapshot token', async () => {
  const e = environment(storage(small));
  const store = e.createValueStore({
    readCommitted: async () => Buffer.from(JSON.stringify({ schemaVersion: 1, revision: 0, updatedAt: 0,
      values: [{ scriptId: 'script', key: 'saved', valueJson: '1', updatedAt: 0 }] })),
    replaceCommitted: async () => {}
  });
  await store.initialize();
  const token = store.readCommittedScriptRevision('script');
  const unchanged = await store.commitMutations('script', [{ operation: 'set', key: 'saved', valueJson: '1' }]);
  assert.equal(unchanged.changed, false);
  assert.equal(store.readCommittedScriptRevision('script'), token);
  await store.deletePackageValues('script');
  assert.notEqual(store.readCommittedScriptRevision('script'), token);
  assert.equal(store.readCommittedRuntimeView('script').snapshotLiteral, '{}');
});

test('global GM_fetch polyfills keep the installing script and grant across later injections', async () => {
  const injection = environment(storage(small)).runtime().coordinator.injectionService;
  const requests = [];
  const page = vm.createContext({
    URL, console, location: new URL('https://example.com/'),
    __airaUserScriptNativeBridge: {
      request(json) {
        const payload = JSON.parse(json);
        requests.push([payload.scriptId, payload.token, payload.capability]);
        page.__airaUserScriptNativeRequestDispatch({
          id: payload.id, type: 'load', status: 200, statusText: 'OK', finalUrl: payload.url,
          responseHeaders: 'Content-Type: text/plain', responseText: 'translated', readyState: 4
        });
      }
    }
  });
  vm.runInContext(`
    var window = globalThis, self = window, top = window;
    window.requireWindow = { method() { if (this !== window) throw Error('wrong receiver'); } }.method;
  `, page);
  function inject(id, grant, source, requireSources = []) {
    const script = { ...installed(id, true, 0, 0, 0), grants: [grant], source, requireSources };
    const reports = JSON.parse(vm.runInContext(injection.buildDocumentEndScript([{
      script, valueSnapshotLiteral: '{}', valueRevision: 0, bridgeToken: 'token-' + id
    }]), page));
    assert.equal(reports.at(-1).success, true, reports.at(-1).errorMessage);
  }
  // The translation script saves the previous fetch in a polyfill, then looks it up
  // via globalThis only when the user later tests the configured service.
  inject('translator', 'GM_xmlhttpRequest', `
    self.GM_fetch = url => originalFetch(url);
    window.translate = () => globalThis.GM_fetch('https://example.com/test');
    window.checkReceiver = () => globalThis.requireWindow();
    window.isTopFrame = window === window.top && globalThis.self === globalThis.top;
    window.matchesSource = event => event.source === window;
    const hook = () => {};
    globalThis.fetch = hook;
    window.canRestoreFetch = globalThis.fetch === hook;
  `, ['const originalFetch = self.GM_fetch;']);
  inject('unrelated', 'none', 'window.denied = () => window.GM_fetch("https://example.com/");');
  assert.equal(await (await page.translate()).text(), 'translated');
  assert.throws(() => page.denied(), /Missing userscript grant: GM_fetch/);
  inject('second', 'GM_fetch', 'window.second = () => self.GM_fetch("https://example.com/");');
  await page.translate();
  await page.second();
  assert.throws(() => page.denied(), /Missing userscript grant: GM_fetch/);
  assert.deepEqual(requests, [
    ['translator', 'token-translator', 'GM_fetch'], ['translator', 'token-translator', 'GM_fetch'],
    ['second', 'token-second', 'GM_fetch']
  ]);
  page.checkReceiver();
  assert.equal(page.isTopFrame, true);
  assert.equal(page.matchesSource(vm.runInContext('({source:window})', page)), true);
  assert.equal(page.canRestoreFetch, true);
});
