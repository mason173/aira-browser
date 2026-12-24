import {
  BROWSER_THEME_STORAGE_ACCENT_KEY,
  BROWSER_THEME_STORAGE_RESOLVED_MODE_KEY,
  BROWSER_THEME_STORAGE_TEXT_PRIMARY_KEY,
  BROWSER_THEME_STORAGE_TEXT_SECONDARY_KEY
} from '../../../core/theme/BrowserThemeStorageKeys';
import { USER_SCRIPT_CODE_PAGE_EDIT_LIMIT, UserScriptCodeMatch } from '../../../core/userscripts/UserScriptCodeDocument';
import { UserScriptCodePaintPlan, UserScriptCodeToken, UserScriptCodeTokenKind } from '../../../core/userscripts/UserScriptCodeSyntax';

const INPUT_ID: string = 'aira-user-script-code';
const PLACEHOLDER: string = '// ==UserScript==\n// @name ...';
const PAINT_BATCH_LIMIT: number = 96;
const PAINT_TIME_BUDGET_MS: number = 3;
const PAINT_AFTER_INPUT_MS: number = 48;

export class UserScriptCodeInputHandle {
  select?: (range: UserScriptCodeMatch) => void;
}

// A field lives for one document page. Styling never replaces the editor's content or selection.
@Component
export struct UserScriptCodeInput {
  initialText: string = '';
  handle: UserScriptCodeInputHandle = new UserScriptCodeInputHandle();
  @Prop wrap: boolean = true;
  @Prop @Watch('refreshColors') highlight: boolean = true;
  @StorageProp(BROWSER_THEME_STORAGE_RESOLVED_MODE_KEY) @Watch('refreshColors') private mode: string = 'light';
  @StorageProp(BROWSER_THEME_STORAGE_ACCENT_KEY) private accent: string = '#0A59F7';
  @StorageProp(BROWSER_THEME_STORAGE_TEXT_PRIMARY_KEY) @Watch('refreshColors') private primary: string = '#111318';
  @StorageProp(BROWSER_THEME_STORAGE_TEXT_SECONDARY_KEY) private secondary: string = '#5F6875';
  onValue: (value: string) => void = () => {};
  onCursor: (offset: number) => void = () => {};
  onPlainInput: () => void = () => {};
  onShortcut: (event: KeyEvent) => boolean = () => false;
  @State private plain: boolean = false;
  @State private plainText: string = '';
  private rich: RichEditorController = new RichEditorController();
  private fallback: TextAreaController = new TextAreaController();
  private text: string = '';
  private ready: boolean = false;
  private paintPlan: UserScriptCodePaintPlan = new UserScriptCodePaintPlan();
  private paintTimer: number = 0;
  private repaintAll: boolean = true;
  private initialStyleIntact: boolean = false;

  aboutToAppear(): void {
    this.text = this.initialText;
    this.handle.select = (range: UserScriptCodeMatch) => this.selectRange(range);
  }

  aboutToDisappear(): void {
    this.handle.select = undefined;
    this.ready = false;
    this.stopPaint();
  }

  build() {
    if (this.plain) {
      this.buildPlainInput()
    } else {
      RichEditor({ controller: this.rich })
        .id(INPUT_ID)
        .width('100%')
        .height('100%')
        .padding({ left: 12, right: 12, top: 10, bottom: 10 })
        .backgroundColor(Color.Transparent)
        .borderRadius(0)
        .caretColor(this.accent)
        .placeholder(PLACEHOLDER, { font: { family: 'monospace', size: 14 }, fontColor: this.secondary })
        .horizontalScrolling(!this.wrap)
        .enableAutoSpacing(false)
        .enableDataDetector(false)
        .onReady(() => this.prepareInput())
        .onWillChange((change: RichEditorChangeValue): boolean => this.allowChange(change))
        .onPaste(() => { this.repaintAll = true; })
        .onDidChange((before: TextRange, after: TextRange) => this.readInput(before, after))
        .onSelectionChange((range: RichEditorRange) => {
          if (this.ready) {
            this.onCursor(range.end ?? this.rich.getCaretOffset());
          }
        })
        .onKeyPreIme((event: KeyEvent): boolean => this.onShortcut(event))
    }
  }

  // Preserve the original bytes if a native rich-text implementation normalises a page on load.
  @Builder
  private buildPlainInput() {
    TextArea({ text: this.plainText, controller: this.fallback, placeholder: PLACEHOLDER })
      .id(INPUT_ID)
      .width('100%')
      .height('100%')
      .fontFamily('monospace')
      .fontSize(14)
      .lineHeight(22)
      .horizontalScrolling(!this.wrap)
      .fontColor(this.primary)
      .caretColor(this.accent)
      .placeholderColor(this.secondary)
      .backgroundColor(Color.Transparent)
      .borderRadius(0)
      .padding({ left: 12, right: 12, top: 10, bottom: 10 })
      .onChange((value: string) => {
        this.plainText = value;
        this.onValue(value);
      })
      .onTextSelectionChange((_start: number, end: number) => this.onCursor(end))
      .onKeyPreIme((event: KeyEvent): boolean => this.onShortcut(event))
      .onPaste((value: string, event: PasteEvent) => {
        if (value.length > USER_SCRIPT_CODE_PAGE_EDIT_LIMIT && event.preventDefault !== undefined) {
          const range = this.fallback.getSelection();
          if (range?.start !== undefined && range?.end !== undefined) {
            event.preventDefault();
            this.onValue(this.plainText.substring(0, Math.min(range.start, range.end)) + value +
              this.plainText.substring(Math.max(range.start, range.end)));
          }
        }
      })
  }

  private textStyle(color: string): RichEditorTextStyle {
    return { fontFamily: 'monospace', fontSize: 14, lineHeight: 22, fontColor: color };
  }

  private prepareInput(): void {
    if (this.ready) {
      return;
    }
    try {
      this.rich.setTypingStyle(this.textStyle(this.primary));
      if (this.text.length > 0) {
        this.rich.addTextSpan(this.text, { style: this.textStyle(this.primary) });
        if (this.rich.toStyledString({}).getString() !== this.text) {
          this.usePlainText();
          return;
        }
        this.rich.setCaretOffset(0);
        this.rich.scrollToVisible({ start: 0, end: 0 });
      }
      this.initialStyleIntact = true;
      this.ready = true;
      this.schedulePaint(0);
    } catch (_error) {
      this.usePlainText();
    }
  }

  private usePlainText(): void {
    this.stopPaint();
    this.ready = false;
    this.plainText = this.text;
    this.plain = true;
    this.onPlainInput();
  }

  private allowChange(change: RichEditorChangeValue): boolean {
    if (change.replacedImageSpans.length > 0 || change.replacedSymbolSpans.length > 0) {
      return false;
    }
    if (!this.ready) {
      return true;
    }
    // Route oversized pastes through document pagination before native rich text lays them out.
    let inserted = 0;
    for (const span of change.replacedSpans) {
      inserted += span.offsetInSpan[1] - span.offsetInSpan[0];
    }
    if (inserted > 1 || (inserted > 0 && change.rangeBefore.start !== change.rangeBefore.end)) {
      // A paste/replace can rebuild spans even when the text itself does not change.
      this.repaintAll = true;
    }
    if (inserted <= USER_SCRIPT_CODE_PAGE_EDIT_LIMIT) {
      return true;
    }
    const start = change.rangeBefore.start ?? 0;
    const end = change.rangeBefore.end ?? start;
    const paste = change.replacedSpans.map((span: RichEditorTextSpanResult): string =>
      span.value.substring(span.offsetInSpan[0], span.offsetInSpan[1])).join('');
    this.onValue(this.text.substring(0, start) + paste + this.text.substring(end));
    return false;
  }

  // A deletion needs no native readback. For insertion or replacement, extract just
  // the changed UTF-16 range and leave every other styled span in ArkUI.
  private readChangedText(before: TextRange, after: TextRange): string {
    const start = before.start;
    const oldEnd = before.end;
    const newEnd = after.end;
    if (start !== undefined && oldEnd !== undefined && newEnd !== undefined &&
      start === after.start && start >= 0 && start <= oldEnd && oldEnd <= this.text.length && newEnd >= start) {
      const inserted = start === newEnd ? '' : this.rich.toStyledString(after).getString();
      if (inserted.length === newEnd - start) {
        return this.text.substring(0, start) + inserted + this.text.substring(oldEnd);
      }
    }
    // Some native operations (such as moving a selection) report non-coincident ranges.
    this.repaintAll = true;
    return this.rich.toStyledString({}).getString();
  }

  private readInput(before: TextRange, after: TextRange): void {
    if (!this.ready) {
      return;
    }
    this.initialStyleIntact = false;
    const value = this.readChangedText(before, after);
    if (this.text === value) {
      this.repaintAll = true;
      this.schedulePaint(PAINT_AFTER_INPUT_MS);
      return;
    }
    this.text = value;
    this.onValue(value);
    this.onCursor(this.rich.getCaretOffset());
    if (value.length <= USER_SCRIPT_CODE_PAGE_EDIT_LIMIT && (this.highlight || this.repaintAll)) {
      this.schedulePaint(PAINT_AFTER_INPUT_MS);
    }
  }

  private selectRange(range: UserScriptCodeMatch): void {
    this.getUIContext().getFocusController().requestFocus(INPUT_ID);
    if (this.plain) {
      if (range.start === range.end) {
        this.fallback.caretPosition(range.start);
      } else {
        this.fallback.setTextSelection(range.start, range.end, { menuPolicy: MenuPolicy.HIDE });
      }
      this.fallback.scrollToVisible(range);
    } else {
      if (range.start === range.end) {
        this.rich.setCaretOffset(range.start);
      } else {
        this.rich.setSelection(range.start, range.end, { menuPolicy: MenuPolicy.HIDE });
      }
      this.rich.scrollToVisible(range);
    }
    this.onCursor(range.end);
  }

  private refreshColors(): void {
    this.initialStyleIntact = false;
    this.repaintAll = true;
    if (this.ready) {
      this.schedulePaint(0);
    }
  }

  private stopPaint(): void {
    if (this.paintTimer !== 0) {
      clearTimeout(this.paintTimer);
      this.paintTimer = 0;
    }
  }

  private schedulePaint(delay: number): void {
    this.stopPaint();
    this.paintTimer = setTimeout(() => {
      this.paintTimer = 0;
      if (!this.ready) {
        return;
      }
      if (this.rich.getPreviewText()?.value.length) {
        // Cancelling the IME candidate does not necessarily produce another edit event.
        this.schedulePaint(160);
        return;
      }
      const resetStyle = !this.initialStyleIntact;
      this.initialStyleIntact = false;
      if (this.repaintAll && resetStyle) {
        this.rich.setTypingStyle(this.textStyle(this.primary));
      }
      if (!this.highlight) {
        if (this.repaintAll && resetStyle && this.text.length > 0) {
          this.setRangeStyle(0, this.text.length, this.primary);
        }
        this.repaintAll = false;
        return;
      }
      const range = this.paintPlan.update(this.text, this.repaintAll);
      if (resetStyle && range.end > range.start) {
        this.setRangeStyle(range.start, range.end, this.primary);
      }
      this.paintBatch(range.tokens, 0);
    }, delay);
  }

  private paintBatch(tokens: UserScriptCodeToken[], start: number): void {
    const deadline = Date.now() + PAINT_TIME_BUDGET_MS;
    const limit = Math.min(start + PAINT_BATCH_LIMIT, tokens.length);
    let end = start;
    while (end < limit) {
      const token = tokens[end++];
      // The base span owns font metrics. Updating only color avoids resetting layout for each token.
      this.rich.updateSpanStyle({
        start: token.start, end: token.end, textStyle: { fontColor: this.tokenColor(token.kind) }
      });
      if (Date.now() >= deadline) {
        break;
      }
    }
    // A keystroke that interrupts this pass must invalidate the unfinished ranges.
    this.repaintAll = end < tokens.length;
    if (this.repaintAll) {
      this.paintTimer = setTimeout(() => {
        this.paintTimer = 0;
        if (!this.ready) {
          return;
        }
        if (this.rich.getPreviewText()?.value.length) {
          this.schedulePaint(160);
        } else {
          this.paintBatch(tokens, end);
        }
      }, 8);
    }
  }

  private setRangeStyle(start: number, end: number, color: string): void {
    this.rich.updateSpanStyle({ start: start, end: end, textStyle: this.textStyle(color) });
  }

  private tokenColor(kind: UserScriptCodeTokenKind): string {
    const dark = this.mode === 'dark';
    switch (kind) {
      case 'comment': return dark ? '#98A5B5' : '#657386';
      case 'directive': return dark ? '#61D9CF' : '#006C70';
      case 'keyword': return dark ? '#D8A6FF' : '#8336B5';
      case 'string': return dark ? '#A6DDA3' : '#24733D';
      case 'literal': return dark ? '#FFBA83' : '#AD4F06';
      case 'call': return dark ? '#8CBFFF' : '#1559AF';
    }
  }
}
