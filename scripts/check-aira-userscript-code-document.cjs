// Exercise the editor's production document without bringing up ArkUI.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { test } = require('node:test');
const ts = require('./lib/deveco-typescript.cjs');
const filename = path.resolve(__dirname,
  '../AiraBrowser/entry/src/main/ets/core/userscripts/UserScriptCodeDocument.ets');
const code = ts.transpileModule(fs.readFileSync(filename, 'utf8'), {
  compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 }, fileName: filename
}).outputText;
const model = {};
new Function('exports', code)(model);
const { UserScriptCodeDocument } = model;
const size = 16 * 1024;

test('new drafts and reverting an edit keep exact whitespace, including BOM and final newline', () => {
  const draft = new UserScriptCodeDocument();
  assert.equal(draft.getPageCount(), 1);
  assert.equal(draft.isDirty(), false);
  const source = '\uFEFF// ==UserScript==\r\n// @name Hello\r\n// ==/UserScript==\r\n  \r\n';
  draft.editPage(source);
  assert.equal(draft.getSource(), source);
  assert.equal(draft.isDirty(), true);
  draft.editPage('');
  assert.equal(draft.isDirty(), false);
  assert.equal(draft.getSource(), '');
});

test('hard page breaks preserve CRLF and non-BMP characters, and prefer complete lines', () => {
  for (const pair of ['\r\n', '😀']) {
    const prefix = 'a'.repeat(size - 1);
    const doc = new UserScriptCodeDocument(prefix + pair + 'tail');
    assert.equal(doc.getPageText(), prefix);
    doc.showPage(1);
    assert.equal(doc.getPageText(), pair + 'tail');
    assert.equal(doc.isDirty(), false);
  }
  const header = 'h'.repeat(8500) + '\r\n';
  const doc = new UserScriptCodeDocument(header + 'x'.repeat(size));
  assert.equal(doc.getPageText(), header);
});

test('large minified scripts allow independent edits and reverts across pages without any truncation', () => {
  const header = '// @grant GM.xmlHttpRequest\n';
  const body = 'x'.repeat(6_746_000);
  const tail = 'console.log("末尾")\n';
  const source = header + body + tail;
  const doc = new UserScriptCodeDocument(source);
  const first = doc.getPageText();
  assert.ok(first.length <= size);
  doc.editPage(first.replace('GM.xmlHttpRequest', 'GM_fetch'));
  doc.showPage(doc.getPageCount() - 1);
  assert.ok(doc.isDirty());
  const last = doc.getPageText();
  doc.editPage(last.slice(0, -tail.length));
  assert.ok(doc.getSource() === '// @grant GM_fetch\n' + body);
  doc.showPage(0);
  doc.editPage(first);
  assert.ok(doc.isDirty());
  doc.showPage(doc.getPageCount() - 1);
  doc.editPage(last);
  assert.equal(doc.isDirty(), false);
  assert.ok(doc.getSource() === source);
});

test('a match spanning pages can be selected and replaced, then search wraps and reflects edits', () => {
  const prefix = 'x'.repeat(size - 3);
  const suffix = 'y'.repeat(size) + 'GM_fetch';
  const doc = new UserScriptCodeDocument(prefix + 'GM_fetch' + suffix);
  const first = doc.findNext('GM_fetch');
  assert.equal(doc.isDirty(), false);
  assert.equal(doc.getPageText().slice(first.start, first.end), 'GM_fetch');
  const firstIndex = doc.getPageIndex();
  const second = doc.findNext('GM_fetch');
  assert.equal(doc.getPageText().slice(second.start, second.end), 'GM_fetch');
  assert.ok(doc.getPageIndex() > firstIndex);
  assert.deepEqual(doc.findNext('GM_fetch'), first);
  assert.equal(doc.getPageIndex(), firstIndex);
  doc.editPage(doc.getPageText().replace('GM_fetch', 'GM.xmlHttpRequest'));
  assert.equal(doc.getSource(), prefix + 'GM.xmlHttpRequest' + suffix);
  assert.ok(doc.findNext('GM.xmlHttpRequest'));
  assert.equal(doc.findNext('missing'), undefined);
  assert.equal(doc.findNext(''), undefined);
});

test('pasting into a middle page preserves both neighboring pages and exposes inserted text', () => {
  const prefix = 'a'.repeat(size);
  const suffix = 'b'.repeat(size);
  const doc = new UserScriptCodeDocument(prefix + 'x'.repeat(size) + suffix);
  doc.showPage(1);
  const pasted = 'yes'.repeat(size) + 'end-of-paste';
  doc.editPage(pasted);
  assert.ok(doc.getPageCount() > 3);
  assert.ok(doc.getPageText().length <= size);
  assert.equal(doc.getSource(), prefix + pasted + suffix);
  assert.ok(doc.findNext('end-of-paste'));
  assert.ok(doc.isDirty());
});

test('line positions count UTF-16 units, complete line breaks and the trailing empty line', () => {
  const doc = new UserScriptCodeDocument();
  assert.equal(doc.getLineCount(), 1);
  assert.deepEqual(doc.goToLine(1), { start: 0, end: 0 });
  assert.deepEqual(doc.positionAt(0), { line: 1, column: 1 });
  const source = '\uFEFF😀\r\n\n文\rA\u2028B\u2029';
  doc.editPage(source);
  assert.equal(doc.getLineCount(), 6);
  assert.deepEqual(doc.positionAt(3), { line: 1, column: 4 });
  assert.deepEqual(doc.positionAt(4), { line: 1, column: 5 });
  [0, 5, 6, 8, 10, 12].forEach((start, index) => {
    assert.deepEqual(doc.goToLine(index + 1), { start, end: start });
    assert.deepEqual(doc.positionAt(start), { line: index + 1, column: 1 });
  });
  assert.deepEqual(doc.positionAt(-1), doc.positionAt(0));
  assert.deepEqual(doc.positionAt(100), doc.positionAt(source.length));
  assert.equal(doc.getSource(), source);
});

test('line jumps select the following page at boundaries and reject invalid lines in place', () => {
  const header = 'a'.repeat(size - 2) + '\r\n';
  const doc = new UserScriptCodeDocument(header + 'b'.repeat(size * 3) + '\nlast\n');
  assert.deepEqual(doc.goToLine(2), { start: 0, end: 0 });
  assert.equal(doc.getPageIndex(), 1);
  doc.showPage(3);
  assert.deepEqual(doc.positionAt(5), { line: 2, column: 2 * size + 6 });
  const tail = doc.goToLine(4);
  assert.deepEqual(doc.positionAt(tail.start), { line: 4, column: 1 });
  assert.equal(tail.start, doc.getPageText().length);
  const index = doc.getPageIndex();
  for (const line of [0, -1, 5, 1.5, NaN, Infinity]) {
    assert.equal(doc.goToLine(line), undefined);
    assert.equal(doc.getPageIndex(), index);
  }
  assert.deepEqual(doc.goToLine(1), { start: 0, end: 0 });
  assert.equal(doc.getPageIndex(), 0);
  assert.equal(doc.isDirty(), false);
});

test('typing and caret updates in a minified script stay local to the active page', () => {
  const doc = new UserScriptCodeDocument('x'.repeat(6_746_000));
  const index = doc.getPageCount() - 1;
  doc.showPage(index);
  const original = doc.getPageText();
  doc.getSource = () => assert.fail('keystrokes and caret updates must not read the full source');
  doc.editPage('a\nb\n' + original);
  assert.equal(doc.getLineCount(), 3);
  assert.deepEqual(doc.positionAt(1), { line: 1, column: index * size + 2 });
  assert.deepEqual(doc.positionAt(4), { line: 3, column: 1 });
  doc.editPage(original);
  assert.equal(doc.getLineCount(), 1);
  assert.equal(doc.isDirty(), false);
});

test('edits can split and rejoin CRLF across an empty page and reflow a large paste', () => {
  const doc = new UserScriptCodeDocument('a'.repeat(size - 1) + '\r' + 'b'.repeat(size) + '\nend');
  doc.showPage(1);
  doc.editPage('');
  assert.equal(doc.getLineCount(), 2);
  assert.deepEqual(doc.goToLine(2), { start: 1, end: 1 });
  assert.equal(doc.getPageIndex(), 2);
  doc.editPage('c\nend');
  assert.equal(doc.getLineCount(), 3);
  assert.deepEqual(doc.positionAt(0), { line: 2, column: 1 });
  doc.editPage('\nend');
  assert.equal(doc.getLineCount(), 2);
  assert.deepEqual(doc.positionAt(1), { line: 2, column: 1 });
  doc.editPage('code\r\n'.repeat(12000));
  assert.equal(doc.getLineCount(), 12002);
  const tail = doc.goToLine(12002);
  assert.deepEqual(doc.positionAt(tail.start), { line: 12002, column: 1 });
});

test('previous search wraps from zero, changes direction and selects a cross-page match', () => {
  const needle = 'GM_fetch';
  const prefix = needle + 'x'.repeat(size - needle.length - 2);
  const source = prefix + needle + '\r\n' + 'y'.repeat(size) + needle;
  const doc = new UserScriptCodeDocument(source);
  const expectMatch = (match, line, column) => {
    assert.equal(doc.getPageText().slice(match.start, match.end), needle);
    assert.deepEqual(doc.positionAt(match.start), { line, column });
  };
  expectMatch(doc.findNext(needle), 1, 1);
  expectMatch(doc.findPrevious(needle), 2, size + 1);
  expectMatch(doc.findPrevious(needle), 1, prefix.length + 1);
  expectMatch(doc.findNext(needle), 2, size + 1);
  expectMatch(doc.findNext(needle), 1, 1);
  assert.equal(doc.getLineCount(), 2);
  assert.equal(doc.getSource(), source);
  assert.equal(doc.isDirty(), false);
  assert.equal(doc.findPrevious(''), undefined);
  assert.equal(doc.findPrevious('missing'), undefined);
  doc.showPage(doc.getPageCount() - 1);
  expectMatch(doc.findPrevious(needle), 2, size + 1);
  doc.editPage(doc.getPageText().replace(needle, 'changed'));
  expectMatch(doc.findPrevious(needle), 1, prefix.length + 1);
});

test('editing, paging, line jumps and reverts never materialize the script', () => {
  const block = 'x'.repeat(size - 1) + '\n';
  const doc = new UserScriptCodeDocument(block.repeat(400));
  let reads = 0;
  const materialize = doc.getSource.bind(doc);
  doc.getSource = () => {
    reads++;
    return materialize();
  };
  doc.editPage('short\n');
  for (const page of [399, 0, 128, 96, 399]) {
    doc.showPage(page);
    assert.equal(doc.isDirty(), true);
    assert.deepEqual(doc.positionAt(0), { line: page + 1, column: 1 });
  }
  doc.editPage('other\n');
  doc.goToLine(1);
  doc.editPage(block);
  assert.equal(doc.isDirty(), true);
  doc.goToLine(400);
  doc.editPage(block);
  assert.equal(doc.isDirty(), false);
  assert.equal(reads, 0);
  assert.equal(materialize(), block.repeat(400));
});

test('reverting the source across shifted page boundaries clears only the affected dirty pages', () => {
  const left = 'a'.repeat(size - 1) + 'z';
  const middle = 'b'.repeat(size);
  const right = 'c'.repeat(size);
  const doc = new UserScriptCodeDocument(left + middle + right + 'tail');
  doc.showPage(3);
  doc.editPage('TAIL');
  doc.showPage(0);
  doc.editPage(left.slice(0, -1));
  doc.showPage(1);
  doc.editPage('z' + middle);
  assert.equal(doc.isDirty(), true);
  doc.showPage(3);
  doc.editPage('tail');
  assert.equal(doc.isDirty(), false);
  doc.showPage(0);
  doc.editPage(left);
  doc.showPage(2);
  doc.editPage(right.slice(1));
  assert.equal(doc.isDirty(), true);
  doc.showPage(1);
  doc.editPage(middle + 'c');
  assert.equal(doc.isDirty(), false);
  assert.equal(doc.getSource(), left + middle + right + 'tail');
});

test('dirty tracking survives search reflow and reverting a paste across new pages', () => {
  const prefix = 'x'.repeat(size - 2);
  const doc = new UserScriptCodeDocument(prefix + 'GM_fetch');
  doc.editPage('A' + doc.getPageText().slice(1));
  const match = doc.findNext('GM_fetch');
  assert.equal(doc.isDirty(), true);
  assert.equal(doc.getPageText().slice(match.start, match.end), 'GM_fetch');
  doc.editPage('x' + doc.getPageText().slice(1));
  assert.equal(doc.isDirty(), false);

  const paste = new UserScriptCodeDocument('initial');
  paste.editPage('z'.repeat(size * 3) + 'initial');
  assert.equal(paste.isDirty(), true);
  for (let i = 0; i < 3; i++) {
    paste.showPage(i);
    paste.editPage('');
  }
  assert.equal(paste.isDirty(), false);
  assert.equal(paste.getSource(), 'initial');
});
