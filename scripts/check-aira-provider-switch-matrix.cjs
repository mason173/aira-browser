#!/usr/bin/env node
'use strict';

// Run the ArkTS selection, personalization and history coordinators against in-memory stores.
const assert = require('node:assert/strict');
const { test } = require('node:test');
const { load } = require('./lib/sync-scenario-loader.cjs');
const noop = async () => {};
const { SyncExperienceProviderOperations } = load('core/sync/SyncExperienceProviderOperations');
const { SyncExperienceProviderActivation } = load('core/sync/SyncExperienceProviderActivation');
const { SyncExperienceAutomaticRuntime } = load('core/sync/SyncExperienceAutomaticRuntime');
const { PersonalizationSyncService } = load('services/sync/PersonalizationSyncService');
const { SyncService } = load('services/sync/SyncService');
const { AiraSyncConfigStore } = load('services/sync/AiraSyncConfigStore');
const providers = ['aira_cloud', 'huawei_space', 'webdav', 'self_hosted'];
const original = { endpoint: 'https://example.invalid/dav', username: 'first', password: 'fixture' };

function scenario(source, target, fail, withBackup = false) {
  const calls = [], writes = [], observed = [];
  const store = new AiraSyncConfigStore({
    async writeSettings(value) {
      writes.push(structuredClone(value));
      if ((fail === 'flush' && writes.length === 1) ||
          (fail === 'selection-flush' && value.remoteKind === target)) throw new Error('flush');
    }
  });
  store.initialized = true;
  const initial = store.getSettings();
  initial.huaweiCloud.uid = initial.huaweiSpace.uid = 'fixture';
  Object.assign(initial, {
    remoteKind: source, bookmarkSyncEnabled: true, personalizationSyncEnabled: true,
    additionalBackupEnabled: withBackup, additionalBackupRemoteKinds: withBackup ? ['webdav'] : [],
    webdav: { ...initial.webdav, ...original },
    selfHosted: { ...initial.selfHosted, baseUrl: 'https://example.invalid', instanceId: 'instance',
      credentialId: 'pair', deviceToken: 'test' }
  });
  function step(name) {
    calls.push(name);
    if (name === fail) throw new Error('fault: ' + name);
  }
  function observe(settings) {
    const committed = store.getCommittedSettings().webdav;
    observed.push([settings.webdav.username, settings.webdav.endpoint, committed.username, committed.endpoint]);
  }
  const personalization = Object.assign(Object.create(PersonalizationSyncService.prototype), {
    syncConfigStore: store, configStore: { initialize: noop, getConfig: () => ({ items: [] }) },
    workThrottle: { afterBatchItem: noop, afterStage: noop }, assertProviderEligible: noop,
    snapshotService: { buildLocalSnapshot: async () => ({}) },
    remoteStoreFactory(provider, settings) {
      observe(settings);
      return { readState: async () => ({ snapshot: { provider }, revision: '1' }) };
    },
    compute: {
      validate: noop, buildLocalApplyItemIds: async () => [],
      async mergeSnapshots(_, remote, config, preferRemote, intent) {
        step('personalization:' + remote.provider + ':' + intent);
        return { snapshot: {}, shouldUpload: false, appliedRemoteCount: 0 };
      }
    },
    novelBookshelfSyncModule: {
      initialize: async () => ({ enabled: true }),
      async sync(provider, settings, deviceId, mode, intent) {
        observe(settings);
        step('bookshelf:' + provider + ':' + mode + ':' + intent);
      }
    }
  });
  const selection = { historySelected: true, suspended: false };
  const runtime = Object.assign(Object.create(SyncExperienceAutomaticRuntime.prototype), {
    syncConfigStore: store, executionTail: Promise.resolve(), syncSettingsRefreshSignal: { bump() {} },
    automaticGeneration: 0, automaticDrainTimerId: -1,
    experienceStateStore: {
      getState: () => selection, initialize: async () => selection,
      async stageHistoryBinding() { step('stage'); }, async finishHistoryBinding() { step('finish'); },
      async setHistorySelected() { step('bind'); }
    },
    historySyncService: {
      resolveCurrentIdentity: () => ({ accountUid: 'fixture' }),
      async runForProvider(provider, mode) {
        step(mode + ':' + provider);
        return { ok: fail !== 'target-history' || mode !== 'target_transition', message: 'history' };
      }
    },
    async clearHistorySelectionForWebdav() { step('clear'); },
    notifyHistoryProviderChanged() { step('notify'); },
    schedulePendingBookmarkSync() {
      const settings = store.getSettings();
      step('pending:' + SyncService.prototype.resolveTargetMergeIntentForActiveMerge(settings, settings.remoteKind));
    }
  });
  async function activate(provider, from, deferred) {
    await Promise.resolve(); // Distinguish a completed write from fire-and-forget activation.
    step('activate');
    return from ? store.setActiveRemoteKindWithPendingBookmarkSync(provider, from) : store.setActiveRemoteKind(provider, deferred);
  }
  const sync = Object.assign(Object.create(SyncService.prototype), {
    syncConfigStore: store,
    async testAiraWebdavConnectionForConfig() { step('connect'); },
    async saveAiraWebdavConfig(...args) { step('direct-save'); return store.saveWebdavConfig(...args); },
    async checkHuaweiSpaceCapability() { step('capability'); },
    async syncBookmarksToProvider(provider, intent) {
      observe(store.getSettings());
      step('bookmarks:' + provider + ':' + intent);
      return { blocked: fail === 'blocked', conflictCount: fail === 'conflict' ? 1 : 0, summary: 'bookmarks' };
    },
    resolveBookmarkSyncFailure: error => ({ message: error.message }),
    selectActiveProvider: (provider, deferred) => activate(provider, undefined, deferred),
    selectActiveProviderWithPendingBookmarkSync: activate
  });
  const activation = Object.assign(Object.create(SyncExperienceProviderActivation.prototype), { syncService: sync });
  const operations = new SyncExperienceProviderOperations(sync, personalization, {
    canUse: async () => ({ allowed: true }), async recordUsage() { step('usage'); }
  }, activation, runtime);
  return {
    calls, writes, observed, selection, store, personalization, sync, runtime, get settings() { return store.getSettings(); },
    run: expectedSource => operations.selectProvider(target, undefined, expectedSource),
    save: (params, configureOnly = false) => operations.saveWebdavConfiguration('active', params, configureOnly)
  };
}

for (const source of providers) for (const target of providers) {
  if (source === target) continue;
  const direction = source + ' -> ' + target;
  const deferred = source === 'aira_cloud' && target === 'huawei_space';
  const history = target !== 'webdav';
  const staged = history && [source, target].includes('self_hosted');
  const personalization = 'personalization:' + target + ':provider-switch';
  const shelf = 'bookshelf:' + target + ':active:provider-switch';
  const bookmarks = 'bookmarks:' + target + ':provider-switch';
  const expected = [
    target === 'huawei_space' && 'capability', personalization, shelf, !deferred && bookmarks,
    history && source !== 'webdav' && 'source_transition:' + source,
    history && 'target_transition:' + target, history && (staged ? 'stage' : 'bind'),
    'activate', deferred && 'pending:provider-switch', staged && 'finish', !history && 'clear',
    'notify', target === 'aira_cloud' && 'usage'
  ].filter(Boolean);

  test(direction + ' uses switch intents and activates once in the expected order', async () => {
    const s = scenario(source, target);
    const outcome = await s.run();
    assert.equal(outcome.type, 'provider-selected', outcome.message);
    assert.deepEqual(s.calls, expected);
    assert.equal(s.settings.remoteKind, target);
    if (deferred) assert.equal(s.settings.pendingBookmarkProviderSwitchFrom, source);
  });

  test(direction + ' leaves the source active on a domain or activation failure', async () => {
    const failures = [personalization, shelf, 'activate'];
    if (target === 'huawei_space') failures.push('capability');
    if (!deferred) failures.push(bookmarks, 'blocked', 'conflict');
    if (history) failures.push('target-history');
    for (const fail of failures) {
      const s = scenario(source, target, fail);
      const blocked = ['blocked', 'conflict'].includes(fail);
      const last = blocked ? bookmarks : fail === 'target-history' ? 'target_transition:' + target : fail;
      const outcome = await s.run();
      assert.equal(outcome.type, blocked ? 'provider-selection-blocked' : 'failed', fail);
      assert.deepEqual(s.calls, expected.slice(0, expected.indexOf(last) + 1), fail);
      assert.equal(s.settings.remoteKind, source, fail);
      assert.equal(s.settings.pendingBookmarkProviderSwitchFrom, 'none');
    }
  });
}

for (const [target, fault] of [['aira_cloud', 'usage'], ['self_hosted', 'finish'], ['webdav', 'clear']]) {
  test('post-activation ' + fault + ' failure keeps the committed selection', async () => {
    const s = scenario('huawei_space', target, fault);
    const outcome = await s.run();
    assert.equal(s.settings.remoteKind, target);
    assert.ok(s.calls.indexOf(fault) > s.calls.indexOf('activate'));
    assert.equal(outcome.type, 'provider-selected', outcome.message);
    assert.ok(s.calls.includes('notify'));
  });
}

test('repeating a confirmed selection performs no domain work or second commit', async () => {
  for (const target of providers) {
    const s = scenario(target === 'aira_cloud' ? 'webdav' : 'aira_cloud', target);
    assert.equal((await s.run()).type, 'provider-selected');
    s.calls.length = 0;
    assert.equal((await s.run()).type, 'no-action', target);
    assert.deepEqual(s.calls.filter(call => call !== 'capability'), []);
  }
});

test('a stale confirmation cannot replace a different active source', async () => {
  const s = scenario('huawei_space', 'webdav');
  assert.equal((await s.run('aira_cloud')).type, 'provider-selection-blocked');
  assert.equal(s.settings.remoteKind, 'huawei_space');
  assert.deepEqual(s.calls, []);
  assert.deepEqual(s.writes, []);
});

const newSite = { ...original, endpoint: 'https://other.invalid/dav' };
const webdavPrep = ['connect', 'personalization:webdav:provider-switch',
  'bookshelf:webdav:active:provider-switch', 'bookmarks:webdav:provider-switch'];

for (const [source, candidate] of [
  ['webdav', { ...original, username: 'second' }], ['aira_cloud', newSite]
]) {
  test(source + ' to a different WebDAV identity uses the candidate for all merges before committing once', async () => {
    const s = scenario(source, 'webdav', undefined, source !== 'webdav');
    const result = await s.save(candidate);
    assert.equal(result.type, 'activation-completed', result.message);
    assert.deepEqual(s.calls, [...webdavPrep, 'activate', 'clear', 'notify']);
    assert.deepEqual(s.observed, Array(3).fill([candidate.username, candidate.endpoint,
      original.username, original.endpoint]));
    assert.equal(s.writes.length, 1);
    const saved = s.writes[0];
    assert.equal(saved.remoteKind, 'webdav');
    assert.equal(saved.webdav.username, candidate.username);
    assert.equal(saved.webdav.endpoint, candidate.endpoint);
    assert.equal(saved.additionalBackupEnabled, false);
    assert.deepEqual(saved.additionalBackupRemoteKinds, []);
  });
}

test('a failed WebDAV promotion never saves the candidate over the active backup', async () => {
  for (const fail of [...webdavPrep, 'blocked', 'activate', 'flush']) {
    const s = scenario('aira_cloud', 'webdav', fail, true);
    const before = structuredClone(s.settings);
    const result = await s.save(newSite);
    assert.equal(result.type, fail === 'blocked' ? 'activation-blocked' : 'failed', fail);
    assert.deepEqual(structuredClone(s.settings), before);
    assert.ok(!s.calls.includes('direct-save') && !s.calls.includes('notify'));
    if (fail === 'flush') {
      assert.equal(s.writes.length, 2);
      assert.equal(s.writes[0].webdav.endpoint, newSite.endpoint);
      assert.deepEqual(s.writes[1], before, 'undo a put that failed to flush');
    } else {
      assert.deepEqual(s.writes, [], fail);
    }
  }
});

test('WebDAV password-only changes validate then save without replacing the source or merging', async () => {
  const s = scenario('webdav', 'webdav');
  const params = { ...original, password: 'updated' };
  assert.equal((await s.save(params)).type, 'activation-completed');
  assert.deepEqual(s.calls, ['connect', 'direct-save']);
  assert.equal(s.writes.length, 1);
  assert.equal(s.settings.webdav.password, params.password);
  assert.equal(s.settings.remoteKind, 'webdav');
  assert.equal((await s.save(params)).type, 'activation-completed');
  assert.deepEqual(s.calls, ['connect', 'direct-save']);
  assert.equal(s.writes.length, 1);
});

for (const direction of ['local', 'remote']) {
  test('a ' + direction + ' live item without a timestamp survives only a provider switch', () => {
    const { PersonalizationSyncCollectionMergeService } = load('services/sync/PersonalizationSyncCollectionMergeService');
    const service = new PersonalizationSyncCollectionMergeService();
    const live = [{ id: 'zero', updatedAt: 0 }, { id: 'missing' }];
    const deleted = [...live, { id: 'absent' }].map(({ id }) => ({ id, deletedAt: 100 }));
    const local = direction === 'local';
    const merge = intent => structuredClone(service.merge(local ? live : [], local ? [] : live,
      local ? [] : deleted, local ? deleted : [], item => item.id, item => item.updatedAt, intent));
    assert.deepEqual(merge('ordinary'), { items: [], tombstones: deleted });
    assert.deepEqual(merge('provider-switch'), { items: live, tombstones: [deleted[2]] });
  });
}

test('history-only users cannot lose their sole selection through advanced or edited WebDAV', async () => {
  for (const edited of [true, false]) {
    const s = scenario('aira_cloud', 'webdav');
    s.settings.bookmarkSyncEnabled = s.settings.personalizationSyncEnabled = false;
    s.selection.bookmarkSelected = s.selection.personalizationSelected = false;
    const result = edited ? await s.save(newSite) : await s.run();
    assert.equal(result.type, edited ? 'activation-blocked' : 'provider-selection-blocked');
    assert.equal(s.settings.remoteKind, 'aira_cloud');
    assert.equal(s.calls.includes('clear'), false);
    assert.equal(s.writes.length, 0);
  }
});

test('paused provider changes preserve switch intent until each domain succeeds, then honor ordinary deletions', async () => {
  for (const target of providers) {
    const s = scenario(target === 'aira_cloud' ? 'self_hosted' : 'aira_cloud', target);
    s.settings.bookmarkSyncEnabled = s.settings.personalizationSyncEnabled = false;
    Object.assign(s.selection, { suspended: true, bookmarkSelected: true, personalizationSelected: true });
    assert.equal((await s.run()).type, 'provider-selected');
    assert.equal(s.calls.some(call => /_transition:|^(bookmarks|personalization|bookshelf):/.test(call)), false);
    const restored = new AiraSyncConfigStore({
      readSettings: async () => structuredClone(s.writes.at(-1)), writeSettings: noop
    });
    await restored.initialize();
    s.personalization.syncConfigStore = restored;
    await restored.setPersonalizationSyncEnabled(true);
    if (target === 'huawei_space') await restored.beginHuaweiBookmarkInitialization();
    else await restored.beginBookmarkInitialization();
    const intent = () => s.sync.resolveTargetMergeIntentForActiveMerge(restored.getSettings(), target);
    assert.equal(intent(), 'provider-switch');
    s.calls.length = 0;
    await s.personalization.syncNow({ skipBackupWrites: true });
    assert.ok(s.calls.includes('bookshelf:' + target + ':active:provider-switch'), s.calls.toString());
    assert.equal(intent(), 'provider-switch');
    await restored.saveBookmarkSyncCompletion(target, { commitId: 'confirmed', bookmarkFolders: 0, bookmarkItems: 1 });
    assert.equal(intent(), 'ordinary');
    await s.personalization.syncNow({ skipBackupWrites: true });
    assert.ok(s.calls.includes('personalization:' + target + ':ordinary'));
  }
});

test('an interrupted legacy Aira Cloud migration waits for a paused provider switch', () => {
  const { AiraCloudBookmarkV4BootstrapPolicyService } = load('core/sync/AiraCloudBookmarkV4BootstrapPolicyService');
  const policy = new AiraCloudBookmarkV4BootstrapPolicyService();
  const { settings } = scenario('aira_cloud', 'webdav');
  settings.bookmarkGenerationInitializedAt = 10;
  const domain = settings.providerStates.find(p => p.remoteKind === 'aira_cloud').bookmark;
  const evaluate = () => policy.evaluate(settings, { plan: 'pro', userId: 'fixture' },
    { uid: 'fixture', protocol: 'aira-cloud-bookmarks-v4', status: 'running', backupId: 'legacy-backup' });
  domain.providerSwitchPending = true;
  assert.equal(evaluate().reason, 'provider_switch_in_progress');
  domain.providerSwitchPending = false;
  assert.equal(evaluate().required, true);
});

test('setup for a suspended switch cannot select an unreachable WebDAV endpoint', async () => {
  const s = scenario('self_hosted', 'webdav', 'connect');
  s.settings.bookmarkSyncEnabled = s.settings.personalizationSyncEnabled = false;
  Object.assign(s.selection, { suspended: true, bookmarkSelected: true });
  const result = await s.save(newSite, true);
  assert.equal(result.type, 'failed');
  assert.deepEqual(s.calls, ['connect']);
  assert.equal(s.settings.webdav.endpoint, original.endpoint);
  assert.equal(s.settings.remoteKind, 'self_hosted');
  assert.equal(s.writes.length, 0);
});

test('a failed preferences flush restores the prior selection across restarts in all twelve directions', async () => {
  for (const source of providers) for (const target of providers) {
    if (source === target) continue;
    const s = scenario(source, target, 'selection-flush');
    assert.equal((await s.run()).type, 'failed');
    assert.equal(s.settings.remoteKind, source);
    const restarted = new AiraSyncConfigStore({ readSettings: async () => structuredClone(s.writes.at(-1)) });
    const settings = await restarted.initialize();
    assert.equal(settings.remoteKind, source, source + ' -> ' + target);
    assert.equal(settings.pendingBookmarkProviderSwitchFrom, 'none');
  }
});

test('the shared queue drains old work, drops stale automatic requests and reads the durable choice next', async () => {
  for (const fault of [undefined, 'target-history']) {
    const s = scenario('huawei_space', 'aira_cloud', fault);
    const { runtime } = s;
    const visits = [];
    let release;
    const gate = new Promise(resolve => { release = resolve; });
    runtime.historySyncService.runNow = async () => {
      visits.push(s.settings.remoteKind);
      await gate;
      visits.push(s.settings.remoteKind);
    };
    const busy = runtime.runHistoryNow();
    const stale = runtime.enqueueExecution({ kind: 'automatic', automaticGeneration: runtime.automaticGeneration });
    const switching = s.run('huawei_space');
    const next = runtime.runHistoryNow();
    await new Promise(setImmediate);
    assert.deepEqual(visits, ['huawei_space']);
    assert.deepEqual(s.calls, []);
    release();
    await busy;
    assert.deepEqual(structuredClone(await stale), {});
    assert.equal((await switching).type, fault ? 'failed' : 'provider-selected');
    await next;
    const after = fault ? 'huawei_space' : 'aira_cloud';
    assert.deepEqual(visits, ['huawei_space', 'huawei_space', after, after]);
  }
});
