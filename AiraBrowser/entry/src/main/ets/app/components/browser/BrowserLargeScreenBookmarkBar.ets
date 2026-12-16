import { KeyCode } from '@kit.InputKit';
import { LengthMetrics } from '@kit.ArkUI';
import { resolveAppResourceText } from '../../../core/resources/AppResourceText';
import { BookmarkNode, BookmarkStorageScope } from '../../../common/models/BrowserModels';
import { sharedBookmarkRepository } from '../../bootstrap/BrowserAppRuntime';
import {
  BrowserDesktopBookmarkBarSnapshot,
  BrowserDesktopBookmarkBarAction,
  BrowserDesktopBookmarkBarViewModel,
  DESKTOP_BOOKMARK_BAR_LAYOUT
} from '../../../core/browser/BrowserDesktopBookmarkBarViewModel';
import { BrowserDesktopBookmarkBarDragCoordinator } from '../../../core/browser/BrowserDesktopBookmarkBarDragCoordinator';
import {
  BrowserDesktopBookmarkBarMenuItem,
  BrowserDesktopBookmarkBarMenuItemId,
  BrowserDesktopBookmarkBarMenuModel,
  buildDesktopBookmarkBarBlankMenuModel,
  buildDesktopBookmarkBarMenuModel,
  resolveDesktopBookmarkBarVisibilityForMenuItem
} from '../../../core/browser/BrowserDesktopBookmarkBarMenuModel';
import { normalizeDesktopBookmarkBarVisibility } from '../../../common/models/BrowserModels';
import { DESKTOP_BOOKMARK_CLIPBOARD_HAS_CONTENT_KEY } from '../../../core/bookmarks/DesktopBookmarkClipboardSignal';
import { BookmarkStatsVersionSignal, BOOKMARK_STATS_VERSION_KEY } from '../../../core/bookmarks/BookmarkStatsVersionSignal';
import { SiteIconListPresenter, SiteIconListRenderState, SiteIconListTarget } from '../../../core/siteicons/SiteIconListPresenter';
import { SiteIconView } from '../common/SiteIconView';
import { AiraIcon } from '../common/AiraIcon';
import {
  BrowserDesktopContextMenu,
  BrowserDesktopContextMenuItem,
  buildBrowserDesktopMenuOptions,
  resolveBrowserDesktopMenuSurfaceColor
} from './BrowserDesktopContextMenu';
import {
  BROWSER_DESKTOP_MENU_CORNER_RADIUS_VP,
  BROWSER_DESKTOP_MENU_HORIZONTAL_INSET_VP,
  BROWSER_DESKTOP_MENU_ITEM_CORNER_RADIUS_VP,
  BROWSER_DESKTOP_MENU_ITEM_HEIGHT_VP,
  BROWSER_DESKTOP_MENU_ITEM_HORIZONTAL_PADDING_VP,
  BROWSER_DESKTOP_MENU_TEXT_SIZE_FP,
  BROWSER_DESKTOP_MENU_VERTICAL_INSET_VP,
  BROWSER_DESKTOP_MENU_WIDE_WIDTH_VP,
  BROWSER_DESKTOP_MENU_WIDTH_VP
} from '../../../core/browser/BrowserDesktopMenuPresentationTokens';
import {
  BROWSER_APPEARANCE_STORAGE_DESKTOP_BOOKMARK_BAR_VISIBILITY_KEY,
  BROWSER_APPEARANCE_STORAGE_SITE_ICON_CORNER_RATIO_KEY,
  BROWSER_THEME_STORAGE_ACCENT_KEY,
  BROWSER_THEME_STORAGE_CONTROL_BACKGROUND_KEY,
  BROWSER_THEME_STORAGE_DIVIDER_KEY,
  BROWSER_THEME_STORAGE_PAGE_BACKGROUND_KEY,
  BROWSER_THEME_STORAGE_PRESSED_BACKGROUND_KEY,
  BROWSER_THEME_STORAGE_TEXT_PRIMARY_KEY,
  BROWSER_THEME_STORAGE_TEXT_SECONDARY_KEY
} from '../../../core/theme/BrowserThemeStorageKeys';
import { DEFAULT_THEME_PALETTE } from '../../../features/theme/palettes/DefaultThemePalette';

export { BrowserDesktopBookmarkBarAction } from '../../../core/browser/BrowserDesktopBookmarkBarViewModel';

const EMPTY_BAR_SNAPSHOT: BrowserDesktopBookmarkBarSnapshot = {
  scope: 'regular',
  rootId: '',
  allItems: [],
  visibleItems: [],
  overflowItems: []
};
const EMPTY_BOOKMARK_BAR_MENU_MODEL: BrowserDesktopBookmarkBarMenuModel = { groups: [] };
const BOOKMARK_BAR_ENTRY_HEIGHT_VP: number = 28;
/** Matches bindContextMenu's long-press threshold so the release click does not also navigate. */
const BOOKMARK_BAR_LONG_PRESS_CLICK_SUPPRESS_MS: number = 500;

function isBookmarkBarLongPressRelease(source: SourceType, touchDownAtMs: number): boolean {
  if (source !== SourceType.TouchScreen || touchDownAtMs <= 0) {
    return false;
  }
  const heldMs = Date.now() - touchDownAtMs;
  return heldMs >= BOOKMARK_BAR_LONG_PRESS_CLICK_SUPPRESS_MS && heldMs < 10000;
}

const BOOKMARK_FOLDER_MENU_ICON_SIZE_VP: number = 16;
const EMPTY_BOOKMARK_FOLDER_ITEMS: BookmarkNode[] = [];

function bookmarkBarMenuOptions(alignRight: boolean, close: () => void): MenuOptions {
  // Let ArkUI use a desktop subwindow where supported, so the cascade can clear a narrow app window.
  const options = buildBrowserDesktopMenuOptions({
    placement: alignRight ? Placement.BottomRight : Placement.BottomLeft
  });
  options.targetSpace = LengthMetrics.vp((DESKTOP_BOOKMARK_BAR_LAYOUT.heightVp - BOOKMARK_BAR_ENTRY_HEIGHT_VP) / 2);
  options.modalMode = ModalMode.TARGET_WINDOW;
  options.onWillDisappear = close;
  return options;
}

// A global bookmark revision must not tear down a folder's live submenu anchor.
function bookmarkBarItemKey(node: BookmarkNode): string {
  return node.type === 'folder' ? `folder:${node.id}:${node.title}` : `link:${node.id}:${node.updatedAt}`;
}

@Component
struct BrowserLargeScreenBookmarkFolderCascade {
  @Prop rootFolderId: string = '';
  @Prop rootItems: BookmarkNode[] = EMPTY_BOOKMARK_FOLDER_ITEMS;
  @Prop privateMode: boolean = false;
  onOpenBookmark: (node: BookmarkNode) => void = (_node: BookmarkNode): void => {};
  @StorageProp(BOOKMARK_STATS_VERSION_KEY)
  private storedBookmarkStatsVersion: number = 0;
  @StorageProp(BROWSER_THEME_STORAGE_TEXT_PRIMARY_KEY)
  private storedPrimaryTextColor: string = DEFAULT_THEME_PALETTE.light.textPrimary;
  @StorageProp(BROWSER_THEME_STORAGE_TEXT_SECONDARY_KEY)
  private storedSecondaryTextColor: string = DEFAULT_THEME_PALETTE.light.textSecondary;

  build() {
    this.buildMenu(this.rootFolderId)
  }

  // Each builder gives ArkUI one menu and its triggering row. The platform owns
  // pointer travel, scroll offsets and edge placement independently at every depth.
  @Builder
  private buildMenu(folderId: string) {
    Menu() {
      if (this.menuItems(folderId).length === 0) {
        MenuItem({ content: $r('app.string.bookmark_bar_empty_folder') })
          .contentFont({ size: BROWSER_DESKTOP_MENU_TEXT_SIZE_FP })
          .enabled(false)
      }
      ForEach(this.menuItems(folderId), (node: BookmarkNode): void => {
        if (node.type === 'folder' && this.menuItems(node.id).length > 0) {
          MenuItem(() => { this.buildRow(node, true) })
            .padding(0)
            .borderRadius(BROWSER_DESKTOP_MENU_ITEM_CORNER_RADIUS_VP)
            .accessibilityText(resolveAppResourceText($r('app.string.bookmark_bar_folder_a11y', node.title)))
            .subMenuBuilder((): void => { this.buildMenu(node.id) })
        } else {
          MenuItem(() => { this.buildRow(node, false) })
            .padding(0)
            .borderRadius(BROWSER_DESKTOP_MENU_ITEM_CORNER_RADIUS_VP)
            .enabled(node.type === 'bookmark')
            .accessibilityText(node.title)
            .onClick((): void => {
              if (node.type === 'bookmark') {
                this.onOpenBookmark(node);
              }
            })
        }
      }, (node: BookmarkNode): string => bookmarkBarItemKey(node))
    }
    .subMenuExpandingMode(SubMenuExpandingMode.SIDE_EXPAND)
    .width(BROWSER_DESKTOP_MENU_WIDTH_VP)
    .padding({
      left: BROWSER_DESKTOP_MENU_HORIZONTAL_INSET_VP,
      right: BROWSER_DESKTOP_MENU_HORIZONTAL_INSET_VP,
      top: BROWSER_DESKTOP_MENU_VERTICAL_INSET_VP,
      bottom: BROWSER_DESKTOP_MENU_VERTICAL_INSET_VP
    })
    .radius(BROWSER_DESKTOP_MENU_CORNER_RADIUS_VP)
    .backgroundColor(resolveBrowserDesktopMenuSurfaceColor())
  }

  @Builder
  private buildRow(node: BookmarkNode, expandable: boolean) {
    Row({ space: 10 }) {
      AiraIcon({
        airaIconId: node.type === 'folder' ? 'bookmarks.folder' : 'browser.toolbar.siteInfo',
        iconSize: BOOKMARK_FOLDER_MENU_ICON_SIZE_VP,
        iconColor: this.storedSecondaryTextColor
      })
      Text(node.title)
        .layoutWeight(1)
        .fontSize(BROWSER_DESKTOP_MENU_TEXT_SIZE_FP)
        .fontColor(this.storedPrimaryTextColor)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      if (expandable) {
        SymbolGlyph($r('sys.symbol.chevron_right'))
          .fontSize(12)
          .fontColor([this.storedSecondaryTextColor])
      }
    }
    .width('100%')
    .height(BROWSER_DESKTOP_MENU_ITEM_HEIGHT_VP)
    .hitTestBehavior(HitTestMode.None)
    .padding({
      left: BROWSER_DESKTOP_MENU_ITEM_HORIZONTAL_PADDING_VP,
      right: BROWSER_DESKTOP_MENU_ITEM_HORIZONTAL_PADDING_VP
    })
  }

  private menuItems(folderId: string): BookmarkNode[] {
    // Observe updates even for empty folders and for existing rows that gain or lose a submenu.
    if (this.storedBookmarkStatsVersion < 0) {
      return [];
    }
    return folderId.length > 0 ? this.listChildren(folderId) : this.rootItems;
  }

  private listChildren(folderId: string): BookmarkNode[] {
    const scope: BookmarkStorageScope = this.privateMode ? 'private' : 'regular';
    return sharedBookmarkRepository.listChildren(folderId, scope).filter((node: BookmarkNode): boolean =>
      node.sync.deletedAt === undefined);
  }
}

/**
 * One bookmark or folder chip. Long press and right click open the same context menu, because a
 * tablet can show this desktop bar while the pointer is a finger.
 */
@Component
struct BrowserLargeScreenBookmarkBarEntry {
  @Prop node: BookmarkNode;
  @Prop itemWidthVp: number = 0;
  @Prop iconUri: string = '';
  @Prop iconRevision: number = 0;
  @Prop fallbackLabel: string = '';
  @Prop iconCornerRatio: number = 0.3;
  @Prop primaryTextColor: string = '';
  @Prop secondaryTextColor: string = '';
  @Prop controlBackgroundColor: string = '';
  @Prop folderMenuOpen: boolean = false;
  @Prop alignFolderMenuRight: boolean = false;
  @Prop privateMode: boolean = false;
  @Prop menuModel: BrowserDesktopBookmarkBarMenuModel = EMPTY_BOOKMARK_BAR_MENU_MODEL;
  @Prop dragging: boolean = false;
  onStartDrag: (node: BookmarkNode) => boolean = (_node: BookmarkNode): boolean => false;
  onEndDrag: () => void = (): void => {};
  onOpenBookmark: () => void = (): void => {};
  onOpenFolderMenu: () => void = (): void => {};
  onCloseFolderMenu: () => void = (): void => {};
  onOpenMenuBookmark: (node: BookmarkNode) => void = (_node: BookmarkNode): void => {};
  onMenuItem: (id: BrowserDesktopBookmarkBarMenuItemId) => void =
    (_id: BrowserDesktopBookmarkBarMenuItemId): void => {};
  private touchDownAtMs: number = 0;
  private dragInProgress: boolean = false;
  private suppressClickUntilMs: number = 0;

  private startDrag(event: DragEvent): DragItemInfo {
    if (!this.onStartDrag(this.node)) {
      event.setResult(DragResult.DRAG_CANCELED);
      return {};
    }
    this.dragInProgress = true;
    this.getUIContext().getContextMenuController().close();
    return { extraInfo: this.node.id };
  }

  private endDrag(): void {
    this.dragInProgress = false;
    this.suppressClickUntilMs = Date.now() + BOOKMARK_BAR_LONG_PRESS_CLICK_SUPPRESS_MS;
    this.onEndDrag();
  }

  @Builder
  private buildFolderPopup() {
    BrowserLargeScreenBookmarkFolderCascade({
      rootFolderId: this.node.id,
      privateMode: this.privateMode,
      onOpenBookmark: (child: BookmarkNode): void => {
        this.onOpenMenuBookmark(child);
      }
    })
  }

  @Builder
  private buildContextMenu(responseType: ResponseType) {
    if (responseType === ResponseType.LongPress || responseType === ResponseType.RightClick) {
      BrowserDesktopContextMenu({ menuWidthVp: BROWSER_DESKTOP_MENU_WIDE_WIDTH_VP }) {
        ForEach(this.menuModel.groups, (group: BrowserDesktopBookmarkBarMenuItem[], groupIndex: number): void => {
          MenuItemGroup() {
            ForEach(group, (item: BrowserDesktopBookmarkBarMenuItem): void => {
              BrowserDesktopContextMenuItem({
                menuWidthVp: BROWSER_DESKTOP_MENU_WIDE_WIDTH_VP,
                label: item.label,
                itemEnabled: item.enabled,
                checked: item.checked,
                onAction: (): void => this.onMenuItem(item.id)
              })
            }, (item: BrowserDesktopBookmarkBarMenuItem): string => item.id)
          }
        }, (_group: BrowserDesktopBookmarkBarMenuItem[], groupIndex: number): string => `${this.node.id}-${groupIndex}`)
      }
    }
  }

  build() {
    Button() {
      Row({ space: 6 }) {
        if (this.node.type === 'folder') {
          AiraIcon({ airaIconId: 'bookmarks.folder', iconSize: 16, iconColor: this.primaryTextColor })
        } else {
          SiteIconView({
            iconUri: this.iconUri,
            fallbackLabel: this.fallbackLabel,
            iconSize: 16,
            cornerRadiusRatio: this.iconCornerRatio,
            frameBorderWidth: 0,
            textColor: this.secondaryTextColor,
            containerBackgroundColor: this.controlBackgroundColor,
            sourceRevision: this.iconRevision
          })
        }
        Text(this.node.title)
          .layoutWeight(1)
          .fontSize(13)
          .fontColor(this.primaryTextColor)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .width('100%')
      .height(BOOKMARK_BAR_ENTRY_HEIGHT_VP)
      .padding({ left: 8, right: 8 })
      .clip(true)
      .hitTestBehavior(HitTestMode.None)
      // Anchor to the entire chip. The button still owns drag and right-click.
      .bindMenu(this.folderMenuOpen, this.buildFolderPopup,
        bookmarkBarMenuOptions(this.alignFolderMenuRight, (): void => this.onCloseFolderMenu()))
    }
    .width(this.itemWidthVp)
    .height(BOOKMARK_BAR_ENTRY_HEIGHT_VP)
    .padding(0)
    .type(ButtonType.Normal)
    .buttonStyle(ButtonStyleMode.TEXTUAL)
    .backgroundColor($r('sys.color.ohos_id_color_background_transparent'))
    .stateEffect(true)
    .opacity(this.dragging ? 0.45 : 1)
    .accessibilityText(resolveAppResourceText(this.node.type === 'folder' ? $r('app.string.bookmark_bar_folder_a11y', this.node.title) : this.node.title))
    .onTouch((event: TouchEvent): void => {
      if (event.type === TouchType.Down) {
        this.touchDownAtMs = Date.now();
      }
    })
    .onClick((event: ClickEvent): void => {
      if (this.dragInProgress || Date.now() < this.suppressClickUntilMs ||
        isBookmarkBarLongPressRelease(event.source, this.touchDownAtMs)) {
        return;
      }
      if (this.node.type === 'folder') {
        this.onOpenFolderMenu();
        return;
      }
      this.onOpenBookmark();
    })
    .draggable(true)
    // Native drag starts on mouse movement or on touch movement after a long
    // press. A stationary long press keeps the existing context-menu behavior.
    .dragPreviewOptions({}, { isLiftingDisabled: true })
    .onDragStart((event: DragEvent): DragItemInfo => this.startDrag(event))
    .onDragEnd((): void => this.endDrag())
    .bindContextMenuWithResponse(this.buildContextMenu, buildBrowserDesktopMenuOptions({
      preview: MenuPreviewMode.NONE
    }))
  }
}

@Component
export struct BrowserLargeScreenBookmarkBar {
  @Prop @Watch('handleScopeChanged') privateMode: boolean = false;
  /** Bookmark-bar content width in vp; the parent surface owns bar visibility. */
  @Prop @Watch('handleLayoutChanged') availableWidthVp: number = 0;
  onAction: (action: BrowserDesktopBookmarkBarAction) => void =
    (_action: BrowserDesktopBookmarkBarAction): void => {};

  @StorageProp(BOOKMARK_STATS_VERSION_KEY)
  @Watch('handleBookmarkStatsChanged')
  private storedBookmarkStatsVersion: number = 0;
  @StorageProp(BROWSER_APPEARANCE_STORAGE_DESKTOP_BOOKMARK_BAR_VISIBILITY_KEY)
  private storedBarVisibility: string = 'always';
  @StorageProp(DESKTOP_BOOKMARK_CLIPBOARD_HAS_CONTENT_KEY)
  private storedClipboardHasContent: boolean = false;
  @StorageProp(BROWSER_APPEARANCE_STORAGE_SITE_ICON_CORNER_RATIO_KEY)
  private storedIconCornerRatio: number = 0.3;
  @StorageProp(BROWSER_THEME_STORAGE_PAGE_BACKGROUND_KEY)
  private storedPageBackgroundColor: string = DEFAULT_THEME_PALETTE.light.pageBackground;
  @StorageProp(BROWSER_THEME_STORAGE_CONTROL_BACKGROUND_KEY)
  private storedControlBackgroundColor: string = DEFAULT_THEME_PALETTE.light.controlBackground;
  @StorageProp(BROWSER_THEME_STORAGE_PRESSED_BACKGROUND_KEY)
  private storedPressedBackgroundColor: string = DEFAULT_THEME_PALETTE.light.pressedBackground;
  @StorageProp(BROWSER_THEME_STORAGE_DIVIDER_KEY)
  private storedDividerColor: string = DEFAULT_THEME_PALETTE.light.divider;
  @StorageProp(BROWSER_THEME_STORAGE_ACCENT_KEY)
  private storedAccentColor: string = DEFAULT_THEME_PALETTE.light.accent;
  @StorageProp(BROWSER_THEME_STORAGE_TEXT_PRIMARY_KEY)
  private storedPrimaryTextColor: string = DEFAULT_THEME_PALETTE.light.textPrimary;
  @StorageProp(BROWSER_THEME_STORAGE_TEXT_SECONDARY_KEY)
  private storedSecondaryTextColor: string = DEFAULT_THEME_PALETTE.light.textSecondary;

  @State private snapshot: BrowserDesktopBookmarkBarSnapshot = EMPTY_BAR_SNAPSHOT;
  @State private iconStates: SiteIconListRenderState[] = [];
  @State private openFolderMenuId: string = '';
  @State private overflowMenuOpen: boolean = false;
  @State private draggingNodeId: string = '';
  @State private dropIndicatorLeftVp: number = -1;
  private barLeftVp: number = 0;
  private preparationVersion: number = 0;
  private managerTouchDownAtMs: number = 0;
  private readonly viewModel: BrowserDesktopBookmarkBarViewModel =
    new BrowserDesktopBookmarkBarViewModel(sharedBookmarkRepository);
  private readonly dragCoordinator: BrowserDesktopBookmarkBarDragCoordinator =
    new BrowserDesktopBookmarkBarDragCoordinator(this.viewModel);
  private readonly iconPresenter: SiteIconListPresenter = new SiteIconListPresenter();

  aboutToAppear(): void {
    this.refresh();
    this.prepareRepository();
    this.iconPresenter.bindDomainUpdates(
      (): SiteIconListTarget[] => this.buildIconTargets(),
      (result): void => {
        this.iconStates = this.iconPresenter.applyResolvedIcon(this.iconStates, result);
      }
    );
  }

  aboutToDisappear(): void {
    this.cancelBookmarkDrag();
    this.preparationVersion += 1;
    this.iconPresenter.dispose();
  }

  build() {
    Stack({ alignContent: Alignment.TopStart }) {
      Row({ space: DESKTOP_BOOKMARK_BAR_LAYOUT.itemGapVp }) {
        this.buildManagerEntry()
        ForEach(this.snapshot.visibleItems, (node: BookmarkNode): void => {
          this.buildBookmarkEntry(node)
        }, (node: BookmarkNode): string => bookmarkBarItemKey(node))
        if (this.snapshot.overflowItems.length > 0) {
          this.buildOverflowEntry()
        }
      }
      .width('100%')
      .height(DESKTOP_BOOKMARK_BAR_LAYOUT.heightVp)
      .padding({ left: DESKTOP_BOOKMARK_BAR_LAYOUT.horizontalInsetVp, right: DESKTOP_BOOKMARK_BAR_LAYOUT.horizontalInsetVp })
      .backgroundColor(this.storedPageBackgroundColor)
      .border({ width: { bottom: 1 }, color: this.storedDividerColor })
      .onAreaChange((_oldArea: Area, newArea: Area): void => {
        this.barLeftVp = Number(newArea.globalPosition.x);
      })
      .onDragEnter((event: DragEvent): void => this.updateBookmarkDrag(event))
      .onDragMove((event: DragEvent): void => this.updateBookmarkDrag(event))
      .onDragLeave((): void => {
        this.dropIndicatorLeftVp = -1;
      })
      .onDrop((event: DragEvent): void => this.dropBookmarkDrag(event))
      .bindContextMenuWithResponse(this.buildBlankAreaContextMenuResponse, buildBrowserDesktopMenuOptions({
        preview: MenuPreviewMode.NONE
      }))
      if (this.dropIndicatorLeftVp >= 0) {
        Rect()
          .width(2)
          .height(24)
          .fill(this.storedAccentColor)
          .position({ x: this.dropIndicatorLeftVp, y: 6 })
          .hitTestBehavior(HitTestMode.None)
      }
    }
    .width('100%')
    .height(DESKTOP_BOOKMARK_BAR_LAYOUT.heightVp)
    .focusable(true)
    .onKeyEvent((event: KeyEvent): boolean => this.handleKeyEvent(event))
  }

  private refresh(): void {
    const scope: BookmarkStorageScope = this.privateMode ? 'private' : 'regular';
    this.snapshot = this.viewModel.buildSnapshot(scope, this.availableWidthVp);
    if (this.draggingNodeId.length > 0 && !this.dragCoordinator.isActive(this.snapshot)) {
      this.cancelBookmarkDrag();
    }
    if (this.openFolderMenuId.length > 0 &&
      !this.snapshot.visibleItems.some((node: BookmarkNode): boolean => node.id === this.openFolderMenuId)) {
      this.openFolderMenuId = '';
    }
    if (this.snapshot.overflowItems.length === 0) {
      this.overflowMenuOpen = false;
    }
    this.iconStates = [];
    this.iconPresenter.resolveTargets(this.buildIconTargets(), (result): void => {
      this.iconStates = this.iconPresenter.applyResolvedIcon(this.iconStates, result);
    }, { resolutionPolicy: 'remoteAllowed' });
  }

  private prepareRepository(): void {
    const requestVersion = ++this.preparationVersion;
    void this.viewModel.prepare().then((): void => {
      if (requestVersion === this.preparationVersion) {
        this.refresh();
      }
    }, (_error: Error): void => {});
  }

  private handleLayoutChanged(): void {
    this.refresh();
  }

  private handleScopeChanged(): void {
    this.cancelBookmarkDrag();
    this.openFolderMenuId = '';
    this.overflowMenuOpen = false;
    this.refresh();
  }

  private startBookmarkDrag(node: BookmarkNode): boolean {
    this.openFolderMenuId = '';
    this.overflowMenuOpen = false;
    this.dropIndicatorLeftVp = -1;
    const started = this.dragCoordinator.begin(this.snapshot, node.id);
    this.draggingNodeId = started ? node.id : '';
    return started;
  }

  private updateBookmarkDrag(event: DragEvent): void {
    const target = this.dragCoordinator.update(this.snapshot, event.getWindowX() - this.barLeftVp);
    this.dropIndicatorLeftVp = target?.indicatorLeftVp ?? -1;
    event.dragBehavior = DragBehavior.MOVE;
    event.setResult(target === undefined ? DragResult.DROP_DISABLED : DragResult.DROP_ENABLED);
  }

  private dropBookmarkDrag(event: DragEvent): void {
    const action = this.dragCoordinator.finish(this.snapshot, event.getWindowX() - this.barLeftVp);
    this.cancelBookmarkDrag();
    event.setResult(action === undefined ? DragResult.DRAG_CANCELED : DragResult.DRAG_SUCCESSFUL);
    if (action !== undefined) {
      this.onAction(action);
    }
  }

  private cancelBookmarkDrag(): void {
    this.dragCoordinator.cancel();
    this.draggingNodeId = '';
    this.dropIndicatorLeftVp = -1;
  }

  private handleBookmarkStatsChanged(): void {
    if (this.storedBookmarkStatsVersion === BookmarkStatsVersionSignal.readVersion()) {
      this.refresh();
    }
  }

  private buildIconTargets(): SiteIconListTarget[] {
    return this.snapshot.allItems
      .filter((node: BookmarkNode): boolean => node.type === 'bookmark' && (node.url ?? '').trim().length > 0)
      .map((node: BookmarkNode): SiteIconListTarget => {
        return { id: node.id, url: node.url ?? '' };
      });
  }

  @Builder
  private buildManagerEntry() {
    Button() {
      AiraIcon({ airaIconId: 'browser.shortcut.bookmarks', iconSize: 17, iconColor: this.storedSecondaryTextColor })
    }
    .width(DESKTOP_BOOKMARK_BAR_LAYOUT.leadingEntryWidthVp)
    .height(28)
    .type(ButtonType.Circle)
    .buttonStyle(ButtonStyleMode.TEXTUAL)
    .backgroundColor($r('sys.color.ohos_id_color_background_transparent'))
    .accessibilityText($r('app.string.bookmark_bar_open_manager_short'))
    .onTouch((event: TouchEvent): void => {
      if (event.type === TouchType.Down) {
        this.managerTouchDownAtMs = Date.now();
      }
    })
    .onClick((event: ClickEvent): void => {
      if (isBookmarkBarLongPressRelease(event.source, this.managerTouchDownAtMs)) {
        return;
      }
      this.onAction({ kind: 'open_bookmarks' });
    })
    .bindContextMenuWithResponse(this.buildManagerContextMenuResponse, buildBrowserDesktopMenuOptions({
      preview: MenuPreviewMode.NONE
    }))
  }

  @Builder
  private buildBookmarkEntry(node: BookmarkNode) {
    BrowserLargeScreenBookmarkBarEntry({
      node: node,
      itemWidthVp: this.viewModel.resolveItemWidth(node),
      iconUri: this.resolveIconUri(node.id),
      iconRevision: this.resolveIconRevision(node.id),
      fallbackLabel: this.resolveFallbackLabel(node),
      iconCornerRatio: this.storedIconCornerRatio,
      primaryTextColor: this.storedPrimaryTextColor,
      secondaryTextColor: this.storedSecondaryTextColor,
      controlBackgroundColor: this.storedControlBackgroundColor,
      folderMenuOpen: node.type === 'folder' && this.openFolderMenuId === node.id,
      alignFolderMenuRight: node.type === 'folder' && this.viewModel.alignFolderMenuRight(
        this.snapshot, node.id, this.availableWidthVp, BROWSER_DESKTOP_MENU_WIDTH_VP),
      dragging: this.draggingNodeId === node.id,
      onStartDrag: (source: BookmarkNode): boolean => this.startBookmarkDrag(source),
      onEndDrag: (): void => this.cancelBookmarkDrag(),
      menuModel: this.buildMenuModel(node),
      onOpenBookmark: (): void => {
        this.onAction({ kind: 'open_bookmark', node: node, target: 'current' });
      },
      onOpenFolderMenu: (): void => {
        this.overflowMenuOpen = false;
        this.openFolderMenuId = node.id;
      },
      onCloseFolderMenu: (): void => {
        if (this.openFolderMenuId === node.id) {
          this.openFolderMenuId = '';
        }
      },
      privateMode: this.privateMode,
      onOpenMenuBookmark: (child: BookmarkNode): void => {
        this.openMenuBookmark(child);
      },
      onMenuItem: (id: BrowserDesktopBookmarkBarMenuItemId): void => {
        this.dispatchMenuItem(node, id);
      }
    })
  }

  @Builder
  private buildOverflowEntry() {
    Button() {
      AiraIcon({ airaIconId: 'browser.toolbar.more', iconSize: 17, iconColor: this.storedSecondaryTextColor })
    }
    .width(DESKTOP_BOOKMARK_BAR_LAYOUT.overflowEntryWidthVp)
    .height(28)
    .type(ButtonType.Circle)
    .buttonStyle(ButtonStyleMode.TEXTUAL)
    .backgroundColor($r('sys.color.ohos_id_color_background_transparent'))
    .accessibilityText($r('app.string.bookmark_bar_more'))
    .onClick((): void => {
      this.openFolderMenuId = '';
      this.overflowMenuOpen = true;
    })
    .bindMenu(this.overflowMenuOpen, this.buildOverflowMenu,
      bookmarkBarMenuOptions(true, (): void => { this.overflowMenuOpen = false; }))
  }

  @Builder
  private buildBlankAreaContextMenuResponse(responseType: ResponseType) {
    if (responseType === ResponseType.LongPress || responseType === ResponseType.RightClick) {
      this.buildBlankAreaContextMenu()
    }
  }

  @Builder
  private buildManagerContextMenuResponse(responseType: ResponseType) {
    if (responseType === ResponseType.LongPress || responseType === ResponseType.RightClick) {
      this.buildManagerContextMenu()
    }
  }

  @Builder
  private buildManagerContextMenu() {
    BrowserDesktopContextMenu() {
      BrowserDesktopContextMenuItem({ label: $r('app.string.bookmark_bar_open_manager'), onAction: (): void => this.onAction({ kind: 'open_bookmarks' }) })
    }
  }

  /**
   * Empty-area menu of the bar row. Items and folders own their own menus, so a right click or
   * long press that lands on those entries never reaches this list.
   */
  @Builder
  private buildBlankAreaContextMenu() {
    BrowserDesktopContextMenu({ menuWidthVp: BROWSER_DESKTOP_MENU_WIDE_WIDTH_VP }) {
      ForEach(this.buildBlankMenuModel().groups, (group: BrowserDesktopBookmarkBarMenuItem[]): void => {
        MenuItemGroup() {
          ForEach(group, (item: BrowserDesktopBookmarkBarMenuItem): void => {
            BrowserDesktopContextMenuItem({
              menuWidthVp: BROWSER_DESKTOP_MENU_WIDE_WIDTH_VP,
              label: item.label,
              itemEnabled: item.enabled,
              checked: item.checked,
              onAction: (): void => this.dispatchBlankMenuItem(item.id)
            })
          }, (item: BrowserDesktopBookmarkBarMenuItem): string => item.id)
        }
      }, (group: BrowserDesktopBookmarkBarMenuItem[], groupIndex: number): string => `bar-blank-${groupIndex}`)
    }
  }

  private buildBlankMenuModel(): BrowserDesktopBookmarkBarMenuModel {
    return buildDesktopBookmarkBarBlankMenuModel({
      barVisibility: normalizeDesktopBookmarkBarVisibility(this.storedBarVisibility)
    });
  }

  /** Bar-wide commands resolve against the toolbar root that this bar renders. */
  private dispatchBlankMenuItem(id: BrowserDesktopBookmarkBarMenuItemId): void {
    const visibility = resolveDesktopBookmarkBarVisibilityForMenuItem(id);
    if (visibility !== undefined) {
      this.onAction({ kind: 'set_bar_visibility', visibility: visibility });
      return;
    }
    const scope: BookmarkStorageScope = this.privateMode ? 'private' : 'regular';
    if (id === 'add_bookmark') {
      this.onAction({ kind: 'add_bookmark_to_bar', scope: scope });
      return;
    }
    if (id === 'add_folder') {
      this.onAction({ kind: 'add_folder_to_bar', scope: scope });
      return;
    }
    if (id === 'open_manager') {
      this.onAction({ kind: 'open_bookmarks' });
    }
  }

  private buildMenuModel(node: BookmarkNode): BrowserDesktopBookmarkBarMenuModel {
    return buildDesktopBookmarkBarMenuModel({
      node: node,
      barVisibility: normalizeDesktopBookmarkBarVisibility(this.storedBarVisibility),
      hasClipboardContent: this.storedClipboardHasContent
    });
  }

  private dispatchMenuItem(node: BookmarkNode, id: BrowserDesktopBookmarkBarMenuItemId): void {
    const visibility = resolveDesktopBookmarkBarVisibilityForMenuItem(id);
    if (visibility !== undefined) {
      this.onAction({ kind: 'set_bar_visibility', visibility: visibility });
      return;
    }
    if (id === 'open_new_tab') {
      this.onAction({ kind: 'open_bookmark', node: node, target: 'new' });
      return;
    }
    if (id === 'open_new_window') {
      this.onAction({ kind: 'open_bookmark', node: node, target: 'new_window' });
      return;
    }
    if (id === 'open_private_window') {
      this.onAction({ kind: 'open_bookmark', node: node, target: 'private_window' });
      return;
    }
    if (id === 'open_manager') {
      this.onAction({ kind: 'open_bookmarks' });
      return;
    }
    if (id === 'rename_node') {
      this.onAction({ kind: 'rename_node', node: node });
      return;
    }
    if (id === 'delete_node') {
      this.onAction({ kind: 'delete_node', node: node });
      return;
    }
    if (id === 'add_bookmark') {
      this.onAction({ kind: 'add_bookmark', node: node });
      return;
    }
    if (id === 'add_folder') {
      this.onAction({ kind: 'add_folder', node: node });
      return;
    }
    if (id === 'cut_node') {
      this.onAction({ kind: 'cut_node', node: node });
      return;
    }
    if (id === 'copy_node') {
      this.onAction({ kind: 'copy_node', node: node });
      return;
    }
    this.onAction({ kind: 'paste_node', node: node });
  }

  @Builder
  private buildOverflowMenu() {
    BrowserLargeScreenBookmarkFolderCascade({
      rootItems: this.snapshot.overflowItems,
      privateMode: this.privateMode,
      onOpenBookmark: (child: BookmarkNode): void => {
        this.openMenuBookmark(child);
      }
    })
  }

  private openMenuBookmark(child: BookmarkNode): void {
    this.openFolderMenuId = '';
    this.overflowMenuOpen = false;
    const current = sharedBookmarkRepository.findNodeById(child.id);
    if (current?.type === 'bookmark' && current.parentId === child.parentId &&
      (current.scope ?? 'regular') === (this.privateMode ? 'private' : 'regular')) {
      this.onAction({ kind: 'open_bookmark', node: current, target: 'current' });
    }
  }

  private resolveIconUri(id: string): string {
    return this.iconStates.find((item: SiteIconListRenderState): boolean => item.id === id)?.path ?? '';
  }

  private resolveIconRevision(id: string): number {
    return this.iconStates.find((item: SiteIconListRenderState): boolean => item.id === id)?.sourceRevision ?? 0;
  }

  private resolveFallbackLabel(node: BookmarkNode): string {
    const title = node.title.trim();
    return title.length > 0 ? title.substring(0, 1).toUpperCase() : resolveAppResourceText($r('app.string.bookmark_fallback_glyph'));
  }

  private handleKeyEvent(event: KeyEvent): boolean {
    if (event.type !== KeyType.Down) {
      return false;
    }
    if (event.keyCode === KeyCode.KEYCODE_ESCAPE) {
      this.cancelBookmarkDrag();
      return true;
    }
    return false;
  }
}
