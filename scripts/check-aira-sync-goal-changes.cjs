#!/usr/bin/env node
'use strict';

const { test } = require('node:test');
const assert = require('node:assert/strict');
const { load } = require('./lib/sync-scenario-loader.cjs');
const { SyncExperienceCoordinator } = load('core/sync/SyncExperienceCoordinator');

function scenario({ source = 'aira_cloud', ready = true, historyOnly = false } = {}) {
  const calls = [];
  const settings = {
    remoteKind: source, bookmarkSyncEnabled: !historyOnly, personalizationSyncEnabled: !historyOnly,
    webdav: { endpoint: ready ? 'https://example.invalid' : '' },
    selfHosted: { instanceId: 'server', baseUrl: 'https://example.invalid', credentialId: 'id',
      deviceToken: ready ? 'fixture' : '' },
    huaweiCloud: { uid: 'account' }, huaweiSpace: { uid: 'account' }
  };
  const state = { historySelected: true, bookmarkSelected: !historyOnly, personalizationSelected: !historyOnly };
  const owner = Object.assign(Object.create(SyncExperienceCoordinator.prototype), {
    loadContext: async () => ({ settings, activeProvider: settings.remoteKind, experienceState: state }),
    syncService: { getAiraSyncSettings: () => settings },
    experienceStateStore: {
      getState: () => state,
      setBookmarkSelected: async value => { state.bookmarkSelected = value; },
      setHistorySelected: async value => { state.historySelected = value; }
    },
    providerOperations: {
      selectProvider: async provider => {
        calls.push(provider);
        settings.remoteKind = provider;
        if (provider === 'webdav') state.historySelected = false;
        return { type: 'provider-selected', message: 'merged', bookmarkResult: { summary: 'ok' } };
      },
      setBookmarkDomainEnabled: async value => {
        settings.bookmarkSyncEnabled = value;
        return { type: 'bookmark-domain-disabled' };
      }
    },
    automaticRuntime: { cancelHistoryAutomaticSync() {} },
    advancedOperations: { async selectProvider(provider) {
      settings.remoteKind = provider;
      if (provider === 'webdav') state.historySelected = false;
      return { type: 'selected' };
    } },
    syncFailurePresentationService: { localizeProviderMessageLines: () => ['merged'] },
    isHuaweiBookmarkInitializationPending: () => false,
    refreshBookmarkRemoteStatus: async () => { calls.push('redundant-read'); },
    activateFirstSelection: async () => { calls.push('activate-again'); return { type: 'completed' }; },
    failure: (_, e) => { throw e; }
  });
  return { owner, calls, settings, state };
}

for (const target of ['huawei_space', 'webdav']) {
  for (const advanced of [true, false]) {
    test('mobile domains remain enabled on ' + target + (advanced ? ' via advanced settings' : ''), async () => {
      const s = scenario();
      if (advanced) await s.owner.selectAdvancedProvider(target);
      else assert.equal((await s.owner.requestGoalChange(target, true)).type, 'completed');
      assert.equal(s.settings.bookmarkSyncEnabled, true);
      assert.equal(s.state.bookmarkSelected, true);
      assert.equal(s.state.historySelected, target !== 'webdav');
      assert.ok(!s.calls.includes('redundant-read'));
    });
  }
}

for (const target of ['webdav', 'self_hosted']) {
  test(target + ' confirms the switch before configuration and continues after saving', async () => {
    const s = scenario({ ready: false });
    assert.equal((await s.owner.requestGoalChange(target)).type, 'confirmation-required');
    const outcome = await s.owner.requestGoalChange(target, true);
    assert.equal(outcome.type, 'configuration-required');
    assert.equal(outcome.activateAfterConfiguration, true);
    assert.deepEqual(s.calls, []);
  });
}

test('history-only switch prepares the target once, without reinitializing domains', async () => {
  const s = scenario({ historyOnly: true });
  assert.equal((await s.owner.requestGoalChange('self_hosted', true)).type, 'completed');
  assert.deepEqual(s.calls, ['self_hosted']);
  assert.equal(s.state.historySelected, true);
  assert.equal((await s.owner.requestGoalChange('webdav', true)).type, 'blocked');
  assert.equal(s.settings.remoteKind, 'self_hosted');
});

test('duplicate requests share one operation and a competing goal cannot supersede it', async () => {
  const s = scenario();
  const first = s.owner.requestGoalChange('self_hosted', true);
  const second = s.owner.requestGoalChange('self_hosted', true);
  const other = s.owner.requestGoalChange('webdav', true);
  assert.equal(first, second);
  assert.equal((await other).type, 'blocked');
  assert.equal((await first).type, 'completed');
  assert.deepEqual(s.calls, ['self_hosted']);
  assert.equal(s.owner.pendingGoalChangePromise, undefined);
});

for (const provider of ['webdav', 'self_hosted', 'huawei_space', 'aira_cloud']) {
  test('first activation selects ' + provider + ' once before enabling just the chosen content', async () => {
    const s = scenario({ source: 'none' });
    s.settings.bookmarkSyncEnabled = s.settings.personalizationSyncEnabled = false;
    s.state.bookmarkSelected = false;
    s.state.historySelected = provider !== 'webdav';
    delete s.owner.activateFirstSelection;
    s.owner.providerOperations.selectProvider = async (target, domains, source) => {
      assert.equal(source, 'none');
      assert.deepEqual(structuredClone(domains), { bookmarks: false, history: false, personalization: false });
      s.calls.push(target);
      s.settings.remoteKind = target;
      return { type: 'provider-selected', message: '' };
    };
    s.owner.enablePersonalizationDomain = async () => {
      s.calls.push('preferences');
      return { ok: true };
    };
    s.owner.setHistorySelected = async () => {
      s.calls.push('history');
      return { type: 'completed' };
    };
    s.owner.experienceStateStore.setSelections = async (...selection) => s.calls.push(selection);
    const result = await s.owner.completeConfiguredGoal(provider);
    assert.equal(result.type, 'completed');
    const history = provider !== 'webdav';
    assert.deepEqual(s.calls, [provider, 'preferences', ...(history ? ['history'] : []), [false, true, false, history]]);
  });
}
