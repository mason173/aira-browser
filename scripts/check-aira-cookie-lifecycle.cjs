'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { test } = require('node:test');
const vm = require('node:vm');
const ts = require('./lib/deveco-typescript.cjs');

const root = path.resolve(__dirname, '../AiraBrowser/entry/src/main/ets');
const tick = () => new Promise(resolve => setImmediate(resolve));
const noop = () => {};
const unrelated = new Proxy({}, { get: () => noop });
const compiled = new Map();

// Reuse the compiler output only. Each process gets fresh module state, and
// each window in that process shares the actual repository and service classes.
function load(file, dependencies) {
  if (!compiled.has(file)) {
    const filename = path.join(root, file + '.ets');
    const result = ts.transpileModule(fs.readFileSync(filename, 'utf8'), {
      compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2021 },
      reportDiagnostics: true, fileName: filename
    });
    assert.equal(result.diagnostics?.length ?? 0, 0, filename);
    compiled.set(file, new vm.Script(result.outputText, { filename }));
  }
  const exports = {};
  compiled.get(file).runInNewContext({
    exports, require: () => dependencies, $r: key => key, URL, ...dependencies.clock
  });
  return exports;
}

function cookie(value, name = 'login', domain = '.search.test', session = true) {
  return {
    name, value, domain, path: '/', isSessionCookie: session, isSecure: true, isHttpOnly: true,
    samesitePolicy: 1, expiresDate: session ? '' : 'Tue, 01 Jan 2030 00:00:00 GMT'
  };
}

function persistent() {
  return cookie('signed-in', 'login', '.account.test', false);
}

// The engine and Preferences have independent flush points. Only flushed data
// crosses a restart. Held reads capture the jar at request time and complete in
// the order chosen by the test, even if the jar has changed in the meantime.
function start(keepSessions = false, disk = { engine: [], preferences: new Map() }) {
  const state = {
    disk, asyncFlushes: 0, synchronousFlushes: 0,
    regular: disk.engine.slice(), private: [], pending: [], hold: false,
    writes: [], clears: [], origins: [], flushes: 0, reads: 0
  };
  let now = Date.UTC(2026, 0, 1);
  let nextTimer = 0;
  const timers = new Map();
  const clock = {
    Date: class extends Date { static now() { return now; } },
    setTimeout(fn, delay) {
      timers.set(++nextTimer, { fn, due: now + delay });
      return nextTimer;
    },
    clearTimeout: id => timers.delete(id)
  };
  state.advance = async milliseconds => {
    now += milliseconds;
    for (const [id, timer] of [...timers]) {
      if (timer.due <= now && timers.delete(id)) timer.fn();
    }
    await tick();
  };
  const stores = new Map();
  const preferences = {
    async getPreferences(_context, name) {
      if (state.failOpen) throw new Error('Preferences temporarily unavailable');
      if (!stores.has(name)) {
        const memory = new Map(disk.preferences.get(name));
        stores.set(name, {
          getSync(key, fallback) {
            const value = memory.get(key) ?? fallback;
            // A second window may clear between the repository returning a
            // saved snapshot and the restore continuation processing it.
            if (state.afterRead) {
              queueMicrotask(state.afterRead);
              state.afterRead = undefined;
            }
            return value;
          },
          putSync(key, value) {
            assert.ok(Buffer.byteLength(value) <= 16 * 1024 * 1024);
            memory.set(key, Buffer.from(value).toString('utf8'));
          },
          deleteSync: key => memory.delete(key),
          clearSync: () => memory.clear(),
          flushSync() {
            state.synchronousFlushes++;
            disk.preferences.set(name, new Map(memory));
          },
          async flush() {
            state.asyncFlushes++;
            const copy = new Map(memory);
            if (state.pauseFlush) await state.pauseFlush;
            disk.preferences.set(name, copy);
          }
        });
      }
      return stores.get(name);
    }
  };
  const webview = {
    WebHttpCookieSameSitePolicy: { NONE: 0, LAX: 1, STRICT: 2 },
    WebStorage: { deleteAllData: noop, deleteOrigin: origin => state.origins.push(origin) },
    GeolocationPermissions: { deleteAllGeolocation: noop },
    WebCookieManager: {
      fetchAllCookies(incognito) {
        state.reads++;
        const copy = state.emptyRead ? [] : (incognito ? state.private : state.regular).slice();
        if (!state.hold) return Promise.resolve(copy);
        return new Promise((resolve, reject) => {
          state.pending.push({ finish: () => resolve(copy), fail: () => reject(new Error('read failed')) });
        });
      },
      existCookie(incognito) {
        return (incognito ? state.private : state.regular).length > 0;
      },
      saveCookieSync() {
        state.flushes++;
        disk.engine = state.regular.filter(c => keepSessions || !c.isSessionCookie);
      },
      async saveCookieAsync() {
        webview.WebCookieManager.saveCookieSync();
      },
      clearAllCookiesSync(incognito) {
        state.clears.push(incognito);
        state[incognito ? 'private' : 'regular'] = [];
      },
      configCookieSync(url, text, incognito, includeHttpOnly) {
        const [name, value] = text.split(';')[0].split('=');
        if (name === state.rejectedName) throw new Error('engine rejected cookie');
        const domain = text.match(/; Domain=([^;]+)/)?.[1] ?? new URL(url).hostname;
        state.writes.push({ url, text, incognito, includeHttpOnly });
        const jar = incognito ? state.private : state.regular;
        const i = jar.findIndex(c => c.domain === domain && c.name === name && c.path === '/');
        jar[i < 0 ? jar.length : i] = cookie(value, name, domain, !text.includes('Expires='));
      }
    }
  };
  const deps = {
    preferences, webview, clock, UIAbility: class {}, BrowserPrivacyRuntimeAdapter: class {},
    resolveAppResourceText: s => s, hilog: unrelated,
    AppRuntimeContext: { hasApplicationContext: () => true, getApplicationContext: () => ({}) }
  };
  for (const name of [
    'AiraTabSessionProbe', 'AiraNavForensicsProbe', 'BrowserWindowRuntime', 'BrowserSearchInvocationRuntime',
    'BrowserPrivateModeForegroundSignal', 'BrowserTabPreviewLifecycleSignal', 'sharedAppCrashDiagnosticsService',
    'sharedActivityForegroundSessionCoordinator', 'sharedSyncExperienceCoordinator', 'sharedAiraHttpRequestGate',
    'sharedBrowserRuntimeMaintenanceCoordinator', 'sharedBrowserCacheMaintenance', 'sharedBrowserContinuationCoordinator', 'sharedDownloadRuntimeService',
    'sharedBrowserLargeScreenWindowChromeService', 'sharedWebAppSessionCoordinator', 'sharedBrowserHttpsFirstNavigationService'
  ]) deps[name] = unrelated;
  for (const file of [
    'common/models/BrowserModels',
    'core/browser/BrowserProfileBoundaryService',
    'data/browser/CookieSnapshotStorage',
    'data/browser/PrivateModeCookieSnapshotRepository',
    'data/browser/RegularSessionCookieSnapshotRepository',
    'services/web/SiteDataControlService',
    'core/browser/BrowserPrivateSessionCleanupCoordinator',
    'core/browser/BrowserPrivateProfileLifecycleCoordinator'
  ]) Object.assign(deps, load(file, deps));
  const { RegularSessionCookieSnapshotRepository: Regular, SiteDataControlService: Service } = deps;
  const Ability = load('app/abilities/EntryAbility', deps).default;
  const regular = new Regular();
  state.repository = regular;
  state.service = new Service({}, new deps.PrivateModeCookieSnapshotRepository(), regular);
  // Settings has its own repository instance, sharing the same Preferences file.
  state.settings = new Service({}, undefined, new Regular());
  const lifecycle = new deps.BrowserPrivateProfileLifecycleCoordinator();
  state.pageEvent = (id = 'regular') => lifecycle.savePreservedCookiesForTabIfNeeded(id, {
    findTabById: tabId => tabId === 'closed' ? undefined : {
      id: tabId, privacyMode: tabId, dataScope: tabId === 'private' ? 'session_ephemeral' : 'profile_persistent'
    },
    isPreserveCookiesOnCloseEnabled: () => false,
    checkpointRegularCookies: () => state.service.checkpointRegularCookies()
  });
  state.window = () => Object.assign(Object.create(Ability.prototype), {
    siteDataControlService: new Service({}, undefined, regular),
    browserExternalShareIngressCoordinator: unrelated, userScriptExternalImportCoordinator: unrelated,
    customHomepageSettingsCoordinator: unrelated, browserWindowDisplayViewportCoordinator: unrelated,
    disconnectContinuationEligibility: noop, resolveContentReadyWaiters: noop, unbindTabletInterfaceModeUpdates: noop,
    applyContinuationMissionState: noop, pauseArkWebTimersForProcessBackground: noop,
    flushPreferences: noop, flushLastKnownTabSession: noop
  });
  state.ability = state.window();
  state.cleanPrivateOnStartup = (preserveCookiesOnClose, currentWindowId = 'w1') => {
    const service = new Service({}, new deps.PrivateModeCookieSnapshotRepository(), regular);
    const cleanup = new deps.BrowserPrivateSessionCleanupCoordinator({
      resolveSiteDataControlService: () => service, resolveDownloadRuntimeService: () => unrelated,
      resolveSiteControlsRuntimeCoordinator: () => unrelated, resolveTabPreviewCoordinator: () => unrelated,
      resolveSnapshotStore: () => unrelated, resolveSitePolicyService: () => unrelated
    }, { readFacts: () => ({ currentWindowId }) });
    return cleanup.runStartupResidualCleanup({
      preserveCookiesOnClose, tabIds: [], snapshotPaths: [], profileId: 'profile-main'
    });
  };
  state.clearPrivateCookies = () => state.settings.clearSelectedSiteData(
    { clearCookies: true }, false, undefined, 'profile-main', 'private', 'session_ephemeral'
  );
  state.login = (domain = '.search.test') => state.regular.find(c => c.name === 'login' && c.domain === domain)?.value;
  state.coldStart = () => start(keepSessions, structuredClone(disk));
  state.restart = async () => {
    const fresh = state.coldStart();
    await fresh.ability.restoreRegularSessionCookies();
    return fresh;
  };
  return state;
}

test('background keeps the regular jar alive and flushes both login domains for restart', async () => {
  const s = start();
  s.regular.push(cookie('active'), persistent());
  s.ability.onBackground();
  await tick();
  assert.equal(s.login(), 'active');
  assert.deepEqual(s.clears, []);
  const next = await s.restart();
  assert.equal(next.login(), 'active');
  assert.equal(next.login('.account.test'), 'signed-in');
  assert.equal(next.writes.length, 1);
  assert.equal(next.writes[0].incognito, false);
  assert.equal(next.writes[0].includeHttpOnly, true);
  assert.match(next.writes[0].text, /Domain=\.search\.test; Path=\/; Secure; HttpOnly; SameSite=Lax/);
});

test('window stage destruction saves the session without a preceding background event', async () => {
  const s = start();
  s.regular.push(cookie('active'));
  s.ability.onWindowStageDestroy();
  await tick();
  assert.equal((await s.restart()).login(), 'active');
});

for (const keep of [false, true]) {
  const engine = keep ? 'engine retains sessions' : 'engine retains only persistent cookies';
  test('normal exit waits for the final snapshot when ' + engine, async () => {
    const s = start(keep);
    s.regular.push(cookie('active'), persistent());
    s.hold = true;
    s.ability.onBackground();
    s.ability.onWindowStageDestroy();
    const closing = s.ability.onDestroy();
    assert.equal(typeof closing?.then, 'function');
    let closed = false;
    closing.then(() => { closed = true; });
    await tick();
    assert.equal(closed, false);
    s.pending.forEach(read => read.finish());
    await closing;
    const next = await s.restart();
    assert.equal(next.login('.account.test'), 'signed-in');
    assert.equal(next.login(), 'active');
  });

  test('a completed foreground checkpoint survives immediate process loss when ' + engine, async () => {
    const s = start(keep);
    await s.ability.restoreRegularSessionCookies();
    s.regular.push(cookie('active'), persistent());
    s.pageEvent();
    await tick();
    assert.ok(s.flushes > 0);
    s.hold = true;
    s.ability.onBackground();
    const next = await s.restart();
    assert.equal(next.login('.account.test'), 'signed-in');
    assert.equal(next.login(), 'active');
    assert.equal(next.writes.length, keep ? 0 : 1);
  });
}

test('only regular page events checkpoint and a burst saves the last login once more', async () => {
  const s = start();
  await s.ability.restoreRegularSessionCookies();
  s.pageEvent('private');
  s.pageEvent('closed');
  await tick();
  assert.equal(s.reads, 0);
  s.regular = [cookie('first')];
  s.pageEvent();
  await tick();
  assert.equal((await s.restart()).login(), 'first');
  s.regular = [cookie('last')];
  for (let i = 0; i < 10; i++) s.pageEvent();
  await tick();
  assert.equal(s.reads, 1);
  await s.advance(2000);
  assert.equal(s.reads, 2);
  assert.equal((await s.restart()).login(), 'last');
});

for (const action of ['background', 'clear']) {
  test(action + ' cancels a scheduled foreground cookie read across service instances', async () => {
    const s = start();
    await s.ability.restoreRegularSessionCookies();
    s.regular = [cookie('active')];
    s.pageEvent();
    s.pageEvent();
    await tick();
    if (action === 'background') s.ability.onBackground();
    else await s.settings.clearSelectedSiteData({ clearCookies: true }, false);
    await tick();
    const reads = s.reads;
    await s.advance(2000);
    assert.equal(s.reads, reads);
  });
}

for (const count of [600, 601]) {
  test('keeps the first login across a restart with ' + count + ' regular sessions', async () => {
    const s = start();
    s.regular.push(cookie('active'), persistent());
    for (let i = 1; i < count; i++) s.regular.push(cookie('item', 'name', 'd' + i + '.test'));
    const saved = await s.service.preserveRegularSessionCookies();
    const next = await s.restart();
    assert.equal(next.login(), 'active');
    assert.equal(saved, count);
    assert.equal(next.writes.length, saved);
  });
}

for (const order of ['in order', 'in reverse order', 'with the older request failing last']) {
  test('overlapping background and destroy saves keep the new login ' + order, async () => {
    const s = start();
    s.hold = true;
    s.regular = [cookie('old')];
    s.ability.onBackground();
    s.regular = [cookie('new')];
    s.ability.onWindowStageDestroy();
    await tick();
    assert.equal(s.pending.length, 2);
    const [old, recent] = s.pending;
    if (order === 'in order') {
      old.finish();
      await tick();
      recent.finish();
    } else {
      recent.finish();
      await tick();
      if (order === 'in reverse order') old.finish();
      else old.fail();
    }
    await tick();
    assert.equal((await s.restart()).login(), 'new');
  });
}

for (const pending of [false, true]) {
  test('settings clears regular cookies with a ' + (pending ? 'pending' : 'completed') + ' save', async () => {
    const s = start();
    s.regular = [cookie('old'), persistent()];
    s.hold = pending;
    s.ability.onBackground();
    await tick();
    const cleared = await s.settings.clearSelectedSiteData({ clearCookies: true }, false);
    assert.equal(cleared.hasError, false);
    assert.equal(s.pending.length, pending ? 1 : 0);
    s.pending.forEach(read => read.finish());
    await tick();
    const next = await s.restart();
    assert.equal(next.login('.account.test'), undefined);
    assert.equal(next.login(), undefined);
  });
}

async function withSavedSession() {
  const s = start();
  s.regular = [cookie('active')];
  assert.equal(await s.service.preserveRegularSessionCookies(), 1);
  return s;
}

test('a settings clear cancels a pending restore in another window', async () => {
  const s = (await withSavedSession()).coldStart();
  s.hold = true;
  const restoring = s.ability.restoreRegularSessionCookies();
  await tick();
  assert.equal(s.pending.length, 1);
  assert.equal((await s.settings.clearSelectedSiteData({ clearCookies: true }, false)).hasError, false);
  s.pending[0].finish();
  await restoring;
  assert.equal(s.writes.length, 0);
  assert.equal((await s.restart()).login(), undefined);
});

test('background during cold start waits for the first restore before capturing the jar', async () => {
  const s = (await withSavedSession()).coldStart();
  // ArkWeb has loaded only the persistent domain so far. Saving this view
  // would replace the session snapshot with an empty list.
  s.regular = [persistent()];
  s.hold = true;
  const restoring = s.ability.restoreRegularSessionCookies();
  await tick();
  s.ability.onBackground();
  await tick();
  assert.equal(s.pending.length, 1);
  s.hold = false;
  s.pending[0].finish();
  await restoring;
  await tick();
  assert.equal(s.reads, 2);
  const next = await s.restart();
  assert.equal(next.login(), 'active');
  assert.equal(next.login('.account.test'), 'signed-in');
});

test('two opening windows wait for a single restore and a later one respects logout', async () => {
  const s = (await withSavedSession()).coldStart();
  s.hold = true;
  const first = s.ability.restoreRegularSessionCookies();
  const second = s.window().restoreRegularSessionCookies();
  let ready = false;
  second.then(() => { ready = true; });
  await tick();
  assert.equal(ready, false);
  assert.equal(s.pending.length, 1);
  s.pending[0].finish();
  await Promise.all([first, second]);
  assert.equal(s.login(), 'active');
  assert.equal(s.writes.length, 1);
  s.hold = false;
  s.regular = [];
  await s.window().restoreRegularSessionCookies();
  assert.equal(s.login(), undefined);
});

test('opening a window after an initially empty snapshot cannot resurrect a signed-out session', async () => {
  const s = start();
  await s.ability.restoreRegularSessionCookies();
  s.regular = [cookie('old'), persistent()];
  s.ability.onBackground();
  await tick();
  s.regular = [persistent()];
  await s.window().restoreRegularSessionCookies();
  assert.equal(s.login(), undefined);
});

test('a failed Preferences open can be retried by the next window in this process', async () => {
  const s = (await withSavedSession()).coldStart();
  s.failOpen = true;
  await s.ability.restoreRegularSessionCookies();
  assert.equal(s.login(), undefined);
  s.failOpen = false;
  await s.window().restoreRegularSessionCookies();
  assert.equal(s.login(), 'active');
});

test('a failed ArkWeb read during restore can be retried without losing the snapshot', async () => {
  const s = (await withSavedSession()).coldStart();
  s.hold = true;
  const first = s.ability.restoreRegularSessionCookies();
  await tick();
  assert.equal(s.pending.length, 1);
  s.pending[0].fail();
  await first;
  assert.equal(s.login(), undefined);
  s.hold = false;
  await s.window().restoreRegularSessionCookies();
  assert.equal(s.login(), 'active');
});

test('a live persistent login takes precedence over a session with the same domain and path', async () => {
  const s = await withSavedSession();
  s.regular = [cookie('new', 'login', '.search.test', false)];
  s.service.persistMemoryCookies();
  const next = await s.restart();
  assert.equal(next.login(), 'new');
  assert.equal(next.writes.length, 0);
});

test('a rejected cookie does not block the following login or its flush', async () => {
  const s = start();
  s.regular = [cookie('rejected', 'bad'), cookie('active')];
  await s.service.preserveRegularSessionCookies();
  const next = s.coldStart();
  next.rejectedName = 'bad';
  await next.ability.restoreRegularSessionCookies();
  assert.equal(next.login(), 'active');
  assert.ok(next.flushes > 0);
});

test('an empty jar reported during teardown cannot erase the last good snapshot', async () => {
  const s = await withSavedSession();
  s.regular = [];
  s.ability.onBackground();
  await tick();
  assert.equal((await s.restart()).login(), 'active');
});

test('an incomplete foreground read cannot erase a login while the engine still has cookies', async () => {
  const s = await (await withSavedSession()).restart();
  s.emptyRead = true;
  s.service.checkpointRegularCookies();
  await tick();
  assert.equal((await s.restart()).login(), 'active');
});

test('an empty foreground read finishing after teardown cannot clear the last snapshot', async () => {
  const s = await (await withSavedSession()).restart();
  s.regular = [];
  s.hold = true;
  s.service.checkpointRegularCookies();
  s.ability.onBackground();
  await tick();
  assert.equal(s.pending.length, 2);
  s.pending.forEach(read => read.finish());
  await tick();
  assert.equal((await s.restart()).login(), 'active');
});

for (const empty of [false, true]) {
  test('foreground logout clears the old snapshot ' + (empty ? 'when the jar is empty' : 'with cookies remaining'), async () => {
    const s = await (await withSavedSession()).restart();
    s.regular = empty ? [] : [persistent()];
    s.service.checkpointRegularCookies();
    await tick();
    assert.equal((await s.restart()).login(), undefined);
  });
}

test('site close clears origin storage without clearing regular cookies', () => {
  const s = start();
  s.regular = [cookie('active')];
  const origin = 'https://www.search.test';
  assert.equal(s.service.clearSiteDataOnClose(origin, origin + '/').hasError, false);
  assert.deepEqual(s.origins, [origin]);
  assert.deepEqual(s.clears, []);
  assert.equal(s.login(), 'active');
});

for (const keep of [false, true]) {
  test('startup cleanup isolates regular cookies with private cookie retention ' + (keep ? 'on' : 'off'), async () => {
    const s = start();
    s.regular = [cookie('regular')];
    s.private = [cookie('private')];
    await s.service.preserveRegularSessionCookies();
    assert.equal((await s.service.clearPrivateSessionData(keep)).hasError, false);
    const next = await s.restart();
    await next.cleanPrivateOnStartup(keep);
    assert.deepEqual(next.clears, [true]);
    assert.equal(next.login(), 'regular');
    assert.equal(next.private.length, 0);
    const restored = await next.service.restorePreservedPrivateModeCookies();
    assert.equal(restored.hasError, false);
    assert.equal(next.private[0]?.value, keep ? 'private' : undefined);
    assert.equal(next.login(), 'regular');
  });
}

async function expectPrivateRestore(state, count) {
  const result = await state.service.restorePreservedPrivateModeCookies();
  assert.equal(result.hasError, false);
  assert.equal(result.restoredCookieCount, count);
}

test('a second startup cannot clear or roll back a private login active in another window', async () => {
  const s = start();
  await s.cleanPrivateOnStartup(true);
  s.private = [cookie('previous')];
  assert.equal((await s.service.savePreservedPrivateModeCookies()).savedCookieCount, 1);
  s.private = [cookie('live')];
  await s.cleanPrivateOnStartup(true, 'w2');
  assert.deepEqual(s.clears, [true]);
  await expectPrivateRestore(s, 0);
  assert.equal(s.private[0]?.value, 'live');
});

test('private retention keeps the first of 601 cookies without leaking it into regular browsing', async () => {
  const s = start();
  s.private = [cookie('active')];
  for (let i = 1; i <= 600; i++) s.private.push(cookie('item', 'name', 'd' + i + '.test'));
  assert.equal((await s.service.clearPrivateSessionData(true)).hasError, false);
  assert.equal(s.private.length, 0);
  const next = await s.restart();
  await next.cleanPrivateOnStartup(true);
  await expectPrivateRestore(next, 601);
  assert.equal(next.private.find(c => c.name === 'login')?.value, 'active');
  assert.ok(next.writes.every(write => write.incognito));
  assert.equal(next.regular.length, 0);
});

test('disabling retention on private close removes a previously saved private login only', async () => {
  const s = await withSavedSession();
  s.private = [cookie('private')];
  assert.equal((await s.service.savePreservedPrivateModeCookies()).savedCookieCount, 1);
  assert.equal((await s.service.clearPrivateSessionData(false)).hasError, false);
  assert.equal(s.private.length, 0);
  const next = await s.restart();
  await expectPrivateRestore(next, 0);
  assert.equal(next.login(), 'active');
});

for (const pending of ['none', 'save', 'restore']) {
  const when = pending === 'none' ? 'after a save' : 'during a ' + pending;
  test('settings clears only private cookies ' + when, async () => {
    const s = await withSavedSession();
    s.private = [cookie('old')];
    assert.equal((await s.service.savePreservedPrivateModeCookies()).savedCookieCount, 1);
    let clearing;
    if (pending === 'restore') {
      s.private = [];
      s.afterRead = () => { clearing = s.clearPrivateCookies(); };
      await expectPrivateRestore(s, 0);
      assert.equal(s.writes.length, 0);
    } else {
      s.hold = pending === 'save';
      const saving = s.hold ? s.service.savePreservedPrivateModeCookies() : undefined;
      clearing = s.clearPrivateCookies();
      await clearing;
      if (saving) {
        assert.equal(s.pending.length, 1);
        s.pending[0].finish();
        const saved = await saving;
        assert.equal(saved.hasError, false);
        assert.equal(saved.savedCookieCount, 0);
      }
    }
    assert.equal((await clearing).hasError, false);
    assert.deepEqual(s.clears, [true]);
    assert.equal(s.private.length, 0);
    const next = await s.restart();
    await expectPrivateRestore(next, 0);
    assert.equal(next.private.length, 0);
    assert.equal(next.login(), 'active');
  });
}

test('a regular foreground write uses async Preferences I/O and cannot undo a later clear', async () => {
  const s = start();
  let resume;
  s.pauseFlush = new Promise(resolve => { resume = resolve; });
  s.regular = [cookie('old')];
  s.pageEvent();
  await tick();
  assert.equal(s.asyncFlushes, 1);
  assert.equal(s.synchronousFlushes, 0);
  const cleared = s.settings.clearSelectedSiteData({ clearCookies: true }, false);
  await tick();
  resume();
  assert.equal((await cleared).hasError, false);
  assert.equal((await s.restart()).login(), undefined);
});

test('legacy JSON and multipart snapshots round trip without splitting Unicode or leaking stale parts', async () => {
  const s = start();
  const file = 'aira_regular_session_cookie_snapshot';
  const key = 'session_cookie_snapshot';
  s.disk.preferences.set(file, new Map([[key, JSON.stringify({ updatedAt: 1, cookies: [cookie('legacy')] })]]));
  assert.equal((await s.restart()).login(), 'legacy');
  const huge = '字'.repeat(6 * 1024 * 1024);
  const row = cookie(huge, 'large');
  // Force a surrogate pair to straddle the first 4 Mi-code-unit boundary.
  const prefix = JSON.stringify({ updatedAt: Date.UTC(2026, 0, 1), cookies: [row] }).indexOf(huge);
  const split = 4 * 1024 * 1024 - prefix - 1;
  row.value = huge.slice(0, split) + '😀' + huge.slice(split);
  const save = list => s.repository.saveSnapshot(list, s.repository.beginCapture());
  assert.equal(await save([row, cookie('active')]), 2);
  assert.ok(s.disk.preferences.get(file).size > 1);
  const snapshot = await s.coldStart().repository.readSnapshot();
  assert.ok(snapshot.cookies[0]?.value === row.value);
  assert.equal(snapshot.cookies[1].value, 'active');
  await save([cookie('new')]);
  assert.equal(s.disk.preferences.get(file).size, 1);
  assert.equal((await s.restart()).login(), 'new');
  await save([row]);
  await s.settings.clearSelectedSiteData({ clearCookies: true }, false);
  assert.equal(s.disk.preferences.get(file).size, 0);
});

test('private restoration cannot read the old cache while a clear waits for a foreground flush', async () => {
  const s = start();
  let resume;
  s.pauseFlush = new Promise(resolve => { resume = resolve; });
  s.private = [cookie('old')];
  const saving = s.service.savePreservedPrivateModeCookies();
  await tick();
  const clearing = s.clearPrivateCookies();
  await tick();
  const restore = s.service.restorePreservedPrivateModeCookies();
  await tick();
  resume();
  await Promise.all([saving, clearing, restore]);
  assert.equal(s.private.length, 0);
  assert.equal(s.writes.length, 0);
});

test('a transient restore failure followed by an unrelated page does not overwrite the saved login', async () => {
  const s = (await withSavedSession()).coldStart();
  s.failOpen = true;
  await s.ability.restoreRegularSessionCookies();
  s.failOpen = false;
  s.regular = [persistent()];
  s.pageEvent();
  await tick();
  assert.equal((await s.restart()).login(), 'active');
});

test('an empty teardown waits for an earlier valid foreground flush to finish', async () => {
  const s = start();
  let resume;
  s.pauseFlush = new Promise(resolve => { resume = resolve; });
  s.regular = [cookie('active')];
  s.pageEvent();
  await tick();
  s.emptyRead = true;
  let closed = false;
  const closing = s.ability.onDestroy().then(() => { closed = true; });
  await tick();
  const closedBeforeFlush = closed;
  resume();
  await closing;
  assert.equal(closedBeforeFlush, false);
  assert.equal((await s.restart()).login(), 'active');
});

test('a logout removing the last cookie during the throttle window survives a quick close', async () => {
  const s = start();
  s.regular = [cookie('active')];
  s.pageEvent();
  await tick();
  s.regular = [];
  s.pageEvent();
  await tick();
  await s.ability.onDestroy();
  assert.equal((await s.restart()).login(), undefined);
});

test('closing the last private tab in one window respects private tabs in other windows', async () => {
  const s = start();
  const deps = { DocumentViewerService: class {}, sharedBrowserHttpsFirstNavigationService: unrelated };
  for (const file of ['common/models/BrowserModels', 'core/browser/BrowserProfileBoundaryService',
    'core/browser/BrowserPrivateProfileLifecycleCoordinator', 'app/runtime/BrowserWindowRuntime',
    'core/browser/BrowserPrivateSessionCleanupCoordinator']) Object.assign(deps, load(file, deps));
  const windows = deps.BrowserWindowRuntime;
  windows.registeredWindowIds = ['w1', 'w2'];
  windows.windowSessions = { w1: { hasPrivateTabs: () => true }, w2: { hasPrivateTabs: () => true } };
  const cleaned = [];
  const cleanup = new deps.BrowserPrivateSessionCleanupCoordinator({
    resolveSiteDataControlService: () => s.service, resolveSnapshotStore: () => unrelated,
    resolveSiteControlsRuntimeCoordinator: () => ({ getRelatedOriginCount: () => 0, clearPrivateProtectionSession: noop }),
    resolveExternalNavigationRuntimeStateCoordinator: () => ({ resolveDuplicateUrl: () => '' }),
    resolveDownloadConfirmOverlayCoordinator: () => unrelated, resolvePageFindCoordinator: () => unrelated,
    resolveWebCapabilityPromptApplicationCoordinator: () => unrelated, resolveSitePolicyService: () => unrelated,
    resolveDownloadRuntimeService: () => ({ clearPrivateDownloadSessionForWindow: id => cleaned.push(id) }),
    resolveTabPreviewCoordinator: () => unrelated,
    privateProfileLifecycleCoordinator: new deps.BrowserPrivateProfileLifecycleCoordinator(),
    preferencesRepository: { getPreferences: () => ({ general: { privateModePreserveCookiesOnClose: false } }) }
  }, { readFacts: () => ({ tabs: [], currentWindowId: 'w1', hasPrivateTabsInOtherWindows: windows.hasPrivateTabsOutside('w1') }) });
  s.private = [cookie('live')];
  await cleanup.runLastPrivateTabClosedCleanup('profile-main', 'closing');
  assert.equal(s.private[0]?.value, 'live');
  assert.deepEqual(cleaned, ['w1']);
  await cleanup.runExplicitPrivateModeExitCleanup('profile-main', ['closing']);
  assert.equal(s.private.length, 0);
  s.private = [cookie('live')];
  windows.unregisterWindow('w2');
  await cleanup.runLastPrivateTabClosedCleanup('profile-main', 'closing');
  assert.equal(s.private.length, 0);
});

for (const access of ['unlocked', 'denied', 'superseded']) {
  test('reopening a saved private page restores cookies only after access is ' + access, async () => {
    const previous = start();
    previous.private = [cookie('kept')];
    await previous.service.clearPrivateSessionData(true);
    const s = previous.coldStart();
    await s.cleanPrivateOnStartup(true);
    const deps = { sharedBrowserContinuationCoordinator: unrelated };
    for (const file of ['common/models/BrowserModels', 'core/browser/BrowserProfileBoundaryService',
      'core/browser/BrowserPrivateProfileLifecycleCoordinator', 'core/browser/BrowserTabSwitchCoordinator',
      'core/browser/BrowserStartupTabRestoreCoordinator']) Object.assign(deps, load(file, deps));
    let unlock;
    const permission = new Promise(resolve => { unlock = resolve; });
    const switcher = Object.assign(Object.create(deps.BrowserTabSwitchCoordinator.prototype), {
      dependencies: {
        privateModeLockCoordinator: { ensureUnlocked: () => permission },
        privateProfileLifecycleCoordinator: new deps.BrowserPrivateProfileLifecycleCoordinator(),
        privateProfileCookieLifecycleHost: {
          isPreserveCookiesOnCloseEnabled: () => true,
          restorePreservedPrivateModeCookies: () => s.service.restorePreservedPrivateModeCookies()
        }
      }
    });
    let applied;
    const startup = Object.assign(Object.create(deps.BrowserStartupTabRestoreCoordinator.prototype), {
      startupRestoreGeneration: 1,
      dependencies: { tabSwitchCoordinator: switcher },
      applyRestoreResult: result => { applied = { home: result.openHomeSurface, value: s.private[0]?.value }; }
    });
    const tab = { id: 'p', privacyMode: 'private', dataScope: 'session_ephemeral' };
    const result = { tabs: [tab], activeTabId: tab.id, openHomeSurface: false };
    const ready = startup.applyPrivateRestoreAfterCleanup(result, tab, 1, Promise.resolve());
    await tick();
    assert.equal(applied, undefined);
    assert.equal(s.private.length, 0);
    if (access === 'superseded') startup.startupRestoreGeneration++;
    unlock(access !== 'denied');
    await ready;
    if (access === 'superseded') assert.equal(applied, undefined);
    else assert.deepEqual(applied, { home: access === 'denied', value: access === 'unlocked' ? 'kept' : undefined });
    assert.equal(s.writes.length, access === 'unlocked' ? 1 : 0);
  });
}
