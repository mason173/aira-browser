'use strict';
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const { test } = require('node:test');
const ts = require('./lib/deveco-typescript.cjs');
const generated = require('./generate-aira-kitapp-offer.cjs');
const project = path.resolve(__dirname, '../AiraBrowser');
function fixture() {
  let community = false;
  const cache = new Map();
  const strings = new Map(JSON.parse(fs.readFileSync(path.join(project, 'entry/src/main/resources/base/element/string.json'))).string.map(row => [row.name, row.value]));
  const resource = (name, ...args) => ({ name, args });
  const text = value => typeof value === 'string' ? value : (strings.get(value.name.replace('app.string.', '')) || value.name).replace(/%([0-9]+)\$[sd]/g, (_m, index) => String(value.args[Number(index) - 1]));
  const mocks = {
    'core/theme/BrowserMaterialPolicy': { canUpgradeToExquisiteMaterial: () => false },
    'core/resources/AppResourceText': { resolveAppResourceText: text },
    'common/config/AiraDistributionCapabilityOwner': { AIRA_DISTRIBUTION_CAPABILITY_OWNER: { isCommunity: () => community, isOfficial: () => !community, isAvailable: () => !community } },
    'core/browser/BrowserProfileBoundaryService': { BrowserProfileBoundaryService: class { buildBoundary(input) { return input; } } },
    'services/privacy/BrowserPrivacyEffectPolicyService': { BrowserPrivacyEffectPolicyService: class { decide(input) { return { outcome: input.requestingBoundary.privacyMode === 'regular' && input.requestingBoundary.dataScope === 'profile_persistent' ? 'allow' : 'deny' }; } } }
  };
  function load(file) {
    if (cache.has(file)) return cache.get(file);
    const exports = {}; cache.set(file, exports);
    const source = fs.readFileSync(file, 'utf8');
    vm.runInNewContext(ts.transpileModule(source, { compilerOptions: { target: ts.ScriptTarget.ES2021, module: ts.ModuleKind.CommonJS } }).outputText, {
      exports, $r: resource, Date,
      require(name) {
        if (name === 'design') return load(path.join(project, 'design/src/main/ets/components/JuMembershipModels.ets'));
        if (name === 'kitapp-membership') return load(path.join(project, 'membership/src/main/ets/KitappMembershipData.ets'));
        const target = path.resolve(path.dirname(file), name) + '.ets';
        const relative = path.relative(path.join(project, 'entry/src/main/ets'), target).replace(/\.ets$/, '');
        return mocks[relative] || load(target);
      }
    });
    return exports;
  }
  const model = load(path.join(project, 'entry/src/main/ets/core/membership/AiraProOverviewViewModel.ets'));
  const catalog = load(path.join(project, 'entry/src/main/ets/core/membership/AiraProMembershipCatalog.ets'));
  const product = load(path.join(project, 'membership/src/main/ets/KitappMembershipData.ets'));
  const included = load(path.join(project, 'entry/src/main/ets/app/components/membership/AiraKitappAppDetails.ets'));
  const gate = load(path.join(project, 'entry/src/main/ets/core/membership/FeatureGateCoordinator.ets'));
  const member = { userId: 'fixture', plan: 'guest', planExpiresAt: 0, subscriptionStatus: 'none', subscriptionProductId: '', accountRecognition: 'none', accessFlags: [], accountFirstSeenAt: 0, accountLastSeenAt: 0, lastSyncedAt: 0, updatedAt: 0 };
  function present(patch = {}, privacy = 'regular', suiteOwned = false) {
    const state = new model.AiraProOverviewViewModel().buildState({ ...member, ...patch }, 'profile_persistent', privacy);
    return { state, offer: catalog.createAiraProMembershipOffer(state, suiteOwned) };
  }
  function settings() {
    const { SettingsDestinationCatalog } = load(path.join(project, 'entry/src/main/ets/core/settings/SettingsDestinationCatalog.ets'));
    return new SettingsDestinationCatalog();
  }
  const brand = load(generated.file);
  return { present, product, included, gate, settings, text, brand, community() { community = true; } };
}
test('Aira uses one upstream Kitapp One offer, with browser benefits and both Aira-only subscriptions', () => {
  assert.equal(fs.readFileSync(generated.file, 'utf8'), generated.render(), 'Run node scripts/generate-aira-kitapp-offer.cjs after upgrading Kitapp.');
  const f = fixture(), result = f.present();
  const product = f.product.fixedKitappInAppSuite(false, false);
  const { offer } = result;
  assert.equal(f.brand.KITAPP_NAME, product.offer.name);
  assert.deepEqual(f.brand.KITAPP_ICON, product.offer.icon);
  assert.equal(offer.lifetime.amountText, product.offer.price);
  assert.ok(f.text(offer.lifetime.originalPriceText).includes(product.offer.originalPrice));
  assert.equal(offer.lifetime.id, 'suite_lifetime');
  assert.equal(offer.benefits.map(b => b.id).join(','), result.state.benefits.map(b => b.id).join(','));
  assert.ok(offer.benefits.every(item => item.icon && f.text(item.title).length > 0));
  assert.equal(offer.subscriptions.map(row => row.id).join(','), 'monthly,yearly');
  assert.ok(offer.subscriptions.every(plan => plan.purchaseKind === 'subscription' && plan.action === 'purchase'));
  assert.equal(result.state.plans.map(row => row.id).join(','), 'suite_lifetime,monthly,yearly');
  const renewal = Object.create(f.gate.FeatureGateCoordinator.prototype).buildRenewalState({ reason: 'pro_required' });
  assert.equal(renewal.selectedPlanId, 'suite_lifetime');
  assert.equal(renewal.plans[0].amountText, offer.lifetime.amountText);
  assert.equal(renewal.plans[0].title, f.brand.KITAPP_NAME);
  assert.ok(renewal.agreementText.includes('Kitapp One'));
  assert.equal(offer.canPurchase, true);
  assert.equal(offer.benefits.length, 4);
  assert.ok(offer.showRedeem && offer.showClaim && !offer.showManageSubscription);
  const suite = f.product.fixedKitappSuite();
  assert.equal(suite.apps.length, 7); assert.equal(suite.offer.price, '¥68.8');
  assert.equal(suite.apps.find(row => row.key === 'glimmerclock').price, '¥18.00');
  assert.equal(suite.apps.find(row => row.key === 'weiguangmusic').price, '¥28.80');
  assert.equal(suite.apps.find(row => row.key === 'toki').price, '¥8.80');
});
test('timed gifts can upgrade; permanent rights disable purchase and code redemption', () => {
  const f = fixture();
  assert.equal(f.present({ plan: 'pro', planExpiresAt: Date.now() + 86400000 }).offer.canPurchase, true);
  const permanent = f.present({ plan: 'pro', planExpiresAt: 0 });
  assert.equal(permanent.offer.canPurchase, false);
  assert(!permanent.offer.showClaim && !permanent.offer.showRedeem);
  assert.equal(permanent.offer.subscriptions.length, 0);
});
test('subscribers keep subscription management and the lifetime upgrade', () => {
  const f = fixture();
  for (const status of ['active', 'grace_period', 'cancelled', 'unknown']) {
    const result = f.present({ plan: 'pro', planExpiresAt: Date.now() + 86400000, subscriptionStatus: status, subscriptionProductId: 'aira_pro_monthly' });
    assert(result.offer.showManageSubscription && result.state.proActionsEnabled);
    assert.equal(result.offer.canPurchase, true);
    assert.equal(result.offer.subscriptions.length, 0);
  }
});
test('private boundaries disable every paid/account action; Community has no paid plans', () => {
  const f = fixture(), privatePage = f.present({}, 'private');
  assert.equal(privatePage.offer.canPurchase, false); assert(!privatePage.state.proActionsEnabled);
  assert.equal(privatePage.offer.subscriptions.length, 0);
  f.community(); const community = f.present();
  assert.equal(community.state.plans.length, 0); assert.equal(community.offer.canPurchase, false);
});

test('all included apps have the pinned logo, purpose and individual price, in upstream order', () => {
  const { product, included, present, text, brand } = fixture();
  const rows = included.buildAiraKitappIncludedApps();
  const expected = product.fixedKitappSuite().apps;
  assert.equal(rows.map(row => row.id).join(','), expected.map(app => app.key).join(','));
  for (const [index, row] of rows.entries()) {
    assert.deepEqual(row.icon, expected[index].icon, row.id);
    const label = expected[index].price;
    const price = label === '限时免费' ? label : '¥' + Number(label.slice(1)).toFixed(2);
    assert.equal(text(row.price), price, row.id);
    assert.ok(!text(row.tagline).startsWith('app.string.') && text(row.tagline).length <= 14);
    assert.ok(text(row.name) && text(row.tagline) && row.details.length > 0);
    assert.ok(row.details.every(detail => text(detail).length > 0));
  }
  const sum = rows.reduce((total, row) => total + (text(row.price) === '限时免费' ? 0 :
    Number(text(row.price).slice(1).replace('.', ''))), 0);
  assert.equal(sum, 19200);
  assert.equal(brand.KITAPP_SEPARATE_TOTAL, '¥' + sum / 100);
  assert.equal(brand.KITAPP_SAVINGS, '¥123.2');
  assert.equal(Math.round((Number(brand.KITAPP_PRICE.slice(1)) + Number(brand.KITAPP_SAVINGS.slice(1))) * 100), sum);
  assert.deepEqual(Array.from(rows.find(row => row.id === 'aira').details, text),
    Array.from(present().state.benefits, benefit => text(benefit.title)));
});

test('every included app opens its own AppGallery package and falls back to the matching web detail', async () => {
  const { included, text } = fixture();
  const rows = included.buildAiraKitappIncludedApps();
  const packages = {
    aira: 'com.aira.browser', pinecone: 'app.pinecone.list', shengxi: 'com.noctide.sleep',
    subdock: 'app.sub.dock', glimmerclock: 'com.glimmerclock.app', weiguangmusic: 'com.weiguang.music',
    toki: 'com.toki.authenticator'
  };
  const source = fs.readFileSync(path.join(project, 'entry/src/main/ets/services/system/SystemSettingsLaunchService.ets'), 'utf8');
  const exports = {};
  vm.runInNewContext(ts.transpileModule(source, {
    compilerOptions: { target: ts.ScriptTarget.ES2021, module: ts.ModuleKind.CommonJS }
  }).outputText, {
    exports, $r: name => name, require: () => ({ APP_BUNDLE_NAME: packages.aira, resolveAppResourceText: text })
  });
  const launcher = new exports.SystemSettingsLaunchService();
  assert.equal(Object.keys(packages).length, rows.length);
  for (const app of rows) {
    assert.equal(app.storeId, packages[app.id]);
    for (const installed of [true, false]) {
      const targets = [];
      const result = await launcher.openAppGalleryDetailPageForApp({
        async startAbility(want) {
          targets.push([want.action, want.uri]);
          if (!installed) throw Error('Store unavailable');
        },
        async openLink(url) { targets.push(['web', url]); }
      }, app.storeId);
      assert(result.success);
      assert.equal(targets.length, installed ? 1 : 2);
      for (const [action, uri] of targets) {
        const link = new URL(uri);
        assert.equal(link.protocol, action === 'web' ? 'https:' : 'store:');
        assert.equal(link.host, 'appgallery.huawei.com');
        assert.equal(link.pathname, '/app/detail');
        assert.equal(link.searchParams.get('id'), packages[app.id]);
      }
      assert.equal(targets[0][0], 'ohos.want.action.appdetail');
    }
  }
});

test('suite ownership suppresses duplicate sales and keeps subscription management even during grant refresh', () => {
  const f = fixture();
  for (const member of [{}, { plan: 'pro', planExpiresAt: 0, subscriptionStatus: 'active', subscriptionProductId: 'aira_pro_monthly' }]) {
    const result = f.present(member, 'regular', true);
    assert.equal(result.offer.canPurchase, false);
    assert.equal(result.offer.lifetime, undefined);
    assert.ok(result.offer.showStatus && f.text(result.offer.statusTitle).includes('已解锁'));
    assert(!result.offer.showRedeem && !result.offer.showClaim);
    assert.equal(result.offer.subscriptions.length, 0);
    if (member.subscriptionStatus) assert(result.offer.showManageSubscription);
  }
  const legacy = f.present({ plan: 'pro', planExpiresAt: 0, subscriptionProductId: 'aira_pro_lifetime' });
  assert.equal(legacy.offer.lifetime, undefined);
  assert.ok(!f.text(legacy.offer.statusTitle).includes('Kitapp One'), 'never infer cross-app grants from a local plan');
});

test('Kitapp One and old donation aliases find the same Official page, with no Community upsell', () => {
  const settings = fixture().settings();
  const community = fixture();
  community.community();
  assert.equal(community.settings().findTarget('aira_pro'), undefined);
  for (const layout of ['compact', 'touchTwoPane', 'twoPane']) {
    for (const term of ['Kitapp One', '捐赠Pro', '全家桶', 'Donate Pro']) {
      const matches = settings.search(term, layout).filter(match => match.target.id === 'aira_pro');
      assert.equal(matches.length, 1, [term, layout].join(' '));
      assert.equal(matches[0].target.title, 'Kitapp One');
    }
  }
});

test('membership labels and the app count, total price and subscription amount placeholders match every locale', () => {
  function kitappStrings(locale) {
    const file = path.join(project, 'entry/src/main/resources', locale, 'element/string.json');
    const strings = JSON.parse(fs.readFileSync(file, 'utf8')).string.filter(item => item.name.startsWith('aira_kitapp_'));
    const fields = {};
    for (const { name, value } of strings) {
      assert(value.trim() && !(name in fields), locale + ' ' + name);
      fields[name] = value.match(/%\d+\$[ds]/g) || [];
    }
    return fields;
  }
  const base = kitappStrings('base');
  assert.deepEqual(base.aira_kitapp_summary, ['%1$d']);
  for (const key of ['separate_total', 'saved', 'purchase', 'continue_month', 'continue_year']) {
    assert.deepEqual(base['aira_kitapp_' + key], ['%1$s']);
  }
  for (const locale of ['zh_CN', 'zh_Hant', 'en_US']) assert.deepEqual(kitappStrings(locale), base);
});
