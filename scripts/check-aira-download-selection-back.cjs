#!/usr/bin/env node
'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { test } = require('node:test');
const vm = require('node:vm');
const ts = require('./lib/deveco-typescript.cjs');
const read = file => fs.readFileSync(path.join(__dirname, '../AiraBrowser/entry/src/main/ets/app', file), 'utf8');
const page = read('pages/DownloadManagementPage.ets');
const screen = read('components/browser/BrowserDownloadManagementScreen.ets');

function method(source, name) {
  const match = source.match(new RegExp('^  (?:private )?' + name + '\\([\\s\\S]*?^  \\}', 'm'));
  assert.ok(match, name);
  return match[0];
}

// Replay the page registration, lifecycle and title bar callbacks without starting the download runtime.
function fixture() {
  const bind = page.match(/onBackHandlerChange: ([\s\S]*?\n        \})/)[1];
  const title = method(screen, 'buildManagementScaffold').match(/onBack: ([\s\S]*?\n        \})/)[1];
  const registration = name => method(screen, name).match(/this\.onBackHandlerChange[^\n]+/)[0];
  const source = [
    'class Page {', method(page, 'onBackPress'), 'bind = ' + bind, '}',
    'class Screen {', method(screen, 'handleScreenBack'), method(screen, 'exitSelectionMode'),
    method(screen, 'closeDownloadSettingsDialog'), 'title = ' + title,
    'mount() { ' + registration('aboutToAppear') + ' }',
    'unmount() { ' + registration('aboutToDisappear') + ' }', '}',
    'const page = new Page(); const screen = new Screen(); screen.onBackHandlerChange = page.bind;',
    '({ page, screen })'
  ].join('\n');
  const router = { count: 0, back() { this.count++; } };
  const ui = vm.runInNewContext(ts.transpileModule(source, {
    compilerOptions: { target: ts.ScriptTarget.ES2021 }
  }).outputText, { router });
  ui.screen.mount();
  return { ...ui, router };
}

test('system back consumes multi-select exactly once, including an empty selection', () => {
  for (const group of ['in_progress', 'completed']) {
    for (const selectedGuids of [[], ['a', 'b']]) {
      const { page, screen, router } = fixture();
      Object.assign(screen, { isSelectionMode: true, selectedGuids, selectedGroup: group });
      assert.equal(page.onBackPress(), true);
      assert.equal(screen.isSelectionMode, false);
      assert.equal(screen.selectedGuids.length, 0);
      assert.equal(screen.selectedGroup, group);
      assert.equal(page.onBackPress(), false);
      assert.equal(router.count, 0, 'the platform owns default navigation');
    }
  }
});

test('dialog, selection and navigation are handled in order, and teardown clears the handler', () => {
  const { page, screen, router } = fixture();
  let closed = 0;
  Object.assign(screen, { isSelectionMode: true, selectedGuids: ['a'], downloadSettingsDialogOpen: true,
    downloadSettingsDialogController: { close() { closed++; } } });
  assert.equal(page.onBackPress(), true);
  assert.equal(closed, 1);
  assert.equal(screen.selectedGuids.length, 1);
  screen.title();
  assert.equal(screen.isSelectionMode, false);
  assert.equal(router.count, 0);
  screen.title();
  assert.equal(router.count, 1);
  screen.isSelectionMode = true;
  screen.unmount();
  assert.equal(page.onBackPress(), false);
  assert.equal(screen.isSelectionMode, true);
});
