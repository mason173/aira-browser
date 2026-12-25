import { hasAppResourceText, resolveAppResourceText } from '../../../core/resources/AppResourceText';
import { resolveBookmarkNodeDisplayTitle } from '../../../core/resources/HistoryBookmarkDisplayText';
import { DEFAULT_THEME_PALETTE } from '../../../features/theme/palettes/DefaultThemePalette';
import {
  resolveCenteredDialogControllerWidth,
  resolveCenteredDialogSurfaceColor,
  CENTERED_DIALOG_CORNER_RADIUS_VP,
  showCenteredAlertDialog
} from '../common/CenteredDialogSurface';
import {
  BookmarkNode,
  BookmarkStorageScope
} from '../../../common/models/BrowserModels';
import {
  BookmarkWorkspaceFolderRow,
  BookmarkWorkspaceSessionCoordinator,
  BookmarkWorkspaceSnapshot,
  createEmptyBookmarkWorkspaceSnapshot
} from '../../../core/bookmarks/BookmarkWorkspaceSessionCoordinator';
import { BookmarkWorkspaceDrag, BookmarkWorkspaceDropTarget } from '../../../core/bookmarks/DesktopBookmarkDrag';
import { BookmarkTouchResult } from './BookmarkTouchDrag';
import {
  BOOKMARK_MOUSE_PAN, BOOKMARK_TREE_GAP, BOOKMARK_TREE_ROW, BookmarkWorkspacePointer
} from './BookmarkWorkspacePointer';
import { BOOKMARK_STATS_VERSION_KEY } from '../../../core/bookmarks/BookmarkStatsVersionSignal';
import { isBookmarkRootNodeId } from '../../../data/repositories/BookmarkRepositoryCore';
import { BookmarksFeature } from '../../../features/bookmarks/BookmarksFeature';
import {
  BookmarkManagementBoundary,
  BookmarkManagementFeature
} from '../../../features/bookmarks/BookmarkManagementFeature';
import { BookmarkMutationService } from '../../../services/bookmarks/BookmarkMutationService';
import {
  BookmarkDesktopRecordActionGroup,
  BookmarkDesktopRecordActionId,
  BookmarkDesktopRecordActionView,
  BookmarkRecordActionViewModel
} from '../../../core/bookmarks/BookmarkRecordActionViewModel';
import {
  sharedBookmarkRepository,
  sharedBrowserDatabase
} from '../../bootstrap/BrowserAppRuntime';
import {
  BROWSER_THEME_STORAGE_ACCENT_KEY,
  BROWSER_THEME_STORAGE_CONTROL_BACKGROUND_KEY,
  BROWSER_THEME_STORAGE_DIVIDER_KEY,
  BROWSER_THEME_STORAGE_PAGE_BACKGROUND_KEY,
  BROWSER_THEME_STORAGE_PRESSED_BACKGROUND_KEY,
  BROWSER_THEME_STORAGE_SURFACE_BACKGROUND_KEY,
  BROWSER_THEME_STORAGE_TEXT_PRIMARY_KEY,
  BROWSER_THEME_STORAGE_TEXT_SECONDARY_KEY
} from '../../../core/theme/BrowserThemeStorageKeys';
import { AiraIcon } from '../common/AiraIcon';
import {
  MANAGEMENT_LARGE_SCREEN_ROW_GAP,
  MANAGEMENT_LARGE_SCREEN_ROW_INSET,
  MANAGEMENT_LARGE_SCREEN_ROW_RADIUS,
  ManagementLargeScreenActionGroup,
  ManagementLargeScreenIconButton,
  ManagementLargeScreenNavSection,
  ManagementLargeScreenShell,
  ManagementLargeScreenTextButton
} from '../common/ManagementLargeScreenShell';
import {
  BrowserDesktopContextMenu,
  BrowserDesktopContextMenuItem,
  buildBrowserDesktopMenuOptions
} from '../browser/BrowserDesktopContextMenu';
import {
  BookmarkManagerCreateFolderDialog,
  BookmarkManagerEditNodeDialog
} from './BookmarkManagerDialogs';
import { KeyCode } from '@kit.InputKit';
import { common } from '@kit.AbilityKit';
import {
  BookmarkHtmlTransferApplicationResult,
  BookmarkHtmlTransferApplicationService
} from '../../../services/bookmarks/BookmarkHtmlTransferApplicationService';
import { bookmarkWorkspaceSessionRuntime } from '../../runtime/BookmarkWorkspaceSessionRuntime';
import { BookmarkManagerAddSheet } from './BookmarkManagerAddSheet';
import { BOOKMARK_SORT_PREFERENCES_REVISION_KEY, BookmarkSortMode } from '../../../common/models/BookmarkSortModels';
import { sharedBookmarkSortPreferencesRepository } from '../../../data/bookmarks/BookmarkSortPreferencesRepository';
import {
  BookmarkSortOptionView, buildBookmarkSortOptions, resolveBookmarkSortLabel
} from '../../../core/bookmarks/BookmarkSortViewModel';

const BOOKMARK_WORKSPACE_COMPACT_SEARCH_BREAKPOINT: number = 840;
const BOOKMARK_WORKSPACE_ROW_HEIGHT: number = 52;
const BOOKMARK_INSERTION_MARKER_HEIGHT: number = 8;
const BOOKMARK_DRAG_FEEDBACK_MS: number = 110;
const BOOKMARK_WORKSPACE_SEARCH_FOCUS_KEY: string = 'bookmark-large-screen-search';
const BOOKMARK_WORKSPACE_ROUTE_DEBOUNCE_MS: number = 200;

@Component
export struct BookmarkLargeScreenWorkspace {
  @StorageProp(BOOKMARK_STATS_VERSION_KEY) @Watch('handleBookmarkContentChanged')
  private bookmarkStatsVersion: number = 0;
  @StorageProp(BOOKMARK_SORT_PREFERENCES_REVISION_KEY) @Watch('handleBookmarkSortChanged')
  private bookmarkSortRevision: number = 0;
  @State private bookmarkSortMode: BookmarkSortMode = 'manual';
  @StorageProp(BROWSER_THEME_STORAGE_ACCENT_KEY) private storedAccentColor: string = '#0A59F7';
  @StorageProp(BROWSER_THEME_STORAGE_CONTROL_BACKGROUND_KEY) private storedControlBackgroundColor: string = '#ECEDEF';
  @StorageProp(BROWSER_THEME_STORAGE_DIVIDER_KEY) private storedDividerColor: string = '#E3E8EF';
  @StorageProp(BROWSER_THEME_STORAGE_PAGE_BACKGROUND_KEY) private storedPageBackgroundColor: string = DEFAULT_THEME_PALETTE.light.pageBackground;
  @StorageProp(BROWSER_THEME_STORAGE_PRESSED_BACKGROUND_KEY) private storedPressedBackgroundColor: string = '#DDE4EC';
  @StorageProp(BROWSER_THEME_STORAGE_SURFACE_BACKGROUND_KEY) private storedSurfaceBackgroundColor: string = '#FFFFFF';
  @StorageProp(BROWSER_THEME_STORAGE_TEXT_PRIMARY_KEY) private storedPrimaryTextColor: string = '#111318';
  @StorageProp(BROWSER_THEME_STORAGE_TEXT_SECONDARY_KEY) private storedSecondaryTextColor: string = '#5F6875';

  @Prop @Watch('handleSessionIdentityChanged') tabId: string = '';
  @Prop @Watch('handleRouteUrlChanged') routeUrl: string = '';
  @Prop @Watch('handleSessionIdentityChanged') privateMode: boolean = false;
  onRouteChange: (routeUrl: string) => void = (_routeUrl: string): void => {};
  onOpenBookmark: (url: string, title: string, openInNewTab: boolean) => void =
    (_url: string, _title: string, _openInNewTab: boolean): void => {};

  private readonly bookmarksFeature: BookmarksFeature = new BookmarksFeature(sharedBookmarkRepository);
  private readonly recordActionViewModel: BookmarkRecordActionViewModel = new BookmarkRecordActionViewModel();
  private readonly mutationService: BookmarkMutationService =
    new BookmarkMutationService(sharedBookmarkRepository, sharedBrowserDatabase);
  private readonly bookmarkManagementFeature: BookmarkManagementFeature = new BookmarkManagementFeature(
    this.bookmarksFeature,
    this.mutationService
  );
  private coordinator: BookmarkWorkspaceSessionCoordinator =
    new BookmarkWorkspaceSessionCoordinator(
      this.bookmarkManagementFeature,
      new BookmarkManagementBoundary('profile_persistent', 'regular')
    );
  private readonly transferService: BookmarkHtmlTransferApplicationService =
    new BookmarkHtmlTransferApplicationService(this.bookmarkManagementFeature);
  @State private snapshot: BookmarkWorkspaceSnapshot = createEmptyBookmarkWorkspaceSnapshot();
  @State private hoveredFolderId: string = '';
  private suppressNextFolderRowClick: boolean = false;
  @State private hoveredNodeId: string = '';
  @State private recordContextMenuNodeId: string = '';
  @State private recordContextMenuGroups: BookmarkDesktopRecordActionGroup[] = [];
  private suppressNextRecordRowClick: boolean = false;
  @State private newFolderTitle: string = '';
  @State private addBookmarkFolderId: string = '';
  @State private editingNodeId: string = '';
  @State private editingNodeType: string = 'bookmark';
  @State private editingTitle: string = '';
  @State private editingUrl: string = '';
  @State private editingIconPath: string = '';
  @State private viewportWidth: number = 1024;
  @State private compactSearchVisible: boolean = false;
  @State private shiftPressed: boolean = false;
  @State private controlPressed: boolean = false;
  @State private selectionMode: boolean = false;
  private recordDrag?: BookmarkWorkspaceDrag;
  private readonly pointer: BookmarkWorkspacePointer = new BookmarkWorkspacePointer();
  @State private previewPosition: TranslateOptions | undefined = undefined;
  @State private previewRecord: BookmarkNode | undefined = undefined;
  @State private gapUpperId: string = '';
  @State private gapLowerId: string = '';
  private previewFolder: boolean = false;
  @State private treeIndicatorTop: number = -1;
  private lastTreeTarget?: BookmarkWorkspaceDropTarget;
  private treeTargetAllowed: boolean = false;
  private dragWindowY?: number;
  @State private dropIndicatorTop: number = -1;
  @State private recordDropFolderId: string = '';
  @State private treeDropFolderId: string = '';
  @State private draggingTitle: string = '';
  @State private transferBusy: boolean = false;
  private routePublishTimer: number = -1;
  private readonly recordScroller: Scroller = new Scroller();
  private folderHoverExpandTimer: number = -1;
  private folderHoverExpandTargetId: string = '';
  private sessionBindingRevision: number = 0;

  private createFolderDialogController: CustomDialogController = new CustomDialogController({
    alignment: DialogAlignment.Center,
    builder: BookmarkManagerCreateFolderDialog({
      folderTitle: $newFolderTitle,
      confirm: (title: string): void => {
        void this.createFolder(title);
      }
    }),
    customStyle: false,
    backgroundColor: resolveCenteredDialogSurfaceColor(),
    backgroundBlurStyle: BlurStyle.NONE,
    cornerRadius: CENTERED_DIALOG_CORNER_RADIUS_VP,
    width: resolveCenteredDialogControllerWidth('s'),
    autoCancel: true
  });
  private editNodeDialogController: CustomDialogController = new CustomDialogController({
    alignment: DialogAlignment.Center,
    builder: BookmarkManagerEditNodeDialog({
      nodeTitle: $editingTitle,
      nodeUrl: $editingUrl,
      nodeType: $editingNodeType,
      iconPath: $editingIconPath,
      confirm: (): void => {
        void this.saveEditingNode();
      }
    }),
    customStyle: false,
    backgroundColor: resolveCenteredDialogSurfaceColor(),
    backgroundBlurStyle: BlurStyle.NONE,
    cornerRadius: CENTERED_DIALOG_CORNER_RADIUS_VP,
    width: resolveCenteredDialogControllerWidth('s'),
    autoCancel: true
  });

  aboutToAppear(): void {
    void this.initialize();
  }

  aboutToDisappear(): void {
    this.sessionBindingRevision++;
    const offset = this.recordScroller.offset()?.yOffset;
    if (!this.snapshot.loading && offset !== undefined) {
      this.coordinator.retainBrowseScrollOffset(offset);
    }
    this.cancelRoutePublish();
    this.cancelRecordDrag();
  }

  build() {
    Stack({ alignContent: Alignment.TopStart }) {
      this.buildWorkspaceShell()
      if (this.previewPosition !== undefined) {
        Row() {
          this.buildDragPreview(this.previewFolder)
        }
        .translate(this.previewPosition)
        .zIndex(8)
        .transition(TransitionEffect.asymmetric(
          TransitionEffect.opacity(0.45).combine(TransitionEffect.scale({ x: 0.97, y: 0.97 }))
            .animation({ duration: BOOKMARK_DRAG_FEEDBACK_MS, curve: Curve.EaseOut }),
          TransitionEffect.opacity(0).animation({ duration: 75, curve: Curve.EaseOut })
        ))
        .hitTestBehavior(HitTestMode.None)
      }
    }
    .width('100%')
    .height('100%')
    .clip(true)
    .onAreaChange((_oldArea: Area, area: Area): void => this.pointer.workspace.measure(area))
    .onTouch((event: TouchEvent): void => this.pointer.touch.observe(event))
    .priorityGesture(
      PanGesture({ direction: PanDirection.All, distance: 4 })
        .tag(BOOKMARK_MOUSE_PAN)
        .allowedTypes([SourceTool.MOUSE])
        .onActionStart((event: GestureEvent): void => this.startMouseDrag(event))
        .onActionUpdate((event: GestureEvent): void => this.updateMouseDrag(event))
        .onActionEnd((event: GestureEvent): void => this.finishMouseDrag(event))
        .onActionCancel((): void => {
          if (this.pointer.active && !this.pointer.touch.armed) {
            this.cancelRecordDrag();
          }
        })
    )
    .onGestureRecognizerJudgeBegin((event: BaseGestureEvent, current: GestureRecognizer): GestureJudgeResult =>
      current.getTag() === BOOKMARK_MOUSE_PAN && !this.pointer.accepts(event)
        ? GestureJudgeResult.REJECT : GestureJudgeResult.CONTINUE)
  }

  @Builder
  private buildWorkspaceShell() {
    ManagementLargeScreenShell({
      sidebarScroller: this.pointer.treeScroller,
      title: this.resolveWorkspaceTitle(),
      badge: this.resolveWorkspaceBadge(),
      searchPlaceholder: $r('app.string.bookmark_search'),
      searchQuery: this.snapshot.query,
      searchFocusKey: BOOKMARK_WORKSPACE_SEARCH_FOCUS_KEY,
      showSearch: this.shouldShowFullSearch(),
      onSearchChange: (value: string): void => {
        this.cancelRecordDrag();
        this.snapshot = this.coordinator.setQuery(value);
        this.scheduleRoutePublish();
      },
      sidebar: (): void => {
        this.buildFolderTree()
      },
      toolbarActions: (): void => {
        this.buildToolbarActions()
      },
      content: (): void => {
        this.buildRecordWorkspace()
      }
    })
    .width('100%')
    .height('100%')
    .focusable(true)
    .keyboardShortcut('f', [ModifierKey.CTRL], (): void => {
      if (!this.isDragging()) {
        this.focusSearchInput();
      }
    })
    .keyboardShortcut('a', [ModifierKey.CTRL], (): void => {
      if (!this.isDragging() && !this.snapshot.busy) {
        this.enterSelectionMode();
        this.snapshot = this.coordinator.selectAllRows();
      }
    })
    .keyboardShortcut(FunctionKey.F2, [], (): void => {
      if (!this.isDragging()) {
        this.beginEditingSelectedNode();
      }
    })
    .onKeyEvent((event: KeyEvent): boolean => this.handleWorkspaceKeyEvent(event))
    .onAreaChange((_oldArea: Area, newArea: Area): void => {
      const width = Number(newArea.width);
      if (Number.isFinite(width) && width > 0) {
        this.viewportWidth = width;
      }
    })
  }

  @Builder
  private buildToolbarActions() {
    if (this.selectionMode) {
      ManagementLargeScreenTextButton({
        label: $r('app.string.ui_select_all'),
        isEnabled: !this.snapshot.busy && this.hasSelectableRows(),
        onAction: (): void => {
          this.snapshot = this.coordinator.selectAllRows();
        }
      })
      ManagementLargeScreenTextButton({
        label: $r('app.string.settings_delete'),
        isEnabled: !this.snapshot.busy && this.snapshot.selectedNodeIds.length > 0,
        onAction: (): void => {
          this.confirmDeleteSelection();
        }
      })
      ManagementLargeScreenTextButton({
        label: $r('app.string.ui_done'),
        onAction: (): void => {
          this.exitSelectionMode();
        }
      })
    } else {
    if (!this.shouldShowFullSearch()) {
      ManagementLargeScreenIconButton({
        iconId: 'settings.search',
        label: $r('app.string.bookmark_search'),
        onAction: (): void => {
          this.compactSearchVisible = true;
          this.focusSearchInput();
        }
      })
    }

    ManagementLargeScreenActionGroup() {
      ManagementLargeScreenIconButton({
        iconId: 'browser.omnibox.addBookmark',
        label: $r('app.string.bookmark_add_title'),
        grouped: true,
        isEnabled: this.snapshot.currentFolderId.length > 0 && !this.snapshot.busy &&
          this.snapshot.scope === (this.privateMode ? 'private' : 'regular'),
        onAction: (): void => { this.addBookmarkFolderId = this.snapshot.currentFolderId; }
      })
      ManagementLargeScreenIconButton({
        iconId: 'browser.tabs.add',
        label: $r('app.string.bookmark_new_folder'),
        grouped: true,
        isEnabled: this.snapshot.currentFolderId.length > 0 && !this.snapshot.busy,
        onAction: (): void => {
          this.newFolderTitle = this.coordinator.buildNextFolderTitle();
          this.createFolderDialogController.open();
        }
      })
    }

    Button() {
      AiraIcon({
        airaIconId: 'browser.toolbar.more',
        iconSize: 16,
        iconColor: this.storedPrimaryTextColor
      })
    }
    .width(34)
    .height(34)
    .type(ButtonType.Normal)
    .buttonStyle(ButtonStyleMode.TEXTUAL)
    .stateEffect(false)
    .backgroundColor(this.storedControlBackgroundColor)
    .borderRadius(9)
    .accessibilityText($r('app.string.bookmark_actions'))
    .bindMenu(this.buildMoreMenu())
    }
  }

  @Builder
  private buildMoreMenu() {
    Menu() {
      MenuItem({ content: $r('app.string.bookmark_sort_order'),
        labelInfo: resolveBookmarkSortLabel(this.bookmarkSortMode), builder: this.buildSortMenu() })
      MenuItem({ content: $r('app.string.bookmark_multi_select_label') })
        .onClick((): void => this.enterSelectionMode())
      MenuItemGroup() {
        MenuItem({ content: $r('app.string.bookmark_import_action') })
          .enabled(!this.transferBusy)
          .onClick((): void => { void this.importBookmarkHtml(); })
        MenuItem({ content: $r('app.string.bookmark_export_action') })
          .enabled(!this.transferBusy)
          .onClick((): void => { void this.exportBookmarkHtml(); })
      }
    }
    .subMenuExpandingMode(SubMenuExpandingMode.SIDE_EXPAND)
  }

  @Builder
  private buildSortMenu() {
    Menu() {
      ForEach(buildBookmarkSortOptions(this.bookmarkSortMode,
        (mode: BookmarkSortMode): void => this.selectBookmarkSortMode(mode)), (option: BookmarkSortOptionView) => {
        MenuItem({ content: option.label })
          .selected(option.selected)
          .selectIcon(true)
          .onClick((): void => option.action())
      }, (option: BookmarkSortOptionView, index: number): string => `sort-${index}-${option.selected}`)
    }
  }

  private selectBookmarkSortMode(mode: BookmarkSortMode): void {
    try {
      sharedBookmarkSortPreferencesRepository.setMode(this.privateMode ? 'private' : 'regular', mode);
      this.handleBookmarkSortChanged();
    } catch (error) {
      this.showMessageDialog($r('app.string.bookmark_sort_failed'),
        $r('app.string.bookmark_sort_failed_detail', this.stringifyError(error as Error)));
    }
  }

  private handleBookmarkSortChanged(): void {
    this.cancelRecordDrag();
    this.bookmarkSortMode = sharedBookmarkSortPreferencesRepository.getMode(this.privateMode ? 'private' : 'regular');
    this.snapshot = this.coordinator.refreshPresentation();
  }

  private handleBookmarkContentChanged(): void {
    // A reorder on the bar changes the same cached siblings while this tab stays open.
    if (!this.snapshot.loading && !this.snapshot.busy && !this.transferBusy) {
      this.cancelRecordDrag();
      this.snapshot = this.coordinator.refreshPresentation();
    }
  }

  @Builder
  private buildFolderTree() {
    ManagementLargeScreenNavSection({ title: $r('app.string.app_shortcut_bookmarks') })
    Stack({ alignContent: Alignment.TopStart }) {
      Column({ space: BOOKMARK_TREE_GAP }) {
        ForEach(this.snapshot.folders, (folder: BookmarkWorkspaceFolderRow) => {
          this.buildFolderRow(folder)
        }, (folder: BookmarkWorkspaceFolderRow) =>
          `bookmark-folder-${folder.id}:${folder.expanded ? 1 : 0}:${folder.depth}:${folder.title}:${folder.bookmarkCount}`)
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
      if (this.treeIndicatorTop >= 0) {
        Rect()
          .width('100%')
          .height(2)
          .fill(this.storedAccentColor)
          .position({ x: 0, y: this.treeIndicatorTop })
          .hitTestBehavior(HitTestMode.None)
      }
    }
    .width('100%')
    .onAreaChange((_oldArea: Area, area: Area): void => this.pointer.measureTree(area))
  }

  @Builder
  private buildFolderRow(folder: BookmarkWorkspaceFolderRow) {
    Row({ space: 8 }) {
      if (folder.hasChildren) {
        Button() {
          AiraIcon({
            airaIconId: 'browser.toolbar.expandHint',
            iconSize: 13,
            iconColor: this.storedSecondaryTextColor
          })
            .rotate({
              angle: folder.expanded ? 180 : 90,
              centerX: '50%',
              centerY: '50%'
            })
        }
        .width(24)
        .height(24)
        .type(ButtonType.Circle)
        .buttonStyle(ButtonStyleMode.TEXTUAL)
        .backgroundColor($r('sys.color.ohos_id_color_background_transparent'))
        .accessibilityText(folder.expanded ? $r('app.string.bookmark_collapse_folder') : $r('app.string.bookmark_expand_folder'))
        .onClick((): void => {
          this.suppressNextFolderRowClick = true;
          this.snapshot = this.coordinator.toggleFolder(folder.id);
          setTimeout((): void => {
            this.suppressNextFolderRowClick = false;
          }, 0);
        })
      } else {
        Blank().width(24).height(24)
      }

        AiraIcon({
          airaIconId: 'bookmarks.folder',
          iconSize: 16,
          iconColor: this.storedSecondaryTextColor
        })

        Text(folder.title)
          .layoutWeight(1)
          .fontSize(14)
          .fontWeight(this.snapshot.currentFolderId === folder.id ? FontWeight.Medium : FontWeight.Regular)
          .fontColor(this.storedPrimaryTextColor)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .textAlign(TextAlign.Start)

        if (!folder.root && this.hoveredFolderId === folder.id && this.canReorderRecords()) {
          AiraIcon({
            airaIconId: 'bookmarks.edit.dragHandle',
            iconSize: 16,
            iconColor: this.storedSecondaryTextColor
          })
            .hitTestBehavior(HitTestMode.None)
        } else {
          Text(`${folder.bookmarkCount}`)
            .fontSize(12)
            .fontColor(this.storedSecondaryTextColor)
        }
    }
    .width('100%')
    .height(BOOKMARK_TREE_ROW)
    .padding({ left: 8 + Math.min(folder.depth, 5) * 14, right: 12 })
    .alignItems(VerticalAlign.Center)
    .backgroundColor(this.resolveFolderBackground(folder.id))
    .border({ width: this.treeDropFolderId === folder.id ? 1 : 0, color: this.storedAccentColor })
    .borderRadius(MANAGEMENT_LARGE_SCREEN_ROW_RADIUS)
    .clip(true)
    .onHover((hovered: boolean): void => {
      this.hoveredFolderId = hovered ? folder.id : '';
    })
    .onMouse((event: MouseEvent): void => {
      if (event.action === MouseAction.Press) {
        this.suppressNextFolderRowClick = false;
      }
      this.pointer.noteMouse(folder.root ? '' : folder.id, true, event);
    })
    .onTouch((event: TouchEvent): void => {
      if (event.type === TouchType.Down) {
        this.suppressNextFolderRowClick = false;
      }
    })
    .priorityGesture(
      LongPressGesture({ fingers: 1, repeat: false, duration: 450 })
        .allowedTypes([SourceTool.Finger, SourceTool.Pen])
        .onAction((): void => {
          if (!folder.root) {
            this.holdTouchRow(folder.id, true);
          }
        })
    )
    .onClick((): void => {
      if (this.suppressNextFolderRowClick) {
        this.suppressNextFolderRowClick = false;
        return;
      }
      this.snapshot = this.coordinator.selectFolder(folder.id);
      this.publishRouteNow();
    })
    .onDragEnter((event: DragEvent): void => {
      this.clearRecordDropTarget();
      this.treeDropFolderId = this.recordDrag !== undefined && this.coordinator.canMoveSelectionToFolder(folder.id)
        ? folder.id : '';
      this.scheduleFolderHoverExpand(folder);
      this.reportDropTarget(event, this.treeDropFolderId === folder.id);
    })
    .onDragMove((event: DragEvent): void => this.reportDropTarget(event, this.treeDropFolderId === folder.id))
    .onDragLeave((): void => {
      this.treeDropFolderId = '';
      this.cancelFolderHoverExpand();
    })
    .onDrop((event: DragEvent): void => {
      this.finishRecordDrag(event, this.recordDrag !== undefined && this.coordinator.canMoveSelectionToFolder(folder.id)
        ? { anchorId: folder.id, placement: 'inside' } : undefined);
    })
  }

  @Builder
  private buildRecordWorkspace() {
    Column({ space: 0 }) {
      BookmarkManagerAddSheet({
        initialFolderId: $addBookmarkFolderId,
        scope: this.snapshot.scope,
        layoutMode: 'large_screen',
        feature: this.bookmarkManagementFeature,
        onSaved: (): void => { void this.refreshAfterBookmarkAdded(); }
      })
      if (hasAppResourceText(this.snapshot.message)) {
        Text(this.snapshot.message)
          .width('100%')
          .fontSize(13)
          .fontColor($r('app.color.permission_blocked'))
          .padding({ left: 24, right: 24, bottom: 8 })
      }

      if (this.snapshot.loading) {
        Row() {
          LoadingProgress()
            .width(28)
            .height(28)
            .color(this.storedAccentColor)
        }
        .layoutWeight(1)
        .width('100%')
        .justifyContent(FlexAlign.Center)
        .alignItems(VerticalAlign.Center)
      } else if (this.snapshot.rows.length <= 0) {
        Column({ space: 8 }) {
          AiraIcon({
            airaIconId: 'browser.shortcut.bookmarks',
            iconSize: 30,
            iconColor: this.storedSecondaryTextColor
          })
          Text(this.snapshot.query.length > 0 ? $r('app.string.bookmark_no_match') : $r('app.string.bookmark_folder_empty'))
            .fontSize(14)
            .fontColor(this.storedSecondaryTextColor)
        }
        .layoutWeight(1)
        .width('100%')
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Center)
      } else {
        Stack({ alignContent: Alignment.TopStart }) {
          List({ space: MANAGEMENT_LARGE_SCREEN_ROW_GAP, scroller: this.recordScroller }) {
            ForEach(this.snapshot.rows, (node: BookmarkNode) => {
              ListItem() {
                this.buildRecordRow(node)
              }
              .width('100%')
              // Open the gap visually without changing the measured stride during the gesture.
              .translate({ y: this.gapUpperId === node.id ? -4 : (this.gapLowerId === node.id ? 4 : 0) })
              .opacity(this.previewRecord?.id === node.id ? 0.35 : 1)
              .animation({ duration: BOOKMARK_DRAG_FEEDBACK_MS, curve: Curve.EaseOut })
            }, (node: BookmarkNode) => `bookmark-workspace-row-${node.id}-${node.updatedAt}`)
          }
          .width('100%')
          .height('100%')
          .padding({
            left: MANAGEMENT_LARGE_SCREEN_ROW_INSET,
            right: MANAGEMENT_LARGE_SCREEN_ROW_INSET,
            bottom: MANAGEMENT_LARGE_SCREEN_ROW_INSET
          })
          .onScrollIndex((_start: number, _end: number): void => {
            const offset = this.coordinator.takeBrowseScrollOffset();
            if (offset !== undefined) {
              this.recordScroller.scrollTo({ xOffset: 0, yOffset: offset, animation: false });
            }
          })
          .onAreaChange((_oldArea: Area, area: Area): void => {
            this.pointer.records.measure(area);
          })
          .onDragEnter((event: DragEvent): void => this.updateRecordDrag(event))
          .onDragMove((event: DragEvent): void => this.updateRecordDrag(event))
          .onDragLeave((): void => this.clearRecordDropTarget())
          .onDidScroll((): void => {
            if (this.dragWindowY !== undefined) {
              this.resolveRecordDropTarget(this.dragWindowY);
            }
          })
          .onDrop((event: DragEvent): void => {
            this.finishRecordDrag(event, this.resolveRecordDropTarget(event.getWindowY()));
          })
          .scrollBar(BarState.Auto)
          .edgeEffect(EdgeEffect.None)
          if (this.dropIndicatorTop >= 0) {
            this.buildRecordInsertion()
          }
        }
        .layoutWeight(1)
        .width('100%')
        .clip(true)
      }
    }
    .layoutWeight(1)
    .height('100%')
    .backgroundColor(this.storedSurfaceBackgroundColor)
    .clip(true)
  }

  @Builder
  private buildRecordInsertion() {
    Row() {
      Circle()
        .width(BOOKMARK_INSERTION_MARKER_HEIGHT)
        .height(BOOKMARK_INSERTION_MARKER_HEIGHT)
        .fill(this.storedAccentColor)
      Row()
        .layoutWeight(1)
        .height(3)
        .backgroundColor(this.storedAccentColor)
        .borderRadius(2)
    }
    .alignItems(VerticalAlign.Center)
    .width('100%')
    .height(BOOKMARK_INSERTION_MARKER_HEIGHT)
    .padding({ left: MANAGEMENT_LARGE_SCREEN_ROW_INSET - 4, right: MANAGEMENT_LARGE_SCREEN_ROW_INSET })
    .translate({ y: Math.max(0, this.dropIndicatorTop - 3) })
    .zIndex(5)
    .hitTestBehavior(HitTestMode.None)
  }

  @Builder
  private buildRecordContents(node: BookmarkNode, preview: boolean) {
    Row({ space: 12 }) {
      if (!preview && this.selectionMode && !isBookmarkRootNodeId(node.id)) {
        this.buildSelectionControl(node)
      }
      this.buildRecordLeading(node)

      Column({ space: 3 }) {
        Text(resolveBookmarkNodeDisplayTitle(node.id, node.title))
          .width('100%')
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.storedPrimaryTextColor)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })

        Text(node.type === 'folder' ? $r('app.string.bookmark_drag_folder') : (node.url ?? ''))
          .width('100%')
          .fontSize(12)
          .fontColor(this.storedSecondaryTextColor)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)

      if (!preview && !this.previewRecord && this.hoveredNodeId === node.id &&
        this.canReorderRecords() && !isBookmarkRootNodeId(node.id)) {
        AiraIcon({
          airaIconId: 'bookmarks.edit.dragHandle',
          iconSize: 18,
          iconColor: this.storedSecondaryTextColor
        })
      }
    }
    .width('100%')
    .height('100%')
    .padding({
      left: MANAGEMENT_LARGE_SCREEN_ROW_INSET,
      right: MANAGEMENT_LARGE_SCREEN_ROW_INSET
    })
    .alignItems(VerticalAlign.Center)
    .hitTestBehavior(HitTestMode.None)
  }

  @Builder
  private buildRecordRow(node: BookmarkNode) {
    Button() {
      this.buildRecordContents(node, false)
    }
    .width('100%')
    .height(BOOKMARK_WORKSPACE_ROW_HEIGHT)
    .type(ButtonType.Normal)
    .buttonStyle(ButtonStyleMode.TEXTUAL)
    .stateEffect(false)
    .backgroundColor(this.resolveRecordBackground(node.id))
    .border({ width: this.recordDropFolderId === node.id ? 2 : 0, color: this.storedAccentColor })
    .borderRadius(MANAGEMENT_LARGE_SCREEN_ROW_RADIUS)
    .clip(true)
    .onHover((hovered: boolean): void => {
      this.hoveredNodeId = hovered ? node.id : '';
    })
    .onTouch((event: TouchEvent): void => {
      if (event.type === TouchType.Down) {
        this.suppressNextRecordRowClick = false;
      }
    })
    .onClick((event: ClickEvent): void => {
      // A drag or touch menu must not also open the bookmark on release.
      if ((event.source === SourceType.TouchScreen || event.source === SourceType.Mouse) &&
        this.suppressNextRecordRowClick) {
        this.suppressNextRecordRowClick = false;
        return;
      }
      if (this.selectionMode) {
        if (isBookmarkRootNodeId(node.id)) {
          return;
        }
        this.snapshot = this.coordinator.selectNode(node.id, this.shiftPressed ? 'range' : 'toggle');
        return;
      }
      if (this.shiftPressed) {
        this.snapshot = this.coordinator.selectNode(node.id, 'range');
        return;
      }
      if (this.controlPressed) {
        this.snapshot = this.coordinator.selectNode(node.id, 'replace');
        this.openNode(node, true);
        return;
      }
      this.snapshot = this.coordinator.selectNode(node.id, 'replace');
      this.openNode(node, false);
    })
    .onMouse((event: MouseEvent): void => {
      this.pointer.noteMouse(isBookmarkRootNodeId(node.id) ? '' : node.id, false, event);
      if (event.button === MouseButton.Left && event.action === MouseAction.Press) {
        this.suppressNextRecordRowClick = false;
      }
      if (event.button === MouseButton.Right && event.action === MouseAction.Release) {
        event.stopPropagation();
        this.openRecordContextMenu(node);
        return;
      }
      if (event.button === MouseButton.Middle && event.action === MouseAction.Press) {
        event.stopPropagation();
        this.snapshot = this.coordinator.selectNode(node.id, 'replace');
        this.openNode(node, true);
      }
    })
    .priorityGesture(
      LongPressGesture({ fingers: 1, repeat: false, duration: 450 })
        .allowedTypes([SourceTool.Finger, SourceTool.Pen])
        .onAction((event: GestureEvent): void => {
          if (event.source === SourceType.TouchScreen) {
            this.holdTouchRow(node.id, false);
          }
        })
    )
    .draggable(!isBookmarkRootNodeId(node.id))
    // Native drag must not take over a sequence the workspace already owns.
    .onGestureRecognizerJudgeBegin((event: BaseGestureEvent, current: GestureRecognizer): GestureJudgeResult =>
      (event.source === SourceType.Mouse || this.pointer.touch.armed) &&
        current.getType() === GestureControl.GestureType.DRAG
        ? GestureJudgeResult.REJECT : GestureJudgeResult.CONTINUE)
    // Long press opens the menu without lifting a second copy of the row above it.
    .dragPreviewOptions({}, { isLiftingDisabled: true })
    .onDragStart((event: DragEvent): DragItemInfo => {
      if (this.pointer.touch.armed || this.isDragging() || !this.beginRecordDrag(node)) {
        event.setResult(DragResult.DRAG_CANCELED);
        return {};
      }
      return {
        builder: (): void => {
          this.buildDragPreview(node.type === 'folder');
        },
        extraInfo: node.id
      };
    })
    .onDragEnd((): void => {
      if (!this.pointer.active) {
        this.cancelRecordDrag();
      }
    })
    .bindContextMenu(this.recordContextMenuNodeId === node.id, this.buildRecordContextMenu(node), buildBrowserDesktopMenuOptions({
      preview: MenuPreviewMode.NONE,
      onAppear: (): void => {
        this.suppressNextRecordRowClick = true;
      },
      onDisappear: (): void => {
        if (this.recordContextMenuNodeId === node.id) {
          this.recordContextMenuNodeId = '';
        }
      }
    }))
  }

  @Builder
  private buildDragPreview(folder: boolean) {
    if (this.previewRecord !== undefined) {
      Row() {
        this.buildRecordContents(this.previewRecord, true)
      }
      .width(this.previewWidth())
      .height(BOOKMARK_WORKSPACE_ROW_HEIGHT)
      .backgroundColor(this.storedSurfaceBackgroundColor)
      .border({ width: 1, color: this.storedDividerColor })
      .borderRadius(MANAGEMENT_LARGE_SCREEN_ROW_RADIUS)
      .shadow(ShadowStyle.OUTER_DEFAULT_MD)
      .hitTestBehavior(HitTestMode.None)
    } else {
      this.buildCompactDragPreview(folder)
    }
  }

  @Builder
  private buildCompactDragPreview(folder: boolean) {
    Row({ space: 8 }) {
      AiraIcon({
        airaIconId: folder ? 'bookmarks.folder' : 'browser.shortcut.bookmarks',
        iconSize: 17,
        iconColor: this.storedAccentColor
      })
      Column({ space: 2 }) {
        Text(this.draggingTitle)
          .fontSize(13)
          .fontColor(this.storedPrimaryTextColor)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        if (this.bookmarkSortMode !== 'manual' && this.snapshot.query.trim().length === 0) {
          Text($r('app.string.bookmark_sort_manual_drag_hint'))
            .fontSize(12)
            .fontColor(this.storedSecondaryTextColor)
        }
      }
      .alignItems(HorizontalAlign.Start)
      .flexShrink(1)
    }
    .constraintSize({ minWidth: 120, maxWidth: 260 })
    .padding({ left: 12, right: 12, top: 10, bottom: 10 })
    .backgroundColor(this.storedSurfaceBackgroundColor)
    .borderRadius(10)
    .shadow({ radius: 12, color: this.storedDividerColor, offsetX: 0, offsetY: 4 })
  }

  @Builder
  private buildSelectionControl(node: BookmarkNode) {
    Checkbox()
      .width(18)
      .height(18)
      .shape(CheckBoxShape.CIRCLE)
      .select(this.snapshot.selectedNodeIds.includes(node.id))
      .selectedColor(this.storedAccentColor)
      .hitTestBehavior(HitTestMode.None)
  }

  @Builder
  private buildRecordLeading(node: BookmarkNode) {
    Stack({ alignContent: Alignment.Center }) {
      if (node.type === 'folder') {
        AiraIcon({
          airaIconId: 'bookmarks.folder',
          iconSize: 22,
          iconColor: this.storedAccentColor
        })
      } else {
        Text(this.resolveBookmarkFallback(node))
          .fontSize(13)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.storedPrimaryTextColor)
      }
    }
    .width(32)
    .height(32)
    .backgroundColor(this.storedControlBackgroundColor)
    .borderRadius(8)
  }

  private openRecordContextMenu(node: BookmarkNode): void {
    if (!this.snapshot.selectedNodeIds.includes(node.id)) {
      this.snapshot = this.coordinator.selectNode(node.id, 'replace');
    }
    this.recordContextMenuGroups = this.recordActionViewModel.buildDesktopGroups(node, {
      selectionMode: this.selectionMode,
      selectedNodeIds: this.snapshot.selectedNodeIds
    });
    this.suppressNextRecordRowClick = true;
    this.recordContextMenuNodeId = node.id;
  }

  private handleRecordContextMenuAction(node: BookmarkNode, actionId: BookmarkDesktopRecordActionId): void {
    this.recordContextMenuNodeId = '';
    switch (actionId) {
      case 'open':
        this.openNode(node, false);
        break;
      case 'open_new_tab':
        this.openNode(node, true);
        break;
      case 'edit':
        this.beginEditingNode(node);
        break;
      case 'enter_selection':
        this.enterSelectionMode();
        this.snapshot = this.coordinator.selectNode(node.id, 'replace');
        break;
      case 'toggle_selection':
        this.snapshot = this.coordinator.selectNode(node.id, 'toggle');
        break;
      case 'delete':
        this.confirmDeleteNode(node);
        break;
      case 'delete_selection':
        this.confirmDeleteSelection();
        break;
    }
  }

  @Builder
  private buildRecordContextMenu(node: BookmarkNode) {
    BrowserDesktopContextMenu() {
      ForEach(this.recordContextMenuGroups, (group: BookmarkDesktopRecordActionGroup) => {
        MenuItemGroup() {
          ForEach(group.actions, (item: BookmarkDesktopRecordActionView) => {
            BrowserDesktopContextMenuItem({
              label: item.title,
              shortcut: item.shortcut ?? '',
              onAction: (): void => {
                this.handleRecordContextMenuAction(node, item.id);
              }
            })
          }, (item: BookmarkDesktopRecordActionView) => `${node.id}-${item.id}`)
        }
      }, (group: BookmarkDesktopRecordActionGroup) => `${node.id}-${group.id}`)
    }
  }

  private async initialize(): Promise<void> {
    const tabId = this.tabId.trim();
    if (tabId.length <= 0) {
      return;
    }
    const scope: BookmarkStorageScope = this.privateMode ? 'private' : 'regular';
    this.bookmarkSortMode = sharedBookmarkSortPreferencesRepository.getMode(scope);
    const boundary = this.buildBookmarkManagementBoundary();
    this.bookmarkManagementFeature.configure(boundary, scope);
    const bindingRevision = ++this.sessionBindingRevision;
    const coordinator = bookmarkWorkspaceSessionRuntime.acquire(tabId, scope, boundary);
    this.coordinator = coordinator;
    const snapshot = await coordinator.activate(scope, this.routeUrl);
    if (bindingRevision !== this.sessionBindingRevision || tabId !== this.tabId.trim()) {
      return;
    }
    this.snapshot = snapshot;
    if (this.routeUrl.trim().length <= 0 || this.routeUrl !== this.snapshot.routeUrl) {
      this.publishRouteNow();
    }
  }

  private handleSessionIdentityChanged(): void {
    this.addBookmarkFolderId = '';
    this.cancelRoutePublish();
    this.cancelRecordDrag();
    void this.initialize();
  }

  private async refreshAfterBookmarkAdded(): Promise<void> {
    const revision = this.sessionBindingRevision;
    const snapshot = await this.coordinator.refresh();
    if (revision === this.sessionBindingRevision) {
      this.snapshot = snapshot;
    }
  }

  private async createFolder(title: string): Promise<void> {
    this.snapshot = await this.coordinator.createFolder(title);
  }

  private openNode(node: BookmarkNode, openInNewTab: boolean): void {
    if (node.type === 'folder') {
      this.snapshot = this.coordinator.selectFolder(node.id);
      this.publishRouteNow();
      return;
    }
    const url = node.url?.trim() ?? '';
    if (url.length > 0) {
      try {
        this.coordinator.authorizeNavigation();
        this.coordinator.rememberBrowseLocation(this.recordScroller.offset()?.yOffset ?? 0);
        this.onOpenBookmark(url, node.title, openInNewTab);
      } catch (error) {
        this.showMessageDialog($r('app.string.history_cannot_open'), this.stringifyError(error as Error));
      }
    }
  }

  private beginEditingNode(node: BookmarkNode): void {
    this.editingNodeId = node.id;
    this.editingNodeType = node.type;
    this.editingTitle = node.title;
    this.editingUrl = node.url ?? '';
    this.editingIconPath = '';
    this.editNodeDialogController.open();
  }

  private async saveEditingNode(): Promise<void> {
    this.snapshot = await this.coordinator.updateNode(
      this.editingNodeId,
      this.editingTitle,
      this.editingUrl
    );
  }

  private confirmDeleteNode(node: BookmarkNode): void {
    showCenteredAlertDialog({
      title: node.type === 'folder' ? $r('app.string.bookmark_delete_folder') : $r('app.string.bookmark_delete_bookmark'),
      message: node.type === 'folder'
        ? $r('app.string.bookmark_delete_folder_confirm', node.title)
        : $r('app.string.bookmark_delete_one_confirm', node.title),
      autoCancel: true,
      primaryButton: {
        value: $r('app.string.settings_account_cancel'),
        action: (): void => {}
      },
      secondaryButton: {
        value: $r('app.string.settings_delete'),
        fontColor: $r('app.color.permission_blocked'),
        action: (): void => {
          void this.deleteNode(node.id);
        }
      }
    });
  }

  private async deleteNode(nodeId: string): Promise<void> {
    this.snapshot = await this.coordinator.deleteNode(nodeId);
  }

  private async deleteSelectedNodes(): Promise<void> {
    this.snapshot = await this.coordinator.deleteSelectedNodes();
  }

  private canReorderRecords(): boolean {
    return this.bookmarkSortMode === 'manual' && this.snapshot.query.trim().length === 0;
  }

  private isDragging(): boolean {
    return this.pointer.active || this.recordDrag !== undefined;
  }

  private beginRecordDrag(node: BookmarkNode): boolean {
    if (this.snapshot.busy || this.snapshot.loading || this.transferBusy || isBookmarkRootNodeId(node.id)) {
      return false;
    }
    this.suppressNextRecordRowClick = true;
    this.recordContextMenuNodeId = '';
    this.getUIContext().getContextMenuController().close();
    if (!this.snapshot.selectedNodeIds.includes(node.id)) {
      this.snapshot = this.coordinator.selectNode(node.id, 'replace');
    }
    const ids = this.snapshot.selectedNodeIds;
    this.recordDrag = new BookmarkWorkspaceDrag(this.snapshot.rows, ids, this.canReorderRecords());
    this.previewRecord = ids.length === 1 && this.canReorderRecords() ? node : undefined;
    this.draggingTitle = ids.length > 1 ? resolveAppResourceText($r('app.string.bookmark_drag_count', ids.length)) :
      node.title;
    return true;
  }

  private holdTouchRow(id: string, fromTree: boolean): void {
    const pointer = this.pointer;
    if (this.isDragging() || this.snapshot.busy || this.snapshot.loading || this.transferBusy) {
      return;
    }
    const held = pointer.touch.hold((x: number, y: number): void => {
      if (!pointer.active) {
        pointer.sourceId = id;
        pointer.fromTree = fromTree;
        if (!this.beginPointerDrag()) {
          this.cancelRecordDrag();
          return;
        }
      }
      pointer.x = x;
      pointer.y = y;
      this.updatePointerPreview();
    }, (result: BookmarkTouchResult): void => {
      if (result === 'menu' && !fromTree) {
        const node = this.snapshot.rows.find((row: BookmarkNode): boolean => row.id === id);
        if (node) {
          this.openRecordContextMenu(node);
        }
      } else if (result === 'drop' && pointer.active) {
        this.commitDrop(this.resolvePointerTarget());
      } else {
        this.cancelRecordDrag();
      }
    });
    if (held) {
      if (fromTree) {
        this.suppressNextFolderRowClick = true;
      } else {
        this.suppressNextRecordRowClick = true;
      }
    }
  }

  private startMouseDrag(event: GestureEvent): void {
    if (this.pointer.accepts(event) && this.beginPointerDrag()) {
      this.updateMouseDrag(event);
    }
  }

  private beginPointerDrag(): boolean {
    const pointer = this.pointer;
    if (this.isDragging() || this.snapshot.busy || this.snapshot.loading || this.transferBusy) {
      return false;
    }
    if (pointer.fromTree) {
      const folder = this.snapshot.folders.find((row: BookmarkWorkspaceFolderRow): boolean => row.id === pointer.sourceId);
      if (!folder || folder.root) {
        return false;
      }
      this.suppressNextFolderRowClick = true;
      this.previewFolder = true;
      this.draggingTitle = folder.title;
    } else {
      const node = this.snapshot.rows.find((row: BookmarkNode): boolean => row.id === pointer.sourceId);
      if (!node || !this.beginRecordDrag(node)) {
        return false;
      }
      this.previewFolder = node.type === 'folder';
    }
    pointer.active = true;
    return true;
  }

  private previewWidth(): number {
    return this.previewRecord ? Math.min(400, this.pointer.records.width * 0.64) : 260;
  }

  private updateMouseDrag(event: GestureEvent): void {
    const pointer = this.pointer;
    if (!pointer.active || pointer.touch.armed) {
      return;
    }
    pointer.update(event);
    this.updatePointerPreview();
  }

  private updatePointerPreview(): void {
    const pointer = this.pointer;
    const x = pointer.x - pointer.workspace.left;
    const y = pointer.y - pointer.workspace.top;
    // Leave the insertion marker visible below the finger.
    const top = pointer.touch.armed ? y - BOOKMARK_WORKSPACE_ROW_HEIGHT - 28 : y + 14;
    this.previewPosition = {
      x: Math.max(0, Math.min(x + 12, pointer.workspace.width - this.previewWidth() - 8)),
      y: Math.max(0, Math.min(top, pointer.workspace.height - BOOKMARK_WORKSPACE_ROW_HEIGHT - 8))
    };
    this.resolvePointerTarget();
  }

  private resolvePointerTarget(): BookmarkWorkspaceDropTarget | undefined {
    const pointer = this.pointer;
    const inList = !pointer.fromTree && pointer.records.contains(pointer.x, pointer.y);
    const treeTarget = inList ? undefined : pointer.treeTarget(this.snapshot.folders, this.canReorderRecords());
    pointer.trackEdge(inList ? this.recordScroller : treeTarget ? pointer.treeScroller : undefined,
      inList ? pointer.records : pointer.workspace, (): void => {
        if (pointer.active) {
          this.resolvePointerTarget();
        }
      });
    if (treeTarget?.anchorId !== this.lastTreeTarget?.anchorId ||
      treeTarget?.placement !== this.lastTreeTarget?.placement) {
      this.cancelFolderHoverExpand();
      this.lastTreeTarget = treeTarget;
      this.treeTargetAllowed = treeTarget !== undefined && (pointer.fromTree
        ? this.coordinator.canDropFolder(pointer.sourceId, treeTarget)
        : this.coordinator.canMoveSelectionToFolder(treeTarget.anchorId));
      this.treeDropFolderId = this.treeTargetAllowed && treeTarget?.placement === 'inside' ? treeTarget.anchorId : '';
      this.treeIndicatorTop = this.treeTargetAllowed ? (treeTarget?.indicatorTop ?? -1) : -1;
      if (this.treeDropFolderId.length > 0) {
        const folder = this.snapshot.folders.find((row: BookmarkWorkspaceFolderRow): boolean =>
          row.id === this.treeDropFolderId);
        if (folder) {
          this.scheduleFolderHoverExpand(folder);
        }
      }
    }
    if (inList) {
      this.dragWindowY = pointer.y;
      return this.resolveRecordDropTarget(pointer.y);
    }
    this.clearRecordDropTarget();
    return this.treeTargetAllowed ? treeTarget : undefined;
  }

  private finishMouseDrag(event: GestureEvent): void {
    if (!this.pointer.active || this.pointer.touch.armed) {
      return;
    }
    this.pointer.update(event);
    this.commitDrop(this.resolvePointerTarget());
  }

  private updateRecordDrag(event: DragEvent): void {
    if (this.treeDropFolderId.length > 0 || this.folderHoverExpandTimer >= 0) {
      this.treeDropFolderId = '';
      this.cancelFolderHoverExpand();
    }
    this.dragWindowY = event.getWindowY();
    this.reportDropTarget(event, this.resolveRecordDropTarget(this.dragWindowY) !== undefined);
  }

  private reportDropTarget(event: DragEvent, allowed: boolean): void {
    event.dragBehavior = DragBehavior.MOVE;
    event.setResult(allowed ? DragResult.DROP_ENABLED : DragResult.DROP_DISABLED);
  }

  private resolveRecordDropTarget(windowY: number): BookmarkWorkspaceDropTarget | undefined {
    if (this.recordDrag === undefined) {
      return undefined;
    }
    const scrollY = this.recordScroller.offset()?.yOffset ?? 0;
    const target = this.recordDrag.resolveTarget(windowY - this.pointer.records.top + scrollY,
      BOOKMARK_WORKSPACE_ROW_HEIGHT, MANAGEMENT_LARGE_SCREEN_ROW_GAP);
    this.recordDropFolderId = target?.placement === 'inside' ? target.anchorId : '';
    const boundary = this.recordDrag.insertionIndex;
    this.gapUpperId = boundary > 0 ? this.snapshot.rows[boundary - 1]?.id ?? '' : '';
    this.gapLowerId = boundary >= 0 ? this.snapshot.rows[boundary]?.id ?? '' : '';
    const last = this.pointer.records.height - BOOKMARK_INSERTION_MARKER_HEIGHT + 3;
    this.dropIndicatorTop = boundary < 0 ? -1 :
      Math.max(0, Math.min(last, this.recordDrag.indicatorTop - scrollY));
    return target;
  }

  private finishRecordDrag(event: DragEvent, target: BookmarkWorkspaceDropTarget | undefined): void {
    if (this.pointer.active) {
      event.setResult(DragResult.DRAG_CANCELED);
      return;
    }
    event.setResult(this.recordDrag && target ? DragResult.DRAG_SUCCESSFUL : DragResult.DRAG_CANCELED);
    this.commitDrop(target);
  }

  private commitDrop(target: BookmarkWorkspaceDropTarget | undefined): void {
    const drag = this.recordDrag;
    const folderId = this.pointer.active && this.pointer.fromTree ? this.pointer.sourceId : '';
    this.cancelRecordDrag();
    if (!target || (!drag && !folderId)) {
      return;
    }
    const revision = this.sessionBindingRevision;
    const result = drag ? this.coordinator.dropSelection(drag.nodeIds, target) :
      this.coordinator.dropFolder(folderId, target);
    this.snapshot = this.coordinator.getSnapshot();
    void result.then((snapshot: BookmarkWorkspaceSnapshot): void => {
      if (revision === this.sessionBindingRevision) {
        this.snapshot = snapshot;
      }
    });
  }

  private clearRecordDropTarget(): void {
    this.dragWindowY = undefined;
    this.dropIndicatorTop = -1;
    this.gapUpperId = '';
    this.gapLowerId = '';
    this.recordDropFolderId = '';
  }

  private cancelRecordDrag(): void {
    this.pointer.clear();
    this.previewPosition = undefined;
    this.previewRecord = undefined;
    this.treeIndicatorTop = -1;
    this.lastTreeTarget = undefined;
    this.treeTargetAllowed = false;
    this.cancelFolderHoverExpand();
    this.clearRecordDropTarget();
    this.treeDropFolderId = '';
    this.recordDrag = undefined;
    this.draggingTitle = '';
  }

  private async importBookmarkHtml(): Promise<void> {
    if (this.transferBusy) {
      return;
    }
    this.transferBusy = true;
    const result = await this.transferService.importHtml(this.getPickerContext());
    if (result.completed) {
      this.snapshot = await this.coordinator.refresh();
    }
    this.transferBusy = false;
    this.presentTransferResult(result);
  }

  private async exportBookmarkHtml(): Promise<void> {
    if (this.transferBusy) {
      return;
    }
    this.transferBusy = true;
    const result = await this.transferService.exportHtml(this.getPickerContext());
    this.transferBusy = false;
    this.presentTransferResult(result);
  }

  private getPickerContext(): common.UIAbilityContext {
    return this.getUIContext().getHostContext() as common.UIAbilityContext;
  }

  private buildBookmarkManagementBoundary(): BookmarkManagementBoundary {
    return new BookmarkManagementBoundary(
      this.privateMode ? 'session_ephemeral' : 'profile_persistent',
      this.privateMode ? 'private' : 'regular'
    );
  }

  private presentTransferResult(result: BookmarkHtmlTransferApplicationResult): void {
    if (result.cancelled) {
      return;
    }
    this.showMessageDialog(result.title, result.message);
  }

  private showMessageDialog(title: ResourceStr, message: ResourceStr): void {
    showCenteredAlertDialog({
      title: title,
      message: message,
      autoCancel: true,
      confirm: {
        value: $r('app.string.settings_pro_got_it'),
        action: (): void => {}
      }
    });
  }

  private stringifyError(error: Error): string {
    return error.message.length > 0 ? error.message : JSON.stringify(error);
  }

  private scheduleFolderHoverExpand(folder: BookmarkWorkspaceFolderRow): void {
    this.cancelFolderHoverExpand();
    if (!folder.hasChildren || folder.expanded || !this.isDragging()) {
      return;
    }
    this.folderHoverExpandTargetId = folder.id;
    this.folderHoverExpandTimer = setTimeout((): void => {
      const targetId = this.folderHoverExpandTargetId;
      this.folderHoverExpandTimer = -1;
      this.folderHoverExpandTargetId = '';
      if (targetId.length > 0) {
        this.snapshot = this.coordinator.toggleFolder(targetId);
      }
    }, 1000);
  }

  private cancelFolderHoverExpand(): void {
    if (this.folderHoverExpandTimer >= 0) {
      clearTimeout(this.folderHoverExpandTimer);
    }
    this.folderHoverExpandTimer = -1;
    this.folderHoverExpandTargetId = '';
  }

  private handleRouteUrlChanged(): void {
    if (this.routeUrl.trim().length <= 0 || this.snapshot.loading) {
      return;
    }
    this.cancelRoutePublish();
    if (this.routeUrl !== this.snapshot.routeUrl) {
      this.cancelRecordDrag();
    }
    this.snapshot = this.coordinator.applyRoute(this.routeUrl);
  }

  private scheduleRoutePublish(): void {
    this.cancelRoutePublish();
    this.routePublishTimer = setTimeout((): void => {
      this.routePublishTimer = -1;
      this.publishRouteNow();
    }, BOOKMARK_WORKSPACE_ROUTE_DEBOUNCE_MS);
  }

  private cancelRoutePublish(): void {
    if (this.routePublishTimer < 0) {
      return;
    }
    clearTimeout(this.routePublishTimer);
    this.routePublishTimer = -1;
  }

  private publishRouteNow(): void {
    this.cancelRoutePublish();
    const nextRoute = this.snapshot.routeUrl.trim();
    if (nextRoute.length > 0 && nextRoute !== this.routeUrl.trim()) {
      this.onRouteChange(nextRoute);
    }
  }

  private shouldShowFullSearch(): boolean {
    return this.viewportWidth >= BOOKMARK_WORKSPACE_COMPACT_SEARCH_BREAKPOINT ||
      this.compactSearchVisible || this.snapshot.query.length > 0;
  }

  private enterSelectionMode(): void {
    if (!this.hasSelectableRows() || this.snapshot.busy) {
      return;
    }
    this.selectionMode = true;
    this.snapshot = this.coordinator.clearNodeSelection();
  }

  private exitSelectionMode(): void {
    this.selectionMode = false;
    this.snapshot = this.coordinator.clearNodeSelection();
  }

  private hasSelectableRows(): boolean {
    return this.snapshot.rows.some((node: BookmarkNode): boolean => !isBookmarkRootNodeId(node.id));
  }

  private resolveWorkspaceTitle(): ResourceStr {
    if (this.selectionMode) {
      return $r('app.string.bookmark_selected', this.snapshot.selectedNodeIds.length);
    }
    if (this.snapshot.query.length > 0) {
      return $r('app.string.settings_search_results');
    }
    return this.snapshot.currentFolderTitle.length > 0 ? resolveBookmarkNodeDisplayTitle(this.snapshot.currentFolderId, this.snapshot.currentFolderTitle) : $r('app.string.app_shortcut_bookmarks');
  }

  private resolveWorkspaceBadge(): ResourceStr {
    if (this.selectionMode) {
      return '';
    }
    if (this.privateMode) {
      return $r('app.string.settings_private_badge');
    }
    return $r('app.string.bookmark_item_count', this.snapshot.rows.length);
  }

  private focusSearchInput(): void {
    this.compactSearchVisible = true;
    setTimeout((): void => {
      focusControl.requestFocus(BOOKMARK_WORKSPACE_SEARCH_FOCUS_KEY);
    }, 0);
  }

  private handleWorkspaceKeyEvent(event: KeyEvent): boolean {
    const isDown = event.type === KeyType.Down;
    const isUp = event.type === KeyType.Up;
    if (event.keyCode === KeyCode.KEYCODE_SHIFT_LEFT || event.keyCode === KeyCode.KEYCODE_SHIFT_RIGHT) {
      this.shiftPressed = isDown ? true : (isUp ? false : this.shiftPressed);
      return false;
    }
    if (event.keyCode === KeyCode.KEYCODE_CTRL_LEFT || event.keyCode === KeyCode.KEYCODE_CTRL_RIGHT) {
      this.controlPressed = isDown ? true : (isUp ? false : this.controlPressed);
      return false;
    }
    if (!isDown) {
      return false;
    }
    if (this.isDragging() || this.pointer.touch.armed) {
      if (event.keyCode === KeyCode.KEYCODE_ESCAPE) {
        this.cancelRecordDrag();
        return true;
      }
      return false;
    }
    if (event.keyCode === KeyCode.KEYCODE_DEL) {
      this.confirmDeleteSelection();
      return this.snapshot.selectedNodeIds.length > 0;
    }
    if (event.keyCode === KeyCode.KEYCODE_ESCAPE) {
      if (this.selectionMode) {
        this.exitSelectionMode();
        return true;
      }
      this.snapshot = this.coordinator.clearNodeSelection();
      return true;
    }
    if (event.keyCode === KeyCode.KEYCODE_ENTER || event.keyCode === KeyCode.KEYCODE_NUMPAD_ENTER ||
      event.keyCode === KeyCode.KEYCODE_DPAD_CENTER) {
      this.openSelectedNode();
      return this.snapshot.selectedNodeIds.length > 0;
    }
    return false;
  }

  private openSelectedNode(): void {
    const node = this.coordinator.findNode(this.snapshot.selectedNodeId);
    if (node !== undefined) {
      this.openNode(node, false);
    }
  }

  private beginEditingSelectedNode(): void {
    if (this.snapshot.selectedNodeIds.length !== 1) {
      return;
    }
    const node = this.coordinator.findNode(this.snapshot.selectedNodeIds[0]);
    if (node !== undefined && !isBookmarkRootNodeId(node.id)) {
      this.beginEditingNode(node);
    }
  }

  private confirmDeleteSelection(): void {
    const selectedCount = this.snapshot.selectedNodeIds.length;
    if (selectedCount <= 0) {
      return;
    }
    showCenteredAlertDialog({
      title: selectedCount > 1 ? $r('app.string.bookmark_delete_selected_title') : $r('app.string.bookmark_delete_item_title'),
      message: selectedCount > 1
        ? $r('app.string.bookmark_delete_selected_confirm', selectedCount)
        : $r('app.string.bookmark_delete_selected_generic'),
      autoCancel: true,
      primaryButton: {
        value: $r('app.string.settings_account_cancel'),
        action: (): void => {}
      },
      secondaryButton: {
        value: $r('app.string.settings_delete'),
        fontColor: $r('app.color.permission_blocked'),
        action: (): void => {
          void this.deleteSelectedNodes();
        }
      }
    });
  }

  private resolveFolderBackground(folderId: string): ResourceColor {
    if (this.snapshot.currentFolderId === folderId || this.hoveredFolderId === folderId) {
      return this.storedPressedBackgroundColor;
    }
    return $r('sys.color.ohos_id_color_background_transparent');
  }

  private resolveRecordBackground(nodeId: string): ResourceColor {
    if (this.snapshot.selectedNodeIds.includes(nodeId)) {
      return this.storedPressedBackgroundColor;
    }
    if (this.hoveredNodeId === nodeId) {
      return this.storedControlBackgroundColor;
    }
    return $r('sys.color.ohos_id_color_background_transparent');
  }

  private resolveBookmarkFallback(node: BookmarkNode): string {
    const title = node.title.trim();
    return title.length > 0 ? title.substring(0, 1).toUpperCase() : resolveAppResourceText($r('app.string.bookmark_fallback_glyph'));
  }
}
