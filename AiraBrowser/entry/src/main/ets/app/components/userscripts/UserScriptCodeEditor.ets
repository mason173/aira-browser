import { FrameCallback } from '@kit.ArkUI';
import { KeyCode } from '@kit.InputKit';
import {
  BROWSER_THEME_STORAGE_ACCENT_KEY,
  BROWSER_THEME_STORAGE_CONTROL_BACKGROUND_KEY,
  BROWSER_THEME_STORAGE_DIVIDER_KEY,
  BROWSER_THEME_STORAGE_PRESSED_BACKGROUND_KEY,
  BROWSER_THEME_STORAGE_TEXT_PRIMARY_KEY,
  BROWSER_THEME_STORAGE_TEXT_SECONDARY_KEY
} from '../../../core/theme/BrowserThemeStorageKeys';
import { UserScriptCodeDocument, UserScriptCodeMatch } from '../../../core/userscripts/UserScriptCodeDocument';
import { UserScriptCodeInput, UserScriptCodeInputHandle } from './UserScriptCodeInput';

const SEARCH_ID: string = 'aira-script-find';
const LINE_ID: string = 'aira-script-line';

class CodeSelectionFrame extends FrameCallback {
  private readonly select: () => void;

  constructor(select: () => void) {
    super();
    this.select = select;
  }

  onIdle(_timeLeftInNano: number): void {
    this.select();
  }
}

@Component
export struct UserScriptCodeEditor {
  document: UserScriptCodeDocument = new UserScriptCodeDocument();
  desktop: boolean = false;
  onReview: () => void = () => {};
  onDirtyChange: (dirty: boolean) => void = () => {};
  @StorageProp(BROWSER_THEME_STORAGE_ACCENT_KEY) private accentColor: string = '#0A59F7';
  @StorageProp(BROWSER_THEME_STORAGE_CONTROL_BACKGROUND_KEY) private controlColor: string = '#EEF2F6';
  @StorageProp(BROWSER_THEME_STORAGE_PRESSED_BACKGROUND_KEY) private pressedColor: string = '#DDE4EC';
  @StorageProp(BROWSER_THEME_STORAGE_DIVIDER_KEY) private dividerColor: string = '#E3E8EF';
  @StorageProp(BROWSER_THEME_STORAGE_TEXT_PRIMARY_KEY) private primaryColor: string = '#111318';
  @StorageProp(BROWSER_THEME_STORAGE_TEXT_SECONDARY_KEY) private secondaryColor: string = '#5F6875';
  @State private query: string = '';
  @State private lineQuery: string = '';
  @State private jumping: boolean = false;
  @State private wide: boolean = false;
  @State private wrap: boolean = true;
  @State private highlight: boolean = true;
  @State private plainInput: boolean = false;
  @State private dirty: boolean = false;
  @State private line: number = 1;
  @State private column: number = 1;
  @State private totalLines: number = 1;
  @State private pageIndex: number = 0;
  @State private pageCount: number = 1;
  @State private inputKey: number = 0;
  private handle: UserScriptCodeInputHandle = new UserScriptCodeInputHandle();
  private searchController: TextInputController = new TextInputController();
  private lineController: TextInputController = new TextInputController();
  private selectionRevision: number = 0;

  aboutToAppear(): void {
    this.dirty = this.document.isDirty();
    this.refreshPage();
  }

  aboutToDisappear(): void {
    this.selectionRevision++;
  }

  build() {
    Column() {
      this.buildToolbar()
      Divider().color(this.dividerColor)

      // Keep one native undo history per page. Resizing or toggling colors keeps the input mounted.
      ForEach([this.inputKey], (key: number) => {
        UserScriptCodeInput({
          initialText: this.document.getPageText(),
          handle: this.handle,
          wrap: this.wrap,
          highlight: this.highlight,
          onPlainInput: () => {
            if (key === this.inputKey) {
              this.plainInput = true;
            }
          },
          onValue: (value: string) => {
            if (key === this.inputKey) {
              this.edit(value);
            }
          },
          onCursor: (offset: number) => {
            if (key === this.inputKey) {
              this.updateCursor(offset);
            }
          },
          onShortcut: (event: KeyEvent): boolean => this.shortcut(event)
        })
          .width('100%')
          .layoutWeight(1)
      }, (key: number) => key.toString())

      Divider().color(this.dividerColor)
      this.buildStatusBar()
    }
    .width('100%')
    .height('100%')
    .onAreaChange((_old: Area, area: Area) => {
      this.wide = Number(area.width) >= 540;
    })
  }

  @Builder
  private buildToolbar() {
    Row({ space: 4 }) {
      if (this.jumping) {
        TextInput({ text: this.lineQuery, controller: this.lineController,
          placeholder: $r('app.string.user_script_code_line_range', this.totalLines) })
          .id(LINE_ID)
          .type(InputType.Number)
          .layoutWeight(1)
          .height(34)
          .fontSize(14)
          .fontColor(this.primaryColor)
          .placeholderColor(this.secondaryColor)
          .caretColor(this.accentColor)
          .backgroundColor(this.controlColor)
          .borderRadius(8)
          .padding({ left: 10, right: 8 })
          .enterKeyType(EnterKeyType.Go)
          .maxLength(9)
          .onChange((value: string) => { this.lineQuery = value; })
          .onSubmit(() => this.jump())
          .onKeyPreIme((event: KeyEvent): boolean => this.shortcut(event))
        this.buildToolButton($r('app.string.user_script_code_goto'), true, () => this.jump())
        this.buildIcon($r('sys.symbol.xmark'), $r('app.string.ui_close'), true, () => {
          this.selectionRevision++;
          this.jumping = false;
        })
      } else {
        Row() {
          SymbolGlyph($r('sys.symbol.magnifyingglass'))
            .fontSize(15)
            .fontColor([this.secondaryColor])
          TextInput({ text: this.query, controller: this.searchController,
            placeholder: $r('app.string.user_script_code_search') })
            .id(SEARCH_ID)
            .layoutWeight(1)
            .height(34)
            .fontSize(14)
            .fontColor(this.primaryColor)
            .placeholderColor(this.secondaryColor)
            .caretColor(this.accentColor)
            .backgroundColor(Color.Transparent)
            .padding({ left: 6, right: 4 })
            .enterKeyType(EnterKeyType.Search)
            .maxLength(512)
            .onChange((value: string) => { this.query = value; })
            .onSubmit(() => this.find(false))
            .onKeyPreIme((event: KeyEvent): boolean => this.shortcut(event, true))
          if (this.desktop && this.wide && this.query.length === 0) {
            Text('Ctrl+F').fontSize(11).fontColor(this.secondaryColor).hitTestBehavior(HitTestMode.None)
          }
        }
        .layoutWeight(1)
        .height(34)
        .borderRadius(8)
        .padding({ left: 9, right: 8 })
        .backgroundColor(this.controlColor)
        this.buildIcon($r('sys.symbol.arrow_up'), $r('app.string.user_script_code_previous_match'),
          this.query.length > 0, () => this.find(true))
        this.buildIcon($r('sys.symbol.arrow_down'), $r('app.string.user_script_code_next_match'),
          this.query.length > 0, () => this.find(false))
        if (this.wide) {
          this.buildToolButton($r('app.string.user_script_code_goto'), false, () => this.focusField(true))
        }
      }
      if (this.wide) {
        Divider().vertical(true).height(16).color(this.dividerColor)
        this.buildFormatButtons()
      }
    }
    .width('100%')
    .height(this.desktop ? 46 : 50)
    .padding({ left: 8, right: 8 })
  }

  @Builder
  private buildFormatButtons() {
    this.buildToolButton($r('app.string.user_script_code_wrap'), this.wrap, () => this.wrap = !this.wrap)
    if (!this.plainInput) {
      this.buildToolButton($r('app.string.user_script_code_highlight'), this.highlight,
        () => this.highlight = !this.highlight)
    }
  }

  @Builder
  private buildStatusBar() {
    Row({ space: 4 }) {
      if (this.wide) {
        Text('JavaScript')
          .fontSize(12)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.secondaryColor)
          .margin({ left: 6, right: 4 })
        if (this.dirty) {
          Text($r('app.string.user_script_code_unsaved'))
            .fontColor(this.accentColor).fontSize(12).maxLines(1)
        }
        Blank()
      }
      Button($r('app.string.user_script_code_position', this.line, this.column))
        .type(ButtonType.Normal)
        .height(this.desktop ? 30 : 36)
        .fontSize(12)
        .fontColor(this.secondaryColor)
        .backgroundColor(Color.Transparent)
        .borderRadius(6)
        .padding({ left: 4, right: 4 })
        .accessibilityDescription($r('app.string.user_script_code_goto'))
        .bindTips('Ctrl+G')
        .onClick(() => this.focusField(true))
      if (this.wide) {
        Text($r('app.string.user_script_code_total_lines', this.totalLines))
          .fontSize(12)
          .fontColor(this.secondaryColor)
          .maxLines(1)
          .margin({ right: 6 })
      } else {
        Blank()
        this.buildFormatButtons()
      }
      if (this.wide && this.pageCount > 1) {
        Divider().vertical(true).height(16).color(this.dividerColor)
        this.buildPagination()
      }
    }
    .height(this.desktop ? 38 : 44)
    .width('100%')
    .padding({ left: 6, right: 6 })
    if (!this.wide && this.pageCount > 1) {
      Row({ space: 6 }) {
        this.buildPagination()
      }
      .width('100%')
      .height(40)
      .justifyContent(FlexAlign.Center)
    }
  }

  @Builder
  private buildPagination() {
    this.buildIcon($r('sys.symbol.chevron_left'), $r('app.string.user_script_code_previous'),
      this.pageIndex > 0, () => this.movePage(-1))
    Text(`${this.pageIndex + 1} / ${this.pageCount}`)
      .fontSize(12).fontColor(this.secondaryColor).maxLines(1)
    this.buildIcon($r('sys.symbol.chevron_right'), $r('app.string.user_script_code_next'),
      this.pageIndex + 1 < this.pageCount, () => this.movePage(1))
  }

  @Builder
  private buildToolButton(label: Resource, active: boolean, action: () => void) {
    Button(label)
      .height(this.desktop ? 30 : 36)
      .type(ButtonType.Normal)
      .borderRadius(8)
      .padding({ left: this.wide ? 10 : 7, right: this.wide ? 10 : 7 })
      .fontColor(active ? this.accentColor : this.secondaryColor)
      .fontWeight(active ? FontWeight.Medium : FontWeight.Regular)
      .fontSize(13)
      .backgroundColor(active ? this.pressedColor : Color.Transparent)
      .onClick(() => action())
  }

  @Builder
  private buildIcon(icon: Resource, label: Resource, enabled: boolean, action: () => void) {
    Button() {
      SymbolGlyph(icon).fontSize(16).fontColor([this.primaryColor])
    }
    .width(this.desktop ? 32 : 38)
    .height(this.desktop ? 32 : 38)
    .type(ButtonType.Normal)
    .borderRadius(8)
    .backgroundColor(Color.Transparent)
    .accessibilityText(label)
    .bindTips(label)
    .enabled(enabled)
    .opacity(enabled ? 1 : 0.35)
    .onClick(() => action())
  }

  private edit(value: string): void {
    if (value === this.document.getPageText()) {
      return;
    }
    this.selectionRevision++;
    this.document.editPage(value);
    if (value !== this.document.getPageText()) {
      this.refreshPage();
    }
    this.totalLines = this.document.getLineCount();
    const dirty = this.document.isDirty();
    if (dirty !== this.dirty) {
      this.dirty = dirty;
      this.onDirtyChange(dirty);
    }
  }

  private updateCursor(offset: number): void {
    if (offset >= 0) {
      const position = this.document.positionAt(offset);
      this.line = position.line;
      this.column = position.column;
    }
  }

  private refreshPage(): void {
    this.selectionRevision++;
    this.pageIndex = this.document.getPageIndex();
    this.pageCount = this.document.getPageCount();
    this.totalLines = this.document.getLineCount();
    this.updateCursor(0);
    this.plainInput = false;
    this.handle = new UserScriptCodeInputHandle();
    this.inputKey++;
  }

  private movePage(delta: number): void {
    this.document.showPage(this.pageIndex + delta);
    this.refreshPage();
  }

  private jump(): void {
    const range = this.document.goToLine(Number(this.lineQuery));
    if (range === undefined) {
      this.getUIContext().getPromptAction().showToast({
        message: $r('app.string.user_script_code_line_range', this.totalLines), duration: 1500
      });
      return;
    }
    this.jumping = false;
    this.selectAfterLayout(range);
  }

  private find(backwards: boolean): void {
    if (this.query.length === 0) {
      this.focusField(false);
      return;
    }
    const text = this.document.getPageText();
    const match = backwards ? this.document.findPrevious(this.query) : this.document.findNext(this.query);
    if (match === undefined) {
      this.getUIContext().getPromptAction().showToast({
        message: $r('app.string.user_script_code_not_found'), duration: 1500
      });
      return;
    }
    if (text !== this.document.getPageText() || this.pageCount !== this.document.getPageCount()) {
      this.refreshPage();
    }
    this.selectAfterLayout(match);
  }

  private selectAfterLayout(match: UserScriptCodeMatch): void {
    if (this.pageIndex !== this.document.getPageIndex()) {
      this.refreshPage();
    }
    const revision = ++this.selectionRevision;
    this.getUIContext().postFrameCallback(new CodeSelectionFrame((): void => {
      if (revision !== this.selectionRevision) {
        return;
      }
      try {
        this.handle.select?.(match);
      } catch (_error) {
        // A dialog may have taken focus while ArkUI laid out the requested page.
      }
    }));
  }

  private focusField(line: boolean): void {
    this.jumping = line;
    this.lineQuery = '';
    const revision = ++this.selectionRevision;
    this.getUIContext().postFrameCallback(new CodeSelectionFrame((): void => {
      if (revision !== this.selectionRevision || line !== this.jumping) {
        return;
      }
      try {
        this.getUIContext().getFocusController().requestFocus(line ? LINE_ID : SEARCH_ID);
        if (!line && this.query.length > 0) {
          this.searchController.setTextSelection(0, this.query.length, { menuPolicy: MenuPolicy.HIDE });
        }
      } catch (_error) {
        // The field can be detached when the editor yields to the review screen.
      }
    }));
  }

  private shortcut(event: KeyEvent, inSearch: boolean = false): boolean {
    if (event.type !== KeyType.Down) {
      return false;
    }
    if (event.keyCode === KeyCode.KEYCODE_F3 ||
      (inSearch && event.keyCode === KeyCode.KEYCODE_ENTER && event.getModifierKeyState?.(['Shift']))) {
      this.find(event.getModifierKeyState?.(['Shift']) === true);
      return true;
    }
    if (!event.getModifierKeyState?.(['Ctrl'])) {
      return false;
    }
    switch (event.keyCode) {
      case KeyCode.KEYCODE_F:
        this.focusField(false);
        return true;
      case KeyCode.KEYCODE_G:
        this.focusField(true);
        return true;
      case KeyCode.KEYCODE_S:
        this.onReview();
        return true;
      default:
        return false;
    }
  }
}
