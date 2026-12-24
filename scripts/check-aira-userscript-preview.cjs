// Count parsing and identity checks through the production install session. Exercise
// asynchronous metadata loading and revalidation without a device or live transport.
const assert = require('node:assert/strict');
const { test } = require('node:test');
const { environment, storage, MiB } = require('./lib/aira-userscript-fixture.cjs');

const source = (name, extra = '') => [
  '// ==UserScript==', '// @name ' + name, '// @namespace fixture', '// @match https://example.com/*',
  '// @grant GM_getValue', '// @icon ./icon.png', extra, '// ==/UserScript==', 'void 0;'
].join('\n');
const settle = () => new Promise(resolve => setImmediate(resolve));
async function fixture(count = 1, lazy = false) {
  const e = environment(storage({ count, sourceBytes: 64, dependencyBytes: 2, resourceBytes: 0, valueBytes: 0 }));
  const packages = e.lifecycle(), session = e.installSession(packages, { bump() {} });
  if (!lazy) await packages.initializeMetadata();
  const calls = { parse: 0, match: 0 };
  for (const [object, method, key] of [[packages.parser, 'parse', 'parse'],
    [packages.identityService, 'findDuplicateScript', 'match']]) {
    const original = object[method].bind(object);
    object[method] = (...args) => { calls[key]++; return original(...args); };
  }
  const owner = { windowId: 'w', surface: 'page', dataScope: 'profile_persistent', privacyMode: 'regular',
    boundarySource: 'tests', hostSessionId: '' };
  owner.hostSessionId = session.registerManualSourceInstallHost(owner);
  return { ...e, session, packages, calls, owner };
}

test('a 6 MiB edit parses and matches once across preparation, observation and metadata readiness', async () => {
  const { session, repository, owner, calls, metrics } = await fixture(50);
  const existing = repository.findScript('script-0');
  existing.sourceUrl = 'https://fixture.invalid/one.user.js';
  await repository.saveInstalledState(existing);
  const text = '   ' + source('New title') + '\n//' + 'x'.repeat(6 * MiB) + '\r\n';
  const token = session.beginManualSourceEdit(owner, existing.id);
  const before = metrics.metadataClones;
  assert.equal(session.prepareInstalledSourceEditPreview(owner, token, text), '');
  assert.equal(session.getStateForInstallSurface(owner, token).preview.candidate.source, text);
  const observer = session.observeInstallSurface(() => {}, owner, token);
  await settle();
  const first = { ...calls, clones: metrics.metadataClones - before };
  for (let i = 0; i < 20; ++i) assert.equal(session.getStateForInstallSurface(owner, token).preview.status, 'ready');
  console.log({ first, after20: { ...calls, clones: metrics.metadataClones - before } });
  assert.deepEqual(calls, { parse: 1, match: 1 });
  assert.equal(first.clones, metrics.metadataClones - before);
  session.clearInstallSurfaceObserver(observer);
  session.releaseManualSourceInstall(owner, token);
});

test('metadata becoming available refreshes duplicate status, including a same-timestamp change', async t => {
  t.mock.method(Date, 'now', () => 100);
  const { session, repository, calls } = await fixture(1, true);
  const input = source('script-0');
  assert.equal(session.begin({ source: input }).state.preview.status, 'ready');
  await repository.initialize();
  assert.equal(session.getState().preview.status, 'duplicate');
  const other = repository.findScript('script-0');
  await repository.saveInstalledState({ ...other, name: 'elsewhere' });
  assert.equal(session.getState().preview.status, 'ready');
  await repository.saveInstalledState(other);
  assert.equal(session.getState().preview.status, 'duplicate');
  assert.equal(calls.parse, 1);
  assert.equal(calls.match, 4);
});

test('changes to source or origin invalidate preview, including invalid drafts and a reset', async () => {
  const { session, calls } = await fixture();
  const text = '  ' + source('Local') + '  ';
  const a = session.begin({ source: text, sourceUrl: 'https://a.invalid/a.js' }).state;
  assert.equal(a.preview.candidate.source, text.trim());
  assert.equal(a.preview.candidate.iconUrl, 'https://a.invalid/icon.png');
  const b = session.begin({ source: text, sourceUrl: 'https://b.invalid/b.js' }).state;
  assert.equal(b.preview.candidate.iconUrl, 'https://b.invalid/icon.png');
  session.editSource(text);
  assert.equal(session.getState().preview.candidate.installSource, 'paste');
  assert.equal(session.getState().preview.candidate.sourceUrl, '');
  session.editSource('invalid');
  assert.equal(session.getState().preview.status, 'failed');
  assert.equal(session.getState().preview.status, 'failed');
  assert.equal(calls.parse, 4);
  session.reset();
  session.editSource('invalid');
  assert.equal(session.getState().preview.status, 'failed');
  assert.equal(calls.parse, 5);
});

test('a URL replacement checks the new target without parsing the same source twice', async () => {
  const { session, calls } = await fixture();
  session.sourceFetchService.fetchSource = async url => ({ ok: true, source: source('script-0'), sourceUrl: url });
  const result = await session.loadSource({ type: 'url', url: 'https://fixture.invalid/script.user.js' });
  assert.equal(result.state.existingTarget.scriptId, 'script-0');
  assert.equal(result.state.preview.status, 'ready');
  assert.equal(session.getState().preview.status, 'ready');
  assert.deepEqual(calls, { parse: 1, match: 2 });
});

test('mutating a delivered preview never changes cached metadata, warnings or the package saved', async () => {
  const { session, repository, calls } = await fixture();
  const draft = source('script-0', '// @grant unsupported');
  const a = session.begin({ source: draft }).state.preview;
  assert.equal(a.status, 'duplicate');
  a.duplicate.scriptId = 'other';
  a.candidate.name = 'tampered';
  a.candidate.grants.length = 0;
  a.warnings.length = 0;
  const b = session.getState().preview;
  assert.equal(b.candidate.name, 'script-0');
  assert.deepEqual([...b.candidate.grants], ['GM_getValue']);
  assert.ok(b.warnings.length);
  assert.equal(b.duplicate.scriptId, 'script-0');
  assert.equal(calls.match, 1);
  assert.equal((await session.commit()).status, 'updated');
  assert.equal(repository.findScript('script-0').name, 'script-0');
  assert.ok(calls.match >= 2);
});

test('editor refresh retains raw metadata and refuses a stale save after another window changes the script', async () => {
  const { session, repository, owner, calls } = await fixture();
  const original = repository.findScript('script-0');
  original.source = source('script-0');
  original.updateUrl = 'https://a.invalid/check';
  await repository.saveInstalledState(original);
  const token = session.beginManualSourceEdit(owner, original.id);
  assert.equal(session.prepareInstalledSourceEditPreview(owner, token, original.source + '\n// edit'), '');
  const preview = () => session.getStateForInstallSurface(owner, token).preview;
  assert.equal(preview().candidate.updateUrl, original.updateUrl);
  assert.equal(preview().candidate.updateUrl, original.updateUrl);
  assert.equal(calls.parse, 2);
  await repository.saveInstalledState({ ...original, updateUrl: 'https://b.invalid/check' });
  assert.equal(preview().candidate.updateUrl, 'https://b.invalid/check');
  const current = { ...original, source: original.source + '\n// another editor' };
  await repository.saveInstalledState(current);
  assert.equal(preview().errorMessage, 'app.string.user_script_edit_stale');
  assert.equal((await session.commit(undefined, owner, token)).status, 'failed');
  assert.equal(repository.findScript(original.id).source, current.source);
});
