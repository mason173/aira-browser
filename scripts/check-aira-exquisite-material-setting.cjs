#!/usr/bin/env node
'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const { test } = require('node:test');
const ts = require('./lib/deveco-typescript.cjs');
const root = path.resolve(__dirname, '../AiraBrowser/entry/src/main/ets');
const preference = 'forceExquisiteMaterial';
const rowId = 'force_exquisite_material';
const action = 'toggle_' + rowId;
const levels = { EXQUISITE: 0, GENTLE: 1, SMOOTH: 2 };
const devices = [
  { name: 'GENTLE', level: levels.GENTLE, immersive: true, eligible: true },
  { name: 'SMOOTH', level: levels.SMOOTH, immersive: true, eligible: true },
  { name: 'already EXQUISITE', level: levels.EXQUISITE, immersive: true, eligible: false },
  { name: 'unknown level', level: 99, immersive: true, eligible: false },
  { name: 'level query failed', level: undefined, immersive: true, eligible: false },
  { name: 'GENTLE without IMMERSIVE', level: levels.GENTLE, immersive: false, eligible: false },
  { name: 'SMOOTH without IMMERSIVE', level: levels.SMOOTH, immersive: false, eligible: false },
  { name: 'HDS query failed', level: levels.GENTLE, immersive: undefined, eligible: false }
];

// The search directory can be built when its module loads. Give each device its own cache.
function device({ level, immersive }, storage = new Map()) {
  const cache = new Map();
  const AppStorage = { setOrCreate: (key, value) => storage.set(key, value) };
  const uiMaterial = {
    MaterialLevel: levels,
    getGlobalMaterialLevel() {
      if (level === undefined) throw new Error('level query failed');
      return level;
    }
  };
  const hdsMaterial = {
    MaterialType: { NONE: 0, ADAPTIVE: 100, IMMERSIVE: 101 },
    MaterialLevel: { EXQUISITE: 0, GENTLE: 1, SMOOTH: 2, ADAPTIVE: 10 },
    getSystemMaterialTypes() {
      if (immersive === undefined) throw new Error('capability query failed');
      return immersive ? [100, 101] : [100];
    }
  };
  return function load(relative) {
    if (cache.has(relative)) return cache.get(relative);
    const exports = {};
    cache.set(relative, exports);
    const source = fs.readFileSync(path.join(root, relative + '.ets'), 'utf8');
    const { outputText } = ts.transpileModule(source, {
      compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 }
    });
    vm.runInNewContext(outputText, { exports, AppStorage, $r: id => id, Color: { Transparent: 0 }, require(id) {
      if (id === '@kit.ArkUI') return { uiMaterial };
      if (id === '@kit.UIDesignKit') return { hdsMaterial };
      if (id === '@kit.PerformanceAnalysisKit') return { hilog: { info() {}, warn() {}, error() {} } };
      if (id === '@ohos.url') return { default: { URL } };
      if (id === '@kit.ArkData' || id.endsWith('/AppRuntimeContext')) return {};
      assert.ok(id.startsWith('.'), `Unexpected platform import: ${id}`);
      return load(path.posix.normalize(path.posix.join(path.posix.dirname(relative), id)));
    } }, { filename: relative });
    return exports;
  };
}

const load = device(devices[0]);
const { PreferencesRepository, DEFAULT_BROWSER_EXPERIMENT_SETTINGS: defaults } =
  load('data/preferences/PreferencesRepository');
const { ArkPreferencesStorageAdapter } = load('data/preferences/ArkPreferencesStorageAdapter');
const { SettingsDetailActionResolver } = load('core/settings/SettingsDetailActionResolver');

test('restored opt-ins apply only to upgradable devices and opting out restores ADAPTIVE', () => {
  const restored = new ArkPreferencesStorageAdapter().parseExperimentSettings('{"forceExquisiteToolbarMaterial":true}');
  assert.equal(restored[preference], true);
  for (const spec of devices) {
    const storage = new Map();
    const policy = device(spec, storage)('core/theme/BrowserMaterialPolicy');
    assert.equal(policy.canUpgradeToExquisiteMaterial(), spec.eligible, spec.name);
    for (const requested of [undefined, restored[preference], false]) {
      policy.syncBrowserMaterialPreference(requested);
      const effective = storage.get(policy.BROWSER_EXQUISITE_MATERIAL_KEY);
      assert.equal(effective, requested === true && spec.eligible, spec.name);
      const effect = policy.resolveHdsMaterialEffect(effective);
      assert.equal(effect.materialType, effective ? 101 : 100);
      assert.equal(effect.materialLevel, effective ? 0 : 10);
    }
  }
});

test('floating materials use actual control widths and retain thermal control', () => {
  const { buildExquisiteFloatingStyle } = load('core/theme/BrowserMaterialPolicy');
  for (const width of [0, 48, 136, 248, 412, 600]) {
    const style = buildExquisiteFloatingStyle(width);
    assert.equal(style.systemMaterialEffect.materialType, 101);
    assert.equal(style.systemMaterialEffect.materialLevel, 0);
    assert.equal(style.thermoCtrl, true);
    assert.equal(style.gradientMask.maskColor, 0);
    assert.equal(style.barBottomMargin, 0);
    assert.equal(style.barSideMargin, 0);
    for (const key of ['smallWidth', 'mediumWidth', 'largeWidth']) {
      assert.equal(style.barWidth[key], Math.max(1, width));
    }
  }
});

test('exquisite material requires explicit opt-in on new installations', () => {
  const repository = new PreferencesRepository();
  const adapter = new ArkPreferencesStorageAdapter();
  assert.equal(defaults[preference], false);
  for (const value of [undefined, null, false, 'true', 1, true]) {
    const settings = { ...defaults, [preference]: value };
    assert.equal(repository.normalizeExperimentSettings(settings)[preference], value === true);
    assert.equal(adapter.parseExperimentSettings(JSON.stringify(settings))[preference], value === true);
  }
});

test('version 1000684 toolbar opt-in migrates only when no app-wide setting exists', () => {
  const adapter = new ArkPreferencesStorageAdapter();
  const repository = new PreferencesRepository();
  for (const legacy of [undefined, null, false, 'true', 1, true]) {
    for (const current of [undefined, null, false, 'true', 1, true]) {
      const settings = { forceExquisiteToolbarMaterial: legacy, [preference]: current };
      const raw = JSON.stringify(settings);
      for (const parsed of [adapter.parseExperimentSettings(raw), repository.normalizeExperimentSettings(settings)]) {
        assert.equal(parsed[preference], (current === undefined ? legacy : current) === true, raw);
        assert.equal(Object.hasOwn(parsed, 'forceExquisiteToolbarMaterial'), false);
      }
    }
  }
});

test('the switch persists, notifies live observers and survives unrelated lab changes', async () => {
  const values = new Map();
  const store = { getSync: (key, fallback) => values.get(key) ?? fallback,
    putSync: (key, value) => values.set(key, value), flushSync() {} };
  const adapter = new ArkPreferencesStorageAdapter();
  adapter.store = store;
  const repository = new PreferencesRepository(adapter);
  const resolver = new SettingsDetailActionResolver();
  const { SettingsDetailViewModel } = load('core/settings/SettingsDetailViewModel');
  const model = new SettingsDetailViewModel();
  const { localizeExperimentUpdateToast } = load('core/settings/SettingsExperimentsCopy');
  const updates = [];
  repository.subscribe((prefs, scope) => {
    if (scope === 'experiments') updates.push(prefs.experiments[preference]);
  });
  async function toggle(id, enabled) {
    const next = resolver.buildExperimentSettingsForAction(id, enabled, repository.getPreferences().experiments);
    assert.ok(next, id);
    await repository.updateExperimentSettings(next);
    const reopened = new ArkPreferencesStorageAdapter();
    reopened.store = store;
    return reopened.readExperimentSettings(defaults);
  }
  const enabled = await toggle(action, true);
  assert.equal(enabled[preference], true);
  assert.equal(localizeExperimentUpdateToast(model.buildExperimentUpdateToast(defaults, enabled)),
    'app.string.settings_experiments_toast_exquisite_on');
  const zoom = await toggle('toggle_force_enable_web_zoom', true);
  assert.equal(zoom[preference], true);
  assert.equal(zoom.forceEnableWebZoom, true);
  const disabled = await toggle(action, false);
  assert.equal(disabled[preference], false);
  assert.equal(disabled.forceEnableWebZoom, true);
  assert.equal(localizeExperimentUpdateToast(model.buildExperimentUpdateToast(zoom, disabled)),
    'app.string.settings_experiments_toast_exquisite_off');
  assert.deepEqual(updates, [true, true, false]);
});

for (const spec of devices) {
  test(`Labs and search agree on app-wide material availability (${spec.name})`, () => {
    const modules = device(spec);
    const { SettingsDetailViewModel } = modules('core/settings/SettingsDetailViewModel');
    const { SettingsDestinationCatalog } = modules('core/settings/SettingsDestinationCatalog');
    const { localizeExperimentsSettingsCopy, localizeSettingsSearchTargetCopy } =
      modules('core/settings/SettingsExperimentsCopy');
    const title = 'app.string.settings_experiments_exquisite';
    const model = new SettingsDetailViewModel();
    const catalog = new SettingsDestinationCatalog();
    for (const shell of ['compact', 'touchTwoPane', 'twoPane']) {
      for (const query of ['光感', 'Exquisite']) {
        const matches = catalog.search(query, shell).filter(match => match.target.revealTargetId === rowId);
        assert.equal(matches.length, spec.eligible ? 1 : 0, shell);
        if (spec.eligible) {
          assert.equal(matches[0].target.destination, 'experiments');
          assert.equal(matches[0].target.title, '最高档沉浸光感');
          assert.equal(localizeSettingsSearchTargetCopy(matches[0].target.title), title);
        }
      }
    }
    for (const desktop of [false, true]) {
      for (const enabled of [undefined, false, true]) {
        for (const canEdit of [false, true]) {
          const state = model.buildState('experiments', 'profile_persistent', 'regular',
            undefined, undefined, undefined, undefined, undefined, undefined, { ...defaults, [preference]: enabled },
            undefined, undefined, undefined, false, canEdit ? 'full' : 'basic', desktop);
          const rows = state.groups.flatMap(group => group.rows).filter(row => row.id === rowId);
          assert.equal(rows.length, spec.eligible ? 1 : 0);
          if (!spec.eligible) continue;
          assert.equal(rows[0].action, action);
          assert.equal(rows[0].kind, 'switch');
          assert.equal(localizeExperimentsSettingsCopy(rows[0].title), title);
          const section = state.groups.find(group => group.rows.includes(rows[0]));
          assert.equal(localizeExperimentsSettingsCopy(section.footerText), title + '_footer');
          assert.equal(rows[0].checked, enabled === true);
          assert.equal(rows[0].isEnabled, canEdit);
        }
      }
    }
  });
}
