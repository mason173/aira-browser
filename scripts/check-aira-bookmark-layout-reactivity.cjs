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

function compiledBookmarkView(name, globals) {
  const file = path.join(path.dirname(compiledPage), '../components/bookmarks', name + '.ts');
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

const compiledBar = path.join(path.dirname(compiledPage), '../components/browser/BrowserLargeScreenBookmarkBar.ts');
const barSource = fs.readFileSync(compiledBar, 'utf8');

test('folder and overflow entries anchor independent native menus alongside the drag/context actions', () => {
  assert.ok(barSource.includes('Row.bindMenu(this.folderMenuOpen,'), 'folder contents must use their own menu anchor');
  assert.ok(barSource.includes('Button.bindMenu(this.overflowMenuOpen,'), 'overflow must use the same native menu');
  assert.ok(barSource.includes('Button.bindContextMenuWithResponse('), 'the button must keep its context menu');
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
    TextOverflow: { Ellipsis: 1 },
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
  const code = ts.transpileModule(barSource + '\nexport { BrowserLargeScreenBookmarkFolderCascade };', {
    compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 }
  }).outputText;
  const exports = {};
  vm.runInNewContext(code, { exports, require: () => globals, ...globals }, { filename: compiledBar });
  const opened = [];
  let firstComponent;
  const view = Object.create(exports.BrowserLargeScreenBookmarkFolderCascade.prototype);
  Object.defineProperties(view, {
    rootFolderId: { value: 'toolbar-folder', writable: true }, rootItems: { value: children.get('toolbar-folder') },
    privateMode: { value: true }, storedBookmarkStatsVersion: { value: 1 },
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
  view.forEachUpdateFunction = (_id, nodes, build) => nodes.forEach(build);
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
