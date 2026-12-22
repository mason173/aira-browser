// Exercise the production site-setting write, restart and refresh paths without ArkWeb or a device.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { test } = require('node:test');
const vm = require('node:vm');
const ts = require('./lib/deveco-typescript.cjs');

const root = path.resolve(__dirname, '../AiraBrowser/entry/src/main/ets');
const modules = new Map();
const storage = new Map();

function load(relative) {
  if (modules.has(relative)) return modules.get(relative);
  const filename = path.join(root, relative + '.ets');
  const code = ts.transpileModule(fs.readFileSync(filename, 'utf8'), {
    fileName: filename,
    compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 }
  }).outputText;
  const exports = {};
  modules.set(relative, exports);
  vm.runInNewContext(code, {
    exports, $r: key => key,
    AppStorage: { get: key => storage.get(key), setOrCreate: (key, value) => storage.set(key, value) },
    require(id) {
      if (id === '@ohos.url') return { default: { URL: { parseURL: value => new URL(value) } } };
      if (id === '@kit.ArkData') return { relationalStore: { RdbPredicates: class {} } };
      if (id.endsWith('/AppRuntimeContext')) return {};
      if (id.endsWith('/AppResourceText')) return { resolveAppResourceText: value => value };
      assert.ok(id.startsWith('.'), 'Unexpected dependency ' + id);
      return load(path.posix.join(path.posix.dirname(relative), id));
    }
  }, { filename });
  return exports;
}

const { SavedSiteSettingRepository, InMemorySavedSiteSettingStorageAdapter } =
  load('data/browser/SavedSiteSettingRepository');
const { DEFAULT_BROWSER_PROFILE_ID: main } = load('common/models/BrowserModels');
const { DESKTOP_CHROME_USER_AGENT_PRESET_ID: desktop } = load('services/web/BrowserUserAgentService');
const { SiteCustomizationManagementCoordinator } = load('core/sitecustomization/SiteCustomizationManagementCoordinator');
const { SiteCustomizationRefreshSignal, SITE_CUSTOMIZATION_REFRESH_REVISION_KEY } =
  load('core/sitecustomization/SiteCustomizationRefreshSignal');
const { SiteCustomizationRuntimeRefreshCoordinator } =
  load('core/sitecustomization/SiteCustomizationRuntimeRefreshCoordinator');
const signal = new SiteCustomizationRefreshSignal();
const revision = () => storage.get(SITE_CUSTOMIZATION_REFRESH_REVISION_KEY) ?? 0;
const host = 'example.test';
const origin = 'https://example.test';
const url = 'https://EXAMPLE.TEST:443/articles/1?q=value#heading';
const alternate = 'https://example.test:8443';
const other = 'profile-other';

async function open(adapter = new InMemorySavedSiteSettingStorageAdapter()) {
  const repo = new SavedSiteSettingRepository(adapter);
  await repo.initialize();
  const manager = new SiteCustomizationManagementCoordinator({}, { getSettings: () => undefined }, {}, undefined, repo);
  return { adapter, repo, manager };
}

test('appearance is keyed by canonical origin and profile and rebuilt on restart', async () => {
  const { repo, adapter, manager } = await open();
  assert.equal(repo.hasForceDarkExceptions(), false);
  const result = await manager.setForceDarkDisabled(host, url, true);
  assert.equal(result.status, 'saved');
  assert.equal(result.entry.target.canonicalOrigin, origin);
  assert.equal(repo.hasForceDarkExceptions(), true);
  result.entry.overrides.forceDarkDisabled = undefined;
  assert.equal(repo.findEntry(origin).overrides.forceDarkDisabled, true);
  for (const page of ['http://example.test', 'https://sub.example.test', alternate, 'about:blank']) {
    assert.equal(repo.isForceDarkDisabled(page), false, page);
  }
  assert.equal(repo.isForceDarkDisabled(url, other), false);
  assert.equal((await manager.setForceDarkDisabled(host, alternate, true, other)).status, 'saved');
  const restarted = await open(adapter);
  assert.equal(restarted.repo.isForceDarkDisabled(origin + '/other'), true);
  assert.equal(restarted.repo.isForceDarkDisabled(alternate, other), true);
  assert.equal(restarted.repo.isForceDarkDisabled(alternate, main), false);
  assert.equal((await restarted.manager.setForceDarkDisabled(host, origin, false)).status, 'deleted');
  assert.equal(restarted.repo.isForceDarkDisabled(url), false);
  assert.equal(restarted.repo.hasForceDarkExceptions(), true);
  await restarted.manager.resetWebOverrides(host, alternate, other, true);
  assert.equal(restarted.repo.hasForceDarkExceptions(), false);
  const cleared = await open(adapter);
  assert.equal(cleared.repo.hasForceDarkExceptions(), false);
  assert.equal(cleared.repo.listEntries(main).length, 0);
  assert.equal(cleared.repo.listEntries(other).length, 0);
});

test('UA, JavaScript and appearance overrides survive unrelated edits and selective resets', async () => {
  const { repo, manager, adapter } = await open();
  const overrides = () => repo.findEntry(origin).overrides;
  await manager.setForceDarkDisabled(host, origin, true);
  const ua = await manager.commitUserAgentIdentity(host, origin, desktop, repo.findEntry(origin).revision);
  assert.equal(ua.status, 'saved');
  await manager.setJavaScriptPolicy(host, origin, 'block');
  assert.equal(overrides().forceDarkDisabled, true);
  assert.equal((await manager.setForceDarkDisabled(host, origin, false)).status, 'saved');
  assert.equal(overrides().userAgentIdentityId, desktop);
  assert.equal(overrides().javaScriptEnabled, false);
  assert.equal(overrides().forceDarkDisabled, undefined);
  assert.equal(repo.hasForceDarkExceptions(), false);
  await manager.setForceDarkDisabled(host, origin, true);
  assert.equal(overrides().javaScriptEnabled, false);
  await manager.resetWebOverrides(host, origin, main, false);
  assert.equal(overrides().javaScriptEnabled, undefined);
  assert.equal(overrides().forceDarkDisabled, true);
  await manager.setJavaScriptPolicy(host, origin, 'allow');
  await manager.resetWebOverrides(host, origin, main, true);
  assert.equal(overrides().userAgentIdentityId, desktop);
  assert.equal(overrides().javaScriptEnabled, undefined);
  assert.equal(repo.hasForceDarkExceptions(), false);
  await manager.setForceDarkDisabled(host, origin, true);
  assert.equal(await repo.replaceIdentityReferences(desktop), true);
  assert.equal(overrides().userAgentIdentityId, undefined);
  assert.equal(repo.isForceDarkDisabled(url), true);
  assert.equal((await open(adapter)).repo.isForceDarkDisabled(url), true);
});

test('private, ephemeral and invalid requests cannot change persistent settings or publish refreshes', async () => {
  const { repo, manager, adapter } = await open();
  await manager.setForceDarkDisabled(host, origin, true);
  const before = revision();
  for (const [scope, privacy] of [
    ['session_ephemeral', 'private'], ['profile_persistent', 'private'], ['session_ephemeral', 'regular']
  ]) {
    for (const [target, disabled] of [[origin, false], [alternate, true]]) {
      const result = await manager.setForceDarkDisabled(host, target, disabled, main, scope, privacy);
      assert.equal(result.status, 'invalid', scope + ' ' + privacy);
    }
  }
  assert.equal((await manager.setForceDarkDisabled(host, 'file:///test', true)).status, 'invalid');
  assert.equal((await repo.commit(origin, main, { forceDarkDisabled: 'true' }, 1)).status, 'invalid');
  assert.equal(revision(), before);
  const restarted = await open(adapter);
  assert.equal(restarted.repo.findEntry(origin).revision, 1);
  assert.equal(restarted.repo.isForceDarkDisabled(origin), true);
  assert.equal(restarted.repo.findEntry(alternate), undefined);
});

test('an unreadable settings document blocks an appearance edit without replacing the original row', async () => {
  const { repo, manager, adapter } = await open();
  const row = {
    canonical_origin: origin, profile_id: main, revision: 5, updated_at: 1,
    overrides_json: JSON.stringify({ schemaVersion: 999, overrides: { forceDarkDisabled: true } })
  };
  let available = true;
  await repo.readEntries({
    query: async () => ({
      goToNextRow() {
        const next = available;
        available = false;
        return next;
      },
      getColumnIndex: name => name, getLong: name => row[name], getString: name => row[name], close() {}
    })
  });
  const before = revision();
  assert.equal((await manager.setForceDarkDisabled(host, url, true)).status, 'invalid');
  assert.equal(repo.findUnreadableEntry(origin).reason, 'unsupported_schema');
  assert.equal((await adapter.load()).length, 0);
  assert.equal(revision(), before);
});

test('a stale writer cannot erase a newer policy, invalidate the appearance index or publish a refresh', async () => {
  const { manager, adapter } = await open();
  await manager.setForceDarkDisabled(host, origin, true);
  const stale = await open(adapter);
  await manager.setJavaScriptPolicy(host, origin, 'block');
  const before = revision();
  assert.equal((await stale.manager.setForceDarkDisabled(host, origin, false)).status, 'conflict');
  assert.equal(stale.repo.isForceDarkDisabled(url), true);
  await assert.rejects(stale.manager.resetWebOverrides(host, origin, main, true), /stale/);
  assert.equal(revision(), before);
  const { repo } = await open(adapter);
  assert.equal(repo.findEntry(origin).overrides.javaScriptEnabled, false);
  assert.equal(repo.isForceDarkDisabled(url), true);
});

test('saving and removing an exception refresh only the matching visible site without reloading', async () => {
  const { manager } = await open();
  const runtime = new SiteCustomizationRuntimeRefreshCoordinator();
  for (const disabled of [true, false]) {
    const before = revision();
    await manager.setForceDarkDisabled(host, url, disabled, other);
    assert.equal(revision(), before + 1);
    const impact = signal.getLatestImpact();
    assert.deepEqual({ ...impact }, { reason: 'web_appearance', targetOrigin: origin, profileId: other });
    const request = {
      reason: impact.reason, targetOrigin: impact.targetOrigin, targetProfileId: impact.profileId,
      pageUrl: url, currentProfileId: other, webPageVisible: true, controllerAttached: true, hasActiveController: true
    };
    for (const change of [{}, { pageUrl: alternate }, { pageUrl: 'https://sub.example.test' },
      { pageUrl: 'http://example.test' }, { currentProfileId: main }, { webPageVisible: false }]) {
      const plan = runtime.buildRefreshPlan({ ...request, ...change });
      assert.equal(plan.shouldRefreshWebAppearance, Object.keys(change).length === 0, JSON.stringify(change));
      assert.equal(plan.shouldReloadActivePage, false);
      assert.equal(plan.shouldApplyUserAgent, false);
      assert.equal(plan.shouldRefreshCurrentSitePermissions, false);
    }
    const reset = runtime.buildRefreshPlan({ ...request, reason: 'reset' });
    assert.equal(reset.shouldRefreshWebAppearance, true);
    assert.equal(reset.shouldReloadActivePage, true);
    const js = runtime.buildRefreshPlan({ ...request, reason: 'javascript' });
    assert.equal(js.shouldRefreshWebAppearance, false);
    assert.equal(js.shouldReloadActivePage, true);
  }
});
