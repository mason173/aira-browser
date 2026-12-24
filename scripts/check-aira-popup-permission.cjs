// Exercise the real window-open handler with a fake native handoff, clock and site-rule store.
// No browser, account, or network needed.
const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const ts = require('./lib/deveco-typescript.cjs');
const root = path.resolve(__dirname, '../AiraBrowser/entry/src/main/ets');
const modules = {
  '@ohos.url': { default: { URL: { parseURL: value => new URL(value) } } },
  AppResourceText: { resolveAppResourceText: resource => resource },
  BrowserProfileBoundaryService: { BrowserProfileBoundaryService: class {
    inheritFromBoundaryInputs(input) { return input; }
  } },
  BrowserDownloadNavigationStateCoordinator: { BrowserDownloadNavigationStateCoordinator: class {} }
};
let now = 50000;
function load(id) {
  const filename = path.join(root, id + '.ets');
  const code = ts.transpileModule(fs.readFileSync(filename, 'utf8'), {
    compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 }, fileName: filename
  }).outputText;
  const module = { exports: {} };
  vm.runInNewContext(code, {
    module, exports: module.exports, Date: { now: () => now }, $r: key => key,
    require: name => modules[path.basename(name)] || {}
  }, { filename });
  modules[path.basename(id)] = module.exports;
  return module.exports;
}
load('services/web/SiteIdentityService');
load('services/web/BrowserNewWindowPolicyService');
load('core/browser/BrowserDeviceFormFactorCoordinator');
const { BrowserRecentActionManager } = load('core/web/BrowserRecentActionManager');
const { WebRuntimeBridge } = load('core/web/WebRuntimeBridge');
const { BrowserNewWindowCoordinator } = load('core/browser/BrowserNewWindowCoordinator');
const { BrowserWindowOpenCoordinator } = load('core/browser/BrowserWindowOpenCoordinator');
const { BrowserWindowOpenApplicationCoordinator } = load('core/browser/BrowserWindowOpenApplicationCoordinator');

const preview = 'https://print.example/preview.pdf?ticket=secret';
function fixture() {
  const { BrowserPopupPermissionCoordinator } = load('core/browser/BrowserPopupPermissionCoordinator');
  const tab = { id: 'a', url: 'https://Service.example:443/apply?private=1', profileId: 'main',
    dataScope: 'profile_persistent', isHome: false };
  const t = { tab, activeId: tab.id, liveUrl: tab.url, rule: 'ask', writes: [], messages: [], prompts: [], records: [], ad: false };
  const service = {
    getEffectiveSitePermissionSettings(origin, profileId, scope) {
      t.read = [origin, profileId, scope];
      return { popup: t.rule };
    },
    getSitePermissionRule(settings, kind) { return settings[kind]; },
    async persistPermissionRuleForOrigins(origins, kinds, rule, profileId, scope) {
      if (t.fail) throw new Error('write failed');
      t.writes.push([origins[0], kinds[0], rule, profileId, scope]);
      t.rule = rule;
      return { popup: rule };
    }
  };
  const permissions = new BrowserPopupPermissionCoordinator(service, {
    activeTab: () => t.activeId === tab.id ? tab : undefined,
    liveUrl: () => t.liveUrl,
    publish: state => { if (t.failUI) throw new Error('surface disposed'); t.prompt = state; if (state.visible && !state.saving) t.prompts.push(state); },
    toast: text => t.messages.push(text)
  });
  const actions = new BrowserRecentActionManager();
  const web = new WebRuntimeBridge();
  const source = new BrowserWindowOpenCoordinator(new BrowserNewWindowCoordinator(), {}, {});
  const owner = {
    buildPlan: (request, bridge) => source.buildPlan(request, bridge),
    rejectImmediateEvent: event => event.handler.setWebController(null)
  };
  const handler = new BrowserWindowOpenApplicationCoordinator({}, {
    popupPermissions: permissions, getActiveTabId: () => t.activeId, findTabById: () => tab,
    getWebRuntimeBridge: () => web, hasRecentAction: stamp => actions.isRecentAction(stamp),
    shouldBlockAdPopup: () => t.ad, recordRuntimeEvent(type, message) { t.records.push(message); }, setHelperMessage() {},
    buildCreateOptions: () => ({}), showManualDownloadConfirmSheet() {}
  }, owner, { resolveWindowOpenInputSync: () => ({ platformDeviceType: 'phone' }) });
  // Isolate the permission boundary. Real child creation is exercised by the concurrency suite.
  handler.openManagedTab = async (id, event, plan) => event.handler.setWebController(plan.type);
  t.permissions = permissions;
  t.click = () => actions.recordClick(now);
  t.open = async (targetUrl = preview, isUserTrigger = false) => {
    const received = [];
    const result = handler.handle(tab.id, { targetUrl, isUserTrigger, isAlert: false,
      handler: { setWebController: controller => received.push(controller) } });
    assert.equal(received.length, 1, 'native request must finish synchronously');
    await result;
    assert.equal(received.length, 1, 'no replay');
    return received[0];
  };
  t.act = action => permissions.respond(t.prompt.id, action);
  return t;
}

test('slow PDF generation: offer a retry after the native request ends, accept just one fresh URL', async () => {
  const t = fixture();
  t.click();
  now += 6000;
  assert.equal(await t.open(), null);
  assert.equal(t.prompt.origin, 'https://service.example');
  assert.doesNotMatch(JSON.stringify([t.prompt, t.records]), /secret|private|ticket/);
  assert.equal(await t.open(), null);
  assert.equal(t.prompts.length, 1);
  await t.act('once');
  assert.equal(t.prompt.visible, false);
  assert.equal(await t.open(preview.replace('secret', 'fresh')), 'new_tab');
  assert.equal(await t.open(), null);
  assert.equal(t.writes.length, 0);
});
test('remember exact opener origin and profile, not destination; never bypass ad filters', async () => {
  const t = fixture();
  await t.open();
  await t.act('always');
  assert.deepEqual(t.writes, [['https://service.example', 'popup', 'allow', 'main', 'profile_persistent']]);
  assert.equal(await t.open(), 'new_tab');
  assert.equal(await t.open('blob:https://service.example/123'), 'attached_window_tab');
  assert.equal(await t.open('about:blank'), 'attached_window_tab');
  t.ad = true;
  assert.equal(await t.open(), null);
  assert.equal(t.prompts.length, 1);
});
test('normal gestures, explicit blocks, dismiss and prompt coalescing', async () => {
  const t = fixture();
  assert.equal(await t.open(preview, true), 'new_tab');
  t.click(); now += 2500;
  assert.equal(await t.open(), 'new_tab');
  t.rule = 'block';
  assert.equal(await t.open(), null);
  assert.equal(await t.open(preview, true), 'new_tab');
  assert.equal(t.prompts.length, 0);
  t.rule = 'ask'; now += 6000;
  await t.open();
  await t.act('dismiss');
  assert.equal(await t.open(), null);
  assert.equal(t.prompts.length, 1);
  assert.equal(t.writes.length, 0);
  t.permissions.reset('a');
  await t.open();
  assert.equal(t.prompts.length, 2);
});
test('discard stale prompts on document, active tab, origin, scope and profile changes', async () => {
  for (const change of [
    t => t.permissions.reset('a'), t => { t.activeId = 'b'; }, t => { t.liveUrl = 'http://service.example/'; },
    t => { t.tab.profileId = 'other'; }, t => { t.tab.dataScope = 'session_ephemeral'; },
    t => { t.liveUrl = t.tab.url = 'https://service.example:444/'; }
  ]) {
    const t = fixture();
    await t.open();
    const old = t.prompt.id;
    change(t);
    await t.permissions.respond(old, 'always');
    assert.equal(t.writes.length, 0);
  }
});
test('one-shot does not leak across destinations, documents, or beyond 60 seconds', async () => {
  for (const change of [t => t.permissions.reset('a'), () => { now += 61000; }, t => { t.rule = 'block'; }]) {
    const t = fixture();
    await t.open(); await t.act('once');
    assert.equal(await t.open('https://other.example/ad'), null);
    change(t);
    assert.equal(await t.open(), null);
  }
});
test('session-only allowance, failed save and ungrantable popup targets', async () => {
  const t = fixture();
  t.tab.dataScope = 'session_ephemeral';
  await t.open(); t.fail = true; await t.act('always');
  assert.equal(t.prompt.visible, true);
  assert.equal(t.messages.length, 1);
  t.fail = false;
  await t.act('always');
  assert.equal(t.writes[0][4], 'session_ephemeral');
  for (const url of ['file:///tmp/private','javascript:alert(1)','app://launch','data:text/html,test',
    'blob:https://other.example/id']) assert.equal(await t.open(url), null);
  t.liveUrl = 'https://other.example';
  assert.equal(await t.open(), null);
});

test('private mode takes priority over a stale persistent scope, including on retry', async () => {
  const t = fixture();
  t.tab.privacyMode = 'private';
  await t.open();
  assert.equal(t.prompt.sessionOnly, true);
  await t.act('always');
  assert.equal(t.writes[0][4], 'session_ephemeral');
  const u = fixture();
  await u.open(); await u.act('once');
  u.tab.privacyMode = 'private';
  assert.equal(await u.open(), null);
});

test('a failed prompt presentation cannot complete a native event twice', async () => {
  const t = fixture();
  t.failUI = true;
  assert.equal(await t.open(), null);
});

test('the popup prompt stays centered above the toolbar or keyboard', () => {
  const { BrowserTopFloatingPromptLayoutViewModel } = load('core/browser/BrowserTopFloatingPromptLayoutViewModel');
  const layout = new BrowserTopFloatingPromptLayoutViewModel();
  const placement = { viewportHeightVp: 820, safeBottomVp: 28, keyboardVp: 0, reservedBottomVp: 88, toolbarOverlapVp: 70 };
  const top = keyboardVp => layout.resolveBottomPromptTopVp({ ...placement, keyboardVp }, 44, 128);
  assert.equal(top(0), 820 - 88 - 12 - 128);
  assert.equal(top(320), 820 - 320 - 12 - 128);
  assert.equal(top(700), 44);
  for (const w of [320, 430, 960]) {
    const bounds = layout.resolve({ containerWidthVp: w, horizontalMarginVp: 12 });
    assert.equal(bounds.surfaceWidthVp + 2 * bounds.surfaceLeftVp, w);
    assert(bounds.surfaceWidthVp <= 480 && bounds.surfaceLeftVp >= 12);
  }
});
