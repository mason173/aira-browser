'use strict';
// Replay the compiler-emitted host. No device or screen interaction.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const ts = require('./lib/deveco-typescript.cjs');
require('./check-aira-api-baseline.cjs').checkAiraApiBaseline();
const project = path.resolve(__dirname, '../AiraBrowser');
const packed = JSON.parse(fs.readFileSync(path.join(project, 'entry/build/default/outputs/default/pack.info'), 'utf8'));
assert(packed.summary.modules.every(module => module.apiVersion.compatible >= 26 && module.apiVersion.target >= 26),
  'Rebuild the Aira package with minimum and target API 26 before replaying the membership host');
const relative = 'entry/src/main/ets/app/components/membership/AiraProScreen';
const source = path.join(project, relative + '.ets');
const emitted = path.join(project, 'entry/build/default/cache/default/default@CompileArkTS/esmodule/debug', relative + '.ts');
assert(fs.statSync(emitted).mtimeMs >= fs.statSync(source).mtimeMs, 'Rebuild the current Aira host first');
const resources = fs.readFileSync(path.join(project, 'entry/build/default/intermediates/res/default/ResourceTable.txt'), 'utf8');
const resourceIds = new Map(Array.from(resources.matchAll(/^(string|media) (\w+) (0x[\da-f]+)/gmi),
  ([, kind, key, id]) => [kind + '.' + key, Number(id)]));
function resourceId(key) {
  assert(resourceIds.has(key), key);
  return resourceIds.get(key);
}
const components = [];
class ViewPU {
  finalizeConstruction() {}
  observeComponentCreation2(callback) { callback(1, true); }
  ifElseBranchUpdateFunction(_index, callback) { callback(); }
  static create(component) { components.push(component); if (component.name === 'SettingsHdsScaffold') component.params.content(); }
}
const stub = name => class { constructor(_parent, params) { this.name = name; this.params = params; } };
let official = true;
const noOp = new Proxy({}, { get: () => () => {} });
const enums = new Proxy({}, { get: (_target, key) => key });
const output = {};
vm.runInNewContext(ts.transpileModule(fs.readFileSync(emitted, 'utf8'), { compilerOptions: { target: ts.ScriptTarget.ES2021, module: ts.ModuleKind.CommonJS } }).outputText, {
  exports: output, ViewPU, $r: name => name, getContext: () => ({}),
  require(name) {
    if (name.includes('HuaweiIapProductCatalog')) return { AIRA_SUITE_LIFETIME_PLAN_ID: 'suite_lifetime' };
    if (name.includes('AiraDistributionCapabilityOwner')) return { AIRA_DISTRIBUTION_CAPABILITY_OWNER: { isOfficial: () => official, isCommunity: () => !official } };
    if (name.includes('DesktopDialogSheetChrome')) return { applyDesktopDialogSheetChrome: options => options };
    // The baseline guard above must pass before replaying API 26 decorators.
    if (name.includes('kit.ArkUI') || name.includes('arkui.StateManagement')) return { ComponentActive() {}, ComponentInactive() {} };
    return new Proxy({}, { get: (_target, key) => stub(key) });
  },
  Column: noOp, Row: noOp, Stack: noOp, Text: noOp, Scroll: noOp, If: noOp, __Common__: noOp,
  HorizontalAlign: enums, BarState: enums, FontWeight: enums,
  SafeAreaType: enums, SafeAreaEdge: enums, SheetType: enums, SheetSize: enums,
  Alignment: enums, FlexAlign: enums
});
const screen = Object.create(output.AiraProScreen.prototype);
const subscriptions = ['monthly', 'yearly'].map((id, index) => ({
  id, title: id, amountText: index ? '¥7.89' : '¥1', periodText: index ? '/ yr' : '/ mo', purchaseKind: 'subscription', action: 'purchase'
}));
const values = {
  presentationMode: 'page', pageLayoutMode: 'phone', membershipMounted: true,
  membershipActive: true, membershipPaymentBusy: false, activeSheetVisible: false,
  activeSheetKind: 'none', activeSheetMounted: false, pendingSubscriptionId: '', selectedApp: undefined, openingMarket: false,
  membershipOffer: { canPurchase: true, subscriptions, showRedeem: true, showClaim: true },
  state: { title: 'Fixture', proActionsEnabled: true, plans: subscriptions },
  theme: {}, contentScroller: {}, storedFloatingSurfaceColor: 'surface'
};
for (const [key, value] of Object.entries(values)) Object.defineProperty(screen, key, { value, writable: true });
const calls = [];
screen.openProPurchase = plan => calls.push('purchase:' + plan);
screen.restorePurchaseForPlan = plan => calls.push('restore:' + plan);
screen.openSubscriptionManagement = () => calls.push('manage');
screen.openSharedLegalDocument = id => calls.push(id);
screen.navigationCoordinator = { back() { calls.push('back'); } };
const get = name => components.find(item => item.name === name)?.params;
screen.buildPageSurface();
const page = get('AiraKitappMembershipContent');
const safeFrame = get('SettingsHdsScaffold');
assert(page && safeFrame && safeFrame.useTopSafeInset === true && safeFrame.showTitleBar !== false);
assert.equal(safeFrame.menuActionText.id, resourceId('string.settings_pro_restore'));
assert.equal(page.offer, values.membershipOffer);
assert.equal(page.scroller, safeFrame.scrollers[0]);
page.onAction('lifetime'); safeFrame.onMenuAction();
page.onAction('plan:monthly'); page.onAction('plan:yearly'); page.onAction('one_time');
for (const key of ['suite_terms', 'user_terms', 'privacy']) page.onAction(key);
assert.deepEqual(calls, ['purchase:suite_lifetime', 'restore:suite_lifetime', 'suite_membership_service_agreement',
  'user_service_agreement', 'privacy_statement']);
calls.length = 0;
screen.membershipOffer.canPurchase = false;
page.onAction('lifetime');
screen.membershipOffer.showManageSubscription = true;
page.onAction('manage_subscription');
assert.deepEqual(calls, ['manage']);
calls.length = 0;
screen.membershipOffer.canPurchase = true;
screen.membershipOffer.showManageSubscription = false;
for (const [key, value] of [['membershipPaymentBusy', true], ['membershipActive', false], ['membershipMounted', false]]) {
  const previous = screen[key]; screen[key] = value;
  page.onAction('subscriptions'); page.onAction('lifetime'); safeFrame.onMenuAction();
  assert.equal(screen.activeSheetMounted, false);
  screen[key] = previous;
}
function openSubscriptions() {
  components.length = 0;
  page.onAction('subscriptions');
  assert.equal(screen.activeSheetKind, 'subscriptions');
  screen.buildActiveSheet();
  const panel = get('AiraProSubscriptionSheet');
  assert.equal(panel.plans, subscriptions);
  return panel;
}
const dismissed = openSubscriptions();
page.onAction('lifetime'); safeFrame.onMenuAction();
assert.equal(screen.activeSheetKind, 'subscriptions');
dismissed.onContinue('suite_lifetime');
assert(screen.activeSheetVisible);
screen.handleActiveSheetDisappear();
dismissed.onContinue('monthly');
const stale = openSubscriptions();
stale.onContinue('yearly');
screen.membershipOffer.subscriptions = [];
screen.handleActiveSheetDisappear();
screen.membershipOffer.subscriptions = subscriptions;
assert.deepEqual(calls, [], 'busy, covered, invalid, dismissed and stale handlers must not initiate checkout');
const monthly = openSubscriptions();
monthly.onContinue('monthly');
monthly.onContinue('yearly');
page.onAction('lifetime');
assert.equal(screen.activeSheetVisible, false);
assert.equal(screen.activeSheetMounted, true);
assert.deepEqual(calls, [], 'checkout waits for sheet disappearance');
screen.handleActiveSheetDisappear();
screen.handleActiveSheetDisappear();
assert.deepEqual(calls, ['purchase:monthly']);
screen.presentationMode = 'workspace';
const yearly = openSubscriptions();
components.length = 0;
screen.buildDesktopSurface();
assert(get('AiraKitappMembershipContent'));
const overlay = get('BrowserAdaptiveModalOverlay');
assert.equal(overlay.title.id, resourceId('string.aira_kitapp_subscribe'));
yearly.onContinue('yearly');
overlay.onDidDismiss();
assert.deepEqual(calls, ['purchase:monthly', 'purchase:yearly']);
components.length = 0; official = false; screen.presentationMode = 'page'; screen.buildPageSurface();
assert(!get('AiraKitappMembershipContent') && get('AiraProOverviewScreen'), 'Community has only the local introduction');
console.log('PASS SDK membership host: safe title, lifetime, subscription confirmation on phone and desktop, stale handlers, recovery, Community.');

(async () => {
  // Run the actual emitted purchase/restore methods against a deferred coordinator.
  let release; let starts = 0; let restores = 0;
  screen.membershipMounted = true; screen.membershipActive = true; screen.membershipPaymentBusy = false;
  screen.getHuaweiUid = () => 'fixture-account';
  screen.buildAiraProDataBoundaryInput = () => ({ dataScope: 'profile_persistent', privacyMode: 'regular' });
  screen.purchaseFlowHost = {};
  screen.purchaseCoordinator = {
    startPurchaseFlow(_context, plan) { assert.equal(plan, 'suite_lifetime'); starts++; return new Promise(resolve => { release = resolve; }); },
    restorePurchaseFlow() { restores++; return new Promise(resolve => { release = resolve; }); }
  };
  const purchase = output.AiraProScreen.prototype.openProPurchase;
  const restore = output.AiraProScreen.prototype.restorePurchaseForPlan;
  purchase.call(screen, 'suite_lifetime'); restore.call(screen, 'suite_lifetime'); purchase.call(screen, 'suite_lifetime');
  assert.equal(starts, 1); assert.equal(restores, 0); assert.equal(screen.membershipPaymentBusy, true);
  release(); await new Promise(resolve => setImmediate(resolve));
  assert.equal(screen.membershipPaymentBusy, false);
  restore.call(screen, 'suite_lifetime'); purchase.call(screen, 'suite_lifetime'); assert.equal(starts, 1); assert.equal(restores, 1);
  release(); await new Promise(resolve => setImmediate(resolve));
  screen.membershipMounted = false;
  purchase.call(screen, 'suite_lifetime'); restore.call(screen, 'suite_lifetime'); assert.equal(starts, 1); assert.equal(restores, 1);
  console.log('PASS SDK host payment flight: checkout and restore block each other through completion, reset after success and reject disposed callbacks.');
})().catch(error => { console.error(error); process.exitCode = 1; });

// Re-run the mounted cards' emitted update callbacks after replacing the sheet snapshot.
// Recreating the cards here would hide a stale @Builder argument.
function checkRenewalSelection(layout) {
  const sheetSource = source.replace('AiraProScreen.ets', 'FeatureGateSheet.ets');
  const sheetEmitted = emitted.replace('AiraProScreen.ts', 'FeatureGateSheet.ts');
  assert(fs.statSync(sheetEmitted).mtimeMs >= fs.statSync(sheetSource).mtimeMs, 'Rebuild the renewal sheet first');
  const compilerOptions = { target: ts.ScriptTarget.ES2021, module: ts.ModuleKind.CommonJS };
  const gate = {};
  const gateSource = path.join(project, 'entry/src/main/ets/core/membership/FeatureGateCoordinator.ets');
  vm.runInNewContext(ts.transpileModule(fs.readFileSync(gateSource, 'utf8'), { compilerOptions }).outputText, {
    exports: gate, $r: name => name, require: () => ({ resolveAppResourceText: value => value })
  });
  const clicks = [], borders = [], labels = [], updates = [];
  const widget = handlers => new Proxy(handlers, { get: (target, key) => target[key] ?? (() => {}) });
  const Row = widget({ border: options => borders.push(options.color), onClick: click => clicks.push(click) });
  const Text = widget({ create: value => labels.push(value) });
  const compiled = {};
  vm.runInNewContext(ts.transpileModule(fs.readFileSync(sheetEmitted, 'utf8'), { compilerOptions }).outputText, {
    exports: compiled, ViewPU, require: () => ({ browserSheetHeaderBlurModifier() {} }),
    Column: noOp, Row, Text, ForEach: noOp, If: noOp, Span: noOp, Scroll: noOp,
    HorizontalAlign: enums, FontWeight: enums, TextOverflow: enums, TextAlign: enums, TextDecorationType: enums,
    BarState: enums, EdgeEffect: enums, Alignment: enums
  });
  const sheet = Object.create(compiled.FeatureGateSheet.prototype);
  const plans = ['suite_lifetime', 'monthly', 'yearly'].map(id => ({
    id, title: id, amountText: '¥1', periodText: '', discountBadgeText: '',
    originalPriceText: '', badgeText: '', autoRenews: id !== 'suite_lifetime'
  }));
  const owner = new gate.FeatureGateCoordinator({}, {}, {}, snapshot => sheet.state = snapshot, 0, 0);
  owner.snapshot = { visible: true, renewal: { plans, benefits: [], selectedPlanId: 'suite_lifetime',
    agreementText: 'app.string.aira_kitapp_gate_agreement' } };
  Object.defineProperties(sheet, {
    state: { value: owner.getSnapshot(), writable: true }, sheetHeaderBlurRadius: { value: 0 },
    storedAccentColor: { value: 'accent' }, storedDividerColor: { value: 'divider' },
    storedPrimaryTextColor: { value: '' }, storedSecondaryTextColor: { value: '' }, storedControlBackgroundColor: { value: '' }
  });
  sheet.onSelectPlan = id => owner.selectRenewalPlan(id);
  sheet.observeComponentCreation2 = (render, component) => {
    if (component === Row || component === Text) updates.push(render);
    render(1, true);
  };
  sheet.forEachUpdateFunction = (_id, items, generate) => items.forEach(generate);
  sheet.buildPhoneHeader = sheet.buildMessage = sheet.buildActions = () => {};
  if (layout === 'phone') sheet.buildPhoneScrollContent();
  else sheet.buildLargeScreenLayout();
  assert.deepEqual(borders, ['accent', 'divider', 'divider']);
  for (const id of ['monthly', 'yearly', 'suite_lifetime']) {
    clicks[plans.findIndex(plan => plan.id === id)]();
    assert.equal(owner.resolveSelectedRenewalPlanId(), id);
    clicks.length = borders.length = labels.length = 0;
    for (const render of updates) render(1, false);
    assert.deepEqual(borders, plans.map(plan => plan.id === id ? 'accent' : 'divider'), 'selected border after tapping ' + id);
    assert.ok(labels.includes(sheet.state.renewal.agreementText), 'mounted agreement follows the selected plan');
  }
  console.log('PASS ' + layout + ' renewal sheet: mounted selection, agreement and checkout plan agree across monthly, yearly and lifetime.');
}
checkRenewalSelection('phone');
checkRenewalSelection('large_screen');

// Exercise the mounted selectors. Selection never forwards a product to the payment host.
function checkSubscriptionPanel() {
  const file = emitted.replace('AiraProScreen.ts', 'AiraProSubscriptionSheet.ts');
  assert(fs.statSync(file).mtimeMs >= fs.statSync(source.replace('AiraProScreen.ets', 'AiraProSubscriptionSheet.ets')).mtimeMs);
  const choices = [], borders = [], updates = [], submitted = [];
  let proceed, enabled;
  const widget = handlers => new Proxy(handlers, { get: (target, key) => target[key] ?? (() => {}) });
  const Column = widget({ border: options => borders.push(options.color), onClick: click => choices.push(click) });
  const Button = widget({ enabled: value => { enabled = value; }, onClick: click => { proceed = click; } });
  const compiled = {};
  vm.runInNewContext(ts.transpileModule(fs.readFileSync(file, 'utf8'), {
    compilerOptions: { target: ts.ScriptTarget.ES2021, module: ts.ModuleKind.CommonJS }
  }).outputText, {
    exports: compiled, ViewPU, require: () => ({ SelectedCheckIndicator: stub('SelectedCheckIndicator') }),
    $r: (name, amount) => [name, amount].join(' '),
    Column, Button, Row: noOp, Text: noOp, ForEach: noOp, If: noOp, Span: noOp,
    HorizontalAlign: enums, Color: enums, FontWeight: enums, ButtonType: enums
  });
  const panel = Object.create(compiled.AiraProSubscriptionSheet.prototype);
  Object.defineProperties(panel, {
    selectedId: { value: '', writable: true }, plans: { value: subscriptions, writable: true },
    theme: { value: { accent: 'accent' } }
  });
  panel.onContinue = id => submitted.push(id);
  panel.forEachUpdateFunction = (_id, items, generate) => items.forEach(generate);
  panel.observeComponentCreation2 = (render, component) => {
    if (component === Column || component === Button) updates.push(render);
    render(1, true);
  };
  panel.initialRender();
  assert.equal(enabled, false);
  proceed();
  assert.equal(choices.length, 2);
  assert.deepEqual(borders, ['Transparent', 'Transparent']);
  for (const index of [0, 1, 0, 1]) {
    choices[index]();
    choices.length = borders.length = 0;
    for (const update of updates) update(1, false);
    assert.deepEqual(borders, subscriptions.map((_plan, i) => i === index ? 'accent' : 'Transparent'));
    assert.equal(enabled, true);
    assert.equal(panel.actionLabel().id, resourceId('string.aira_kitapp_continue_' + (index ? 'year' : 'month')));
    assert.equal(panel.actionLabel().params[0], subscriptions[index].amountText);
    assert.deepEqual(submitted, []);
  }
  proceed();
  assert.deepEqual(submitted, ['yearly']);
  panel.plans = [];
  proceed();
  assert.deepEqual(submitted, ['yearly']);
  console.log('PASS SDK Aira-only subscriptions: empty selection, mounted check state, amount and period, explicit continue and stale product rejection.');
}
checkSubscriptionPanel();

// Check the images and actions the compiled page actually binds, including the
// platform's numeric resource IDs. Testing the guide data alone misses a tinted
// feature glyph substituted by the UI.
async function checkMembershipContent() {
  const compilerOptions = { target: ts.ScriptTarget.ES2021, module: ts.ModuleKind.CommonJS };
  const compile = file => ts.transpileModule(fs.readFileSync(file, 'utf8'), { compilerOptions }).outputText;
  const product = {}, content = {};
  vm.runInNewContext(compile(path.resolve(path.dirname(emitted), '../../../core/membership/AiraKitappOffer.generated.ts')), { exports: product });
  const images = [], buttons = [], rows = [], links = [], actions = [], labels = [];
  const widget = handlers => new Proxy(handlers, { get: (target, key) => target[key] ?? (() => {}) });
  const Image = widget({
    create: value => images.push(value.id),
    fillColor() { assert.fail('App artwork must keep its original colors'); }
  });
  const file = emitted.replace('AiraProScreen.ts', 'AiraKitappMembershipContent.ts');
  assert(fs.statSync(file).mtimeMs >= fs.statSync(source.replace('AiraProScreen.ets', 'AiraKitappMembershipContent.ets')).mtimeMs);
  const surface = { ...product, SettingsScrollBody: stub('SettingsScrollBody'),
    AiraKitappIncludedApps: stub('AiraKitappIncludedApps'), KITAPP_CONTACT_EMAIL: 'contact' };
  vm.runInNewContext(compile(file), {
    exports: content, ViewPU, require: () => surface, Image,
    Column: noOp, Button: widget({ onClick: click => buttons.push(click), createWithLabel: label => labels.push(label) }),
    Row: widget({ onClick: click => rows.push(click) }),
    Text: widget({ onClick: click => links.push(click), create: value => labels.push(value) }),
    ForEach: noOp, If: noOp, Flex: noOp, Divider: noOp, SymbolGlyph: noOp,
    FlexWrap: enums, ItemAlign: enums, HorizontalAlign: enums, TextAlign: enums, ImageFit: enums,
    FontWeight: enums, FlexAlign: enums, ButtonType: enums, CopyOptions: enums
  });
  const ui = Object.create(content.AiraKitappMembershipContent.prototype);
  const offer = { benefits: [], subscriptions, showRedeem: true, showClaim: true, canPurchase: true,
    lifetime: { title: 'Lifetime', amountText: product.KITAPP_PRICE, originalPriceText: product.KITAPP_SEPARATE_TOTAL } };
  Object.defineProperties(ui, {
    offer: { value: offer }, theme: { value: {} }, actionsEnabled: { value: true }, showAgreements: { value: true }
  });
  ui.forEachUpdateFunction = (_id, items, generate) => items.forEach(generate);
  ui.onAction = key => actions.push(key);
  const host = Object.create(output.AiraProScreen.prototype);
  for (const [key, value] of Object.entries(values)) Object.defineProperty(host, key, { value, writable: true });
  official = true;
  components.length = 0;
  host.buildPageSurface();
  ui.onOpenApp = get('AiraKitappMembershipContent').onOpenApp;
  components.length = 0;
  ui.initialRender();
  get('SettingsScrollBody').content();
  assert(get('AiraKitappIncludedApps'), 'all apps are mounted in the main scroll body before any tap');
  assert.deepEqual(images, [resourceId('media.km_membership_kitapp')]);
  assert(labels.includes(product.KITAPP_PRICE) && labels.includes(product.KITAPP_SEPARATE_TOTAL));
  for (const [key, value] of [['saved', product.KITAPP_SAVINGS], ['purchase', product.KITAPP_PRICE]]) {
    assert.equal(labels.find(label => label?.id === resourceId('string.aira_kitapp_' + key))?.params[0], value);
  }
  assert.equal(buttons.length, 1, 'one purchase button on the main page');
  buttons[0](); rows[0]();
  links.forEach(click => click());
  assert.deepEqual(actions, ['lifetime', 'subscriptions', 'redeem', 'claim', 'donation_info', 'self_hosting',
    'suite_terms', 'membership_terms', 'auto_renewal_terms', 'user_terms', 'privacy']);
  components.length = buttons.length = labels.length = 0;
  Object.assign(offer, { lifetime: undefined, subscriptions: [], showStatus: true, canPurchase: false,
    statusTitle: 'Active', statusDetail: 'Owned', showClaim: false, showRedeem: false });
  ui.initialRender();
  get('SettingsScrollBody').content();
  assert(get('AiraKitappIncludedApps'), 'owners can still browse included apps');
  assert(labels.includes('Owned') && !labels.includes(product.KITAPP_PRICE));
  assert.equal(buttons.length, 0, 'no duplicate lifetime checkout for owners');

  const included = {}, details = {}, copy = {};
  for (const dep of ['../onboarding/AppRecommendationContent.ts', '../../../core/membership/AiraProBenefitCatalog.ts']) {
    vm.runInNewContext(compile(path.resolve(path.dirname(emitted), dep)), { exports: copy });
  }
  vm.runInNewContext(compile(emitted.replace('AiraProScreen.ts', 'AiraKitappAppDetails.ts')), {
    exports: details, require: () => ({ ...product, ...copy })
  });
  const detailsFile = emitted.replace('AiraProScreen.ts', 'AiraKitappIncludedApps.ts');
  assert(fs.statSync(detailsFile).mtimeMs >= fs.statSync(source.replace('AiraProScreen.ets', 'AiraKitappIncludedApps.ets')).mtimeMs);
  vm.runInNewContext(compile(detailsFile), {
    exports: included, ViewPU, require: () => details, Image,
    Column: noOp, Row: widget({ onClick: click => rows.push(click) }), Text: widget({ create: text => labels.push(text) }),
    ForEach: noOp, If: noOp, SymbolGlyph: noOp, TextAlign: enums,
    HorizontalAlign: enums, ImageFit: enums, FontWeight: enums
  });
  const list = Object.create(included.AiraKitappIncludedApps.prototype);
  Object.defineProperties(list, {
    theme: { value: {} }, onOpenApp: { value: get('AiraKitappIncludedApps').onOpenApp },
    apps: { value: details.buildAiraKitappIncludedApps() }
  });
  list.forEachUpdateFunction = ui.forEachUpdateFunction;
  function renderApps() {
    labels.length = images.length = rows.length = 0;
    list.initialRender();
    assert.deepEqual(images, Array.from(product.KITAPP_APPS, app => resourceId('media.km_membership_' + app.id)));
    assert.equal(rows.length, list.apps.length);
    assert.equal(labels[0].params[0], list.apps.length);
    assert.equal(labels[1].id, resourceId('string.aira_kitapp_individual'));
    const expected = [];
    for (const app of list.apps) {
      expected.push(app.name, app.tagline, app.price);
    }
    assert.deepEqual(labels.slice(2), expected, 'opening a detail must preserve every app name, purpose and price');
  }
  renderApps();
  const detailSheet = {}, market = [], toasts = [];
  const sheetFile = emitted.replace('AiraProScreen.ts', 'AiraKitappAppSheet.ts');
  assert(fs.statSync(sheetFile).mtimeMs >= fs.statSync(source.replace('AiraProScreen.ets', 'AiraKitappAppSheet.ets')).mtimeMs);
  vm.runInNewContext(compile(sheetFile), {
    exports: detailSheet, ViewPU, require: () => ({}), Image, ForEach: noOp, If: noOp,
    Column: noOp, Row: noOp, Scroll: noOp, SymbolGlyph: noOp, ButtonType: enums, BarState: enums,
    Alignment: enums, HorizontalAlign: enums, ImageFit: enums, FontWeight: enums,
    Text: widget({ create: text => labels.push(text) }), Span: widget({ create: text => labels.push(text) }),
    Button: widget({ createWithLabel: label => labels.push(label), onClick: click => buttons.push(click) })
  });
  host.getUIContext = () => ({ getHostContext: () => ({}) });
  host.showToast = message => toasts.push(message.id);
  host.systemSettingsLaunchService = { async openAppGalleryDetailPageForApp(_context, id) {
    market.push(id); return { success: true };
  } };
  for (const [index, app] of list.apps.entries()) {
    components.length = images.length = labels.length = buttons.length = 0;
    host.presentationMode = index % 2 ? 'workspace' : 'page';
    rows[index]();
    assert.equal(host.activeSheetKind, 'appDetail');
    assert.equal(host.resolveDesktopDialogTitle(), app.name);
    host.buildActiveSheet();
    const props = get('AiraKitappAppSheet');
    assert.equal(props.app, app);
    assert(!get('AiraProSubscriptionSheet'));
    const sheet = Object.create(detailSheet.AiraKitappAppSheet.prototype);
    for (const [key, value] of Object.entries(props)) Object.defineProperty(sheet, key, { value });
    sheet.forEachUpdateFunction = ui.forEachUpdateFunction;
    sheet.initialRender();
    assert.deepEqual(images, [app.icon.id]);
    assert(labels.includes(app.tagline) && labels.includes(app.price));
    assert(app.details.every(detail => labels.includes(detail)));
    assert.equal(buttons.length, 1);
    assert.equal(labels.at(-1).id, resourceId('string.app_recommendation_open_market'));
    assert.equal(market.length, index, 'opening a detail must not launch the store');
    buttons[0](); buttons[0]();
    await new Promise(resolve => setImmediate(resolve));
    assert.equal(market.length, index + 1);
    assert.equal(market[index], app.storeId);
    assert.equal(host.activeSheetVisible, false);
    host.handleActiveSheetDisappear();
    assert.equal(host.selectedApp, undefined);
    buttons[0]();
    assert.equal(market.length, index + 1, 'a closed detail cannot open the market');
  }
  host.systemSettingsLaunchService.openAppGalleryDetailPageForApp = async () => ({ success: false });
  rows[0]();
  await host.openSelectedAppMarket(list.apps[1].id);
  assert.equal(toasts.length, 0, 'a mismatched app callback is ignored');
  await host.openSelectedAppMarket(list.apps[0].id);
  assert.equal(host.activeSheetVisible, true, 'failure leaves the sheet open for retry');
  assert.equal(host.openingMarket, false);
  assert.deepEqual(toasts, [resourceId('string.settings_launch_market_unavailable')]);
  host.handleActiveSheetDisappear();
  renderApps();
  console.log('PASS SDK membership: original price list, seven app sheets, AppGallery targets, repeat tap, failure and dismissal guards, separate checkout.');
}
checkMembershipContent().catch(error => { console.error(error); process.exitCode = 1; });
