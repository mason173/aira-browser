'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const { test } = require('node:test');
const ts = require('./lib/deveco-typescript.cjs');
const root = path.resolve(__dirname, '../AiraBrowser/entry/src/main/ets');

function createRuntime() {
  const cache = new Map();
  const values = new Map();
  const storage = new Map();
  let durable = new Map();
  let failFlush = false;
  const store = {
    getSync: (key, fallback) => values.has(key) ? values.get(key) : fallback,
    putSync: (key, value) => values.set(key, value),
    flushSync() {
      if (failFlush) throw new Error('disk failure');
      durable = new Map(values);
    }
  };
  const overrides = {
    'app/runtime/AppRuntimeContext': { AppRuntimeContext: { getApplicationContext: () => ({}) } },
    'core/resources/AppResourceText': { resolveAppResourceText: text => text },
    'services/bookmarks/BookmarkHtmlTransferService': { BookmarkHtmlTransferService: class {} },
    'services/privacy/BrowserPrivacyEffectPolicyService': {
      BrowserPrivacyEffectPolicyService: class {
        decide() { return { outcome: 'allow' }; }
        resolveDataPolicyForBoundary() { return { persistentReadAllowed: true, persistentWriteAllowed: true }; }
      }
    },
    'core/browser/BrowserProfileBoundaryService': {
      BrowserProfileBoundaryService: class { buildBoundary(boundary) { return boundary; } }
    },
    'core/browser/BrowserNativeTabSceneService': {
      browserNativeTabSceneService: {
        parseBookmarkRoute: () => ({ folderId: '', query: '' }),
        buildBookmarkRoute: () => 'aira://bookmarks'
      }
    }
  };
  function load(relative) {
    if (overrides[relative]) return overrides[relative];
    if (cache.has(relative)) return cache.get(relative);
    const filename = path.resolve(root, relative + '.ets');
    const module = { exports: {} };
    vm.runInNewContext(ts.transpileModule(fs.readFileSync(filename, 'utf8'), {
      compilerOptions: { target: ts.ScriptTarget.ES2020, module: ts.ModuleKind.CommonJS }
    }).outputText, {
      module, exports: module.exports, $r: id => id,
      AppStorage: { get: key => storage.get(key), setOrCreate: (key, value) => storage.set(key, value) },
      require: id => {
        if (id === '@kit.LocalizationKit') return { intl: { Collator: Intl.Collator } };
        if (id === '@kit.ArkData') return { preferences: { getPreferencesSync: () => store } };
        assert.ok(id.startsWith('.'), `Unexpected platform import: ${id}`);
        return load(path.relative(root, path.resolve(path.dirname(filename), id)));
      }
    }, { filename });
    cache.set(relative, module.exports);
    return module.exports;
  }
  return { load, values, storage, get durable() { return durable; }, set failFlush(value) { failFlush = value; } };
}

function node(id, title, position, createdAt, type = 'bookmark') {
  return { id, title, position, createdAt, type, parentId: 'folder', updatedAt: 999,
    sync: { state: 'synced', updatedAt: 999 } };
}
const ids = rows => Array.from(rows, row => row.id);

test('all five views keep folders first and never alter the stored order or sync metadata', () => {
  const runtime = createRuntime();
  const sorter = new (runtime.load('services/bookmarks/BookmarkDisplaySortService').BookmarkDisplaySortService)();
  const rows = [node('z', 'Zulu', 0, 10), node('a', 'Alpha', 1, 30),
    node('f2', 'Folder 2', 2, 20, 'folder'), node('f1', 'Folder 1', 3, 40, 'folder')];
  const before = JSON.stringify(rows);
  const expected = {
    manual: ['f2', 'f1', 'z', 'a'], newest: ['f1', 'f2', 'a', 'z'], oldest: ['f2', 'f1', 'z', 'a'],
    name_asc: ['f1', 'f2', 'a', 'z'], name_desc: ['f2', 'f1', 'z', 'a']
  };
  for (const [mode, order] of Object.entries(expected)) {
    assert.deepEqual(ids(sorter.sort(rows, mode)), order);
    assert.equal(JSON.stringify(rows), before);
  }
  assert.deepEqual(ids(sorter.sort(sorter.sort(rows, 'newest'), 'manual')), expected.manual);
});

test('names use pinyin, ignore case, compare numbers naturally, and keep equal keys deterministic', () => {
  const sorter = new (createRuntime().load('services/bookmarks/BookmarkDisplaySortService').BookmarkDisplaySortService)();
  assert.deepEqual(ids(sorter.sort([node('zhong', '中', 0, 1), node('a', '阿', 1, 1),
    node('bei', '北', 2, 1)], 'name_asc')), ['a', 'bei', 'zhong']);
  assert.deepEqual(ids(sorter.sort([node('ten', 'Item 10', 0, 1), node('two', 'item 2', 1, 1),
    node('first', 'ITEM 2', 2, 1)], 'name_asc')), ['two', 'first', 'ten']);
  assert.deepEqual(ids(sorter.sort([node('b', 'Same', 1, 1), node('a', 'same', 1, 1)], 'name_asc')), ['a', 'b']);
});

test('regular and private preferences survive a new repository instance and reject corrupt values', () => {
  const runtime = createRuntime();
  const { BookmarkSortPreferencesRepository } = runtime.load('data/bookmarks/BookmarkSortPreferencesRepository');
  const first = new BookmarkSortPreferencesRepository();
  assert.equal(first.getMode('regular'), 'manual');
  first.setMode('regular', 'newest');
  first.setMode('private', 'name_desc');
  const reopened = new BookmarkSortPreferencesRepository();
  assert.equal(reopened.getMode('regular'), 'newest');
  assert.equal(reopened.getMode('private'), 'name_desc');
  assert.equal(runtime.durable.get('regular'), 'newest');
  assert.equal(runtime.durable.get('private'), 'name_desc');
  assert.equal(runtime.storage.get('bookmarkSortPreferencesRevision'), 2);
  runtime.values.set('regular', 'invalid');
  assert.equal(reopened.getMode('regular'), 'manual');
});

test('failed persistence restores the previous preference and publishes no success revision', () => {
  const runtime = createRuntime();
  const repository = runtime.load('data/bookmarks/BookmarkSortPreferencesRepository').sharedBookmarkSortPreferencesRepository;
  repository.setMode('regular', 'oldest');
  runtime.failFlush = true;
  assert.throws(() => repository.setMode('regular', 'name_asc'), /disk failure/);
  assert.equal(repository.getMode('regular'), 'oldest');
  assert.equal(runtime.durable.get('regular'), 'oldest');
  assert.equal(runtime.storage.get('bookmarkSortPreferencesRevision'), 1);
});

function managementFixture(runtime) {
  const { BookmarkManagementFeature, BookmarkManagementBoundary } = runtime.load('features/bookmarks/BookmarkManagementFeature');
  const rows = [node('z', 'Zulu', 0, 10), node('a', 'Alpha', 1, 30)];
  const source = { setScope() {}, listDisplayChildren: () => rows, searchBookmarks: () => rows };
  let mutations = 0;
  const feature = new BookmarkManagementFeature(source, { reorderChildren: async () => { mutations++; return rows; } });
  feature.configure(new BookmarkManagementBoundary('profile_persistent', 'regular'), 'regular');
  return { feature, rows, get mutations() { return mutations; } };
}

test('management sorts folder contents, preserves collection roots and searches, and guards late reorder commits', async () => {
  const runtime = createRuntime();
  const prefs = runtime.load('data/bookmarks/BookmarkSortPreferencesRepository').sharedBookmarkSortPreferencesRepository;
  const fixture = managementFixture(runtime);
  prefs.setMode('regular', 'newest');
  assert.deepEqual(ids(fixture.feature.listDisplayChildren('folder')), ['a', 'z']);
  assert.deepEqual(ids(fixture.feature.listDisplayChildren(undefined)), ['z', 'a']);
  assert.deepEqual(ids(fixture.feature.searchBookmarks('anything', 500)), ['z', 'a']);
  await fixture.feature.reorderChildren({ parentId: 'folder', childIds: ['a', 'z'] });
  assert.equal(fixture.mutations, 0);
  prefs.setMode('regular', 'manual');
  await fixture.feature.reorderChildren({ parentId: 'folder', childIds: ['a', 'z'] });
  assert.equal(fixture.mutations, 1);
});

test('mobile search keeps match order, while previews, renames, and exiting search use the selected view', () => {
  const runtime = createRuntime();
  const prefs = runtime.load('data/bookmarks/BookmarkSortPreferencesRepository').sharedBookmarkSortPreferencesRepository;
  const { feature, rows } = managementFixture(runtime);
  const model = new (runtime.load('core/bookmarks/BookmarkManagerSearchViewModel').BookmarkManagerSearchViewModel)(feature);
  prefs.setMode('regular', 'name_asc');
  assert.deepEqual(ids(model.setCurrentFolderNodes(rows).nodes), ['a', 'z']);
  assert.deepEqual(ids(model.replaceNode({ ...rows[0], title: 'Aardvark' }).nodes), ['z', 'a']);
  model.enterSearchMode();
  assert.deepEqual(ids(model.setQuery('query').nodes), ['z', 'a']);
  assert.deepEqual(ids(model.exitSearchMode().nodes), ['z', 'a']);
  prefs.setMode('regular', 'manual');
  assert.deepEqual(ids(model.setCurrentFolderNodes(rows).nodes), ['z', 'a']);
});

test('the header places five exclusive sort choices between creating a folder and selecting items', () => {
  const runtime = createRuntime();
  const model = new (runtime.load('core/bookmarks/BookmarkManagerHeaderActionViewModel').BookmarkManagerHeaderActionViewModel)();
  let selected;
  const context = { isSelectionMode: false, isSearchMode: false, hasCurrentFolder: true,
    canEnterSelectionMode: true, isTransferBusy: false, sortMode: 'newest' };
  let addCount = 0;
  const handlers = { openSearch() {}, addBookmark() { addCount += 1; }, createFolder() {}, enterSelectionMode() {}, importBookmarks() {},
    exportBookmarks() {}, selectSortMode: mode => { selected = mode; } };
  const actions = model.buildActions(context, handlers);
  const [, add, folder, sort, multiSelect] = actions;
  assert.equal(add.label, 'app.string.bookmark_add_title');
  add.action();
  assert.equal(addCount, 1);
  assert.equal(folder.label, 'app.string.bookmark_new_folder');
  assert.equal(sort.label, 'app.string.bookmark_sort_order');
  assert.equal(multiSelect.label, 'app.string.ui_multi_select');
  assert.equal(sort.labelInfo, 'app.string.bookmark_sort_newest');
  assert.equal(sort.options.length, 5);
  assert.equal(sort.options.filter(option => option.selected).length, 1);
  sort.options[4].action();
  assert.equal(selected, 'name_desc');
  assert.equal(model.buildActions({ ...context, isSearchMode: true }, handlers).length, 0);
});

async function desktopFixture() {
  const runtime = createRuntime();
  const prefs = runtime.load('data/bookmarks/BookmarkSortPreferencesRepository').sharedBookmarkSortPreferencesRepository;
  const { InMemoryBookmarkRepository, BOOKMARK_TOOLBAR_ROOT_ID: rootId, PRIVATE_BOOKMARK_TOOLBAR_ROOT_ID: privateId } =
    runtime.load('data/repositories/BookmarkRepositoryCore');
  const { BookmarksFeature } = runtime.load('features/bookmarks/BookmarksFeature');
  const { BookmarkMutationService } = runtime.load('services/bookmarks/BookmarkMutationService');
  const { BookmarkManagementFeature, BookmarkManagementBoundary } = runtime.load('features/bookmarks/BookmarkManagementFeature');
  const { BookmarkWorkspaceSessionCoordinator } = runtime.load('core/bookmarks/BookmarkWorkspaceSessionCoordinator');
  const { BookmarkWorkspaceDrag } = runtime.load('core/bookmarks/DesktopBookmarkDrag');
  const repository = new InMemoryBookmarkRepository();
  const folder = (id, parentId, position = 0) => ({ ...node(id, id, position, 1, 'folder'), parentId });
  const link = (id, position, parentId = rootId) => ({
    ...node(id, id, position, position + 1), parentId, url: 'https://example.com/' + id
  });
  await repository.replaceAllScopes({
    roots: [], nodes: [folder(rootId), link('a', 0), folder('dir', rootId, 1), link('b', 2), link('c', 3),
      link('child', 0, 'dir'), folder('nested', 'dir', 1)]
  }, { roots: [], nodes: [{ ...folder(privateId), scope: 'private' }] });
  const feature = new BookmarkManagementFeature(new BookmarksFeature(repository), new BookmarkMutationService(repository));
  const coordinator = new BookmarkWorkspaceSessionCoordinator(feature,
    new BookmarkManagementBoundary('profile_persistent', 'regular'));
  const initial = await coordinator.activate('regular');
  assert.equal(initial.message, '');
  function drag(first, ...more) {
    coordinator.selectNode(first);
    for (const id of more) coordinator.selectNode(id, 'toggle');
    const selection = coordinator.getSnapshot().selectedNodeIds;
    assert.deepEqual(Array.from(selection), [first, ...more]);
    return selection;
  }
  function hitTest(selection, canReorder = true) {
    const session = new BookmarkWorkspaceDrag(coordinator.getSnapshot().rows, selection, canReorder);
    return y => session.resolveTarget(y, 52, 2);
  }
  const drop = (selection, anchorId, placement) => coordinator.dropSelection(selection, { anchorId, placement });
  const stored = (parent = rootId) => ids(repository.listChildren(parent));
  return { prefs, repository, rootId, privateId, feature, coordinator, drag, hitTest, drop, stored };
}

test('desktop pointer distinguishes bookmark halves, folder edges, centers and row gaps', async () => {
  const { drag, hitTest } = await desktopFixture();
  const at = hitTest(drag('c'));
  assert.deepEqual({ ...at(25) }, { anchorId: 'a', placement: 'before', indicatorTop: 0 });
  assert.deepEqual({ ...at(26) }, { anchorId: 'a', placement: 'after', indicatorTop: 52 });
  assert.deepEqual(at(53), at(26), 'the gap shares the insertion line');
  assert.deepEqual({ ...at(54 + 12) }, { anchorId: 'dir', placement: 'before', indicatorTop: 52 });
  assert.deepEqual({ ...at(54 + 26) }, { anchorId: 'dir', placement: 'inside' });
  assert.deepEqual({ ...at(54 + 39) }, { anchorId: 'dir', placement: 'after', indicatorTop: 106 });
  assert.equal(at(108 + 40), undefined, 'already after b');
  assert.equal(at(162 + 26), undefined, 'over the selection itself');
  const sorted = hitTest(drag('c'), false);
  assert.deepEqual({ ...sorted(54 + 1) }, { anchorId: 'dir', placement: 'inside' });
  assert.equal(sorted(25), undefined);
  assert.equal(sorted(300), undefined);
});

test('empty space below the list appends a split selection even if it contains the last row', async () => {
  const { coordinator, drag, hitTest, stored } = await desktopFixture();
  assert.equal(hitTest(drag('b', 'c'))(300), undefined, 'already at the end');
  const selection = drag('c', 'a');
  const target = hitTest(selection)(300);
  assert.deepEqual({ ...target }, { anchorId: 'b', placement: 'after', indicatorTop: 214 });
  await coordinator.dropSelection(selection, target);
  assert.deepEqual(stored(), ['dir', 'b', 'a', 'c']);
});

test('a desktop tab remounted during a drop receives the settled order', async () => {
  const { coordinator, drag, drop } = await desktopFixture();
  const saving = drop(drag('a'), 'c', 'after');
  assert.equal(coordinator.getSnapshot().busy, true);
  const [saved, resumed] = await Promise.all([saving, coordinator.activate('regular')]);
  assert.equal(resumed.busy, false);
  assert.deepEqual(ids(resumed.rows), ['dir', 'b', 'c', 'a']);
  assert.deepEqual(ids(resumed.rows), ids(saved.rows));
});

test('desktop manual order matches the bar and drops above or below mixed rows persist in both directions', async () => {
  const { coordinator, feature, rootId, drag, drop, stored } = await desktopFixture();
  assert.deepEqual(ids(coordinator.getSnapshot().rows), ['a', 'dir', 'b', 'c']);
  assert.deepEqual(ids(feature.listDisplayChildren(rootId)), ['dir', 'a', 'b', 'c'], 'phone stays folders first');
  const down = await drop(drag('a'), 'b', 'after');
  assert.deepEqual(ids(down.rows), ['dir', 'b', 'a', 'c']);
  assert.deepEqual(stored(), ids(down.rows));
  const up = await drop(drag('c'), 'dir', 'before');
  assert.deepEqual(ids(up.rows), ['c', 'dir', 'b', 'a']);
  assert.deepEqual(stored(), ids(up.rows));
});

test('sidebar reorders the open folder among its siblings without disturbing its contents or selection', async () => {
  const { coordinator, rootId, stored } = await desktopFixture();
  const second = (await coordinator.createFolder('Second')).rows.at(-1).id;
  coordinator.selectFolder('dir');
  coordinator.selectNode('child');
  const target = { anchorId: second, placement: 'after' };
  assert.equal(coordinator.canDropFolder('dir', target), true);
  const saving = coordinator.dropFolder('dir', target);
  const [result, resumed] = await Promise.all([saving, coordinator.activate('regular')]);
  assert.deepEqual(stored(), ['a', 'b', 'c', second, 'dir']);
  assert.deepEqual(ids(result.folders), [rootId, second, 'dir', 'nested']);
  assert.deepEqual(ids(resumed.folders), ids(result.folders));
  assert.equal(result.currentFolderId, 'dir');
  assert.deepEqual(ids(result.rows), ['child', 'nested']);
  assert.deepEqual(Array.from(result.selectedNodeIds), ['child']);
  await coordinator.dropFolder('dir', { anchorId: second, placement: 'before' });
  assert.deepEqual(stored(), ['a', 'b', 'c', 'dir', second]);
});

test('sidebar can move an open subtree into another folder while preserving the visible selection', async () => {
  const { coordinator, prefs, stored } = await desktopFixture();
  const second = (await coordinator.createFolder('Second')).rows.at(-1).id;
  coordinator.selectFolder('dir');
  coordinator.selectNode('child');
  prefs.setMode('regular', 'newest');
  coordinator.refreshPresentation();
  const target = { anchorId: second, placement: 'inside' };
  assert.equal(coordinator.canDropFolder('dir', target), true);
  const result = await coordinator.dropFolder('dir', target);
  assert.deepEqual(stored(second), ['dir']);
  assert.deepEqual(stored('dir'), ['child', 'nested']);
  assert.equal(result.currentFolderId, 'dir');
  assert.deepEqual(Array.from(result.selectedNodeIds), ['child']);
  assert.equal(result.folders.find(row => row.id === 'dir').depth, 2);
  assert.equal(coordinator.canDropFolder('dir', target), false);
});

test('sidebar rejects stale, cyclic, cross-scope, non-sibling and visually unchanged drops', async () => {
  const { coordinator, prefs, repository, rootId, privateId } = await desktopFixture();
  const second = (await coordinator.createFolder('Second')).rows.at(-1).id;
  coordinator.selectFolder('dir');
  async function reject(source, anchorId, placement) {
    const target = { anchorId, placement };
    const before = repository.getChangeGeneration();
    assert.equal(coordinator.canDropFolder(source, target), false);
    await coordinator.dropFolder(source, target);
    assert.equal(repository.getChangeGeneration(), before);
  }
  await reject('dir', second, 'before'); // b and c are invisible in the tree
  await reject(second, 'dir', 'after');
  await reject('dir', 'nested', 'inside');
  await reject('dir', 'dir', 'inside');
  await reject('dir', privateId, 'inside');
  await reject(rootId, second, 'inside');
  await reject('dir', 'b', 'after');
  await reject('nested', second, 'after');
  prefs.setMode('regular', 'name_asc');
  await reject('dir', second, 'after');
  prefs.setMode('regular', 'manual');
  coordinator.setQuery('example');
  await reject('dir', second, 'after');
  coordinator.setQuery('');
  assert.equal(coordinator.canDropFolder('dir', { anchorId: second, placement: 'after' }), true);
  await repository.deleteNode(second);
  await reject('dir', second, 'after');
  await reject(second, 'dir', 'inside');
});

test('noncontiguous desktop selection keeps list order, including folders and their subtrees', async () => {
  const { coordinator, drag, drop, stored } = await desktopFixture();
  const result = await drop(drag('c', 'dir'), 'a', 'before');
  assert.deepEqual(ids(result.rows), ['dir', 'c', 'a', 'b']);
  assert.deepEqual(stored(), ids(result.rows));
  assert.deepEqual(stored('dir'), ['child', 'nested']);
  await drop(drag('b'), 'dir', 'inside');
  assert.deepEqual(stored(), ['dir', 'c', 'a']);
  assert.deepEqual(ids(coordinator.selectFolder('dir').rows), ['child', 'nested', 'b']);
  await drop(drag('nested'), 'b', 'after');
  assert.deepEqual(stored('dir'), ['child', 'b', 'nested']);
  assert.deepEqual(stored(), ['dir', 'c', 'a']);
});

test('desktop rejects unchanged, cyclic, wrong-scope and stale drops without writing', async () => {
  const { drag, drop, repository, privateId } = await desktopFixture();
  const before = repository.getChangeGeneration();
  await drop(drag('a'), 'dir', 'before');
  await drop(drag('b'), 'dir', 'after');
  await drop(drag('a'), 'a', 'after');
  await drop(drag('dir'), 'nested', 'inside');
  await drop(drag('a'), privateId, 'inside');
  const stale = drag('a');
  drag('b');
  await drop(stale, 'c', 'after');
  assert.equal(repository.getChangeGeneration(), before);
});

test('desktop drops rebase on the current siblings and ignore an anchor deleted during the drag', async () => {
  const { repository, rootId, drag, drop, stored } = await desktopFixture();
  const selection = drag('a');
  await repository.reorderChildren({ parentId: rootId, childIds: ['a', 'c', 'dir', 'b'] });
  await drop(selection, 'c', 'after');
  assert.deepEqual(stored(), ['c', 'a', 'dir', 'b']);
  const next = drag('b');
  await repository.deleteNode('c');
  const before = repository.getChangeGeneration();
  await drop(next, 'c', 'before');
  assert.equal(repository.getChangeGeneration(), before);
});

test('desktop positional drops are ignored in sorted views and searches before any mutation', async () => {
  const { coordinator, prefs, repository, drag, drop } = await desktopFixture();
  const before = repository.getChangeGeneration();
  prefs.setMode('regular', 'newest');
  assert.deepEqual(ids(coordinator.refreshPresentation().rows), ['dir', 'c', 'b', 'a']);
  await drop(drag('a'), 'c', 'after');
  prefs.setMode('regular', 'manual');
  coordinator.setQuery('example');
  await drop(drag('a'), 'c', 'after');
  assert.equal(repository.getChangeGeneration(), before);
});

test('sorted desktop folder drops preserve existing siblings while still moving from another folder', async () => {
  const { coordinator, prefs, repository, rootId, drag, drop, stored } = await desktopFixture();
  prefs.setMode('regular', 'newest');
  coordinator.refreshPresentation();
  const before = repository.getChangeGeneration();
  await drop(drag('a'), rootId, 'inside');
  assert.equal(repository.getChangeGeneration(), before);
  coordinator.setQuery('example');
  const result = await drop(drag('a', 'child'), rootId, 'inside');
  assert.equal(result.message, '');
  assert.deepEqual(stored(), ['a', 'dir', 'b', 'c', 'child']);
  assert.deepEqual(stored('dir'), ['nested']);
});

test('desktop reorder failure keeps the committed rows and allows retry', async () => {
  const { drag, drop, repository, stored } = await desktopFixture();
  const reorder = repository.reorderChildren;
  repository.reorderChildren = async () => { throw new Error('disk failure'); };
  const failed = await drop(drag('a'), 'c', 'after');
  assert.ok(failed.message);
  assert.equal(failed.busy, false);
  assert.deepEqual(stored(), ['a', 'dir', 'b', 'c']);
  assert.deepEqual(ids(failed.rows), stored());
  repository.reorderChildren = reorder;
  const retried = await drop(drag('a'), 'c', 'after');
  assert.equal(retried.message, '');
  assert.deepEqual(stored(), ['dir', 'b', 'c', 'a']);
});

test('all localized sort labels are present and unique', () => {
  const resourceRoot = path.resolve(root, '../resources');
  const names = ['order', 'manual', 'newest', 'oldest', 'name_asc', 'name_desc', 'manual_drag_hint'];
  for (const locale of ['base', 'zh_CN', 'en_US', 'zh_Hant']) {
    const entries = JSON.parse(fs.readFileSync(path.join(resourceRoot, locale, 'element/string.json'), 'utf8')).string;
    for (const name of names) {
      const matches = entries.filter(entry => entry.name === `bookmark_sort_${name}`);
      assert.equal(matches.length, 1, `${locale}: ${name}`);
      assert.ok(matches[0].value.length > 0);
    }
  }
});
