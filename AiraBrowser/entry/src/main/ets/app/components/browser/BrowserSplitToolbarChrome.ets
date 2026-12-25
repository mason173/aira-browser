import { resolveAppResourceText } from '../../../core/resources/AppResourceText';
import { inputMethod } from '@kit.IMEKit';
import {
  ExternalAppSearchPreferences,
  ExternalAppSearchTargetId,
  SearchEngineId,
  SearchEngineRecord,
  SearchSuggestion
} from '../../../common/models/BrowserModels';
import { SearchEngineIconResources } from '../search/SearchEngineIconResources';
import {
  DOCK_TOOLBAR_BOTTOM_BLOCK_VP,
  DOCK_TOOLBAR_NAV_ROW_VP,
  DOCK_TOOLBAR_PILL_ROW_GAP_VP,
  DOCK_TOOLBAR_PILL_ROW_TOP_GAP_VP,
  DOCK_TOOLBAR_PILL_ROW_VP,
  SPLIT_TOOLBAR_ADDRESS_BLOCK_VP,
  SPLIT_TOOLBAR_ADDRESS_HORIZONTAL_MARGIN_VP,
  SPLIT_TOOLBAR_BOTTOM_BAR_VP,
  SPLIT_TOOLBAR_PILL_ROW_VP,
  SPLIT_TOOLBAR_SCROLL_COLLAPSE_DURATION_MS,
  SPLIT_TOOLBAR_TOP_ROW_BOTTOM_GAP_VP
} from '../../../core/browser/BrowserToolbarChromeStylePolicy';
import { BrowserWebToolbarPalette } from '../../../core/browser/BrowserWebToolbarPalette';
import { BrowserAddressBarTabSwipeEvent } from '../../../core/browser/BrowserAddressBarTabSwipePolicy';
import {
  CENTERED_HOME_SEARCH_CHROME_FADE_MS,
  CENTERED_HOME_SEARCH_GEOMETRY_FOCUS_DELAY_MS,
  CENTERED_HOME_SEARCH_GEOMETRY_ID,
  CENTERED_HOME_SEARCH_GEOMETRY_OPEN_KEY
} from '../../../features/newtab/CenteredHomeShortcutLayoutPolicy';
import { BrowserSplitToolbarButtonPresentation } from '../../../core/browser/BrowserSplitToolbarCustomizationViewModel';
import { BrowserSearchAppearance, BrowserSplitToolbarSearchOpen } from '../../../core/search/BrowserSearchInvocationHostPolicy';
import { AiraRenderableIconId } from '../../../core/resources/GeneratedAiraIconCatalog';
import { AiraIcon } from '../common/AiraIcon';
import { BrowserBottomPanelWidthBreakpoint } from '../../../core/browser/BrowserBottomPanelResponsiveViewModel';
import {
  ExternalAppSearchService,
  ExternalAppSearchTarget
} from '../../../services/search/ExternalAppSearchService';
import { sharedExternalAppSearchPreferencesRepository } from '../../bootstrap/BrowserAppRuntime';
import {
  BrowserDockSearchSurface,
  DOCK_SEARCH_EDITOR_HEIGHT,
  DOCK_SEARCH_EDITOR_TOP_GAP,
  DOCK_SEARCH_EDITOR_BOTTOM_GAP
} from './BrowserDockSearchSurface';
import { BrowserSplitSearchSurface } from './BrowserSplitSearchSurface';
import { BROWSER_THEME_STORAGE_DIVIDER_KEY } from '../../../core/theme/BrowserThemeStorageKeys';

const SPLIT_TOOLBAR_PILL_HEIGHT: number = SPLIT_TOOLBAR_PILL_ROW_VP;
/** Under-pill gap of the top row. The web reserve is built from the policy, so it lives there. */
const SPLIT_TOOLBAR_TOP_ROW_BOTTOM_GAP: number = SPLIT_TOOLBAR_TOP_ROW_BOTTOM_GAP_VP;
const SPLIT_TOOLBAR_SEARCH_PILL_BORDER: number = 2;
const SPLIT_TOOLBAR_ADDRESS_HORIZONTAL_MARGIN: number = SPLIT_TOOLBAR_ADDRESS_HORIZONTAL_MARGIN_VP;
/** Dock search pill row and gaps, matching the dock block height the policy reserves. */
const DOCK_TOOLBAR_PILL_ROW_HEIGHT: number = DOCK_TOOLBAR_PILL_ROW_VP;
const DOCK_TOOLBAR_NAV_ROW_HEIGHT: number = DOCK_TOOLBAR_NAV_ROW_VP;
const DOCK_TOOLBAR_PILL_ROW_TOP_GAP: number = DOCK_TOOLBAR_PILL_ROW_TOP_GAP_VP;
const DOCK_TOOLBAR_PILL_ROW_GAP: number = DOCK_TOOLBAR_PILL_ROW_GAP_VP;
const DOCK_TOOLBAR_BOTTOM_BLOCK: number = DOCK_TOOLBAR_BOTTOM_BLOCK_VP;
const SPLIT_TOOLBAR_TAB_COUNT_LIMIT: number = 99;
const SPLIT_TOOLBAR_NAV_BUTTON_WIDTH: number = 48;
const SPLIT_TOOLBAR_NAV_BUTTON_HEIGHT: number = 44;
const SPLIT_TOOLBAR_NAV_PRESS_RADIUS: number = 12;
const SPLIT_TOOLBAR_ICON_SIZE: number = 25;
const SPLIT_TOOLBAR_TAB_BADGE_SIZE: number = 21;
const SPLIT_TOOLBAR_TAB_BADGE_RADIUS: number = 5.25;
const SPLIT_TOOLBAR_TAB_BADGE_STROKE: number = 2;
const SPLIT_TOOLBAR_SEARCH_INPUT_ID: string = 'split-toolbar-search-input';
const SPLIT_TOOLBAR_SELECT_ALL_DELAY_MS: number = 50;
/** Hairline along the dock block's top edge so it separates from the page behind it. */
const DOCK_TOOLBAR_TOP_DIVIDER_WIDTH: number = 0.5;

/** `search_only` reuses this search page without mounting the split navigation bar. */
export type BrowserSplitToolbarSessionMode = 'chrome' | 'search_only';

@Component
export struct BrowserSplitToolbarChrome {
  private searchInputController: TextInputController = new TextInputController();
  private addressSelectAllTimeout: number = -1;
  private searchFocusTimeout: number = -1;
  private seededSelectAll: boolean = false;
  private appliedSearchDismissVersion: number = 0;
  private appliedSearchBlurVersion: number = 0;
  private appliedSearchOpenRequestVersion: number = 0;
  private searchInputEditing: boolean = false;
  private externalAppSearchService: ExternalAppSearchService = new ExternalAppSearchService();
  @State @Watch('reportSearchSurfaceVisibility') private searching: boolean = false;
  @State private query: string = '';
  @State private engineMenuOpen: boolean = false;
  private lastReportedSearchSurfaceVisible: boolean = false;
  @Prop @Watch('reportSearchSurfaceVisibility') homeScene: boolean = true;
  @Prop displayAddress: string = '';
  @Prop secure: boolean = true;
  @Prop tabCount: number = 1;
  @Prop pageLoading: boolean = false;
  @Prop suggestions: SearchSuggestion[] = [];
  /** Dock search page history list. The floating bar's suggestions arrive through `suggestions`. */
  @Prop dockSearchHistory: SearchSuggestion[] = [];
  @Prop searchEngines: SearchEngineRecord[] = [];
  @Prop selectedEngineId: SearchEngineId = 'bing';
  @Prop topSafeInsetVp: number = 0;
  @Prop bottomSafeInsetVp: number = 0;
  @Prop viewportWidth: number = 0;
  @Prop widthBreakpoint: BrowserBottomPanelWidthBreakpoint = 'sm';
  @Prop keyboardInsetVp: number = 0;
  @Prop @Watch('handleSearchDismissRequest') searchDismissVersion: number = 0;
  /**
   * Bumped when the system Back key should close the keyboard without leaving the search page.
   * The field keeps its draft; only focus and the IME go away.
   */
  @Prop @Watch('handleSearchBlurRequest') searchBlurVersion: number = 0;
  /** Version, draft and selection of one open. The field is created from this, not from a hidden copy. */
  @Prop @Watch('handleSearchOpenRequest') searchOpen: BrowserSplitToolbarSearchOpen =
    new BrowserSplitToolbarSearchOpen(0, '', false);
  @Prop @Watch('reportSearchSurfaceVisibility') sessionMode: BrowserSplitToolbarSessionMode = 'chrome';
  /**
   * The two-row frame has one geometry and two paints. `split` keeps the bordered address pill and
   * its customizable bar; `dock` rests as a search box and leaves the fixed dock to the bottom row.
   */
  @Prop chromeStyle: BrowserSearchAppearance = 'split';
  /**
   * The centered homepage already has a search field, so that home hides this row. Minimal keeps
   * the row: the line opens search, and the scan button stays on the right. Web pages keep it too.
   */
  @Prop @Watch('reportSearchSurfaceVisibility') suppressHomeAddressBar: boolean = false;
  /**
   * Centered and minimal home share the field flight. Minimal still shows the resting top row;
   * that row is not the flight target, or the two search nodes share one geometry id.
   */
  @Prop @Watch('reportSearchSurfaceVisibility') homeSearchGeometry: boolean = false;
  /**
   * Shell-owned shared-element flag. The centered-home field and this search field swap inside
   * one animateTo, so this prop — not the local searching flag — decides which copy is on screen.
   */
  @Prop @Watch('reportSearchSurfaceVisibility') centeredSearchPresented: boolean = false;
  /**
   * Same open flag the home field reads. The @Prop copy can arrive a frame late, which
   * leaves the shared-element flight with no destination.
   */
  @StorageLink(CENTERED_HOME_SEARCH_GEOMETRY_OPEN_KEY) @Watch('reportSearchSurfaceVisibility')
  private geometryFlightOpen: boolean = false;
  /** 1 while the centered-home return has faded the search-page chrome away. */
  @Prop centeredSearchChromeFade: number = 0;
  /** Existing scroll presentation asked both bars to leave. Search keeps the address row. */
  @Prop barsCollapsed: boolean = false;
  /** Top immersion asked only the address row to leave. The bottom bar stays. */
  @Prop addressBarCollapsed: boolean = false;
  /** Same tab swipe as the floating address bar. The shell owns the switch. */
  @Prop tabSwipeEnabled: boolean = false;
  @Prop tabSwipeActive: boolean = false;
  @Prop tabSwipeOffsetRatio: number = 0;
  @Prop tabSwipeTargetAddress: string = '';
  @Prop tabSwipeDirection: number = 0;
  onTabSwipe: (event: BrowserAddressBarTabSwipeEvent) => void =
    (_event: BrowserAddressBarTabSwipeEvent) => {};
  @State private addressSwipeTextWidth: number = 0;
  private tabSwipeGestureStarted: boolean = false;
  private tabSwipeLastOffsetX: number = 0;
  private tabSwipeLastOffsetY: number = 0;
  /** Negative keeps the split bottom-bar reserve. A homepage search session passes its own. */
  @Prop bottomChromeReserveVp: number = -1;
  @Prop pageBackgroundColor: ResourceColor = '#FFFFFF';
  @Prop webPalette: BrowserWebToolbarPalette | undefined = undefined;
  @Prop barBackgroundColor: ResourceColor = '#FFFFFF';
  /**
   * Dock block backplate. The dock paints the neutral page tone so its white search box reads as a
   * floating field, instead of the split row's surface color. A wallpaper home clears it.
   */
  @Prop dockBarBackgroundColor: ResourceColor = '#F2F3F5';
  /**
   * Hairline along the dock block's top edge. The dock backplate shares the page tone, so without
   * this line the resting search box blends into the web page behind it.
   */
  @StorageProp(BROWSER_THEME_STORAGE_DIVIDER_KEY) private storedDividerColor: string = '#1F000000';
  @Prop pressedBackgroundColor: ResourceColor = '#14000000';
  @Prop textColor: ResourceColor = '#111111';
  @Prop secondaryTextColor: ResourceColor = '#8A8A8E';
  /**
   * Resting home icons follow the wallpaper tone. The search sheet keeps the theme colors, because
   * it paints its own opaque page background.
   */
  @Prop wallpaperIconsActive: boolean = false;
  @Prop wallpaperIconColor: ResourceColor = '#111111';
  @Prop wallpaperSecondaryIconColor: ResourceColor = '#8A8A8E';
  @Prop wallpaperPressedColor: ResourceColor = '#14000000';
  onRequestSearchOpen: () => void = () => {};
  onSearchDraftChange: (query: string) => void = (_query: string) => {};
  onRequestSearchEnd: (reason: string) => void = (_reason: string) => {};
  onSubmit: (rawInput: string) => void = (_rawInput: string) => {};
  onSelectEngine: (engineId: SearchEngineId) => void = (_engineId: SearchEngineId) => {};
  onOpenSuggestion: (suggestion: SearchSuggestion) => void = (_suggestion: SearchSuggestion) => {};
  onDeleteHistorySuggestion: (suggestion: SearchSuggestion) => void = (_suggestion: SearchSuggestion) => {};
  /** Dock search page clears the stored search terms from its history header. */
  onClearSearchHistory: () => void = () => {};
  onExternalSearch: (targetId: ExternalAppSearchTargetId, query: string) => void =
    (_targetId: ExternalAppSearchTargetId, _query: string) => {};
  @Prop buttons: BrowserSplitToolbarButtonPresentation[] = [];
  onReload: () => void = () => {};
  onButtonTap: (slotId: string) => void = (_slotId: string) => {};
  onButtonLongPress: (slotId: string) => void = (_slotId: string) => {};
  onOpenSiteInfo: () => void = () => {};
  onScan: () => void = () => {};
  /**
   * Reports whether the full-screen search surface is painted. The shell drives the overlay's
   * hit-test mode from this: Transparent while the frame rests over the page, blocking while the
   * search page is up, so its blank areas do not pass a tap through to the page behind it.
   */
  onSearchSurfaceVisibleChange: (visible: boolean) => void = (_visible: boolean) => {};
  /**
   * Reports whether the search field currently owns the keyboard. The shell uses this to make
   * Back close the keyboard first and leave the search page only on the following press.
   */
  onSearchInputEditingChange: (editing: boolean) => void = (_editing: boolean) => {};

  aboutToAppear(): void {
    if (this.sessionMode === 'search_only') {
      this.handleSearchOpenRequest();
    }
    this.reportSearchSurfaceVisibility();
  }

  aboutToDisappear(): void {
    this.clearSearchFocusTimeout();
    this.clearAddressSelectAllTimeout();
    // The overlay is gone, so the shell must release any page-blocking it derived from this node.
    this.lastReportedSearchSurfaceVisible = false;
    this.onSearchSurfaceVisibleChange(false);
    this.reportSearchInputEditing(false);
  }

  /** Emits the search surface's on-screen state whenever an input to it changes. */
  private reportSearchSurfaceVisibility(): void {
    const visible = this.shouldShowSearchSheet();
    if (visible === this.lastReportedSearchSurfaceVisible) {
      return;
    }
    this.lastReportedSearchSurfaceVisible = visible;
    this.onSearchSurfaceVisibleChange(visible);
  }

  build() {
    Stack({ alignContent: Alignment.Top }) {
      if (this.shouldShowSearchSheet()) {
        if (this.chromeStyle === 'dock') {
          this.buildDockSearchPage()
        } else if (this.chromeStyle === 'split') {
          this.buildSearchSheet()
        }
      }
      Column() {
        if (this.shouldShowTopBar()) {
          this.buildTopBar()
        }
        Blank()
        if (this.shouldShowBottomBar()) {
          if (this.chromeStyle === 'dock') {
            this.buildDockBottomBlock()
          } else {
            this.buildBottomBar()
          }
        }
      }
      .width('100%')
      .height('100%')
      .hitTestBehavior(HitTestMode.Transparent)

      if (this.shouldMountCenteredSearchGeometryHost()) {
        this.buildCenteredSearchGeometryHost()
      }
    }
    .width('100%')
    .height('100%')
    .hitTestBehavior(HitTestMode.Transparent)
  }

  /**
   * Stays mounted on the centered homepage so the search field itself is the node that appears
   * and disappears. The shared-element transition only runs for that node.
   */
  @Builder
  private buildCenteredSearchGeometryHost() {
    Column() {
      if (this.shouldShowCenteredSearchGeometryPill()) {
        this.buildSearchPill(true)
      }
      if (this.engineMenuOpen && !this.shouldShowTopBar()) {
        this.buildEngineMenu()
      }
    }
    .width('100%')
    .padding({
      top: this.resolveTopInset(),
      left: SPLIT_TOOLBAR_ADDRESS_HORIZONTAL_MARGIN,
      right: SPLIT_TOOLBAR_ADDRESS_HORIZONTAL_MARGIN
    })
    .alignItems(HorizontalAlign.Center)
    .hitTestBehavior(this.shouldShowCenteredSearchGeometryPill() ? HitTestMode.Default : HitTestMode.None)
  }

  @Builder
  private buildTopBar() {
    Column() {
      Stack() {
        // The address pill is the resting page. The search field is born when search opens,
        // so it cannot keep a previous address painted over the next site.
        // A geometry return must not grow a second pill here while local searching is still
        // true: that pill would sit on the departing field and the later cleanup would snap it.
        if (this.shouldPaintDetachedSearchPill()) {
          this.buildSearchPill(false)
        } else if (this.homeScene) {
          this.buildHomePill()
        } else {
          this.buildAddressPill()
        }
      }
      .width('100%')
      .height(SPLIT_TOOLBAR_PILL_HEIGHT)

      if (this.engineMenuOpen) {
        this.buildEngineMenu()
      }
    }
    .width('100%')
    .padding({
      top: this.resolveTopInset(),
      left: SPLIT_TOOLBAR_ADDRESS_HORIZONTAL_MARGIN,
      right: SPLIT_TOOLBAR_ADDRESS_HORIZONTAL_MARGIN,
      bottom: SPLIT_TOOLBAR_TOP_ROW_BOTTOM_GAP
    })
    .hitTestBehavior(this.shouldCollapseAddressBar() ? HitTestMode.None : HitTestMode.BLOCK_HIERARCHY)
    .translate({ y: this.shouldCollapseAddressBar() ? -this.resolveCollapsedTopTravel() : 0 })
    .opacity(this.shouldCollapseAddressBar() ? 0 : 1)
    .animation({
      duration: SPLIT_TOOLBAR_SCROLL_COLLAPSE_DURATION_MS,
      curve: Curve.EaseOut
    })
    // Animate collapse only. Page color and foreground must switch together.
    .backgroundColor(this.resolveBarBackground())
    .onTouch((_event: TouchEvent) => {
    })
  }

  @Builder
  private buildHomePill() {
    Stack() {
      Row()
        .width('100%')
        .height('100%')
        .onClick(() => {
          this.onRequestSearchOpen();
        })

      Row() {
        Row({ space: 8 }) {
          AiraIcon({
            airaIconId: 'browser.toolbar.search',
            iconSize: 20,
            iconColor: this.resolveChromeIconColor()
          })
          Text($r('app.string.bottom_panel_action_home'))
            .fontSize(18)
            .fontColor(this.resolveChromeIconColor())
            .maxLines(1)
            .textAlign(TextAlign.Start)
        }
        .layoutWeight(1)
        .height('100%')
        .justifyContent(FlexAlign.Start)
        .alignItems(VerticalAlign.Center)
        .hitTestBehavior(HitTestMode.None)

        Button() {
          AiraIcon({
            airaIconId: 'browser.toolbar.scanQr',
            iconSize: 20,
            iconColor: this.resolveChromeIconColor()
          })
        }
        .width(32)
        .height(32)
        .type(ButtonType.Circle)
        .buttonStyle(ButtonStyleMode.TEXTUAL)
        .backgroundColor(Color.Transparent)
        .stateEffect(false)
        .onClick(() => {
          this.onScan();
        })
      }
      .width('100%')
      .height('100%')
      .padding({ left: 14, right: 6 })
      .justifyContent(FlexAlign.Start)
      .alignItems(VerticalAlign.Center)
      .hitTestBehavior(HitTestMode.Transparent)
    }
    .width('100%')
    .height(SPLIT_TOOLBAR_PILL_HEIGHT)
    .borderRadius(23)
    .backgroundColor(this.resolveBarBackground())
    .clip(true)
  }

  /**
   * Dock-style resting row: one rounded search box with a magnifier, centered text and a trailing
   * button. It carries no per-button taps, so the whole box opens search. The web scene shows the
   * page address and a reload button, the home scene the search placeholder and a scan button.
   */
  @Builder
  private buildDockPill() {
    Stack() {
      Row()
        .width('100%')
        .height('100%')
        .onClick(() => {
          this.onRequestSearchOpen();
        })

      Row() {
        AiraIcon({
          airaIconId: 'browser.toolbar.search',
          iconSize: 20,
          iconColor: this.restingWebPalette()?.secondary ?? this.secondaryTextColor
        })

        Text(this.resolveDockPillText())
          .layoutWeight(1)
          .fontSize(16)
          .fontColor(this.restingWebPalette()?.foreground ??
            (this.resolveDockPillIsPlaceholder() ? this.secondaryTextColor : this.textColor))
          .textAlign(TextAlign.Center)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .hitTestBehavior(HitTestMode.None)

        Button() {
          AiraIcon({
            airaIconId: this.resolveDockTrailingIconId(),
            iconSize: 20,
            iconColor: this.restingWebPalette()?.secondary ?? this.secondaryTextColor
          })
        }
        .width(32)
        .height(32)
        .type(ButtonType.Circle)
        .buttonStyle(ButtonStyleMode.TEXTUAL)
        .backgroundColor(Color.Transparent)
        .stateEffect(false)
        .opacity(this.homeScene || !this.pageLoading || this.restingWebPalette() !== undefined ? 1 : 0.55)
        .onClick(() => {
          this.handleDockTrailingAction();
        })
      }
      .width('100%')
      .height('100%')
      .padding({ left: 14, right: 6 })
      .alignItems(VerticalAlign.Center)
      .hitTestBehavior(HitTestMode.Transparent)
    }
    .width('100%')
    .height(DOCK_TOOLBAR_PILL_ROW_HEIGHT)
    .borderRadius(DOCK_TOOLBAR_PILL_ROW_HEIGHT / 2)
    .backgroundColor(this.restingWebPalette()?.field ?? this.pageBackgroundColor)
    .shadow({ radius: 6, color: '#14000000', offsetY: 2 })
    .clip(true)
  }

  private resolveDockPillText(): ResourceStr {
    if (this.resolveDockPillIsPlaceholder()) {
      return $r('app.string.aira_search_card_placeholder');
    }
    return this.displayAddress;
  }

  private resolveDockPillIsPlaceholder(): boolean {
    return this.homeScene || this.displayAddress.trim().length === 0;
  }

  /**
   * The dock pill's trailing button is a scan shortcut while no page is open, and a reload
   * shortcut once a page is loaded, mirroring the split address pill's refresh button.
   */
  private resolveDockTrailingIconId(): AiraRenderableIconId {
    return this.homeScene ? 'browser.toolbar.scanQr' : 'browser.toolbar.refresh';
  }

  private handleDockTrailingAction(): void {
    if (this.homeScene) {
      this.onScan();
      return;
    }
    this.onReload();
  }

  /**
   * The web scene draws the hairline so the dock backplate is distinct from the page behind it.
   * Home draws none: its dock is meant to read as part of the home surface, and a wallpaper home
   * clears the backplate on purpose.
   */
  private resolveDockTopDividerWidth(): number {
    return this.homeScene ? 0 : DOCK_TOOLBAR_TOP_DIVIDER_WIDTH;
  }

  @Builder
  private buildAddressPill() {
    Stack() {
      Row()
        .width('100%')
        .height('100%')
        .gesture(
          GestureGroup(
            GestureMode.Exclusive,
            PanGesture({ fingers: 1, direction: PanDirection.Horizontal, distance: 12 })
              .onActionStart((event: GestureEvent) => { this.startTabSwipe(event); })
              .onActionUpdate((event: GestureEvent) => { this.emitTabSwipe('update', event); })
              .onActionEnd((event: GestureEvent) => { this.emitTabSwipe('end', event); })
              .onActionCancel(() => { this.cancelTabSwipe(); }),
            TapGesture().onAction(() => {
              this.onRequestSearchOpen();
            })
          )
        )
        .onGestureJudgeBegin((info: GestureInfo, event: BaseGestureEvent) => {
          return this.judgeTabSwipe(info, event);
        })

      Row() {
        Button() {
          AiraIcon({
            airaIconId: 'browser.toolbar.connectionSecurity',
            iconSize: 18,
            iconColor: this.resolveAddressIconColor(this.secure)
          })
        }
        .width(32)
        .height(32)
        .type(ButtonType.Circle)
        .buttonStyle(ButtonStyleMode.TEXTUAL)
        .backgroundColor(Color.Transparent)
        .opacity(this.secure || this.restingWebPalette() !== undefined ? 1 : 0.55)
        .onClick(() => {
          this.onOpenSiteInfo();
        })

        Stack({ alignContent: Alignment.Center }) {
          this.buildCurrentAddressSwipeLine()
          if (this.tabSwipeActive && this.tabSwipeTargetAddress.length > 0) {
            this.buildTargetAddressSwipeLine()
          }
        }
        .layoutWeight(1)
        .height('100%')
        .clip(true)
        .hitTestBehavior(HitTestMode.None)
        .onAreaChange((_old: Area, area: Area) => {
          const width = area.width as number;
          if (Number.isFinite(width) && width > 0 && width !== this.addressSwipeTextWidth) {
            this.addressSwipeTextWidth = width;
          }
        })

        Button() {
          AiraIcon({
            airaIconId: 'browser.toolbar.refresh',
            iconSize: 18,
            iconColor: this.resolveAddressIconColor(!this.pageLoading)
          })
        }
        .width(32)
        .height(32)
        .type(ButtonType.Circle)
        .buttonStyle(ButtonStyleMode.TEXTUAL)
        .backgroundColor(Color.Transparent)
        .opacity(this.pageLoading && this.restingWebPalette() === undefined ? 0.55 : 1)
        .onClick(() => {
          this.onReload();
        })
      }
      .width('100%')
      .height('100%')
      .padding({ left: 6, right: 6 })
      .alignItems(VerticalAlign.Center)
      .hitTestBehavior(HitTestMode.Transparent)
    }
    .width('100%')
    .height(SPLIT_TOOLBAR_PILL_HEIGHT)
    .border({ width: 1.5, color: this.restingWebPalette()?.foreground ?? this.textColor })
    .borderRadius(23)
    .backgroundColor(this.resolveBarBackground())
    .clip(true)
  }

  @Builder
  private buildSearchPill(bindHomeGeometry: boolean) {
    Stack() {
      Row()
        .width('100%')
        .height('100%')
        .backgroundColor(this.pageBackgroundColor)
        .opacity(this.resolveSearchChromeOpacity())
        .animation({
          duration: this.resolveSearchChromeFadeDuration(),
          curve: Curve.EaseOut
        })
        .hitTestBehavior(HitTestMode.None)

      this.buildSearchInputContent()
    }
    .width('100%')
    .height(SPLIT_TOOLBAR_PILL_HEIGHT)
    .alignContent(Alignment.Center)
    .border({
      width: bindHomeGeometry && !this.suppressHomeAddressBar ? 1.5 : SPLIT_TOOLBAR_SEARCH_PILL_BORDER,
      color: bindHomeGeometry && !this.suppressHomeAddressBar ? this.secondaryTextColor : this.textColor
    })
    .borderRadius(23)
    .clip(true)
    .backgroundColor(Color.Transparent)
    .id(bindHomeGeometry ? 'centered-home-search-target' : 'split-toolbar-search-pill')
    .geometryTransition(bindHomeGeometry ? CENTERED_HOME_SEARCH_GEOMETRY_ID : '')
    .transition(bindHomeGeometry ? this.resolveSearchPillTransition() : TransitionEffect.IDENTITY)
  }

  /** Native split editor; kept on the chrome node for centered-home geometry transitions. */
  @Builder
  private buildSearchInputContent() {
    Row({ space: 8 }) {
      Button() {
        Image(SearchEngineIconResources.menuIcon(this.selectedEngineId))
          .width(22)
          .height(22)
          .objectFit(ImageFit.Contain)
      }
      .width(32)
      .height(32)
      .type(ButtonType.Circle)
      .buttonStyle(ButtonStyleMode.TEXTUAL)
      .backgroundColor(Color.Transparent)
      .opacity(this.resolveSearchChromeOpacity())
      .animation({
        duration: this.resolveSearchChromeFadeDuration(),
        curve: Curve.EaseOut
      })
      .onClick(() => {
        this.engineMenuOpen = !this.engineMenuOpen;
      })

      TextInput({ text: this.query, placeholder: $r('app.string.aira_search_card_placeholder'), controller: this.searchInputController })
        .id(SPLIT_TOOLBAR_SEARCH_INPUT_ID)
        .layoutWeight(1)
        .constraintSize({ minWidth: 0 })
        .height(36)
        .fontSize(16)
        .halfLeading(true)
        .fontColor(this.textColor)
        .placeholderColor(this.secondaryTextColor)
        .opacity(this.resolveSearchChromeOpacity())
        .animation({
          duration: this.resolveSearchChromeFadeDuration(),
          curve: Curve.EaseOut
        })
        .backgroundColor(Color.Transparent)
        .padding({ left: 0, right: 0, top: 0, bottom: 0 })
        .border({ width: 0, color: Color.Transparent })
        .borderRadius(0)
        .showUnderline(false)
        .maxLines(1)
        .focusable(true)
        .enableKeyboardOnFocus(true)
        // The default would swallow the system Back key while the field is focused, so the page
        // could never see the first press. The field reports its own editing state instead.
        .stopBackPress(false)
        .onAppear(() => {
          if (this.searching || this.sessionMode === 'search_only') {
            this.scheduleSearchInputFocus();
          }
        })
        .onFocus(() => {
          this.reportSearchInputEditing(true);
        })
        .onBlur(() => {
          this.reportSearchInputEditing(false);
        })
        .onEditChange((editing: boolean) => {
          this.reportSearchInputEditing(editing);
          if (editing) {
            this.scheduleSeededSelectAll();
          }
        })
        .onChange((value: string) => {
          if (value === this.query) {
            return;
          }
          this.seededSelectAll = false;
          this.query = value;
          this.onSearchDraftChange(value);
        })
        .onSubmit((_enterKey: EnterKeyType) => {
          this.submitQuery(this.query);
        })

      Button($r('app.string.settings_custom_home_cancel'))
        .fontSize(15)
        .fontColor(this.textColor)
        .buttonStyle(ButtonStyleMode.TEXTUAL)
        .backgroundColor(Color.Transparent)
        .padding({ left: 8, right: 10 })
        .flexShrink(0)
        .opacity(this.resolveSearchChromeOpacity())
        .animation({
          duration: this.resolveSearchChromeFadeDuration(),
          curve: Curve.EaseOut
        })
        .onClick(() => {
          this.closeSearch();
        })
    }
    .width('100%')
    .height('100%')
    .alignItems(VerticalAlign.Center)
    .padding({ left: 8, right: 0 })
  }

  /**
   * Dock search page. The resting page hides the dock rows and shows the editor at the bottom, with
   * the search history above it and the keyboard below. The suggestions ride above the field while
   * typing, then swap back to the history list when the field is empty.
   */
  @Builder
  private buildDockSearchPage() {
    BrowserDockSearchSurface({
      query: this.query,
      suggestions: this.suggestions,
      dockSearchHistory: this.dockSearchHistory,
      topSafeInsetVp: this.topSafeInsetVp,
      bottomSafeInsetVp: this.bottomSafeInsetVp,
      keyboardInsetVp: this.keyboardInsetVp,
      engineMenuOpen: this.engineMenuOpen,
      pageBackgroundColor: this.pageBackgroundColor,
      surfaceBackgroundColor: this.dockBarBackgroundColor,
      textColor: this.textColor,
      secondaryTextColor: this.secondaryTextColor,
      editor: () => { this.buildDockSearchEditor() },
      engineMenu: () => { this.buildEngineMenu() },
      onOpenSuggestion: (suggestion: SearchSuggestion) => { this.openSuggestion(suggestion); },
      onDeleteHistorySuggestion: (suggestion: SearchSuggestion) => {
        this.onDeleteHistorySuggestion(suggestion);
      },
      onClearSearchHistory: () => { this.onClearSearchHistory(); }
    })
    .width('100%')
    .height('100%')
  }

  /** Search history as a titled card of terms, above the dock editor. */


  /** Bottom editor: the search field in a white pill, with the engine icon and the scan shortcut. */
  @Builder
  private buildDockSearchEditor() {
    Row({ space: 8 }) {
      Button() {
        Image(SearchEngineIconResources.menuIcon(this.selectedEngineId))
          .width(22)
          .height(22)
          .objectFit(ImageFit.Contain)
      }
      .width(32)
      .height(32)
      .type(ButtonType.Circle)
      .buttonStyle(ButtonStyleMode.TEXTUAL)
      .backgroundColor(Color.Transparent)
      .onClick(() => {
        this.engineMenuOpen = !this.engineMenuOpen;
      })

      TextInput({ text: this.query, placeholder: $r('app.string.aira_search_card_placeholder'), controller: this.searchInputController })
        .id(SPLIT_TOOLBAR_SEARCH_INPUT_ID)
        .layoutWeight(1)
        .constraintSize({ minWidth: 0 })
        .height(36)
        .fontSize(16)
        .halfLeading(true)
        .fontColor(this.textColor)
        .placeholderColor(this.secondaryTextColor)
        .backgroundColor(Color.Transparent)
        .padding({ left: 0, right: 0, top: 0, bottom: 0 })
        .border({ width: 0, color: Color.Transparent })
        .borderRadius(0)
        .showUnderline(false)
        .maxLines(1)
        .focusable(true)
        .enableKeyboardOnFocus(true)
        // Same as the split pill: the dock page must receive Back, so the field never consumes it.
        .stopBackPress(false)
        .onAppear(() => {
          this.scheduleSearchInputFocus();
        })
        .onFocus(() => {
          this.reportSearchInputEditing(true);
        })
        .onBlur(() => {
          this.reportSearchInputEditing(false);
        })
        .onEditChange((editing: boolean) => {
          this.reportSearchInputEditing(editing);
          if (editing) {
            this.scheduleSeededSelectAll();
          }
        })
        .onChange((value: string) => {
          if (value === this.query) {
            return;
          }
          this.seededSelectAll = false;
          this.query = value;
          this.onSearchDraftChange(value);
        })
        .onSubmit((_enterKey: EnterKeyType) => {
          this.submitQuery(this.query);
        })

      Button() {
        AiraIcon({
          airaIconId: 'browser.toolbar.scanQr',
          iconSize: 20,
          iconColor: this.secondaryTextColor
        })
      }
      .width(32)
      .height(32)
      .type(ButtonType.Circle)
      .buttonStyle(ButtonStyleMode.TEXTUAL)
      .backgroundColor(Color.Transparent)
      .stateEffect(false)
      .onClick(() => {
        this.onScan();
      })
    }
    .width('100%')
    .height(DOCK_SEARCH_EDITOR_HEIGHT)
    .padding({ left: 10, right: 6 })
    .alignItems(VerticalAlign.Center)
    .backgroundColor(this.pageBackgroundColor)
    .borderRadius(DOCK_SEARCH_EDITOR_HEIGHT / 2)
    .margin({
      // The wrapper owns the side inset; only the vertical gaps live here.
      // Gap above the field, so the last suggestion row never sits flush against it.
      top: DOCK_SEARCH_EDITOR_TOP_GAP,
      bottom: DOCK_SEARCH_EDITOR_BOTTOM_GAP
    })
  }

  @Builder
  private buildEngineMenu() {
    Column() {
      ForEach(this.searchEngines, (engine: SearchEngineRecord) => {
        Row({ space: 10 }) {
          Image(SearchEngineIconResources.menuIcon(engine.id))
            .width(22)
            .height(22)
            .objectFit(ImageFit.Contain)
          Text(engine.name)
            .fontSize(15)
            .fontColor(this.textColor)
            .layoutWeight(1)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          if (engine.id === this.selectedEngineId) {
            Text($r('app.string.browser_ui_browser_split_toolbar_chrome_001'))
              .fontSize(12)
              .fontColor(this.secondaryTextColor)
          }
        }
        .width('100%')
        .height(44)
        .padding({ left: 12, right: 12 })
        .onClick(() => {
          this.onSelectEngine(engine.id);
          this.engineMenuOpen = false;
        })
      }, (engine: SearchEngineRecord) => `${engine.id}:${engine.name}`)
    }
    .width('100%')
    .constraintSize({ maxHeight: 280 })
    .margin({ top: 8 })
    .backgroundColor(this.pageBackgroundColor)
    .borderRadius(14)
    .border({ width: 1, color: '#14000000' })
    .shadow({ radius: 16, color: '#1A000000', offsetY: 6 })
    .clip(true)
  }

  @Builder
  private buildSearchSheet() {
    BrowserSplitSearchSurface({
      query: this.query,
      suggestions: this.suggestions,
      externalTargets: this.resolveExternalSearchTargets(),
      topSafeInsetVp: this.topSafeInsetVp,
      bottomReserveVp: this.resolveSearchSheetBottomInset(),
      keyboardInsetVp: this.keyboardInsetVp,
      viewportWidth: this.viewportWidth,
      widthBreakpoint: this.widthBreakpoint,
      pageBackgroundColor: this.pageBackgroundColor,
      secondaryTextColor: this.secondaryTextColor,
      onOpenSuggestion: (suggestion: SearchSuggestion) => { this.openSuggestion(suggestion); },
      onDeleteHistorySuggestion: (suggestion: SearchSuggestion) => {
        this.onDeleteHistorySuggestion(suggestion);
      },
      onExternalSearch: (targetId: ExternalAppSearchTargetId, query: string) => {
        this.clearSearchSessionLocally();
        this.onRequestSearchEnd('submitted');
        this.onExternalSearch(targetId, query);
      }
    })
    .width('100%')
    .height('100%')
    .transition(this.resolveSearchSheetTransition())
  }

  @Builder
  private buildBottomBar() {
    Stack() {
      BrowserSplitToolbarButtonRow({
        buttons: this.buttons,
        homeScene: this.homeScene,
        tabCount: this.tabCount,
        textColor: this.resolveChromeIconColor(),
        secondaryTextColor: this.resolveChromeSecondaryIconColor(),
        pressedBackgroundColor: this.resolveChromePressedColor(),
        onTap: (slotId: string): void => {
          this.onButtonTap(slotId);
        },
        onLongPress: (slotId: string): void => {
          this.onButtonLongPress(slotId);
        }
      })
        .width('100%')
        .height('100%')
        .padding({ bottom: this.resolveBottomInset() })
    }
    .width('100%')
    .height(this.resolveBottomChromeHeight())
    .hitTestBehavior(this.shouldCollapseBars() ? HitTestMode.None : HitTestMode.BLOCK_HIERARCHY)
    .translate({ y: this.shouldCollapseBars() ? this.resolveBottomChromeHeight() : 0 })
    .opacity(this.shouldCollapseBars() ? 0 : 1)
    .animation({
      duration: SPLIT_TOOLBAR_SCROLL_COLLAPSE_DURATION_MS,
      curve: Curve.EaseOut
    })
    .backgroundColor(this.resolveBarBackground())
    .onTouch((_event: TouchEvent) => {
    })
  }

  /**
   * The dock bottom block: the resting search pill directly above the fixed navigation row, both
   * on one opaque backplate. There is no top bar, so the whole block collapses as one piece when
   * the scroll presentation asks the bars to leave.
   */
  @Builder
  private buildDockBottomBlock() {
    Column() {
      Column() {
        this.buildDockPill()
      }
      .width('100%')
      .padding({
        left: SPLIT_TOOLBAR_ADDRESS_HORIZONTAL_MARGIN,
        right: SPLIT_TOOLBAR_ADDRESS_HORIZONTAL_MARGIN,
        top: DOCK_TOOLBAR_PILL_ROW_TOP_GAP,
        bottom: DOCK_TOOLBAR_PILL_ROW_GAP
      })

      BrowserSplitToolbarButtonRow({
        buttons: this.buttons,
        homeScene: this.homeScene,
        tabCount: this.tabCount,
        textColor: this.resolveChromeIconColor(),
        secondaryTextColor: this.resolveChromeSecondaryIconColor(),
        pressedBackgroundColor: this.resolveChromePressedColor(),
        onTap: (slotId: string): void => {
          this.onButtonTap(slotId);
        },
        onLongPress: (slotId: string): void => {
          this.onButtonLongPress(slotId);
        }
      })
        .width('100%')
        .height(DOCK_TOOLBAR_NAV_ROW_HEIGHT)

      Blank()
        .width('100%')
        .height(this.resolveBottomInset())
    }
    .width('100%')
    .height(this.resolveBottomChromeHeight())
    .border({ width: { top: this.resolveDockTopDividerWidth() }, color: this.storedDividerColor })
    .hitTestBehavior(this.shouldCollapseBars() ? HitTestMode.None : HitTestMode.BLOCK_HIERARCHY)
    .translate({ y: this.shouldCollapseBars() ? this.resolveBottomChromeHeight() : 0 })
    .opacity(this.shouldCollapseBars() ? 0 : 1)
    .animation({
      duration: SPLIT_TOOLBAR_SCROLL_COLLAPSE_DURATION_MS,
      curve: Curve.EaseOut
    })
    .backgroundColor(this.resolveBarBackground())
    .onTouch((_event: TouchEvent) => {
    })
  }

  private openSearch(prefill: string, selectAll: boolean): void {
    this.clearAddressSelectAllTimeout();
    this.query = prefill;
    this.seededSelectAll = selectAll && prefill.length > 0;
    this.searching = true;
    this.engineMenuOpen = false;
    this.onSearchDraftChange(prefill);
  }

  private focusSearchInput(): void {
    if (!this.searching && this.sessionMode !== 'search_only') {
      return;
    }
    focusControl.requestFocus(SPLIT_TOOLBAR_SEARCH_INPUT_ID);
  }

  private scheduleSearchInputFocus(): void {
    this.clearSearchFocusTimeout();
    if (this.shouldBindCenteredSearchGeometry()) {
      // The field is still flying up from the homepage. Focusing now would cover that motion.
      this.searchFocusTimeout = setTimeout(() => {
        this.searchFocusTimeout = -1;
        this.focusSearchInput();
        this.scheduleSeededSelectAll();
      }, CENTERED_HOME_SEARCH_GEOMETRY_FOCUS_DELAY_MS);
      return;
    }
    this.focusSearchInput();
    // The first request often lands before the new field can take the keyboard.
    // Select after that retry, or the focus itself collapses the selection.
    this.searchFocusTimeout = setTimeout(() => {
      this.searchFocusTimeout = -1;
      this.focusSearchInput();
      this.clearAddressSelectAllTimeout();
      this.scheduleSeededSelectAll();
    }, SPLIT_TOOLBAR_SELECT_ALL_DELAY_MS);
  }

  private clearSearchFocusTimeout(): void {
    if (this.searchFocusTimeout < 0) {
      return;
    }
    clearTimeout(this.searchFocusTimeout);
    this.searchFocusTimeout = -1;
  }

  private releaseSearchInputFocus(): void {
    focusControl.requestFocus('');
    // Dropping focus alone can leave the IME up on some builds. The system Back key has to
    // reliably take the keyboard away, so hide it explicitly as well.
    inputMethod.getController().hideTextInput().catch((_error: Error): void => {
    });
  }

  private reportSearchInputEditing(editing: boolean): void {
    if (editing === this.searchInputEditing) {
      return;
    }
    this.searchInputEditing = editing;
    this.onSearchInputEditingChange(editing);
  }

  /**
   * System Back while the search field owns the keyboard: close the keyboard and keep the page,
   * its draft and its suggestions. The next Back exits the search page.
   */
  private handleSearchBlurRequest(): void {
    if (this.searchBlurVersion === this.appliedSearchBlurVersion) {
      return;
    }
    this.appliedSearchBlurVersion = this.searchBlurVersion;
    this.clearSearchFocusTimeout();
    this.seededSelectAll = false;
    this.clearAddressSelectAllTimeout();
    this.releaseSearchInputFocus();
    this.reportSearchInputEditing(false);
  }

  private scheduleSeededSelectAll(): void {
    if (!this.seededSelectAll || this.query.length <= 0 || this.addressSelectAllTimeout >= 0) {
      return;
    }
    const length = this.query.length;
    this.addressSelectAllTimeout = setTimeout(() => {
      this.addressSelectAllTimeout = -1;
      if (!this.seededSelectAll || this.query.length !== length) {
        return;
      }
      this.searchInputController.setTextSelection(0, length, {
        menuPolicy: MenuPolicy.HIDE
      });
    }, SPLIT_TOOLBAR_SELECT_ALL_DELAY_MS);
  }

  private clearAddressSelectAllTimeout(): void {
    if (this.addressSelectAllTimeout < 0) {
      return;
    }
    clearTimeout(this.addressSelectAllTimeout);
    this.addressSelectAllTimeout = -1;
  }

  private handleSearchDismissRequest(): void {
    if (this.searchDismissVersion === this.appliedSearchDismissVersion) {
      return;
    }
    this.appliedSearchDismissVersion = this.searchDismissVersion;
    // The shell already started the return flight. Clearing the field here must not start
    // another animation, or the system back key snaps the box instead of flying it home.
    this.clearSearchSessionLocally();
  }

  private handleSearchOpenRequest(): void {
    const request = this.searchOpen;
    if (request.version <= 0 || request.version === this.appliedSearchOpenRequestVersion) {
      return;
    }
    this.appliedSearchOpenRequestVersion = request.version;
    this.openSearch(request.draft, request.selectAll);
    this.scheduleSearchInputFocus();
  }

  private closeSearch(): void {
    const sessionOpen = this.searching || this.engineMenuOpen || this.sessionMode === 'search_only';
    if (!sessionOpen) {
      return;
    }
    // The shell starts the return flight on this stack. Clearing here would snap it.
    this.onRequestSearchEnd('explicit_exit');
  }

  private clearSearchSessionLocally(): void {
    this.seededSelectAll = false;
    this.clearAddressSelectAllTimeout();
    this.clearSearchFocusTimeout();
    this.searchInputController.deleteText();
    this.query = '';
    this.searching = false;
    this.engineMenuOpen = false;
    this.releaseSearchInputFocus();
    this.reportSearchInputEditing(false);
  }

  private submitQuery(rawInput: string): void {
    const trimmed = rawInput.trim();
    if (trimmed.length <= 0) {
      return;
    }
    this.searching = false;
    this.engineMenuOpen = false;
    this.query = '';
    this.seededSelectAll = false;
    this.clearAddressSelectAllTimeout();
    this.clearSearchFocusTimeout();
    this.releaseSearchInputFocus();
    this.onRequestSearchEnd('submitted');
    this.onSubmit(trimmed);
  }

  private openSuggestion(suggestion: SearchSuggestion): void {
    this.searching = false;
    this.engineMenuOpen = false;
    this.query = '';
    this.seededSelectAll = false;
    this.clearAddressSelectAllTimeout();
    this.clearSearchFocusTimeout();
    this.releaseSearchInputFocus();
    this.onRequestSearchEnd('submitted');
    this.onOpenSuggestion(suggestion);
  }


  private resolveExternalSearchTargets(): ExternalAppSearchTarget[] {
    const preferences: ExternalAppSearchPreferences =
      sharedExternalAppSearchPreferencesRepository.getSettings();
    return this.externalAppSearchService.listVisibleTargets({
      inputEditing: true,
      inputFocused: true,
      preferences: preferences
    });
  }

  // The editor paints its own themed sheet. Never carry page ink into it or onto a wallpaper.
  private restingWebPalette(): BrowserWebToolbarPalette | undefined {
    return this.sessionMode === 'chrome' && !this.homeScene && !this.searching ? this.webPalette : undefined;
  }

  private resolveAddressIconColor(active: boolean): ResourceColor {
    const palette = this.restingWebPalette();
    if (palette === undefined) {
      return this.textColor;
    }
    return active ? palette.foreground : palette.secondary;
  }

  private resolveBarBackground(): ResourceColor {
    const palette = this.restingWebPalette();
    if (palette !== undefined) {
      return palette.background;
    }
    if (this.chromeStyle === 'dock') {
      return this.dockBarBackgroundColor;
    }
    return this.searching ? this.pageBackgroundColor : this.barBackgroundColor;
  }

  private resolveChromeIconColor(): ResourceColor {
    return this.restingWebPalette()?.foreground ??
      (this.wallpaperIconsActive ? this.wallpaperIconColor : this.textColor);
  }

  private resolveChromeSecondaryIconColor(): ResourceColor {
    return this.restingWebPalette()?.secondary ??
      (this.wallpaperIconsActive ? this.wallpaperSecondaryIconColor : this.secondaryTextColor);
  }

  private resolveChromePressedColor(): ResourceColor {
    return this.restingWebPalette()?.field ??
      (this.wallpaperIconsActive ? this.wallpaperPressedColor : this.pressedBackgroundColor);
  }

  private shouldShowBottomBar(): boolean {
    if (this.sessionMode === 'search_only') {
      return false;
    }
    // The shell's return spring owns this bar. Clearing local searching afterwards must not
    // insert it in a later frame, or that relayout aborts the shared-element flight.
    if (this.usesHomeSearchGeometry()) {
      return !this.geometryFlightOpen;
    }
    return !this.searching && !this.centeredSearchPresented;
  }

  private usesHomeSearchGeometry(): boolean {
    return this.chromeStyle === 'split' && this.homeSearchGeometry && this.homeScene;
  }

  private shouldShowTopBar(): boolean {
    // The dock frame has no top bar at all. Its resting search pill lives in the bottom block, and
    // its search page keeps the field at the bottom above the keyboard, so neither state borrows
    // the top row, including on centered homepages.
    if (this.chromeStyle !== 'split') {
      return false;
    }
    if (this.homeScene && this.suppressHomeAddressBar) {
      return false;
    }
    // The middle field flies into the geometry pill. The resting row would cover that landing spot.
    if (this.usesHomeSearchGeometry() && (this.centeredSearchPresented || this.geometryFlightOpen)) {
      return false;
    }
    return true;
  }

  private shouldShowSearchSheet(): boolean {
    // The opaque search page has to leave in the same animateTo as the shared field.
    // System Back clears local searching only after that spring starts; keeping the page
    // up until then covers the homepage and destroys the downward flight.
    if (this.usesHomeSearchGeometry()) {
      return this.geometryFlightOpen;
    }
    return this.searching || this.sessionMode === 'search_only';
  }

  /** Typing in the dock search editor swaps the history list for the query suggestions. */

  /**
   * Query suggestions for the dock page. The panel's history rows are the floating toolbar's
   * history source; the dock keeps history as its own empty-input page, so it drops those rows and
   * shows one history list.
   */

  private shouldMountCenteredSearchGeometryHost(): boolean {
    return this.usesHomeSearchGeometry();
  }

  private shouldShowCenteredSearchGeometryPill(): boolean {
    // Both geometry nodes swap in the shell's animateTo. Local searching is
    // cleaned up later and must not retain this node after the home field enters.
    return this.usesHomeSearchGeometry() && this.geometryFlightOpen;
  }

  /** Web and dock search paint their own editor. The centered-home field is the geometry pill. */
  private shouldPaintDetachedSearchPill(): boolean {
    if (this.usesHomeSearchGeometry()) {
      return false;
    }
    return this.searching || this.sessionMode === 'search_only';
  }

  private shouldBindCenteredSearchGeometry(): boolean {
    return this.usesHomeSearchGeometry();
  }

  private shouldReverseCenteredSearchGeometry(): boolean {
    return this.shouldBindCenteredSearchGeometry() && this.centeredSearchPresented;
  }

  private resolveSearchChromeOpacity(): number {
    if (!this.shouldBindCenteredSearchGeometry()) {
      return 1;
    }
    const fade = this.centeredSearchChromeFade;
    if (!Number.isFinite(fade)) {
      return 1;
    }
    return 1 - Math.max(0, Math.min(1, fade));
  }

  private resolveSearchChromeFadeDuration(): number {
    return this.shouldBindCenteredSearchGeometry() ? CENTERED_HOME_SEARCH_CHROME_FADE_MS : 0;
  }

  private resolveSearchPillTransition(): TransitionEffect {
    if (!this.shouldBindCenteredSearchGeometry()) {
      return TransitionEffect.IDENTITY;
    }
    return TransitionEffect.opacity(0.99);
  }

  private resolveSearchSheetTransition(): TransitionEffect {
    if (!this.shouldBindCenteredSearchGeometry()) {
      return TransitionEffect.IDENTITY;
    }
    return TransitionEffect.OPACITY.animation({
      duration: CENTERED_HOME_SEARCH_CHROME_FADE_MS,
      curve: Curve.EaseOut
    });
  }

  private shouldCollapseBars(): boolean {
    return this.barsCollapsed && !this.searching && this.sessionMode !== 'search_only';
  }

  private shouldCollapseAddressBar(): boolean {
    return !this.homeScene && (this.barsCollapsed || this.addressBarCollapsed) &&
      !this.searching && this.sessionMode !== 'search_only';
  }

  /**
   * The address text has to be read here. A @Builder with parameters takes them by value, and two
   * parameters never refresh, so the first painted query would stay after the page changed.
   */
  @Builder
  private buildCurrentAddressSwipeLine() {
    Text(this.displayAddress)
      .width('100%')
      .fontSize(16)
      .fontColor(this.restingWebPalette()?.foreground ?? this.textColor)
      .textAlign(TextAlign.Center)
      .maxLines(1)
      .textOverflow({ overflow: TextOverflow.Ellipsis })
      .translate({ x: this.resolveAddressSwipeOffset() })
      .hitTestBehavior(HitTestMode.None)
  }

  @Builder
  private buildTargetAddressSwipeLine() {
    Text(this.tabSwipeTargetAddress)
      .width('100%')
      .fontSize(16)
      .fontColor(this.restingWebPalette()?.foreground ?? this.textColor)
      .textAlign(TextAlign.Center)
      .maxLines(1)
      .textOverflow({ overflow: TextOverflow.Ellipsis })
      .translate({ x: this.resolveTargetAddressSwipeOffset() })
      .hitTestBehavior(HitTestMode.None)
  }

  private resolveAddressSwipeOffset(): number {
    if (!this.tabSwipeActive) {
      return 0;
    }
    const width = this.addressSwipeTextWidth > 0 ? this.addressSwipeTextWidth : 1;
    const ratio = Number.isFinite(this.tabSwipeOffsetRatio) ?
      Math.max(-1, Math.min(1, this.tabSwipeOffsetRatio)) : 0;
    const offset = ratio * width;
    return this.tabSwipeTargetAddress.length > 0 ? offset : Math.max(-24, Math.min(24, offset));
  }

  private resolveTargetAddressSwipeOffset(): number {
    return this.resolveAddressSwipeOffset() - this.tabSwipeDirection * this.addressSwipeTextWidth;
  }

  private judgeTabSwipe(info: GestureInfo, event: BaseGestureEvent): GestureJudgeResult {
    if (info.type !== GestureControl.GestureType.PAN_GESTURE) {
      return this.tabSwipeActive || this.tabSwipeGestureStarted ?
        GestureJudgeResult.REJECT : GestureJudgeResult.CONTINUE;
    }
    if (this.tabSwipeGestureStarted) {
      return GestureJudgeResult.CONTINUE;
    }
    const pan = event as PanGestureEvent;
    return this.tabSwipeEnabled && !this.tabSwipeActive && !this.searching &&
      Math.abs(pan.offsetX) > 1.2 * Math.abs(pan.offsetY) ?
      GestureJudgeResult.CONTINUE : GestureJudgeResult.REJECT;
  }

  private startTabSwipe(event: GestureEvent): void {
    if (!this.tabSwipeEnabled || this.tabSwipeActive || this.searching || this.tabSwipeGestureStarted) {
      return;
    }
    this.tabSwipeGestureStarted = true;
    this.emitTabSwipe('start', event);
  }

  private emitTabSwipe(phase: 'start' | 'update' | 'end', event: GestureEvent): void {
    if (!this.tabSwipeGestureStarted) {
      return;
    }
    this.tabSwipeLastOffsetX = Number.isFinite(event.offsetX) ? event.offsetX : 0;
    this.tabSwipeLastOffsetY = Number.isFinite(event.offsetY) ? event.offsetY : 0;
    if (phase === 'end') {
      this.tabSwipeGestureStarted = false;
    }
    this.onTabSwipe({
      phase,
      offsetX: this.tabSwipeLastOffsetX,
      offsetY: this.tabSwipeLastOffsetY,
      velocityX: Number.isFinite(event.velocityX) ? event.velocityX : 0
    });
  }

  private cancelTabSwipe(): void {
    if (!this.tabSwipeGestureStarted) {
      return;
    }
    this.tabSwipeGestureStarted = false;
    this.onTabSwipe({
      phase: 'cancel',
      offsetX: this.tabSwipeLastOffsetX,
      offsetY: this.tabSwipeLastOffsetY,
      velocityX: 0
    });
  }

  private resolveCollapsedTopTravel(): number {
    return this.resolveTopInset() + SPLIT_TOOLBAR_ADDRESS_BLOCK_VP;
  }

  private resolveTopInset(): number {
    return Math.max(0, this.topSafeInsetVp);
  }

  private resolveBottomInset(): number {
    return Math.max(0, this.bottomSafeInsetVp);
  }

  private resolveBottomChromeHeight(): number {
    if (this.bottomChromeReserveVp >= 0) {
      return this.bottomChromeReserveVp;
    }
    return this.resolveBottomBlockHeight() + this.resolveBottomInset();
  }

  /** The dock stacks its search row over the navigation row; the split frame is the nav row alone. */
  private resolveBottomBlockHeight(): number {
    return this.chromeStyle === 'dock' ? DOCK_TOOLBAR_BOTTOM_BLOCK : SPLIT_TOOLBAR_BOTTOM_BAR_VP;
  }

  private resolveSearchSheetBottomInset(): number {
    if (this.bottomChromeReserveVp >= 0) {
      return this.bottomChromeReserveVp;
    }
    return this.resolveBottomInset();
  }
}

const SPLIT_TOOLBAR_BUTTON_LONG_PRESS_MS: number = 450;

/** The split bottom row, shared by the live bar and the settings preview. */
@Component
export struct BrowserSplitToolbarButtonRow {
  @Prop buttons: BrowserSplitToolbarButtonPresentation[] = [];
  @Prop homeScene: boolean = true;
  @Prop tabCount: number = 1;
  @Prop textColor: ResourceColor = '#111111';
  @Prop secondaryTextColor: ResourceColor = '#8A8A8E';
  @Prop pressedBackgroundColor: ResourceColor = '#14000000';
  onTap: (slotId: string) => void = (_slotId: string) => {};
  onLongPress: (slotId: string) => void = (_slotId: string) => {};
  @State private pressedSlotId: string = '';

  build() {
    Row() {
      ForEach(this.buttons, (button: BrowserSplitToolbarButtonPresentation) => {
        this.buildButton(button)
      }, (button: BrowserSplitToolbarButtonPresentation): string => {
        return `${button.slotId}:${button.actionId}:${button.enabled}:${button.iconId}`;
      })
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.SpaceAround)
    .alignItems(VerticalAlign.Center)
  }

  @Builder
  private buildButton(button: BrowserSplitToolbarButtonPresentation) {
    Button() {
      if (button.usesTabBadge) {
        this.buildTabBadge(button.enabled)
      } else {
        AiraIcon({
          airaIconId: button.iconId,
          iconSize: this.resolveNavIconSize(),
          iconColor: button.enabled ? this.textColor : this.secondaryTextColor
        })
      }
    }
    .width(SPLIT_TOOLBAR_NAV_BUTTON_WIDTH)
    .height(SPLIT_TOOLBAR_NAV_BUTTON_HEIGHT)
    .type(ButtonType.Normal)
    .buttonStyle(ButtonStyleMode.TEXTUAL)
    .backgroundColor(this.resolveButtonPressedFill(button))
    .borderRadius(SPLIT_TOOLBAR_NAV_PRESS_RADIUS)
    .clip(true)
    .stateEffect(false)
    .enabled(button.enabled)
    .accessibilityText(resolveAppResourceText(button.title))
    .onTouch((event: TouchEvent) => {
      this.updatePressed(button.slotId, event.type, button.enabled, !this.showsPressedFill(button));
    })
    .gesture(
      GestureGroup(
        GestureMode.Exclusive,
        LongPressGesture({ fingers: 1, repeat: false, duration: SPLIT_TOOLBAR_BUTTON_LONG_PRESS_MS })
          .onAction(() => {
            if (!button.enabled) {
              return;
            }
            this.onLongPress(button.slotId);
          }),
        TapGesture({ count: 1 })
          .onAction(() => {
            if (!button.enabled) {
              return;
            }
            this.onTap(button.slotId);
          })
      )
    )
  }

  @Builder
  private buildTabBadge(enabled: boolean) {
    Text(this.formatTabCount())
      .fontSize(this.resolveTabBadgeFontSize())
      .fontWeight(FontWeight.Medium)
      .fontColor(enabled ? this.textColor : this.secondaryTextColor)
      .textAlign(TextAlign.Center)
      .maxLines(1)
      .width(this.resolveTabBadgeSize())
      .height(this.resolveTabBadgeSize())
      .borderRadius(this.resolveTabBadgeRadius())
      .border({
        width: SPLIT_TOOLBAR_TAB_BADGE_STROKE,
        color: enabled ? this.textColor : this.secondaryTextColor
      })
      .backgroundColor(Color.Transparent)
  }

  private formatTabCount(): string {
    const count = Math.max(0, Math.floor(this.tabCount));
    if (count > SPLIT_TOOLBAR_TAB_COUNT_LIMIT) {
      return `${SPLIT_TOOLBAR_TAB_COUNT_LIMIT}`;
    }
    return `${count}`;
  }

  private resolveNavIconSize(): number {
    return SPLIT_TOOLBAR_ICON_SIZE;
  }

  private resolveTabBadgeSize(): number {
    return SPLIT_TOOLBAR_TAB_BADGE_SIZE;
  }

  private resolveTabBadgeRadius(): number {
    return SPLIT_TOOLBAR_TAB_BADGE_RADIUS;
  }

  private resolveTabBadgeFontSize(): number {
    return this.formatTabCount().length > 1 ? 11 : 13;
  }

  /**
   * On a webpage the tab button opens the overview immediately. The fill flashes
   * against the page, so only the home tab button keeps the press color.
   */
  private showsPressedFill(button: BrowserSplitToolbarButtonPresentation): boolean {
    return this.homeScene || !button.usesTabBadge;
  }

  private resolveButtonPressedFill(button: BrowserSplitToolbarButtonPresentation): ResourceColor {
    if (!this.showsPressedFill(button) || this.pressedSlotId !== button.slotId) {
      return Color.Transparent;
    }
    return this.pressedBackgroundColor;
  }

  private updatePressed(slotId: string, type: TouchType, enabled: boolean, suppressFill: boolean): void {
    if (!enabled || suppressFill) {
      if (this.pressedSlotId === slotId) {
        this.pressedSlotId = '';
      }
      return;
    }
    if (type === TouchType.Down) {
      this.pressedSlotId = slotId;
      return;
    }
    if (type === TouchType.Up || type === TouchType.Cancel) {
      this.pressedSlotId = '';
    }
  }
}
