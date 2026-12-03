import { createBookmarkAddDraft } from '../../../core/bookmarks/BookmarkAddDraft';
import { DEFAULT_THEME_PALETTE } from '../../../features/theme/palettes/DefaultThemePalette';
import {
  BrowserLargeScreenPresentationSnapshot
} from '../../../core/browser/BrowserLargeScreenPresentationViewModel';
import { BrowserLargeScreenSidePanelSurface } from './BrowserLargeScreenSidePanelSurface';
import { BrowserLargeScreenTopShellSurface } from './BrowserLargeScreenTopShellSurface';
import { BrowserLargeScreenVerticalTabsSidebar } from './BrowserLargeScreenVerticalTabsSidebar';
import { BrowserQuickSearchSwitchBar } from './BrowserQuickSearchSwitchBar';
import {
  BrowserQuickSearchSwitchingPresentation,
  createHiddenBrowserQuickSearchSwitchingPresentation
} from '../../../core/search/BrowserQuickSearchSwitchingCoordinator';
import {
  BROWSER_APPEARANCE_STORAGE_VERTICAL_TABS_COLLAPSED_KEY,
  BROWSER_APPEARANCE_STORAGE_VERTICAL_TABS_ENABLED_KEY,
  BROWSER_THEME_STORAGE_PAGE_BACKGROUND_KEY
} from '../../../core/theme/BrowserThemeStorageKeys';
import {
  resolveBrowserLargeScreenVerticalTabsLayoutWidthVp,
  resolveBrowserLargeScreenVerticalTabsToolbarHeightVp
} from '../../../core/browser/BrowserLargeScreenVerticalTabsPolicy';
import {
  BrowserLargeScreenOmniboxPresentation,
  createBrowserLargeScreenOmniboxPresentation
} from '../../../core/browser/BrowserLargeScreenSearchInvocationAdapter';
import {
  BrowserLargeScreenNavigationIntent,
  BrowserLargeScreenTabStripIntent
} from '../../../core/browser/BrowserLargeScreenShellIntentApplication';
import { BrowserSearchSuggestionSnapshot } from '../../../core/browser/BrowserSearchSuggestionCoordinator';
import { BrowserBottomPanelActionSnapshot } from '../../../core/browser/BrowserBottomPanelActionPresentationCoordinator';
import { BrowserBookmarkActionSessionSnapshot } from '../../../core/browser/BrowserBookmarkActionCoordinator';
import {
  BrowserSearchEngineChromePresentation
} from '../../../core/browser/BrowserSearchEnginePresentationViewModel';
import {
  BrowserSiteControlsApplicationSnapshot,
  DEFAULT_BROWSER_SITE_CONTROLS_APPLICATION_SNAPSHOT
} from '../../../core/browser/BrowserSiteControlsRuntimeCoordinator';
import {
  BrowserLargeScreenWebZoomSnapshot,
  createBrowserLargeScreenWebZoomSnapshot
} from '../../../core/browser/BrowserLargeScreenWebZoomCoordinator';
import { BookmarkLargeScreenWorkspace } from '../bookmarks/BookmarkLargeScreenWorkspace';
import { HistoryLargeScreenWorkspace } from '../history/HistoryLargeScreenWorkspace';
import { SettingsCenterScreen } from '../settings/SettingsCenterScreen';
import { BrowserDownloadManagementScreen } from './BrowserDownloadManagementScreen';
import { UserScriptManagementHost } from '../userscripts/UserScriptManagementHost';
import { AppProxySettingsScreen } from '../settings/AppProxySettingsScreen';
import { OfflinePagesScreen } from '../offline/OfflinePagesScreen';
import { NovelBookshelfScreen } from '../novel/NovelBookshelfScreen';
import { NovelBookshelfBook } from '../../../features/novel/NovelLibraryModels';
import { BrowserLargeScreenWebZoomNotification } from './BrowserLargeScreenWebZoomNotification';
import {
  BrowserUserScriptApplicationAction,
  BrowserUserScriptApplicationSnapshot,
  createBrowserUserScriptApplicationSnapshot
} from '../../../core/userscripts/BrowserUserScriptApplicationCoordinator';
import { BrowserDesktopBookmarkBarAction } from './BrowserLargeScreenBookmarkBar';
import { BrowserWindowRuntime } from '../../runtime/BrowserWindowRuntime';
import {
  sharedBrowserLargeScreenWindowChromeService
} from '../../../services/browser/BrowserLargeScreenWindowChromeService';
import {
  BrowserRecentlyClosedApplicationSnapshot,
  createBrowserRecentlyClosedApplicationSnapshot
} from '../../../core/browser/BrowserRecentlyClosedApplicationCoordinator';
import { browserNativeTabSceneService } from '../../../core/browser/BrowserNativeTabSceneService';
import { SettingsCenterDestination } from '../../../core/settings/SettingsCenterViewModel';

const EMPTY_SEARCH_SUGGESTION_SNAPSHOT: BrowserSearchSuggestionSnapshot = {
  homeSearchFocused: false,
  homeSearchOverlayVisible: false,
  showSearchSuggestions: false,
  searchSuggestions: []
};

const EMPTY_BOOKMARK_ACTION_SESSION: BrowserBookmarkActionSessionSnapshot = {
  actionVersion: 0,
  sessionVersion: 0,
  active: false,
  draft: createBookmarkAddDraft(),
  scope: 'regular',
  addToHome: false,
  preparing: false,
  options: []
};

const EMPTY_SEARCH_ENGINE_PRESENTATION: BrowserSearchEngineChromePresentation =
  new BrowserSearchEngineChromePresentation('bing', [], '搜索或输入网址');

// The top shell owns chrome overlays (including the omnibox search panels).
// Keep it above the main stage so positioned panels can extend below the
// fixed chrome row without being covered by the web/native content sibling.
const LARGE_SCREEN_TOP_SHELL_Z_INDEX: number = 20;
const LARGE_SCREEN_QUICK_SEARCH_BAR_HEIGHT_VP: number = 40;

/**
 * Phone and large-screen chrome share the same Column -> Row -> main stage.
 * A fold changes the surrounding controls while the live Web node stays mounted.
 */
@Component
export struct BrowserPrimarySurfaceLayout {
  @Prop @Watch('syncWindowChrome') largeScreenActive: boolean = false;
  @Prop presentation: BrowserLargeScreenPresentationSnapshot | undefined = undefined;
  @Prop homeSurfaceVisible: boolean = false;
  @Prop sidePanelVisible: boolean = false;
  @Prop bottomStatusVisible: boolean = false;
  @Prop elementInspectionDockVisible: boolean = false;
  @Prop elementInspectionOutlineMenuOpen: boolean = false;
  onDismissElementInspectionOutlineMenu: () => void = (): void => {};
  @Prop omniboxPresentation: BrowserLargeScreenOmniboxPresentation =
    createBrowserLargeScreenOmniboxPresentation();
  @Prop suggestionSnapshot: BrowserSearchSuggestionSnapshot = EMPTY_SEARCH_SUGGESTION_SNAPSHOT;
  @Prop searchEnginePresentation: BrowserSearchEngineChromePresentation = EMPTY_SEARCH_ENGINE_PRESENTATION;
  @Prop actionSnapshot: BrowserBottomPanelActionSnapshot | undefined = undefined;
  @Prop bookmarkActionSession: BrowserBookmarkActionSessionSnapshot = EMPTY_BOOKMARK_ACTION_SESSION;
  @Prop siteInfoVisible: boolean = false;
  @Prop siteControlsSnapshot: BrowserSiteControlsApplicationSnapshot =
    DEFAULT_BROWSER_SITE_CONTROLS_APPLICATION_SNAPSHOT;
  @Prop webZoomSnapshot: BrowserLargeScreenWebZoomSnapshot = createBrowserLargeScreenWebZoomSnapshot();
  @Prop userScriptApplicationSnapshot: BrowserUserScriptApplicationSnapshot =
    createBrowserUserScriptApplicationSnapshot();
  @Prop nativeVideoTakeoverActive: boolean = false;
  // Web content / video fullscreen (or the manual full-screen mode). The large
  // screen owns its chrome inside the shell, so the window-level full-screen
  // change alone leaves the tab strip and toolbar painted. This flag collapses
  // that chrome so the Web stage fills the window, matching the phone shell,
  // which hides its chrome through the top-chrome immersion path.
  @Prop webFullscreenActive: boolean = false;
  @Prop quickSearchPresentation: BrowserQuickSearchSwitchingPresentation =
    createHiddenBrowserQuickSearchSwitchingPresentation();
  @Prop recentlyClosed: BrowserRecentlyClosedApplicationSnapshot =
    createBrowserRecentlyClosedApplicationSnapshot();
  onSelectQuickSearchEngine: (engineId: string) => void = (_engineId: string): void => {};
  onTabStripIntent: (intent: BrowserLargeScreenTabStripIntent) => void =
    (_intent: BrowserLargeScreenTabStripIntent): void => {};
  onNavigationIntent: (intent: BrowserLargeScreenNavigationIntent) => void =
    (_intent: BrowserLargeScreenNavigationIntent): void => {};
  onUserScriptAction: (action: BrowserUserScriptApplicationAction) => void =
    (_action: BrowserUserScriptApplicationAction): void => {};
  onBookmarkBarAction: (action: BrowserDesktopBookmarkBarAction) => void =
    (_action: BrowserDesktopBookmarkBarAction): void => {};

  @BuilderParam browserContent: () => void = this.emptyBuilder;
  @BuilderParam homeSurface: () => void = this.emptyBuilder;
  @BuilderParam sidePanel: () => void = this.emptyBuilder;
  @BuilderParam bottomStatus: () => void = this.emptyBuilder;
  @BuilderParam elementInspectionDock: () => void = this.emptyBuilder;

  @StorageProp(BROWSER_THEME_STORAGE_PAGE_BACKGROUND_KEY)
  private storedPageBackgroundColor: string = DEFAULT_THEME_PALETTE.light.pageBackground;
  @StorageProp(BROWSER_APPEARANCE_STORAGE_VERTICAL_TABS_ENABLED_KEY)
  private storedVerticalTabsEnabled: boolean = false;
  @StorageProp(BROWSER_APPEARANCE_STORAGE_VERTICAL_TABS_COLLAPSED_KEY)
  private storedVerticalTabsCollapsed: boolean = true;
  @State private viewportWidthVp: number = 0;
  @State private viewportHeightVp: number = 0;
  @State private titleBarWindowChromeLeaseId: string = '';

  aboutToAppear(): void {
    this.syncWindowChrome();
  }

  aboutToDisappear(): void {
    this.releaseWindowChrome();
  }

  private syncWindowChrome(): void {
    if (this.largeScreenActive) {
      this.titleBarWindowChromeLeaseId = sharedBrowserLargeScreenWindowChromeService.activate(
        BrowserWindowRuntime.getActiveWindowId()
      );
    } else {
      this.releaseWindowChrome();
    }
  }

  private releaseWindowChrome(): void {
    if (this.titleBarWindowChromeLeaseId.length > 0) {
      sharedBrowserLargeScreenWindowChromeService.restoreLease(this.titleBarWindowChromeLeaseId);
      this.titleBarWindowChromeLeaseId = '';
    }
  }

  build() {
    Stack({ alignContent: Alignment.TopStart }) {
      // Keep the hosted Web node in one stable Column -> Row -> Stack path for
      // the entire session. Reparenting the ArkWeb node when takeover starts can
      // detach its media surface on large screens even though audio continues.
      Column({ space: 0 }) {
        // Entering Web/video fullscreen collapses the whole Large-Screen chrome
        // (tab strip, navigation toolbar, bookmark bar, quick-search row). The
        // window-level full-screen change alone leaves this chrome painted, so
        // the Web stage would never reach the window edges. The window decor
        // lease lives on this surface, not on the top shell, so unmounting the
        // shell keeps the system title bar hidden.
        if (this.largeScreenActive && !this.nativeVideoTakeoverActive && !this.webFullscreenActive) {
          BrowserLargeScreenTopShellSurface({
        windowChromeLeaseId: this.titleBarWindowChromeLeaseId,
        presentation: this.presentation,
        omniboxPresentation: this.omniboxPresentation,
        suggestionSnapshot: this.suggestionSnapshot,
        searchEnginePresentation: this.searchEnginePresentation,
        actionSnapshot: this.actionSnapshot,
        bookmarkActionSession: this.bookmarkActionSession,
        siteInfoVisible: this.siteInfoVisible,
        siteControlsSnapshot: this.siteControlsSnapshot,
        webZoomSnapshot: this.webZoomSnapshot,
        userScriptApplicationSnapshot: this.userScriptApplicationSnapshot,
        viewportWidthVp: this.viewportWidthVp,
        viewportHeightVp: this.viewportHeightVp,
        recentlyClosed: this.recentlyClosed,
        onTabStripIntent: (intent: BrowserLargeScreenTabStripIntent): void => {
          this.onTabStripIntent(intent);
        },
        onNavigationIntent: (intent: BrowserLargeScreenNavigationIntent): void => {
          this.onNavigationIntent(intent);
        },
        onUserScriptAction: (action: BrowserUserScriptApplicationAction): void => {
          this.onUserScriptAction(action);
        },
        onBookmarkBarAction: (action: BrowserDesktopBookmarkBarAction): void => {
          this.onBookmarkBarAction(action);
        },
        verticalTabsChrome: this.shouldShowVerticalTabs(),
        verticalTabsInsetVp: this.resolveVerticalTabsInsetVp(),
        verticalTabsPinned: this.shouldShowVerticalTabs() && !this.storedVerticalTabsCollapsed
          })
          .zIndex(LARGE_SCREEN_TOP_SHELL_Z_INDEX)

      // Quick search-engine switch bar. On phone this lives in the web top-chrome
      // overlay; the large-screen shell has its own chrome, so surface it here as
      // a chrome row that reserves space (pushing the web stage down) when active.
          if (this.quickSearchPresentation.visible) {
            Row() {
              BrowserQuickSearchSwitchBar({
                presentation: this.quickSearchPresentation,
                surfaceColor: this.storedPageBackgroundColor,
                onSelectEngine: (engineId: string): void => {
                  this.onSelectQuickSearchEngine(engineId);
                }
              })
            }
            .width(this.resolveVerticalTabsContentWidth())
            .height(LARGE_SCREEN_QUICK_SEARCH_BAR_HEIGHT_VP)
            .margin({ left: this.resolveVerticalTabsInsetVp() })
            .backgroundColor(this.storedPageBackgroundColor)
          }
        }

          Row({ space: 0 }) {
            if (this.shouldShowVerticalTabs()) {
              // Layout slot only. The sidebar itself is a stack sibling so a
              // hover peek can cover the page without reparenting ArkWeb.
              Column()
                .width(this.resolveVerticalTabsInsetVp())
                .height('100%')
                .hitTestBehavior(HitTestMode.None)
            }

            if (this.shouldRenderSidePanelOnLeft()) {
              this.buildSidePanelSurface()
            }

            Stack({ alignContent: Alignment.Top }) {
              this.buildMainStageSurface()

              // Native system pages do not take focus the way a Web node does, so
              // a click on the page never blurs the omnibox and the suggestion
              // panel stays open. This layer sits under the top shell, so the
              // panel itself still receives its own clicks.
              if (this.shouldDismissOmniboxOnStagePointer()) {
                this.buildOmniboxStageDismissLayer()
              }

              if (this.largeScreenActive) {
                BrowserLargeScreenWebZoomNotification({
                  snapshot: this.webZoomSnapshot
                })
              }

              if (this.largeScreenActive && this.elementInspectionOutlineMenuOpen) {
                Column()
                  .width('100%')
                  .height('100%')
                  .backgroundColor(Color.Transparent)
                  .hitTestBehavior(HitTestMode.Block)
                  .onClick(() => {
                    this.onDismissElementInspectionOutlineMenu();
                  })
                  .onMouse((event: MouseEvent) => {
                    if (event.action !== MouseAction.Press) {
                      return;
                    }
                    event.stopPropagation();
                    this.onDismissElementInspectionOutlineMenu();
                  })
              }
            }
            .layoutWeight(1)
            .height('100%')
            .zIndex(0)

            if (this.shouldRenderSidePanelOnRight()) {
              this.buildSidePanelSurface()
            }

            // Sibling of the main stage, not a wrapper around the Web node.
            // Opening the dock must not reparent ArkWeb.
            if (this.largeScreenActive && this.elementInspectionDockVisible && !this.nativeVideoTakeoverActive &&
              !this.webFullscreenActive) {
              this.elementInspectionDock()
            }
          }
          .layoutWeight(1)
          .width('100%')
          .clip(false)

          if (this.shouldRenderBottomStatus()) {
            this.bottomStatus()
          }
        }
        if (this.shouldShowVerticalTabs()) {
          this.buildVerticalTabsSidebar()
        }
    }
    .width('100%')
    .height('100%')
    .clip(false)
    .onAreaChange((_oldArea: Area, newArea: Area): void => {
      this.updateViewportSize(newArea);
    })
  }

  @Builder
  private buildVerticalTabsSidebar() {
    if (this.presentation !== undefined) {
      BrowserLargeScreenVerticalTabsSidebar({
        windowChromeLeaseId: this.titleBarWindowChromeLeaseId,
        windowMoveEnabled: this.presentation.tabStrip.windowMoveEnabled,
        headerHeightVp: this.resolveVerticalTabsToolbarHeightVp(),
        tabStrip: this.presentation.tabStrip,
        recentlyClosed: this.recentlyClosed,
        collapsed: this.storedVerticalTabsCollapsed,
        onIntent: (intent: BrowserLargeScreenTabStripIntent): void => {
          this.onTabStripIntent(intent);
        },
        onSetCollapsed: (collapsed: boolean): void => {
          this.onTabStripIntent({
            kind: 'set_vertical_tabs_collapsed',
            tabId: '',
            collapsed: collapsed
          });
        }
      })
        .position({ x: 0, y: this.resolveVerticalTabsSidebarTopVp() })
        .height(this.resolveVerticalTabsSidebarHeight())
        .zIndex(30)
    }
  }

  private shouldShowVerticalTabs(): boolean {
    return this.largeScreenActive && this.storedVerticalTabsEnabled &&
      this.presentation !== undefined &&
      !this.nativeVideoTakeoverActive &&
      !this.webFullscreenActive;
  }

  private resolveVerticalTabsInsetVp(): number {
    if (!this.shouldShowVerticalTabs()) {
      return 0;
    }
    return resolveBrowserLargeScreenVerticalTabsLayoutWidthVp(true, this.storedVerticalTabsCollapsed);
  }

  private resolveVerticalTabsSafeTopVp(): number {
    const inset = this.presentation?.safeTopInsetVp ?? 0;
    return inset > 0 ? inset : 0;
  }

  private resolveVerticalTabsToolbarHeightVp(): number {
    return resolveBrowserLargeScreenVerticalTabsToolbarHeightVp(
      this.presentation?.tabStrip.titleBarHeightVp ?? 0
    );
  }

  private resolveVerticalTabsSidebarTopVp(): number {
    const safeTop = this.resolveVerticalTabsSafeTopVp();
    if (!this.storedVerticalTabsCollapsed) {
      return safeTop;
    }
    return safeTop + this.resolveVerticalTabsToolbarHeightVp();
  }

  private resolveVerticalTabsSidebarHeight(): string {
    return `calc(100% - ${this.resolveVerticalTabsSidebarTopVp()}vp)`;
  }

  private resolveVerticalTabsContentWidth(): string {
    const inset = this.resolveVerticalTabsInsetVp();
    return inset > 0 ? `calc(100% - ${inset}vp)` : '100%';
  }

  private updateViewportSize(area: Area): void {
    const width = Number(area.width);
    const height = Number(area.height);
    if (Number.isFinite(width) && width > 0 && width !== this.viewportWidthVp) {
      this.viewportWidthVp = width;
    }
    if (Number.isFinite(height) && height > 0 && height !== this.viewportHeightVp) {
      this.viewportHeightVp = height;
    }
  }

  private shouldRenderSidePanelOnLeft(): boolean {
    return this.shouldRenderSidePanel() && this.presentation?.sidePanel.position === 'left';
  }

  private shouldRenderSidePanelOnRight(): boolean {
    return this.shouldRenderSidePanel() &&
      (this.presentation === undefined || this.presentation.sidePanel.position === 'right');
  }

  private shouldRenderSidePanel(): boolean {
    if (!this.largeScreenActive || this.nativeVideoTakeoverActive || this.webFullscreenActive) {
      return false;
    }
    return this.presentation === undefined ? this.sidePanelVisible : this.presentation.sidePanel.visible;
  }

  private shouldRenderBottomStatus(): boolean {
    if (!this.largeScreenActive || this.nativeVideoTakeoverActive || this.webFullscreenActive) {
      return false;
    }
    return this.presentation === undefined ? this.bottomStatusVisible : this.presentation.bottomStatusVisible;
  }

  @Builder
  private buildMainStageSurface() {
    if (this.homeSurfaceVisible) {
      this.homeSurface()
    } else if (this.presentation?.activeTabChrome.scene === 'bookmarks') {
      BookmarkLargeScreenWorkspace({
        tabId: this.presentation.activeTabChrome.tabId,
        routeUrl: this.presentation.activeTabChrome.nativeRouteUrl,
        privateMode: this.presentation.activeTabChrome.privateMode,
        onRouteChange: (routeUrl: string): void => {
          this.onNavigationIntent({
            kind: 'update_bookmark_workspace_route',
            text: '',
            tabId: this.presentation?.activeTabChrome.tabId ?? '',
            url: routeUrl
          });
        },
        onOpenBookmark: (url: string, title: string, openInNewTab: boolean): void => {
          this.onNavigationIntent({
            kind: 'open_bookmark_node',
            text: '',
            url: url,
            title: title,
            openInNewTab: openInNewTab
          });
        }
      })
    } else if (this.presentation?.activeTabChrome.scene === 'history') {
      HistoryLargeScreenWorkspace({
        tabId: this.presentation.activeTabChrome.tabId,
        routeUrl: this.presentation.activeTabChrome.nativeRouteUrl,
        privateMode: this.presentation.activeTabChrome.privateMode,
        onRouteChange: (tabId: string, routeUrl: string): void => {
          this.onNavigationIntent({
            kind: 'update_history_workspace_route',
            text: '',
            tabId: tabId,
            url: routeUrl
          });
        },
        onOpenHistory: (url: string, title: string, openInNewTab: boolean): void => {
          this.onNavigationIntent({
            kind: 'open_history_visit',
            text: '',
            url: url,
            title: title,
            openInNewTab: openInNewTab
          });
        }
      })
    } else if (this.presentation?.activeTabChrome.scene === 'settings') {
      SettingsCenterScreen({
        presentationMode: 'native_tab',
        embeddedDataScope: this.resolveNativeTabDataScope(),
        embeddedPrivacyMode: this.resolveNativeTabPrivacyMode(),
        embeddedBoundarySource: 'large_screen_native_tab',
        requestedDestination: browserNativeTabSceneService.parseSettingsRoute(
          this.presentation.activeTabChrome.nativeRouteUrl
        ).destination,
        onPrimaryDestinationChanged: (destination: SettingsCenterDestination): void => {
          this.onNavigationIntent({
            kind: 'update_settings_workspace_route',
            text: '',
            tabId: this.presentation?.activeTabChrome.tabId,
            url: browserNativeTabSceneService.buildSettingsRoute({ destination: destination })
          });
        },
        onOpenAppProxySettings: (): void => {
          this.onNavigationIntent({ kind: 'open_app_proxy', text: '' });
        },
        onOpenExternalUrl: (url: string): void => {
          this.onNavigationIntent({ kind: 'open_external_url', text: '', url: url });
        },
        onOpenUrlLeavingSettings: (url: string): void => {
          this.onNavigationIntent({ kind: 'open_url_leaving_settings', text: '', url: url });
        }
      })
    } else if (this.presentation?.activeTabChrome.scene === 'downloads') {
      BrowserDownloadManagementScreen({
        presentationMode: 'native_tab',
        embeddedDataScope: this.resolveNativeTabDataScope(),
        embeddedPrivacyMode: this.resolveNativeTabPrivacyMode()
      })
    } else if (this.presentation?.activeTabChrome.scene === 'user_scripts') {
      UserScriptManagementHost({
        presentationMode: 'native_tab',
        dataScope: this.resolveNativeTabDataScope(),
        privacyMode: this.resolveNativeTabPrivacyMode(),
        boundarySource: 'large_screen_native_tab',
        onRequestClose: (): void => {
          this.onNavigationIntent({ kind: 'close_active_tab', text: '' });
        },
        onRequestOpenGallerySource: (url: string): void => {
          this.onNavigationIntent({ kind: 'open_user_script_gallery', text: '', url: url });
        }
      })
    } else if (this.presentation?.activeTabChrome.scene === 'app_proxy') {
      AppProxySettingsScreen({
        presentationMode: 'native_tab',
        embeddedDataScope: this.resolveNativeTabDataScope(),
        embeddedPrivacyMode: this.resolveNativeTabPrivacyMode(),
        embeddedBoundarySource: 'large_screen_native_tab'
      })
    } else if (this.presentation?.activeTabChrome.scene === 'saved_pages') {
      OfflinePagesScreen({
        presentationMode: 'native_tab',
        dataScope: this.resolveNativeTabDataScope(),
        privacyMode: this.resolveNativeTabPrivacyMode(),
        onOpenOriginalPage: (url: string): void => {
          this.onNavigationIntent({ kind: 'open_saved_page_original', text: '', url: url });
        },
        onOpenSavedPage: (url: string, title: string): void => {
          this.onNavigationIntent({ kind: 'open_external_url', text: '', url: url, title: title });
        }
      })
    } else if (this.presentation?.activeTabChrome.scene === 'bookshelf') {
      NovelBookshelfScreen({
        presentationMode: 'native_tab',
        persistentAccessAllowed: this.presentation?.activeTabChrome.privateMode !== true,
        layoutMode: 'large_screen',
        onOpenBook: (book: NovelBookshelfBook): void => {
          void BrowserWindowRuntime.openNovelBookshelfBook(book);
        },
        onOpenOriginalPage: (book: NovelBookshelfBook): void => {
          BrowserWindowRuntime.openNovelBookshelfOriginalPage(book);
        }
      })
    } else {
      this.browserContent()
    }
  }

  private resolveNativeTabDataScope(): string {
    return this.presentation?.activeTabChrome.privateMode === true
      ? 'session_ephemeral'
      : 'profile_persistent';
  }

  private resolveNativeTabPrivacyMode(): string {
    return this.presentation?.activeTabChrome.privateMode === true ? 'private' : 'regular';
  }

  private shouldDismissOmniboxOnStagePointer(): boolean {
    if (!this.largeScreenActive || !this.omniboxPresentation.editing || this.homeSurfaceVisible) {
      return false;
    }
    const scene = this.presentation?.activeTabChrome.scene;
    return scene === 'bookmarks' || scene === 'history' || scene === 'settings' ||
      scene === 'downloads' || scene === 'user_scripts' || scene === 'app_proxy' ||
      scene === 'saved_pages' || scene === 'bookshelf';
  }

  private dismissOmniboxFromStagePointer(): void {
    if (!this.omniboxPresentation.editing) {
      return;
    }
    this.onNavigationIntent({ kind: 'dismiss_omnibox', text: '' });
  }

  @Builder
  private buildOmniboxStageDismissLayer() {
    Column()
      .width('100%')
      .height('100%')
      .backgroundColor(Color.Transparent)
      .hitTestBehavior(HitTestMode.Block)
      .onClick((): void => {
        this.dismissOmniboxFromStagePointer();
      })
      .onMouse((event: MouseEvent): void => {
        if (event.action !== MouseAction.Press) {
          return;
        }
        this.dismissOmniboxFromStagePointer();
      })
      .onTouch((event: TouchEvent): void => {
        if (event.type !== TouchType.Down) {
          return;
        }
        this.dismissOmniboxFromStagePointer();
      })
  }

  @Builder
  private buildSidePanelSurface() {
    if (this.presentation !== undefined) {
      BrowserLargeScreenSidePanelSurface({
        presentation: this.presentation.sidePanel,
        content: this.buildSidePanelContent
      })
    } else {
      this.sidePanel()
    }
  }

  @Builder
  private buildSidePanelContent() {
    this.sidePanel()
  }

  @Builder
  private emptyBuilder() {
  }
}
