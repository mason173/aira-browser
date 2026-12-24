// Exercise the real parser, update flow, dependency collector and package store with
// a deterministic source transport. No device, external scripts or network involved.
const assert = require('node:assert/strict');
const { test } = require('node:test');
const { boot, environment } = require('./lib/aira-userscript-fixture.cjs');

const remote = 'https://fixture.invalid/script.user.js';
const oldLibrary = 'https://fixture.invalid/old.js';
const nextLibraries = ['https://fixture.invalid/a.js', 'https://fixture.invalid/b.js'];
const resourceUrl = 'https://fixture.invalid/theme.css';
const source = (version = '2', libraries = nextLibraries, resources = []) => [
  '// ==UserScript==', '// @name script-0', '// @namespace fixture', '// @match https://example.com/*',
  '// @version ' + version, '// @downloadURL ' + remote,
  ...libraries.map(url => '// @require ' + url),
  ...resources.map(url => '// @resource theme ' + url),
  '// ==/UserScript==', 'void 0;'
].join('\n');

async function fixture() {
  const e = await boot({ count: 1, sourceBytes: 64, dependencyBytes: 8, resourceBytes: 0, valueBytes: 8 });
  const current = e.repository.findScript('script-0');
  Object.assign(current, { source: source('1', [oldLibrary]), downloadUrl: remote, resources: [],
    requireUrls: [oldLibrary], requireSources: ['// original'] });
  await e.repository.saveInstalledState(current);
  const { UserScriptDependencyFetchService } = e.load('services/userscripts/UserScriptDependencyFetchService');
  const packages = e.lifecycle();
  const f = { e, packages, current, next: source(), offline: '', downloads: [], resets: [], usage: 0 };
  packages.runtimeStateRepository = { deleteScriptState: async id => f.resets.push(id) };
  packages.membershipFeature.recordUsage = async () => { f.usage++; };
  packages.sourceFetchService.fetchSource = async () => ({ ok: true, source: f.next, sourceUrl: remote });
  packages.sourceFetchService.fetchDependencySource = async url => {
    f.downloads.push(url);
    return { ok: url !== f.offline, source: '// ' + url, sourceUrl: url };
  };
  packages.dependencyFetchService = new UserScriptDependencyFetchService(packages.sourceFetchService);
  packages.dependencyFetchService.fetchResource = async url => ({
    ok: url !== f.offline, text: 'a{}', mimeType: 'text/css', contentBase64: 'YXt9'
  });
  return f;
}

async function restart(f) {
  const reopened = environment(f.e.data);
  await reopened.readiness.initializeExecutionState();
  assert.equal(reopened.values.readCommittedValueJson(f.current.id, 'fixture-value'), '"vvvvvvvv"');
  assert.equal(reopened.repository.listScripts().length, 1);
  return reopened.repository.findScript(f.current.id);
}

for (const entry of ['update', 'url', 'overwrite', 'edit']) {
  test(entry + ' keeps the old package when the second @require fails, then commits dependencies in order', async () => {
    const f = await fixture();
    const save = () => {
      if (entry === 'update') return f.packages.updateScript(f.current.id, 123);
      if (entry === 'url') return f.packages.installFromUrl(remote);
      return f.packages.saveInteractiveSource({
        source: f.next, sourceUrl: '', installSource: 'paste',
        existingScriptId: entry === 'edit' ? f.current.id : '',
        originalSource: entry === 'edit' ? f.current.source : undefined
      });
    };
    f.offline = nextLibraries[1];
    const failed = await save();
    assert.equal(failed.status, 'failed');
    assert.equal(failed.message ?? failed.errorMessage, 'app.string.user_script_dep_require_failed');
    assert.equal(f.e.repository.findScript(f.current.id).source, f.current.source);
    const before = await restart(f);
    assert.equal(before.version, '1');
    assert.equal(before.source, f.current.source);
    assert.deepEqual([...before.requireSources], ['// original']);
    assert.deepEqual(f.resets, []);

    f.offline = '';
    const retried = await save();
    assert.equal(retried.status, 'updated');
    assert.deepEqual(f.resets, [f.current.id]);
    const after = await restart(f);
    assert.equal(after.version, '2');
    assert.equal(after.downloadUrl, remote);
    assert.equal(after.lastCheckedAt, entry === 'update' ? 123 : 0);
    assert.deepEqual([...after.requireUrls], nextLibraries);
    assert.deepEqual([...after.requireSources], nextLibraries.map(url => '// ' + url));
  });
}

test('invalid or incomplete libraries prevent a first install without consuming a slot', async () => {
  const f = await fixture();
  const install = libraries => f.packages.saveInteractiveSource({
    source: source('1', libraries).replace('script-0', 'Brand new').replace(remote, remote + '?new'),
    installSource: 'paste', sourceUrl: '', existingScriptId: ''
  });
  const overLimit = Array.from({ length: 25 }, (_, i) => 'https://fixture.invalid/' + i + '.js');
  assert.equal((await install(overLimit)).errorMessage, 'app.string.user_script_dep_require_limit');
  assert.equal((await install(['file:///bad.js'])).errorMessage, 'app.string.user_script_dep_require_unsupported');
  assert.deepEqual(f.downloads, []);
  f.offline = nextLibraries[0];
  assert.equal((await install(nextLibraries)).status, 'failed');
  for (const requireSources of [[], ['// a'], ['// a', '  ']]) {
    f.packages.dependencyFetchService.materialize = async () => ({
      dependencies: { requireSources, resources: [] }, warnings: []
    });
    assert.equal((await install(nextLibraries)).status, 'failed');
  }
  assert.equal(f.e.repository.listScripts().length, 1);
  assert.equal(f.usage, 0);
});

test('updates only report success after the package index commits', async () => {
  const f = await fixture();
  const available = await f.packages.updateService.prepareUpdate(f.current, 123);
  assert.equal(available.status, 'available');
  assert.equal(available.candidate.version, '2');
  assert.deepEqual(f.downloads, []);
  f.e.repository.saveInstalledState = async () => { throw new Error('index failed'); };
  await assert.rejects(f.packages.updateScript(f.current.id, 123), /index failed/);
  assert.equal((await restart(f)).version, '1');
  assert.deepEqual(f.resets, []);
});

test('a diagnostics cleanup failure cannot turn a durable update into a reported failure', async () => {
  const f = await fixture();
  f.packages.runtimeStateRepository.deleteScriptState = async () => { throw Error('diagnostics unavailable'); };
  const result = await f.packages.updateScript(f.current.id, 123);
  assert.equal(result.status, 'updated');
  assert.equal((await restart(f)).version, '2');
});

test('an unavailable resource blocks replacement, while an unsupported resource only warns', async () => {
  const f = await fixture();
  f.next = source('2', [], [resourceUrl]);
  f.offline = resourceUrl;
  const failed = await f.packages.updateScript(f.current.id);
  assert.equal(failed.status, 'failed');
  assert.equal(failed.message, 'app.string.user_script_dep_resource_failed');
  assert.equal((await restart(f)).version, '1');
  f.offline = '';
  f.next = source('2', [], ['data:text/plain,unsupported', resourceUrl]);
  const result = await f.packages.updateScript(f.current.id);
  assert.equal(result.status, 'updated');
  assert.ok(result.warnings.includes('app.string.user_script_dep_resource_unsupported'));
  const after = await restart(f);
  assert.equal(after.resources.length, 1);
  assert.equal(after.resources[0].url, resourceUrl);
});

test('backup restore still validates the stored dependency subset offline', async () => {
  const f = await fixture();
  const backup = { source: source('2', [oldLibrary], ['file:///unsupported.css', resourceUrl]),
    sourceUrl: remote, enabled: true, installSource: 'url',
    dependencies: { requireSources: ['// backed up'], resources: [] } };
  assert.equal((await f.packages.restoreBackupState(backup)).status, 'failed');
  assert.equal((await restart(f)).version, '1');
  backup.dependencies.resources.push({ name: 'theme', url: resourceUrl, mimeType: 'text/css', text: 'a{}' });
  assert.equal((await f.packages.restoreBackupState(backup)).status, 'updated');
  assert.deepEqual(f.downloads, []);
  const restored = await restart(f);
  assert.deepEqual([...restored.requireSources], ['// backed up']);
  assert.equal(restored.resources[0].text, 'a{}');
});

test('same-version compatibility refresh reports success only after the resource is downloaded', async () => {
  const f = await fixture();
  f.next = source('1', [oldLibrary], [resourceUrl]);
  f.current.source = f.next;
  f.current.resources = [{ name: 'theme', url: resourceUrl, mimeType: 'text/css', text: 'a{}' }];
  await f.e.repository.saveInstalledState(f.current);
  f.offline = resourceUrl;
  assert.equal((await f.packages.updateScript(f.current.id)).status, 'failed');
  assert.equal((await restart(f)).resources[0].contentBase64, undefined);
  f.offline = '';
  const result = await f.packages.updateScript(f.current.id);
  assert.equal(result.status, 'updated');
  assert.equal(result.message, 'app.string.user_script_update_resources_refreshed');
  assert.equal((await restart(f)).resources[0].contentBase64, 'YXt9');
});
