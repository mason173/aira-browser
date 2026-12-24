'use strict';
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { test } = require('node:test');
const { domainToASCII } = require('node:url');
const vm = require('node:vm');
const ts = require('./lib/deveco-typescript.cjs');

const root = path.resolve(__dirname, '../AiraBrowser/entry/src/main/ets');
const tick = () => new Promise(resolve => setImmediate(resolve));
const compiled = new Map();
function fixture() {
  let persisted = '{}';
  const store = {
    get: async () => persisted, put: async (_, value) => { store.pending = value; },
    flush: async () => {
      if (store.fail) throw new Error('simulated failure');
      persisted = store.pending;
    }
  };
  const sync = { sync: async () => ({ generation: 1 }), observe: () => 'key', unobserve() {} };
  const deps = {
    connection: { getDnsAscii: domainToASCII, ConversionProcess: {} },
    url: { URL: { parseURL: text => new URL(text) } },
    AppRuntimeContext: { hasApplicationContext: () => true, getApplicationContext: () => ({}) },
    preferences: { getPreferences: async () => store },
    sharedWebAppDesktopInstallSyncService: sync,
    resolveAppResourceText: name => name,
    SiteCustomizationManagementViewModel: class { buildDetailState(state) { return state; } },
    SiteCapabilityCatalogService: class {
      getPermissionTitle(kind) { return kind; }
      buildDefaultPermissionOptions() { return []; }
    }
  };
  for (const name of ['common/utils/InternationalDomainSuffixes', 'common/utils/UrlUtils',
    'data/webapps/WebAppInstallModels', 'data/webapps/WebAppInstallRepository',
    'core/webapps/WebAppScopeService', 'core/webapps/WebAppLaunchAddress',
    'core/webapps/WebAppSettingsViewModel', 'core/webapps/WebAppSettingsSessionCoordinator',
    'core/webapps/WebAppInstallCoordinator']) {
    if (!compiled.has(name)) {
      const filename = path.join(root, name + '.ets');
      const { outputText } = ts.transpileModule(fs.readFileSync(filename, 'utf8'), {
        compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2021 }
      });
      compiled.set(name, new vm.Script(outputText, { filename }));
    }
    const exports = {};
    compiled.get(name).runInNewContext({ exports, require: () => deps, $r: name => name });
    Object.assign(deps, exports);
  }
  return { ...deps, store, repository: new deps.WebAppInstallRepository() };
}

const old = 'https://site.test/app/start?ref=1#home';
const next = 'https://new.test:9443/path?view=recent#top';
const initial = {
  shortcutId: 'pin', title: 'Custom name', iconPath: '/app/icon.png',
  launchUrl: old, currentUrl: 'https://site.test/app/last', origin: 'https://site.test',
  manifestUrl: 'https://site.test/manifest.json', scope: 'https://site.test/app/',
  display: 'standalone', themeColor: '#abcdef', backgroundColor: '#ffffff',
  settings: { defaultFullscreen: true }
};

test('addresses use browser normalization and preserve query, fragment, local addresses and ports', () => {
  const { parseWebAppLaunchAddress: parse } = fixture();
  assert.equal(parse('  SITE.test/a%20b?signature=Ab%2F&x=1#/route  ').launchUrl,
    'https://site.test/a%20b?signature=Ab%2F&x=1#/route');
  assert.equal(parse('http://[::1]:8123/p').origin, 'http://[::1]:8123');
  assert.equal(parse('localhost:8080/app').launchUrl, 'http://localhost:8080/app');
  assert.equal(parse('https://例子.中国/主页').launchUrl, 'https://xn--fsqu00a.xn--fiqs8s/主页');
  assert.equal(parse(next).launchUrl, next);
});

test('reject non-web protocols, missing hosts, credentials, malformed authorities and search text', () => {
  const { parseWebAppLaunchAddress: parse } = fixture();
  for (const value of ['', '    ', 'abc def', 'https://', 'https:///site.test', 'https://#',
    'https://name:password@site.test/', 'https://user@site.test', 'https://site.test:65536/',
    'https://site.test:abc', 'https://site..test', 'http://site.test/has space',
    'https://site.test\\other', 'javascript:alert(1)', 'data:text/html,test', 'file:///path', 'ftp://site.test']) {
    assert.equal(parse(value), undefined, value);
  }
});

test('only addresses within the original app scope can retain the manifest', () => {
  const f = fixture();
  const target = value => f.resolveWebAppLaunchTarget(initial, f.parseWebAppLaunchAddress(value));
  assert.equal(target('https://site.test/app/other#x').manifestUrl, initial.manifestUrl);
  for (const value of ['https://site.test/different', 'http://site.test/app/start', next]) {
    for (const key of ['manifestUrl', 'scope', 'display', 'themeColor', 'backgroundColor']) {
      assert.equal(target(value)[key], '', key);
    }
  }
});

async function settings() {
  const f = fixture();
  const original = await f.repository.upsert(initial);
  const session = new f.WebAppSettingsSessionCoordinator(f.repository, {
    buildDetailState: (host, origin) => ({ host, origin })
  }, {});
  session.activate(new f.WebAppSettingsSessionEntry('web_app_detail', 'pin'));
  await tick();
  const edit = (value, id = 'pin', expected = old) =>
    session.action({ kind: 'set_launch_url', shortcutId: id, expectedLaunchUrl: expected, launchUrl: value });
  return { ...f, original, session, edit };
}

test('edit the configured address, reset resume, refresh site rules and preserve app identity across reload', async () => {
  const { session, repository, original, edit } = await settings();
  assert.equal(session.snapshot().detailState.launchUrl, old);
  assert.equal((await edit(next)).changed, true);
  const state = session.snapshot();
  assert.equal(state.detailState.launchUrl, next);
  assert.equal(state.siteState.host, 'new.test');
  assert.equal(state.siteState.origin, 'https://new.test:9443');
  assert.equal(state.siteRenderVersion, 1);
  assert.equal(await repository.updateCurrentUrl('pin', initial.currentUrl, old), undefined);
  const [record] = await repository.refresh();
  assert.equal(record.launchUrl, next);
  assert.equal(record.currentUrl, next);
  assert.equal(record.origin, 'https://new.test:9443');
  for (const key of ['manifestUrl', 'scope', 'display', 'themeColor', 'backgroundColor']) assert.equal(record[key], '');
  for (const key of ['shortcutId', 'title', 'iconPath', 'createdAt', 'installState']) assert.equal(record[key], original[key]);
  assert.equal(record.settings.defaultFullscreen, true);
  assert.equal((await repository.updateCurrentUrl('pin', next + '2', next, record.launchRevision)).launchUrl, next);
});

test('invalid or stale drafts never overwrite another entry, and failed saves are retryable', async () => {
  const { edit, store, repository, session } = await settings();
  assert.equal((await edit('javascript:void(0)')).changed, false);
  assert.equal((await edit(old)).changed, false);
  assert.equal((await edit(next, 'other')).changed, false);
  assert.equal((await edit(next, 'pin', 'https://stale.test')).changed, false);
  store.fail = true;
  assert.equal((await edit(next)).changed, false);
  assert.equal(session.snapshot().operationBusy, false);
  assert.equal(session.snapshot().status, 'ready');
  assert.equal((await repository.findByShortcutId('pin')).launchUrl, old);
  store.fail = false;
  assert.equal((await edit(next)).changed, true);
  assert.equal((await edit('https://stale.test')).changed, false);
});

test('two pinned icons remain editable independently even if their addresses or manifest coincide', async () => {
  const f = fixture();
  await f.repository.upsert(initial);
  await f.repository.upsert({ ...initial, shortcutId: 'other' });
  const view = new f.WebAppSettingsViewModel();
  assert.equal(view.buildListState(await f.repository.getAll()).items.length, 2);
});

async function install() {
  const f = fixture();
  const requests = [];
  const controller = new f.WebAppInstallCoordinator({ recordUsage: async () => {} },
    { ensureAccess: async () => true }, {}, {
      captureSnapshot: () => ({ url: 'https://site.test/reading', title: 'Title',
        entitlementContext: {}, context: { abilityInfo: {} } }),
      publishDialogSnapshot() {}, showToast() {}, openDialog() {}
    }, { buildDraftForCurrentPageFromLifecyclePort: async () => ({ ...initial, defaultTitle: 'App' }) },
    { prepareWebPageShortcutIcon: async () => '', addWebPageShortcut: async (_, value) => {
      requests.push(value); return { ok: true };
    } }, { discard: async () => {}, pickAndPrepare: async () => ({ filePath: 'custom', previewUri: 'preview' }) },
    f.repository);
  await controller.begin();
  return { controller, requests, act: action => controller.handleDialogAction(action) };
}

test('install dialog preserves the edited URL through title and icon updates, and confirms only once', async () => {
  const { controller, requests, act } = await install();
  const state = () => controller.getDialogSnapshot();
  assert.equal(state().initialUrl, old);
  act({ type: 'update_url', url: 'file:///invalid' });
  act({ type: 'confirm' });
  assert.equal(requests.length, 0);
  act({ type: 'select_icon' });
  act({ type: 'update_url', url: next });
  act({ type: 'update_title', title: 'Edited' });
  act({ type: 'confirm' });
  assert.equal(requests.length, 0);
  await tick();
  assert.equal(state().url, next);
  assert.equal(state().initialUrl, old);
  act({ type: 'confirm' });
  act({ type: 'confirm' });
  await tick();
  assert.equal(requests.length, 1);
  const [result] = requests;
  assert.equal(result.title, 'Edited');
  assert.equal(result.customIconPath, 'custom');
  assert.equal(result.url, next);
  assert.equal(result.currentUrl, next);
  assert.equal(result.origin, 'https://new.test:9443');
  assert.equal(result.manifestUrl, '');
  assert.equal(result.scope, '');
});

test('dismiss discards the draft and reopen restores the manifest start URL', async () => {
  const { controller, requests, act } = await install();
  act({ type: 'update_url', url: next });
  await controller.handleDialogDismissed();
  act({ type: 'confirm' });
  assert.equal(requests.length, 0);
  await controller.begin();
  assert.equal(controller.getDialogSnapshot().url, old);
  act({ type: 'confirm' });
  assert.equal(requests[0].url, old);
  assert.equal(requests[0].manifestUrl, initial.manifestUrl);
});

test('changing back to a previous address invalidates its old resume callbacks across reloads', async () => {
  const { edit, repository } = await settings();
  assert.equal((await edit(next)).changed, true);
  assert.equal((await edit(old, 'pin', next)).changed, true);
  await repository.updateSettings('pin', { defaultFullscreen: false });
  const [record] = await repository.refresh();
  assert.equal(record.launchRevision, 2);
  assert.equal(await repository.updateCurrentUrl('pin', initial.currentUrl, old, 0), undefined);
  assert.equal((await repository.findByShortcutId('pin')).currentUrl, old);
});

// Exercise the actual callbacks shared by the action button and keyboard submission.
function dialogMethods(file, start, end, fields) {
  const source = fs.readFileSync(path.join(root, 'app/components', file + '.ets'), 'utf8');
  const first = source.indexOf(start);
  const last = source.indexOf(end, first);
  assert.ok(first >= 0 && last > first);
  const code = ts.transpileModule('class Dialog {\n' + source.slice(first, last) + '\n}\nnew Dialog()', {
    compilerOptions: { target: ts.ScriptTarget.ES2021 }
  }).outputText;
  const dialog = vm.runInNewContext(code, { parseWebAppLaunchAddress: fixture().parseWebAppLaunchAddress });
  return Object.assign(dialog, fields);
}

test('edit dialog disables unchanged input, retains failed drafts and closes only on a successful save', async () => {
  let closes = 0;
  let saves = 0;
  const initialUrl = 'https://SITE.test:443/app/start';
  const dialog = dialogMethods('webapps/WebAppAddressEditor', '  private canSave()', '\n}', {
    initialUrl, shortcutId: 'pin', draft: initialUrl, saving: false,
    controller: { close() { closes++; } },
    onSave: async () => { saves++; return saves === 2; }
  });
  assert.equal(dialog.canSave(), false);
  dialog.draft = 'https://';
  await dialog.save();
  assert.equal(saves, 0);
  dialog.draft = next;
  await Promise.all([dialog.save(), dialog.save()]);
  assert.equal(saves, 1);
  assert.equal(closes, 0);
  assert.equal(dialog.saveFailed, true);
  assert.equal(dialog.draft, next);
  assert.equal(dialog.saving, false);
  await dialog.save();
  assert.equal(closes, 1);
});

test('keyboard submit cannot dismiss the install form while invalid or processing an icon', () => {
  const actions = [];
  const dialog = dialogMethods('browser/BrowserShellDialogs', '  private canInstall()', '\n}', {
    snapshot: { urlValid: false, iconProcessing: false },
    controller: { close() { actions.push('close'); } },
    onAction: action => actions.push(action.type)
  });
  dialog.submit();
  dialog.snapshot.urlValid = true;
  dialog.snapshot.iconProcessing = true;
  dialog.submit();
  assert.deepEqual(actions, []);
  dialog.snapshot.iconProcessing = false;
  dialog.submit();
  assert.deepEqual(actions, ['confirm', 'close']);
});

test('install feedback follows the edited URL and both restore actions keep the other fields', async () => {
  const { controller, requests, act } = await install();
  const state = () => controller.getDialogSnapshot();
  assert.equal(state().urlValid, true);
  assert.equal(state().urlNotice, '');
  act({ type: 'update_title', title: 'Preview' });
  act({ type: 'update_url', url: 'https://' });
  assert.equal(state().urlValid, false);
  assert.equal(state().urlNotice, 'app.string.settings_web_app_url_invalid');
  act({ type: 'update_url', url: next });
  act({ type: 'select_icon' });
  await tick();
  assert.equal(state().urlNotice, 'app.string.settings_web_app_url_site');
  assert.equal(state().iconCustomized, true);
  act({ type: 'update_url', url: state().initialUrl });
  assert.equal(state().urlNotice, '');
  assert.equal(state().iconCustomized, true);
  act({ type: 'restore_default_icon' });
  assert.equal(state().iconCustomized, false);
  assert.equal(state().title, 'Preview');
  assert.equal(state().url, old);
  act({ type: 'dismiss' });
  act({ type: 'confirm' });
  assert.equal(requests.length, 0);
  await controller.begin();
  assert.equal(state().title, 'App');
  assert.equal(state().url, old);
});
