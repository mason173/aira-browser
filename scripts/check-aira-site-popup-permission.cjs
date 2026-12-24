#!/usr/bin/env node
'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const { test } = require('node:test');
const ts = require('./lib/deveco-typescript.cjs');
const root = path.resolve(__dirname, '../AiraBrowser/entry/src/main/ets');
const modules = new Map();

function load(relative) {
  if (modules.has(relative)) return modules.get(relative);
  const filename = path.join(root, relative + '.ets');
  const code = ts.transpileModule(fs.readFileSync(filename, 'utf8'), {
    compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 }, fileName: filename
  }).outputText;
  const exports = {};
  modules.set(relative, exports);
  vm.runInNewContext(code, { exports, $r: name => name, require(name) {
    if (name === '@ohos.url') return { default: { URL: { parseURL: value => new URL(value) } } };
    if (name.startsWith('@kit.')) return {};
    if (name.endsWith('/AppRuntimeContext')) return {};
    if (name.endsWith('/BrowserThemePalettes')) return { DEFAULT_BROWSER_THEME_PALETTE_ID: 'default' };
    if (name.endsWith('/AppLanguageCatalog')) return { isSupportedAppLanguage: () => true };
    if (name.endsWith('/ReadingAppearancePreferencesRepository')) {
      return { sharedReadingAppearancePreferencesRepository: { load: async value => value } };
    }
    if (name.endsWith('/SystemPermissionService')) return { SystemPermissionService: class {} };
    if (name.endsWith('/AppResourceText')) return { resolveAppResourceText: key => key };
    if (name.endsWith('/BrowserUserAgentService')) return { BrowserUserAgentService: class {} };
    if (name.endsWith('/BrowserSitePrivacyRuleService')) return { BrowserSitePrivacyRuleService: class {} };
    if (name.endsWith('/SiteCustomizationRefreshSignal')) return { SiteCustomizationRefreshSignal: class {} };
    if (name.endsWith('/SiteDataControlService')) return { SiteDataControlService: class {} };
    if (name.endsWith('/BrowserPrivacyEffectPolicyService')) return { BrowserPrivacyEffectPolicyService: class {} };
    if (name.endsWith('/BrowserHttpsFirstNavigationService') || name.endsWith('/BrowserSslDecisionCacheRuntime')) return {};
    if (name.endsWith('/BrowserWebProtectionFeedbackSessionCoordinator')) {
      return { BrowserWebProtectionFeedbackSessionCoordinator: class {} };
    }
    if (name.endsWith('/AddressDisplayFormatter')) return { resolveCurrentSiteUrl: value => value };
    if (name.endsWith('/BrowserFingerprintPrivacyPolicyService')) return {};
    return load(path.normalize(path.join(path.dirname(relative), name)));
  } }, { filename });
  return exports;
}

const { DEFAULT_BROWSER_PROFILE_ID: profile } = load('common/models/BrowserModels');
const { SitePolicyService } = load('services/web/SitePolicyService');
const { SiteInteractionLogicService } = load('services/web/SiteInteractionLogicService');
const { PreferencesRepository } = load('data/preferences/PreferencesRepository');
const { ArkPreferencesStorageAdapter } = load('data/preferences/ArkPreferencesStorageAdapter');
const origin = 'https://sign.example';
const alternate = 'https://sign.example:8443';
const privateScope = 'session_ephemeral';

// Exercise both layers of normalization and a real JSON round trip, replacing only the Preferences store.
async function start(store = new Map()) {
  let writes = 0;
  const adapter = new ArkPreferencesStorageAdapter();
  adapter.store = {
    hasSync: key => store.has(key),
    deleteSync: key => store.delete(key),
    getSync: (key, fallback) => store.get(key) ?? fallback,
    putSync(key, value) { store.set(key, value); writes++; },
    flushSync() {}
  };
  const repository = new PreferencesRepository(adapter);
  await repository.initialize();
  const policy = new SitePolicyService(repository);
  const settings = (url, scope) => policy.getEffectiveSitePermissionSettings(url, profile, scope);
  const popup = (url, scope) => policy.getSitePermissionRule(settings(url, scope), 'popup');
  const save = (url, rule, scope) => policy.persistPermissionRuleForOrigins([url], ['popup'], rule, profile, scope);
  return { store, writes: () => writes, repository, policy, settings, popup, save };
}

test('popup exceptions persist only for the exact HTTP(S) origin and disappear on reset', async () => {
  const first = await start();
  assert.equal(first.popup(origin), 'ask');
  await first.save('https://SIGN.example:443/path?value=1', 'allow');
  const next = await start(first.store);
  assert.equal(next.popup(origin), 'allow');
  for (const url of [alternate, 'http://sign.example', 'https://sub.sign.example', 'https://example']) {
    assert.equal(next.popup(url), 'ask', url);
  }
  await next.save('file:///test', 'allow');
  assert.equal(next.repository.listSitePermissionSettings().length, 1);
  await next.save(origin, 'block');
  assert.equal((await start(first.store)).popup(origin), 'block');
  await next.save(origin, 'ask');
  assert.equal((await start(first.store)).repository.listSitePermissionSettings().length, 0);
});

test('legacy and malformed popup fields default to ask independently of clipboard', async () => {
  const first = await start();
  await first.repository.updateSitePermissionRule(origin, 'clipboard', 'allow');
  const [row] = JSON.parse(first.store.get('site_permissions'));
  delete row.popup;
  for (const item of [row, { ...row, popup: 'invalid' }]) {
    first.store.set('site_permissions', JSON.stringify([item]));
    const next = await start(first.store);
    assert.equal(next.popup(origin), 'ask');
    assert.equal(next.settings(origin).clipboard, 'allow');
    await next.save(origin, 'block');
    await next.repository.updateSitePermissionRule(origin, 'camera', 'allow');
    const restored = await start(first.store);
    assert.equal(restored.popup(origin), 'block');
    assert.equal(restored.settings(origin).clipboard, 'allow');
    assert.equal(restored.settings(origin).camera, 'allow');
    await restored.repository.clearAllSitePermissionSettings(profile);
    assert.equal((await start(first.store)).popup(origin), 'ask');
  }
});

test('private exceptions never read or write the regular rule and expire on session cleanup', async () => {
  const f = await start();
  await f.save(origin, 'allow');
  const before = f.writes();
  assert.equal(f.popup(origin, privateScope), 'ask');
  await f.save(origin, 'block', privateScope);
  await f.save(alternate, 'allow', privateScope);
  assert.equal(f.popup(origin, privateScope), 'block');
  assert.equal(f.popup(origin), 'allow');
  const snapshot = f.policy.buildSessionSitePermissionSnapshot(profile);
  assert.equal(snapshot.allowRuleCount, 1);
  assert.equal(snapshot.blockRuleCount, 1);
  f.policy.clearSessionSitePermissionSettingsForOrigins([origin], profile);
  assert.equal(f.popup(origin, privateScope), 'ask');
  assert.equal(f.popup(alternate, privateScope), 'allow');
  f.policy.clearSessionSitePermissionSettings(profile);
  assert.equal(f.popup(alternate, privateScope), 'ask');
  assert.equal(f.writes(), before);
  assert.equal((await start(f.store)).popup(origin), 'allow');
});

test('a failed write must not silently grant a popup exception', async () => {
  const f = await start();
  await f.save(origin, 'block');
  f.store.set = () => { throw new Error('store full'); };
  await assert.rejects(f.save(origin, 'allow'), /store full/);
  assert.equal(f.popup(origin), 'block');
});

test('a direct popup edit never expands to a related origin or a reusable session grant', async () => {
  const f = await start();
  await f.policy.persistPermissionRuleForOrigins([origin, alternate], ['popup'], 'allow', profile);
  assert.equal(f.popup(origin), 'allow');
  assert.equal(f.popup(alternate), 'ask');
  f.policy.setPermissionAllowedForSessionForOrigins([alternate], ['popup'], profile);
  assert.equal(f.policy.isPermissionAllowedForSession(alternate, 'popup', profile), false);
});

for (const scope of ['profile_persistent', privateScope]) {
  test(`popup-only exceptions do not freeze device defaults (${scope})`, async () => {
    const f = await start();
    const defaults = f.repository.getPreferences().sitePermissionDefaults;
    await f.repository.updateSitePermissionDefaultSettings({ ...defaults, camera: 'allow' });
    await f.save(origin, 'allow', scope);
    await f.save(alternate, 'block', scope);
    await f.policy.persistPermissionRuleForOrigins([alternate], ['camera'], 'ask', profile, scope);
    await f.repository.updateSitePermissionDefaultSettings({ ...defaults, camera: 'block' });
    const next = scope === privateScope ? f : await start(f.store);
    const rows = scope === privateScope ? next.policy.listSessionSitePermissionSettings(profile) :
      next.repository.listSitePermissionSettings(profile);
    assert.equal(rows.find(row => row.primaryOrigin === origin).camera, 'block');
    assert.equal(next.settings(origin, scope).camera, 'block');
    assert.equal(next.settings(alternate, scope).camera, 'ask');
    assert.equal(next.popup(origin, scope), 'allow');
    await next.save(origin, 'ask', scope);
    assert.equal(next.settings(origin, scope).updatedAt, 0);
    await next.save(alternate, 'ask', scope);
    assert.equal(next.settings(alternate, scope).camera, 'ask');
  });

  test(`editing a popup draft leaves related origins and unrelated permissions unchanged (${scope})`, async () => {
    const f = await start();
    const logic = new SiteInteractionLogicService();
    await f.save(alternate, 'block', scope);
    await f.policy.persistPermissionRuleForOrigins([alternate], ['camera'], 'allow', profile, scope);
    const initial = logic.buildDraftFromSettings(f.settings(origin, scope));
    const draft = logic.applyRuleToDraft(initial, 'popup', 'allow');
    assert.equal(logic.hasDraftChanged(draft, initial), true);
    assert.equal(draft.clipboard, 'ask');
    const before = f.writes();
    await f.policy.persistPermissionDraftForOrigins([origin, alternate], draft, profile, scope);
    assert.equal(f.popup(origin, scope), 'allow');
    assert.equal(f.popup(alternate, scope), 'block');
    assert.equal(f.settings(alternate, scope).camera, 'allow');
    assert.equal(f.writes() - before, scope === privateScope ? 0 : 1);
    const combined = logic.applyRuleToDraft(logic.applyRuleToDraft(draft, 'popup', 'ask'), 'clipboard', 'block');
    await f.policy.persistPermissionDraftForOrigins([origin, alternate], combined, profile, scope);
    assert.equal(f.popup(origin, scope), 'ask');
    assert.equal(f.popup(alternate, scope), 'block');
    assert.equal(f.settings(origin, scope).clipboard, 'block');
  });
}

const { SiteCapabilityCatalogService } = load('services/web/SiteCapabilityCatalogService');
const { SiteControlsCoordinator } = load('core/sitecontrols/SiteControlsCoordinator');
const { SiteControlsNavigationDecision } = load('core/sitecontrols/SiteControlsNavigationDecision');
const { SiteCustomizationManagementCoordinator } = load('core/sitecustomization/SiteCustomizationManagementCoordinator');
const { SettingsSitePermissionsCoordinator } = load('core/settings/SettingsSitePermissionsCoordinator');

test('popup has localized site-only controls, no OS permission or writable global default', async () => {
  const catalog = new SiteCapabilityCatalogService();
  const options = catalog.buildSitePermissionOptions('popup');
  assert.deepEqual(Array.from(options, x => x.value), ['ask', 'allow', 'block']);
  assert.equal(catalog.listDevicePermissionKinds().includes('popup'), false);
  assert.equal(catalog.resolvePermissionKind('popup'), 'popup');
  assert.equal(catalog.resolveSystemPermissions(['popup']).length, 0);
  for (const locale of ['base', 'zh_CN', 'zh_Hant', 'en_US']) {
    const records = JSON.parse(fs.readFileSync(path.join(root, '../resources', locale, 'element/string.json'))).string;
    const strings = new Map(records.map(row => ['app.string.' + row.name, row.value]));
    assert.ok(strings.get(catalog.getPermissionTitle('popup')));
    for (const option of options) {
      assert.ok(strings.get(option.label));
      assert.ok(strings.get(option.helperText));
    }
  }
  const f = await start();
  const controls = new SiteControlsCoordinator(f.repository);
  const defaults = new SettingsSitePermissionsCoordinator(f.repository, f.policy);
  assert.equal(controls.buildOverview(profile).defaultCapabilities.some(x => x.id === 'popup'), false);
  assert.equal(controls.buildCapabilityDefaultState('popup').isEnabled, false);
  assert.equal(defaults.buildDefaultPageState('popup').options.length, 0);
  await assert.rejects(defaults.updateDefaultRule('popup', 'allow', {}), /not allowed/);
  assert.equal(f.popup(origin), 'ask');
});

test('site controls list, settings detail and reset respect the exact origin and private session', async () => {
  const f = await start();
  const host = new URL(origin).hostname;
  const controls = new SiteControlsCoordinator(f.repository);
  const coordinator = new SiteCustomizationManagementCoordinator(f.repository, {}, { listSiteRules: () => [] }, f.policy, {
    findEntry() {}, findUnreadableEntry() {}, listEntries: () => [], listUnreadableEntries: () => []
  });
  const detail = scope => coordinator.buildDetailState(host, origin, profile, scope);
  const popupGroup = scope => detail(scope).permissionGroups.find(x => x.kind === 'popup');
  const navigation = new SiteControlsNavigationDecision().resolveSiteTarget('popup', '');
  assert.equal(navigation.kind, 'site_permission');
  assert.equal(navigation.permissionKind, 'popup');
  await coordinator.updatePermissionRule(host, origin, 'popup', 'allow', profile);
  await coordinator.updatePermissionRule(host, alternate, 'clipboard', 'block', profile);
  const normal = controls.buildListState(profile, '', 'popup');
  assert.equal(normal.filterOptions.find(x => x.id === 'popup').count, 1);
  assert.deepEqual(Array.from(normal.rows, x => x.origin), [origin]);
  assert.equal(normal.rows[0].value, 'app.string.settings_site_popup_rule_allow');
  assert.equal(popupGroup().selectedRule, 'allow');
  assert.equal(popupGroup(privateScope).selectedRule, 'ask');
  assert.equal(detail(privateScope).summary.includes('popup_rule_allow'), false);
  assert.equal(detail(privateScope).resetEnabled, false);
  const before = f.writes();
  await coordinator.updatePermissionRule(host, origin, 'popup', 'block', profile, 'profile_persistent', 'private');
  const sessionRows = f.policy.listSessionSitePermissionSettings(profile);
  const session = controls.buildListState(profile, '', 'popup', sessionRows);
  assert.deepEqual(Array.from(session.rows, x => x.origin), [origin]);
  assert.equal(session.rows[0].value, 'app.string.settings_site_popup_rule_block');
  assert.equal(coordinator.buildListState(profile, '', sessionRows).rows.length, 1);
  assert.equal(popupGroup(privateScope).selectedRule, 'block');
  assert.equal(detail(privateScope).resetEnabled, true);
  await coordinator.resetSiteCustomizations(host, origin, profile, privateScope);
  assert.equal(popupGroup(privateScope).selectedRule, 'ask');
  assert.equal(popupGroup().selectedRule, 'allow');
  assert.equal(f.writes(), before);
  await coordinator.updatePermissionRule(host, origin, 'popup', 'ask', profile);
  assert.equal(controls.buildListState(profile, '', 'popup').rows.length, 0);
  assert.equal(f.settings(alternate).clipboard, 'block');
});

test('current-site sheet keeps popup drafts separate from clipboard and saves to the active session', async () => {
  const { BrowserSiteControlsRuntimeCoordinator } = load('core/browser/BrowserSiteControlsRuntimeCoordinator');
  const f = await start();
  const context = { currentUrl: origin, profileId: profile, dataScope: privateScope };
  const messages = [];
  const runtime = new BrowserSiteControlsRuntimeCoordinator({}, {}, {}, f.policy, new SiteInteractionLogicService(),
    {}, { reloadActive() {} }, { presentMessage: kind => messages.push(kind) });
  runtime.resolveApplicationContext = () => context;
  runtime.publishApplicationSnapshot = () => {};
  runtime.bindPageToolsSurface({ dismiss() {} });
  runtime.prepareOpenSession('overview', context);
  runtime.handleUserAction('open_permission', 'popup');
  runtime.handleUserAction('change_permission', 'popup', 'allow');
  const staged = runtime.copySessionState();
  assert.equal(staged.mode, 'permission_popup');
  assert.equal(staged.permissionDraft.popup, 'allow');
  assert.equal(staged.permissionDraft.clipboard, 'ask');
  assert.equal(staged.savedPermissionDraft.popup, 'ask');
  runtime.closeSession(true);
  assert.equal(runtime.copySessionState().permissionDraft.popup, 'ask');
  runtime.handleUserAction('change_permission', 'popup', 'block');
  await runtime.saveApplicationPermissionDraft();
  assert.deepEqual(messages, ['toast']);
  assert.equal(runtime.copySessionState().savedPermissionDraft.popup, 'block');
  assert.equal(f.popup(origin, privateScope), 'block');
  assert.equal(f.popup(origin), 'ask');
});

for (const scope of ['profile_persistent', privateScope]) {
  test(`popup edits preserve an independent camera block even when defaults match (${scope})`, async () => {
    const f = await start();
    const defaults = f.repository.getPreferences().sitePermissionDefaults;
    await f.policy.persistPermissionRuleForOrigins([origin, alternate], ['camera'], 'block', profile, scope);
    await f.save(alternate, 'allow', scope);
    await f.repository.updateSitePermissionDefaultSettings({ ...defaults, camera: 'block' });
    await f.save(origin, 'allow', scope);
    await f.save(alternate, 'ask', scope);
    await f.repository.updateSitePermissionDefaultSettings({ ...defaults, camera: 'allow' });
    const next = scope === privateScope ? f : await start(f.store);
    assert.equal(next.settings(origin, scope).camera, 'block');
    assert.equal(next.settings(alternate, scope).camera, 'block');
    assert.equal(next.popup(origin, scope), 'allow');
    assert.equal(next.popup(alternate, scope), 'ask');
  });
}

test('a failed flush restores the original Preferences cache, even on the first popup write', async () => {
  for (const previous of ['ask', 'block']) {
    const f = await start();
    if (previous === 'block') await f.save(origin, previous);
    const oldValue = f.store.get('site_permissions');
    f.repository.storageAdapter.store.flushSync = () => { throw new Error('flush failure'); };
    await assert.rejects(f.save(origin, 'allow'), /flush failure/);
    assert.equal(f.store.get('site_permissions'), oldValue);
    assert.equal(f.popup(origin), previous);
    assert.equal((await start(f.store)).popup(origin), previous);
  }
});
