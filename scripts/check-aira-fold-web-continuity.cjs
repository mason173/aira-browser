const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const ts = require('./lib/deveco-typescript.cjs');

const sourceRoot = path.join(__dirname, '../AiraBrowser/entry/src/main/ets/core/browser');
const appStorage = new Map();
appStorage.setOrCreate = appStorage.set;

function load(name, imports = {}) {
  const filename = path.join(sourceRoot, name + '.ets');
  const { outputText } = ts.transpileModule(fs.readFileSync(filename, 'utf8'), {
    compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 }
  });
  const exports = {};
  vm.runInNewContext(outputText, { exports, AppStorage: appStorage, require: key => imports[key] }, { filename });
  return exports;
}

const signal = load('BrowserShellPresentationRefreshSignal');
const { BrowserShellPresentationRefreshSignal: refresh } = signal;
const { BrowserUserAgentRuntimePolicyCoordinator } = load('BrowserUserAgentRuntimePolicyCoordinator', {
  './BrowserShellPresentationRefreshSignal': signal,
  '@kit.PerformanceAnalysisKit': { hilog: { info() {} } }
});
const actions = [];
let needsFreshController = true;
const runtime = new BrowserUserAgentRuntimePolicyCoordinator({
  browsingIdentityPolicyCoordinator: { resolveWithSystemDefault: () => ({ profile: {} }) },
  userAgentRuntimeService: {
    requiresControllerTransition: () => needsFreshController,
    hasEffectiveIdentityChange: () => true
  },
  runtimeTransitionCoordinator: {
    async transitionToNative() { actions.push('replace'); return { status: 'started' }; },
    cancelPending() {}
  },
  quickSearchReloadOwner: { prepareQuickSearchForReload() {} },
  activeTabRuntimeRestoreCoordinator: { reloadActive() { actions.push('reload'); } }
}, {
  resolveFacts: () => ({ activeTabId: 'current-page', activeTabIsWebPage: true, privateTabIds: [] })
});

runtime.bindPresentationRefresh();
for (const freshController of [true, false, true]) {
  needsFreshController = freshController;
  // Fold-status, window-size and final inset updates can arrive separately.
  refresh.publish();
  refresh.publish();
}
assert.equal(appStorage.get(signal.BROWSER_SHELL_PRESENTATION_REVISION_STORAGE_KEY), 6);
assert.deepEqual(actions, [], 'automatic window changes must preserve the current document and controller');

for (const freshController of [true, false]) {
  needsFreshController = freshController;
  refresh.publish('interface_mode_change');
}
assert.deepEqual(actions, ['replace', 'reload'], 'explicit interface changes still apply the selected default');
runtime.dispose();

// ArkUI discards the old subtree on an if/else branch change. The layout
// surrounding fixed Web slots must therefore have one ordinary-browser branch.
const components = path.resolve(sourceRoot, '../../app/components/browser');
const host = fs.readFileSync(path.join(components, 'BrowserShellPrimarySurfaceHost.ets'), 'utf8');
const layout = fs.readFileSync(path.join(components, 'BrowserPrimarySurfaceLayout.ets'), 'utf8');
// Compare call sites as well as component types: two identical component
// calls in separate ArkUI branches still create distinct mounted instances.
function mountSite(source, method, facts) {
  const start = source.indexOf(method + '() {');
  assert.notEqual(start, -1);
  const end = source.indexOf('\n  }\n', start) + 4;
  const file = ts.createSourceFile('layout.ts', 'class Layout { ' + source.slice(start, end) + ' }',
    ts.ScriptTarget.Latest, true);
  let statement = file.statements[0].members[0].body.statements[0];
  while (ts.isIfStatement(statement)) {
    const matches = vm.runInNewContext(statement.expression.getText(file), facts);
    statement = matches ? statement.thenStatement : statement.elseStatement;
    if (ts.isBlock(statement)) statement = statement.statements[0];
  }
  assert.ok(ts.isExpressionStatement(statement) && ts.isCallExpression(statement.expression));
  return statement.getStart(file);
}

const browserMount = surface => mountSite(host, 'build', { presentationSurface: surface, presentationSnapshot: { surface } });
assert.equal(browserMount('phone'), browserMount('large_screen'));
assert.notEqual(browserMount('phone'), browserMount('web_app'));
assert.notEqual(browserMount('phone'), browserMount('unavailable'));
const phoneStage = mountSite(layout, 'buildMainStageSurface', { homeSurfaceVisible: false });
const largeStage = scene => mountSite(layout, 'buildMainStageSurface', {
  homeSurfaceVisible: false, presentation: { activeTabChrome: { scene } }
});
assert.equal(phoneStage, largeStage('web'));
assert.notEqual(phoneStage, largeStage('bookmarks'));
assert.equal((layout.match(/this\.browserContent\(\)/g) || []).length, 1);
assert.match(host, /webLayerMounted: this\.isLargeScreen\(\) \|\| this\.tabsOverviewSceneRenderState\.webLayerMounted/);
console.log('Fold/unfold refreshes the shell without replacing or reloading the active Web tab.');
