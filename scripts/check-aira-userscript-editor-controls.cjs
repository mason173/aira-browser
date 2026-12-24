// Exercise real editor commands against the paged document, with a manually advanced frame queue.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { test } = require('node:test');
const vm = require('node:vm');
const ts = require('./lib/deveco-typescript.cjs');
const root = path.resolve(__dirname, '../AiraBrowser/entry/src/main/ets');
const read = file => fs.readFileSync(path.join(root, file + '.ets'), 'utf8');
const source = read('app/components/userscripts/UserScriptCodeEditor');

function section(start, end) {
  const left = source.indexOf(start);
  const right = end ? source.indexOf(end, left) : source.length;
  assert.ok(left >= 0 && right > left, start);
  return source.slice(left, right);
}

const code = ts.transpileModule([
  read('core/userscripts/UserScriptCodeDocument'),
  section('const SEARCH_ID:', '@Component'),
  'export class Editor {',
  section('aboutToAppear():', '  build()'),
  section('private edit(value: string)')
].join('\n'), {
  compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 }
}).outputText;

const first = 'hit' + '-'.repeat(16 * 1024 - 4) + '\n';
const second = 'xy hit\nnext';
function fixture() {
  const frames = [], focus = [], selections = [], dirty = [], reviews = [];
  const model = {};
  vm.runInNewContext(code, {
    exports: model, FrameCallback: class {}, MenuPolicy: { HIDE: 0 }, KeyType: { Down: 1 },
    KeyCode: { KEYCODE_F: 'F', KEYCODE_G: 'G', KEYCODE_S: 'S', KEYCODE_F3: 'F3', KEYCODE_ENTER: 'Enter' },
    UserScriptCodeInputHandle: class {
      select({ start, end }) {
        assert.equal(this, editor.handle);
        selections.push([editor.pageIndex, start, end]);
        editor.updateCursor(end);
      }
    }
  });
  const editor = Object.assign(new model.Editor(), {
    document: new model.UserScriptCodeDocument(first + second),
    inputKey: 0, selectionRevision: 0, query: 'hit', lineQuery: '', jumping: false,
    onDirtyChange: value => dirty.push(value),
    onReview: () => reviews.push(editor.document.getSource()),
    searchController: { setTextSelection: (start, end) => focus.push([start, end]) },
    getUIContext: () => ({
      postFrameCallback: frame => frames.push(frame),
      getFocusController: () => ({ requestFocus: id => focus.push(id) })
    })
  });
  editor.aboutToAppear();
  const flush = () => frames.splice(0).forEach(frame => frame.onIdle(0));
  const key = (keyCode, modifier, type = 1) => editor.shortcut({
    keyCode, type, getModifierKeyState: keys => keys.every(value => value === modifier)
  });
  return { editor, key, flush, focus, selections, dirty, reviews };
}

test('Ctrl+F selects the query and Ctrl+G moves the caret after the destination page mounts', () => {
  const { editor, key, flush, focus, selections } = fixture();
  assert.equal(key('F', 'Ctrl'), true);
  flush();
  assert.deepEqual(focus, ['aira-script-find', [0, 3]]);
  assert.equal(key('G', 'Ctrl'), true);
  flush();
  assert.equal(focus.at(-1), 'aira-script-line');
  editor.lineQuery = '3';
  editor.jump();
  assert.equal(editor.jumping, false);
  assert.equal(editor.pageIndex, 1);
  assert.deepEqual(selections, []);
  flush();
  assert.deepEqual(selections, [[1, 7, 7]]);
  assert.deepEqual([editor.line, editor.column], [3, 1]);
});

test('F3 and Shift+F3 select page-local ranges in both directions', () => {
  const { editor, key, flush, selections } = fixture();
  for (const modifier of [undefined, undefined, 'Shift']) {
    assert.equal(key('F3', modifier), true);
    flush();
  }
  assert.deepEqual(selections, [[0, 0, 3], [1, 3, 6], [0, 0, 3]]);
  editor.movePage(1);
  assert.deepEqual([editor.line, editor.column], [2, 1]);
  key('F3');
  flush();
  assert.deepEqual(selections.at(-1), [1, 3, 6]);
});

test('dirty changes only on transitions and Ctrl+S reviews the whole draft once', () => {
  const { editor, key, dirty, reviews } = fixture();
  editor.edit(first);
  editor.edit(first + 'a');
  editor.edit(first + 'ab');
  editor.movePage(1);
  assert.equal(editor.dirty, true);
  assert.equal(key('S'), false);
  assert.equal(key('S', 'Ctrl'), true);
  assert.equal(key('S', 'Ctrl', 0), false);
  assert.deepEqual(reviews, [first + 'ab' + second]);
  editor.movePage(-1);
  editor.edit(first);
  assert.equal(editor.dirty, false);
  assert.deepEqual(dirty, [true, false]);
});

test('paging, editing, closing and a newer search invalidate pending frame selections', () => {
  const { editor, key, flush, selections } = fixture();
  key('F3');
  editor.movePage(1);
  flush();
  key('F3');
  editor.edit(second + '!');
  flush();
  assert.deepEqual(selections, []);
  key('F3');
  key('F3');
  flush();
  assert.deepEqual(selections, [[0, 0, 3]]);
  key('F3');
  editor.aboutToDisappear();
  flush();
  assert.equal(selections.length, 1);
});
