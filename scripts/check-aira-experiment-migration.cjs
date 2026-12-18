#!/usr/bin/env node
'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { test } = require('node:test');
const vm = require('node:vm');
const ts = require('./lib/deveco-typescript.cjs');

const filename = path.resolve(__dirname,
  '../AiraBrowser/entry/src/main/ets/core/settings/BrowserExperimentMigrationCoordinator.ets');
const compiled = ts.transpileModule(fs.readFileSync(filename, 'utf8'), {
  compilerOptions: { target: ts.ScriptTarget.ES2021, module: ts.ModuleKind.CommonJS }
}).outputText;
const coordinator = {};
vm.runInNewContext(compiled, { exports: coordinator }, { filename });

const migrationId = 'web_video_takeover_default_enabled_v1';
function fixture(enabled, mode = 'full') {
  const preferences = { appServiceMode: mode, experiments: { webVideoTakeoverEnabled: enabled } };
  const completed = [];
  const migration = new coordinator.BrowserExperimentMigrationCoordinator({
    getPreferences: () => preferences,
    updateExperimentSettings: () => assert.fail('Startup must preserve the stored experiment settings')
  }, {
    async initialize() {},
    hasCompleted: id => completed.includes(id),
    async markCompleted(id) { completed.push(id); }
  });
  return { preferences, completed, run: () => migration.enableDefaultWebVideoTakeoverIfNeeded() };
}

for (const enabled of [false, true]) {
  test(`startup preserves video takeover (${enabled}) and retires the old migration once`, async () => {
    const f = fixture(enabled);
    assert.equal((await f.run()).applied, false);
    assert.equal(f.preferences.experiments.webVideoTakeoverEnabled, enabled);
    assert.equal((await f.run()).reason, 'already_completed');
    assert.deepEqual(f.completed, [migrationId]);
  });
}

test('switching from basic to full mode keeps takeover disabled', async () => {
  const f = fixture(false, 'basic');
  assert.equal((await f.run()).reason, 'not_full_mode');
  assert.deepEqual(f.completed, []);
  f.preferences.appServiceMode = 'full';
  await f.run();
  assert.equal(f.preferences.experiments.webVideoTakeoverEnabled, false);
  assert.deepEqual(f.completed, [migrationId]);
});
