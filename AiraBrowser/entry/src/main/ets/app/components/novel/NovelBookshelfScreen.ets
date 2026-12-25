import { common } from '@kit.AbilityKit';
import { showCenteredAlertDialog } from '../common/CenteredDialogSurface';
import router from '@ohos.router';
import {
  BROWSER_THEME_STORAGE_CONTROL_BACKGROUND_KEY,
  BROWSER_THEME_STORAGE_DIVIDER_KEY,
  BROWSER_THEME_STORAGE_PAGE_BACKGROUND_KEY,
  BROWSER_THEME_STORAGE_RESOLVED_MODE_KEY,
  BROWSER_THEME_STORAGE_TEXT_PRIMARY_KEY,
  BROWSER_THEME_STORAGE_TEXT_SECONDARY_KEY
} from '../../../core/theme/BrowserThemeStorageKeys';
import {
  NovelBookshelfController,
  NovelBookshelfRemovalResult
} from '../../../features/novel/NovelBookshelfController';
import {
  NovelBookshelfBook,
  NovelBookshelfCategory,
  NovelBookshelfState
} from '../../../features/novel/NovelLibraryModels';
import {
  NovelBookshelfLayoutMode,
  NovelBookshelfLayoutState,
  NovelBookshelfLayoutViewModel
} from '../../../features/novel/NovelBookshelfLayoutViewModel';
import { resolveAppResourceText } from '../../../core/resources/AppResourceText';
import { AiraIcon } from '../common/AiraIcon';
import {
  BrowserDesktopContextMenu,
  BrowserDesktopContextMenuItem,
  buildBrowserDesktopMenuOptions
} from '../browser/BrowserDesktopContextMenu';
import { AppEmptyState } from '../common/AppEmptyState';
import { ManagementHdsScaffold } from '../common/ManagementHdsScaffold';
import {
  ManagementLargeScreenNavItem,
  ManagementLargeScreenNavSection,
  ManagementLargeScreenShell
} from '../common/ManagementLargeScreenShell';
import {
  createFloatingGlassMaterialIfAvailable,
  resolveFloatingGlassMaterialBackgroundColor,
  resolveFloatingGlassMaterialTintForMode,
  systemMaterialModifier
} from '../common/FloatingGlassMaterialTokens';
import { DEFAULT_THEME_PALETTE } from '../../../features/theme/palettes/DefaultThemePalette';
import { NovelBookCover } from './NovelBookCover';
import { FloatingGlassMaterialSurface } from '../common/FloatingGlassMaterialSurface';
import { SegmentedTabOption, SegmentedTabs } from '../common/SegmentedTabs';
import {
  BrowserClipboardCopyResult,
  BrowserClipboardService
} from '../../../services/share/BrowserClipboardService';
import { WebPageShareService } from '../../../services/share/WebPageShareService';
import { BROWSER_WINDOW_SAFE_TOP_INSET_STORAGE_KEY } from '../../../core/browser/BrowserWindowAvoidAreaCoordinator';
import { browserSheetHeaderBlurModifier, resolveBrowserSheetHeaderBlurRadius } from '../browser/BrowserModalBottomSheet';

const NOVEL_BOOKSHELF_BOTTOM_PADDING: number = 32;
const NOVEL_BOOKSHELF_CONTEXT_MENU_DISMISS_DELAY_MS: number = 120;
const NOVEL_BOOKSHELF_HEADER_TOP_INSET: number = 8;
const NOVEL_BOOKSHELF_HEADER_HEIGHT: number = 40;
const NOVEL_BOOKSHELF_HEADER_TO_TABS_GAP: number = 12;
const NOVEL_BOOKSHELF_TABS_HEIGHT: number = 36;
const NOVEL_BOOKSHELF_TABS_TO_CONTENT_GAP: number = 16;
const NOVEL_BOOKSHELF_CATEGORY_OPTIONS: SegmentedTabOption[] = [
  { id: 'novel', title: $r('app.string.bookshelf_novels') },
  { id: 'comic', title: $r('app.string.bookshelf_comics') }
];

type NovelBookshelfDesktopView = 'all' | 'novel' | 'comic' | 'recent';

@Component
export struct NovelBookshelfScreen {
  @StorageProp(BROWSER_THEME_STORAGE_CONTROL_BACKGROUND_KEY)
  private storedControlBackgroundColor: string = DEFAULT_THEME_PALETTE.light.controlBackground;
  @StorageProp(BROWSER_THEME_STORAGE_DIVIDER_KEY)
  private storedDividerColor: string = DEFAULT_THEME_PALETTE.light.divider;
  @StorageProp(BROWSER_THEME_STORAGE_PAGE_BACKGROUND_KEY)
  private storedPageBackgroundColor: string = DEFAULT_THEME_PALETTE.light.pageBackground;
  @StorageProp(BROWSER_THEME_STORAGE_RESOLVED_MODE_KEY)
  private storedResolvedThemeMode: string = 'light';
  @StorageProp(BROWSER_THEME_STORAGE_TEXT_PRIMARY_KEY)
  private storedPrimaryTextColor: string = DEFAULT_THEME_PALETTE.light.textPrimary;
  @StorageProp(BROWSER_THEME_STORAGE_TEXT_SECONDARY_KEY)
  private storedSecondaryTextColor: string = DEFAULT_THEME_PALETTE.light.textSecondary;
  @State private state: NovelBookshelfState = new NovelBookshelfController().createLoadingState();
  @State private selectedCategory: NovelBookshelfCategory = 'novel';
  @State private contextMenuBookId: string = '';
  @State private listRenderVersion: number = 0;
  @State private contentWidth: number = 390;
  @LocalStorageProp(BROWSER_WINDOW_SAFE_TOP_INSET_STORAGE_KEY) private topSafeInsetVp: number = 0;
  private readonly controller: NovelBookshelfController = new NovelBookshelfController();
  private readonly layoutViewModel: NovelBookshelfLayoutViewModel = new NovelBookshelfLayoutViewModel();
  private readonly clipboardService: BrowserClipboardService = new BrowserClipboardService();
  private readonly shareService: WebPageShareService = new WebPageShareService();
  private readonly gridScroller: Scroller = new Scroller();
  @State private headerBlurRadius: number = 0;
  @Prop presentationMode: 'page' | 'native_tab' = 'page';
  @Prop persistentAccessAllowed: boolean = false;
  @Prop layoutMode: NovelBookshelfLayoutMode = 'phone';
  @State private desktopView: NovelBookshelfDesktopView = 'all';
  @State private desktopQuery: string = '';
  @State private desktopBooks: NovelBookshelfBook[] = [];
  @State private desktopContentRevision: number = 0;
  onOpenBook: (book: NovelBookshelfBook) => void = (_book: NovelBookshelfBook): void => {};
  onOpenOriginalPage: (book: NovelBookshelfBook) => void = (_book: NovelBookshelfBook): void => {};

  aboutToAppear(): void {
    this.refresh();
  }

  build() {
    if (this.presentationMode === 'native_tab') {
      this.buildDesktopWorkspace()
    } else {
      this.buildPhonePage()
    }
  }

  @Builder
  private buildPhonePage() {
    Column() {
      ManagementHdsScaffold({
        title: $r('app.string.bookshelf_title'),
        backIconKind: 'back',
        pageBackground: this.storedPageBackgroundColor,
        primaryTextColor: this.storedPrimaryTextColor,
        dividerColor: this.storedDividerColor,
        immersiveContent: true,
        topSafeInsetVpOverride: this.topSafeInsetVp,
        scrollers: [this.gridScroller],
        onBack: (): void => {
          router.back();
        }
      }) {
        if (!this.persistentAccessAllowed) {
          this.buildStatus($r('app.string.bookshelf_private_unavailable'), '')
        } else if (this.state.loading) {
          this.buildStatus($r('app.string.bookshelf_loading'), '')
        } else if (this.hasUserMessage(this.state.errorMessage)) {
          this.buildStatus($r('app.string.bookshelf_unavailable'), this.state.errorMessage)
        } else if (this.state.novels.length === 0 && this.state.comics.length === 0) {
          this.buildStatus($r('app.string.bookshelf_empty'), '')
        } else {
          this.buildBookContent()
        }
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.storedPageBackgroundColor)
    .expandSafeArea(
      [SafeAreaType.SYSTEM, SafeAreaType.CUTOUT],
      [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM]
    )
  }

  @Builder
  private buildDesktopWorkspace() {
    ManagementLargeScreenShell({
      title: $r('app.string.bookshelf_title'),
      badge: this.resolveDesktopBadge(),
      searchPlaceholder: $r('app.string.bookshelf_search_placeholder'),
      searchQuery: this.desktopQuery,
      contentRevision: this.desktopContentRevision,
      limitContentWidth: false,
      onSearchChange: (value: string): void => {
        this.setDesktopQuery(value);
      },
      sidebar: (): void => {
        this.buildDesktopSidebar()
      },
      content: (): void => {
        this.buildDesktopContent()
      }
    })
  }

  @Builder
  private buildDesktopSidebar() {
    ManagementLargeScreenNavSection({ title: $r('app.string.bookshelf_section') })
    ManagementLargeScreenNavItem({
      title: $r('app.string.bookshelf_all'),
      count: `${this.state.novels.length + this.state.comics.length}`,
      selected: this.desktopView === 'all',
      iconId: 'browser.toolbar.bookshelf',
      onSelect: (): void => {
        this.setDesktopView('all');
      }
    })
    ManagementLargeScreenNavItem({
      title: $r('app.string.bookshelf_novels'),
      count: `${this.state.novels.length}`,
      selected: this.desktopView === 'novel',
      iconId: 'browser.toolbar.reader',
      onSelect: (): void => {
        this.setDesktopView('novel');
      }
    })
    ManagementLargeScreenNavItem({
      title: $r('app.string.bookshelf_comics'),
      count: `${this.state.comics.length}`,
      selected: this.desktopView === 'comic',
      iconId: 'browser.toolbar.reader',
      onSelect: (): void => {
        this.setDesktopView('comic');
      }
    })
    ManagementLargeScreenNavItem({
      title: $r('app.string.bookshelf_recent'),
      count: `${this.state.novels.length + this.state.comics.length}`,
      selected: this.desktopView === 'recent',
      iconId: 'browser.shortcut.history',
      onSelect: (): void => {
        this.setDesktopView('recent');
      }
    })
  }

  @Builder
  private buildDesktopContent() {
    Column() {
      if (!this.persistentAccessAllowed) {
        this.buildStatus($r('app.string.bookshelf_private_unavailable'), '')
      } else if (this.state.loading) {
        this.buildStatus($r('app.string.bookshelf_loading'), '')
      } else if (this.hasUserMessage(this.state.errorMessage)) {
        this.buildStatus($r('app.string.bookshelf_unavailable'), this.state.errorMessage)
      } else if (this.desktopBooks.length === 0) {
        this.buildStatus(this.desktopQuery.trim().length > 0 ?
          $r('app.string.bookshelf_no_match') : $r('app.string.bookshelf_empty'), '')
      } else {
        this.buildDesktopBookGrid()
      }
    }
    .width('100%')
    .height('100%')
    .onAreaChange((_oldArea: Area, newArea: Area): void => {
      const nextWidth = Math.max(1, Math.round(this.parseAreaDimension(newArea.width)));
      if (nextWidth !== this.contentWidth) {
        this.contentWidth = nextWidth;
      }
    })
  }

  @Builder
  private buildStatus(title: ResourceStr, message: ResourceStr) {
    AppEmptyState({
      airaIconId: 'browser.toolbar.reader',
      title: title,
      message: message,
      fillHeight: true
    })
  }

  @Builder
  private buildBookContent() {
    Row() {
      Stack({ alignContent: Alignment.TopStart }) {
        if (this.selectedCategory === 'comic') {
          if (this.state.comics.length === 0) {
            this.buildCategoryStatus($r('app.string.bookshelf_empty_comics'))
          } else {
            this.buildBookGrid(this.state.comics)
          }
        } else {
          if (this.state.novels.length === 0) {
            this.buildCategoryStatus($r('app.string.bookshelf_empty_novels'))
          } else {
            this.buildBookGrid(this.state.novels)
          }
        }

        Row() {
          Column() {
            this.buildCategoryTabs()
          }
          .width('100%')
          .constraintSize({ maxWidth: this.resolveCategoryControlMaxWidth() })
        }
        .width('100%')
        .height(NOVEL_BOOKSHELF_TABS_HEIGHT)
        .padding({
          left: this.resolveLayoutState().horizontalPadding,
          right: this.resolveLayoutState().horizontalPadding
        })
        .position({ x: 0, y: this.resolveTabsTopInset() })
        .justifyContent(FlexAlign.Center)
        .zIndex(2)
      }
      .width('100%')
      .height('100%')
      .constraintSize({ maxWidth: this.resolveContentMaxWidth() })
      .onAreaChange((_oldArea: Area, newArea: Area): void => {
        const nextWidth = Math.max(1, Math.round(this.parseAreaDimension(newArea.width)));
        if (nextWidth !== this.contentWidth) {
          this.contentWidth = nextWidth;
        }
      })
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .alignItems(VerticalAlign.Top)
  }

  @Builder
  private buildCategoryTabs() {
    FloatingGlassMaterialSurface({
      surfaceWidth: '100%',
      surfaceHeight: NOVEL_BOOKSHELF_TABS_HEIGHT,
      surfaceRadius: NOVEL_BOOKSHELF_TABS_HEIGHT / 2,
      tintColor: resolveFloatingGlassMaterialTintForMode(this.storedResolvedThemeMode),
      fallbackColor: this.storedControlBackgroundColor,
      controlsAboveGlass: true,
      materialEnabled: true
    }) {
      SegmentedTabs({
        options: NOVEL_BOOKSHELF_CATEGORY_OPTIONS,
        selectedId: this.selectedCategory,
        barHeight: NOVEL_BOOKSHELF_TABS_HEIGHT,
        itemHeight: NOVEL_BOOKSHELF_TABS_HEIGHT - 6,
        fontSize: 14,
        barPadding: 3,
        onSelect: (id: string): void => {
          this.selectedCategory = id === 'comic' ? 'comic' : 'novel';
        }
      })
        .width('100%')
        .height(NOVEL_BOOKSHELF_TABS_HEIGHT)
    }
  }

  @Builder
  private buildCategoryStatus(title: ResourceStr) {
    Column() {
      AppEmptyState({
        airaIconId: 'browser.toolbar.reader',
        title: title,
        message: '',
        fillHeight: true
      })
    }
    .width('100%')
    .height('100%')
    .padding({ top: this.resolveGridContentTopInset() })
  }

  @Builder
  private buildDesktopBookGrid() {
    Grid(this.gridScroller) {
      ForEach(this.desktopBooks, (book: NovelBookshelfBook) => {
        this.buildBookGridItem(book)
      }, (book: NovelBookshelfBook): string => `${this.desktopView}:${book.id}:${this.desktopContentRevision}`)
    }
    .width('100%')
    .height('100%')
    .columnsTemplate(this.resolveLayoutState().columnsTemplate)
    .columnsGap(this.resolveLayoutState().columnGap)
    .rowsGap(this.resolveLayoutState().rowGap)
    .padding({
      left: this.resolveLayoutState().horizontalPadding,
      right: this.resolveLayoutState().horizontalPadding,
      top: this.resolveGridContentTopInset(),
      bottom: NOVEL_BOOKSHELF_BOTTOM_PADDING
    })
    .attributeModifier(browserSheetHeaderBlurModifier(this.resolveTopBlurRadius()))
    .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true })
    .scrollBar(BarState.Auto)
    .onDidScroll(() => {
      this.noteGridScroll();
    })
  }

  @Builder
  private buildBookGrid(books: NovelBookshelfBook[]) {
    Grid(this.gridScroller) {
      ForEach(books, (book: NovelBookshelfBook) => {
        this.buildBookGridItem(book)
      }, (book: NovelBookshelfBook): string => `${book.id}:${this.listRenderVersion}`)
    }
    .width('100%')
    .height('100%')
    .columnsTemplate(this.resolveLayoutState().columnsTemplate)
    .columnsGap(this.resolveLayoutState().columnGap)
    .rowsGap(this.resolveLayoutState().rowGap)
    .padding({
      left: this.resolveLayoutState().horizontalPadding,
      right: this.resolveLayoutState().horizontalPadding,
      top: this.resolveGridContentTopInset(),
      bottom: NOVEL_BOOKSHELF_BOTTOM_PADDING
    })
    .attributeModifier(browserSheetHeaderBlurModifier(this.resolveTopBlurRadius()))
    .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true })
    .scrollBar(BarState.Auto)
    .onDidScroll(() => {
      this.noteGridScroll();
    })
    .expandSafeArea(
      this.presentationMode === 'native_tab' ? [] : [SafeAreaType.SYSTEM, SafeAreaType.CUTOUT],
      this.presentationMode === 'native_tab' ? [] : [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM]
    )
  }

  @Builder
  private buildBookGridItem(book: NovelBookshelfBook) {
    GridItem() {
      if (this.layoutMode === 'large_screen') {
        this.buildDesktopBookButton(book)
      } else {
        this.buildPhoneBookButton(book)
      }
    }
  }

  @Builder
  private buildBookCardContent(book: NovelBookshelfBook) {
    Column({ space: 9 }) {
      Stack() {
        NovelBookCover({
          coverUrl: book.coverUrl,
          detailUrl: book.detailUrl,
          persistentlyCached: true,
          title: book.title,
          coverBackgroundColor: this.storedControlBackgroundColor,
          fallbackPrimaryTextColor: this.storedPrimaryTextColor,
          fallbackSecondaryTextColor: this.storedSecondaryTextColor,
          fallbackDividerColor: this.storedDividerColor
        })
      }
      .width('100%')
      .aspectRatio(0.72)
      Text(book.title)
        .width('100%')
        .fontSize(15)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.storedPrimaryTextColor)
        .textAlign(TextAlign.Start)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  private buildDesktopBookButton(book: NovelBookshelfBook) {
    Column() {
      Button({ type: ButtonType.Normal }) {
        this.buildBookCardContent(book)
      }
      .width('100%')
      .padding(0)
      .backgroundColor(Color.Transparent)
      .stateEffect(false)
      .accessibilityText($r('app.string.bookshelf_open_book', book.title))
      .gesture(
        GestureGroup(
          GestureMode.Exclusive,
          LongPressGesture({ fingers: 1, repeat: false, duration: 450 })
            .onAction((): void => {
              this.contextMenuBookId = book.id;
            }),
          TapGesture()
            .onAction((): void => {
              this.onOpenBook(book);
            })
        )
      )
      .bindContextMenu(this.contextMenuBookId === book.id, this.buildDesktopBookContextMenu(book),
        buildBrowserDesktopMenuOptions({
          onDisappear: (): void => {
            if (this.contextMenuBookId === book.id) {
              this.contextMenuBookId = '';
            }
          }
        }))
    }
    .width('100%')
    .bindContextMenu(this.buildDesktopBookContextMenu(book), ResponseType.RightClick, buildBrowserDesktopMenuOptions())
  }

  @Builder
  private buildPhoneBookButton(book: NovelBookshelfBook) {
    Button({ type: ButtonType.Normal }) {
      this.buildBookCardContent(book)
    }
    .width('100%')
    .padding(0)
    .backgroundColor(Color.Transparent)
    .stateEffect(true)
    .accessibilityText($r('app.string.bookshelf_open_book', book.title))
    .gesture(
      GestureGroup(
        GestureMode.Exclusive,
        LongPressGesture({ fingers: 1, repeat: false, duration: 450 })
          .onAction((): void => {
            this.contextMenuBookId = book.id;
          }),
        TapGesture()
          .onAction((): void => {
            this.onOpenBook(book);
          })
      )
    )
    .bindContextMenu(this.contextMenuBookId === book.id, this.buildBookContextMenu(book), {
      preview: this.buildBookContextPreview(book),
      previewBorderRadius: 8,
      onDisappear: (): void => {
        this.contextMenuBookId = '';
      }
    })
  }

  @Builder
  private buildDesktopBookContextMenu(book: NovelBookshelfBook) {
    BrowserDesktopContextMenu() {
      MenuItemGroup() {
        BrowserDesktopContextMenuItem({
          label: $r('app.string.bookshelf_open_original'),
          onAction: (): void => {
            this.runAfterContextMenuDismiss((): void => {
              this.onOpenOriginalPage(book);
            });
          }
        })
        BrowserDesktopContextMenuItem({
          label: $r('app.string.bookshelf_share'),
          onAction: (): void => {
            this.runAfterContextMenuDismiss((): void => {
              this.shareBook(book);
            });
          }
        })
        BrowserDesktopContextMenuItem({
          label: $r('app.string.bookshelf_copy_link'),
          onAction: (): void => {
            this.runAfterContextMenuDismiss((): void => {
              this.copyBookLink(book);
            });
          }
        })
      }
      MenuItemGroup() {
        BrowserDesktopContextMenuItem({
          label: $r('app.string.bookshelf_remove'),
          onAction: (): void => {
            this.runAfterContextMenuDismiss((): void => {
              this.confirmRemoveBook(book);
            });
          }
        })
      }
    }
  }

  private resolveTabsTopInset(): number {
    return Math.max(0, Math.ceil(this.topSafeInsetVp)) + NOVEL_BOOKSHELF_HEADER_TOP_INSET +
      NOVEL_BOOKSHELF_HEADER_HEIGHT + NOVEL_BOOKSHELF_HEADER_TO_TABS_GAP;
  }

  private resolveGridContentTopInset(): number {
    if (this.presentationMode === 'native_tab') {
      return 16;
    }
    return this.resolveTabsTopInset() + NOVEL_BOOKSHELF_TABS_HEIGHT + NOVEL_BOOKSHELF_TABS_TO_CONTENT_GAP;
  }

  private resolveTopBlurRadius(): number {
    return this.presentationMode === 'native_tab' ? 0 : this.headerBlurRadius;
  }

  private noteGridScroll(): void {
    this.headerBlurRadius = resolveBrowserSheetHeaderBlurRadius(this.gridScroller.currentOffset().yOffset);
  }

  private setDesktopView(view: NovelBookshelfDesktopView): void {
    if (this.desktopView === view) {
      return;
    }
    this.desktopView = view;
    this.publishDesktopBooks();
    this.gridScroller.scrollTo({ xOffset: 0, yOffset: 0, animation: false });
  }

  private setDesktopQuery(query: string): void {
    if (this.desktopQuery === query) {
      return;
    }
    this.desktopQuery = query;
    this.publishDesktopBooks();
  }

  private applyBookshelfState(state: NovelBookshelfState): void {
    this.state = state;
    this.publishDesktopBooks();
  }

  private publishDesktopBooks(): void {
    this.desktopBooks = this.resolveDesktopBooks().slice();
    this.desktopContentRevision += 1;
  }

  private resolveDesktopBooks(): NovelBookshelfBook[] {
    let books: NovelBookshelfBook[] = [];
    if (this.desktopView === 'novel') {
      books = this.state.novels;
    } else if (this.desktopView === 'comic') {
      books = this.state.comics;
    } else if (this.desktopView === 'recent') {
      books = this.state.novels.concat(this.state.comics);
      books.sort((left: NovelBookshelfBook, right: NovelBookshelfBook): number => right.updatedAt - left.updatedAt);
    } else {
      books = this.state.novels.concat(this.state.comics);
    }
    const query = this.desktopQuery.trim().toLowerCase();
    if (query.length === 0) {
      return books;
    }
    return books.filter((book: NovelBookshelfBook): boolean => {
      return book.title.toLowerCase().includes(query) ||
        book.author.toLowerCase().includes(query) ||
        book.sourceHost.toLowerCase().includes(query);
    });
  }

  private resolveDesktopBadge(): ResourceStr {
    if (!this.persistentAccessAllowed || this.state.loading) {
      return '';
    }
    const count: number = this.resolveDesktopBooks().length;
    return $r('app.plural.bookshelf_book_count', count, count);
  }

  private hasUserMessage(message: ResourceStr): boolean {
    return typeof message !== 'string' || message.length > 0;
  }

  private resolveLayoutState(): NovelBookshelfLayoutState {
    return this.layoutViewModel.buildState({
      layoutMode: this.layoutMode,
      contentWidth: this.contentWidth
    });
  }

  private resolveContentMaxWidth(): Length {
    const maxWidth = this.resolveLayoutState().contentMaxWidth;
    return maxWidth > 0 ? maxWidth : '100%';
  }

  private resolveCategoryControlMaxWidth(): Length {
    const maxWidth = this.resolveLayoutState().categoryControlMaxWidth;
    return maxWidth > 0 ? maxWidth : '100%';
  }

  private parseAreaDimension(value: Length): number {
    const parsed = Number.parseFloat(`${value}`);
    return Number.isFinite(parsed) ? parsed : 0;
  }

  @Builder
  private buildBookContextPreview(book: NovelBookshelfBook) {
    Column({ space: 9 }) {
      NovelBookCover({
        coverUrl: book.coverUrl,
        detailUrl: book.detailUrl,
        persistentlyCached: true,
        title: book.title,
        coverBackgroundColor: this.storedControlBackgroundColor,
        fallbackPrimaryTextColor: this.storedPrimaryTextColor,
        fallbackSecondaryTextColor: this.storedSecondaryTextColor,
        fallbackDividerColor: this.storedDividerColor
      })
      .width(128)
      .aspectRatio(0.72)

      Text(book.title)
        .width(128)
        .fontSize(15)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.storedPrimaryTextColor)
        .textAlign(TextAlign.Start)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .padding(8)
    .alignItems(HorizontalAlign.Start)
    .backgroundColor(this.storedPageBackgroundColor)
    .borderRadius(8)
  }

  @Builder
  private buildBookContextMenu(book: NovelBookshelfBook) {
    Menu() {
      MenuItem({ content: $r('app.string.bookshelf_open_original') })
        .onClick((): void => {
          this.runAfterContextMenuDismiss((): void => {
            this.onOpenOriginalPage(book);
          });
        })
      MenuItem({ content: $r('app.string.bookshelf_share') })
        .onClick((): void => {
          this.runAfterContextMenuDismiss((): void => {
            this.shareBook(book);
          });
        })
      MenuItem({ content: $r('app.string.bookshelf_copy_link') })
        .onClick((): void => {
          this.runAfterContextMenuDismiss((): void => {
            this.copyBookLink(book);
          });
        })
      MenuItem({ content: $r('app.string.bookshelf_remove') })
        .onClick((): void => {
          this.runAfterContextMenuDismiss((): void => {
            this.confirmRemoveBook(book);
          });
        })
    }
    .backgroundColor(resolveFloatingGlassMaterialBackgroundColor(
      $r('app.color.surface_floating_background')
    ))
    .attributeModifier(systemMaterialModifier(createFloatingGlassMaterialIfAvailable(
      resolveFloatingGlassMaterialTintForMode(this.storedResolvedThemeMode)
    )))
  }

  private runAfterContextMenuDismiss(action: () => void): void {
    this.contextMenuBookId = '';
    setTimeout((): void => {
      action();
    }, NOVEL_BOOKSHELF_CONTEXT_MENU_DISMISS_DELAY_MS);
  }

  private shareBook(book: NovelBookshelfBook): void {
    void this.shareService.shareWebPage(this.getAbilityContext(), {
      title: book.title,
      url: book.detailUrl
    }).catch((_error: Error): void => {
      this.showToast($r('app.string.bookshelf_share_failed'));
    });
  }

  private copyBookLink(book: NovelBookshelfBook): void {
    void this.clipboardService.copyText({
      value: book.detailUrl.trim(),
      emptyMessage: resolveAppResourceText($r('app.string.bookshelf_copy_empty')),
      successMessage: resolveAppResourceText($r('app.string.bookshelf_copy_done'))
    }).then((result: BrowserClipboardCopyResult): void => {
      this.showToast(result.message);
    });
  }

  private confirmRemoveBook(book: NovelBookshelfBook): void {
    showCenteredAlertDialog({
      title: $r('app.string.bookshelf_remove'),
      message: $r('app.string.bookshelf_remove_message', book.title),
      autoCancel: true,
      primaryButton: {
        value: $r('app.string.bookshelf_cancel'),
        action: (): void => {}
      },
      secondaryButton: {
        value: $r('app.string.bookshelf_remove_action'),
        fontColor: $r('app.color.permission_blocked'),
        action: (): void => {
          void this.removeBook(book);
        }
      }
    });
  }

  private async removeBook(book: NovelBookshelfBook): Promise<void> {
    const result: NovelBookshelfRemovalResult = await this.controller.removeFromBookshelf(book.detailUrl);
    if (!result.success) {
      this.showToast(result.message);
      return;
    }
    this.contextMenuBookId = '';
    this.listRenderVersion += 1;
    this.applyBookshelfState(result.state);
    this.showToast(result.message);
  }

  private getAbilityContext(): common.UIAbilityContext {
    return this.getUIContext().getHostContext() as common.UIAbilityContext;
  }

  private showToast(message: ResourceStr): void {
    try {
      this.getUIContext().getPromptAction().showToast({
        message: message,
        duration: 1500
      });
    } catch (_error) {
    }
  }

  private refresh(): void {
    if (!this.persistentAccessAllowed) {
      this.applyBookshelfState({
        loading: false,
        novels: [],
        comics: [],
        errorMessage: ''
      });
      return;
    }
    this.applyBookshelfState(this.controller.createLoadingState());
    void this.controller.load().then((state: NovelBookshelfState): void => {
      this.applyBookshelfState(state);
      this.reconcileSelectedCategory(state);
    });
  }

  private reconcileSelectedCategory(state: NovelBookshelfState): void {
    const selectedBooks: NovelBookshelfBook[] = this.selectedCategory === 'comic' ? state.comics : state.novels;
    if (selectedBooks.length > 0) {
      return;
    }
    this.selectedCategory = state.novels.length > 0 ? 'novel' : 'comic';
  }
}
