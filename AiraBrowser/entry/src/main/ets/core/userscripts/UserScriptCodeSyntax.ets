export type UserScriptCodeTokenKind = 'comment' | 'directive' | 'keyword' | 'string' | 'literal' | 'call';

export interface UserScriptCodeToken {
  start: number;
  end: number;
  kind: UserScriptCodeTokenKind;
}

const KEYWORDS: Set<string> = new Set<string>([
  'as', 'async', 'await', 'break', 'case', 'catch', 'class', 'const', 'continue', 'debugger', 'default',
  'delete', 'do', 'else', 'export', 'extends', 'finally', 'for', 'from', 'function', 'get', 'if', 'import',
  'in', 'instanceof', 'let', 'new', 'of', 'return', 'set', 'static', 'super', 'switch', 'this', 'throw',
  'try', 'typeof', 'var', 'void', 'while', 'with', 'yield'
]);
const LITERALS: Set<string> = new Set<string>(['true', 'false', 'null', 'undefined', 'NaN', 'Infinity']);
const COMMENT_OR_QUOTE: RegExp = /\\\/|\/\/[^\r\n\u2028\u2029]*|\/\*|["'`]/;
const NUMBER: RegExp = /(?:0[xX][\da-fA-F_]+|0[bB][01_]+|0[oO][0-7_]+|(?:\d[\d_]*(?:\.[\d_]*)?|\.\d[\d_]*)(?:[eE][+-]?[\d_]+)?)n?/;
const IDENTIFIER: RegExp = /GM\.[\w$]+|[$_\p{ID_Start}][$\u200c\u200d\p{ID_Continue}]*/u;

function stringEnd(text: string, start: number): number {
  const quote = text[start];
  let index = start + 1;
  while (index < text.length) {
    const ch = text[index];
    if (ch === quote) {
      return index + 1;
    }
    if (ch === '\\') {
      index += text[index + 1] === '\r' && text[index + 2] === '\n' ? 3 : 2;
    } else if (quote !== '`' && /[\r\n\u2028\u2029]/.test(ch)) {
      return index;
    } else {
      index++;
    }
  }
  return text.length;
}

function wordKind(text: string, word: string, end: number): UserScriptCodeTokenKind | undefined {
  const member = text[end - word.length - 1] === '.';
  if (!member && KEYWORDS.has(word)) {
    return 'keyword';
  }
  if ((!member && LITERALS.has(word)) || /^[.0-9]/.test(word)) {
    return 'literal';
  }
  if (word.startsWith('GM_') || word.startsWith('GM.')) {
    return 'call';
  }
  while (end < text.length && /\s/.test(text[end])) {
    end++;
  }
  return text[end] === '(' ? 'call' : undefined;
}

// Offsets are UTF-16 indices into the current page. Skip entire strings and comments,
// including unfinished ones, so typing cannot make us rescan the rest of the page.
export function highlightUserScriptCode(text: string, maxTokens: number = 400): UserScriptCodeToken[] {
  const result: UserScriptCodeToken[] = [];
  const limit = Number.isFinite(maxTokens) ? Math.floor(maxTokens) : 0;
  const scanner = new RegExp(COMMENT_OR_QUOTE.source + '|' + NUMBER.source + '|' + IDENTIFIER.source, 'gu');
  while (result.length < limit) {
    const match = scanner.exec(text);
    if (match === null) {
      break;
    }
    const word = match[0];
    const start = match.index;
    // The escaped slash at the end of a regular expression must not start a line comment.
    if (word === '\\/') {
      continue;
    }
    let kind: UserScriptCodeTokenKind | undefined;
    if (word.startsWith('//')) {
      kind = /^\/\/[ \t]*(?:@[\w-]+|==\/?UserScript==)/.test(word) ? 'directive' : 'comment';
    } else if (word === '/*') {
      const close = text.indexOf('*/', start + 2);
      scanner.lastIndex = close < 0 ? text.length : close + 2;
      kind = 'comment';
    } else if (word === '"' || word === "'" || word === '`') {
      scanner.lastIndex = stringEnd(text, start);
      kind = 'string';
    } else {
      kind = wordKind(text, word, scanner.lastIndex);
    }
    if (kind !== undefined) {
      result.push({ start: start, end: scanner.lastIndex, kind: kind });
    }
  }
  return result;
}

export interface UserScriptCodePaintRange {
  start: number;
  end: number;
  tokens: UserScriptCodeToken[];
}

function sameToken(before: UserScriptCodeToken, after: UserScriptCodeToken, shift: number): boolean {
  return before.kind === after.kind && before.start + shift === after.start && before.end + shift === after.end;
}

// The two strings can share half of an emoji or one character of a CRLF pair.
function splitsPair(text: string, index: number): boolean {
  const ch = text.charCodeAt(index);
  return index > 0 && ((ch >= 0xDC00 && ch <= 0xDFFF) || (ch === 10 && text.charCodeAt(index - 1) === 13));
}

// One plan per editor. Re-scan the bounded page so a quote or comment can alter distant
// tokens, but leave unchanged native spans and their selection alone.
export class UserScriptCodePaintPlan {
  private previous?: string;
  private tokens: UserScriptCodeToken[] = [];

  update(text: string, full: boolean = false): UserScriptCodePaintRange {
    const before = this.previous;
    const old = this.tokens;
    if (!full && before === text) {
      return { start: 0, end: 0, tokens: [] };
    }
    const next = highlightUserScriptCode(text);
    this.previous = text;
    this.tokens = next;
    if (full || before === undefined) {
      return { start: 0, end: text.length, tokens: next };
    }

    const shorter = Math.min(text.length, before.length);
    const shift = text.length - before.length;
    let prefix = 0;
    let suffix = 0;
    while (prefix < shorter && text[prefix] === before[prefix]) {
      prefix++;
    }
    while (suffix < shorter && text[text.length - suffix - 1] === before[before.length - suffix - 1]) {
      suffix++;
    }
    // Repeated text can place the edit anywhere in the overlapping prefix and suffix.
    const overlap = Math.max(0, prefix + suffix - shorter);
    let start = prefix - overlap;
    let end = text.length - suffix + overlap;
    if (splitsPair(text, start) || splitsPair(before, start)) {
      start--;
    }
    if (splitsPair(text, end) || splitsPair(before, end - shift)) {
      end++;
    }

    let first = 0;
    let oldEnd = old.length;
    let nextEnd = next.length;
    while (first < oldEnd && first < nextEnd && next[first].end <= start && sameToken(old[first], next[first], 0)) {
      first++;
    }
    while (oldEnd > first && nextEnd > first && next[nextEnd - 1].start >= end &&
      sameToken(old[oldEnd - 1], next[nextEnd - 1], shift)) {
      oldEnd--;
      nextEnd--;
    }
    // Include the old spans too: a renamed keyword may now be plain text.
    if (first < oldEnd) {
      start = Math.min(start, old[first].start);
      end = Math.max(end, old[oldEnd - 1].end + shift);
    }
    if (first < nextEnd) {
      start = Math.min(start, next[first].start);
      end = Math.max(end, next[nextEnd - 1].end);
    }
    return { start: start, end: end, tokens: next.slice(first, nextEnd) };
  }
}
