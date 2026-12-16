import { BookmarkNode, BookmarkStorageScope } from '../../../common/models/BrowserModels';
import {
  sharedBookmarkRepository,
  sharedHistoryRepository,
  sharedPreferencesRepository
} from '../../bootstrap/BrowserAppRuntime';
import { AiraRenderableIconId } from '../../../core/resources/GeneratedAiraIconCatalog';
import {
  appendOtherBookmarksFolder,
  BROWSER_LARGE_SCREEN_OVERFLOW_BOOKMARK_EMPTY_MESSAGE,
  BROWSER_LARGE_SCREEN_OVERFLOW_FLYOUT_GAP_VP,
  BROWSER_LARGE_SCREEN_OVERFLOW_FLYOUT_WIDTH_VP,
  BROWSER_LARGE_SCREEN_OVERFLOW_HISTORY_LIMIT,
  BrowserLargeScreenOverflowBookmarkItem,
  BrowserLargeScreenOverflowHistoryItem,
  DesktopMenuHover,
  projectOverflowBookmarkItems,
  projectOverflowHistoryItems,
  resolveOverflowBookmarkOtherRootId,
  resolveOverflowBookmarkScope,
  resolveOverflowBookmarkToolbarRootId,
  resolveOverflowHistoryEmptyMessage,
  visibleBookmarkColumns
} from '../../../core/browser/BrowserLargeScreenOverflowFlyoutViewModel';
import { toggleDesktopBookmarkBarVisibility } from '../../../core/browser/DesktopBookmarkBarVisibility';
import { resolveBrowserDesktopMenuShortcutLabel } from '../../../core/browser/BrowserDesktopMenuShortcutCatalog';
import {
  alignDesktopSubmenuTop,
  BROWSER_DESKTOP_MENU_CORNER_RADIUS_VP,
  BROWSER_DESKTOP_MENU_DIVIDER_BLOCK_VP,
  BROWSER_DESKTOP_MENU_SHADOW_OFFSET_Y_VP,
  BROWSER_DESKTOP_MENU_SHADOW_RADIUS_VP,
  BROWSER_DESKTOP_MENU_DIVIDER_HORIZONTAL_MARGIN_VP,
  BROWSER_DESKTOP_MENU_DIVIDER_WIDTH_VP,
  BROWSER_DESKTOP_MENU_HORIZONTAL_INSET_VP,
  BROWSER_DESKTOP_MENU_ITEM_CORNER_RADIUS_VP,
  BROWSER_DESKTOP_MENU_ITEM_HEIGHT_VP,
  BROWSER_DESKTOP_MENU_ITEM_HORIZONTAL_PADDING_VP,
  BROWSER_DESKTOP_MENU_SHORTCUT_LINE_HEIGHT_VP,
  BROWSER_DESKTOP_MENU_SHORTCUT_TEXT_SIZE_FP,
  BROWSER_DESKTOP_MENU_TEXT_SIZE_FP,
  BROWSER_DESKTOP_MENU_VERTICAL_INSET_VP,
  desktopSubmenuRowTop
} from '../../../core/browser/BrowserDesktopMenuPresentationTokens';
import { BOOKMARK_STATS_VERSION_KEY } from '../../../core/bookmarks/BookmarkStatsVersionSignal';
import {
  BROWSER_APPEARANCE_STORAGE_DESKTOP_BOOKMARK_BAR_VISIBLE_KEY,
  BROWSER_THEME_STORAGE_ACCENT_KEY,
  BROWSER_THEME_STORAGE_PAGE_BACKGROUND_KEY,
  BROWSER_THEME_STORAGE_DIVIDER_KEY,
  BROWSER_THEME_STORAGE_SURFACE_BACKGROUND_KEY,
  BROWSER_THEME_STORAGE_TEXT_PRIMARY_KEY,
  BROWSER_THEME_STORAGE_TEXT_SECONDARY_KEY
} from '../../../core/theme/BrowserThemeStorageKeys';
import { AiraIcon } from '../common/AiraIcon';

const FLYOUT_DIVIDER_MARGIN_VP: number = 4;

@Component
struct BrowserLargeScreenOverflowFlyoutPanel {
  @Prop maxHeightVp: number = 320;
  @Prop columnWidthVp: number = BROWSER_LARGE_SCREEN_OVERFLOW_FLYOUT_WIDTH_VP;
  private readonly scroller: Scroller = new Scroller();
  onVerticalScroll: (offset: number) => void = (_offset: number): void => {};
  @BuilderParam content: () => void = this.emptyContent;
  @StorageProp(BROWSER_THEME_STORAGE_SURFACE_BACKGROUND_KEY)
  private storedSurfaceBackgroundColor: string = '#FFFFFF';

  build() {
    Column() {
      Scroll(this.scroller) {
        Column() {
          this.content()
        }
        .width('100%')
        .padding({
          left: BROWSER_DESKTOP_MENU_HORIZONTAL_INSET_VP,
          right: BROWSER_DESKTOP_MENU_HORIZONTAL_INSET_VP,
          top: BROWSER_DESKTOP_MENU_VERTICAL_INSET_VP,
          bottom: BROWSER_DESKTOP_MENU_VERTICAL_INSET_VP
        })
      }
      .width(this.columnWidthVp)
      .constraintSize({ maxHeight: this.maxHeightVp })
      .scrollable(ScrollDirection.Vertical)
      .scrollBar(BarState.Auto)
      .edgeEffect(EdgeEffect.None)
      .align(Alignment.Top)
      .clip(true)
      .borderRadius(BROWSER_DESKTOP_MENU_CORNER_RADIUS_VP)
      .onDidScroll((): void => {
        this.onVerticalScroll(this.scroller.offset()?.yOffset ?? 0);
      })
    }
    .width(this.columnWidthVp)
    .backgroundColor(this.storedSurfaceBackgroundColor)
    .borderRadius(BROWSER_DESKTOP_MENU_CORNER_RADIUS_VP)
    .clip(false)
    .shadow({
      radius: BROWSER_DESKTOP_MENU_SHADOW_RADIUS_VP,
      color: $r('app.color.elevation_shadow'),
      offsetX: 0,
      offsetY: BROWSER_DESKTOP_MENU_SHADOW_OFFSET_Y_VP
    })
  }

  @Builder
  private emptyContent() {
  }
}

@Component
export struct BrowserLargeScreenOverflowFlyoutHost {
  @Prop @Watch('handleKindChanged') kind: string = '';
  @Prop @Watch('handlePrivateModeChanged') privateMode: boolean = false;
  @Prop canAddBookmark: boolean = false;
  @Prop @Watch('resetBookmarkPath') maxHeightVp: number = 320;
  @Prop columnWidthVp: number = BROWSER_LARGE_SCREEN_OVERFLOW_FLYOUT_WIDTH_VP;
  @Prop @Watch('resetBookmarkPath') columnLimit: number = 1;
  @Prop triggerTopVp: number = 0;
  onHoverChange: (hovered: boolean) => void = (_hovered: boolean): void => {};
  onOpenHistory: (item: BrowserLargeScreenOverflowHistoryItem) => void =
    (_item: BrowserLargeScreenOverflowHistoryItem): void => {};
  onOpenHistoryPage: () => void = (): void => {};
  onOpenBookmark: (item: BrowserLargeScreenOverflowBookmarkItem) => void =
    (_item: BrowserLargeScreenOverflowBookmarkItem): void => {};
  onAddBookmark: () => void = (): void => {};
  onOpenManager: () => void = (): void => {};

  @StorageProp(BROWSER_APPEARANCE_STORAGE_DESKTOP_BOOKMARK_BAR_VISIBLE_KEY)
  @Watch('syncBookmarkBarChecked')
  private storedBookmarkBarVisible: boolean = true;
  /**
   * Popup content does not repaint a @StorageProp checkmark until the menu is reopened.
   * This local flag is what the open menu actually draws, and it is flipped on click.
   */
  @State private bookmarkBarChecked: boolean = true;
  private bookmarkBarTogglePending: boolean = false;
  @StorageProp(BOOKMARK_STATS_VERSION_KEY)
  @Watch('handleBookmarkStatsChanged')
  private storedBookmarkStatsVersion: number = 0;
  @StorageProp(BROWSER_THEME_STORAGE_PAGE_BACKGROUND_KEY)
  private storedPageBackgroundColor: string = '#F2F3F5';
  @StorageProp(BROWSER_THEME_STORAGE_DIVIDER_KEY)
  private storedDividerColor: string = '#E3E8EF';
  @StorageProp(BROWSER_THEME_STORAGE_ACCENT_KEY)
  private storedAccentColor: string = '#0A59F7';
  @StorageProp(BROWSER_THEME_STORAGE_TEXT_PRIMARY_KEY)
  private storedPrimaryTextColor: string = '#111318';
  @StorageProp(BROWSER_THEME_STORAGE_TEXT_SECONDARY_KEY)
  private storedSecondaryTextColor: string = '#5F6875';

  @State private historyItems: BrowserLargeScreenOverflowHistoryItem[] = [];
  @State private historyReady: boolean = false;
  @State private bookmarkPath: string[] = [];
  @State private bookmarkColumnOffsets: number[] = [];
  @State private hoveredBookmarkId: string = '';
  @State private hoveredHistoryId: string = '';
  @State private hoveredCommand: string = '';
  private prepareVersion: number = 0;
  private readonly folderHover: DesktopMenuHover = new DesktopMenuHover();
  private readonly columnScrollOffsets: Map<string, number> = new Map<string, number>();

  aboutToAppear(): void {
    this.bookmarkBarChecked = this.storedBookmarkBarVisible;
    void this.prepare();
  }

  aboutToDisappear(): void {
    this.prepareVersion += 1;
    this.folderHover.cancel();
  }

  build() {
    Row() {
      if (this.kind === 'bookmarks') {
        this.buildBookmarkColumns()
      } else if (this.kind === 'history') {
        this.buildHistoryColumn()
      }
    }
    .alignItems(VerticalAlign.Top)
    .onHover((hovered: boolean): void => {
      if (!hovered) {
        this.folderHover.cancel();
      }
      this.onHoverChange(hovered);
    })
  }

  @Builder
  private buildHistoryColumn() {
    Column() {
      BrowserLargeScreenOverflowFlyoutPanel({ maxHeightVp: this.maxHeightVp, columnWidthVp: this.columnWidthVp }) {
        this.buildHistoryHeader()
        this.buildDivider()
        if (this.historyItems.length === 0) {
          this.buildMessage(resolveOverflowHistoryEmptyMessage(this.privateMode, this.historyReady))
        }
        ForEach(this.historyItems, (item: BrowserLargeScreenOverflowHistoryItem) => {
          this.buildHistoryRow(item)
        }, (item: BrowserLargeScreenOverflowHistoryItem) => item.id)
      }
    }
    .width(this.columnWidthVp + BROWSER_LARGE_SCREEN_OVERFLOW_FLYOUT_GAP_VP)
    .padding({ right: BROWSER_LARGE_SCREEN_OVERFLOW_FLYOUT_GAP_VP })
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  private buildBookmarkColumns() {
    ForEach(visibleBookmarkColumns(this.toolbarRootId(), this.bookmarkPath, this.columnLimit), (parentId: string) => {
      this.buildBookmarkColumn(parentId)
    }, (parentId: string) => parentId)
  }

  @Builder
  private buildBookmarkColumn(parentId: string) {
    Column() {
      BrowserLargeScreenOverflowFlyoutPanel({
        maxHeightVp: Math.max(1, this.maxHeightVp - this.columnOffset(parentId)),
        columnWidthVp: this.columnWidthVp,
        onVerticalScroll: (offset: number): void => {
          this.rememberColumnScroll(parentId, offset);
        }
      }) {
        if (this.isBookmarkRoot(parentId)) {
          this.buildBookmarkHeader()
          this.buildDivider()
        } else if (this.columnDepth(parentId) >= this.columnLimit) {
          this.buildCommandRow('browser.toolbar.back', $r('app.string.bottom_panel_back'), false, false, 'back')
          this.buildDivider()
        }
        if (this.bookmarkItems(parentId).length === 0) {
          this.buildMessage(BROWSER_LARGE_SCREEN_OVERFLOW_BOOKMARK_EMPTY_MESSAGE)
        }
        ForEach(this.bookmarkItems(parentId), (item: BrowserLargeScreenOverflowBookmarkItem, rowIndex: number) => {
          this.buildBookmarkRow(parentId, item, rowIndex)
        }, (item: BrowserLargeScreenOverflowBookmarkItem, index: number) =>
          `${item.id}:${index}:${item.title}:${item.url}`)
      }
    }
    .width(this.columnWidthVp + BROWSER_LARGE_SCREEN_OVERFLOW_FLYOUT_GAP_VP)
    .margin({ top: this.columnOffset(parentId) })
    .padding({ right: BROWSER_LARGE_SCREEN_OVERFLOW_FLYOUT_GAP_VP })
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  private buildHistoryHeader() {
    this.buildCommandRow('browser.shortcut.history', $r('app.string.settings_shortcuts_history'), false, false, 'historyPage')
  }

  @Builder
  private buildBookmarkHeader() {
    if (this.canAddBookmark) {
      this.buildCommandRow('browser.toolbar.addBookmark', $r('app.string.history_add_bookmark'), false, false, 'add')
    }
    this.buildCommandRow('browser.shortcut.bookmarks', $r('app.string.settings_appearance_bookmark_bar'), this.bookmarkBarChecked, false, 'bar')
    this.buildCommandRow('bookmarks.folder', $r('app.string.settings_shortcuts_bookmarks'), false, false, 'manager')
  }

  @Builder
  private buildHistoryRow(item: BrowserLargeScreenOverflowHistoryItem) {
    Row({ space: 10 }) {
      AiraIcon({
        airaIconId: 'browser.shortcut.history',
        iconSize: 18,
        iconColor: this.storedPrimaryTextColor
      })
      Text(item.title)
        .layoutWeight(1)
        .fontSize(BROWSER_DESKTOP_MENU_TEXT_SIZE_FP)
        .fontColor(this.storedPrimaryTextColor)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .width('100%')
    .height(BROWSER_DESKTOP_MENU_ITEM_HEIGHT_VP)
    .padding({
      left: BROWSER_DESKTOP_MENU_ITEM_HORIZONTAL_PADDING_VP,
      right: BROWSER_DESKTOP_MENU_ITEM_HORIZONTAL_PADDING_VP
    })
    .backgroundColor(this.menuRowBackground(this.hoveredHistoryId === item.id))
    .borderRadius(BROWSER_DESKTOP_MENU_ITEM_CORNER_RADIUS_VP)
    .clip(true)
    .hoverEffect(HoverEffect.None)
    .onHover((hovered: boolean): void => {
      this.hoveredHistoryId = hovered
        ? item.id
        : (this.hoveredHistoryId === item.id ? '' : this.hoveredHistoryId);
    })
    .onClick((): void => {
      this.onOpenHistory(item);
    })
  }

  @Builder
  private buildBookmarkRow(parentId: string, item: BrowserLargeScreenOverflowBookmarkItem, rowIndex: number) {
    Row({ space: 10 }) {
      AiraIcon({
        airaIconId: this.bookmarkItemIcon(item.folder),
        iconSize: 18,
        iconColor: this.storedPrimaryTextColor
      })
      Text(item.title)
        .layoutWeight(1)
        .fontSize(BROWSER_DESKTOP_MENU_TEXT_SIZE_FP)
        .fontColor(this.storedPrimaryTextColor)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      if (item.folder) {
        SymbolGlyph($r('sys.symbol.chevron_left'))
          .fontSize(12)
          .fontColor([this.storedSecondaryTextColor])
      }
    }
    .width('100%')
    .height(BROWSER_DESKTOP_MENU_ITEM_HEIGHT_VP)
    .padding({
      left: BROWSER_DESKTOP_MENU_ITEM_HORIZONTAL_PADDING_VP,
      right: BROWSER_DESKTOP_MENU_ITEM_HORIZONTAL_PADDING_VP
    })
    .backgroundColor(this.menuRowBackground(this.hoveredBookmarkId === item.id ||
      this.bookmarkPath[this.columnDepth(parentId)] === item.id))
    .borderRadius(BROWSER_DESKTOP_MENU_ITEM_CORNER_RADIUS_VP)
    .clip(true)
    .hoverEffect(HoverEffect.None)
    .onHover((hovered: boolean): void => {
      this.handleBookmarkHover(parentId, item, rowIndex, hovered);
    })
    .onClick((): void => {
      this.handleBookmarkClick(parentId, item, rowIndex);
    })
  }

  @Builder
  private buildCommandRow(
    iconId: AiraRenderableIconId,
    label: ResourceStr,
    selected: boolean,
    submenu: boolean,
    command: string
  ) {
    Row({ space: 10 }) {
      AiraIcon({
        airaIconId: iconId,
        iconSize: 18,
        iconColor: (command === 'bar' ? this.bookmarkBarChecked : selected)
          ? this.storedAccentColor
          : this.storedPrimaryTextColor
      })
      Text(label)
        .layoutWeight(1)
        .fontSize(BROWSER_DESKTOP_MENU_TEXT_SIZE_FP)
        .fontColor(this.storedPrimaryTextColor)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      this.buildShortcutLabel(command)
      if (command === 'bar' ? this.bookmarkBarChecked : selected) {
        SymbolGlyph($r('sys.symbol.checkmark'))
          .fontSize(16)
          .fontColor([this.storedAccentColor])
      }
      if (submenu) {
        SymbolGlyph($r('sys.symbol.chevron_right'))
          .fontSize(12)
          .fontColor([this.storedSecondaryTextColor])
      }
    }
    .width('100%')
    .height(BROWSER_DESKTOP_MENU_ITEM_HEIGHT_VP)
    .padding({
      left: BROWSER_DESKTOP_MENU_ITEM_HORIZONTAL_PADDING_VP,
      right: BROWSER_DESKTOP_MENU_ITEM_HORIZONTAL_PADDING_VP
    })
    .backgroundColor(this.menuRowBackground(this.hoveredCommand === command))
    .borderRadius(BROWSER_DESKTOP_MENU_ITEM_CORNER_RADIUS_VP)
    .clip(true)
    .hoverEffect(HoverEffect.None)
    .onHover((hovered: boolean): void => {
      this.hoveredCommand = hovered
        ? command
        : (this.hoveredCommand === command ? '' : this.hoveredCommand);
      if (hovered && command !== 'back') {
        this.folderHover.schedule((): void => {
          if (this.hoveredCommand === command) {
            this.retainFolderDepth(0);
          }
        }, true);
      }
    })
    .onClick((): void => {
      this.dispatchCommand(command);
    })
  }

  @Builder
  private buildMessage(message: string) {
    Text(message)
      .width('100%')
      .constraintSize({ minHeight: BROWSER_DESKTOP_MENU_ITEM_HEIGHT_VP })
      .padding({
        left: BROWSER_DESKTOP_MENU_ITEM_HORIZONTAL_PADDING_VP,
        right: BROWSER_DESKTOP_MENU_ITEM_HORIZONTAL_PADDING_VP,
        top: 12,
        bottom: 12
      })
      .fontSize(BROWSER_DESKTOP_MENU_TEXT_SIZE_FP)
      .fontColor(this.storedSecondaryTextColor)
      .maxLines(2)
      .textOverflow({ overflow: TextOverflow.Ellipsis })
  }

  @Builder
  private buildShortcutLabel(actionId: string) {
    if (resolveBrowserDesktopMenuShortcutLabel(actionId).length > 0) {
      Text(resolveBrowserDesktopMenuShortcutLabel(actionId))
        .fontSize(BROWSER_DESKTOP_MENU_SHORTCUT_TEXT_SIZE_FP)
        .lineHeight(BROWSER_DESKTOP_MENU_SHORTCUT_LINE_HEIGHT_VP)
        .fontColor(this.storedSecondaryTextColor)
        .maxLines(1)
        .flexShrink(0)
    }
  }

  @Builder
  private buildDivider() {
    Divider()
      .strokeWidth(BROWSER_DESKTOP_MENU_DIVIDER_WIDTH_VP)
      .color(this.storedDividerColor)
      .margin({
        left: BROWSER_DESKTOP_MENU_DIVIDER_HORIZONTAL_MARGIN_VP,
        right: BROWSER_DESKTOP_MENU_DIVIDER_HORIZONTAL_MARGIN_VP,
        top: FLYOUT_DIVIDER_MARGIN_VP,
        bottom: FLYOUT_DIVIDER_MARGIN_VP
      })
  }

  private handleKindChanged(): void {
    this.hoveredHistoryId = '';
    this.resetBookmarkPath();
    if (this.kind.length > 0) {
      void this.prepare();
    }
  }

  private handlePrivateModeChanged(): void {
    this.historyItems = [];
    this.historyReady = false;
    this.resetBookmarkPath();
    void this.prepare();
  }

  private resetBookmarkPath(): void {
    this.folderHover.cancel();
    this.bookmarkPath = [];
    this.bookmarkColumnOffsets = [];
    this.columnScrollOffsets.clear();
    this.hoveredBookmarkId = '';
    this.hoveredCommand = '';
  }

  private handleBookmarkStatsChanged(): void {
    this.folderHover.cancel();
    let parentId = this.toolbarRootId();
    for (let i = 0; i < this.bookmarkPath.length; i++) {
      const folderId = this.bookmarkPath[i];
      if (!this.bookmarkItems(parentId).some((item: BrowserLargeScreenOverflowBookmarkItem): boolean =>
        item.id === folderId && item.folder)) {
        this.retainFolderDepth(i);
        break;
      }
      parentId = folderId;
    }
  }

  private menuRowBackground(hovered: boolean): ResourceColor {
    return hovered ? this.storedPageBackgroundColor : Color.Transparent;
  }

  private dispatchCommand(command: string): void {
    this.folderHover.cancel();
    if (command === 'back') {
      this.retainFolderDepth(Math.max(0, this.bookmarkPath.length - 1));
      return;
    }
    if (command === 'add') {
      this.onAddBookmark();
      return;
    }
    if (command === 'bar') {
      void this.toggleBookmarkBarChecked();
      return;
    }
    if (command === 'manager') {
      this.onOpenManager();
      return;
    }
    if (command === 'historyPage') {
      this.onOpenHistoryPage();
    }
  }

  private syncBookmarkBarChecked(): void {
    this.bookmarkBarChecked = this.storedBookmarkBarVisible;
  }

  private async toggleBookmarkBarChecked(): Promise<void> {
    if (this.bookmarkBarTogglePending) {
      return;
    }
    this.bookmarkBarTogglePending = true;
    const previous = this.bookmarkBarChecked;
    this.bookmarkBarChecked = !previous;
    try {
      const visible = await toggleDesktopBookmarkBarVisibility(sharedPreferencesRepository);
      this.bookmarkBarChecked = visible;
    } catch (_error) {
      this.bookmarkBarChecked = previous;
    } finally {
      this.bookmarkBarTogglePending = false;
    }
  }

  private bookmarkItemIcon(folder: boolean): AiraRenderableIconId {
    return folder ? 'bookmarks.folder' : 'browser.toolbar.siteInfo';
  }

  private handleBookmarkHover(
    parentId: string,
    item: BrowserLargeScreenOverflowBookmarkItem,
    rowIndex: number,
    hovered: boolean
  ): void {
    if (!hovered) {
      if (this.hoveredBookmarkId === item.id) {
        this.hoveredBookmarkId = '';
        this.folderHover.cancel();
      }
      return;
    }
    this.folderHover.cancel();
    this.hoveredBookmarkId = item.id;
    const depth = this.columnDepth(parentId);
    // Replacing the column under a stationary pointer can open an entire chain by accident.
    if (depth + 1 >= this.columnLimit || this.bookmarkPath[depth] === item.id) {
      return;
    }
    const replacing = this.bookmarkPath.length > depth;
    if (item.folder || replacing) {
      this.folderHover.schedule((): void => {
        if (this.hoveredBookmarkId !== item.id) {
          return;
        }
        if (item.folder) {
          this.openFolder(depth, item.id, this.resolveSubmenuTop(parentId, item.id, rowIndex));
        } else {
          this.retainFolderDepth(depth);
        }
      }, replacing);
    }
  }

  private handleBookmarkClick(
    parentId: string,
    item: BrowserLargeScreenOverflowBookmarkItem,
    rowIndex: number
  ): void {
    this.folderHover.cancel();
    if (item.folder) {
      this.openFolder(this.columnDepth(parentId), item.id, this.resolveSubmenuTop(parentId, item.id, rowIndex));
      return;
    }
    const current = this.bookmarkItems(parentId).find((row: BrowserLargeScreenOverflowBookmarkItem): boolean =>
      row.id === item.id && !row.folder);
    if (current !== undefined) {
      this.onOpenBookmark(current);
    }
  }

  private async prepare(): Promise<void> {
    const version = this.prepareVersion + 1;
    this.prepareVersion = version;
    const privateMode = this.privateMode;
    try {
      if (this.kind === 'bookmarks') {
        await sharedBookmarkRepository.initialize();
        return;
      }
      if (!privateMode) {
        await sharedHistoryRepository.initialize();
        await sharedHistoryRepository.refreshPreview(BROWSER_LARGE_SCREEN_OVERFLOW_HISTORY_LIMIT);
      }
    } catch (_error) {
      if (version !== this.prepareVersion) {
        return;
      }
      this.historyReady = true;
      this.historyItems = [];
      return;
    }
    if (version !== this.prepareVersion) {
      return;
    }
    const visits = privateMode ? [] : sharedHistoryRepository.listVisits(BROWSER_LARGE_SCREEN_OVERFLOW_HISTORY_LIMIT);
    this.historyItems = projectOverflowHistoryItems(
      visits,
      privateMode,
      BROWSER_LARGE_SCREEN_OVERFLOW_HISTORY_LIMIT
    );
    this.historyReady = true;
  }

  private bookmarkScope(): BookmarkStorageScope {
    return resolveOverflowBookmarkScope(this.privateMode);
  }

  private toolbarRootId(): string {
    return resolveOverflowBookmarkToolbarRootId(this.bookmarkScope());
  }

  private isBookmarkRoot(parentId: string): boolean {
    return parentId === this.toolbarRootId();
  }

  private columnDepth(parentId: string): number {
    if (this.isBookmarkRoot(parentId)) {
      return 0;
    }
    const index = this.bookmarkPath.indexOf(parentId);
    return index >= 0 ? index + 1 : 0;
  }

  private bookmarkItems(parentId: string): BrowserLargeScreenOverflowBookmarkItem[] {
    if (this.storedBookmarkStatsVersion < 0) {
      return [];
    }
    const scope = this.bookmarkScope();
    const items = projectOverflowBookmarkItems(sharedBookmarkRepository.listChildren(parentId, scope));
    if (!this.isBookmarkRoot(parentId)) {
      return items;
    }
    const otherRootId = resolveOverflowBookmarkOtherRootId(scope);
    return appendOtherBookmarksFolder(
      items,
      otherRootId,
      this.countVisibleChildren(sharedBookmarkRepository.listChildren(otherRootId, scope))
    );
  }

  private countVisibleChildren(nodes: BookmarkNode[]): number {
    let count = 0;
    nodes.forEach((node: BookmarkNode): void => {
      if (node.sync.deletedAt === undefined) {
        count += 1;
      }
    });
    return count;
  }

  private openFolder(depth: number, folderId: string, topVp: number): void {
    if (this.bookmarkPath[depth] === folderId) {
      return;
    }
    if (depth >= this.columnLimit - 1) {
      this.columnScrollOffsets.delete(depth === 0 ? this.toolbarRootId() : this.bookmarkPath[depth - 1]);
    }
    this.bookmarkPath.slice(depth).forEach((id: string): void => { this.columnScrollOffsets.delete(id); });
    this.bookmarkColumnOffsets = this.bookmarkColumnOffsets.slice(0, depth).concat([topVp]);
    this.bookmarkPath = this.bookmarkPath.slice(0, depth).concat([folderId]);
  }

  private retainFolderDepth(depth: number): void {
    if (this.bookmarkPath.length <= depth) {
      return;
    }
    this.bookmarkPath.slice(depth).forEach((id: string): void => { this.columnScrollOffsets.delete(id); });
    this.bookmarkPath = this.bookmarkPath.slice(0, depth);
    this.bookmarkColumnOffsets = this.bookmarkColumnOffsets.slice(0, depth);
  }

  private columnOffset(parentId: string): number {
    if (this.isBookmarkRoot(parentId)) {
      const header = this.headerRowCount() * BROWSER_DESKTOP_MENU_ITEM_HEIGHT_VP + BROWSER_DESKTOP_MENU_DIVIDER_BLOCK_VP;
      return alignDesktopSubmenuTop(this.triggerTopVp, this.estimateSubmenuHeight(parentId) + header, this.maxHeightVp);
    }
    const index = this.bookmarkPath.indexOf(parentId);
    if (index < 0 || index >= this.bookmarkColumnOffsets.length) {
      return 0;
    }
    return this.bookmarkColumnOffsets[index];
  }

  private resolveSubmenuTop(parentId: string, folderId: string, rowIndex: number): number {
    if (this.columnDepth(parentId) + 1 >= this.columnLimit) {
      return 0;
    }
    const rowTop = desktopSubmenuRowTop(
      this.columnOffset(parentId),
      this.columnLeadingVp(parentId),
      rowIndex,
      this.columnScrollOffsets.get(parentId) ?? 0
    );
    return alignDesktopSubmenuTop(rowTop, this.estimateSubmenuHeight(folderId), this.maxHeightVp);
  }

  private columnLeadingVp(parentId: string): number {
    let leading = BROWSER_DESKTOP_MENU_VERTICAL_INSET_VP;
    if (this.isBookmarkRoot(parentId)) {
      leading += this.headerRowCount() * BROWSER_DESKTOP_MENU_ITEM_HEIGHT_VP + BROWSER_DESKTOP_MENU_DIVIDER_BLOCK_VP;
    }
    return leading;
  }

  private headerRowCount(): number {
    return (this.canAddBookmark ? 1 : 0) + 2;
  }

  private estimateSubmenuHeight(folderId: string): number {
    const rows = Math.max(this.bookmarkItems(folderId).length, 1);
    const content = BROWSER_DESKTOP_MENU_VERTICAL_INSET_VP * 2 + rows * BROWSER_DESKTOP_MENU_ITEM_HEIGHT_VP;
    return Math.min(this.maxHeightVp, content);
  }

  private rememberColumnScroll(parentId: string, offset: number): void {
    const previous = this.columnScrollOffsets.get(parentId) ?? 0;
    if (offset === previous || !Number.isFinite(offset) ||
      (!this.isBookmarkRoot(parentId) && !this.bookmarkPath.includes(parentId))) {
      return;
    }
    this.folderHover.cancel();
    this.columnScrollOffsets.set(parentId, offset);
    this.retainFolderDepth(this.columnDepth(parentId));
  }
}
