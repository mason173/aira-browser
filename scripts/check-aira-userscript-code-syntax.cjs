// Run the native editor's page tokenizer without a device, browser or external dependencies.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const { test } = require('node:test');
const ts = require('./lib/deveco-typescript.cjs');

const filename = path.resolve(__dirname,
  '../AiraBrowser/entry/src/main/ets/core/userscripts/UserScriptCodeSyntax.ets');
const code = ts.transpileModule(fs.readFileSync(filename, 'utf8'), {
  compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 }, fileName: filename
}).outputText;
const sandbox = { exports: {} };
vm.runInNewContext(code, sandbox, { filename, contextCodeGeneration: { strings: false, wasm: false } });
const { highlightUserScriptCode: scan } = sandbox.exports;

function tokens(text, limit) {
  let end = 0;
  return Array.from(scan(text, limit), token => {
    assert.ok(token.start >= end && token.start < token.end && token.end <= text.length);
    end = token.end;
    return [token.kind, text.slice(token.start, token.end)];
  });
}

test('userscript metadata, APIs and function calls use page-local UTF-16 ranges', () => {
  const text = '\uFEFF// ==UserScript==\r\n// @name:zh-CN 翻译 😀\n// @grant GM_fetch\n// ==/UserScript==\n' +
    'async function 翻译2() { const reply = await GM_fetch("https://test/"); GM.setValue ("答", true); }';
  assert.deepEqual(tokens(text), [
    ['directive', '// ==UserScript=='], ['directive', '// @name:zh-CN 翻译 😀'],
    ['directive', '// @grant GM_fetch'], ['directive', '// ==/UserScript=='],
    ['keyword', 'async'], ['keyword', 'function'], ['call', '翻译2'], ['keyword', 'const'],
    ['keyword', 'await'], ['call', 'GM_fetch'], ['string', '"https://test/"'],
    ['call', 'GM.setValue'], ['string', '"答"'], ['literal', 'true']
  ]);
  assert.equal(scan(text)[4].start, text.indexOf('async'));
});

test('quoted text, multiline templates and comments are scanned as data, never executed', () => {
  const values = [String.raw`"a\" // @name /* hi */"`, String.raw`'b\' GM_getValue()'`,
    '`multi\n${call("x")} \\``', '"continued\\\r\nstring"'];
  const text = values.join(';') + '; /* return\n "a" */ // end\u2028globalThis.executed = false';
  assert.deepEqual(tokens(text), [
    ...values.map(value => ['string', value]), ['comment', '/* return\n "a" */'],
    ['comment', '// end'], ['literal', 'false']
  ]);
  assert.equal(sandbox.executed, undefined);
});

test('recognizes JS constants and numbers without splitting identifiers', () => {
  const values = ['0xFF', '0b101n', '0o75', '1_000', '42n', '13.', '.89', '3.12e-4',
    'null', 'true', 'false', 'undefined', 'NaN', 'Infinity'];
  assert.deepEqual(tokens('let $const1 = [x2, 变量3, ' + values.join(', ') + '];'), [
    ['keyword', 'let'], ...values.map(value => ['literal', value])
  ]);
});

test('escaped slashes in URL patterns do not hide subsequent calls', () => {
  assert.deepEqual(tokens(String.raw`/https?:\/\//.test(url); cache.get(url); // done`), [
    ['call', 'test'], ['call', 'get'], ['comment', '// done']
  ]);
});

test('unfinished strings, spans and malformed inputs remain bounded while typing', () => {
  assert.deepEqual(tokens('"open\nlet x = /* open'), [
    ['string', '"open'], ['keyword', 'let'], ['comment', '/* open']
  ]);
  for (const value of ["'escape\\", '`end\\', '/* "still open"', '"\ud800']) {
    assert.deepEqual(tokens(value), [[value.startsWith('/*') ? 'comment' : 'string', value]]);
  }
  assert.deepEqual(tokens(''), []);
  for (const limit of [0, -1, NaN, Infinity]) assert.deepEqual(tokens('true', limit), []);
  assert.deepEqual(tokens('try { fn(1); }', 2.7), [['keyword', 'try'], ['call', 'fn']]);
});

test('page scans stop at the style budget and handle pathological long lines', () => {
  const dense = 'if(true) GM_fetch(1);'.repeat(1600);
  const sparse = 'x '.repeat(16384) + 'return';
  const start = performance.now();
  assert.equal(tokens(dense).length, 400);
  assert.deepEqual(tokens(sparse), [['keyword', 'return']]);
  assert.deepEqual(tokens('/*' + '*'.repeat(32768)).map(token => token[0]), ['comment']);
  assert.equal(scan(dense.repeat(210), 40).length, 40);
  assert.ok(performance.now() - start < 2000, 'page tokenizer took longer than two seconds');
});

const { UserScriptCodePaintPlan } = sandbox.exports;

// Simulate native spans following edits. Insertions may inherit an arbitrary typing color.
function paintEditor(source) {
  const plan = new UserScriptCodePaintPlan();
  let text = source;
  const colors = Array(text.length).fill('initial');
  function paint(full = false) {
    const range = plan.update(text, full);
    assert.ok(0 <= range.start && range.start <= range.end && range.end <= text.length);
    colors.fill('plain', range.start, range.end);
    let last = range.start;
    for (const token of range.tokens) {
      assert.ok(last <= token.start && token.start < token.end && token.end <= range.end);
      colors.fill(token.kind, token.start, token.end);
      last = token.end;
    }
    const expected = Array(text.length).fill('plain');
    for (const token of scan(text)) expected.fill(token.kind, token.start, token.end);
    assert.deepEqual(colors, expected);
    return range;
  }
  const first = paint();
  assert.equal(first.start, 0);
  assert.equal(first.end, text.length);
  return {
    paint,
    edit(start, count, replacement) {
      text = text.slice(0, start) + replacement + text.slice(start + count);
      colors.splice(start, count, ...Array(replacement.length).fill('inherited'));
      return paint();
    }
  };
}

test('typing repaints complete affected tokens without resetting hundreds of unchanged spans', () => {
  const prefix = 'fetch(true);\n'.repeat(90);
  const source = prefix + 'const age = 123;\n' + 'check(false);\n'.repeat(90);
  const editor = paintEditor(source);
  const noChange = editor.paint();
  assert.equal(noChange.end, noChange.start);
  assert.equal(noChange.tokens.length, 0);
  const number = source.indexOf('123');
  const range = editor.edit(number + 1, 0, '8');
  assert.equal(range.start, number);
  assert.equal(range.end, number + 4);
  assert.equal(range.tokens.length, 1);
  const rename = editor.edit(prefix.length + 2, 1, '');
  assert.equal(rename.start, prefix.length);
  assert.equal(rename.end, prefix.length + 4);
  assert.equal(rename.tokens.length, 0);
  const forced = editor.paint(true);
  assert.equal(forced.start, 0);
  assert.equal(forced.end, source.length);
  assert.equal(forced.tokens.length, 361);
});

test('comments, call boundaries and edits near the token budget leave the same colors as full scans', () => {
  const body = 'value\nconst b = "text";\nGM_fetch(b);';
  const editor = paintEditor(body + '\ncheck(true);');
  const comment = editor.edit(0, 0, '/*');
  assert.equal(comment.end, body.length + '\ncheck(true);'.length + 2);
  editor.edit(body.length + 2, 0, '*/');
  editor.edit(0, 2, '');
  editor.edit(5, 0, ' ()');
  editor.edit(5, 3, '');
  const capped = paintEditor('true; false; '.repeat(240));
  capped.edit(0, 0, 'null; ');
  capped.edit(0, 6, '');
  capped.edit(0, 0, '"');
  capped.edit(0, 1, '');
});

test('ambiguous repeated text, emoji, CRLF and deleting the last character keep valid ranges', () => {
  const repeated = paintEditor('true;true;true;');
  repeated.edit(0, 0, 'true;');
  repeated.edit(5, 5, '');
  const emoji = paintEditor('😀\r\nlet foo');
  const range = emoji.edit(0, 2, '😁');
  assert.equal(range.start, 0);
  assert.equal(range.end, 2);
  const line = emoji.edit(2, 2, '\n');
  assert.equal(line.start, 2);
  assert.equal(line.end, 3);
  const empty = paintEditor('x');
  empty.edit(0, 1, '');
  empty.edit(0, 0, 'let');
});
