'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { test } = require('node:test');
const vm = require('node:vm');
const ts = require('./lib/deveco-typescript.cjs');

const root = path.resolve(__dirname, '../AiraBrowser/entry/src/main');
const limitCode = 1006620004;
const existsCode = 1006620003;
const compiled = new Map();

function load(name, dependencies) {
  if (!compiled.has(name)) {
    const filename = path.join(root, 'ets', name + '.ets');
    const { outputText } = ts.transpileModule(fs.readFileSync(filename, 'utf8'), {
      compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2021 }
    });
    compiled.set(name, new vm.Script(outputText, { filename }));
  }
  const exports = {};
  compiled.get(name).runInNewContext({ exports, require: () => dependencies, $r: (name, ...args) => ({ name, args }) });
  Object.assign(dependencies, exports);
}

// Exercise the installation flow and repository. Only the platform and icon I/O are simulated.
function setup(check, request = async () => {}) {
  const requests = [];
  const stored = new Map();
  const deps = {
    AppRuntimeContext: { hasApplicationContext: () => true, getApplicationContext: () => ({}) },
    preferences: { getPreferences: async () => ({
      get: async (key, fallback) => stored.get(key) ?? fallback,
      put: async (key, value) => { stored.set(key, value); },
      flush: async () => {}
    }) },
    productViewManager: {
      checkPinShortcutPermitted: check,
      requestNewPinShortcut: async (context, tid) => { requests.push(tid); await request(tid); }
    },
    SiteIconService: class {},
    WebAppInstallIconRuleService: class {}
  };
  for (const file of ['data/webapps/WebAppInstallModels', 'data/webapps/WebAppInstallRepository',
    'services/shortcuts/DesktopShortcutService', 'core/webapps/WebAppSettingsViewModel']) load(file, deps);
  const repository = new deps.WebAppInstallRepository();
  const service = new deps.DesktopShortcutService(repository, { prepare: async (source, dest) => dest });
  const context = { filesDir: '/test' };
  const add = (id, metadata = {}) => service.addWebPageShortcut(context, {
    url: 'https://site' + id + '.test/', title: 'Site ' + id, preparedIconPath: '/test/source.png',
    bundleName: 'org.aira.browser', moduleName: 'entry', abilityName: 'EntryAbility', ...metadata
  });
  return { add, requests, repository, view: new deps.WebAppSettingsViewModel() };
}

for (const limit of [2, 5, 10]) {
  test('accepts every shortcut the platform permits up to ' + limit + ' and rolls back the next one', async () => {
    const s = setup(async (_, id) => s.requests.length < limit
      ? { code: 0, tid: id, limit } : { code: limitCode, limit });
    for (let i = 1; i <= limit; i++) assert.equal((await s.add(i)).ok, true);
    const result = await s.add(limit + 1);
    assert.equal(result.ok, false);
    assert.equal(result.code, limitCode);
    assert.equal(result.message.name, 'app.string.settings_desktop_shortcut_limit_count');
    assert.equal(result.message.args[0], limit);
    assert.equal(s.requests.length, limit);
    const records = await s.repository.getAll();
    assert.equal(records.length, limit);
    assert.equal(s.view.buildListState(records, s.requests, true).items.length, limit);
    assert.ok(records.every(r => r.installState === 'installed'));
  });
}

test('a rejected check cannot open a confirmation even when it includes a transaction ID', async () => {
  const s = setup(async () => ({ code: limitCode, tid: 'unused', limit: -1 }));
  const result = await s.add(1);
  assert.equal(result.ok, false);
  assert.equal(result.message.name, 'app.string.settings_desktop_shortcut_limit');
  assert.equal(s.requests.length, 0);
  assert.equal((await s.repository.getAll()).length, 0);
});

for (const step of ['check', 'request']) {
  test('quota error thrown during ' + step + ' preserves previously pinned entries', async () => {
    const fail = async () => { throw { code: limitCode }; };
    const s = setup(step === 'check' ? fail : async () => ({ code: 0, tid: 'valid' }), fail);
    const url = 'https://site1.test/';
    const first = await s.repository.upsert({ shortcutId: 'first', title: 'Site 1', launchUrl: url,
      currentUrl: url, iconPath: 'icon', origin: 'https://site1.test' });
    const result = await s.add(2);
    assert.equal(result.message.name, 'app.string.settings_desktop_shortcut_limit');
    assert.equal((await s.repository.getAll()).length, 1);
    assert.deepEqual(await s.repository.findByShortcutId('first'), first);
  });
}

test('an existing shortcut stays installed without a new pin request', async () => {
  const s = setup(async () => ({ code: existsCode }));
  const result = await s.add(1);
  assert.equal(result.ok, true);
  assert.equal(result.record.installState, 'installed');
  assert.equal(s.requests.length, 0);
});

const emptyMetadata = { scope: '', manifestUrl: '', display: '', themeColor: '', backgroundColor: '' };

test('reinstalling the original URL keeps the edited shortcut and its icon separate', async () => {
  const s = setup(async (_, id, want) => {
    assert.equal(want.parameters['aira.shortcutId'], id);
    return s.requests.includes(id) ? { code: existsCode } : { code: 0, tid: id };
  });
  const first = (await s.add(1)).record;
  const edited = await s.repository.updateLaunchUrl(first.shortcutId, first.launchUrl, {
    launchUrl: 'https://site2.test/', origin: 'https://site2.test', ...emptyMetadata
  });
  assert.equal(edited.shortcutId, first.shortcutId);
  const second = (await s.add(1)).record;
  assert.notEqual(second.shortcutId, first.shortcutId);
  assert.notEqual(second.iconPath, first.iconPath);
  await s.repository.refresh();
  assert.deepEqual(await s.repository.findByShortcutId(first.shortcutId), edited);
  assert.equal((await s.add(2)).shortcutId, first.shortcutId);
  assert.equal((await s.add(1)).shortcutId, second.shortcutId);
  assert.equal(s.requests.length, 2);
  assert.equal((await s.repository.getAll()).length, 2);
});

test('empty metadata on reinstall clears obsolete manifest fields', async () => {
  const s = setup(async (_, id) => s.requests.includes(id) ? { code: existsCode } : { code: 0, tid: id });
  const first = await s.add(1, { scope: 'https://site1.test/', manifestUrl: 'https://site1.test/app.json',
    display: 'standalone', themeColor: '#123456', backgroundColor: '#654321' });
  const updated = await s.add(1, emptyMetadata);
  assert.equal(updated.shortcutId, first.shortcutId);
  for (const key of Object.keys(emptyMetadata)) assert.equal(updated.record[key], '', key);
});

test('a quota change before confirmation uses the limit supplied by this check', async () => {
  const s = setup(async () => ({ code: 0, tid: 'valid', limit: 5 }), async () => { throw { code: limitCode }; });
  const result = await s.add(1);
  assert.equal(result.message.name, 'app.string.settings_desktop_shortcut_limit_count');
  assert.equal(result.message.args[0], 5);
  assert.equal((await s.repository.getAll()).length, 0);
});

test('declining the pin dialog never reports a quota failure or leaves a pending entry', async () => {
  const s = setup(async () => ({ code: 0, tid: 'valid', limit: 10 }), async () => { throw { code: 1006620007 }; });
  const result = await s.add(1);
  assert.equal(result.message.name, 'app.string.settings_desktop_shortcut_cancelled');
  assert.equal((await s.repository.getAll()).length, 0);
});

test('a missing transaction ID is not a quota failure', async () => {
  const s = setup(async () => ({ code: 0, limit: 2 }));
  assert.equal((await s.add(1)).message.name, 'app.string.settings_desktop_shortcut_unavailable');
  assert.equal(s.requests.length, 0);
  assert.equal((await s.repository.getAll()).length, 0);
});

test('an unclassified service error cannot install a pending shortcut', async () => {
  const s = setup(async () => { throw new Error('service unavailable'); });
  assert.equal((await s.add(1)).message.name, 'app.string.settings_web_app_install_failed');
  assert.equal(s.requests.length, 0);
  assert.equal((await s.repository.getAll()).length, 0);
});

test('settings and errors do not assume one quota for all platforms', () => {
  for (const locale of ['base', 'zh_CN', 'zh_Hant', 'en_US']) {
    const strings = JSON.parse(fs.readFileSync(path.join(root, 'resources', locale, 'element/string.json'), 'utf8')).string;
    const value = name => strings.find(s => s.name === name).value;
    assert.doesNotMatch(value('settings_web_apps_limit_note'), /\d/, locale);
    assert.doesNotMatch(value('settings_desktop_shortcut_limit'), /\d/, locale);
    assert.match(value('settings_desktop_shortcut_limit_count'), /%1\$d/, locale);
  }
});
