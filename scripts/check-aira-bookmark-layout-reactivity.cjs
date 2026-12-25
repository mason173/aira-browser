'use strict';

// Run after Hvigor compilation: replay the emitted ArkUI creation/update callback.
// A source-only scroll-controller mock cannot catch a captured @Builder argument.
// Usage: node scripts/check-aira-bookmark-layout-reactivity.cjs [debug|release]
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const { test } = require('node:test');
const ts = require('./lib/deveco-typescript.cjs');
const root = path.resolve(__dirname, '..');
const mode = process.argv[2] || 'debug';
assert.ok(['debug', 'release'].includes(mode), 'Expected a Hvigor build mode');
const etsRoot = path.join(root, 'AiraBrowser/entry/src/main/ets');
const compiledPage = path.join(root, 'AiraBrowser/entry/build/default/cache/default',
  `default@CompileArkTS/esmodule/${mode}/entry/src/main/ets/app/pages/BookmarkManagerPage.ts`);
assert.ok(fs.existsSync(compiledPage), 'Compile the app with Hvigor before replaying its ArkUI updates');
const source = fs.readFileSync(compiledPage, 'utf8');
const method = source.match(/    private buildList\([\s\S]*?(?=\n    private )/);
assert.ok(method, 'The compiled page must expose its list presentation builder');
const layout = fs.readFileSync(path.join(etsRoot, 'app/components/bookmarks/BookmarkManagerImmersiveHost.ets'), 'utf8');
const scaffold = fs.readFileSync(path.join(etsRoot, 'app/components/common/ManagementHdsScaffold.ets'), 'utf8');
const titleLayout = [
  scaffold.match(/const MANAGEMENT_TITLE_ACTION_TOP_INSET[^;]+;/)[0],
  scaffold.match(/const MANAGEMENT_IMMERSIVE_TITLE_HEIGHT[^;]+;/)[0],
  scaffold.match(/export function resolveManagementImmersiveTitleBottomInset[\s\S]*?\n\}/)[0]
].join('\n');
const layoutFunctions = layout.slice(layout.indexOf('const BOOKMARK_IMMERSIVE'), layout.indexOf('@Component'));
const compiledProbe = ts.transpileModule(`${titleLayout}\n${layoutFunctions}\nexport class Probe {\n${method[0]}\n}`, {
  compilerOptions: { target: ts.ScriptTarget.ES2020, module: ts.ModuleKind.CommonJS }
}).outputText;

function mount(folderId, isSearchMode = false) {
  let update;
  let presentation;
  const module = { exports: {} };
  const record = props => {
    presentation = {
      showRootTabs: props.showRootTabs,
      isSearchMode: props.isSearchMode,
      contentTopInset: props.contentTopInset,
      tabsTopInset: props.tabsTopInset
    };
  };
  vm.runInNewContext(compiledProbe, {
    module, exports: module.exports,
    BookmarkManagerPages: class { constructor(_parent, props) { record(props); } },
    ViewPU: { create() {} }, ObservedObject: { GetRawObject: value => value }
  }, { filename: compiledPage });
  const page = new module.exports.Probe();
  page.topSafeInsetVp = 39;
  page.currentFolderId = folderId;
  page.bookmarkSearchState = { isSearchMode };
  page.shouldShowRootTabs = () => page.currentFolderId.length === 0 && !page.bookmarkSearchState.isSearchMode;
  page.observeComponentCreation2 = callback => { update = callback; callback(1, true); };
  page.updateStateVarsOfChildByElmtId = (_id, props) => record(props);
  // Also supports replaying the old compiled builder to demonstrate the regression:
  // the parent updates, but the callback retains this initial by-value layout object.
  if (/buildList\(layout:/.test(method[0])) {
    page.buildList({
      contentTopInset: module.exports.resolveBookmarkManagerContentTopInset(
        page.topSafeInsetVp, isSearchMode, page.shouldShowRootTabs()),
      tabsTopInset: 99
    });
  } else {
    page.buildList();
  }
  return { page, read: () => presentation, refresh: () => update(1, false) };
}

test('compiled page adds tab clearance when leaving a restored bookmark folder', () => {
  const view = mount('restored-folder');
  assert.equal(view.read().contentTopInset, 107);
  view.page.currentFolderId = '';
  view.refresh();
  assert.equal(view.read().showRootTabs, true);
  assert.equal(view.read().contentTopInset, 147, 'root list must gain the missing 40vp below its tabs');
  assert.equal(view.read().contentTopInset - view.read().tabsTopInset, 48);
});

for (const folderId of ['', 'restored-folder']) {
  test(`compiled ${folderId ? 'folder' : 'root'} page updates clearance when opening and closing search`, () => {
    const view = mount(folderId);
    view.page.bookmarkSearchState = { isSearchMode: true };
    view.refresh();
    assert.equal(view.read().showRootTabs, false);
    assert.equal(view.read().contentTopInset, 119);
    view.page.bookmarkSearchState = { isSearchMode: false };
    view.refresh();
    assert.equal(view.read().contentTopInset, folderId ? 107 : 147);
  });
}

test('compiled page updates both tab and list positions when the top safe area changes', () => {
  const view = mount('');
  view.page.topSafeInsetVp = 55;
  view.refresh();
  assert.equal(view.read().tabsTopInset, 115);
  assert.equal(view.read().contentTopInset, 163);
});

test('compiled desktop bookmark popup does not bind again when the draft changes', () => {
  const popupPath = path.join(path.dirname(compiledPage), '../components/browser/BrowserLargeScreenBookmarkPopover.ts');
  const popupSource = fs.readFileSync(popupPath, 'utf8');
  const renderButton = popupSource.match(/    initialRender\(\) \{\n        this\.observeComponentCreation2\([\s\S]*?\}, Button\);/);
  assert.ok(renderButton, 'The compiled desktop bookmark button must expose its popup binding');
  const code = ts.transpileModule(`export class Probe {\n${renderButton[0]}\n    }\n}`, {
    compilerOptions: { target: ts.ScriptTarget.ES2020, module: ts.ModuleKind.CommonJS }
  }).outputText;
  let popup;
  const ignore = () => {};
  const module = { exports: {} };
  const button = new Proxy({ bindPopup: (_visible, options) => { popup = options; } }, {
    get: (methods, key) => methods[key] ?? ignore
  });
  vm.runInNewContext(code, {
    module, exports: module.exports, Button: button, ButtonType: { Circle: 0 }, Placement: { BottomRight: 0 },
    LARGE_SCREEN_BOOKMARK_BUTTON_SIZE_VP: 28, LARGE_SCREEN_BOOKMARK_TARGET_SPACE_VP: 6,
    LARGE_SCREEN_BOOKMARK_POPUP_RADIUS_VP: 16
  }, { filename: popupPath });
  const view = new module.exports.Probe();
  view.popupVisible = true;
  view.observeComponentCreation2 = callback => callback(1, true);
  view.buildBookmarkPopup = ignore;
  view.resolvePopupWidth = () => 360;
  let sessionReads = 0;
  const session = { active: true, draft: { saving: false } };
  Object.defineProperty(view, 'session', { get: () => { sessionReads++; return session; } });
  view.initialRender();
  assert.equal(sessionReads, 0, 'the popup anchor must not depend on the form snapshot');

  let dismissed = 0;
  const dismissal = { dismiss: () => { dismissed++; } };
  session.draft.saving = true;
  popup.onWillDismiss(dismissal);
  assert.equal(dismissed, 0);
  session.draft.saving = false;
  popup.onWillDismiss(dismissal);
  assert.equal(dismissed, 1);
});

function compiledBookmarkView(name, globals, relative = name) {
  const file = path.join(path.dirname(compiledPage), '../components/bookmarks', relative + '.ts');
  const code = ts.transpileModule(fs.readFileSync(file, 'utf8'), {
    compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 }
  }).outputText;
  const exports = {};
  vm.runInNewContext(code, { exports, require: () => globals, ...globals }, { filename: file });
  return exports[name];
}

const ignore = () => {};
function component(methods = {}) {
  return new Proxy(methods, { get: (target, key) => target[key] ?? ignore });
}

test('folder snapshots and edits to the other field do not write into a native bookmark input', () => {
  const writes = [];
  const dirty = new Set();
  let rendering;
  class Property {
    constructor(value, view, name) {
      this.value = value;
      this.view = view;
      this.name = name;
      this.readers = new Set();
    }
    get() {
      if (rendering) this.readers.add(rendering);
      return this.value;
    }
    set(value) {
      if (Object.is(this.value, value)) return;
      this.value = value;
      for (const reader of this.readers) dirty.add(reader);
      this.view.watches.get(this.name)?.call(this.view);
    }
    reset(value) { this.set(value); }
  }
  const inputs = [];
  let input;
  const TextInput = component({
    create({ text }) {
      input = { binding: text };
      if (rendering) inputs.push(input);
      writes.push(text?.value ?? text);
    },
    onChange(handler) { input.onChange = handler; }
  });
  class ViewPU {
    watches = new Map();
    declareWatch(name, handler) { this.watches.set(name, handler); }
    createStorageProp(key, value, name) { return new Property(value, this, name); }
    observeComponentCreation2(callback, type) {
      if (type !== TextInput) return;
      rendering = callback;
      callback(1, true);
      rendering = undefined;
    }
  }
  const Form = compiledBookmarkView('BookmarkAddForm', {
    ViewPU, Scroller: class {}, Column: component(), TextInput, InputType: { URL: 1 },
    ObservedPropertySimplePU: Property, SynchedPropertyObjectOneWayPU: Property,
    SynchedPropertySimpleOneWayPU: Property
  });
  let draft = { title: '当前网页', url: 'https://example.com', folderId: '', saving: false };
  const form = new Form(null, { draft });
  form.buildLabel = form.buildError = ignore;
  form.aboutToAppear?.();
  form.buildTitleField();
  form.buildUrlField();
  assert.deepEqual(writes.splice(0), [draft.title, draft.url]);

  function refresh(changes) {
    draft = { ...draft, ...changes };
    form.draft = draft;
    for (const update of dirty) update(1, false);
    dirty.clear();
    return writes.splice(0);
  }
  assert.deepEqual(refresh({ folderId: 'loaded' }), [], 'folder loading must leave both native buffers alone');
  let edit;
  form.onAction = action => { edit = action; };
  inputs[0].onChange(draft.title, { offset: draft.title.length, value: 'gai' });
  assert.equal(edit.type, 'edit_title');
  assert.equal(edit.value, draft.title, 'the draft only receives committed text');
  assert.deepEqual(refresh({ title: edit.value }), []);
  inputs[0].binding.changeEvent('改名');
  inputs[0].onChange('改名');
  assert.equal(edit.value, '改名');
  assert.deepEqual(refresh({ title: edit.value }), ['改名']);
  inputs[1].binding.changeEvent('https://example.com/a');
  inputs[1].onChange('https://example.com/a');
  assert.equal(edit.type, 'edit_url');
  assert.deepEqual(refresh({ url: edit.value }), ['https://example.com/a']);
  assert.deepEqual(refresh({}), [], 'an echoed snapshot must leave the caret and composing text alone');
  assert.deepEqual(refresh({ title: '下一页', url: 'https://other.example' }), ['下一页', 'https://other.example']);
});

test('desktop manager sheet binding is independent of the editable bookmark draft', () => {
  let draftReads = 0;
  let bound = false;
  const Sheet = compiledBookmarkView('BookmarkManagerAddSheet', {
    ViewPU: class {}, SheetType: { BOTTOM: 0 }, SheetKeyboardAvoidMode: { TRANSLATE_AND_RESIZE: 0 },
    Column: component({ bindSheet: () => { bound = true; } }), applyDesktopDialogSheetChrome: options => options
  });
  const view = Object.create(Sheet.prototype);
  Object.defineProperties(view, {
    initialFolderId: { value: 'folder' }, layoutMode: { value: 'large_screen' },
    draft: { get: () => { draftReads++; return { choosingFolder: false }; } }
  });
  view.observeComponentCreation2 = callback => callback(1, true);
  view.initialRender();
  assert.equal(bound, true);
  assert.equal(draftReads, 0, 'editing either input must not invalidate the native sheet binding');
});

test('overflow keeps ancestors fixed through diagonal travel, scrolling, deep folders and Back', () => {
  const timers = new Map();
  let next = 0;
  const globals = {
    ViewPU: class {}, BOOKMARK_TOOLBAR_ROOT_ID: 'root',
    setTimeout(callback) { timers.set(++next, callback); return next; },
    clearTimeout(id) { timers.delete(id); }
  };
  const flush = () => {
    const callbacks = [...timers.values()];
    timers.clear();
    callbacks.forEach(run => run());
  };
  for (const name of ['BrowserDesktopMenuPresentationTokens', 'BrowserLargeScreenOverflowFlyoutViewModel']) {
    const source = fs.readFileSync(path.join(etsRoot, 'core/browser', name + '.ets'), 'utf8');
    const code = ts.transpileModule(source, {
      compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 }
    }).outputText;
    vm.runInNewContext(code, { exports: globals, require: () => globals, ...globals });
  }
  for (const width of [480, 660, 752, 900, 1024, 1280, 1920]) {
    const layout = globals.resolveDesktopOverflowLayout(width);
    assert.ok(layout.popupWidth <= width && layout.columnLimit >= 1);
    assert.equal(layout.menuWidth + layout.columnLimit * (layout.columnWidth +
      globals.BROWSER_LARGE_SCREEN_OVERFLOW_FLYOUT_GAP_VP) + globals.BROWSER_DESKTOP_MENU_SHADOW_BLEED_VP,
    layout.popupWidth);
  }
  assert.equal(globals.resolveDesktopOverflowLayout(752).columnLimit, 2, 'two compact columns still fit');
  const Toolbar = compiledBookmarkView('BrowserLargeScreenNavigationToolbarSurface', {
    ...globals, resolveAppResourceText: () => '', createBookmarkAddDraft: () => ({}),
    BrowserSearchEngineChromePresentation: class {}
  }, '../browser/BrowserLargeScreenNavigationToolbarSurface');
  const toolbar = Object.create(Toolbar.prototype);
  for (const [name, value] of Object.entries({
    overflowMenuVisible: true, hoveredOverflowActionId: '', overflowFlyoutKind: '', insideOverflowFlyout: false,
    overflowHover: new globals.DesktopMenuHover()
  })) Object.defineProperty(toolbar, name, { value, writable: true });
  toolbar.handlePointerOverflowHover('openBookmarks', true);
  flush();
  assert.equal(toolbar.overflowFlyoutKind, 'bookmarks');
  toolbar.handlePointerOverflowHover('openBookmarks', false);
  toolbar.handlePointerOverflowHover('history', true);
  toolbar.handleOverflowFlyoutHover(true);
  toolbar.handlePointerOverflowHover('history', false);
  flush();
  assert.equal(toolbar.overflowFlyoutKind, 'bookmarks', 'crossing history into the panel keeps bookmarks open');
  toolbar.handlePointerOverflowHover('downloads', true);
  toolbar.handleOverflowFlyoutHover(false);
  flush();
  assert.equal(toolbar.overflowFlyoutKind, '', 'leaving onto a plain action closes the previous panel');
  toolbar.handlePointerOverflowHover('openBookmarks', true);
  toolbar.closeOverflowMenu();
  flush();
  assert.equal(toolbar.overflowFlyoutKind, '', 'closing the popup cancels a pending open');
  const Host = compiledBookmarkView('BrowserLargeScreenOverflowFlyoutHost', globals,
    '../browser/BrowserLargeScreenOverflowFlyout');
  const view = Object.create(Host.prototype);
  for (const [name, value] of Object.entries({
    columnLimit: 3, maxHeightVp: 400, triggerTopVp: 44, bookmarkPath: [], bookmarkColumnOffsets: [],
    columnScrollOffsets: new Map(), folderHover: new globals.DesktopMenuHover(), hoveredBookmarkId: '',
    canAddBookmark: false, privateMode: false, prepareVersion: 0
  })) Object.defineProperty(view, name, { value, writable: true });
  view.bookmarkItems = id => Array.from({ length: ['root', 'long'].includes(id) ? 40 : 2 });
  const hover = (parent, id, index = 0, enter = true) =>
    view.handleBookmarkHover(parent, { id, folder: true }, index, enter);
  const columns = () => Array.from(globals.visibleBookmarkColumns('root', view.bookmarkPath, view.columnLimit));
  view.rememberColumnScroll('root', 44);
  view.rememberColumnScroll('root', 88);
  hover('root', 'a', 4);
  assert.deepEqual(columns(), ['root']);
  flush();
  assert.equal(view.columnOffset('a'), 190.5);
  hover('a', 'b');
  flush();
  const offset = view.columnOffset('b');
  hover('root', 'neighbor', 5);
  hover('root', 'neighbor', 5, false);
  hover('a', 'b');
  flush();
  assert.deepEqual(columns(), ['b', 'a', 'root']);
  assert.equal(view.columnOffset('b'), offset);
  hover('b', 'c');
  flush();
  assert.deepEqual(columns(), ['b', 'a', 'root'], 'no recursive replacement under a stationary mouse');
  view.handleBookmarkClick('b', { id: 'c', folder: true }, 0);
  assert.deepEqual(columns(), ['c', 'a', 'root']);
  view.dispatchCommand('back');
  assert.deepEqual(columns(), ['b', 'a', 'root']);
  hover('root', 'long', 6);
  flush();
  assert.deepEqual(columns(), ['long', 'root']);
  assert.equal(view.columnOffset('long'), 0, 'a full-height submenu stays inside the available height');
  view.rememberColumnScroll('root', 90);
  assert.deepEqual(columns(), ['root']);
  hover('root', 'late');
  view.aboutToDisappear();
  flush();
  assert.deepEqual(columns(), ['root']);
});

const compiledBar = path.join(path.dirname(compiledPage), '../components/browser/BrowserLargeScreenBookmarkBar.ts');
const barSource = fs.readFileSync(compiledBar, 'utf8');

function compiledBarViews(globals) {
  const code = ts.transpileModule(
    barSource + '\nexport { BrowserLargeScreenBookmarkBarEntry, BrowserLargeScreenBookmarkFolderCascade };', {
      compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 }
    }).outputText;
  const exports = {};
  vm.runInNewContext(code, { exports, require: () => globals, ...globals }, { filename: compiledBar });
  return exports;
}

test('folder and overflow entries anchor independent native menus alongside the drag/context actions', () => {
  assert.ok(barSource.includes('Row.bindMenu(this.folderMenuOpen,'), 'folder contents must use their own menu anchor');
  assert.ok(barSource.includes('Button.bindMenu(this.overflowMenuOpen,'), 'overflow must use the same native menu');
  assert.ok(barSource.includes('Button.bindContextMenuWithResponse('), 'the button must keep its context menu');
});

test('full-chip folder anchors follow available space and overflow prefers the right edge', () => {
  const modelSource = fs.readFileSync(path.join(etsRoot, 'core/browser/BrowserDesktopBookmarkBarViewModel.ets'), 'utf8');
  const model = {};
  vm.runInNewContext(ts.transpileModule(modelSource, {
    compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 }
  }).outputText, { exports: model, require: () => ({}) });
  const viewModel = new model.BrowserDesktopBookmarkBarViewModel({});
  const visibleItems = ['A', 'B', 'C'].map(id => ({ id, type: 'folder', title: id }));
  const alignRight = (id, width) => viewModel.alignFolderMenuRight({ visibleItems }, id, width, 216);
  assert.equal(alignRight('A', 330), false);
  assert.equal(alignRight('C', 330), true);
  assert.equal(alignRight('C', 600), false);
  assert.equal(alignRight('A', 210), false, 'neither side fits, prefer the side with more space');
  let options;
  let click;
  const child = { id: 'child', type: 'bookmark', parentId: 'C', scope: 'regular', title: 'renamed' };
  const bindMenu = (_open, _builder, menu) => { options = menu; };
  const { BrowserLargeScreenBookmarkBarEntry: Entry, BrowserLargeScreenBookmarkBar: Bar } = compiledBarViews({
    ViewPU: class { static create() {} }, AiraIcon: class {}, If: component(), Text: component(),
    Button: component({ bindMenu, onClick(fn) { click = fn; }, padding(value) { assert.equal(value, 0); } }),
    Row: component({ bindMenu, width(value) { assert.equal(value, '100%'); } }),
    DESKTOP_BOOKMARK_BAR_LAYOUT: model.DESKTOP_BOOKMARK_BAR_LAYOUT,
    Placement: { BottomLeft: 'left', BottomRight: 'right' }, LengthMetrics: { vp: value => value },
    ModalMode: { TARGET_WINDOW: 'target' }, HitTestMode: {}, ButtonType: {}, ButtonStyleMode: {},
    MenuPreviewMode: {}, TextOverflow: {}, resolveAppResourceText: value => value,
    buildBrowserDesktopMenuOptions: input => input,
    sharedBookmarkRepository: { findNodeById: id => id === child.id ? child : undefined }
  });
  const entry = Object.create(Entry.prototype);
  Object.defineProperties(entry, {
    node: { value: visibleItems[2] }, alignFolderMenuRight: { value: alignRight('C', 330), writable: true },
    folderMenuOpen: { value: true }, itemWidthVp: { value: viewModel.resolveItemWidth(visibleItems[2]) },
    dragging: { value: false }, primaryTextColor: { value: '#111' }
  });
  entry.observeComponentCreation2 = callback => callback(1, true);
  entry.ifElseBranchUpdateFunction = (_id, build) => build();
  entry.initialRender();
  assert.equal(options.placement, 'right');
  assert.equal(options.targetSpace, (model.DESKTOP_BOOKMARK_BAR_LAYOUT.heightVp - 28) / 2);
  assert.equal(options.showInSubWindow, undefined);
  assert.equal(options.modalMode, 'target');
  entry.alignFolderMenuRight = alignRight('C', 600);
  entry.initialRender();
  assert.equal(options.placement, 'left');
  const bar = Object.create(Bar.prototype);
  Object.defineProperties(bar, {
    openFolderMenuId: { value: 'C', writable: true }, overflowMenuOpen: { value: false, writable: true },
    storedSecondaryTextColor: { value: '#555' }, privateMode: { value: true, writable: true }
  });
  bar.observeComponentCreation2 = entry.observeComponentCreation2;
  bar.buildOverflowEntry();
  assert.equal(options.placement, 'right');
  click();
  assert.equal(bar.openFolderMenuId, '');
  assert.equal(bar.overflowMenuOpen, true);
  options.onWillDisappear();
  assert.equal(bar.overflowMenuOpen, false);
  const opened = [];
  bar.onAction = action => opened.push(action.node);
  bar.openMenuBookmark(child);
  assert.deepEqual(opened, [], 'a late callback cannot open a regular bookmark in a private tab');
  bar.privateMode = false;
  bar.openMenuBookmark({ ...child, parentId: 'moved' });
  bar.openMenuBookmark({ ...child, id: 'deleted' });
  assert.deepEqual(opened, []);
  bar.openMenuBookmark({ ...child, title: 'old title' });
  assert.deepEqual(opened, [child]);
});

test('each depth supplies its own side menu and a deep bookmark opens only on activation', () => {
  const folder = (id) => ({ id, type: 'folder', title: id, sync: {} });
  const bookmark = (id) => ({ ...folder(id), type: 'bookmark' });
  const target = bookmark('target');
  const children = new Map([
    ['toolbar-folder', [folder('APP'), folder('PT')]],
    ['APP', [folder('tools'), ...Array.from({ length: 15 }, (_, i) => bookmark(String(i)))]],
    ['PT', [bookmark('other')]], ['tools', [target, { ...bookmark('gone'), sync: { deletedAt: 1 } }]]
  ]);
  let items;
  let mode;
  const rejectHoverOverride = () => assert.fail('native menu items must own pointer travel between columns');
  const globals = {
    ViewPU: class { static create() {} }, AiraIcon: class {}, If: component(), ForEach: component(),
    Row: component({ onHover: rejectHoverOverride }), Text: component(), SymbolGlyph: component(),
    TextOverflow: { Ellipsis: 1 }, HitTestMode: { None: 0 },
    Menu: component({ create() { items = []; }, subMenuExpandingMode(value) { mode = value; } }),
    MenuItem: component({
      create(content) {
        items.push({});
        if (typeof content === 'function') content();
      },
      subMenuBuilder(builder) { items.at(-1).submenu = builder; },
      enabled(value) { items.at(-1).enabled = value; },
      onClick(click) { items.at(-1).click = click; },
      onHover: rejectHoverOverride
    }),
    SubMenuExpandingMode: { SIDE_EXPAND: 'side' },
    resolveAppResourceText: value => value, resolveBrowserDesktopMenuSurfaceColor: () => '#fff',
    sharedBookmarkRepository: { listChildren(id, scope) {
      assert.equal(scope, 'private');
      return children.get(id) ?? [];
    } }
  };
  const exports = compiledBarViews(globals);
  const opened = [];
  let firstComponent;
  const view = Object.create(exports.BrowserLargeScreenBookmarkFolderCascade.prototype);
  Object.defineProperties(view, {
    rootFolderId: { value: 'toolbar-folder', writable: true }, rootItems: { value: children.get('toolbar-folder') },
    privateMode: { value: true }, storedBookmarkStatsVersion: { value: 1, writable: true },
    storedSecondaryTextColor: { value: '#555' }, storedPrimaryTextColor: { value: '#111' }
  });
  view.observeComponentCreation2 = (callback, type) => {
    if (!firstComponent) {
      assert.equal(type, globals.Menu, 'each column must render in its own native menu');
      firstComponent = type;
    }
    callback(1, true);
  };
  view.ifElseBranchUpdateFunction = (_id, build) => build();
  view.forEachUpdateFunction = (_id, nodes, build, key) => nodes.forEach(node => {
    build(node);
    items.at(-1).key = key(node);
  });
  view.onOpenBookmark = node => opened.push(node.id);
  function render(build) {
    mode = undefined;
    firstComponent = undefined;
    build();
    assert.equal(mode, 'side');
    return items;
  }
  for (const rootId of ['toolbar-folder', '']) {
    view.rootFolderId = rootId;
    const root = render(() => view.initialRender());
    view.storedBookmarkStatsVersion++;
    assert.equal(render(() => view.initialRender())[0].key, root[0].key,
      'an unrelated bookmark change must not destroy the open submenu anchor');
    const app = render(root[0].submenu);
    const deep = render(app[0].submenu);
    assert.equal(app.length, 16);
    assert.equal(deep.length, 1);
    assert.deepEqual(opened, []);
    deep[0].click();
    assert.deepEqual(opened.splice(0), ['target']);
    const sibling = render(root[1].submenu);
    assert.equal(sibling.length, 1);
    sibling[0].click();
    assert.deepEqual(opened.splice(0), ['other']);
  }
  view.rootFolderId = 'empty';
  assert.deepEqual(render(() => view.initialRender()), [{ enabled: false }]);
});

test('compiled desktop bookmark drag draws the insertion marker and keeps the actual bookmark row in its preview', () => {
  const rows = [];
  const labels = [];
  const dots = [];
  const Row = component({
    create: () => rows.push({}), width: width => { rows.at(-1).width = width; },
    height: height => { rows.at(-1).height = height; },
    translate: value => { rows.at(-1).y = value.y; },
    backgroundColor: color => { rows.at(-1).color = color; },
    layoutWeight: weight => { rows.at(-1).weight = weight; },
    zIndex: z => { rows.at(-1).z = z; },
    hitTestBehavior: hit => { rows.at(-1).hit = hit; }
  });
  const Workspace = compiledBookmarkView('BookmarkLargeScreenWorkspace', {
    ViewPU: class {}, Row, Circle: component({ fill: color => dots.push(color) }), If: component(),
    Text: component({ create: label => labels.push(label) }), Column: component(), Stack: component(),
    Alignment: {}, HorizontalAlign: {}, VerticalAlign: {}, HitTestMode: { None: 'ignore' }, FontWeight: {},
    ShadowStyle: {}, TextOverflow: {}, ObservedObject: { GetRawObject: value => value },
    resolveBookmarkNodeDisplayTitle: (_id, title) => title, MANAGEMENT_LARGE_SCREEN_ROW_INSET: 14,
    MANAGEMENT_LARGE_SCREEN_ROW_RADIUS: 10
  });
  const view = Object.create(Workspace.prototype);
  const bookmark = { id: 'a', title: 'Alpha', url: 'https://a.example/', type: 'bookmark' };
  const state = { previewRecord: bookmark, storedAccentColor: '#0A59F7', storedControlBackgroundColor: '#ddd',
    storedSurfaceBackgroundColor: '#fff', storedPrimaryTextColor: '#111', storedSecondaryTextColor: '#555',
    storedDividerColor: '#ddd', dropIndicatorTop: 106, pointer: { records: { width: 800 } } };
  for (const [key, value] of Object.entries(state)) Object.defineProperty(view, key, { value, writable: true });
  view.observeComponentCreation2 = build => build(1, true);
  view.ifElseBranchUpdateFunction = (_index, build) => build();
  view.buildRecordInsertion();
  assert.deepEqual(dots, ['#0A59F7']);
  assert.deepEqual(rows[0], { width: '100%', height: 8, y: 103, z: 5, hit: 'ignore' });
  assert.deepEqual(rows[1], { height: 3, weight: 1, color: '#0A59F7' });
  rows.length = 0;
  view.buildDragPreview(false);
  assert.equal(rows[0].height, 52);
  assert.equal(rows[0].width, 400);
  assert.deepEqual(labels, ['A', 'Alpha', 'https://a.example/']);
});

const touchInput = {
  SourceType: { Mouse: 1, TouchScreen: 2 },
  TouchType: { Down: 0, Move: 1, Up: 2, Cancel: 3 }
};

function finger(type, y, x = 360, second = false) {
  const point = { id: 4, windowX: x, windowY: y };
  return { source: touchInput.SourceType.TouchScreen, type: touchInput.TouchType[type],
    touches: second ? [point, { ...point, id: 9 }] : type === 'Up' ? [] : [point], changedTouches: [point] };
}

test('compiled phone rows distinguish scrolling, a stationary menu and a long-press reorder', async () => {
  let touch, row, timer;
  const writes = [], menus = [];
  const nodes = ['a', 'b', 'c'].map(id => ({ id, title: id, type: 'bookmark' }));
  const BookmarkTouchDrag = compiledBookmarkView('BookmarkTouchDrag', touchInput);
  const Reorder = compiledBookmarkView('BookmarkEditReorderService', {}, '../../../services/bookmarks/BookmarkEditReorderService');
  const List = component({ onTouch(fn) { touch = fn; } });
  const WebsiteRecordRow = class { constructor(_view, props) { row = props; } };
  const Phone = compiledBookmarkView('BookmarkRecordList', {
    ...touchInput, List, WebsiteRecordRow, LazyForEach: component(), ViewPU: class { static create() {} },
    RECORD_LIST_ROW_HEIGHT: 64, RECORD_LIST_ROW_HORIZONTAL_INSET: 8, RECORD_LIST_ROW_FAVICON_SIZE: 24,
    RECORD_LIST_ROW_FAVICON_SLOT_SIZE: 40, RECORD_LIST_ROW_FAVICON_CONTENT_RATIO: 1, RECORD_LIST_ROW_FALLBACK_FONT_SIZE: 14,
    EdgeEffect: {}, BarState: {}, SafeAreaType: {}, SafeAreaEdge: {}, Curve: {}, browserSheetHeaderBlurModifier: ignore,
    Context: { animateTo: (_options, apply) => apply() }, resolveBookmarkNodeDisplayTitle: id => id,
    isBookmarkRootNodeId: id => id === 'root', setTimeout: fn => { timer = fn; return 1; }, clearTimeout: ignore
  });
  const view = Object.create(Phone.prototype);
  const state = { canReorder: true, isSelectionMode: false, draggingNodeId: '', droppingNodeId: '', dragOffsetY: 0,
    dragCurrentIndex: -1, dragOriginalIndex: -1, reorderCommitInProgress: false, contentStartOffset: 0,
    clipToViewport: false, headerBlurRadius: 0, contextMenuNodeId: '', pressedNodeId: '', storedSiteIconCornerRadiusRatio: 0 };
  for (const [key, value] of Object.entries(state)) Object.defineProperty(view, key, { value, writable: true });
  Object.assign(view, {
    touchDrag: new BookmarkTouchDrag(), editReorderService: new Reorder(), listHeight: 0,
    dropTimer: -1, autoScrollTimer: -1, scroller: { offset: () => ({ yOffset: 0 }) },
    observeComponentCreation2: fn => fn(1, true), getIconPathById: ignore, getIconPixelMap: ignore,
    resolveNodeFallbackLabel: ignore, resolveSubtitle: ignore, getIconSourceRevision: ignore,
    onUpdatePressedNode: ignore, performReorderFeedback: ignore, onReorderApplied: ignore,
    onOpenContextMenu: id => menus.push(id), onOpenNode: () => assert.fail('unexpected open'),
    dataSource: { totalCount: () => nodes.length, getData: i => nodes[i], replaceNodes: ignore },
    onReorderNodes: async ids => { writes.push(Array.from(ids)); return nodes; }
  });
  view.initialRender();
  view.buildBookmarkCardRow(nodes[0], 0);
  touch(finger('Down', 100));
  touch(finger('Move', 230));
  touch(finger('Up', 230));
  assert.equal(view.draggingNodeId, '', 'a swipe before recognition scrolls normally');
  touch(finger('Down', 100));
  row.onOpenMenu();
  assert.deepEqual(menus, []);
  touch(finger('Move', 103));
  touch(finger('Up', 103));
  assert.deepEqual(menus, ['a']);
  for (const end of ['Cancel', 'Up']) {
    touch(finger('Down', 100));
    row.onOpenMenu();
    touch(finger('Move', 234));
    assert.equal(view.dragCurrentIndex, 2);
    touch(finger(end, 234));
    if (end === 'Cancel') {
      assert.equal(timer, undefined);
      assert.equal(view.draggingNodeId, '');
    }
  }
  timer();
  await Promise.resolve();
  assert.deepEqual(writes, [['b', 'c', 'a']]);
  assert.deepEqual(menus, ['a']);
  view.canReorder = false;
  touch(finger('Down', 110));
  row.onOpenMenu();
  touch(finger('Move', 200));
  touch(finger('Up', 200));
  assert.deepEqual(menus, ['a', 'a']);
  assert.equal(writes.length, 1);
});

test('compiled desktop bookmark drag tracks scrolling, cancels on Escape and commits once without opening', () => {
  const drag = {};
  const file = path.join(path.dirname(compiledPage), '../../core/bookmarks/DesktopBookmarkDrag.ts');
  vm.runInNewContext(ts.transpileModule(fs.readFileSync(file, 'utf8'), {
    compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 }
  }).outputText, { exports: drag });
  const handlers = {};
  const capture = (...names) => component(Object.fromEntries(names.map(name => [name, fn => { handlers[name] = fn; }])));
  const Button = capture('onDragStart', 'onDragEnd', 'onClick', 'onMouse', 'onGestureRecognizerJudgeBegin');
  const List = capture('onAreaChange', 'onDragMove', 'onDidScroll', 'onDrop');
  const Stack = capture('onAreaChange', 'onGestureRecognizerJudgeBegin', 'onTouch');
  const Row = capture('onMouse', 'onClick');
  const If = component();
  const mouse = { ...touchInput, MouseButton: { Left: 1 }, MouseAction: { Press: 1, Release: 2 } };
  let tick;
  const Pointer = compiledBookmarkView('BookmarkWorkspacePointer', {
    ...mouse, BookmarkTouchDrag: compiledBookmarkView('BookmarkTouchDrag', touchInput),
    Scroller: class { offset() { return { yOffset: 0 }; } },
    setInterval(fn) { tick = fn; return 1; }, clearInterval() { tick = undefined; }
  });
  const Workspace = compiledBookmarkView('BookmarkLargeScreenWorkspace', {
    ...drag, ...mouse, ViewPU: class {}, If, Button, List, Stack, Column: component(), ForEach: component(),
    Row, Text: component(), ButtonType: {}, ButtonStyleMode: {}, MenuPreviewMode: {},
    Alignment: {}, PanDirection: {}, VerticalAlign: {}, GestureControl: { GestureType: { DRAG: 6 } },
    GestureJudgeResult: { REJECT: -1, CONTINUE: 0 }, BOOKMARK_MOUSE_PAN: 'bookmark-workspace-move',
    Gesture: component(), LongPressGesture: capture('onAction'), GesturePriority: {}, SourceTool: { MOUSE: 1 },
    PanGesture: capture('onActionStart', 'onActionUpdate', 'onActionEnd', 'onActionCancel'), BarState: {}, EdgeEffect: {},
    KeyCode: { KEYCODE_ESCAPE: 27 },
    KeyType: { Down: 1 }, DragBehavior: { MOVE: 1 }, DragResult: { DRAG_CANCELED: 2, DROP_ENABLED: 3, DRAG_SUCCESSFUL: 0 },
    MANAGEMENT_LARGE_SCREEN_ROW_GAP: 2, MANAGEMENT_LARGE_SCREEN_ROW_INSET: 14,
    hasAppResourceText: () => false, isBookmarkRootNodeId: () => false,
    buildBrowserDesktopMenuOptions: options => options, $r: () => ''
  });
  const rows = ['a', 'dir', 'b', 'c'].map(id => ({ id, title: id, type: id === 'dir' ? 'folder' : 'bookmark',
    url: id === 'dir' ? '' : `https://${id}.example/` }));
  const folders = ['root', 'first', 'current', 'next'].map((id, index) => ({
    id, title: id, depth: index ? 1 : 0, root: index === 0, hasChildren: false
  }));
  const snapshot = { rows, folders, currentFolderId: 'current', query: '', selectedNodeIds: ['a'] };
  const view = Object.create(Workspace.prototype);
  const state = { snapshot, bookmarkSortMode: 'manual', treeDropFolderId: '', recordDropFolderId: '',
    pointer: new Pointer(), previewPosition: undefined, treeIndicatorTop: -1, hoveredFolderId: '',
    previewRecord: undefined, gapUpperId: '', gapLowerId: '',
    dropIndicatorTop: -1, draggingTitle: '', recordContextMenuNodeId: '', hoveredNodeId: '', selectionMode: false,
    shiftPressed: false, controlPressed: false, transferBusy: false, storedAccentColor: '', storedPressedBackgroundColor: '' };
  for (const [key, value] of Object.entries(state)) Object.defineProperty(view, key, { value, writable: true });
  const writes = [];
  let opened = 0;
  let offset = 54;
  view.coordinator = {
    getSnapshot: () => snapshot, selectNode: () => snapshot,
    canMoveSelectionToFolder: id => id !== 'current', canDropFolder: (id, target) => id !== target.anchorId,
    async dropFolder(id, target) { writes.push([id, target.anchorId, target.placement]); return snapshot; },
    async dropSelection(ids, target) { writes.push([...ids, target.anchorId, target.placement]); return snapshot; }
  };
  view.getUIContext = () => ({ getContextMenuController: () => ({ close: ignore }) });
  view.recordScroller = { offset: () => ({ yOffset: offset }), scrollBy: (_x, y) => { offset += y; } };
  view.observeComponentCreation2 = (build, type) => { if ([Button, List, Stack, If].includes(type)) build(1, true); };
  view.ifElseBranchUpdateFunction = (_index, build) => build();
  view.openNode = () => { opened++; };
  view.buildRecordLeading = ignore;
  view.buildWorkspaceShell = ignore;
  view.initialRender();
  const judgePan = handlers.onGestureRecognizerJudgeBegin;
  handlers.onAreaChange({}, { globalPosition: { x: 0, y: 40 }, width: 1040, height: 480 });
  view.buildRecordWorkspace();
  view.buildRecordRow(rows[0]);
  const judgeRow = handlers.onGestureRecognizerJudgeBegin;
  assert.equal(judgeRow({ source: 1 }, { getType: () => 6 }), -1, 'native drag cannot steal mouse pan');
  assert.equal(judgeRow({ source: 2 }, { getType: () => 6 }), 0, 'native touch drag remains enabled');
  const event = { getWindowY: () => 126, setResult(result) { this.result = result; } };
  handlers.onAreaChange({}, { globalPosition: { x: 240, y: 100 }, width: 800, height: 420 });
  handlers.onDragStart(event);
  handlers.onDragMove(event);
  assert.equal(event.result, 3);
  assert.equal(event.dragBehavior, 1);
  assert.equal(view.recordDropFolderId, 'dir', '126 - 100 + 54 is the folder center');
  offset = 86;
  handlers.onDidScroll();
  assert.equal(view.recordDropFolderId, '');
  assert.equal(view.dropIndicatorTop, 20, 'the line before b is 106 - 86 vp from the viewport top');
  assert.equal(view.handleWorkspaceKeyEvent({ type: 1, keyCode: 27 }), true);
  assert.equal(view.dropIndicatorTop, -1);
  handlers.onDrop(event);
  assert.equal(event.result, 2);
  assert.deepEqual(writes, []);
  handlers.onMouse({ button: 1, action: 1 });
  handlers.onDragStart(event);
  handlers.onDrop(event);
  assert.equal(event.result, 0);
  handlers.onDragEnd();
  handlers.onDrop(event);
  assert.deepEqual(writes, [['a', 'b', 'before']]);
  handlers.onClick({ source: 1 });
  assert.equal(opened, 0);
  handlers.onMouse({ button: 1, action: 1 });
  handlers.onClick({ source: 1 });
  assert.equal(opened, 1, 'the next intentional click still opens the bookmark');

  // Replay the press and mouse pan without synthesizing system drag or long press callbacks.
  offset = 0;
  handlers.onAreaChange({}, { globalPosition: { x: 240, y: 100 }, width: 800, height: 420 });
  handlers.onMouse({ button: 1, action: 1, windowX: 360, windowY: 124 });
  const pan = (y, x = 360) => ({ source: 1, sourceTool: 1, offsetX: x - 360, offsetY: y - 124,
    fingerList: [{ globalX: x, globalY: y }] });
  const recognizer = { getTag: () => 'bookmark-workspace-move' };
  assert.equal(judgePan({ ...pan(124), axisVertical: 1 }, recognizer), -1, 'wheel remains a scroll');
  assert.equal(judgePan(pan(124), recognizer), 0);
  handlers.onActionStart(pan(131));
  assert.equal(view.dropIndicatorTop, 52, 'show the nearby boundary immediately when lifting a single bookmark');
  assert.equal(view.previewRecord, rows[0]);
  assert.equal(view.gapUpperId, 'a');
  assert.equal(view.gapLowerId, 'dir');
  handlers.onActionUpdate(pan(158));
  assert.equal(view.dropIndicatorTop, 52, 'the line persists across the adjacent unchanged gap');
  handlers.onActionUpdate(pan(180));
  assert.equal(view.dropIndicatorTop, -1, 'the folder center highlights instead of showing an insertion');
  assert.equal(view.recordDropFolderId, 'dir');
  assert.equal(view.gapUpperId + view.gapLowerId, '');
  handlers.onActionUpdate(pan(443, 767));
  const position = view.previewPosition;
  handlers.onActionUpdate(pan(445, 769));
  assert.ok(Math.abs(position.x - view.previewPosition.x) <= 2 && Math.abs(position.y - view.previewPosition.y) <= 2,
    'the preview never jumps across the pointer when approaching window edges');
  handlers.onAreaChange({}, { globalPosition: { x: 240, y: 100 }, width: 800, height: 145 });
  handlers.onActionUpdate(pan(241));
  assert.equal(view.dropIndicatorTop, 140, 'a partial last row must keep the insertion marker inside the viewport');
  handlers.onAreaChange({}, { globalPosition: { x: 240, y: 100 }, width: 800, height: 420 });
  handlers.onActionUpdate(pan(218));
  assert.equal(view.dropIndicatorTop, 106, 'left mouse drag must show an insertion line before b');
  handlers.onMouse({ button: 1, action: 2 });
  handlers.onActionEnd(pan(218));
  handlers.onActionEnd(pan(218));
  assert.equal(view.previewRecord, undefined);
  assert.equal(view.gapUpperId + view.gapLowerId, '');
  assert.deepEqual(writes.slice(1), [['a', 'b', 'before']], 'mouse release must reorder without a system drag');
  handlers.onClick({ source: 1 });
  assert.equal(opened, 1, 'mouse drop must not open the bookmark');
  assert.equal(judgePan(pan(124), recognizer), -1, 'no drag can start without a new left-button press');
  handlers.onMouse({ button: 1, action: 1, windowX: 360, windowY: 124 });
  handlers.onActionStart(pan(116));
  assert.equal(view.dropIndicatorTop, 0, 'the very first boundary is visible');
  handlers.onActionUpdate(pan(158));
  assert.equal(view.dropIndicatorTop, 52);
  handlers.onActionEnd(pan(158));
  assert.equal(writes.length, 2, 'a visible unchanged boundary never writes to storage');
  assert.equal(view.dropIndicatorTop, -1);
  handlers.onMouse({ button: 1, action: 1, windowX: 360, windowY: 124 });
  handlers.onActionStart(pan(136));
  handlers.onActionUpdate(pan(218));
  assert.equal(view.handleWorkspaceKeyEvent({ type: 1, keyCode: 27 }), true);
  handlers.onActionEnd(pan(218));
  assert.equal(view.dropIndicatorTop, -1);
  assert.equal(view.previewPosition, undefined);
  assert.equal(writes.length, 2);
  handlers.onMouse({ button: 1, action: 1, windowX: 360, windowY: 124 });
  handlers.onActionStart(pan(136));
  handlers.onActionUpdate(pan(510));
  tick();
  assert.equal(offset, 9);
  handlers.onActionEnd(pan(510, 1100));
  assert.equal(tick, undefined);
  assert.equal(writes.length, 2, 'outside the pane cancels, even at the scroll edge');
  view.pointer.measureTree({ globalPosition: { x: 12, y: 84 }, width: 214, height: 145 });
  handlers.onMouse({ button: 1, action: 1, windowX: 360, windowY: 124 });
  handlers.onActionStart(pan(136));
  handlers.onActionUpdate(pan(136, 90));
  assert.equal(view.treeDropFolderId, 'first');
  handlers.onActionEnd(pan(136, 90));
  assert.deepEqual(writes[2], ['a', 'first', 'inside']);
  view.observeComponentCreation2 = (build, type) => { if (type === Row) build(1, true); };
  view.buildFolderRow(folders[2]);
  handlers.onMouse({ button: 1, action: 1, windowX: 90, windowY: 177 });
  handlers.onActionStart(pan(169, 90));
  handlers.onActionUpdate(pan(123, 90));
  assert.equal(view.treeIndicatorTop, 33);
  handlers.onActionEnd(pan(123, 90));
  assert.deepEqual(writes[3], ['current', 'first', 'before'], 'tree moves the folder, never its selected record');
  handlers.onClick();
  assert.equal(view.treeIndicatorTop, -1);
  handlers.onMouse({ button: 1, action: 1, windowX: 90, windowY: 177 });
  handlers.onActionStart(pan(169, 90));
  handlers.onActionUpdate(pan(213, 90));
  assert.equal(view.treeDropFolderId, 'next');
  handlers.onActionCancel();
  assert.equal(view.treeDropFolderId, '');
  assert.equal(writes.length, 4, 'cancel must not move a folder into its neighbor');
  view.buildFolderRow(folders[0]);
  handlers.onMouse({ button: 1, action: 1, windowX: 90, windowY: 97 });
  assert.equal(judgePan(pan(97, 90), recognizer), -1, 'the permanent root stays fixed');

  // A finger must not depend on native drag start or a mouse event.
  const touch = handlers.onTouch;
  view.observeComponentCreation2 = (build, type) => { if (type === Button) build(1, true); };
  view.buildRecordRow(rows[0]);
  const menus = [];
  view.openRecordContextMenu = node => menus.push(node.id);
  const hold = () => handlers.onAction({ source: touchInput.SourceType.TouchScreen });
  offset = 0;
  touch(finger('Down', 124));
  hold();
  assert.equal(judgeRow({ source: 2 }, { getType: () => 6 }), -1, 'a held row owns the touch');
  assert.deepEqual(menus, []);
  touch(finger('Up', 125));
  assert.deepEqual(menus, ['a']);
  for (const end of ['Cancel', 'second finger', 'Up']) {
    touch(finger('Down', 124));
    hold();
    touch(finger('Move', 218));
    assert.equal(view.dropIndicatorTop, 106);
    assert.equal(view.previewRecord, rows[0]);
    if (end === 'second finger') touch(finger('Down', 218, 360, true));
    else touch(finger(end, 218));
    touch(finger('Up', 218));
    assert.equal(view.previewPosition, undefined);
    handlers.onClick({ source: 2 });
    assert.equal(opened, 1);
  }
  assert.deepEqual(writes.slice(4), [['a', 'b', 'before']]);
  assert.deepEqual(menus, ['a']);
  view.observeComponentCreation2 = (build, type) => { if (type === Row) build(1, true); };
  view.buildFolderRow(folders[2]);
  touch(finger('Down', 177, 90));
  hold();
  touch(finger('Move', 123, 90));
  touch(finger('Up', 123, 90));
  assert.deepEqual(writes[5], ['current', 'first', 'before']);
});
