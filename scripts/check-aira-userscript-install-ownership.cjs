// Interleave real install-session calls from multiple surfaces, with in-memory
// package storage, deterministic file pickers and no network or device access.
const assert = require('node:assert/strict');
const { test } = require('node:test');
const { boot } = require('./lib/aira-userscript-fixture.cjs');

const turn = () => new Promise(resolve => setImmediate(resolve));
const url = name => 'https://fixture.invalid/' + name + '.user.js';
const source = name => '// ==UserScript==\n// @name ' + name +
  '\n// @namespace fixture\n// @match https://example.com/*\n// ==/UserScript==\nvoid 0;';
const request = name => ({ type: 'url', url: url(name) });
const fetched = name => ({ ok: true, source: source(name), sourceUrl: url(name) });

function deferred() {
  let resolve;
  const promise = new Promise(done => { resolve = done; });
  return { promise, resolve };
}
async function fixture() {
  const e = await boot({ count: 0 });
  const packages = e.lifecycle();
  const session = e.installSession(packages, { bump() {} });
  session.sourceFetchService.fetchSource = async target => fetched(target.split('/').pop().split('.')[0]);
  session.localFileService.readScriptFile = async uri => source(uri.split('/').pop().split('.')[0]);
  function host(windowId, surface = 'page') {
    const owner = { windowId, surface, dataScope: 'profile_persistent', privacyMode: 'regular',
      boundarySource: 'management', hostSessionId: '' };
    owner.hostSessionId = session.registerManualSourceInstallHost(owner);
    return owner;
  }
  return { ...e, session, packages, host };
}

test('an obsolete web sheet cannot detach, cancel, observe, replace or save the new URL', async () => {
  const { session, repository } = await fixture();
  const first = session.beginSourceImport();
  const oldEvents = [], currentEvents = [];
  const oldObserver = session.observeInstallSurface(s => oldEvents.push(s), undefined, first);
  const second = session.beginSourceImport();
  assert.ok(first && second && first !== second);
  const currentObserver = session.observeInstallSurface(s => currentEvents.push(s), undefined, second);
  const pending = session.loadSource(request('Second'), undefined, second);
  assert.equal(session.clearInstallSurfaceObserver(oldObserver), false);
  assert.equal(session.releaseSourceImport(first), false);
  session.cancelImport(undefined, first);
  session.cancelImport();
  session.reset();
  session.editSource(source('Stale'));
  assert.equal(session.observeInstallSurface(() => assert.fail('obsolete observer'), undefined, first), '');
  assert.equal((await session.loadSource(request('Stale'), undefined, first)).status, 'cancelled');
  const result = await pending;
  assert.equal(result.status, 'loaded');
  assert.equal(result.state.source, source('Second'));
  assert.equal(session.getStateForInstallSurface(undefined, first), undefined);
  assert.equal(session.getStateForInstallSurface(), undefined);
  assert.equal((await session.commit(undefined, undefined, first)).status, 'failed');
  assert.equal((await session.commit()).status, 'failed');
  assert.equal(repository.listScripts().length, 0);
  assert.equal((await session.commit(undefined, undefined, second)).status, 'installed');
  assert.equal(repository.listScripts()[0].name, 'Second');
  assert.equal(oldEvents.length, 1);
  assert.equal(currentEvents.at(-1).source, source('Second'));
  assert.equal(session.clearInstallSurfaceObserver(currentObserver), true);
  assert.equal(session.releaseSourceImport(second), true);
  assert.equal(session.getState().source, '');
});

test('hiding and showing renews observation without cancelling the active import or granting access after release', async () => {
  const { session } = await fixture();
  const importToken = session.beginSourceImport();
  const before = session.observeInstallSurface(() => {}, undefined, importToken);
  const gate = deferred();
  session.sourceFetchService.fetchSource = async () => gate.promise;
  const pending = session.loadSource(request('Visible'), undefined, importToken);
  await turn();
  assert.equal(session.clearInstallSurfaceObserver(before), true);
  const resumed = [];
  const after = session.observeInstallSurface(s => resumed.push(s), undefined, importToken);
  assert.ok(after && before !== after);
  assert.equal(session.clearInstallSurfaceObserver(before), false);
  assert.equal(resumed.at(-1).importBusy, true);
  gate.resolve(fetched('Visible'));
  assert.equal((await pending).status, 'loaded');
  assert.equal(resumed.at(-1).source, source('Visible'));
  assert.equal(session.clearInstallSurfaceObserver(after), true);
  assert.equal(session.releaseSourceImport(importToken), true);
  assert.equal(session.observeInstallSurface(() => {}, undefined, importToken), '');
});

for (const type of ['url', 'file', 'file_uri']) {
  test('late ' + type + ' completion and host teardown cannot overwrite another window', async () => {
    const { session, host } = await fixture();
    const firstHost = host('A'), secondHost = host('B', 'native_tab');
    const first = session.beginSourceImport(firstHost);
    const gate = deferred();
    let reads = 0;
    session.localFileService.pickScriptFileUri = async () => gate.promise;
    session.localFileService.readScriptFile = async () => { reads++; return gate.promise; };
    session.sourceFetchService.fetchSource = async target => target === url('Old') ? gate.promise : fetched('New');
    const old = session.loadSource({ type, url: url('Old'), uri: 'file://fixture/old.user.js', context: {} }, firstHost, first);
    await turn();
    const second = session.beginSourceImport(secondHost);
    const next = session.loadSource(request('New'), secondHost, second);
    assert.equal(session.getStateForInstallSurface(firstHost, second), undefined);
    assert.equal(session.getStateForInstallSurface({ ...secondHost, privacyMode: 'private' }, second), undefined);
    assert.equal(session.unregisterManualSourceInstallHost(firstHost), true);
    assert.equal(session.releaseSourceImport(first), false);
    assert.equal((await next).status, 'loaded');
    gate.resolve(type === 'url' ? fetched('Old') : type === 'file' ? 'file://fixture/old.user.js' : source('Old'));
    assert.equal((await old).status, 'cancelled');
    assert.equal(reads, type === 'file_uri' ? 1 : 0);
    assert.equal((await session.commit(undefined, firstHost, second)).status, 'failed');
    assert.equal(session.getStateForInstallSurface(secondHost, second).source, source('New'));
    assert.equal(session.unregisterManualSourceInstallHost(secondHost), true);
    assert.equal(session.getState().source, '');
  });
}

test('dismissing an active picker invalidates its late result and permits a new manual edit', async () => {
  const { session, host } = await fixture();
  const owner = host('A');
  const gate = deferred();
  const token = session.beginSourceImport(owner);
  session.localFileService.pickScriptFileUri = async () => gate.promise;
  session.localFileService.readScriptFile = () => assert.fail('released picker must not read a file');
  const request = session.loadSource({ type: 'file', context: {} }, owner, token);
  await turn();
  assert.equal(session.releaseSourceImport(token), true);
  const edit = session.beginManualSourceEdit(owner);
  assert.ok(edit);
  assert.equal(session.beginSourceImport(), '');
  assert.equal(session.completeManualSourceEdit(edit, source('Manual')), true);
  assert.equal(session.consumeManualSourceEditCompletion(owner), edit);
  assert.equal(session.beginSourceImport(), '');
  assert.equal(session.releaseSourceImport(token), false);
  gate.resolve('file://fixture/stale.user.js');
  assert.equal((await request).status, 'cancelled');
  assert.equal(session.getStateForInstallSurface(owner, edit).source, source('Manual'));
  assert.equal((await session.commit(undefined, owner, edit)).status, 'installed');
  assert.equal(session.releaseManualSourceInstall(owner, edit), true);
});

test('a detached sheet keeps one commit in flight, rejects competing starts and clears after settlement', async () => {
  const { session, packages, host } = await fixture();
  const owner = host('A');
  const token = session.beginSourceImport(owner);
  assert.equal((await session.loadSource(request('Confirmed'), owner, token)).status, 'loaded');
  const gate = deferred();
  let commits = 0;
  packages.saveInteractiveSource = async input => {
    commits++;
    assert.equal(input.source, source('Confirmed'));
    return gate.promise;
  };
  const saving = session.commit(undefined, owner, token);
  const duplicate = session.commit(undefined, owner, token);
  assert.equal(session.isInstallCommitBusy(owner, token), true);
  assert.equal(session.isInstallCommitBusy(undefined, token), false);
  assert.equal(session.unregisterManualSourceInstallHost(owner), true);
  assert.equal(session.beginSourceImport(), '');
  assert.equal((await session.commit(undefined, owner, token)).status, 'failed');
  gate.resolve({ status: 'installed', scriptId: 'confirmed' });
  assert.equal((await saving).status, 'installed');
  assert.equal((await duplicate).status, 'installed');
  assert.equal(commits, 1);
  assert.equal(session.getState().source, '');
  assert.ok(session.beginSourceImport());
});

test('external file handoff transfers ownership once and revokes the old ingress token', async () => {
  const { session, host, load } = await fixture();
  const { UserScriptExternalImportCoordinator } = load('core/userscripts/UserScriptExternalImportCoordinator');
  const { UserScriptExternalImportRuntime } = load('core/userscripts/UserScriptExternalImportRuntime');
  const ingress = new UserScriptExternalImportCoordinator(session);
  const owner = host('A', 'native_tab');
  assert.equal(ingress.handleExternalImportWant({ uri: 'file://fixture/external.user.js' }, 'launch', {
    waitForContentReady: async () => {}, openUserScripts: async () => true
  }), true);
  await turn();
  const envelope = UserScriptExternalImportRuntime.consume();
  assert.equal(envelope.status, 'prepared');
  const active = session.adoptSourceImport(owner, envelope.importToken);
  assert.ok(active && active !== envelope.importToken);
  assert.equal(session.adoptSourceImport(host('B'), envelope.importToken), '');
  ingress.destroyExternalImportIngress();
  assert.equal(session.getStateForInstallSurface(owner, active).source, source('external'));
  assert.equal((await session.commit(undefined, owner, active)).status, 'installed');
  assert.equal(session.releaseSourceImport(active), true);
});

test('destroying an older external ingress cannot clear a newer file or a web preview', async () => {
  const { session, load } = await fixture();
  const { UserScriptExternalImportCoordinator } = load('core/userscripts/UserScriptExternalImportCoordinator');
  const { UserScriptExternalImportRuntime } = load('core/userscripts/UserScriptExternalImportRuntime');
  const launch = { waitForContentReady: async () => {}, openUserScripts: async () => true };
  const first = new UserScriptExternalImportCoordinator(session), second = new UserScriptExternalImportCoordinator(session);
  first.handleExternalImportWant({ uri: 'file://fixture/old.user.js' }, 'launch', launch);
  await turn();
  second.handleExternalImportWant({ uri: 'file://fixture/new.user.js' }, 'launch', launch);
  await turn();
  first.destroyExternalImportIngress();
  const pending = UserScriptExternalImportRuntime.consume();
  assert.equal(session.getStateForInstallSurface(undefined, pending.importToken).source, source('new'));
  const browser = session.beginSourceImport();
  const loading = session.loadSource(request('Browser'), undefined, browser);
  second.destroyExternalImportIngress();
  assert.equal((await loading).status, 'loaded');
  assert.equal(session.getStateForInstallSurface(undefined, browser).source, source('Browser'));
});

test('a superseded external file waiting for content never routes over the replacement preview', async () => {
  const { session, load } = await fixture();
  const { UserScriptExternalImportCoordinator } = load('core/userscripts/UserScriptExternalImportCoordinator');
  const { UserScriptExternalImportRuntime } = load('core/userscripts/UserScriptExternalImportRuntime');
  const gate = deferred(), ingress = new UserScriptExternalImportCoordinator(session);
  let opened = 0;
  ingress.handleExternalImportWant({ uri: 'file://fixture/external.user.js' }, 'launch', {
    waitForContentReady: () => gate.promise, openUserScripts: async () => { opened++; return true; }
  });
  await turn();
  const token = session.beginSourceImport();
  await session.loadSource(request('Later'), undefined, token);
  gate.resolve();
  await turn();
  assert.equal(opened, 0);
  assert.equal(UserScriptExternalImportRuntime.consume(), undefined);
  assert.equal(session.getStateForInstallSurface(undefined, token).source, source('Later'));
});

test('a covered management host leaves an incoming file for the current host at the same boundary', async () => {
  const { session, host, load } = await fixture();
  const { UserScriptExternalImportCoordinator } = load('core/userscripts/UserScriptExternalImportCoordinator');
  const { UserScriptExternalImportRuntime } = load('core/userscripts/UserScriptExternalImportRuntime');
  // Run the host's actual handoff callback without constructing the ArkUI view.
  const file = require('node:path').resolve(__dirname,
    '../AiraBrowser/entry/src/main/ets/app/components/userscripts/UserScriptManagementHost.ets');
  const method = require('node:fs').readFileSync(file, 'utf8').match(/  private consumePendingExternalImport\(\): void \{[\s\S]*?\n  \}/)[0];
  const ts = require('./lib/deveco-typescript.cjs');
  const code = ts.transpileModule('class Host { ' + method + ' }', {
    compilerOptions: { target: ts.ScriptTarget.ES2020 }
  }).outputText;
  const Host = new Function('sharedUserScriptInstallSessionCoordinator', 'UserScriptExternalImportRuntime', '$r',
    code + '\nreturn Host;')(session, UserScriptExternalImportRuntime, key => key);
  const opened = [], messages = [];
  const hosts = [host('same'), host('same')];
  for (const owner of hosts) {
    const view = Object.assign(new Host(), {
      buildManualSourceEditOwner: () => owner,
      openInstallSurface: token => opened.push({ token, owner }),
      showToast: message => messages.push(message)
    });
    UserScriptExternalImportRuntime.subscribe(() => view.consumePendingExternalImport());
  }
  const ingress = new UserScriptExternalImportCoordinator(session);
  let routes = 0;
  ingress.handleExternalImportWant({ uri: 'file://fixture/shared.user.js' }, 'launch', {
    waitForContentReady: async () => {}, openUserScripts: async () => { routes++; return true; }
  });
  await turn();
  assert.deepEqual(messages, []);
  assert.equal(routes, 0);
  assert.equal(opened.length, 1);
  assert.equal(opened[0].owner, hosts[1]);
  session.unregisterManualSourceInstallHost(hosts[0]);
  assert.equal(session.getStateForInstallSurface(hosts[1], opened[0].token).source, source('shared'));
});
