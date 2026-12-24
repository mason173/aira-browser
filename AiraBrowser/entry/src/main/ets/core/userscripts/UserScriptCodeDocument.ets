// Keep native text layout and per-keystroke updates local, even for minified scripts.
const PAGE_SIZE: number = 16 * 1024;
export const USER_SCRIPT_CODE_PAGE_EDIT_LIMIT: number = PAGE_SIZE * 2;

export interface UserScriptCodeMatch {
  start: number;
  end: number;
}

export interface UserScriptCodePosition {
  line: number;
  column: number;
}

interface PageLineSummary {
  breaks: number;
  lastStart: number;
}

function splitsPair(text: string, index: number): boolean {
  const previous = text.charCodeAt(index - 1);
  const next = text.charCodeAt(index);
  return (previous === 13 && next === 10) ||
    (previous >= 0xD800 && previous <= 0xDBFF && next >= 0xDC00 && next <= 0xDFFF);
}

function splitPages(text: string, matchStart: number = -1, matchEnd: number = -1): string[] {
  const pages: string[] = [];
  let start = 0;
  while (start + PAGE_SIZE < text.length) {
    let end = start + PAGE_SIZE;
    const lineBreak = text.substring(start, end).lastIndexOf('\n');
    if (lineBreak >= PAGE_SIZE / 2) {
      end = start + lineBreak + 1;
    }
    if (splitsPair(text, end)) {
      end--;
    }
    // A search match must be selectable and replaceable as one piece.
    if (matchStart < end && end < matchEnd) {
      end = splitsPair(text, matchEnd) ? matchEnd + 1 : matchEnd;
    }
    pages.push(text.substring(start, end));
    start = end;
  }
  if (start < text.length || pages.length === 0) {
    pages.push(text.substring(start));
  }
  return pages;
}

export class UserScriptCodeDocument {
  private readonly original: string;
  private pages: string[];
  private source?: string;
  private sourceLength: number;
  private index: number = 0;
  private pageOffset: number = 0;
  private dirtyPages: Set<number> = new Set<number>();
  private pendingStart: number = -1;
  private pendingEnd: number = -1;
  private query: string = '';
  private matchStart: number = 0;
  private summaries: PageLineSummary[] = [];
  private lineCount: number = 1;
  private firstLine: number = 1;
  private firstColumn: number = 1;
  private lineStarts: number[] = [];

  constructor(source: string = '') {
    this.original = source;
    this.source = source;
    this.sourceLength = source.length;
    this.pages = splitPages(source);
    this.indexLines();
  }

  getSource(): string {
    if (this.source === undefined) {
      this.source = this.pages.join('');
    }
    return this.source;
  }

  getPageIndex(): number {
    return this.index;
  }

  getPageCount(): number {
    return this.pages.length;
  }

  getPageText(): string {
    return this.pages[this.index];
  }

  getLineCount(): number {
    return this.lineCount;
  }

  // ArkUI supplies page-local UTF-16 offsets. Report one-based document coordinates.
  positionAt(offset: number): UserScriptCodePosition {
    const at = Number.isFinite(offset) ? Math.max(0, Math.min(Math.floor(offset), this.getPageText().length)) : 0;
    let low = 0;
    let high = this.lineStarts.length;
    while (low < high) {
      const middle = Math.floor((low + high) / 2);
      if (this.lineStarts[middle] <= at) {
        low = middle + 1;
      } else {
        high = middle;
      }
    }
    return {
      line: this.firstLine + low,
      column: low === 0 ? this.firstColumn + at : at - this.lineStarts[low - 1] + 1
    };
  }

  goToLine(line: number): UserScriptCodeMatch | undefined {
    if (!Number.isInteger(line) || line < 1 || line > this.lineCount) {
      return undefined;
    }
    let remaining = line - 1;
    let index = 0;
    while (remaining > this.summaries[index].breaks) {
      remaining -= this.summaries[index].breaks;
      index++;
    }
    // A newline at a page boundary puts the caret at the start of the following page.
    while (index + 1 < this.pages.length && remaining === this.summaries[index].breaks &&
      this.summaries[index].lastStart === this.pages[index].length) {
      index++;
      remaining = 0;
    }
    this.showPage(index);
    const offset = remaining === 0 ? 0 : this.lineStarts[remaining - 1];
    return { start: offset, end: offset };
  }

  isDirty(): boolean {
    return this.sourceLength !== this.original.length || this.dirtyPages.size > 0;
  }

  editPage(value: string): void {
    if (value === this.getPageText()) {
      return;
    }
    this.query = '';
    this.source = undefined;
    this.sourceLength += value.length - this.getPageText().length;
    this.pages[this.index] = value;
    if (value.length > USER_SCRIPT_CODE_PAGE_EDIT_LIMIT) {
      // A large paste can create many pages at once. Never truncate its tail.
      const start = this.pageOffset;
      this.repaginate(this.getSource());
      this.showPage(this.pageAt(start));
      return;
    }
    this.updateDirtyPages(this.index, this.index);
    this.updateLineSummary(this.index);
    // Edits can join or separate a CR and an LF across previously independent pages.
    let previous = this.index - 1;
    while (previous >= 0 && this.pages[previous].length === 0) {
      previous--;
    }
    if (previous >= 0 && this.pages[previous].endsWith('\r')) {
      this.updateLineSummary(previous);
      this.updatePageOrigin();
    }
  }

  showPage(index: number): void {
    if (!Number.isInteger(index) || index < 0 || index >= this.pages.length) {
      return;
    }
    if (index !== this.index) {
      this.index = index;
      if (this.summaries[index].breaks === 0) {
        this.lineStarts = [];
      } else {
        this.updateLineSummary(index);
      }
      this.updatePageOrigin();
    }
    this.query = '';
  }

  findNext(query: string): UserScriptCodeMatch | undefined {
    return this.find(query, false);
  }

  findPrevious(query: string): UserScriptCodeMatch | undefined {
    return this.find(query, true);
  }

  private find(query: string, backwards: boolean): UserScriptCodeMatch | undefined {
    if (query.length === 0) {
      return undefined;
    }
    const source = this.getSource();
    const repeat = query === this.query;
    let position = -1;
    if (backwards) {
      const before = repeat ? this.matchStart : this.pageOffset + this.getPageText().length;
      if (before >= query.length) {
        position = source.lastIndexOf(query, before - query.length);
      }
      if (position < 0 && before < source.length) {
        position = source.lastIndexOf(query);
      }
    } else {
      const from = repeat ? this.matchStart + query.length : this.pageOffset;
      position = source.indexOf(query, from);
      if (position < 0 && from > 0) {
        position = source.indexOf(query);
      }
    }
    if (position < 0) {
      return undefined;
    }
    const end = position + query.length;
    let index = this.pageAt(position);
    if (index !== this.pageAt(end - 1)) {
      this.repaginate(source, position, end);
      index = this.pageAt(position);
    }
    this.showPage(index);
    this.query = query;
    this.matchStart = position;
    const start = position - this.pageOffset;
    return { start: start, end: start + query.length };
  }

  private repaginate(source: string, matchStart: number = -1, matchEnd: number = -1): void {
    this.pages = splitPages(source, matchStart, matchEnd);
    this.indexLines();
    this.dirtyPages.clear();
    this.pendingStart = -1;
    this.pendingEnd = -1;
    if (source !== this.original) {
      this.updateDirtyPages(0, this.pages.length - 1);
    }
  }

  // A length mismatch proves the document is dirty. Once the lengths match again,
  // page boundaries may have shifted anywhere between the first and last edits.
  // Compare just that interval in place, without assembling a prefix, suffix or source.
  private updateDirtyPages(first: number, last: number): void {
    this.pendingStart = this.pendingStart < 0 ? first : Math.min(this.pendingStart, first);
    this.pendingEnd = Math.max(this.pendingEnd, last);
    if (this.sourceLength !== this.original.length) {
      return;
    }
    let offset = this.pageOffset;
    for (let index = this.pendingStart; index < this.index; index++) {
      offset -= this.pages[index].length;
    }
    for (let index = this.pendingStart; index <= this.pendingEnd; index++) {
      const page = this.pages[index];
      if (this.original.startsWith(page, offset)) {
        this.dirtyPages.delete(index);
      } else {
        this.dirtyPages.add(index);
      }
      offset += page.length;
    }
    this.pendingStart = -1;
    this.pendingEnd = -1;
    if (this.dirtyPages.size === 0) {
      this.source = this.original;
    }
  }

  // Keep two numbers per inactive page. Only the active page needs a caret index.
  private indexLines(): void {
    this.index = 0;
    this.summaries = [];
    this.lineCount = 1;
    for (let index = 0; index < this.pages.length; index++) {
      this.updateLineSummary(index);
    }
    this.updatePageOrigin();
  }

  private updateLineSummary(index: number): void {
    const page = this.pages[index];
    let limit = page.length;
    if (page.endsWith('\r')) {
      let next = index + 1;
      while (next < this.pages.length && this.pages[next].length === 0) {
        next++;
      }
      if (next < this.pages.length && this.pages[next].startsWith('\n')) {
        limit--;
      }
    }
    const active = index === this.index;
    if (active) {
      this.lineStarts.length = 0;
    }
    let breaks = 0;
    let lastStart = 0;
    const newline = /\r\n|[\r\n\u2028\u2029]/g;
    while (newline.test(page) && newline.lastIndex <= limit) {
      breaks++;
      lastStart = newline.lastIndex;
      if (active) {
        this.lineStarts.push(lastStart);
      }
    }
    this.lineCount += breaks - (this.summaries[index]?.breaks ?? 0);
    this.summaries[index] = { breaks: breaks, lastStart: lastStart };
  }

  private updatePageOrigin(): void {
    this.pageOffset = 0;
    this.firstLine = 1;
    this.firstColumn = 1;
    for (let index = 0; index < this.index; index++) {
      const summary = this.summaries[index];
      this.pageOffset += this.pages[index].length;
      this.firstLine += summary.breaks;
      this.firstColumn = summary.breaks > 0 ?
        1 + this.pages[index].length - summary.lastStart : this.firstColumn + this.pages[index].length;
    }
  }

  private pageAt(position: number): number {
    let offset = position;
    for (let index = 0; index < this.pages.length; index++) {
      if (offset < this.pages[index].length) {
        return index;
      }
      offset -= this.pages[index].length;
    }
    return this.pages.length - 1;
  }
}
