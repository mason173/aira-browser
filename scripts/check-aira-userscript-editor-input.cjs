// Exercise the native editor's input and painting methods with a manually advanced timer queue.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { test } = require('node:test');
const vm = require('node:vm');
const ts = require('./lib/deveco-typescript.cjs');
const root = path.resolve(__dirname, '../AiraBrowser/entry/src/main/ets');
const read = file => fs.readFileSync(path.join(root, file + '.ets'), 'utf8');
const compile = source => ts.transpileModule(source, {
  compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 }
}).outputText;

function model(name) {
  const exports = {};
  vm.runInNewContext(compile(read('core/userscripts/' + name)), { exports });
  return exports;
}

const doc = model('UserScriptCodeDocument');
const syntax = model('UserScriptCodeSyntax');
const source = read('app/components/userscripts/UserScriptCodeInput');
const code = compile(source.slice(source.indexOf('const INPUT_ID:'))
  .replace(/@Component\s+export struct/, 'export class')
  .replace(/@(Prop|StorageProp|State|Watch)(\([^)]*\))? /g, '')
  .replace(/  build\(\) \{[\s\S]*?(?=  private textStyle\()/, ''));

function fixture(initialText) {
  const exports = {}, timers = new Map(), colors = [];
  const document = new doc.UserScriptCodeDocument(initialText);
  let id = 0;
  class RichEditorController {
    value = '';
    preview = '';
    reads = [];
    styles = [];
    setTypingStyle() {}
    addTextSpan(text, { style }) {
      this.value += text;
      colors.push(...Array(text.length).fill(style.fontColor));
    }
    setCaretOffset() {}
    getCaretOffset() { return this.value.length; }
    scrollToVisible() {}
    toStyledString({ start = 0, end = this.value.length }) {
      this.reads.push([start, end]);
      return { getString: () => this.value.slice(start, end) };
    }
    getPreviewText() { return { value: this.preview }; }
    updateSpanStyle({ start, end, textStyle }) {
      assert.equal(this.preview, '', 'styling during composition disrupts IME');
      this.styles.push({ start, end, textStyle });
      colors.fill(textStyle.fontColor, start, end);
    }
  }
  vm.runInNewContext(code, {
    ...syntax, ...doc, exports, RichEditorController, TextAreaController: class {},
    setTimeout(fn) { timers.set(++id, fn); return id; },
    clearTimeout(key) { timers.delete(key); }
  });
  const input = Object.assign(new exports.UserScriptCodeInput(), {
    initialText, onValue: text => document.editPage(text)
  });
  input.aboutToAppear();
  input.prepareInput();
  assert.equal(input.ready, true);
  const rich = input.rich;
  function tick() {
    assert.ok(timers.size, 'expected pending paint');
    const [key, fn] = timers.entries().next().value;
    timers.delete(key);
    fn();
  }
  function flush() {
    for (let n = 0; timers.size && n < 32; n++) tick();
    assert.equal(timers.size, 0, 'paint should settle');
  }
  function paste(start, end, value) {
    const allowed = input.allowChange({
      rangeBefore: { start, end }, replacedImageSpans: [], replacedSymbolSpans: [],
      replacedSpans: [{ value, offsetInSpan: [0, value.length] }]
    });
    if (!allowed) return;
    rich.value = rich.value.slice(0, start) + value + rich.value.slice(end);
    colors.splice(start, end - start, ...Array(value.length).fill('clipboard-color'));
    input.readInput({ start, end }, { start, end: start + value.length });
  }
  return { input, rich, colors, document, timers, tick, flush, paste };
}

test('initial paint keeps the original bytes and highlights a draft without making it dirty', () => {
  const text = '\uFEFF// @name 🧭\r\nconst n = 42;\n';
  const { input, rich, colors, flush, document } = fixture(text);
  flush();
  assert.equal(rich.value, text);
  assert.equal(document.isDirty(), false);
  assert.ok(rich.styles.every(change => Object.keys(change.textStyle).join() === 'fontColor'));
  assert.equal(colors[1], input.tokenColor('directive'));
  assert.equal(colors[text.indexOf('const')], input.tokenColor('keyword'));
  assert.equal(colors[text.indexOf('42')], input.tokenColor('literal'));
});

test('IME cancellation resumes an interrupted paint even without another text change', () => {
  const { input, rich, colors, tick, flush } = fixture('fn(1);'.repeat(100));
  tick();
  rich.preview = '候选';
  tick();
  rich.preview = '';
  flush();
  assert.equal(colors.at(-3), input.tokenColor('literal'));
});

test('identical overwrite restores the keyword color after the native span is replaced', () => {
  const { input, colors, paste, flush } = fixture('let n = 0');
  flush();
  paste(0, 3, 'let');
  flush();
  assert.equal(colors[0], input.tokenColor('keyword'));
});

test('pasting with highlighting disabled discards clipboard colors', () => {
  const { input, colors, paste, flush } = fixture('x');
  input.highlight = false;
  input.refreshColors();
  flush();
  paste(1, 1, ' = true');
  flush();
  assert.ok(colors.every(color => color === input.primary));
});

test('unmount cancels queued paint batches and detaches the selection handle', () => {
  const { input, timers, tick } = fixture('fn(1);'.repeat(100));
  tick();
  assert.ok(timers.size);
  input.aboutToDisappear();
  assert.equal(timers.size, 0);
  assert.equal(input.handle.select, undefined);
});

test('oversized paste replaces the selection through document pagination before native layout', () => {
  const { paste, rich, document, flush } = fixture('leftXright');
  flush();
  const large = 'a'.repeat(doc.USER_SCRIPT_CODE_PAGE_EDIT_LIMIT + 1) + '\n末尾';
  paste(4, 5, large);
  assert.equal(rich.value, 'leftXright');
  assert.ok(document.getPageCount() > 1);
  assert.equal(document.getSource(), 'left' + large + 'right');
});

test('ordinary edits read only inserted UTF-16 units and deletions read no spans', () => {
  const original = 'x'.repeat(15000) + '\r\n尾';
  const { rich, paste, document, flush } = fixture(original);
  flush();
  rich.reads.length = 0;
  paste(7200, 7200, 'a');
  paste(7200, 7201, '🧭');
  assert.deepEqual(rich.reads, [[7200, 7201], [7200, 7202]]);
  assert.equal(document.getSource(), original.slice(0, 7200) + '🧭' + original.slice(7200));
  paste(7200, 7202, '');
  assert.equal(rich.reads.length, 2);
  assert.equal(document.getSource(), original);
  assert.equal(document.isDirty(), false);
});

test('non-coincident or incomplete native edit ranges resync the page without losing text', () => {
  const { input, rich, document } = fixture('abcdef');
  rich.value = 'adefbc';
  input.readInput({ start: 1, end: 3 }, { start: 4, end: 6 });
  assert.equal(document.getSource(), 'adefbc');
  rich.value = 'a中文bc';
  input.readInput({}, {});
  assert.equal(document.getSource(), 'a中文bc');
});

test('native normalization falls back to the unmodified page and positions the plain-text caret', () => {
  const original = '// @name test\r\nlet x = 2;';
  const { input, document, rich, timers } = fixture(original);
  input.ready = false;
  rich.toStyledString = () => ({ getString: () => original.replace('\r\n', '\n') });
  input.prepareInput();
  assert.equal(input.plain, true);
  assert.equal(input.plainText, original);
  assert.equal(document.isDirty(), false);
  assert.equal(timers.size, 0);
  const caret = [];
  input.getUIContext = () => ({ getFocusController: () => ({ requestFocus() {} }) });
  input.fallback = { caretPosition: offset => caret.push(offset), scrollToVisible() {} };
  const range = document.goToLine(2);
  input.selectRange(range);
  assert.deepEqual(caret, [original.indexOf('let')]);
});
