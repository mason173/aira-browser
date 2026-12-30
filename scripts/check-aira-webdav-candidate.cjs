#!/usr/bin/env node
'use strict';

// Exercise the production settings queue against a restartable, in-memory adapter.
const assert = require('node:assert/strict');
const { test } = require('node:test');
const { load } = require('./lib/sync-scenario-loader.cjs');
const models = load('common/models/AiraSyncModels');
const { AiraSyncConfigStore, createDefaultAiraSyncSettings } = load('services/sync/AiraSyncConfigStore');
const oldUrl = 'https://before.invalid/dav';
const newUrl = 'https://after.invalid/dav';
const webdavState = settings => settings.providerStates.find(s => s.remoteKind === 'webdav');
const observation = commitId => ({ bookmarkFolders: 1, bookmarkItems: 2, commitId });

async function fixture(backup = false) {
  let disk = createDefaultAiraSyncSettings();
  disk.remoteKind = backup ? 'aira_cloud' : 'webdav';
  disk.huaweiCloud.uid = 'unit-test';
  disk.huaweiCloud.lastAuthAt = 1;
  disk.bookmarkSyncEnabled = disk.personalizationSyncEnabled = true;
  disk.additionalBackupEnabled = backup;
  disk.additionalBackupRemoteKinds = backup ? ['webdav'] : [];
  disk.webdav = { endpoint: oldUrl, username: 'original', password: 'stub', remoteStatusCache: null };
  const writes = [];
  const adapter = {
    async readSettings() { return structuredClone(disk); },
    async writeSettings(settings) {
      if (this.fail) throw new Error('adapter failure');
      writes.push(structuredClone(settings));
      disk = structuredClone(settings);
      if (this.failAfterPut) {
        this.failAfterPut = false;
        throw new Error('flush failure');
      }
    }
  };
  const store = new AiraSyncConfigStore(adapter);
  await store.initialize();
  await store.saveBookmarkSyncCompletion('webdav', observation('previous'));
  writes.length = 0;
  const reopen = async () => {
    const next = new AiraSyncConfigStore(adapter);
    await next.initialize();
    return next;
  };
  return { store, writes, adapter, reopen, restart: () => new AiraSyncConfigStore(adapter).initialize() };
}

test('a failed candidate never persists its address, cache or domain states alongside concurrent writes', async () => {
  const { store, restart, writes } = await fixture();
  const original = store.getSettings();
  const originalId = store.getProviderId('webdav');
  const result = await store.runWithWebdavCandidate(newUrl, 'next', 'test-only', async () => {
    const candidate = store.getSettings();
    assert.equal(candidate.webdav.endpoint, newUrl);
    assert.equal(candidate.webdav.remoteStatusCache, null);
    assert.equal(webdavState(candidate).bookmark.revision, '');
    assert.notEqual(store.getProviderId('webdav'), originalId);
    assert.ok(store.isPersonalizationTargetCurrent(candidate, 'webdav'));
    assert.ok(!store.isPersonalizationTargetCurrent(original, 'webdav'));
    assert.equal((await store.initialize()).webdav.endpoint, oldUrl);
    assert.equal(store.getCommittedSettings().webdav.endpoint, oldUrl);
    await store.saveBookmarkSyncCompletion('webdav', observation('new'));
    await store.saveProviderRuntimeState('webdav', 'healthy', '', true, 'personalization', 'new');
    assert.equal(writes.length, 0);
    await Promise.all([store.markBookmarkSyncPending(302),
      store.saveProviderRuntimeState('aira_cloud', 'healthy', '', true, 'bookmark', 'other')]);
    assert.equal(store.getSettings().pendingBookmarkSyncAt, 302);
    assert.equal(store.getSettings().webdav.remoteStatusCache.commitId, 'new');
    const interrupted = await restart();
    assert.equal(interrupted.pendingBookmarkSyncAt, 302);
    assert.equal(interrupted.providerStates.find(s => s.remoteKind === 'aira_cloud').bookmark.revision, 'other');
    assert.equal(interrupted.webdav.endpoint, oldUrl);
    assert.equal(webdavState(interrupted).bookmark.revision, 'previous');
    return 'blocked';
  });
  assert.equal(result, 'blocked');
  assert.equal(store.getProviderId('webdav'), originalId);
  assert.equal(store.getSettings().pendingBookmarkSyncAt, 302);
  assert.equal(store.getSettings().webdav.remoteStatusCache.commitId, 'previous');
  for (const write of writes) {
    assert.deepEqual(write.webdav, structuredClone(original.webdav));
    assert.deepEqual(webdavState(write), structuredClone(webdavState(original)));
  }
});

for (const role of ['primary', 'backup', 'promote']) {
  test(role + ' commits credentials, role and runtime state in one settings write', async () => {
    const { store, restart, writes } = await fixture(role !== 'primary');
    const domain = role === 'backup' ? 'bookmark_backup' : 'bookmark';
    const field = role === 'backup' ? 'bookmarkBackup' : 'bookmark';
    const result = await store.runWithWebdavCandidate(' ' + newUrl + ' ', ' next ', ' test-only ', async () => {
      await store.saveProviderRuntimeState('webdav', 'healthy', '', true, domain, 'new');
      const identity = store.getProviderRuntimeIdentity('webdav', domain);
      assert.equal(webdavState(store.getSettings())[field].providerIdentity, identity);
      await store.saveRemoteStatusCacheForKind('webdav', {
        providerKey: models.buildAiraWebdavRemoteStatusProviderKey(newUrl, 'next'),
        summary: 'new', commitId: 'new', bookmarkFolders: 1, bookmarkItems: 2, checkedAt: 1
      });
      assert.equal(writes.length, 0);
      assert.equal((await restart()).webdav.endpoint, oldUrl);
      if (role === 'backup') await store.setBackupRemoteEnabled('webdav', true);
      else await store.setActiveRemoteKind('webdav');
      assert.equal(store.getCommittedSettings().webdav.endpoint, newUrl);
      return true;
    });
    assert.equal(result, true);
    assert.equal(writes.length, 1);
    const persisted = await restart();
    assert.equal(persisted.webdav.username, 'next');
    assert.equal(persisted.webdav.password, ' test-only ');
    assert.equal(persisted.webdav.remoteStatusCache.commitId, 'new');
    assert.equal(webdavState(persisted)[field].revision, 'new');
    assert.equal(persisted.remoteKind, role === 'backup' ? 'aira_cloud' : 'webdav');
    assert.equal(persisted.additionalBackupEnabled, role === 'backup');
    assert.deepEqual(Array.from(persisted.additionalBackupRemoteKinds), role === 'backup' ? ['webdav'] : []);
  });
}

test('exceptions, overlapping replacements and adapter failures preserve the active role and release the queue', async () => {
  const { store, restart, adapter } = await fixture(true);
  const stage = work => store.runWithWebdavCandidate(newUrl, 'next', 'test-only', work);
  await assert.rejects(stage(async () => {
    await assert.rejects(stage(async () => assert.fail('overlap')));
    await assert.rejects(store.saveWebdavConfig(newUrl, 'third', 'stub'));
    throw new Error('transport failure');
  }), /transport failure/);
  adapter.fail = true;
  await assert.rejects(stage(() => store.setActiveRemoteKind('webdav')), /adapter failure/);
  assert.equal(store.getSettings().webdav.endpoint, oldUrl);
  assert.equal((await restart()).remoteKind, 'aira_cloud');
  adapter.fail = false;
  await stage(() => store.setActiveRemoteKind('webdav'));
  assert.equal((await restart()).remoteKind, 'webdav');
});

test('an adapter that stages credentials before a failed flush receives the latest committed copy', async () => {
  const { store, restart, adapter } = await fixture(true);
  await assert.rejects(store.runWithWebdavCandidate(newUrl, 'next', 'stub', async () => {
    await store.markBookmarkSyncPending(909);
    adapter.failAfterPut = true;
    await store.setActiveRemoteKind('webdav');
  }), /flush failure/);
  const persisted = await restart();
  assert.equal(persisted.webdav.endpoint, oldUrl);
  assert.equal(persisted.remoteKind, 'aira_cloud');
  assert.equal(persisted.additionalBackupEnabled, true);
  assert.equal(persisted.pendingBookmarkSyncAt, 909);
});

test('credential rotation preserves the existing scope, while changing user starts with empty state', async () => {
  const { store, restart } = await fixture();
  const id = store.getProviderId('webdav');
  await store.runWithWebdavCandidate(oldUrl + '/', ' original ', 'changed', async () => {
    assert.equal(store.getProviderId('webdav'), id);
    assert.equal(store.getSettings().webdav.remoteStatusCache.commitId, 'previous');
    assert.equal(webdavState(store.getSettings()).bookmark.revision, 'previous');
    await store.setActiveRemoteKind('webdav');
  });
  assert.equal((await restart()).webdav.password, 'changed');
  await store.runWithWebdavCandidate(oldUrl, 'other', 'stub', async () => {
    assert.notEqual(store.getProviderId('webdav'), id);
    assert.equal(store.getSettings().webdav.remoteStatusCache, null);
    assert.equal(webdavState(store.getSettings()).bookmark.revision, '');
    await store.markBookmarkSyncPending(229);
    await store.setActiveRemoteKind('webdav');
  });
  assert.equal((await restart()).pendingBookmarkSyncAt, 229);
  assert.equal((await restart()).webdav.username, 'other');
});

test('queued status reads cannot copy a cache across either side of a failed replacement', async () => {
  const { store, restart, writes } = await fixture();
  const original = store.getSettings().webdav.remoteStatusCache;
  let pending;
  await store.runWithWebdavCandidate(newUrl, 'next', 'stub', async () => {
    await store.saveBookmarkSyncCompletion('webdav', observation('candidate'));
    pending = store.getSettings().webdav.remoteStatusCache;
    await store.saveRemoteStatusCacheForKind('webdav', original);
    assert.equal(store.getSettings().webdav.remoteStatusCache.commitId, 'candidate');
  });
  await store.saveRemoteStatusCacheForKind('webdav', pending);
  assert.equal((await restart()).webdav.remoteStatusCache.commitId, 'previous');
  assert.equal(writes.length, 0);
});

const both = { bookmarks: true, personalization: true };
function checkPending(settings, target, bookmark, personalization) {
  const state = models.resolveAiraSyncProviderRuntimeState(settings, target);
  assert.equal(state.bookmark.providerSwitchPending === true, bookmark);
  assert.equal(state.personalization.providerSwitchPending === true, personalization);
  assert.notEqual(state.bookmarkBackup.providerSwitchPending, true);
  assert.notEqual(state.personalizationBackup.providerSwitchPending, true);
}

for (const target of ['webdav', 'huawei_space', 'aira_cloud', 'self_hosted']) {
  test(target + ' defers each selected domain until its own first confirmed primary sync', async () => {
    const { store, reopen, restart, writes } = await fixture(target === 'webdav');
    if (target === 'self_hosted') {
      await store.savePersonalServerConfig('https://server.invalid', 'instance', 1, 'pair', 'stub', 'test');
    }
    await store.deactivateCurrentSync();
    const before = store.getCommittedSettings();
    writes.length = 0;
    await store.setActiveRemoteKind(target, both);
    assert.equal(writes.length, 1);
    checkPending(before, target, false, false);
    checkPending(writes[0], target, true, true);
    const next = await reopen();
    for (const domain of ['bookmark', 'personalization']) {
      const state = models.resolveAiraSyncDomainRuntimeState(next.getSettings(), target, domain);
      assert.equal(state.providerIdentity, next.getProviderRuntimeIdentity(target, domain));
      await next.saveProviderRuntimeState(target, 'unavailable', 'offline', false, domain);
      await next.saveProviderRuntimeState(target, 'healthy', '', true, domain + '_backup', 'backup');
    }
    await next.setBookmarkSyncEnabled(true);
    await next.deactivateCurrentSync();
    if (target === 'huawei_space') {
      await next.beginHuaweiBookmarkInitialization();
      await next.prepareHuaweiSpaceBookmarkReenable();
      await next.beginHuaweiBookmarkInitialization();
    } else {
      await next.beginBookmarkInitialization();
    }
    await next.setPersonalizationSyncEnabled(true);
    await next.clearBookmarkSyncPending(next.getSettings().pendingBookmarkSyncAt);
    await next.saveRemoteStatusCacheForKind(target, {
      providerKey: target === 'webdav' ? models.buildAiraWebdavRemoteStatusProviderKey(oldUrl, 'original') : 'test',
      summary: 'head', commitId: 'probe', bookmarkFolders: 1, bookmarkItems: 2, checkedAt: 1
    });
    checkPending(await restart(), target, true, true);
    await next.saveBookmarkSyncCompletion(target, observation('confirmed'));
    checkPending(await restart(), target, false, true);
    await next.saveProviderRuntimeState(target, 'healthy', '', true, 'personalization', 'confirmed');
    checkPending(await restart(), target, false, false);
  });
}

test('a paused WebDAV replacement binds only selected domains to the newly committed user', async () => {
  const { store, restart, writes } = await fixture();
  await store.deactivateCurrentSync();
  writes.length = 0;
  await store.runWithWebdavCandidate(oldUrl, 'next', 'stub', async () => {
    await store.setActiveRemoteKind('webdav', { bookmarks: false, personalization: true });
  });
  assert.equal(writes.length, 1);
  checkPending(await restart(), 'webdav', false, true);
  await store.saveWebdavConfig(oldUrl + '/', 'next', 'updated');
  checkPending(await restart(), 'webdav', false, true);
  await store.saveWebdavConfig(oldUrl, 'different', 'stub');
  checkPending(await restart(), 'webdav', false, false);
  await store.saveWebdavConfig(oldUrl, 'next', 'stub');
  checkPending(await restart(), 'webdav', false, false);
});

test('account or instance replacements cannot inherit a deferred domain', async () => {
  const { store, restart } = await fixture();
  await store.deactivateCurrentSync();
  await store.setActiveRemoteKind('huawei_space', both);
  await store.saveHuaweiCloudConfig('other', '', '');
  checkPending(await restart(), 'huawei_space', false, false);
  await store.savePersonalServerConfig(newUrl, 'one', 1, 'pair', 'stub', 'test');
  await store.setActiveRemoteKind('self_hosted', { bookmarks: true, personalization: false });
  checkPending(await restart(), 'self_hosted', true, false);
  await store.savePersonalServerConfig(newUrl, 'two', 1, 'pair', 'stub', 'test');
  checkPending(await restart(), 'self_hosted', false, false);
});

const serverUrl = 'https://server.invalid';
const pairServer = (store, id, credential) =>
  store.savePersonalServerConfig(serverUrl + '/', id, 1, credential, credential + '-token', 'Phone');

async function pairedFixture(active = true) {
  const context = await fixture(true);
  const { store, writes } = context;
  await pairServer(store, 'one', 'original');
  if (active) await store.setActiveRemoteKind('self_hosted');
  await store.markBookmarkGenerationInitialized(123);
  await store.saveBookmarkSyncCompletion('self_hosted', observation('old-server'));
  for (const domain of ['personalization', 'bookmark_backup', 'personalization_backup']) {
    await store.saveProviderRuntimeState('self_hosted', 'healthy', '', true, domain, 'old-server');
  }
  await store.markBookmarkSyncPending(456);
  writes.length = 0;
  return context;
}

for (const active of [true, false]) {
  test('a new instance at the same URL atomically retires the ' + (active ? 'active' : 'inactive') +
    ' personal server without changing other providers', async () => {
    const { store, writes, restart } = await pairedFixture(active);
    const before = store.getCommittedSettings();
    const previousId = store.getProviderId('self_hosted');
    await pairServer(store, 'two', 'replacement');
    assert.equal(writes.length, 1);
    const saved = await restart();
    assert.deepEqual(writes[0], structuredClone(saved));
    assert.equal(saved.remoteKind, active ? 'none' : 'aira_cloud');
    assert.equal(saved.bookmarkSyncEnabled, !active);
    assert.equal(saved.personalizationSyncEnabled, !active);
    assert.equal(saved.pendingBookmarkSyncAt, active ? 0 : 456);
    assert.equal(saved.sourceId, before.sourceId);
    assert.equal(saved.bookmarkGenerationInitializedAt, 123);
    assert.equal(saved.additionalBackupEnabled, true);
    assert.deepEqual(Array.from(saved.additionalBackupRemoteKinds), ['webdav']);
    assert.deepEqual(saved.webdav, before.webdav);
    assert.deepEqual(webdavState(saved), webdavState(before));
    assert.deepEqual(saved.huaweiCloud, before.huaweiCloud);
    assert.notEqual(store.getProviderId('self_hosted'), previousId);
    assert.equal(saved.selfHosted.instanceId, 'two');
    assert.equal(saved.selfHosted.credentialId, 'replacement');
    assert.equal(saved.selfHosted.deviceToken, 'replacement-token');
    assert.equal(saved.selfHosted.remoteStatusCache, null);
    for (const domain of ['bookmark', 'personalization', 'bookmark_backup', 'personalization_backup']) {
      const state = models.resolveAiraSyncDomainRuntimeState(saved, 'self_hosted', domain);
      assert.deepEqual(structuredClone(state), structuredClone(models.createAiraSyncDomainRuntimeState()));
    }
  });
}

test('personal server credential rotation keeps the active domains, pending work and status cache', async () => {
  const { store, writes, restart } = await pairedFixture();
  const before = store.getCommittedSettings();
  await pairServer(store, 'one', 'renewed');
  assert.equal(writes.length, 1);
  const saved = await restart();
  assert.equal(saved.selfHosted.credentialId, 'renewed');
  assert.equal(saved.selfHosted.deviceToken, 'renewed-token');
  assert.equal(saved.selfHosted.remoteStatusCache.commitId, 'old-server');
  assert.deepEqual(saved.providerStates, before.providerStates);
  assert.equal(saved.remoteKind, 'self_hosted');
  assert.equal(saved.bookmarkSyncEnabled, true);
  assert.equal(saved.personalizationSyncEnabled, true);
  assert.equal(saved.pendingBookmarkSyncAt, 456);
  assert.equal(store.isPersonalizationTargetCurrent(before, 'self_hosted'), false);
});

test('a failed personal server replacement restores the old pairing and selection through restart', async () => {
  const { store, adapter, restart } = await pairedFixture();
  const before = await restart();
  adapter.failAfterPut = true;
  await assert.rejects(pairServer(store, 'two', 'replacement'), /flush failure/);
  assert.deepEqual(store.getCommittedSettings(), before);
  assert.deepEqual(await restart(), before);
});

test('explicit disconnect removes the pairing and active selection without touching WebDAV', async () => {
  const { store, writes, restart } = await pairedFixture();
  const before = store.getCommittedSettings();
  await store.clearPersonalServerConfig();
  assert.equal(writes.length, 1);
  const saved = await restart();
  assert.equal(saved.remoteKind, 'none');
  assert.deepEqual(structuredClone(saved.selfHosted), structuredClone(models.createDefaultAiraPersonalServerConfig()));
  assert.deepEqual(saved.webdav, before.webdav);
  assert.deepEqual(webdavState(saved), webdavState(before));
});
