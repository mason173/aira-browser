const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { test } = require('node:test');
const { domainToASCII } = require('node:url');
const vm = require('node:vm');
const ts = require('./lib/deveco-typescript.cjs');

const root = path.resolve(__dirname, '../AiraBrowser/entry/src/main/ets');
const cache = new Map();
function load(relative) {
  const file = path.resolve(root, relative + '.ets');
  if (cache.has(file)) return cache.get(file);
  const exports = {};
  cache.set(file, exports);
  const code = ts.transpileModule(fs.readFileSync(file, 'utf8'), {
    compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2021 }
  }).outputText;
  vm.runInNewContext(code, {
    exports, $r: name => name,
    require(name) {
      if (name.endsWith('/AppResourceText')) return { resolveAppResourceText: name => name };
      if (name.endsWith('/WebAppInstallRepository')) return {};
      if (name === '@kit.NetworkKit') return { connection: { getDnsAscii: domainToASCII, ConversionProcess: {} } };
      return load(path.resolve(path.dirname(file), name));
    }
  }, { filename: file });
  return exports;
}

const { WebAppSessionCoordinator } = load('core/webapps/WebAppSessionCoordinator');
const { WebAppCurrentUrlService } = load('services/webapps/WebAppCurrentUrlService');

const boundary = { profileId: 'default', dataScope: 'profile_persistent', privacyMode: 'regular' };
const original = 'https://old.example/start';
const payload = {
  ...boundary, action: '', uri: original,
  shortcut: {
    shortcutId: 'pinned', createdAt: 42, origin: 'https://old.example', scope: 'https://old.example/',
    manifestUrl: 'https://old.example/manifest.json', themeColor: '#112233'
  }
};

function record(launchUrl, currentUrl = launchUrl) {
  return {
    shortcutId: payload.shortcut.shortcutId, installState: 'installed', launchUrl, currentUrl,
    origin: new URL(launchUrl).origin, scope: '', manifestUrl: '', themeColor: '',
    title: 'My app', iconPath: '', createdAt: 42, settings: { defaultFullscreen: true }
  };
}

function tab(plan, overrides = {}) {
  return {
    ...boundary, id: 'open', launchContext: plan.options.launchContext, url: plan.targetUrl,
    pendingUrl: '', lastGoodUrl: '', navigationHistory: [], lastActiveAt: 1, isHome: false,
    ...overrides
  };
}

function session(repository) {
  const coordinator = new WebAppSessionCoordinator(repository);
  return (tabs = []) => coordinator.prepareLaunch(payload, 'web-app:pinned', tabs, 'open');
}

test('the resume address changes independently from the source of the pinned tab', async () => {
  const app = record(original, 'https://old.example/messages/1');
  const launch = session({ findByShortcutId: async () => app });
  const { plan } = await launch();
  assert.equal(plan.action, 'open_launch_url');
  assert.equal(plan.targetUrl, app.currentUrl);
  assert.equal(plan.options.launchContext.sourceUrl, original);
  app.currentUrl = 'https://old.example/messages/2';
  const again = await launch([tab(plan, { url: app.currentUrl })]);
  assert.equal(again.plan.action, 'activate_existing_tab');
  assert.equal(again.plan.tabId, 'open');
});

test('edits invalidate old tabs even for a path, query or fragment on the same site', async () => {
  let app = record(original);
  const launch = session({ findByShortcutId: async () => app });
  const previous = tab((await launch()).plan, { lastActiveAt: 200 });
  for (const address of [original + '/x', original + '?v=2', original + '#item', 'https://new.example/']) {
    app = record(address);
    const { plan } = await launch([previous]);
    assert.equal(plan.action, 'open_launch_url');
    assert.equal(plan.targetUrl, address);
    const reopened = await launch([previous, tab(plan, { id: 'new' })]);
    assert.equal(reopened.plan.tabId, 'new');
  }
});

test('no fallback may reuse an unrelated shortcut, home surface or different privacy boundary', async () => {
  const launch = session({ findByShortcutId: async () => record(original) });
  const { plan } = await launch();
  const { plan: next } = await launch([
    tab(plan, { privacyMode: 'private' }),
    tab(plan, { profileId: 'other' }),
    tab(plan, { dataScope: 'session_ephemeral' }),
    tab(plan, { isHome: true }),
    tab(plan, { launchContext: { ...plan.options.launchContext, sourceId: 'other' } })
  ]);
  assert.equal(next.action, 'open_launch_url');
});

test('saved metadata wins over stale shortcut fields, including intentional empty values', async () => {
  const app = record('https://new.example/page');
  const { snapshot } = await session({ findByShortcutId: async () => app })();
  assert.equal(snapshot.defaultFullscreen, true);
  const fallback = await session({ findByShortcutId: async () => undefined })();
  assert.equal(fallback.plan.targetUrl, payload.uri);
  for (const key of ['origin', 'scope', 'manifestUrl', 'themeColor']) {
    assert.equal(snapshot.activeContext[key], app[key]);
    assert.equal(fallback.snapshot.activeContext[key], payload.shortcut[key]);
  }
});

test('late page and exit callbacks from the previous tab cannot overwrite an edited URL', async () => {
  let app = record(original);
  const writes = [];
  const repository = {
    findByShortcutId: async () => app,
    async updateCurrentUrl(id, url, expectedLaunchUrl) {
      writes.push([id, url, expectedLaunchUrl]);
      if (expectedLaunchUrl !== app.launchUrl) return undefined;
      app.currentUrl = url;
      return app;
    }
  };
  const launch = session(repository);
  const service = new WebAppCurrentUrlService(repository);
  const old = await launch();
  const stale = { tab: tab(old.plan), activeContext: old.snapshot.activeContext, url: original + '/last' };
  app = record('https://例子.测试/path');
  assert.equal(await service.recordInstalledWebAppUrl(stale), false);
  assert.deepEqual(writes, [['pinned', stale.url, original]]);
  const next = await launch([stale.tab]);
  const activeContext = next.snapshot.activeContext;
  const late = { ...stale, activeContext };
  assert.equal(service.resolveCommittedExitUrl(late), '');
  assert.equal(await service.recordInstalledWebAppUrl(late), false);
  assert.equal(writes.length, 1);
  assert.equal(app.currentUrl, app.launchUrl);
  const current = { tab: tab(next.plan), activeContext, url: app.launchUrl + '/last' };
  assert.equal(await service.recordInstalledWebAppUrl(current), true);
  assert.deepEqual(writes[1], ['pinned', current.url, app.launchUrl]);
});

test('changing back to the original address still starts a fresh page and rejects the old tab', async () => {
  const app = record(original);
  const launch = session({ findByShortcutId: async () => app });
  const first = await launch();
  const oldTab = tab(first.plan, { url: original + '/other' });
  app.launchRevision = 2;
  const reopened = await launch([oldTab]);
  assert.equal(reopened.plan.action, 'open_launch_url');
  assert.equal(reopened.plan.targetUrl, original);
  const service = new WebAppCurrentUrlService();
  assert.equal(service.shouldRecord({ activeContext: reopened.snapshot.activeContext,
    tab: oldTab, url: oldTab.url }), false);
  assert.equal((await launch([tab(reopened.plan)])).plan.action, 'activate_existing_tab');
});
