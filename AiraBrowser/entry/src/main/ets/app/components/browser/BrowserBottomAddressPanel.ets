import { BrowserAddressBarTabSwipeEvent } from '../../../core/browser/BrowserAddressBarTabSwipePolicy';
import { resolveAppResourceText } from '../../../core/resources/AppResourceText';
import { cloneBrowserToolbarLayoutSettings } from '../../../core/browser/BrowserSplitToolbarCustomizationPolicy';
import {
  browserSheetHeaderBlurModifier,
  resolveBrowserSheetHeaderBlurRadius
} from './BrowserModalBottomSheet';
import {
  BrowserBottomAddressPanelAction,
  BrowserBottomAddressPanelActionId,
  BrowserBottomAddressPanelBuildInput,
  BrowserBottomAddressPanelHeaderAction,
  BrowserBottomAddressPanelViewModel,
  BrowserBottomPanelMotionState,
  DEFAULT_BROWSER_BOTTOM_PANEL_MOTION_STATE,
  filterBrowserBottomAddressPanelActionsHiddenByVisiblePrimary,
  resolveBrowserBottomAddressPanelActionAiraIconId
} from '../../../core/browser/BrowserBottomAddressPanelViewModel';
import {
  ExternalAppSearchPreferences,
  ExternalAppSearchTargetId,
  SearchEngineId,
  SearchSuggestion
} from '../../../common/models/BrowserModels';
import { HomeSearchPanelDetent } from '../../../core/browser/HomeSearchPanelDetentViewModel';
import {
  BrowserSearchChromeSurfaceState,
  BrowserSearchChromeSurfaceViewModel
} from '../../../core/browser/BrowserSearchChromeSurfaceViewModel';
import {
  BrowserBottomAddressContextAction,
  BrowserBottomChromeGestureSource,
  BrowserBottomChromeContentPresentation,
  BrowserBottomChromeHeaderPresentation,
  BrowserBottomChromePresentation,
  BrowserBottomChromeTapIntent,
  DEFAULT_BROWSER_BOTTOM_CHROME_PRESENTATION
} from '../../../core/browser/BrowserBottomChromePresentationViewModel';
import {
  BROWSER_BOTTOM_CHROME_LAYOUT_HEIGHT,
  BROWSER_BOTTOM_CHROME_TEXT_LINE_HEIGHT,
  BROWSER_BOTTOM_CHROME_TEXT_SIZE,
  BROWSER_BOTTOM_ADDRESS_INPUT_SELECTION_HANDLE_INSET,
  BROWSER_BOTTOM_ADDRESS_PANEL_FLOATING_BOTTOM_GAP,
  BROWSER_BOTTOM_ADDRESS_PANEL_FLOATING_LOW_HEIGHT,
  BROWSER_BOTTOM_ADDRESS_PANEL_FLOATING_VERTICAL_PADDING,
  BROWSER_BOTTOM_PANEL_FLOATING_BLOCK_GAP,
  BROWSER_BOTTOM_QUICK_ACTION_BUTTON_SIZE,
  BROWSER_BOTTOM_QUICK_ACTION_GROUP_HORIZONTAL_PADDING,
  BROWSER_BOTTOM_QUICK_ACTION_LABEL_LINE_HEIGHT,
  BROWSER_BOTTOM_QUICK_ACTION_VERTICAL_GAP,
  BROWSER_BOTTOM_TOOLBAR_EXPANSION_HINT_BOTTOM_GAP,
  BROWSER_BOTTOM_TOOLBAR_EXPANSION_HINT_ICON_SIZE,
  BROWSER_BOTTOM_TOOLBAR_SYSTEM_SHEET_DRAG_BAR_HEIGHT
} from '../../../core/browser/BrowserBottomAddressPanelMetrics';
import {
  BROWSER_BOTTOM_PANEL_FLOATING_CONTENT_REVEAL_DISTANCE,
  BROWSER_BOTTOM_PANEL_FLOATING_CONTENT_EXIT_BARRIER_MS
} from '../../../core/browser/BrowserBottomPanelMotionTokens';
import {
  bottomPanelAccountCapsuleA11y,
  bottomPanelContinueReading,
  bottomPanelContinueReadingA11y,
  bottomPanelExit,
  bottomPanelExitPrivate,
  resourceStrKey,
  resourceStrPresent
} from '../../../core/browser/BrowserBottomPanelText';
import {
  BrowserDetentBottomPanel,
  BrowserDetentBottomPanelGestureFrame,
  BrowserDetentBottomPanelGestureInterceptTarget,
  BrowserDetentBottomPanelGestureReleaseDisposition
} from './BrowserDetentBottomPanel';
import {
  BrowserBottomToolbarExpansionStage,
  BrowserBottomToolbarExpansionViewModel,
  BrowserBottomToolbarQuickActionLayoutState,
  BrowserBottomToolbarSurfaceTransitionState
} from '../../../core/browser/BrowserBottomToolbarExpansionViewModel';
import {
  BrowserBottomPanelAccountCapsulePresentation,
  HIDDEN_BROWSER_BOTTOM_PANEL_ACCOUNT_CAPSULE
} from '../../../core/browser/BrowserBottomPanelPresentationChannel';
import { SettingsMembershipBadge } from '../settings/SettingsRows';import { BrowserSheetResponsiveLayoutViewModel } from '../../../core/browser/BrowserSheetResponsiveLayoutViewModel';
import {
  BrowserBottomToolbarReorderGestureKind,
  reduceBrowserBottomToolbarReorderGesture
} from '../../../core/browser/BrowserBottomToolbarReorderGesturePolicy';
import {
  BrowserTabsOverviewEntryGesturePolicy
} from '../../../core/browser/tabsOverview/BrowserTabsOverviewEntryGesturePolicy';
import { BrowserBottomChromeRenderer } from './BrowserBottomChromeRenderer';
import {
  resolveBrowserBottomChromeEdgeHighlightColor,
  resolveBrowserBottomChromeMaterialTintForMode
} from './BrowserFloatingGlassMaterialTokens';
import { BrowserBottomSheetSurface } from './BrowserModalBottomSheet';
import { BROWSER_GLOBAL_SYMBOL_WEIGHT } from './BrowserIconStyle';
import { HomeSearchQuickActionCard } from './HomeSearchQuickActionCard';
import { AiraIcon } from '../common/AiraIcon';
import { AiraRenderableIconId } from '../../../core/resources/GeneratedAiraIconCatalog';
import {
  BrowserSearchListSurface,
  BrowserSearchListSurfaceIntent
} from './BrowserSearchListSurface';
import { inputMethod } from '@kit.IMEKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import {
  BROWSER_THEME_STORAGE_ACCENT_KEY,
  BROWSER_THEME_STORAGE_APP_PROXY_ACTIVE_BACKGROUND_KEY,
  BROWSER_THEME_STORAGE_DIVIDER_KEY,
  BROWSER_THEME_STORAGE_PAGE_BACKGROUND_KEY,
  BROWSER_THEME_STORAGE_SETTINGS_ICON_FOREGROUND_KEY,
  BROWSER_THEME_STORAGE_RESOLVED_MODE_KEY
} from '../../../core/theme/BrowserThemeStorageKeys';
import { DEFAULT_THEME_PALETTE } from '../../../features/theme/palettes/DefaultThemePalette';
import {
  BROWSER_BOTTOM_NEUTRAL_ICON_DISABLED_OPACITY,
  BROWSER_BOTTOM_NEUTRAL_ICON_ENABLED_OPACITY,
  resolveBrowserBottomExpandedToolbarActionColor,
  resolveBrowserBottomExpandedToolbarActionIconColor,
  resolveBrowserBottomFloatingHeaderGrayProgress,
  resolveBrowserBottomFloatingMaterialShadowColor,
  resolveBrowserBottomNeutralContainerColor,
  resolveBrowserBottomNeutralPressedColor,
  resolveBrowserBottomNeutralPrimaryColor,
  resolveBrowserBottomNeutralSecondaryColor,
  resolveBrowserBottomToolbarSheetActionColor
} from '../../../core/theme/BrowserBottomPanelNeutralTheme';
import { AppChromeIconTone, AppIconResources } from '../../../core/resources/AppIconResources';
import {
  BrowserBottomAddressPanelActionVisualState,
  BrowserBottomAddressPanelActionVisualViewModel
} from '../../../core/browser/BrowserBottomAddressPanelActionVisualViewModel';
import {
  BrowserBottomPanelResponsiveState,
  DEFAULT_BROWSER_BOTTOM_PANEL_RESPONSIVE_STATE
} from '../../../core/browser/BrowserBottomPanelResponsiveViewModel';
import { extractFirstUrlFromText } from '../../../common/utils/UrlUtils';
import {
  EXTERNAL_APP_SEARCH_PREFERENCES_REVISION_KEY
} from '../../../common/constants/SearchPreferenceKeys';
import {
  ExternalAppSearchService,
  ExternalAppSearchTarget
} from '../../../services/search/ExternalAppSearchService';
import {
  BrowserBottomPanelLivePresentation,
  BrowserBottomPanelReadingContinuationPresentation,
  BrowserBottomPanelPresentationChannel,
  BrowserBottomPanelPresentationListener,
  HIDDEN_BROWSER_BOTTOM_PANEL_READING_CONTINUATION
} from '../../../core/browser/BrowserBottomPanelPresentationChannel';
import { BrowserBottomPanelActionSnapshot } from '../../../core/browser/BrowserBottomPanelActionPresentationCoordinator';
import {
  BrowserToolbarCustomizationBoundary,
  BrowserToolbarCustomizationCoordinator
} from
  '../../../core/browser/BrowserToolbarCustomizationCoordinator';
import {
  DownloadToolbarIndicatorState,
  DownloadToolbarIndicatorViewModel,
  createHiddenDownloadToolbarIndicatorState
} from '../../../core/download/DownloadToolbarIndicatorViewModel';
import { DownloadV2TaskEntity } from '../../../domain/downloadv2/DownloadV2TaskEntity';
import { FrameCallback } from '@kit.ArkUI';
import {
  sharedDownloadRuntimeService,
  sharedExternalAppSearchPreferencesRepository,
  sharedPreferencesRepository
} from '../../bootstrap/BrowserAppRuntime';

class BrowserBottomAddressPanelDeferredTaskFrameCallback extends FrameCallback {
  private readonly task: () => void;

  constructor(task: () => void) {
    super();
    this.task = task;
  }

  onFrame(_frameTimeInNano: number): void {
    this.task();
  }
}

let toolbarSystemSheetInstanceTokenSequence: number = 0;

// A layout change while the Sheet is open remounts the panel. Each instance needs
// an identity so a dismissal reported by a replaced instance can be ignored.
function allocateToolbarSystemSheetInstanceToken(): number {
  toolbarSystemSheetInstanceTokenSequence += 1;
  return toolbarSystemSheetInstanceTokenSequence;
}

// Mirrors the three-block renderer's rail. The floating panel reserves 68vp for this header
// (48 rail + 2 * 10 vertical padding), so hosting the rail in a shorter box clipped its top and
// bottom edges by the difference.
const WEB_BOTTOM_ADDRESS_BAR_HEIGHT: number = 48;
const USER_AGENT_ACTION_DIAGNOSTIC_LOG_DOMAIN: number = 0x0000;
const USER_AGENT_ACTION_DIAGNOSTIC_LOG_TAG: string = 'BrowsingIdentity';
const USER_AGENT_ACTION_DIAGNOSTIC_PREFIX: string = '[DEBUG-UA-ACTION-20260828]';
// Temporary Phase-D timing evidence for routed toolbar actions. Remove with the diagnostic.
const ROUTE_ACTION_DIAGNOSTIC_LOG_DOMAIN: number = 0x0000;
const ROUTE_ACTION_DIAGNOSTIC_LOG_TAG: string = 'RouteActionDiag';
const ROUTE_ACTION_DIAGNOSTIC_PREFIX: string = '[DIAG-route-action-20260914]';
const WEB_BOTTOM_ADDRESS_INPUT_CONTENT_HEIGHT: number = 48;
const WEB_BOTTOM_ADDRESS_INPUT_LINE_HEIGHT: number = BROWSER_BOTTOM_CHROME_TEXT_LINE_HEIGHT;
const WEB_BOTTOM_ADDRESS_BUTTON_SIZE: number = 48;
const WEB_BOTTOM_ADDRESS_ICON_SIZE: number = 22;
const WEB_BOTTOM_ADDRESS_IMAGE_ICON_SIZE: number = 22;
const WEB_BOTTOM_ADDRESS_BUTTON_GAP: number = 2;
const WEB_BOTTOM_ADDRESS_HORIZONTAL_PADDING: number = 2;
const WEB_BOTTOM_CENTER_ACTION_PRESS_RADIUS: number = WEB_BOTTOM_ADDRESS_BAR_HEIGHT / 2;
const WEB_BOTTOM_QUICK_ACTION_GROUP_VERTICAL_PADDING: number = 12;
const WEB_BOTTOM_QUICK_ACTION_MAX_COLUMNS: number = 8;
// Flagship phones are about 366–377vp wide (Mate 80 / Pro Max at density 3.5).
// A 64vp circle only fits four across that width. 54vp with an 8vp gap fits five,
// and the same circle is reused in landscape; only the column count grows.
const WEB_BOTTOM_TOOLBAR_SHEET_BUTTON_SIZE: number = 54;
// Large enough to read as a rounded rectangle, still short of the 27vp that would make a 54vp button a circle.
const WEB_BOTTOM_TOOLBAR_SHEET_ACTION_CORNER_RADIUS: number = 18;
const WEB_BOTTOM_TOOLBAR_SHEET_COLUMN_GAP: number = 8;
const WEB_BOTTOM_TOOLBAR_EXPANSION_HINT_ICON_ID: AiraRenderableIconId = 'browser.toolbar.expandHint';
const WEB_BOTTOM_LIST_IMAGE_ICON_SIZE: number = 26;
const WEB_BOTTOM_LIST_TEXT_SIZE: number = 15;
const WEB_BOTTOM_LIST_TRAILING_TEXT_SIZE: number = 14;
const WEB_BOTTOM_SECONDARY_CARD_ROW_MIN_HEIGHT: number = 54;
const WEB_BOTTOM_SUGGESTION_TOP_SAFE_GAP: number = 24;
const WEB_BOTTOM_DISABLED_OPACITY: number = 0.42;
const WEB_BOTTOM_INPUT_FOCUS_ID: string = 'aira-web-bottom-address-input';
const WEB_BOTTOM_INPUT_FOCUS_RETRY_DELAY_MS: number = 32;
const WEB_BOTTOM_INPUT_FOCUS_MAX_ATTEMPTS: number = 6;
const WEB_BOTTOM_INPUT_SELECT_ALL_DELAY_MS: number = 0;
const WEB_BOTTOM_ADDRESS_BULK_INPUT_MIN_DELTA: number = 6;
const WEB_BOTTOM_HEADER_ACTION_DEDUP_MS: number = 240;
const WEB_BOTTOM_DRAG_EXPANDED_CONTENT_REVEAL_THRESHOLD: number = 2;
const WEB_BOTTOM_ADDRESS_TEXT_FADE_MS: number = 180;
const WEB_BOTTOM_RELIABLE_HEADER_ACTION_THROTTLE_MS: number = 360;
const WEB_BOTTOM_HEADER_BUTTON_ENTER_DURATION_MS: number = 260;
const WEB_BOTTOM_HEADER_BUTTON_ENTER_DELAY_MS: number = 24;
const WEB_BOTTOM_EXPANDED_CONTENT_IDLE_HEIGHT: number = 1;
const WEB_BOTTOM_SECONDARY_ACTION_PRESSED_SCALE: number = 0.98;
const WEB_BOTTOM_SECONDARY_ACTION_PRESS_DURATION_MS: number = 90;
const WEB_BOTTOM_SECONDARY_ACTION_RELEASE_DURATION_MS: number = 260;
const WEB_BOTTOM_QUICK_ACTION_ROW_ENTRY_TRANSLATE_Y: number = 10;
const WEB_BOTTOM_QUICK_ACTION_ROW_ENTRY_DURATION_MS: number = 180;
const WEB_BOTTOM_QUICK_ACTION_ROW_ENTRY_STAGGER_MS: number = 45;
const WEB_BOTTOM_QUICK_ACTION_ROW_ENTRY_MAX_DELAY_MS: number = 90;
const WEB_BOTTOM_QUICK_ACTION_ROW_ENTRY_BARRIER_MS: number =
  WEB_BOTTOM_QUICK_ACTION_ROW_ENTRY_DURATION_MS + WEB_BOTTOM_QUICK_ACTION_ROW_ENTRY_MAX_DELAY_MS;
const WEB_BOTTOM_QUICK_ACTION_DRAG_CLICK_GUARD_MS: number = 260;
const WEB_BOTTOM_TOOLBAR_EXPANSION_HINT_ROTATION_DURATION_MS: number = 220;
const WEB_BOTTOM_READING_CONTINUATION_HEIGHT: number = 64;
const WEB_BOTTOM_READING_CONTINUATION_ICON_SIZE: number = 22;
const WEB_BOTTOM_READING_CONTINUATION_TRAILING_ICON_SIZE: number = 16;
const WEB_BOTTOM_READING_CONTINUATION_HORIZONTAL_PADDING: number = 16;
const WEB_BOTTOM_TOOLBAR_SHEET_HEADER_BUTTON_SIZE: number = 48;
const WEB_BOTTOM_TOOLBAR_SHEET_HEADER_ICON_SIZE: number = 22;
const WEB_BOTTOM_TOOLBAR_SHEET_HEADER_ROW_HEIGHT: number = 48;
const WEB_BOTTOM_TOOLBAR_SHEET_HEADER_BOTTOM_GAP: number = 20;
const WEB_BOTTOM_TOOLBAR_SHEET_READING_CAPSULE_HEIGHT: number = 48;
const WEB_BOTTOM_TOOLBAR_SHEET_READING_CAPSULE_ICON_SIZE: number = 22;
const WEB_BOTTOM_TOOLBAR_SHEET_ACCOUNT_AVATAR_SIZE: number = 32;
const WEB_BOTTOM_TOOLBAR_SHEET_ACCOUNT_AVATAR_ICON_SIZE: number = 20;
// The 32vp avatar sits 8vp inside the 48vp bar, so 10vp keeps its corners concentric with the 18vp bar.
const WEB_BOTTOM_TOOLBAR_SHEET_ACCOUNT_AVATAR_CORNER_RADIUS: number = 10;
const WEB_BOTTOM_TOOLBAR_SHEET_ACCOUNT_CHEVRON_SIZE: number = 18;
// Long nicknames must not push the badge or the chevron out of the capsule.
const WEB_BOTTOM_TOOLBAR_SHEET_ACCOUNT_NAME_MAX_WIDTH: number = 140;
const WEB_BOTTOM_TOOLBAR_SHEET_READING_CAPSULE_GAP: number = 10;
const WEB_BOTTOM_TOOLBAR_EDIT_ADD_CAPSULE_WIDTH: number = 128;
const WEB_BOTTOM_TOOLBAR_EDIT_ADD_CAPSULE_HEIGHT: number = 48;
const WEB_BOTTOM_TOOLBAR_EDIT_ADD_ROW_HEIGHT: number = 72;
const WEB_BOTTOM_TOOLBAR_ADD_SHEET_MIN_SCREEN_RATIO: number = 0.34;
const WEB_BOTTOM_TOOLBAR_ADD_SHEET_MAX_SCREEN_RATIO: number = 0.68;
const WEB_BOTTOM_TOOLBAR_ADD_SHEET_ENTER_OFFSET: number = 320;
const WEB_BOTTOM_TOOLBAR_ADD_SHEET_TOP_SPACE: number = 28;
const WEB_BOTTOM_TOOLBAR_ADD_SHEET_BOTTOM_SAFE: number = 56;
const WEB_BOTTOM_TOOLBAR_SHEET_HEADER_PRESSED_SCALE: number = 0.94;
const WEB_BOTTOM_TOOLBAR_SHEET_ROW_GAP_EXTRA: number = 6;
const WEB_BOTTOM_TOOLBAR_SHEET_HEADER_PRESS_DURATION_MS: number = 90;
const WEB_BOTTOM_TOOLBAR_SHEET_HEADER_RELEASE_DURATION_MS: number = 260;
const WEB_BOTTOM_TOOLBAR_SHEET_HEADER_RELEASE_CURVE: string = 'interpolatingSpring(0, 1, 360, 24)';
function buildDefaultBrowserBottomAddressPanelActionInput(): BrowserBottomAddressPanelBuildInput {
  return {
    chromeIconTone: 'light',
    privateModeActive: false,
    actionEnablement: {},
    pageFindEnabled: true,
    readerModeEnabled: false,
    webpageTranslationEnabled: true,
    offlinePageSaveEnabled: true,
    offlinePageSaveDisabledMessage: $r('app.string.bottom_panel_save_unavailable'),
    bookmarksEnabled: true,
    bookmarksActionLabel: $r('app.string.bottom_panel_action_bookmark'),
    bookmarksActionIcon: $r('sys.symbol.bookmark'),
    bookmarksActionDisabledMessage: $r('app.string.bottom_panel_bookmark_unavailable'),
    bookmarksActionSelected: false,
    bookmarksActionVersion: 0,
    appProxyActive: false,
    userAgentActionLabel: $r('app.string.bottom_panel_action_user_agent'),
    userAgentActionTrailingText: $r('app.string.site_version_mode_default'),
    userAgentActionIcon: $r('sys.symbol.rectangle_on_rectangle_fill'),
    userAgentActionVersion: 0,
    textZoomActionLabel: $r('app.string.bottom_panel_action_text_zoom'),
    textZoomActionTrailingText: '100%',
    textZoomActionIcon: $r('sys.symbol.doc_text_fill'),
    textZoomActionVersion: 0,
    webZoomActionLabel: $r('app.string.bottom_panel_action_web_zoom'),
    webZoomActionTrailingText: '100%',
    webZoomActionIcon: $r('sys.symbol.plus'),
    webZoomActionVersion: 0,
    userAgentPresetActionLabel: $r('app.string.bottom_panel_action_user_agent_preset'),
    userAgentPresetActionTrailingText: $r('app.string.web_ua_preset_aira_default'),
    userAgentPresetActionIcon: $r('sys.symbol.compass_circle_fill'),
    userAgentPresetActionVersion: 0,
    screenOrientationActionLabel: $r('app.string.bottom_panel_action_screen_orientation'),
    screenOrientationActionTrailingText: $r('app.string.settings_screen_orientation_system_title'),
    screenOrientationActionIcon: $r('sys.symbol.gyroscope'),
    screenOrientationActionVersion: 0,
    themeModeActionLabel: $r('app.string.bottom_panel_theme_system'),
    themeModeActionTrailingText: $r('app.string.bottom_panel_theme_system'),
    themeModeActionIcon: $r('sys.symbol.sun_max_fill'),
    themeModeActionVersion: 0,
    fullScreenModeActionLabel: $r('app.string.bottom_panel_action_full_screen_mode'),
    fullScreenModeActionTrailingText: $r('app.string.bottom_panel_action_full_screen_mode_subtitle'),
    fullScreenModeActionIcon: $r('sys.symbol.fullscreen'),
    fullScreenModeActionVersion: 0
  };
}

interface BrowserBottomAddressPanelActionGridRow {
  rowIndex: number;
  actions: BrowserBottomAddressPanelAction[];
}

export interface BrowserBottomAddressPanelGestureFrame {
  phase: 'start' | 'update';
  panelHeight: number;
  offsetY: number;
  source: BrowserBottomChromeGestureSource;
  middlePanelHeight: number;
}

interface BrowserBottomToolbarRenderSnapshot {
  liveActionRevision: number;
  fallbackActionRevision: number;
  orderRevision: number;
  layoutRevision: number;
  motionLayoutRevision: number;
  presentationRevision: number;
  continuationRevision: number;
  actions: BrowserBottomAddressPanelAction[];
  layoutState: BrowserBottomToolbarQuickActionLayoutState;
  fullExpansionAvailable: boolean;
  layoutRenderKey: string;
}

@Component
export struct BrowserBottomAddressPanel {
  @StorageLink(EXTERNAL_APP_SEARCH_PREFERENCES_REVISION_KEY) @Watch('refreshExternalAppSearchPreferences')
  private externalAppSearchPreferencesRevision: number = 0;
  @StorageProp(BROWSER_THEME_STORAGE_ACCENT_KEY) private storedAccentColor: string = '#0A59F7';
  @StorageProp(BROWSER_THEME_STORAGE_APP_PROXY_ACTIVE_BACKGROUND_KEY)
  private storedAppProxyActiveBackgroundColor: string = '#9C55D7';
  @StorageProp(BROWSER_THEME_STORAGE_PAGE_BACKGROUND_KEY)
  private storedPageBackgroundColor: string = DEFAULT_THEME_PALETTE.light.pageBackground;
  @StorageProp(BROWSER_THEME_STORAGE_SETTINGS_ICON_FOREGROUND_KEY)
  private storedSelectedIconForegroundColor: string = '#FFFFFF';
  @StorageProp(BROWSER_THEME_STORAGE_RESOLVED_MODE_KEY) private storedResolvedThemeMode: string = 'light';
  @StorageProp(BROWSER_THEME_STORAGE_DIVIDER_KEY) private storedDividerColor: string = '#E3E8EF';
  @State private panelVerticalMotionActive: boolean = false;
  @State private panelDetent: HomeSearchPanelDetent = 'low';
  @State private panelTargetDetent: HomeSearchPanelDetent = 'low';
  @State private addressInputAdapterActive: boolean = false;
  @State private editingMotionFocusReady: boolean = false;
  @State private addressFocused: boolean = false;
  @State private editingAddressText: string = '';
  @State private externalAppSearchPreferences: ExternalAppSearchPreferences =
    sharedExternalAppSearchPreferencesRepository.getSettings();
  @State private pressedActionId: string = '';
  @State private headerButtonsEnterProgress: number = 1;
  @State private reliableHeaderActionEnabled: boolean = true;
  @State private toolbarExpansionStage: BrowserBottomToolbarExpansionStage = 'preview';
  @State private panelDragHeight: number = 0;
  @State private quickActionReorderActive: boolean = false;
  @State private liveQuickActionOrderIds: BrowserBottomAddressPanelActionId[] = [];
  @State private floatingActionSurfacePrepared: boolean = false;
  @State private toolbarSystemSheetVisible: boolean = false;
  @State private toolbarSystemSheetDetentSelection: Length = 0;
  @State private toolbarSystemSheetEditing: boolean = false;
  @State private toolbarAddSheetVisible: boolean = false;
  @State private toolbarAddSheetReveal: number = 0;
  @State private toolbarAddSheetScrollOffset: number = 0;
  private toolbarAddSheetClosing: boolean = false;
  private toolbarAddSheetScroller: Scroller = new Scroller();
  private toolbarAddSheetSession: number = 0;
  @State private toolbarParkedActionIds: BrowserBottomAddressPanelActionId[] = [];
  @State private toolbarSheetVisibleActions: BrowserBottomAddressPanelAction[] = [];
  @State private toolbarParkedActions: BrowserBottomAddressPanelAction[] = [];
  @State private toolbarSystemSheetHeaderPressedIconId: string = '';
  /**
   * Width the toolbar Sheet's content actually gets, resolved once at open time.
   *
   * A native Sheet is clamped to `BrowserBottomSheetSurface`'s breakpoint max width, which can be
   * narrower than the floating panel. The header row and the tool grid used to be measured against
   * different widths, so every circle sat half of the surplus outside the row and the whole row read
   * as shifted to the leading edge. Both read this one value instead.
   */
  @State private toolbarSheetContentWidth: number = 0;
  private toolbarSystemSheetResponsiveViewModel: BrowserSheetResponsiveLayoutViewModel =
    new BrowserSheetResponsiveLayoutViewModel();
  private toolbarSystemSheetLockedLayout: BrowserBottomToolbarQuickActionLayoutState | undefined = undefined;
  private toolbarSystemSheetLockedLayoutKey: string = '';
  private toolbarSystemSheetLockedPreviewHeight: number = 0;
  private toolbarSystemSheetLockedFullHeight: number = 0;
  @State private floatingActionContentSettled: boolean = false;
  @State private floatingActionContentGestureRevealed: boolean = false;
  /**
   * Set while an upward drag on the middle bar belongs to the tab overview.
   *
   * The toolbar sheet is opened on the gesture's *end*, so claiming the drag on the way up is what
   * keeps it from opening at all — and the same gesture then keeps driving the overview's entry.
   */
  @State private floatingActionContentEntryActive: boolean = false;
  @State private floatingActionContentExitActive: boolean = false;
  @State private downloadIndicatorState: DownloadToolbarIndicatorState =
    createHiddenDownloadToolbarIndicatorState();
  private viewModel: BrowserBottomAddressPanelViewModel = new BrowserBottomAddressPanelViewModel();
  private actionVisualViewModel: BrowserBottomAddressPanelActionVisualViewModel =
    new BrowserBottomAddressPanelActionVisualViewModel();
  private searchChromeSurfaceViewModel: BrowserSearchChromeSurfaceViewModel =
    new BrowserSearchChromeSurfaceViewModel();
  private externalAppSearchService: ExternalAppSearchService = new ExternalAppSearchService();
  private addressInputController: TextInputController = new TextInputController();
  private toolbarExpansionViewModel: BrowserBottomToolbarExpansionViewModel =
    new BrowserBottomToolbarExpansionViewModel();
  private toolbarCustomizationCoordinator: BrowserToolbarCustomizationCoordinator =
    new BrowserToolbarCustomizationCoordinator(sharedPreferencesRepository);
  private downloadToolbarIndicatorViewModel: DownloadToolbarIndicatorViewModel =
    new DownloadToolbarIndicatorViewModel();
  private panelContentScroller: Scroller = new Scroller();
  private pendingAddressFocusRequest: boolean = false;
  private addressFocusAttemptCount: number = 0;
  private addressInputMounted: boolean = false;
  private addressInputActuallyFocused: boolean = false;
  private preserveExpandedBackdropForActiveToolbarGesture: boolean = false;
  private suppressBackdropForActiveToolbarSheetGesture: boolean = false;
  private addressFocusTimeout: number = -1;
  private addressSelectAllTimeout: number = -1;
  private restorableWebAddressText: string = '';
  private addressBlurTimeout: number = -1;
  private lastHeaderActionId: string = '';
  private lastHeaderActionAt: number = 0;
  private headerButtonsEnterTimeout: number = -1;
  private panelDetentNotificationTimer: number = -1;
  private pendingPanelDetentNotification: HomeSearchPanelDetent | undefined = undefined;
  private homeDismissAfterLowSettlePending: boolean = false;
  private activeChromeGestureSource: BrowserBottomChromeGestureSource = 'none';
  private activeChromeGestureMiddlePanelHeight: number = 0;
  private pendingToolbarSystemSheetAction: BrowserBottomAddressPanelAction | undefined = undefined;
  private handledImmediateLowDetentRequestVersion: number = 0;
  private handledToolbarSystemSheetRequestVersion: number = 0;
  private handledFloatingToolbarSearchOpenRequestVersion: number = 0;
  private floatingToolbarSearchRequestReady: boolean = false;
  private toolbarSystemSheetInstanceToken: number = allocateToolbarSystemSheetInstanceToken();
  private dragConsumedQuickActionId: BrowserBottomAddressPanelActionId | undefined = undefined;
  private quickActionLiftArmed: boolean = false;
  private quickActionDragClickGuardTimeout: number = -1;
  private floatingActionContentEntryTimer: number = -1;
  private floatingActionGestureRevealTimer: number = -1;
  private floatingActionContentExitTimer: number = -1;
  private pendingFloatingActionContentExitCompletion?: () => void = undefined;
  private lastChromeHeaderPresentation: BrowserBottomChromeHeaderPresentation = 'address';
  private lastChromeContentPresentation: BrowserBottomChromeContentPresentation = 'web';
  private presentationListener: BrowserBottomPanelPresentationListener =
    (presentation: BrowserBottomPanelLivePresentation): void => {
      this.livePresentationConnected = true;
      this.applyLivePresentation(presentation);
    };
  private disconnectPresentationChannel: () => boolean = (): boolean => false;
  private downloadIndicatorListenerKey: string = '';
  private livePresentationConnected: boolean = false;
  private liveActionSnapshot?: BrowserBottomPanelActionSnapshot = undefined;
  private toolbarRenderSnapshot?: BrowserBottomToolbarRenderSnapshot = undefined;
  private toolbarOrderRevision: number = 0;
  private toolbarMotionLayoutRevision: number = 0;
  private toolbarPresentationRevision: number = 0;
  @State private liveActionSnapshotRevision: number = 0;
  @State private liveReadingContinuationRevision: number = 0;
  @State private liveReadingContinuation: BrowserBottomPanelReadingContinuationPresentation =
    HIDDEN_BROWSER_BOTTOM_PANEL_READING_CONTINUATION;
  @State private liveAccountCapsule: BrowserBottomPanelAccountCapsulePresentation =
    HIDDEN_BROWSER_BOTTOM_PANEL_ACCOUNT_CAPSULE;
  @State private liveFloatingHeaderVisible: boolean = true;
  @State private livePanelMotionState: BrowserBottomPanelMotionState = DEFAULT_BROWSER_BOTTOM_PANEL_MOTION_STATE;
  @State private liveAddressInput: string = '';
  @State private liveAddressDisplayText: ResourceStr = '';
  @State private liveAddressPlaceholder: ResourceStr = '';
  @State private floatingHeaderTracksPanelMotion: boolean = false;
  @State private liveBottomChromePresentation: BrowserBottomChromePresentation =
    DEFAULT_BROWSER_BOTTOM_CHROME_PRESENTATION;
  @Prop
  @Watch('syncPanelMotionStateFromProp')
  panelMotionState: BrowserBottomPanelMotionState = DEFAULT_BROWSER_BOTTOM_PANEL_MOTION_STATE;
  private requestedAddressFocused: boolean = false;
  presentationChannel: BrowserBottomPanelPresentationChannel = new BrowserBottomPanelPresentationChannel();
  @Prop privateMode: boolean = false;
  @Prop appProxyActive: boolean = false;
  @Prop liveBackdropBlurSuppressed: boolean = false;
  @Prop actionInput: BrowserBottomAddressPanelBuildInput = buildDefaultBrowserBottomAddressPanelActionInput();
  @Prop addressEditable: boolean = true;
  @Prop @Watch('invalidateToolbarPresentationSnapshot') viewerInfoActionEnabled: boolean = false;
  @Prop
  @Watch('syncBottomChromePresentationFromProp')
  bottomChromePresentation: BrowserBottomChromePresentation = DEFAULT_BROWSER_BOTTOM_CHROME_PRESENTATION;
  @Prop centerActionEnabled: boolean = false;
  @Prop centerActionIcon: Resource = $r('sys.symbol.plus');
  @Prop centerActionText: string = '';
  @Prop centerActionAccessibilityText: Resource = $r('app.string.bottom_panel_center_action');
  @Prop homeSuggestions: SearchSuggestion[] = [];
  @Prop homeSuggestionsVisible: boolean = false;
  @Prop currentTabSuggestionRefId: string = '';
  @Prop primaryActionOverrides?: BrowserBottomAddressPanelAction[] = undefined;
  @Prop secondaryActionOverrides?: BrowserBottomAddressPanelAction[] = undefined;
  @Prop quickActionOverrides?: BrowserBottomAddressPanelAction[] = undefined;
  @Prop @Watch('invalidateToolbarPresentationSnapshot') quickActionsOnly: boolean = false;
  @Prop responsiveState: BrowserBottomPanelResponsiveState = DEFAULT_BROWSER_BOTTOM_PANEL_RESPONSIVE_STATE;
  @Prop toolbarActionRevision: number = 0;
  @Prop toolbarLayoutRevision: number = 0;
  /** Window top safe inset, forwarded to the chrome renderer that bounds the search-engine popup. */
  @Prop topSafeInsetVp: number = 0;
  /** Hides the floating bar while a replacement chrome frame owns the same actions. */
  @Prop restingChromeSuppressed: boolean = false;
  @Prop
  @Watch('syncToolbarSystemSheetRequest')
  toolbarSystemSheetRequested: boolean = false;
  // A monotonically increasing request version forces a re-open even while the
  // requested flag is already true (fast close-then-reopen), which a flag alone
  // cannot signal to a component whose local Sheet state was reset by dismissal.
  @Prop
  @Watch('syncToolbarSystemSheetRequest')
  toolbarSystemSheetRequestVersion: number = 0;
  /**
   * One-shot open of the floating toolbar search, same as tapping its address field.
   * A centered or minimal homepage uses this when that toolbar is the selected chrome.
   */
  @Prop
  @Watch('syncFloatingToolbarSearchOpenRequest')
  floatingToolbarSearchOpenRequestVersion: number = 0;
  /**
   * The middle bar's upward drag asked for the tab overview.
   *
   * The overview is opened exactly as the toolbar's own 标签页 button opens it; only the way it was
   * asked for differs. There is no finger-driven pull: an upward drag on the middle bar is a second
   * trigger for the same screen, not a second way to animate it.
   */
  onOpenTabsOverview: () => void = () => {};
  /** Latched for one gesture once the middle bar's upward drag has asked for the tab overview. */
  private tabsOverviewMiddleBarGestureTriggered: boolean = false;
  private entryGesturePolicy: BrowserTabsOverviewEntryGesturePolicy =
    new BrowserTabsOverviewEntryGesturePolicy();
  @Prop tabSwipeEnabled: boolean = false;
  @Prop tabSwipeActive: boolean = false;
  @Prop tabSwipeOffsetRatio: number = 0;
  @Prop tabSwipeTargetAddress: string = '';
  @Prop tabSwipeDirection: number = 0;
  onTabSwipe: (event: BrowserAddressBarTabSwipeEvent) => void = (_event: BrowserAddressBarTabSwipeEvent) => {};
  @Prop activeDownloadIndicatorEnabled: boolean = true;
  onPanelDetentChange: (detent: HomeSearchPanelDetent) => void = (_detent: HomeSearchPanelDetent) => {};
  onPanelGestureFrame: (frame: BrowserBottomAddressPanelGestureFrame) => void =
    (_frame: BrowserBottomAddressPanelGestureFrame) => {};
  onPanelVisualHeightChange: (panelHeight: number, expandedHeight: number) => void =
    (_panelHeight: number, _expandedHeight: number) => {};
  onPresentationHostReady: (hostHeight: number) => void = (_hostHeight: number) => {};
  onPanelDragEnd: (panelHeight: number, targetDetent: HomeSearchPanelDetent) => void =
    (_panelHeight: number, _targetDetent: HomeSearchPanelDetent) => {};
  onPanelDragEndIntercept:
    (panelHeight: number, targetDetent: HomeSearchPanelDetent, offsetY: number,
      source: BrowserBottomChromeGestureSource) =>
    BrowserDetentBottomPanelGestureInterceptTarget =
    (_panelHeight: number, _targetDetent: HomeSearchPanelDetent, _offsetY: number,
      _source: BrowserBottomChromeGestureSource) => undefined;
  onPanelSettled: (detent: HomeSearchPanelDetent) => void = (_detent: HomeSearchPanelDetent) => {};
  onPresentationHostDisconnected: () => void = () => {};
  onAddressFocusPrepare: () => void = () => {};
  onAddressFocusStateChange: (focused: boolean) => void = (_focused: boolean) => {};
  onAddressChange: (value: string) => void = (_value: string) => {};
  onAddressSubmit: (rawInput: string) => void = (_rawInput: string) => {};
  onAddressContextAction: (action: BrowserBottomAddressContextAction) => void =
    (_action: BrowserBottomAddressContextAction) => {};
  onExternalAppSearch: (targetId: ExternalAppSearchTargetId, query: string) => void =
    (_targetId: ExternalAppSearchTargetId, _query: string) => {};
  onHeaderAction: (actionId: string) => void = (_actionId: string) => {};
  onToolbarLongPress: (slotId: string) => void = (_slotId: string) => {};
  onOpenSuggestion: (suggestion: SearchSuggestion) => void = (_suggestion: SearchSuggestion) => {};
  onDeleteHistorySuggestion: (suggestion: SearchSuggestion) => void = (_suggestion: SearchSuggestion) => {};
  onSearchBlankAreaBack: () => void = () => {};
  onToolbarSystemSheetUnavailable: () => void = () => {};
  onToolbarSystemSheetOpened: (instanceToken: number) => void = (_instanceToken: number) => {};
  onToolbarSystemSheetDismissed: (instanceToken: number) => void = (_instanceToken: number) => {};
  onSelectSearchEngine: (engineId: SearchEngineId) => void = (_engineId: SearchEngineId) => {};
  onHomeRevealSuggestions: () => void = () => {};
  onHomeDismiss: () => void = () => {};
  onAction: (actionId: BrowserBottomAddressPanelActionId) => void = (_actionId: BrowserBottomAddressPanelActionId) => {};
  // The Shell answers this from the fixed action application so this UI shell does not own
  // which actions replace the page. A page-replacing Sheet action may dispatch in the tap
  // frame instead of waiting for the Sheet's dismiss animation; in-shell surfaces keep the
  // dismissal gate because their own sheet or overlay would collide with the closing Sheet.
  onShouldDispatchSheetActionImmediately: (actionId: BrowserBottomAddressPanelActionId) => boolean =
    (_actionId: BrowserBottomAddressPanelActionId) => false;
  onContinueReading: () => void = (): void => {};
  onAccountCapsule: () => void = (): void => {};
  onKeyboardResizeSessionBegin: () => void = () => {};
  onKeyboardResizeSessionEnd: () => void = () => {};

  aboutToAppear(): void {
    this.toolbarParkedActionIds = this.readStoredParkedActionIds();
    this.handledFloatingToolbarSearchOpenRequestVersion = this.floatingToolbarSearchOpenRequestVersion;
    this.floatingToolbarSearchRequestReady = true;
    this.requestedAddressFocused = false;
    this.addressInputActuallyFocused = false;
    let retainedAddressFocused = false;
    const retainedPresentation = this.presentationChannel.current();
    if (retainedPresentation !== undefined) {
      this.livePresentationConnected = true;
      retainedAddressFocused = retainedPresentation.addressFocused;
      this.applyLivePanelMotionState(retainedPresentation.panelMotionState);
      this.applyBottomChromePresentation(retainedPresentation.bottomChromePresentation);
      this.applyLiveActionSnapshot(retainedPresentation.actionSnapshot);
      this.applyReadingContinuation(retainedPresentation.readingContinuation);
      this.applyAccountCapsule(retainedPresentation.accountCapsule);
      this.liveFloatingHeaderVisible = retainedPresentation.floatingHeaderVisible;
    } else {
      this.livePresentationConnected = false;
      this.applyLivePanelMotionState(this.panelMotionState);
      this.applyBottomChromePresentation(this.bottomChromePresentation);
    }
    this.lastChromeHeaderPresentation = this.liveBottomChromePresentation.headerPresentation;
    this.lastChromeContentPresentation = this.liveBottomChromePresentation.contentPresentation;
    this.syncAddressInputAdapterFromPresentation();
    this.syncPanelMotionState();
    this.requestedAddressFocused = retainedAddressFocused;
    this.syncRequestedAddressFocused();
    this.disconnectPresentationChannel = this.presentationChannel.connect(this.presentationListener);
    this.bindActiveDownloadIndicator();
    // A custom homepage can ask for the toolbar while the panel host is still
    // being mounted for it. Defer one frame so the Sheet binds after this
    // component has laid out, then honor the pending request.
    try {
      this.getUIContext().postFrameCallback(new BrowserBottomAddressPanelDeferredTaskFrameCallback((): void => {
        this.syncToolbarSystemSheetRequest();
      }));
    } catch (_error) {
      this.syncToolbarSystemSheetRequest();
    }
  }

  aboutToDisappear(): void {
    this.floatingToolbarSearchRequestReady = false;
    this.onPresentationHostDisconnected();
    const ownsLivePresentation = this.disconnectPresentationChannel();
    this.disconnectPresentationChannel = (): boolean => false;
    this.unbindActiveDownloadIndicator();
    this.livePresentationConnected = false;
    this.clearAddressFocusTimeout();
    this.clearAddressSelectAllTimeout();
    this.clearAddressBlurRequest();
    this.clearHeaderButtonsEnterRequest();
    this.clearPanelDetentNotification();
    this.clearFloatingActionContentEntry();
    this.clearFloatingActionGestureReveal();
    this.clearFloatingActionContentExitBarrier();
    this.resetQuickActionReorderState();
    this.preserveExpandedBackdropForActiveToolbarGesture = false;
    this.suppressBackdropForActiveToolbarSheetGesture = false;
    this.floatingActionSurfacePrepared = false;
    this.toolbarSystemSheetVisible = false;
    this.toolbarSystemSheetDetentSelection = 0;
    this.clearToolbarSystemSheetPresentationLock();
    this.toolbarSystemSheetEditing = false;
    this.resetToolbarAddSheet();
    this.pendingToolbarSystemSheetAction = undefined;
    this.floatingActionContentSettled = false;
    this.floatingActionContentGestureRevealed = false;
    this.floatingHeaderTracksPanelMotion = false;
    this.homeDismissAfterLowSettlePending = false;
    this.releaseAddressFocusSessionIfOwned(ownsLivePresentation);
  }

  build() {
    Stack() {
      BrowserDetentBottomPanel({
        mode: 'overlay',
        motionState: this.buildDetentMotionState(),
        deferLowDetentChangeUntilSettled: this.shouldDeferLowDetentChangeUntilSettled(),
        floatingBlocksEnabled: true,
        floatingLayoutMode: this.resolveFloatingLayoutMode(),
        floatingExpandedContentPrepared: this.shouldPrepareFloatingActionSurface(),
        floatingExpandedContentVisible: this.shouldMountFloatingActionSurface(),
        floatingExpandedContentBodyVisible: this.shouldMountFloatingActionContent(),
        floatingExpandedContentGeometryLocked: this.floatingActionContentGestureRevealed,
        floatingContentFirstCollapseEnabled: this.shouldSequenceFloatingActionContentExit(),
        floatingContentFirstCollapseActive: this.floatingActionContentExitActive,
        floatingExpandedContentHeight: this.resolveFloatingActionSurfaceHeight(),
        floatingOverlayPanEnabled: this.resolveFloatingLayoutMode() === 'input' &&
          this.isExpandedPanelDetent(this.panelDetent) &&
          !this.quickActionReorderActive,
        floatingHeaderPanEnabled: !this.tabSwipeActive && (this.resolveFloatingLayoutMode() === 'input' ||
          this.shouldUseThreeBlockBottomChrome()),
        floatingExpandedSurfaceCoversHeader: this.shouldRenderFloatingActionSurface(),
        floatingExpandedSurfaceCoverProgress: this.resolveToolbarSurfaceTransitionState().surfaceCoverProgress,
        floatingExpandedSurfaceChromeVisible: false,
        floatingExpandedHeaderHorizontalInset: this.shouldUseThreeBlockBottomChrome() ? 0 :
          this.resolveFloatingExpandedHeaderHorizontalInset(),
        floatingTopContentVisible: this.shouldReserveFloatingSuggestionPanelHeight(),
        floatingTopContentHeight: this.resolveFloatingSuggestionPanelHeight(),
        floatingContentRenderKey: this.liveBottomChromePresentation.contentPresentation,
        // Suggestion rows sit on the full-screen search page background. A plate here would make
        // the background look like it belongs only to the history block.
        floatingTopSurfaceChromeVisible: false,
        floatingHeaderChromeVisible: !this.shouldUseThreeBlockBottomChrome(),
        floatingHeaderPresentationOpacity: this.resolveFloatingHeaderPresentationOpacity(),
        floatingHeaderInteractionEnabled: !this.restingChromeSuppressed &&
          this.resolveFloatingHeaderPresentationOpacity() > 0.05,
        floatingHeaderHorizontalPadding: this.responsiveState.floatingHeaderHorizontalPadding,
        floatingHeaderInteractionWidth: this.resolveFloatingHeaderInteractionWidth(),
        floatingHeaderInteractionHeight: this.resolveFloatingHeaderInteractionHeight(),
        floatingHeaderInteractionOffsetY: this.resolveFloatingHeaderInteractionOffsetY(),
        floatingHeaderTracksPanelMotion: this.floatingHeaderTracksPanelMotion,
        liveBackdropBlurSuppressed: this.liveBackdropBlurSuppressed,
        panelWidth: this.responsiveState.panelWidth,
        panelOffsetX: this.responsiveState.panelOffsetX,
        lightweightCollapsedMotion: this.shouldUseLightweightCollapsedSearchMotion(),
        onDetentChange: (detent: HomeSearchPanelDetent) => {
          this.applyPanelDetent(detent, false, this.shouldDeferRequestedPanelDetentNotification(detent));
        },
        onPanelGestureFrame: (frame: BrowserDetentBottomPanelGestureFrame) => {
          if (frame.phase === 'start') {
            this.tabsOverviewMiddleBarGestureTriggered = false;
            this.panelVerticalMotionActive = true;
            this.clearFloatingActionGestureReveal();
            this.floatingActionContentGestureRevealed = false;
            this.preserveExpandedBackdropForActiveToolbarGesture =
              this.toolbarExpansionViewModel.shouldPreserveExpandedBackdropDuringGesture(this.toolbarExpansionStage);
            this.activeChromeGestureSource = this.isExpandedPanelDetent(this.panelDetent) ? 'none' :
              this.resolveBottomChromeGestureSource(frame.startX, frame.panelWidth);
            this.suppressBackdropForActiveToolbarSheetGesture =
              this.shouldSuppressBackdropForToolbarSystemSheetGesture(this.activeChromeGestureSource);
            this.floatingHeaderTracksPanelMotion =
              this.activeChromeGestureSource === 'leading-outer' ||
                this.activeChromeGestureSource === 'trailing-outer';
            this.activeChromeGestureMiddlePanelHeight = this.resolveMiddlePanelHeight();
            this.floatingActionSurfacePrepared = this.activeChromeGestureSource === 'center-capsule' &&
              this.shouldRenderFloatingActionSurface();
          }
          if (frame.phase === 'update' && this.shouldOpenTabsOverviewFromMiddleBar(frame.offsetY)) {
            this.beginMiddleBarTabsOverviewGesture();
          }
          if (frame.phase === 'update' && !this.tabsOverviewMiddleBarGestureTriggered &&
            this.isExpandedPanelDetent(this.panelDetent) &&
            this.toolbarExpansionStage === 'preview' &&
            frame.offsetY > 0 &&
            this.floatingActionContentSettled) {
            this.beginFloatingActionContentExit();
          }
          this.syncPanelDragHeight(frame);
          if (!this.tabsOverviewMiddleBarGestureTriggered &&
            !this.preserveExpandedBackdropForActiveToolbarGesture &&
            !this.suppressBackdropForActiveToolbarSheetGesture &&
            !this.floatingActionContentExitActive) {
            this.onPanelGestureFrame({
              phase: frame.phase,
              panelHeight: frame.panelHeight,
              offsetY: frame.offsetY,
              source: this.activeChromeGestureSource,
              middlePanelHeight: this.activeChromeGestureMiddlePanelHeight
            });
          }
          if (frame.phase === 'update' && !this.tabsOverviewMiddleBarGestureTriggered) {
            this.scheduleFloatingActionContentRevealAtBackdropThreshold(frame.offsetY);
          }
        },
        onPanelVisualHeightChange: (panelHeight: number) => {
          if (!this.preserveExpandedBackdropForActiveToolbarGesture &&
            !this.suppressBackdropForActiveToolbarSheetGesture &&
            !this.floatingActionContentExitActive) {
            this.onPanelVisualHeightChange(panelHeight, this.resolveMiddlePanelHeight());
          }
        },
        onHostGeometryReady: (_hostWidth: number, hostHeight: number) => {
          this.onPresentationHostReady(hostHeight);
        },
        onPanelGestureEnd: (panelHeight: number, targetDetent: HomeSearchPanelDetent) => {
          this.clearFloatingActionGestureReveal();
          this.panelDragHeight = panelHeight;
          this.onPanelDragEnd(panelHeight, targetDetent);
          if (targetDetent !== 'middle') {
            this.floatingActionContentGestureRevealed = false;
          }
          this.preserveExpandedBackdropForActiveToolbarGesture = false;
          this.suppressBackdropForActiveToolbarSheetGesture = false;
          this.floatingActionSurfacePrepared = false;
          this.activeChromeGestureMiddlePanelHeight = 0;
          this.tabsOverviewMiddleBarGestureTriggered = false;
        },
        onPanelGestureEndIntercept: (
          panelHeight: number,
          targetDetent: HomeSearchPanelDetent,
          offsetY: number,
          startX: number,
          panelWidth: number
        ) => {
          void startX;
          void panelWidth;
          const source = this.activeChromeGestureSource;
          this.activeChromeGestureSource = 'none';
          // The middle bar's swipe-up decision owns the whole gesture, release included. A flick can
          // reach its release with no update frame in between, so the decision is taken here as well
          // instead of trusting the per-frame trigger to have run.
          if (this.resolveMiddleBarSwipeUpTarget(source, offsetY) === 'tabs_overview') {
            this.beginMiddleBarTabsOverviewGesture();
            return 'low';
          }
          if (this.preserveExpandedBackdropForActiveToolbarGesture) {
            return undefined;
          }
          if (this.shouldOpenToolbarSystemSheetFromGesture(targetDetent, offsetY, source)) {
            this.openToolbarSystemSheet();
            return 'low';
          }
          return this.onPanelDragEndIntercept(panelHeight, targetDetent, offsetY, source);
        },
        onPanelGestureRelease: (
          _panelHeight: number,
          targetDetent: HomeSearchPanelDetent,
          offsetY: number,
          velocityY: number
        ): BrowserDetentBottomPanelGestureReleaseDisposition => {
          void targetDetent;
          void offsetY;
          void velocityY;
          return 'default';
        },
        onExpandToMiddle: () => {
          if (!this.livePanelMotionState.panelExpansionEnabled) {
            this.applyPanelDetent('low');
            return;
          }
          if (this.isHomeHeaderMode()) {
            this.onHomeRevealSuggestions();
          }
        },
        onCollapse: () => {
          if (this.isHomeHeaderMode()) {
            if (this.shouldDeferHomeDismissUntilLowSettle()) {
              this.homeDismissAfterLowSettlePending = true;
              return;
            }
            this.applyAddressFocusState(false, true);
            this.onHomeDismiss();
            return;
          }
          this.applyAddressFocusState(false, true);
        },
        onPanelSettled: (detent: HomeSearchPanelDetent) => {
          this.handleDetentPanelSettled(detent);
          this.floatingHeaderTracksPanelMotion = false;
        },
        floatingTopContent: () => {
          this.buildFloatingSuggestionContent()
        },
        header: () => {
          this.buildAddressHeader()
        },
        expandedContent: () => {
          this.buildExpandedContent()
        }
      })
      .width('100%')
      .height('100%')
      .opacity(this.restingChromeSuppressed ? 0 : 1)
      .hitTestBehavior(this.restingChromeSuppressed ? HitTestMode.None : HitTestMode.Transparent)

    }
    .width('100%')
    .height('100%')
    .hitTestBehavior(HitTestMode.Transparent)
    .bindSheet($$this.toolbarSystemSheetVisible, this.buildToolbarSystemSheet(),
      this.buildToolbarSystemSheetOptions())
  }

  private buildToolbarSystemSheetOptions(): SheetOptions {
    const layoutState = this.resolveToolbarRenderSnapshot().layoutState;
    const previewHeight = this.resolveToolbarSystemSheetPreviewHeight(layoutState);
    const fullHeight = this.resolveToolbarSystemSheetFullHeight(layoutState);
    const options: SheetOptions = {
      preferType: SheetType.BOTTOM,
      height: fullHeight,
      detents: [previewHeight, fullHeight],
      detentSelection: this.toolbarSystemSheetEditing ? fullHeight :
        this.toolbarSystemSheetDetentSelection > 0 ?
          this.toolbarSystemSheetDetentSelection : previewHeight,
      scrollSizeMode: ScrollSizeMode.CONTINUOUS,
      dragBar: true,
      showClose: false,
      backgroundColor: this.storedPageBackgroundColor,
      blurStyle: BlurStyle.NONE,
      radiusRenderStrategy: RenderStrategy.OFFSCREEN,
      onWillDismiss: (action: DismissSheetAction): void => {
        // Editing is an inner state of the open sheet. System back leaves that state and
        // returns the sheet to its resting detent instead of closing it.
        if (action.reason === DismissReason.PRESS_BACK && this.toolbarAddSheetVisible) {
          this.closeToolbarAddSheet();
          return;
        }
        if (action.reason === DismissReason.PRESS_BACK && this.toolbarSystemSheetEditing) {
          this.exitToolbarSystemSheetEditing();
          return;
        }
        // Native interactive dismissal can finish its $$ writeback after the exit animation.
        // Clear the binding before it starts so a scrolling-page redraw cannot resubmit show=true.
        this.toolbarSystemSheetVisible = false;
        action.dismiss();
      },
      onWillSpringBackWhenDismiss: (_action: SpringBackAction): void => {
        // An interactive-dismiss handler otherwise adds a springback before drag dismissal.
        // All dismissal reasons are accepted, so preserve the native direct-close behavior.
      },
      onDisappear: (): void => {
        this.handleToolbarSystemSheetDisappear();
      }
    };
    if (this.responsiveState.aspectBreakpoint === 'wide') {
      options.width = this.resolveToolbarSystemSheetContentWidth();
    }
    return options;
  }

  @Builder
  private buildToolbarSystemSheet() {
    BrowserBottomSheetSurface({
      fullHeight: true,
      horizontalPadding: 0,
      topPadding: 0,
      bottomPadding: 0,
      surfaceColor: this.storedPageBackgroundColor
    }) {
      ForEach([this.resolveToolbarSystemSheetPresentedLayoutState()],
        (layoutState: BrowserBottomToolbarQuickActionLayoutState) => {
          Stack({ alignContent: Alignment.Bottom }) {
            Column({ space: 0 }) {
              this.buildToolbarSystemSheetHeaderRow(layoutState)
              this.buildToolbarSystemSheetHeaderDivider(layoutState)
              this.buildToolbarSystemSheetActionGrid(
                this.toolbarSheetVisibleActions,
                layoutState
              )
              if (this.toolbarSystemSheetEditing) {
                this.buildToolbarEditAddCapsule()
              }
            }
            .width('100%')
            .height('100%')
            .padding({
              top: layoutState.surfaceVerticalPadding,
              bottom: layoutState.surfaceVerticalPadding
            })
            .hitTestBehavior(this.toolbarAddSheetVisible ? HitTestMode.None : HitTestMode.Default)
            if (this.toolbarAddSheetVisible) {
              this.buildToolbarParkedSheet(layoutState)
            }
          }
          .width('100%')
          .height('100%')
        }, (_layoutState: BrowserBottomToolbarQuickActionLayoutState) =>
          this.resolveToolbarSystemSheetPresentedLayoutKey())
    }
  }

  @Builder
  private buildToolbarSystemSheetHeaderRow(layoutState: BrowserBottomToolbarQuickActionLayoutState) {
    Row() {
      this.buildToolbarSystemSheetHeaderLeadingButton()
      if (this.toolbarSystemSheetEditing || this.isWebContentMode() || this.shouldShowReadingContinuation() ||
        this.shouldShowAccountCapsule()) {
        Row() {
          if (this.toolbarSystemSheetEditing) {
            this.buildToolbarSystemSheetEditingTitle()
          } else if (this.isWebContentMode()) {
            this.buildToolbarSystemSheetWebAddressCapsule()
          } else if (this.shouldShowReadingContinuation()) {
            this.buildToolbarSystemSheetReadingCapsule()
          } else {
            this.buildToolbarSystemSheetAccountCapsule()
          }
        }
        .layoutWeight(1)
        .height(WEB_BOTTOM_TOOLBAR_SHEET_READING_CAPSULE_HEIGHT)
        .margin({
          left: WEB_BOTTOM_TOOLBAR_SHEET_READING_CAPSULE_GAP,
          right: WEB_BOTTOM_TOOLBAR_SHEET_READING_CAPSULE_GAP
        })
      } else {
        Blank().layoutWeight(1)
      }
      this.buildToolbarSystemSheetHeaderTrailingButton()
    }
    .width('100%')
    .height(WEB_BOTTOM_TOOLBAR_SHEET_HEADER_ROW_HEIGHT)
    .justifyContent(FlexAlign.SpaceBetween)
    .alignItems(VerticalAlign.Center)
    .padding({
      left: this.resolveToolbarSystemSheetHeaderEdgeInset(layoutState),
      right: this.resolveToolbarSystemSheetHeaderEdgeInset(layoutState)
    })
  }

  @Builder
  private buildToolbarSystemSheetHeaderDivider(layoutState: BrowserBottomToolbarQuickActionLayoutState) {
    // The button grid adds its own top padding below this slot, so the line has to sit
    // at the midpoint of both gaps, not the center of this slot alone.
    Column() {
      Row()
        .width('100%')
        .height('1px')
        .backgroundColor(this.storedDividerColor)
    }
    .width('100%')
    .height(WEB_BOTTOM_TOOLBAR_SHEET_HEADER_BOTTOM_GAP)
    .justifyContent(FlexAlign.Start)
    .padding({
      top: (WEB_BOTTOM_TOOLBAR_SHEET_HEADER_BOTTOM_GAP + layoutState.groupVerticalPadding) / 2,
      left: this.resolveToolbarSystemSheetHeaderEdgeInset(layoutState),
      right: this.resolveToolbarSystemSheetHeaderEdgeInset(layoutState)
    })
  }

  @Builder
  private buildToolbarSystemSheetHeaderLeadingButton() {
    if (this.toolbarSystemSheetEditing) {
      this.buildToolbarSystemSheetHeaderButton('browser.toolbar.back', 'browser.toolbar.back', (): void => {
        this.exitToolbarSystemSheetEditing();
      })
    } else {
      this.buildToolbarSystemSheetHeaderButton('browser.toolbar.edit', 'browser.toolbar.edit', (): void => {
        this.enterToolbarSystemSheetEditing();
      })
    }
  }

  @Builder
  private buildToolbarSystemSheetHeaderTrailingButton() {
    if (this.toolbarSystemSheetEditing) {
      this.buildToolbarSystemSheetHeaderButton('toolbar.sheet.done', undefined, (): void => {
        this.exitToolbarSystemSheetEditing();
      })
    } else {
      this.buildToolbarSystemSheetHeaderButton('browser.shortcut.settings', 'browser.shortcut.settings', (): void => {
        this.openAppSettingsFromToolbarSheetHeader();
      })
    }
  }

  @Builder
  private buildToolbarSystemSheetReadingCapsule() {
    Button({ type: ButtonType.Normal }) {
      Row({ space: 8 }) {
        AiraIcon({
          airaIconId: 'browser.toolbar.reader',
          iconSize: WEB_BOTTOM_TOOLBAR_SHEET_READING_CAPSULE_ICON_SIZE,
          iconColor: this.resolveItemTextColor(true)
        })
        Text(this.liveReadingContinuation.title)
          .layoutWeight(1)
          .fontSize(15)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.resolveItemTextColor(true))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        if (this.liveReadingContinuation.loading) {
          LoadingProgress()
            .width(WEB_BOTTOM_TOOLBAR_SHEET_READING_CAPSULE_ICON_SIZE)
            .height(WEB_BOTTOM_TOOLBAR_SHEET_READING_CAPSULE_ICON_SIZE)
            .color(this.resolveItemTextColor(true))
        } else {
          AiraIcon({
            airaIconId: 'browser.toolbar.back',
            iconSize: WEB_BOTTOM_TOOLBAR_SHEET_READING_CAPSULE_ICON_SIZE,
            iconColor: this.resolveItemTextColor(true)
          })
            .rotate({ angle: 180 })
        }
      }
      .width('100%')
      .height('100%')
      .padding({ left: 12, right: 10 })
      .alignItems(VerticalAlign.Center)
    }
    .width('100%')
    .height(WEB_BOTTOM_TOOLBAR_SHEET_READING_CAPSULE_HEIGHT)
    .padding(0)
    .backgroundColor(resolveBrowserBottomToolbarSheetActionColor(this.resolveNeutralThemeMode()))
    .borderRadius(WEB_BOTTOM_TOOLBAR_SHEET_ACTION_CORNER_RADIUS)
    .stateEffect(false)
    .enabled(!this.liveReadingContinuation.loading)
    .accessibilityText(bottomPanelContinueReadingA11y(this.liveReadingContinuation.title))
    .onClick((): void => {
      this.onContinueReading();
    })
  }

  @Builder
  private buildToolbarSystemSheetAccountCapsule() {
    Button({ type: ButtonType.Normal }) {
      Row({ space: 10 }) {
        this.buildToolbarSystemSheetAccountAvatar()
        // Name and badge form one leading group so the tier reads as part of the name. The group
        // takes the space between the avatar and the chevron, and only the name shrinks with an
        // ellipsis, so a long nickname can never push the badge out of the capsule. No layoutWeight
        // child may live in this Row: a single weighted sibling disables flexShrink layout for the
        // whole container, the name stops shrinking, and the badge is pushed out again.
        Row({ space: 6 }) {
          Text(this.liveAccountCapsule.label)
            .fontSize(15)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.resolveItemTextColor(true))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .constraintSize({ maxWidth: WEB_BOTTOM_TOOLBAR_SHEET_ACCOUNT_NAME_MAX_WIDTH })
            .flexShrink(1)
          if (this.liveAccountCapsule.membershipBadge !== 'none') {
            // The badge keeps its full size; only the name gives way.
            Row() {
              SettingsMembershipBadge({ kind: this.liveAccountCapsule.membershipBadge })
            }
            .flexShrink(0)
          }
        }
        .layoutWeight(1)
        .alignItems(VerticalAlign.Center)
        AiraIcon({
          airaIconId: 'browser.toolbar.chevronRight',
          iconSize: WEB_BOTTOM_TOOLBAR_SHEET_ACCOUNT_CHEVRON_SIZE,
          iconColor: this.resolveItemTextColor(false)
        })
      }
      .width('100%')
      .height('100%')
      .padding({ left: 6, right: 10 })
      .alignItems(VerticalAlign.Center)
    }
    .width('100%')
    .height(WEB_BOTTOM_TOOLBAR_SHEET_READING_CAPSULE_HEIGHT)
    .padding(0)
    .backgroundColor(resolveBrowserBottomToolbarSheetActionColor(this.resolveNeutralThemeMode()))
    .borderRadius(WEB_BOTTOM_TOOLBAR_SHEET_ACTION_CORNER_RADIUS)
    .stateEffect(false)
    .accessibilityText(bottomPanelAccountCapsuleA11y(this.liveAccountCapsule.label))
    .onClick((): void => {
      this.onAccountCapsule();
    })
  }

  /**
   * A photo when there is one, otherwise the neutral person placeholder.
   *
   * Signed out and Community both land here with an empty uri, which is what makes them read as the
   * same placeholder rather than as a missing image.
   */
  @Builder
  private buildToolbarSystemSheetAccountAvatar() {
    Stack({ alignContent: Alignment.Center }) {
      if (this.liveAccountCapsule.avatarUri.trim().length > 0) {
        Image(this.liveAccountCapsule.avatarUri)
          .width(WEB_BOTTOM_TOOLBAR_SHEET_ACCOUNT_AVATAR_SIZE)
          .height(WEB_BOTTOM_TOOLBAR_SHEET_ACCOUNT_AVATAR_SIZE)
          .borderRadius(WEB_BOTTOM_TOOLBAR_SHEET_ACCOUNT_AVATAR_CORNER_RADIUS)
          .clip(true)
          .objectFit(ImageFit.Cover)
      } else {
        AiraIcon({
          airaIconId: 'browser.toolbar.account',
          iconSize: WEB_BOTTOM_TOOLBAR_SHEET_ACCOUNT_AVATAR_ICON_SIZE,
          iconColor: this.resolveItemTextColor(true)
        })
      }
    }
    .width(WEB_BOTTOM_TOOLBAR_SHEET_ACCOUNT_AVATAR_SIZE)
    .height(WEB_BOTTOM_TOOLBAR_SHEET_ACCOUNT_AVATAR_SIZE)
    .borderRadius(WEB_BOTTOM_TOOLBAR_SHEET_ACCOUNT_AVATAR_CORNER_RADIUS)
    .backgroundColor(resolveBrowserBottomToolbarSheetActionColor(this.resolveNeutralThemeMode()))
    .clip(true)
  }

  @Builder
  private buildToolbarSystemSheetWebAddressCapsule() {
    Row() {
      Button({ type: ButtonType.Normal }) {
        AiraIcon({
          airaIconId: 'browser.toolbar.userScripts',
          iconSize: WEB_BOTTOM_TOOLBAR_SHEET_READING_CAPSULE_ICON_SIZE,
          iconColor: this.resolveItemTextColor(true)
        })
      }
      .width(WEB_BOTTOM_TOOLBAR_SHEET_READING_CAPSULE_HEIGHT)
      .height(WEB_BOTTOM_TOOLBAR_SHEET_READING_CAPSULE_HEIGHT)
      .padding(0)
      .backgroundColor(Color.Transparent)
      .borderRadius(WEB_BOTTOM_TOOLBAR_SHEET_READING_CAPSULE_HEIGHT / 2)
      .stateEffect(false)
      .onClick((): void => {
        this.dispatchToolbarSystemSheetHeaderAction('scripts');
      })
      Button({ type: ButtonType.Normal }) {
        Text(this.getAddressText())
          .width('100%')
          .fontSize(15)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.resolveItemTextColor(true))
          .textAlign(TextAlign.Center)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .layoutWeight(1)
      .height(WEB_BOTTOM_TOOLBAR_SHEET_READING_CAPSULE_HEIGHT)
      .padding(0)
      .backgroundColor(Color.Transparent)
      .stateEffect(false)
      .onClick((): void => {
        this.openToolbarSystemSheetSiteInfo();
      })
      Button({ type: ButtonType.Normal }) {
        AiraIcon({
          airaIconId: 'browser.toolbar.actionTranslate',
          iconSize: WEB_BOTTOM_TOOLBAR_SHEET_READING_CAPSULE_ICON_SIZE,
          iconColor: this.resolveItemTextColor(true)
        })
      }
      .width(WEB_BOTTOM_TOOLBAR_SHEET_READING_CAPSULE_HEIGHT)
      .height(WEB_BOTTOM_TOOLBAR_SHEET_READING_CAPSULE_HEIGHT)
      .padding(0)
      .backgroundColor(Color.Transparent)
      .borderRadius(WEB_BOTTOM_TOOLBAR_SHEET_READING_CAPSULE_HEIGHT / 2)
      .stateEffect(false)
      .onClick((): void => {
        this.dispatchToolbarSystemSheetHeaderAction('translate');
      })
    }
    .width('100%')
    .height(WEB_BOTTOM_TOOLBAR_SHEET_READING_CAPSULE_HEIGHT)
    .padding({ left: 4, right: 4 })
    .alignItems(VerticalAlign.Center)
    .backgroundColor(resolveBrowserBottomToolbarSheetActionColor(this.resolveNeutralThemeMode()))
    .borderRadius(WEB_BOTTOM_TOOLBAR_SHEET_ACTION_CORNER_RADIUS)
  }

  private dispatchToolbarSystemSheetHeaderAction(actionId: BrowserBottomAddressPanelActionId): void {
    this.pendingToolbarSystemSheetAction = undefined;
    this.toolbarSystemSheetVisible = false;
    this.onAction(actionId);
  }

  private openToolbarSystemSheetSiteInfo(): void {
    const action = this.viewModel.buildQuickActionsByLayout(this.buildActionInput(), {
      primaryActionIds: ['siteInfo'],
      secondaryActionIds: []
    }).find((item: BrowserBottomAddressPanelAction): boolean => item.id === 'siteInfo');
    if (action === undefined) {
      return;
    }
    this.requestToolbarSystemSheetAction(action);
  }

  @Builder
  private buildToolbarSystemSheetEditingTitle() {
    Text($r('app.string.bottom_panel_edit_toolbar'))
      .width('100%')
      .fontSize(22)
      .fontWeight(FontWeight.Bold)
      .fontColor(this.resolveItemTextColor(true))
      .textAlign(TextAlign.Center)
      .maxLines(1)
      .textOverflow({ overflow: TextOverflow.Ellipsis })
  }

  @Builder
  private buildToolbarSystemSheetHeaderButton(
    pressKey: string,
    iconId: AiraRenderableIconId | undefined,
    onHeaderAction: () => void
  ) {
    Button() {
      if (iconId === undefined) {
        this.buildToolbarSystemSheetHeaderCheckIcon()
      } else {
        AiraIcon({
          airaIconId: iconId,
          iconSize: WEB_BOTTOM_TOOLBAR_SHEET_HEADER_ICON_SIZE,
          iconColor: resolveBrowserBottomExpandedToolbarActionIconColor(this.resolveNeutralThemeMode())
        })
      }
    }
    .width(WEB_BOTTOM_TOOLBAR_SHEET_HEADER_BUTTON_SIZE)
    .height(WEB_BOTTOM_TOOLBAR_SHEET_HEADER_BUTTON_SIZE)
    .type(ButtonType.Normal)
    .borderRadius(WEB_BOTTOM_TOOLBAR_SHEET_ACTION_CORNER_RADIUS)
    .padding(0)
    .backgroundColor(resolveBrowserBottomToolbarSheetActionColor(this.resolveNeutralThemeMode()))
    .stateEffect(false)
    .scale({
      x: this.resolveToolbarSystemSheetHeaderPressedScale(pressKey),
      y: this.resolveToolbarSystemSheetHeaderPressedScale(pressKey)
    })
    .animation({
      duration: this.toolbarSystemSheetHeaderPressedIconId === pressKey ?
        WEB_BOTTOM_TOOLBAR_SHEET_HEADER_PRESS_DURATION_MS :
        WEB_BOTTOM_TOOLBAR_SHEET_HEADER_RELEASE_DURATION_MS,
      curve: this.toolbarSystemSheetHeaderPressedIconId === pressKey ? Curve.EaseOut :
        WEB_BOTTOM_TOOLBAR_SHEET_HEADER_RELEASE_CURVE
    })
    .onTouch((event: TouchEvent): void => {
      this.updateToolbarSystemSheetHeaderPressed(pressKey, event.type);
    })
    .onClick((): void => {
      onHeaderAction();
    })
  }

  @Builder
  private buildToolbarSystemSheetHeaderCheckIcon() {
    Polyline()
      .width(WEB_BOTTOM_TOOLBAR_SHEET_HEADER_ICON_SIZE)
      .height(WEB_BOTTOM_TOOLBAR_SHEET_HEADER_ICON_SIZE)
      .points([[4, 11], [9, 16], [18, 6]])
      .fill(Color.Transparent)
      .stroke(resolveBrowserBottomExpandedToolbarActionIconColor(this.resolveNeutralThemeMode()))
      .strokeWidth(2)
      .strokeLineCap(LineCapStyle.Round)
      .strokeLineJoin(LineJoinStyle.Round)
  }

  private resolveToolbarSystemSheetHeaderPressedScale(pressKey: string): number {
    return this.toolbarSystemSheetHeaderPressedIconId === pressKey ?
      WEB_BOTTOM_TOOLBAR_SHEET_HEADER_PRESSED_SCALE : 1;
  }

  private updateToolbarSystemSheetHeaderPressed(pressKey: string, type: TouchType): void {
    if (type === TouchType.Down) {
      this.toolbarSystemSheetHeaderPressedIconId = pressKey;
      return;
    }
    if (type === TouchType.Up || type === TouchType.Cancel) {
      this.toolbarSystemSheetHeaderPressedIconId = '';
    }
  }

  private enterToolbarSystemSheetEditing(): void {
    const layoutState = this.resolveToolbarRenderSnapshot().layoutState;
    this.toolbarSystemSheetEditing = true;
    this.toolbarSystemSheetDetentSelection = this.resolveToolbarSystemSheetFullHeight(layoutState);
  }

  private exitToolbarSystemSheetEditing(): void {
    const layoutState = this.resolveToolbarRenderSnapshot().layoutState;
    this.toolbarSystemSheetHeaderPressedIconId = '';
    this.resetToolbarAddSheet();
    this.toolbarSystemSheetEditing = false;
    this.toolbarSystemSheetDetentSelection = this.resolveToolbarSystemSheetPreviewHeight(layoutState);
  }

  private openAppSettingsFromToolbarSheetHeader(): void {
    this.pendingToolbarSystemSheetAction = undefined;
    this.toolbarSystemSheetVisible = false;
    this.onAction('settings');
  }

  private resolveToolbarSystemSheetHeaderHeight(): number {
    return WEB_BOTTOM_TOOLBAR_SHEET_HEADER_ROW_HEIGHT + WEB_BOTTOM_TOOLBAR_SHEET_HEADER_BOTTOM_GAP;
  }

  /**
   * The single width the toolbar Sheet lays its header row and its tool grid out against.
   *
   * `options.width` sizes the native Sheet, but `BrowserBottomSheetSurface` then clamps the content
   * to its own breakpoint max width (560 / 680 / 720). Measuring against the pre-clamp width is what
   * misaligned the header: the grid lanes were narrower than the cards built for them, the cards
   * overflowed their lanes, and a centered Row of unshrinkable children collapses to leading
   * alignment — so the header sat half of the surplus inboard of every circle. Replaying the surface's
   * own clamp here keeps one answer for both.
   */
  private resolveToolbarSystemSheetContentWidth(): number {
    const sheetWidth = this.responsiveState.aspectBreakpoint === 'wide' ?
      this.resolveFloatingQuickActionLayoutWidth() : this.resolveToolbarSystemSheetHostWidth();
    const surfaceMaxWidth = this.toolbarSystemSheetResponsiveViewModel.buildState({
      containerWidth: sheetWidth,
      explicitMaxWidth: 0
    }).surfaceMaxWidth;
    if (surfaceMaxWidth <= 0) {
      return Math.max(1, sheetWidth);
    }
    return Math.max(1, Math.min(sheetWidth, surfaceMaxWidth));
  }

  /**
   * The width a bottom Sheet spans when `options.width` is unset.
   *
   * Only a `wide` aspect sets an explicit Sheet width, so every other window falls back to the
   * window itself. The floating panel is narrower than that, so using it here would undersize the
   * grid on exactly the phone layouts that currently look right.
   */
  private resolveToolbarSystemSheetHostWidth(): number {
    const viewportWidth = Math.max(0, this.responsiveState.viewportWidth);
    if (viewportWidth > 0) {
      return viewportWidth;
    }
    const panelWidth = Math.max(0, this.responsiveState.panelWidth);
    return panelWidth > 0 ? panelWidth : this.resolveFloatingQuickActionLayoutWidth();
  }

  private resolveToolbarSystemSheetHeaderContentWidth(): number {
    return this.toolbarSheetContentWidth > 0 ? this.toolbarSheetContentWidth :
      this.resolveToolbarSystemSheetContentWidth();
  }

  // Left and right buttons share the outer edges of the first and last tool circles.
  // The middle capsule is the only piece that stretches.
  private resolveToolbarSystemSheetHeaderEdgeInset(
    layoutState: BrowserBottomToolbarQuickActionLayoutState
  ): number {
    const columnCount = Math.max(1, Math.floor(layoutState.columnCount));
    const columnGap = Math.max(0, layoutState.columnGap);
    const horizontalPadding = BROWSER_BOTTOM_QUICK_ACTION_GROUP_HORIZONTAL_PADDING * 2;
    const laneWidth = (this.resolveToolbarSystemSheetHeaderContentWidth() - horizontalPadding -
      Math.max(0, columnCount - 1) * columnGap) / columnCount;
    const buttonSize = this.resolveToolbarSystemSheetButtonSize(layoutState);
    return Math.max(0, BROWSER_BOTTOM_QUICK_ACTION_GROUP_HORIZONTAL_PADDING + (laneWidth - buttonSize) / 2);
  }

  private resolveToolbarSystemSheetPresentedLayoutState(): BrowserBottomToolbarQuickActionLayoutState {
    const fullActionCount = this.resolveToolbarSystemSheetFullActionCount();
    if (fullActionCount > 0) {
      return this.buildFloatingQuickActionLayoutState(fullActionCount, false);
    }
    return this.resolveToolbarRenderSnapshot().layoutState;
  }

  private resolveToolbarSystemSheetFullActionCount(): number {
    const displayedCount = this.toolbarSheetVisibleActions.length + this.toolbarParkedActions.length;
    if (displayedCount > 0) {
      return displayedCount;
    }
    return this.resolveToolbarRenderSnapshot().actions.length + this.toolbarParkedActionIds.length;
  }

  private resolveToolbarSystemSheetPresentedLayoutKey(): string {
    const layoutState = this.resolveToolbarSystemSheetPresentedLayoutState();
    return `toolbar-sheet-columns=${layoutState.columnCount}:rows=${layoutState.rowCount}:` +
      `button=${this.roundLayoutValue(layoutState.buttonSize)}`;
  }

  private lockToolbarSystemSheetPresentation(): void {
    const layoutState = this.resolveToolbarSystemSheetPresentedLayoutState();
    this.toolbarSheetContentWidth = this.resolveToolbarSystemSheetContentWidth();
    this.toolbarSystemSheetLockedLayout = layoutState;
    this.toolbarSystemSheetLockedLayoutKey = this.resolveToolbarSystemSheetPresentedLayoutKey();
    this.toolbarSystemSheetLockedPreviewHeight = this.measureToolbarSystemSheetPreviewHeight(layoutState);
    this.toolbarSystemSheetLockedFullHeight = this.measureToolbarSystemSheetFullHeight(layoutState);
  }

  private clearToolbarSystemSheetPresentationLock(): void {
    this.toolbarSheetContentWidth = 0;
    this.toolbarSystemSheetLockedLayout = undefined;
    this.toolbarSystemSheetLockedLayoutKey = '';
    this.toolbarSystemSheetLockedPreviewHeight = 0;
    this.toolbarSystemSheetLockedFullHeight = 0;
  }

  private resolveToolbarSystemSheetPreviewHeight(
    layoutState: BrowserBottomToolbarQuickActionLayoutState
  ): number {
    if (this.toolbarSystemSheetLockedPreviewHeight > 0) {
      return this.toolbarSystemSheetLockedPreviewHeight;
    }
    return this.measureToolbarSystemSheetPreviewHeight(layoutState);
  }

  private resolveToolbarSystemSheetRowGap(
    layoutState: BrowserBottomToolbarQuickActionLayoutState
  ): number {
    return layoutState.rowGap + WEB_BOTTOM_TOOLBAR_SHEET_ROW_GAP_EXTRA;
  }

  private measureToolbarSystemSheetPreviewHeight(
    layoutState: BrowserBottomToolbarQuickActionLayoutState
  ): number {
    const previewRows = Math.min(3, layoutState.rowCount);
    const gridHeight = previewRows > 0 ?
      previewRows * layoutState.cardHeight +
        Math.max(0, previewRows - 1) * this.resolveToolbarSystemSheetRowGap(layoutState) +
        layoutState.groupVerticalPadding * 2 : 0;
    return Math.max(1,
      gridHeight +
        layoutState.surfaceVerticalPadding * 2 +
        this.resolveToolbarSystemSheetHeaderHeight() +
        BROWSER_BOTTOM_TOOLBAR_SYSTEM_SHEET_DRAG_BAR_HEIGHT);
  }

  private resolveToolbarSystemSheetFullHeight(
    layoutState: BrowserBottomToolbarQuickActionLayoutState
  ): number {
    if (this.toolbarSystemSheetLockedFullHeight > 0) {
      return this.toolbarSystemSheetLockedFullHeight;
    }
    return this.measureToolbarSystemSheetFullHeight(layoutState);
  }

  private measureToolbarSystemSheetFullHeight(
    layoutState: BrowserBottomToolbarQuickActionLayoutState
  ): number {
    return Math.max(
      this.measureToolbarSystemSheetPreviewHeight(layoutState) + 1,
      layoutState.fullSurfaceHeight +
        Math.max(0, layoutState.rowCount - 1) * WEB_BOTTOM_TOOLBAR_SHEET_ROW_GAP_EXTRA +
        this.resolveToolbarSystemSheetHeaderHeight() +
        WEB_BOTTOM_TOOLBAR_EDIT_ADD_ROW_HEIGHT +
        BROWSER_BOTTOM_TOOLBAR_SYSTEM_SHEET_DRAG_BAR_HEIGHT
    );
  }

  @Builder
  private buildToolbarEditAddCapsule() {
    Row() {
      Button({ type: ButtonType.Normal }) {
        AiraIcon({
          airaIconId: 'browser.tabs.add',
          iconSize: WEB_BOTTOM_TOOLBAR_SHEET_HEADER_ICON_SIZE,
          iconColor: resolveBrowserBottomExpandedToolbarActionIconColor(this.resolveNeutralThemeMode())
        })
      }
      .width(WEB_BOTTOM_TOOLBAR_EDIT_ADD_CAPSULE_WIDTH)
      .height(WEB_BOTTOM_TOOLBAR_EDIT_ADD_CAPSULE_HEIGHT)
      .borderRadius(WEB_BOTTOM_TOOLBAR_EDIT_ADD_CAPSULE_HEIGHT / 2)
      .backgroundColor(resolveBrowserBottomToolbarSheetActionColor(this.resolveNeutralThemeMode()))
      .stateEffect(false)
      .onClick((): void => {
        this.openToolbarAddSheet();
      })
    }
    .width('100%')
    .height(WEB_BOTTOM_TOOLBAR_EDIT_ADD_ROW_HEIGHT)
    .justifyContent(FlexAlign.Center)
  }

  @Builder
  private buildToolbarParkedSheet(layoutState: BrowserBottomToolbarQuickActionLayoutState) {
    Stack({ alignContent: Alignment.Bottom }) {
      Scroll() {
        Column()
          .width('100%')
          .height('100%')
      }
      .width('100%')
      .height('100%')
      .scrollable(ScrollDirection.Vertical)
      .scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true })
      .nestedScroll({
        scrollForward: NestedScrollMode.SELF_ONLY,
        scrollBackward: NestedScrollMode.SELF_ONLY
      })
      .backgroundColor('#66000000')
      .opacity(this.toolbarAddSheetReveal)
      .hitTestBehavior(HitTestMode.Default)
      .onClick((): void => {
        this.closeToolbarAddSheet();
      })
      Stack({ alignContent: Alignment.Top }) {
        if (this.toolbarParkedActions.length <= 0) {
          Scroll() {
            Column() {
              Text($r('app.string.bottom_panel_toolbar_add_empty'))
                .fontSize(16)
                .fontColor(this.resolveItemTextColor(false))
                .textAlign(TextAlign.Center)
            }
            .width('100%')
            .height('100%')
            .justifyContent(FlexAlign.Center)
          }
          .width('100%')
          .height('100%')
          .scrollable(ScrollDirection.Vertical)
          .scrollBar(BarState.Off)
          .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true })
          .nestedScroll({
            scrollForward: NestedScrollMode.SELF_ONLY,
            scrollBackward: NestedScrollMode.SELF_ONLY
          })
          .hitTestBehavior(HitTestMode.Default)
        } else {
          this.buildToolbarParkedActionGrid(layoutState)
        }
        Row() {
          Row()
            .width(36)
            .height(4)
            .borderRadius(2)
            .backgroundColor(this.resolveItemTextColor(false))
            .opacity(0.45)
        }
        .width('100%')
        .height(28)
        .justifyContent(FlexAlign.Center)
        .hitTestBehavior(HitTestMode.None)
      }
      .width('100%')
      .height(this.resolveToolbarParkedSheetHeight(layoutState))
      .clip(true)
      .hitTestBehavior(HitTestMode.Default)
      .backgroundColor(this.storedPageBackgroundColor)
      .borderRadius({ topLeft: 28, topRight: 28 })
      .shadow({ radius: 24, color: '#33000000', offsetY: -6 })
      .translate({ y: (1 - this.toolbarAddSheetReveal) * WEB_BOTTOM_TOOLBAR_ADD_SHEET_ENTER_OFFSET })
    }
    .width('100%')
    .height('100%')
    .hitTestBehavior(HitTestMode.Default)
  }

  @Builder
  private buildToolbarParkedActionGrid(layoutState: BrowserBottomToolbarQuickActionLayoutState) {
    List({ scroller: this.toolbarAddSheetScroller, space: this.resolveToolbarSystemSheetRowGap(layoutState) }) {
      ForEach(this.resolveToolbarAddSheetLaneIndexes(layoutState.columnCount),
        (index: number) => {
          ListItem() {
            Row()
              .width('100%')
              .height(WEB_BOTTOM_TOOLBAR_ADD_SHEET_TOP_SPACE)
          }
          .width('100%')
          .height(WEB_BOTTOM_TOOLBAR_ADD_SHEET_TOP_SPACE)
        }, (index: number) => `add-sheet-top-${index}`)
      ForEach(this.toolbarParkedActions, (item: BrowserBottomAddressPanelAction) => {
        ListItem() {
          Row() {
            HomeSearchQuickActionCard({
              imageIcon: item.imageIcon,
              airaIconId: this.resolveActionAiraIconId(item),
              label: item.title,
              cardEnabled: item.enabled,
              cardImageFillColor: this.resolveToolbarSystemSheetActionIconColor(item),
              cardLabelColor: this.resolveItemTextColor(item.enabled),
              cardBackgroundColor: this.resolveToolbarSystemSheetActionBackgroundColor(item),
              cardDisabledOpacity: 1,
              cardBorderWidth: 0,
              cardCornerRadius: WEB_BOTTOM_TOOLBAR_SHEET_ACTION_CORNER_RADIUS,
              addBadgeVisible: true,
              buttonSize: this.resolveToolbarSystemSheetButtonSize(layoutState),
              imageRenderVersion: this.resolveActionRenderVersion(item),
              onBadge: (): void => {
                this.restoreToolbarSheetAction(item.id);
              }
            })
          }
          .width(this.resolveToolbarSystemSheetActionCellWidth(layoutState))
          .height(layoutState.cardHeight)
          .justifyContent(FlexAlign.Center)
        }
        .width('100%')
        .height(layoutState.cardHeight)
      }, (item: BrowserBottomAddressPanelAction) => item.id)
      ForEach(this.resolveToolbarAddSheetLaneIndexes(
        this.resolveToolbarAddSheetBottomSpacerCount(layoutState.columnCount, this.toolbarParkedActions.length)),
        (index: number) => {
          ListItem() {
            Row()
              .width('100%')
              .height(this.resolveToolbarAddSheetBottomSpacerHeight(
                index, layoutState.columnCount, this.toolbarParkedActions.length, layoutState.cardHeight))
          }
          .width('100%')
          .height(this.resolveToolbarAddSheetBottomSpacerHeight(
            index, layoutState.columnCount, this.toolbarParkedActions.length, layoutState.cardHeight))
        }, (index: number) => `add-sheet-bottom-${index}`)
    }
    .width('100%')
    .height('100%')
    .lanes(layoutState.columnCount, layoutState.columnGap)
    .scrollBar(BarState.Off)
    .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true })
    .nestedScroll({
      scrollForward: NestedScrollMode.SELF_ONLY,
      scrollBackward: NestedScrollMode.SELF_ONLY
    })
    .clip(false)
    .onDidScroll((): void => {
      this.toolbarAddSheetScrollOffset = this.toolbarAddSheetScroller.currentOffset().yOffset;
    })
    .attributeModifier(browserSheetHeaderBlurModifier(
      resolveBrowserSheetHeaderBlurRadius(this.toolbarAddSheetScrollOffset)
    ))
    .padding({
      left: BROWSER_BOTTOM_QUICK_ACTION_GROUP_HORIZONTAL_PADDING,
      right: BROWSER_BOTTOM_QUICK_ACTION_GROUP_HORIZONTAL_PADDING
    })
  }

  private resolveToolbarAddSheetLaneIndexes(count: number): number[] {
    const indexes: number[] = [];
    const safeCount = Math.max(0, Math.floor(count));
    for (let index = 0; index < safeCount; index += 1) {
      indexes.push(index);
    }
    return indexes;
  }

  private resolveToolbarAddSheetBottomSpacerCount(columnCount: number, actionCount: number): number {
    const columns = Math.max(1, Math.floor(columnCount));
    const remainder = Math.max(0, actionCount) % columns;
    const fill = remainder === 0 ? 0 : columns - remainder;
    return fill + columns;
  }

  private resolveToolbarAddSheetBottomSpacerHeight(
    index: number,
    columnCount: number,
    actionCount: number,
    cardHeight: number
  ): number {
    const columns = Math.max(1, Math.floor(columnCount));
    const remainder = Math.max(0, actionCount) % columns;
    const fill = remainder === 0 ? 0 : columns - remainder;
    return index < fill ? cardHeight : WEB_BOTTOM_TOOLBAR_ADD_SHEET_BOTTOM_SAFE;
  }

  private resolveToolbarSheetVisibleActions(): BrowserBottomAddressPanelAction[] {
    return this.resolveToolbarRenderSnapshot().actions.filter((action: BrowserBottomAddressPanelAction): boolean => {
      return this.toolbarParkedActionIds.indexOf(action.id) < 0;
    });
  }

  private resolveToolbarActionCatalog(): BrowserBottomAddressPanelAction[] {
    const actionIds: BrowserBottomAddressPanelActionId[] = [];
    this.resolveToolbarRenderSnapshot().actions.forEach((action: BrowserBottomAddressPanelAction): void => {
      actionIds.push(action.id);
    });
    this.toolbarParkedActionIds.forEach((actionId: BrowserBottomAddressPanelActionId): void => {
      if (actionIds.indexOf(actionId) < 0) {
        actionIds.push(actionId);
      }
    });
    return this.viewModel.buildQuickActionsByLayout(this.buildActionInput(), {
      primaryActionIds: actionIds,
      secondaryActionIds: []
    });
  }

  private resolveToolbarParkedActions(): BrowserBottomAddressPanelAction[] {
    const catalog = this.resolveToolbarActionCatalog();
    const parked: BrowserBottomAddressPanelAction[] = [];
    this.toolbarParkedActionIds.forEach((actionId: BrowserBottomAddressPanelActionId): void => {
      const action = catalog.find((item: BrowserBottomAddressPanelAction): boolean => item.id === actionId);
      if (action !== undefined) {
        parked.push(action);
      }
    });
    return parked;
  }

  private resolveToolbarSheetGridHeight(
    layoutState: BrowserBottomToolbarQuickActionLayoutState,
    actionCount: number
  ): number {
    const columns = Math.max(1, Math.floor(layoutState.columnCount));
    const rows = Math.ceil(Math.max(0, actionCount) / columns);
    if (rows <= 0) {
      return 0;
    }
    return rows * layoutState.cardHeight +
      Math.max(0, rows - 1) * this.resolveToolbarSystemSheetRowGap(layoutState) +
      layoutState.groupVerticalPadding * 2;
  }

  private resetToolbarAddSheet(): void {
    this.toolbarAddSheetSession += 1;
    this.toolbarAddSheetClosing = false;
    this.toolbarAddSheetReveal = 0;
    this.toolbarAddSheetScrollOffset = 0;
    this.toolbarAddSheetVisible = false;
  }

  private openToolbarAddSheet(): void {
    if (this.toolbarAddSheetVisible) {
      return;
    }
    this.toolbarAddSheetClosing = false;
    this.toolbarAddSheetReveal = 0;
    this.toolbarAddSheetScrollOffset = 0;
    this.toolbarAddSheetVisible = true;
    this.getUIContext().animateTo({
      duration: 280,
      curve: Curve.EaseOut
    }, (): void => {
      this.toolbarAddSheetReveal = 1;
    });
  }

  private closeToolbarAddSheet(): void {
    if (!this.toolbarAddSheetVisible || this.toolbarAddSheetClosing) {
      return;
    }
    this.toolbarAddSheetClosing = true;
    const session = this.toolbarAddSheetSession;
    this.getUIContext().animateTo({
      duration: 220,
      curve: Curve.EaseIn,
      onFinish: (): void => {
        if (session !== this.toolbarAddSheetSession) {
          return;
        }
        this.toolbarAddSheetVisible = false;
        this.toolbarAddSheetReveal = 0;
        this.toolbarAddSheetScrollOffset = 0;
        this.toolbarAddSheetClosing = false;
      }
    }, (): void => {
      this.toolbarAddSheetReveal = 0;
    });
  }

  private resolveToolbarAddSheetScreenHeight(): number {
    if (this.livePanelMotionState.overlayHostHeight > 0) {
      return this.livePanelMotionState.overlayHostHeight;
    }
    if (this.livePanelMotionState.panelHeight > 0) {
      return this.livePanelMotionState.panelHeight;
    }
    return Math.max(1, this.responsiveState.panelMaxHeight);
  }

  private resolveToolbarParkedSheetHeight(layoutState: BrowserBottomToolbarQuickActionLayoutState): number {
    const screenHeight = this.resolveToolbarAddSheetScreenHeight();
    const minHeight = Math.max(1, screenHeight * WEB_BOTTOM_TOOLBAR_ADD_SHEET_MIN_SCREEN_RATIO);
    const maxHeight = Math.max(minHeight, screenHeight * WEB_BOTTOM_TOOLBAR_ADD_SHEET_MAX_SCREEN_RATIO);
    const gridHeight = this.resolveToolbarSheetGridHeight(layoutState, this.toolbarParkedActions.length);
    const contentHeight = WEB_BOTTOM_TOOLBAR_ADD_SHEET_TOP_SPACE +
      WEB_BOTTOM_TOOLBAR_ADD_SHEET_BOTTOM_SAFE + gridHeight;
    return Math.min(maxHeight, Math.max(minHeight, contentHeight));
  }

  private readStoredParkedActionIds(): BrowserBottomAddressPanelActionId[] {
    return sharedPreferencesRepository.getPreferences().toolbarLayout.secondaryActionIds
      .map((actionId: string): BrowserBottomAddressPanelActionId => actionId as BrowserBottomAddressPanelActionId);
  }

  private parkToolbarSheetAction(item: BrowserBottomAddressPanelAction): void {
    const index = this.toolbarSheetVisibleActions.findIndex(
      (action: BrowserBottomAddressPanelAction): boolean => action.id === item.id
    );
    if (index < 0 || this.toolbarParkedActionIds.indexOf(item.id) >= 0) {
      return;
    }
    this.animateToolbarSheetMembership((): void => {
      const removed = this.toolbarSheetVisibleActions.splice(index, 1);
      const parkedAction = removed.length > 0 ? removed[0] : item;
      this.toolbarParkedActions.push(parkedAction);
      this.toolbarParkedActionIds = this.toolbarParkedActions.map(
        (action: BrowserBottomAddressPanelAction): BrowserBottomAddressPanelActionId => action.id
      );
    });
    const visibleIds = this.toolbarSheetVisibleActions.map(
      (action: BrowserBottomAddressPanelAction): BrowserBottomAddressPanelActionId => action.id
    );
    this.updateLiveQuickActionOrderIds(visibleIds);
    this.persistToolbarSheetMembership(visibleIds, this.toolbarParkedActionIds);
  }

  private restoreToolbarSheetAction(actionId: BrowserBottomAddressPanelActionId): void {
    const index = this.toolbarParkedActions.findIndex(
      (action: BrowserBottomAddressPanelAction): boolean => action.id === actionId
    );
    if (index < 0) {
      return;
    }
    this.animateToolbarSheetMembership((): void => {
      const removed = this.toolbarParkedActions.splice(index, 1);
      const restored = removed.length > 0 ? removed[0] : undefined;
      if (restored !== undefined &&
        !this.toolbarSheetVisibleActions.some(
          (action: BrowserBottomAddressPanelAction): boolean => action.id === restored.id
        )) {
        this.toolbarSheetVisibleActions.push(restored);
      }
      this.toolbarParkedActionIds = this.toolbarParkedActions.map(
        (action: BrowserBottomAddressPanelAction): BrowserBottomAddressPanelActionId => action.id
      );
    });
    const visibleIds = this.toolbarSheetVisibleActions.map(
      (action: BrowserBottomAddressPanelAction): BrowserBottomAddressPanelActionId => action.id
    );
    this.updateLiveQuickActionOrderIds(visibleIds);
    this.persistToolbarSheetMembership(visibleIds, this.toolbarParkedActionIds);
  }

  private animateToolbarSheetMembership(update: () => void): void {
    const uiContext = this.getUIContext();
    uiContext.animateTo({
      duration: 280,
      curve: Curve.EaseInOut
    }, update);
  }

  private syncToolbarSheetDisplayedActions(): void {
    const visible = this.resolveToolbarSheetVisibleActions();
    const parked = this.resolveToolbarParkedActions();
    this.replaceObservedActions(this.toolbarSheetVisibleActions, visible);
    this.replaceObservedActions(this.toolbarParkedActions, parked);
  }

  private replaceObservedActions(
    target: BrowserBottomAddressPanelAction[],
    next: BrowserBottomAddressPanelAction[]
  ): void {
    target.splice(0, target.length);
    next.forEach((action: BrowserBottomAddressPanelAction): void => {
      target.push(action);
    });
  }

  private persistToolbarSheetMembership(
    visibleIds: BrowserBottomAddressPanelActionId[],
    parkedIds: BrowserBottomAddressPanelActionId[]
  ): void {
    const next = cloneBrowserToolbarLayoutSettings(sharedPreferencesRepository.getPreferences().toolbarLayout);
    next.primaryActionIds = visibleIds;
    next.secondaryActionIds = parkedIds;
    next.updatedAt = Date.now();
    this.toolbarCustomizationCoordinator.persistSettings(
      next,
      new BrowserToolbarCustomizationBoundary(
        this.privateMode ? 'session_ephemeral' : 'profile_persistent',
        this.privateMode ? 'private' : 'regular'
      )
    ).catch((): void => {
    });
  }

  @Builder
  private buildToolbarSystemSheetActionGrid(
    actions: BrowserBottomAddressPanelAction[],
    layoutState: BrowserBottomToolbarQuickActionLayoutState
  ) {
    // The native Sheet owns the detent and backdrop. Its action content still
    // uses the official List drag-sort contract so a long press can reorder
    // actions without adding a competing custom gesture to the Sheet itself.
    // A stationary release does not get onDrop, so the lift must not latch reorder.
    List({ space: this.resolveToolbarSystemSheetRowGap(layoutState) }) {
      ForEach(this.toolbarSheetVisibleActions, (item: BrowserBottomAddressPanelAction) => {
        ListItem() {
          Row() {
            ForEach([this.buildActionRenderKey(item)], (_renderKey: string) => {
              this.buildQuickActionCard(
                item,
                this.resolveToolbarSystemSheetButtonSize(layoutState),
                layoutState.cardHeight,
                true,
                this.resolveToolbarSystemSheetActionCellWidth(layoutState)
              );
            }, (renderKey: string) => renderKey)
          }
          .width('100%')
          .height('100%')
          .clip(false)
          // The lane is the full sheet column. The card is a fixed width taken
          // from the inset panel, so the default start alignment leaves the
          // icon left of the column. Lanes still pin a partial row to column one.
          .justifyContent(FlexAlign.Center)
        }
        .width('100%')
        .height(layoutState.cardHeight)
        .clip(false)
        .transition(TransitionEffect.asymmetric(
          TransitionEffect.OPACITY.animation({ duration: 180, curve: Curve.EaseOut }),
          TransitionEffect.OPACITY.combine(TransitionEffect.scale({ x: 0.86, y: 0.86 }))
            .animation({ duration: 180, curve: Curve.EaseIn })
        ))
      }, (item: BrowserBottomAddressPanelAction) => item.id)
        .onMove((from: number, to: number) => {
          this.handleQuickActionNativeMove(from, to);
        }, {
          onLongPress: (index: number) => {
            this.beginQuickActionNativeLongPress(index);
          },
          onDragStart: (index: number) => {
            this.beginQuickActionNativeDrag(index);
          },
          onDrop: (_index: number) => {
            this.endQuickActionNativeDrag();
          }
        })
    }
    .width('100%')
    .height(this.resolveToolbarSheetGridHeight(layoutState, this.toolbarSheetVisibleActions.length))
    .animation({ duration: 280, curve: Curve.EaseInOut })
    .lanes(layoutState.columnCount, layoutState.columnGap)
    .enableScrollInteraction(false)
    .nestedScroll({
      scrollForward: NestedScrollMode.PARENT_FIRST,
      scrollBackward: NestedScrollMode.PARENT_FIRST
    })
    // Keep every action materialized while the Sheet moves between detents;
    // this prevents off-screen cards from appearing late during expansion.
    .cachedCount(actions.length)
    .syncLoad(true)
    .scrollBar(BarState.Off)
    .edgeEffect(EdgeEffect.None)
    .clip(false)
    .padding({
      left: BROWSER_BOTTOM_QUICK_ACTION_GROUP_HORIZONTAL_PADDING,
      right: BROWSER_BOTTOM_QUICK_ACTION_GROUP_HORIZONTAL_PADDING,
      top: layoutState.groupVerticalPadding,
      bottom: layoutState.groupVerticalPadding
    })
    .onTouch((event: TouchEvent) => {
      this.noteQuickActionGridTouch(event.type);
    })
  }

  private resolveToolbarSystemSheetButtonSize(
    layoutState: BrowserBottomToolbarQuickActionLayoutState
  ): number {
    return Math.min(layoutState.buttonSize, this.resolveToolbarSystemSheetActionCellWidth(layoutState));
  }

  private resolveToolbarSystemSheetActionCellWidth(
    layoutState: BrowserBottomToolbarQuickActionLayoutState
  ): number {
    const columnCount = Math.max(1, Math.floor(layoutState.columnCount));
    const availableWidth = this.resolveToolbarSystemSheetHeaderContentWidth();
    const horizontalPadding = BROWSER_BOTTOM_QUICK_ACTION_GROUP_HORIZONTAL_PADDING * 2;
    const totalGapWidth = Math.max(0, columnCount - 1) * Math.max(0, layoutState.columnGap);
    return Math.max(1, (availableWidth - horizontalPadding - totalGapWidth) / columnCount);
  }

  @Builder
  private buildAddressHeader() {
    Stack({ alignContent: Alignment.Center }) {
      if (this.shouldUseThreeBlockBottomChrome()) {
        this.buildThreeBlockToolbarHeader()
      } else {
        this.buildLegacyViewerToolbarHeader()
      }
    }
    .width('100%')
    .height(this.shouldUseThreeBlockBottomChrome() ? BROWSER_BOTTOM_CHROME_LAYOUT_HEIGHT : WEB_BOTTOM_ADDRESS_BAR_HEIGHT)
    // Pure layout container spanning the panel's full width. Left at the default it claims hits in
    // the blank space beside the collapsed capsule, which keeps those taps from ever reaching the
    // page. Self-only: children still respond, so every control keeps its own area.
    .hitTestBehavior(HitTestMode.None)
  }

  @Builder
  private buildThreeBlockToolbarHeader() {
    BrowserBottomChromeRenderer({
      tabSwipeEnabled: this.isTabSwipeEnabled(),
      tabSwipeActive: this.tabSwipeActive,
      tabSwipeOffsetRatio: this.tabSwipeOffsetRatio,
      tabSwipeTargetAddress: this.tabSwipeTargetAddress,
      tabSwipeDirection: this.tabSwipeDirection,
      onTabSwipe: (event: BrowserAddressBarTabSwipeEvent) => {
        this.onTabSwipe(event);
      },
      presentation: this.liveBottomChromePresentation,
      materialTint: this.resolveBottomChromeMaterialTint(),
      materialShadowColor: resolveBrowserBottomFloatingMaterialShadowColor(this.resolveNeutralThemeMode()),
      edgeHighlightColor: resolveBrowserBottomChromeEdgeHighlightColor(this.resolveNeutralThemeMode()),
      primaryIconColor: this.resolveIconColor(true),
      disabledIconColor: this.resolveIconColor(false),
      primaryTextColor: this.resolvePrimaryTextColor(),
      secondaryTextColor: this.resolveSecondaryTextColor(),
      adaptiveForeground: true,
      pressedBackgroundColor: this.resolvePressedBackgroundColor(),
      downloadProgressColor: this.storedAccentColor,
      downloadIndicatorState: this.downloadIndicatorState,
      chromeIconTone: this.resolveChromeIconTone(),
      reliableActionsEnabled: this.reliableHeaderActionEnabled,
      addressContextMenuEnabled: true,
      topSafeInsetVp: this.topSafeInsetVp,
      editingLayer: () => {
        this.buildBottomChromeEditingLayer()
      },
      onIntent: (intent: BrowserBottomChromeTapIntent) => {
        this.handleBottomChromeIntent(intent);
      },
      onLongPressIntent: (intent: BrowserBottomChromeTapIntent) => {
        this.onToolbarLongPress(intent.slotId);
      },
      onAddressContextAction: (action: BrowserBottomAddressContextAction) => {
        this.onAddressContextAction(action);
      },
      onSelectSearchEngine: (engineId: SearchEngineId) => {
        this.onSelectSearchEngine(engineId);
      },
      onEditingFocusReady: () => {
        this.handleBottomChromeEditingFocusReady();
      }
    })
      .width('100%')
      .height(BROWSER_BOTTOM_CHROME_LAYOUT_HEIGHT)
  }

  private isTabSwipeEnabled(): boolean {
    // Active is an action lock, not an eligibility change for the ongoing recognizer.
    return this.tabSwipeEnabled && this.livePanelMotionState.visible &&
      this.panelDetent === 'low' && this.panelTargetDetent === 'low' &&
      this.livePanelMotionState.targetDetent === 'low' && !this.panelVerticalMotionActive &&
      !this.addressInputAdapterActive && !this.addressFocused && !this.requestedAddressFocused &&
      (this.liveBottomChromePresentation.mode === 'resting-three-block' ||
        this.liveBottomChromePresentation.mode === 'scroll-compact') &&
      !this.toolbarSystemSheetVisible && !this.toolbarSystemSheetRequested && !this.quickActionReorderActive &&
      !this.floatingActionContentEntryActive && !this.floatingActionContentExitActive &&
      !this.floatingActionContentGestureRevealed && !this.floatingActionContentSettled;
  }

  @Builder
  private buildLegacyViewerToolbarHeader() {
    Row({ space: 0 }) {
      Stack({ alignContent: Alignment.Center }) {
        this.buildHeaderCenterContent()
      }
      .layoutWeight(1)
      .constraintSize({ minWidth: 1 })
      .height(WEB_BOTTOM_ADDRESS_BAR_HEIGHT)
      .clip(true)
      if (this.viewerInfoActionEnabled) {
        this.buildViewerActionRail()
      }
    }
    .width('100%')
    .height(WEB_BOTTOM_ADDRESS_BAR_HEIGHT)
    .padding({ left: WEB_BOTTOM_ADDRESS_HORIZONTAL_PADDING, right: WEB_BOTTOM_ADDRESS_HORIZONTAL_PADDING })
  }

  @Builder
  private buildViewerActionRail() {
    Row({ space: 0 }) {
      this.buildViewerActionSlots()
    }
    .width(WEB_BOTTOM_ADDRESS_BUTTON_SIZE * 2 + WEB_BOTTOM_ADDRESS_BUTTON_GAP)
    .height(WEB_BOTTOM_ADDRESS_BAR_HEIGHT)
  }

  @Builder
  private buildHeaderCenterContent() {
    if (this.centerActionEnabled) {
      this.buildCenterActionField()
    } else {
      this.buildAddressField()
    }
  }

  @Builder
  private buildHeaderFixedButtonGap() {
    Blank()
      .width(WEB_BOTTOM_ADDRESS_BUTTON_GAP)
      .height(1)
      .hitTestBehavior(HitTestMode.None)
  }

  @Builder
  private buildCenterActionField() {
    Button() {
      Row({ space: this.centerActionText.trim().length > 0 ? 6 : 0 }) {
        SymbolGlyph(this.centerActionIcon)
          .fontSize(WEB_BOTTOM_ADDRESS_ICON_SIZE)
          .fontWeight(BROWSER_GLOBAL_SYMBOL_WEIGHT)
          .fontColor([this.resolveIconColor(true)])

        if (this.centerActionText.trim().length > 0) {
          Text(this.centerActionText)
            .fontSize(15)
            .fontWeight(FontWeight.Regular)
            .fontColor(this.resolvePrimaryTextColor())
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
      }
      .width('100%')
      .height(WEB_BOTTOM_ADDRESS_INPUT_CONTENT_HEIGHT)
      .justifyContent(FlexAlign.Center)
      .alignItems(VerticalAlign.Center)
      .backgroundColor(this.resolvePressedBackground('center-action'))
      .borderRadius(WEB_BOTTOM_CENTER_ACTION_PRESS_RADIUS)
    }
    .width('100%')
    .height(WEB_BOTTOM_ADDRESS_INPUT_CONTENT_HEIGHT)
    .type(ButtonType.Normal)
    .backgroundColor($r('sys.color.ohos_id_color_background_transparent'))
    .stateEffect(false)
    .accessibilityText(this.centerActionAccessibilityText)
    .onTouch((event: TouchEvent) => {
      this.updatePressedAction('center-action', event.type, true);
    })
    .onClick(() => {
      this.runHeaderAction('center-action', true, () => {
        this.onAction('newTab');
      })
    })
  }

  @Builder
  private buildAddressField() {
    Stack({ alignContent: Alignment.Center }) {
      this.buildBottomChromeEditingLayer()

      if (this.shouldShowWebProtectionConfirmation()) {
        this.buildWebProtectionConfirmation()
      } else {
        Text(this.getAddressText())
          .width('100%')
          .height(WEB_BOTTOM_ADDRESS_INPUT_CONTENT_HEIGHT)
          .fontSize(BROWSER_BOTTOM_CHROME_TEXT_SIZE)
          .lineHeight(WEB_BOTTOM_ADDRESS_INPUT_LINE_HEIGHT)
          .halfLeading(true)
          .textVerticalAlign(TextVerticalAlign.CENTER)
          .fontColor(this.resolveAddressTextColor())
          .fontWeight(FontWeight.Regular)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .textAlign(TextAlign.Center)
          .opacity(this.resolveAddressTextOpacity())
          .hitTestBehavior(HitTestMode.None)
      }
    }
    .width('100%')
    .height(WEB_BOTTOM_ADDRESS_INPUT_CONTENT_HEIGHT)
  }

  @Builder
  private buildWebProtectionConfirmation() {
    Row({ space: 6 }) {
      Stack({ alignContent: Alignment.Center }) {
        AiraIcon({
          airaIconId: 'settings.privacySecurity',
          iconSize: 23,
          iconColor: this.resolvePrimaryTextColor()
        })
      }
      .width(24)
      .height(24)

      Text(this.liveBottomChromePresentation.centerContent.webProtectionFeedback.displayText)
        .fontSize(BROWSER_BOTTOM_CHROME_TEXT_SIZE)
          .lineHeight(WEB_BOTTOM_ADDRESS_INPUT_LINE_HEIGHT)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.resolvePrimaryTextColor())
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .width('100%')
    .height(WEB_BOTTOM_ADDRESS_INPUT_CONTENT_HEIGHT)
    .justifyContent(FlexAlign.Center)
    .alignItems(VerticalAlign.Center)
    .opacity(this.resolveAddressTextOpacity())
    .accessibilityText(this.liveBottomChromePresentation.centerContent.webProtectionFeedback.accessibilityLabel)
    .hitTestBehavior(HitTestMode.None)
  }

  @Builder
  private buildBottomChromeEditingLayer() {
    TextInput({
      text: this.editingAddressText,
      placeholder: this.resolveAddressInputPlaceholder(),
      controller: this.addressInputController
    })
      .id(WEB_BOTTOM_INPUT_FOCUS_ID)
      .width('100%')
      .height('100%')
      .fontSize(BROWSER_BOTTOM_CHROME_TEXT_SIZE)
      .halfLeading(true)
      .padding({
        left: BROWSER_BOTTOM_ADDRESS_INPUT_SELECTION_HANDLE_INSET,
        right: BROWSER_BOTTOM_ADDRESS_INPUT_SELECTION_HANDLE_INSET,
        top: 0,
        bottom: 0
      })
      .fontColor(this.resolvePrimaryTextColor())
      .placeholderColor(this.resolveSecondaryTextColor())
      .fontWeight(FontWeight.Regular)
      .caretColor(this.storedAccentColor)
      .textAlign(TextAlign.Start)
      .backgroundColor($r('sys.color.ohos_id_color_background_transparent'))
      .borderRadius(0)
      .type(InputType.URL)
      .enterKeyType(EnterKeyType.Go)
      .focusable(this.addressInputAdapterActive && !this.restingChromeSuppressed)
      .focusOnTouch(this.addressInputAdapterActive && !this.restingChromeSuppressed)
      .enableKeyboardOnFocus(this.addressInputAdapterActive && !this.restingChromeSuppressed)
      .stopBackPress(false)
      .hitTestBehavior(this.addressInputAdapterActive && !this.restingChromeSuppressed ?
        HitTestMode.Default : HitTestMode.None)
      .onAppear(() => {
        this.addressInputMounted = true;
        this.requestAddressFocusIfPending();
      })
      .onDisAppear(() => {
        this.addressInputMounted = false;
        this.addressInputActuallyFocused = false;
        this.clearAddressFocusTimeout();
        this.addressFocusAttemptCount = 0;
      })
      .onAreaChange((_oldValue: Area, _newValue: Area) => {
        this.requestAddressFocusIfPending();
      })
      .onFocus(() => {
        this.addressInputActuallyFocused = true;
        this.acknowledgeAddressFocus();
        this.scheduleWebAddressSelectAll();
      })
      .onBlur(() => {
        this.addressInputActuallyFocused = false;
      })
      .onChange((value: string) => {
        this.handleAddressInputChange(value);
      })
      .onPaste((content: string, event: PasteEvent) => {
        this.handleAddressInputPaste(content, event);
      })
      .onSubmit((_enterKey: EnterKeyType) => {
        const submittedText = this.editingAddressText;
        this.onAddressSubmit(submittedText);
      })
  }

  @Builder
  private buildViewerActionSlots() {
    this.buildHeaderImageIconButton(undefined, $r('app.string.bottom_panel_action_home'), true, 'viewerHome', () => {
      this.onAction('home');
    }, 0, 0, 'browser.shortcut.home')
    this.buildHeaderFixedButtonGap()
    this.buildHeaderImageIconButton(undefined, $r('app.string.bottom_panel_action_viewer_info'), true, 'viewerInfo', () => {
      this.onAction('viewerInfo');
    }, 0, 0, 'browser.toolbar.siteInfo')
  }

  @Builder
  private buildHeaderImageIconButton(
    imageIcon: Resource | undefined,
    accessibilityText: ResourceStr,
    enabled: boolean,
    actionId: string,
    action: () => void,
    renderVersion: number = 0,
    rotationAngle: number = 0,
    airaIconId: AiraRenderableIconId | undefined = undefined
  ) {
    Button() {
      Stack({ alignContent: Alignment.Center }) {
        if (airaIconId !== undefined) {
          AiraIcon({
            airaIconId: airaIconId,
            iconSize: WEB_BOTTOM_ADDRESS_IMAGE_ICON_SIZE,
            iconColor: this.resolveIconColor(enabled)
          })
            .rotate({ angle: rotationAngle })
            .opacity(this.resolveActionIconOpacity(enabled))
        } else if (imageIcon !== undefined) {
          ForEach([this.buildHeaderImageIconRenderKey(actionId, renderVersion, rotationAngle)], (_renderKey: string) => {
            Image(imageIcon)
              .width(WEB_BOTTOM_ADDRESS_IMAGE_ICON_SIZE)
              .height(WEB_BOTTOM_ADDRESS_IMAGE_ICON_SIZE)
              .objectFit(ImageFit.Contain)
              .rotate({ angle: rotationAngle })
              .opacity(this.resolveActionIconOpacity(enabled))
          }, (renderKey: string) => renderKey)
        }
      }
      .width(WEB_BOTTOM_ADDRESS_BUTTON_SIZE)
      .height(WEB_BOTTOM_ADDRESS_BUTTON_SIZE)
      .backgroundColor(this.resolvePressedBackground(actionId))
      .borderRadius(WEB_BOTTOM_ADDRESS_BUTTON_SIZE / 2)
    }
    .width(WEB_BOTTOM_ADDRESS_BUTTON_SIZE)
    .height(WEB_BOTTOM_ADDRESS_BUTTON_SIZE)
    .type(ButtonType.Circle)
    .backgroundColor($r('sys.color.ohos_id_color_background_transparent'))
    .stateEffect(false)
    .focusable(false)
    .focusOnTouch(false)
    .enabled(true)
    .accessibilityText(resolveAppResourceText(accessibilityText))
    .hitTestBehavior(this.shouldHeaderActionReceiveTouch(enabled) ? HitTestMode.Default : HitTestMode.None)
    .scale({
      x: this.resolveHeaderButtonEnterScale(),
      y: this.resolveHeaderButtonEnterScale()
    })
    .opacity(this.resolveHeaderIconButtonOpacity(enabled))
    .animation({ duration: WEB_BOTTOM_ADDRESS_TEXT_FADE_MS, curve: Curve.EaseOut })
    .onTouch((event: TouchEvent) => {
      this.updatePressedAction(actionId, event.type, enabled);
    })
    .onClick(() => {
      this.runHeaderAction(actionId, enabled, action);
    })
  }

  @Builder
  private buildExpandedContent() {
    if (this.shouldUseFloatingActionPanel()) {
      this.buildFloatingActionPanelContent()
    } else {
      this.buildAttachedExpandedContent()
    }
  }

  @Builder
  private buildFloatingActionPanelContent() {
    Row() {
      Column({ space: 0 }) {
        if (this.shouldRenderFloatingActionSurface()) {
          if (this.shouldRenderUnifiedQuickActionsContent()) {
            this.buildFloatingQuickActionPageContent()
          } else if (this.shouldRenderPrimaryActionsContent()) {
            this.buildPrimaryActionsContent()
          }
        } else {
          Blank()
            .width('100%')
            .height(WEB_BOTTOM_EXPANDED_CONTENT_IDLE_HEIGHT)
        }
      }
      .width(this.resolveContentWidth())
      .constraintSize({ maxWidth: this.resolveContentMaxWidthConstraint() })
      .height(this.resolveFloatingQuickActionLayoutState().fullSurfaceHeight +
        this.resolveReadingContinuationHeight())
    }
    .width('100%')
    .height(this.resolveFloatingQuickActionLayoutState().fullSurfaceHeight +
      this.resolveReadingContinuationHeight())
    .justifyContent(FlexAlign.Center)
  }

  @Builder
  private buildAttachedExpandedContent() {
    Row() {
      Column({ space: 0 }) {
        if (this.shouldRenderQuickActionArea()) {
          Blank()
            .width('100%')
            .height(this.responsiveState.quickActionTopGap)
        }

        if (this.shouldMountExpandedScrollContent()) {
          Scroll(this.panelContentScroller) {
            Column({ space: 0 }) {
              if (this.shouldRenderUnifiedQuickActionsContent()) {
                if (this.shouldShowReadingContinuation()) {
                  this.buildReadingContinuationRow()
                }
                this.buildQuickActionGrid(
                  this.resolveUnifiedQuickActions(),
                  this.resolveFloatingQuickActionLayoutState()
                )
              } else if (this.shouldRenderPrimaryActionsContent()) {
                this.buildPrimaryActionsContent()
              }

              if (this.shouldRenderSecondaryActionsContent()) {
                Column() {
                  this.buildSecondaryActionsContent()
                }
                .width('100%')
                .margin({ top: this.responsiveState.secondaryActionListTopGap })
              }
            }
            .width('100%')
            .constraintSize({ minHeight: '100%' })
            .padding({ left: this.responsiveState.contentHorizontalPadding, right: this.responsiveState.contentHorizontalPadding })
          }
          .width('100%')
          .layoutWeight(1)
          .scrollable(this.shouldDisableExpandedContentVerticalScroll() ? ScrollDirection.None : ScrollDirection.Vertical)
          .scrollBar(this.shouldDisableExpandedContentVerticalScroll() ? BarState.Off : BarState.Auto)
          .edgeEffect(this.shouldDisableExpandedContentVerticalScroll() ? EdgeEffect.None : EdgeEffect.Spring,
            { alwaysEnabled: true })
        } else {
          Blank()
            .width('100%')
            .height(WEB_BOTTOM_EXPANDED_CONTENT_IDLE_HEIGHT)
            .layoutWeight(1)
        }
      }
      .width(this.resolveContentWidth())
      .constraintSize({ maxWidth: this.resolveContentMaxWidthConstraint() })
      .height('100%')
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
  }

  @Builder
  private buildPrimaryActionsContent() {
    Column({ space: this.responsiveState.quickActionRowGap }) {
      ForEach(this.resolvePrimaryActionRows(), (row: BrowserBottomAddressPanelActionGridRow) => {
        Row({ space: this.responsiveState.quickActionColumnGap }) {
          ForEach(row.actions, (item: BrowserBottomAddressPanelAction) => {
            this.buildQuickActionCard(
              item,
              this.resolveQuickActionButtonSize(),
              this.responsiveState.quickActionCardHeight
            );
          }, (item: BrowserBottomAddressPanelAction) => this.buildActionRenderKey(item))

          ForEach(this.resolvePrimaryActionPlaceholderIndexes(
            row.actions.length,
            this.resolveQuickActionColumnCount()
          ),
            (placeholderIndex: number) => {
              Blank()
                .layoutWeight(1)
                .constraintSize({ minWidth: 0 })
            }, (placeholderIndex: number) => `${row.rowIndex}-${placeholderIndex}`)
        }
        .width('100%')
        .height(this.responsiveState.quickActionCardHeight)
      }, (row: BrowserBottomAddressPanelActionGridRow) => `${row.rowIndex}-${row.actions.length}`)
    }
    .width('100%')
    .height(this.resolvePrimaryActionGridHeight())
    .padding({
      left: BROWSER_BOTTOM_QUICK_ACTION_GROUP_HORIZONTAL_PADDING,
      right: BROWSER_BOTTOM_QUICK_ACTION_GROUP_HORIZONTAL_PADDING,
      top: WEB_BOTTOM_QUICK_ACTION_GROUP_VERTICAL_PADDING,
      bottom: WEB_BOTTOM_QUICK_ACTION_GROUP_VERTICAL_PADDING
    })
  }

  @Builder
  private buildFloatingQuickActionPageContent() {
    ForEach([this.resolveToolbarRenderSnapshot().layoutState],
      (layoutState: BrowserBottomToolbarQuickActionLayoutState) => {
        Column({ space: 0 }) {
          Row() {
            if (this.shouldShowToolbarExpansionHint()) {
              AiraIcon({
                airaIconId: WEB_BOTTOM_TOOLBAR_EXPANSION_HINT_ICON_ID,
                iconSize: BROWSER_BOTTOM_TOOLBAR_EXPANSION_HINT_ICON_SIZE,
                iconColor: this.resolveItemTextColor(true)
              })
                .rotate({ angle: this.resolveToolbarExpansionHintRotationAngle() })
                .animation({
                  duration: WEB_BOTTOM_TOOLBAR_EXPANSION_HINT_ROTATION_DURATION_MS,
                  curve: Curve.EaseInOut
                })
            }
          }
          .width('100%')
          .height(layoutState.expansionHintSlotHeight)
          .justifyContent(FlexAlign.Center)
          .hitTestBehavior(HitTestMode.Transparent)

          Blank()
            .width('100%')
            .height(layoutState.expansionHintBottomGap)

          if (this.shouldShowReadingContinuation()) {
            this.buildReadingContinuationRow()
          }

          this.buildQuickActionGrid(this.resolveToolbarRenderSnapshot().actions, layoutState);
        }
        .width('100%')
        .height(layoutState.fullSurfaceHeight + this.resolveReadingContinuationHeight())
        .padding({
          top: layoutState.surfaceVerticalPadding,
          bottom: layoutState.surfaceVerticalPadding
        })
        .hitTestBehavior(HitTestMode.Transparent)
      }, (_layoutState: BrowserBottomToolbarQuickActionLayoutState) =>
        this.resolveToolbarRenderSnapshot().layoutRenderKey)
  }

  @Builder
  private buildReadingContinuationRow() {
    Button({ type: ButtonType.Normal }) {
      Row({ space: 12 }) {
        AiraIcon({
          airaIconId: 'browser.toolbar.reader',
          iconSize: WEB_BOTTOM_READING_CONTINUATION_ICON_SIZE,
          iconColor: this.resolveItemTextColor(true)
        })

        Column({ space: 2 }) {
          Text(bottomPanelContinueReading())
            .fontSize(15)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.resolveItemTextColor(true))
            .maxLines(1)

          Text(this.liveReadingContinuation.title)
            .fontSize(13)
            .fontColor(this.resolveItemTextColor(false))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)

        if (this.liveReadingContinuation.loading) {
          LoadingProgress()
            .width(WEB_BOTTOM_READING_CONTINUATION_TRAILING_ICON_SIZE)
            .height(WEB_BOTTOM_READING_CONTINUATION_TRAILING_ICON_SIZE)
            .color(this.resolveItemTextColor(false))
        } else {
          AiraIcon({
            airaIconId: 'browser.toolbar.back',
            iconSize: WEB_BOTTOM_READING_CONTINUATION_TRAILING_ICON_SIZE,
            iconColor: this.resolveItemTextColor(false)
          })
            .rotate({ angle: 180 })
        }
      }
      .width('100%')
      .height('100%')
      .alignItems(VerticalAlign.Center)
    }
    .width('100%')
    .height(WEB_BOTTOM_READING_CONTINUATION_HEIGHT)
    .padding({
      left: WEB_BOTTOM_READING_CONTINUATION_HORIZONTAL_PADDING,
      right: WEB_BOTTOM_READING_CONTINUATION_HORIZONTAL_PADDING
    })
    .backgroundColor($r('sys.color.ohos_id_color_background_transparent'))
    .borderRadius(16)
    .stateEffect(true)
    .enabled(!this.liveReadingContinuation.loading)
    .accessibilityText(bottomPanelContinueReadingA11y(this.liveReadingContinuation.title))
    .onClick((): void => {
      this.onContinueReading();
    })
  }

  @Builder
  private buildQuickActionGrid(
    actions: BrowserBottomAddressPanelAction[],
    layoutState: BrowserBottomToolbarQuickActionLayoutState
  ) {
    List({ space: layoutState.rowGap }) {
      if (this.shouldEnableQuickActionReorder()) {
        ForEach(actions, (item: BrowserBottomAddressPanelAction, index: number) => {
          ListItem() {
            Row() {
              ForEach([this.buildActionRenderKey(item)], (_renderKey: string) => {
                this.buildQuickActionCard(
                  item,
                  layoutState.buttonSize,
                  layoutState.cardHeight
                );
              }, (renderKey: string) => renderKey)
            }
            .width('100%')
            .height('100%')
            .transition(this.resolveQuickActionRowEntryTransition(
              this.resolveQuickActionEntryRowIndex(index, layoutState.columnCount)
            ))
          }
          .width('100%')
          .height(layoutState.cardHeight)
        }, (item: BrowserBottomAddressPanelAction) => item.id)
          .onMove((from: number, to: number) => {
            this.handleQuickActionNativeMove(from, to);
          }, {
            onLongPress: (index: number) => {
              this.beginQuickActionNativeLongPress(index);
            },
            onDragStart: (index: number) => {
              this.beginQuickActionNativeDrag(index);
            },
            onDrop: (_index: number) => {
              this.endQuickActionNativeDrag();
            }
          })
      } else {
        ForEach(actions, (item: BrowserBottomAddressPanelAction, index: number) => {
          ListItem() {
            Row() {
              ForEach([this.buildActionRenderKey(item)], (_renderKey: string) => {
                this.buildQuickActionCard(
                  item,
                  layoutState.buttonSize,
                  layoutState.cardHeight
                );
              }, (renderKey: string) => renderKey)
            }
            .width('100%')
            .height('100%')
            .transition(this.resolveQuickActionRowEntryTransition(
              this.resolveQuickActionEntryRowIndex(index, layoutState.columnCount)
            ))
          }
          .width('100%')
          .height(layoutState.cardHeight)
        }, (item: BrowserBottomAddressPanelAction) => item.id)
      }
    }
    .width('100%')
    .height(layoutState.gridHeight)
    .lanes(layoutState.columnCount, layoutState.columnGap)
    .scrollBar(BarState.Off)
    .edgeEffect(EdgeEffect.None)
    .clip(false)
    .padding({
      left: BROWSER_BOTTOM_QUICK_ACTION_GROUP_HORIZONTAL_PADDING,
      right: BROWSER_BOTTOM_QUICK_ACTION_GROUP_HORIZONTAL_PADDING,
      top: layoutState.groupVerticalPadding,
      bottom: layoutState.groupVerticalPadding
    })
    .onTouch((event: TouchEvent) => {
      this.noteQuickActionGridTouch(event.type);
    })
  }

  @Builder
  private buildFloatingSuggestionContent() {
    BrowserSearchListSurface({
      presentation: {
        suggestions: this.homeSuggestionsVisible ? this.homeSuggestions : [],
        externalTargets: this.shouldShowExternalAppSearchTargets() ? this.resolveExternalAppSearchTargets() : [],
        query: this.editingAddressText,
        blankAreaBackEnabled: this.isAddressInputPresentationActive(),
        currentTabSuggestionRefId: this.currentTabSuggestionRefId,
        hostLayout: {
          surfaceWidth: this.responsiveState.panelWidth,
          contentHorizontalPadding: this.responsiveState.contentHorizontalPadding,
          widthBreakpoint: this.responsiveState.widthBreakpoint,
          heightBreakpoint: this.responsiveState.heightBreakpoint,
          aspectBreakpoint: this.responsiveState.aspectBreakpoint
        },
        pressedBackgroundColor: this.resolvePressedBackgroundColor()
      },
      onIntent: (intent: BrowserSearchListSurfaceIntent) => {
        this.handleSearchListSurfaceIntent(intent);
      }
    })
  }

  private handleSearchListSurfaceIntent(intent: BrowserSearchListSurfaceIntent): void {
    if (intent.kind === 'open_suggestion') {
      this.dispatchHomeSuggestion(intent.suggestion);
      return;
    }
    if (intent.kind === 'delete_history_suggestion') {
      this.onDeleteHistorySuggestion(intent.suggestion);
      return;
    }
    if (intent.kind === 'blank_back') {
      this.onSearchBlankAreaBack();
      return;
    }
    if (intent.kind !== 'external_search') {
      return;
    }
    this.onExternalAppSearch(intent.targetId, intent.query);
  }

  private shouldShowExternalAppSearchTargets(): boolean {
    return this.externalAppSearchService.shouldShowTargets({
      inputEditing: this.addressInputAdapterActive,
      inputFocused: this.addressFocused,
      preferences: this.externalAppSearchPreferences
    });
  }

  private resolveExternalAppSearchTargets(): ExternalAppSearchTarget[] {
    return this.externalAppSearchService.listVisibleTargets({
      inputEditing: this.addressInputAdapterActive,
      inputFocused: this.addressFocused,
      preferences: this.externalAppSearchPreferences
    });
  }

  private refreshExternalAppSearchPreferences(): void {
    void this.externalAppSearchPreferencesRevision;
    this.externalAppSearchPreferences = sharedExternalAppSearchPreferencesRepository.getSettings();
  }

  @Builder
  private buildQuickActionCard(
    item: BrowserBottomAddressPanelAction,
    buttonSize: number,
    cardHeight: number,
    toolbarSystemSheetAction: boolean = false,
    actionCellWidth: number = 0
  ) {
    Row() {
      HomeSearchQuickActionCard({
        imageIcon: item.imageIcon,
        airaIconId: this.resolveActionAiraIconId(item),
        label: item.title,
        cardEnabled: item.enabled,
        cardImageFillColor: toolbarSystemSheetAction ?
          this.resolveToolbarSystemSheetActionIconColor(item) : this.resolveQuickActionCardImageFillColor(item),
        cardLabelColor: this.resolveItemTextColor(item.enabled),
        cardBackgroundColor: toolbarSystemSheetAction ?
          this.resolveToolbarSystemSheetActionBackgroundColor(item) : this.resolveQuickActionCardBackgroundColor(item),
        cardDisabledOpacity: 1,
        cardBorderWidth: 0,
        cardCornerRadius: toolbarSystemSheetAction ? WEB_BOTTOM_TOOLBAR_SHEET_ACTION_CORNER_RADIUS : 0,
        removeBadgeVisible: toolbarSystemSheetAction && this.toolbarSystemSheetEditing,
        onBadge: (): void => {
          if (toolbarSystemSheetAction && this.toolbarSystemSheetEditing) {
            this.parkToolbarSheetAction(item);
          }
        },
        buttonSize,
        imageRenderVersion: this.resolveActionRenderVersion(item),
        action: () => {
          if (toolbarSystemSheetAction && this.toolbarSystemSheetEditing) {
            return;
          }
          if (toolbarSystemSheetAction) {
            this.requestToolbarSystemSheetAction(item);
            return;
          }
          this.dispatchPanelAction(item);
        }
      })
    }
    .width(actionCellWidth > 0 ? actionCellWidth : '100%')
    .height(cardHeight)
    .layoutWeight(actionCellWidth > 0 ? 0 : 1)
    .clip(false)
  }

  private resolveQuickActionRowEntryTransition(rowIndex: number): TransitionEffect {
    if (!this.floatingActionContentEntryActive || rowIndex < 0) {
      return TransitionEffect.IDENTITY;
    }
    return TransitionEffect.asymmetric(
      TransitionEffect.translate({ y: WEB_BOTTOM_QUICK_ACTION_ROW_ENTRY_TRANSLATE_Y }).animation({
        duration: WEB_BOTTOM_QUICK_ACTION_ROW_ENTRY_DURATION_MS,
        curve: Curve.EaseOut,
        delay: this.resolveQuickActionRowEntryDelayMs(rowIndex)
      }),
      TransitionEffect.IDENTITY
    );
  }

  private resolveQuickActionEntryRowIndex(index: number, columnCount: number): number {
    const safeColumnCount = Math.max(1, Math.floor(columnCount));
    return Math.floor(Math.max(0, index) / safeColumnCount);
  }

  private resolveQuickActionRowEntryDelayMs(rowIndex: number): number {
    const safeRowIndex = Math.max(0, Math.floor(rowIndex));
    return Math.min(
      WEB_BOTTOM_QUICK_ACTION_ROW_ENTRY_MAX_DELAY_MS,
      safeRowIndex * WEB_BOTTOM_QUICK_ACTION_ROW_ENTRY_STAGGER_MS
    );
  }

  private beginFloatingActionContentEntry(): void {
    this.clearFloatingActionContentEntry();
    this.floatingActionContentEntryActive = true;
    this.floatingActionContentEntryTimer = setTimeout(() => {
      this.floatingActionContentEntryTimer = -1;
      this.floatingActionContentEntryActive = false;
    }, WEB_BOTTOM_QUICK_ACTION_ROW_ENTRY_BARRIER_MS);
  }

  private clearFloatingActionContentEntry(): void {
    if (this.floatingActionContentEntryTimer >= 0) {
      clearTimeout(this.floatingActionContentEntryTimer);
      this.floatingActionContentEntryTimer = -1;
    }
    this.floatingActionContentEntryActive = false;
  }

  @Builder
  private buildSecondaryActionsContent() {
    Column({ space: this.responsiveState.secondaryActionRowGap }) {
      ForEach(this.resolveExpandedSecondaryActions(), (item: BrowserBottomAddressPanelAction) => {
        this.buildSecondaryActionRow(item)
      }, (item: BrowserBottomAddressPanelAction) => this.buildActionRenderKey(item))
    }
    .width('100%')
    .constraintSize({ minHeight: '100%' })
    .justifyContent(FlexAlign.Start)
  }

  @Builder
  private buildSecondaryActionRow(item: BrowserBottomAddressPanelAction) {
    Button() {
      Row({ space: 10 }) {
        ForEach([this.buildActionRenderKey(item)], (_renderKey: string) => {
          this.buildSecondaryActionImageIcon(item)
        }, (renderKey: string) => renderKey)

        Text(item.title)
          .fontSize(WEB_BOTTOM_LIST_TEXT_SIZE)
          .fontWeight(FontWeight.Regular)
          .fontColor(this.resolveSecondaryActionTextColor(item))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)

        if (resourceStrPresent(item.trailingText)) {
          Text(item.trailingText ?? '')
            .fontSize(WEB_BOTTOM_LIST_TRAILING_TEXT_SIZE)
            .fontColor(this.resolveSecondaryActionTrailingTextColor(item))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .constraintSize({ maxWidth: 88 })
        }
      }
      .width('100%')
      .height(this.resolveSecondaryActionRowHeight())
      .padding({ left: 12, right: 12 })
      .alignItems(VerticalAlign.Center)
    }
    .width('100%')
    .height(this.resolveSecondaryActionRowHeight())
    .type(ButtonType.Normal)
    .backgroundColor(this.resolveSecondaryActionBackgroundColor(item, this.buildPanelActionPressKey(item)))
    .borderRadius(16)
    .stateEffect(false)
    .scale({
      x: this.resolveSecondaryActionScale(this.buildPanelActionPressKey(item)),
      y: this.resolveSecondaryActionScale(this.buildPanelActionPressKey(item))
    })
    .animation({
      duration: this.pressedActionId === this.buildPanelActionPressKey(item) ? WEB_BOTTOM_SECONDARY_ACTION_PRESS_DURATION_MS :
      WEB_BOTTOM_SECONDARY_ACTION_RELEASE_DURATION_MS,
      curve: this.pressedActionId === this.buildPanelActionPressKey(item) ? Curve.EaseOut :
      'interpolatingSpring(0, 1, 360, 24)'
    })
    .onTouch((event: TouchEvent) => {
      this.updatePressedAction(this.buildPanelActionPressKey(item), event.type, item.enabled);
    })
    .onClick(() => {
      this.dispatchPanelAction(item);
    })
  }

  @Builder
  private buildSecondaryActionImageIcon(item: BrowserBottomAddressPanelAction) {
    if (this.resolveActionAiraIconId(item) !== undefined) {
      AiraIcon({
        airaIconId: this.resolveActionAiraIconId(item),
        iconSize: WEB_BOTTOM_LIST_IMAGE_ICON_SIZE,
        iconColor: this.resolveSecondaryActionOperationalIconColor(item)
      })
        .opacity(this.resolveActionIconOpacity(item.enabled))
    } else if (this.resolveSecondaryActionImageFillColor(item) !== undefined) {
      Image(this.resolveActionImageIcon(item))
        .width(WEB_BOTTOM_LIST_IMAGE_ICON_SIZE)
        .height(WEB_BOTTOM_LIST_IMAGE_ICON_SIZE)
        .objectFit(ImageFit.Contain)
        .opacity(this.resolveActionIconOpacity(item.enabled))
        .fillColor(this.resolveSecondaryActionImageFillColor(item) as ResourceColor)
    } else {
      Image(this.resolveActionImageIcon(item))
        .width(WEB_BOTTOM_LIST_IMAGE_ICON_SIZE)
        .height(WEB_BOTTOM_LIST_IMAGE_ICON_SIZE)
        .objectFit(ImageFit.Contain)
        .opacity(this.resolveActionIconOpacity(item.enabled))
    }
  }

  private resolveSecondaryActionRowHeight(): number {
    return Math.max(this.responsiveState.secondaryActionRowHeight, WEB_BOTTOM_SECONDARY_CARD_ROW_MIN_HEIGHT);
  }

  private resolvePrimaryActions(): BrowserBottomAddressPanelAction[] {
    const liveSnapshot = this.resolveLiveActionSnapshot();
    const primaryActionOverrides = liveSnapshot !== undefined
      ? liveSnapshot.primaryActionOverrides
      : this.primaryActionOverrides;
    if (primaryActionOverrides !== undefined) {
      if (this.quickActionsOnly) {
        return this.resolveCurrentPanelActionStates(primaryActionOverrides);
      }
      return this.resolveCurrentPanelActionStates(
        primaryActionOverrides.slice(0, this.resolveQuickActionLimit())
      );
    }
    return this.resolveCurrentPanelActionStates(
      this.viewModel.buildPrimaryActions(this.buildActionInput(), this.resolveQuickActionLimit())
    );
  }

  private resolveSecondaryActions(): BrowserBottomAddressPanelAction[] {
    const liveSnapshot = this.resolveLiveActionSnapshot();
    const secondaryActionOverrides = liveSnapshot !== undefined
      ? liveSnapshot.secondaryActionOverrides
      : this.secondaryActionOverrides;
    if (secondaryActionOverrides !== undefined) {
      return this.resolveCurrentPanelActionStates(
        filterBrowserBottomAddressPanelActionsHiddenByVisiblePrimary(
          secondaryActionOverrides,
          this.resolvePrimaryActions()
        )
      );
    }
    return this.resolveCurrentPanelActionStates(
      this.viewModel.buildSecondaryActions(this.buildActionInput(), this.resolvePrimaryActions())
    );
  }

  private resolveCurrentPanelActionStates(
    actions: BrowserBottomAddressPanelAction[]
  ): BrowserBottomAddressPanelAction[] {
    return actions.map((action: BrowserBottomAddressPanelAction): BrowserBottomAddressPanelAction => {
      return this.resolveCurrentPanelActionState(action);
    });
  }

  private resolveCurrentPanelActionState(action: BrowserBottomAddressPanelAction): BrowserBottomAddressPanelAction {
    if (action.id === 'appProxySettings') {
      const appProxyActive = this.buildActionInput().appProxyActive === true;
      return {
        id: action.id,
        title: action.title,
        trailingText: action.trailingText,
        icon: action.icon,
        imageIcon: action.imageIcon,
        airaIconId: action.airaIconId,
        enabled: action.enabled,
        disabledMessage: action.disabledMessage,
        selected: appProxyActive,
        renderVersion: appProxyActive ? (action.renderVersion ?? 0) + 1 : action.renderVersion
      };
    }
    if (action.id !== 'newPrivateTab') {
      return action;
    }
    const privateModeActive = this.buildActionInput().privateModeActive;
    return {
      id: action.id,
      title: privateModeActive ? bottomPanelExitPrivate() : $r('app.string.bottom_panel_action_new_private_tab'),
      trailingText: privateModeActive ? bottomPanelExit() : $r('app.string.bottom_panel_action_new_private_tab_subtitle'),
      icon: action.icon,
      airaIconId: 'browser.toolbar.privacyMode',
      enabled: action.enabled,
      disabledMessage: action.disabledMessage,
      selected: privateModeActive,
      renderVersion: privateModeActive ? 1 : 0
    };
  }

  private resolveUnifiedQuickActions(): BrowserBottomAddressPanelAction[] {
    return this.resolveToolbarRenderSnapshot().actions;
  }

  private resolveBaseUnifiedQuickActions(): BrowserBottomAddressPanelAction[] {
    if (!this.shouldRenderUnifiedQuickActionsContent()) {
      return this.resolvePrimaryActions();
    }
    const liveSnapshot = this.resolveLiveActionSnapshot();
    const quickActionOverrides = liveSnapshot !== undefined
      ? liveSnapshot.quickActionOverrides
      : this.quickActionOverrides;
    if (quickActionOverrides !== undefined) {
      return this.resolveCurrentPanelActionStates(quickActionOverrides);
    }
    const actions: BrowserBottomAddressPanelAction[] = [];
    this.resolvePrimaryActions().concat(this.resolveSecondaryActions()).forEach((action: BrowserBottomAddressPanelAction) => {
      if (actions.some((item: BrowserBottomAddressPanelAction) => item.id === action.id)) {
        return;
      }
      actions.push(action);
    });
    return actions;
  }

  private applyLiveQuickActionOrder(
    actions: BrowserBottomAddressPanelAction[]
  ): BrowserBottomAddressPanelAction[] {
    if (this.liveQuickActionOrderIds.length <= 0) {
      return actions;
    }
    const orderedActions: BrowserBottomAddressPanelAction[] = [];
    this.liveQuickActionOrderIds.forEach((actionId: BrowserBottomAddressPanelActionId) => {
      const action = actions.find((item: BrowserBottomAddressPanelAction) => item.id === actionId);
      if (action !== undefined) {
        orderedActions.push(action);
      }
    });
    actions.forEach((action: BrowserBottomAddressPanelAction) => {
      if (!orderedActions.some((item: BrowserBottomAddressPanelAction) => item.id === action.id)) {
        orderedActions.push(action);
      }
    });
    return orderedActions;
  }

  private resolveExpandedSecondaryActions(): BrowserBottomAddressPanelAction[] {
    if (this.quickActionsOnly) {
      return [];
    }
    if (this.shouldRenderUnifiedQuickActionsContent()) {
      return this.resolveUnifiedQuickActions().slice(this.resolveToolbarPreviewActionLimit());
    }
    return this.resolveSecondaryActions();
  }

  private resolveQuickActionRowsForActions(
    actions: BrowserBottomAddressPanelAction[],
    columnCount: number = this.resolveQuickActionColumnCount()
  ): BrowserBottomAddressPanelActionGridRow[] {
    const columns = Math.max(1, Math.floor(columnCount));
    const rows: BrowserBottomAddressPanelActionGridRow[] = [];
    for (let index = 0; index < actions.length; index += columns) {
      rows.push({
        rowIndex: rows.length,
        actions: actions.slice(index, index + columns)
      });
    }
    return rows;
  }

  private buildQuickActionLayoutRenderKey(
    layoutState: BrowserBottomToolbarQuickActionLayoutState
  ): string {
    return `${this.liveBottomChromePresentation.contentPresentation}:layout:` +
      `columns=${layoutState.columnCount}:` +
      `panel=${this.roundLayoutValue(this.responsiveState.panelWidth)}:` +
      `content=${this.roundLayoutValue(this.responsiveState.contentMaxWidth)}:` +
      `pad=${this.roundLayoutValue(this.responsiveState.contentHorizontalPadding)}:` +
      `colGap=${this.roundLayoutValue(layoutState.columnGap)}:` +
      `rowGap=${this.roundLayoutValue(layoutState.rowGap)}:` +
      `card=${this.roundLayoutValue(layoutState.cardHeight)}:` +
      `button=${this.roundLayoutValue(layoutState.buttonSize)}:` +
      `groupPad=${this.roundLayoutValue(layoutState.groupVerticalPadding)}:` +
      `surfacePad=${this.roundLayoutValue(layoutState.surfaceVerticalPadding)}:` +
      `hint=${this.roundLayoutValue(layoutState.expansionHintSlotHeight)}:` +
      `hintGap=${this.roundLayoutValue(layoutState.expansionHintBottomGap)}`;
  }

  private roundLayoutValue(value: number): number {
    if (!Number.isFinite(value)) {
      return 0;
    }
    return Math.max(0, Math.round(value));
  }

  private resolvePrimaryActionRows(): BrowserBottomAddressPanelActionGridRow[] {
    return this.resolveQuickActionRowsForActions(this.resolvePrimaryActions());
  }

  private resolvePrimaryActionGridHeight(): number {
    return this.resolvePrimaryActionGridHeightForActionCount(this.resolvePrimaryActions().length);
  }

  private resolvePrimaryActionGridHeightForActionCount(actionCount: number): number {
    const rowCount = Math.ceil(Math.max(0, actionCount) / this.resolveQuickActionColumnCount());
    if (rowCount <= 0) {
      return 0;
    }
    return rowCount * this.responsiveState.quickActionCardHeight +
      (rowCount - 1) * this.responsiveState.quickActionRowGap +
      WEB_BOTTOM_QUICK_ACTION_GROUP_VERTICAL_PADDING * 2;
  }

  private resolveQuickActionButtonSize(): number {
    return BROWSER_BOTTOM_QUICK_ACTION_BUTTON_SIZE;
  }

  private resolveFloatingQuickActionLayoutState(): BrowserBottomToolbarQuickActionLayoutState {
    return this.resolveToolbarRenderSnapshot().layoutState;
  }

  private buildFloatingQuickActionLayoutState(
    actionCount: number,
    reserveExpansionHint: boolean = true,
    maxColumns: number = WEB_BOTTOM_QUICK_ACTION_MAX_COLUMNS
  ): BrowserBottomToolbarQuickActionLayoutState {
    const expansionHintSlotHeight = reserveExpansionHint ? BROWSER_BOTTOM_TOOLBAR_EXPANSION_HINT_ICON_SIZE : 0;
    const expansionHintBottomGap = reserveExpansionHint ? BROWSER_BOTTOM_TOOLBAR_EXPANSION_HINT_BOTTOM_GAP : 0;
    return this.toolbarExpansionViewModel.resolveQuickActionLayout({
      actionCount: actionCount,
      availableWidth: this.resolveFloatingQuickActionLayoutWidth(),
      availableHeight: Math.max(1,
        this.resolveFloatingQuickActionLayoutHeight() - this.resolveToolbarSystemSheetHeaderHeight()),
      preferredColumns: this.resolveQuickActionColumnCount(),
      maxColumns: maxColumns,
      buttonSize: reserveExpansionHint ? BROWSER_BOTTOM_QUICK_ACTION_BUTTON_SIZE :
        WEB_BOTTOM_TOOLBAR_SHEET_BUTTON_SIZE,
      labelBlockHeight: BROWSER_BOTTOM_QUICK_ACTION_VERTICAL_GAP + BROWSER_BOTTOM_QUICK_ACTION_LABEL_LINE_HEIGHT,
      columnGap: reserveExpansionHint ? this.responsiveState.quickActionColumnGap :
        WEB_BOTTOM_TOOLBAR_SHEET_COLUMN_GAP,
      rowGap: this.responsiveState.quickActionRowGap,
      groupHorizontalPadding: BROWSER_BOTTOM_QUICK_ACTION_GROUP_HORIZONTAL_PADDING,
      groupVerticalPadding: WEB_BOTTOM_QUICK_ACTION_GROUP_VERTICAL_PADDING,
      surfaceVerticalPadding: this.responsiveState.quickActionTopGap,
      expansionHintSlotHeight: expansionHintSlotHeight,
      expansionHintBottomGap: expansionHintBottomGap,
      lockButtonSize: !reserveExpansionHint
    });
  }

  private resolveToolbarRenderSnapshot(): BrowserBottomToolbarRenderSnapshot {
    const liveActionRevision = this.liveActionSnapshotRevision;
    const snapshot = this.toolbarRenderSnapshot;
    if (snapshot !== undefined &&
      snapshot.liveActionRevision === liveActionRevision &&
      snapshot.fallbackActionRevision === this.toolbarActionRevision &&
      snapshot.orderRevision === this.toolbarOrderRevision &&
      snapshot.layoutRevision === this.toolbarLayoutRevision &&
      snapshot.motionLayoutRevision === this.toolbarMotionLayoutRevision &&
      snapshot.presentationRevision === this.toolbarPresentationRevision &&
      snapshot.continuationRevision === this.liveReadingContinuationRevision) {
      return snapshot;
    }
    const actions = this.applyLiveQuickActionOrder(this.resolveBaseUnifiedQuickActions());
    const layoutState = this.buildFloatingQuickActionLayoutState(actions.length);
    const fullExpansionAvailable = this.shouldRenderFloatingActionSurface() &&
      layoutState.actionCount >
        this.toolbarExpansionViewModel.resolvePreviewActionLimit(layoutState.columnCount) &&
      layoutState.fullSurfaceHeight > layoutState.previewSurfaceHeight + 0.01;
    const nextSnapshot: BrowserBottomToolbarRenderSnapshot = {
      liveActionRevision: liveActionRevision,
      fallbackActionRevision: this.toolbarActionRevision,
      orderRevision: this.toolbarOrderRevision,
      layoutRevision: this.toolbarLayoutRevision,
      motionLayoutRevision: this.toolbarMotionLayoutRevision,
      presentationRevision: this.toolbarPresentationRevision,
      continuationRevision: this.liveReadingContinuationRevision,
      actions: actions,
      layoutState: layoutState,
      fullExpansionAvailable: fullExpansionAvailable,
      layoutRenderKey: this.buildQuickActionLayoutRenderKey(layoutState)
    };
    this.toolbarRenderSnapshot = nextSnapshot;
    return nextSnapshot;
  }

  private resolveFloatingQuickActionLayoutWidth(): number {
    const panelWidth = Math.max(0, this.responsiveState.panelWidth);
    const contentMaxWidth = Math.max(0, this.responsiveState.contentMaxWidth);
    if (contentMaxWidth <= 0) {
      return Math.max(1, panelWidth);
    }
    if (panelWidth <= 0) {
      return Math.max(1, contentMaxWidth);
    }
    return Math.max(1, Math.min(panelWidth, contentMaxWidth));
  }

  private resolveFloatingQuickActionLayoutHeight(): number {
    const maxPanelHeight = Math.max(1, this.responsiveState.panelMaxHeight);
    const hostHeight = Math.max(0, this.livePanelMotionState.overlayHostHeight);
    if (hostHeight > 0) {
      return Math.max(1, Math.min(hostHeight, maxPanelHeight) -
        BROWSER_BOTTOM_TOOLBAR_SYSTEM_SHEET_DRAG_BAR_HEIGHT);
    }
    const panelHeight = Math.max(0, this.livePanelMotionState.panelHeight);
    if (panelHeight > 0) {
      return Math.max(1, panelHeight - BROWSER_BOTTOM_TOOLBAR_SYSTEM_SHEET_DRAG_BAR_HEIGHT);
    }
    return Math.max(1, maxPanelHeight - BROWSER_BOTTOM_TOOLBAR_SYSTEM_SHEET_DRAG_BAR_HEIGHT);
  }

  private resolveToolbarPreviewActionLimit(): number {
    return this.toolbarExpansionViewModel.resolvePreviewActionLimit(this.resolveQuickActionColumnCount());
  }

  private resolveQuickActionLimit(): number {
    return Math.max(0, Math.floor(this.responsiveState.quickActionLimit));
  }

  private resolveQuickActionColumnCount(): number {
    const quickActionLimit = this.resolveQuickActionLimit();
    if (quickActionLimit <= 0) {
      return 1;
    }
    return Math.max(1, Math.min(
      quickActionLimit,
      WEB_BOTTOM_QUICK_ACTION_MAX_COLUMNS,
      this.resolvePlannedQuickActionColumnCount()
    ));
  }

  private resolvePlannedQuickActionColumnCount(): number {
    return Math.max(1, Math.min(WEB_BOTTOM_QUICK_ACTION_MAX_COLUMNS, Math.floor(this.responsiveState.quickActionColumns)));
  }

  private resolvePrimaryActionPlaceholderIndexes(actionCount: number, columnCount: number): number[] {
    const placeholderCount = Math.max(0, Math.max(1, Math.floor(columnCount)) - actionCount);
    const indexes: number[] = [];
    for (let index = 0; index < placeholderCount; index += 1) {
      indexes.push(index);
    }
    return indexes;
  }

  private resolveContentWidth(): Length {
    return this.responsiveState.contentMaxWidth > 0 ? '100%' : '100%';
  }

  private resolveContentMaxWidthConstraint(): Length {
    return this.responsiveState.contentMaxWidth > 0 ? this.responsiveState.contentMaxWidth : '100%';
  }

  private buildActionInput(): BrowserBottomAddressPanelBuildInput {
    const liveSnapshot = this.resolveLiveActionSnapshot();
    return liveSnapshot !== undefined ? liveSnapshot.actionInput : this.actionInput;
  }

  private buildActionRenderKey(item: BrowserBottomAddressPanelAction): string {
    return `${this.liveBottomChromePresentation.contentPresentation}:${item.id}:` +
      `${this.resolveActionRenderVersion(item)}:image:` +
      `${item.enabled ? 'enabled' : 'disabled'}:${item.selected === true ? 'selected' : 'idle'}:` +
      `${resourceStrKey(item.title)}:${resourceStrKey(item.trailingText ?? '')}:${resourceStrKey(item.disabledMessage)}`;
  }

  private buildPanelActionPressKey(item: BrowserBottomAddressPanelAction): string {
    return `panel-action-${item.id}`;
  }

  private resolveActionImageIcon(item: BrowserBottomAddressPanelAction): Resource {
    return item.imageIcon ?? $r('sys.media.ohos_ic_public_more');
  }

  private resolveActionAiraIconId(item: BrowserBottomAddressPanelAction): AiraRenderableIconId | undefined {
    if (item.airaIconId !== undefined) {
      return item.airaIconId;
    }
    if (item.imageIcon !== undefined) {
      return undefined;
    }
    return resolveBrowserBottomAddressPanelActionAiraIconId(item.id);
  }

  private resolveSecondaryActionOperationalIconColor(item: BrowserBottomAddressPanelAction): ResourceColor {
    return this.resolveSecondaryActionImageFillColor(item) ?? this.resolveSecondaryActionTextColor(item);
  }

  private resolveQuickActionCardBackgroundColor(item: BrowserBottomAddressPanelAction): ResourceColor {
    const actionBackgroundColor = this.buildQuickActionVisualState(item).backgroundColor;
    if (actionBackgroundColor !== undefined) {
      return actionBackgroundColor;
    }
    return resolveBrowserBottomExpandedToolbarActionColor(this.resolveNeutralThemeMode());
  }

  private resolveQuickActionCardImageFillColor(item: BrowserBottomAddressPanelAction): ResourceColor | undefined {
    const actionColor = this.buildQuickActionVisualState(item).imageFillColor;
    if (actionColor !== undefined) {
      return actionColor;
    }
    return resolveBrowserBottomExpandedToolbarActionIconColor(this.resolveNeutralThemeMode());
  }

  private resolveToolbarSystemSheetActionBackgroundColor(
    item: BrowserBottomAddressPanelAction
  ): ResourceColor {
    const actionBackgroundColor = this.buildQuickActionVisualState(item).backgroundColor;
    return actionBackgroundColor ??
      resolveBrowserBottomToolbarSheetActionColor(this.resolveNeutralThemeMode());
  }

  private resolveToolbarSystemSheetActionIconColor(
    item: BrowserBottomAddressPanelAction
  ): ResourceColor | undefined {
    const actionColor = this.buildQuickActionVisualState(item).imageFillColor;
    return actionColor ??
      resolveBrowserBottomExpandedToolbarActionIconColor(this.resolveNeutralThemeMode());
  }

  private buildQuickActionVisualState(item: BrowserBottomAddressPanelAction): BrowserBottomAddressPanelActionVisualState {
    return this.actionVisualViewModel.buildState(item, {
      defaultSelectedBackgroundColor: this.storedAccentColor,
      appProxyActiveBackgroundColor: this.storedAppProxyActiveBackgroundColor,
      selectedForegroundColor: this.storedSelectedIconForegroundColor
    });
  }

  private resolveActionRenderVersion(action: BrowserBottomAddressPanelAction): number {
    const toneVersion = this.resolveChromeIconTone() === 'dark' ? 100000 : 0;
    return toneVersion + (action.renderVersion ?? 0);
  }

  private buildHeaderImageIconRenderKey(actionId: string, renderVersion: number, rotationAngle: number): string {
    return `${this.liveBottomChromePresentation.contentPresentation}:${actionId}:${this.resolveChromeIconTone()}:` +
      `${this.resolveNeutralThemeMode()}:${renderVersion}:${rotationAngle}`;
  }

  private resolveLeadingHeaderActions(): BrowserBottomAddressPanelHeaderAction[] {
    if (this.liveBottomChromePresentation.leadingHeaderActions.length > 0) {
      return this.liveBottomChromePresentation.leadingHeaderActions;
    }
    return [];
  }

  private resolveTrailingHeaderActions(): BrowserBottomAddressPanelHeaderAction[] {
    if (this.liveBottomChromePresentation.trailingHeaderActions.length > 0) {
      return this.liveBottomChromePresentation.trailingHeaderActions;
    }
    return [];
  }

  private toolbarActionTapStartedAt: number = -1;

  private dispatchPanelAction(item: BrowserBottomAddressPanelAction): void {
    hilog.info(
      USER_AGENT_ACTION_DIAGNOSTIC_LOG_DOMAIN,
      USER_AGENT_ACTION_DIAGNOSTIC_LOG_TAG,
      `${USER_AGENT_ACTION_DIAGNOSTIC_PREFIX} panel-action id=%{public}s enabled=%{public}s`,
      item.id,
      item.enabled ? '1' : '0'
    );
    if (this.shouldIgnoreQuickActionGestureClick(item)) {
      return;
    }
    if (!item.enabled) {
      if (resourceStrPresent(item.disabledMessage)) {
        this.getUIContext().getPromptAction().showToast({ message: item.disabledMessage, duration: 1500 });
      }
      return;
    }
    this.toolbarActionTapStartedAt = Date.now();
    hilog.info(
      ROUTE_ACTION_DIAGNOSTIC_LOG_DOMAIN,
      ROUTE_ACTION_DIAGNOSTIC_LOG_TAG,
      '%{public}s panel_action_tap id=%{public}s expansionStage=%{public}s detent=%{public}s',
      ROUTE_ACTION_DIAGNOSTIC_PREFIX,
      item.id,
      this.toolbarExpansionStage,
      this.panelDetent
    );
    this.beginFloatingActionContentExit((): void => {
      this.finishAddressEditing(true);
      hilog.info(
        ROUTE_ACTION_DIAGNOSTIC_LOG_DOMAIN,
        ROUTE_ACTION_DIAGNOSTIC_LOG_TAG,
        '%{public}s panel_action_handoff id=%{public}s waitMs=%{public}d',
        ROUTE_ACTION_DIAGNOSTIC_PREFIX,
        item.id,
        Date.now() - this.toolbarActionTapStartedAt
      );
      this.onAction(item.id);
    });
  }

  private requestToolbarSystemSheetAction(item: BrowserBottomAddressPanelAction): void {
    if (this.shouldIgnoreQuickActionGestureClick(item)) {
      return;
    }
    if (!item.enabled) {
      if (resourceStrPresent(item.disabledMessage)) {
        this.getUIContext().getPromptAction().showToast({ message: item.disabledMessage, duration: 1500 });
      }
      return;
    }
    this.toolbarActionTapStartedAt = Date.now();
    hilog.info(
      ROUTE_ACTION_DIAGNOSTIC_LOG_DOMAIN,
      ROUTE_ACTION_DIAGNOSTIC_LOG_TAG,
      '%{public}s sheet_action_requested id=%{public}s',
      ROUTE_ACTION_DIAGNOSTIC_PREFIX,
      item.id
    );
    if (this.onShouldDispatchSheetActionImmediately(item.id)) {
      this.pendingToolbarSystemSheetAction = undefined;
      this.toolbarSystemSheetVisible = false;
      hilog.info(
        ROUTE_ACTION_DIAGNOSTIC_LOG_DOMAIN,
        ROUTE_ACTION_DIAGNOSTIC_LOG_TAG,
        '%{public}s sheet_action_immediate id=%{public}s waitMs=%{public}d',
        ROUTE_ACTION_DIAGNOSTIC_PREFIX,
        item.id,
        Date.now() - this.toolbarActionTapStartedAt
      );
      this.onAction(item.id);
      return;
    }
    this.pendingToolbarSystemSheetAction = item;
    this.toolbarSystemSheetVisible = false;
  }

  private openToolbarSystemSheet(): boolean {
    if (this.toolbarSystemSheetVisible) {
      return true;
    }
    if (!this.hasQuickActionSlotsAvailable()) {
      return false;
    }
    // Do not end an active address session here: on Home that path collapses the
    // persistent panel and tears down the host that owns this Sheet, so the Sheet
    // would appear and vanish. The native Sheet supplies its own backdrop and the
    // staged-address state is irrelevant to the action grid.
    this.pendingToolbarSystemSheetAction = undefined;
    this.toolbarSystemSheetEditing = false;
    this.resetToolbarAddSheet();
    this.syncToolbarSheetDisplayedActions();
    this.lockToolbarSystemSheetPresentation();
    this.toolbarSystemSheetDetentSelection = this.toolbarSystemSheetLockedPreviewHeight;
    this.toolbarSystemSheetVisible = true;
    this.onToolbarSystemSheetOpened(this.toolbarSystemSheetInstanceToken);
    return true;
  }

  private handleToolbarSystemSheetDisappear(): void {
    this.resetQuickActionReorderState();
    this.toolbarSystemSheetVisible = false;
    this.toolbarSystemSheetDetentSelection = 0;
    this.clearToolbarSystemSheetPresentationLock();
    this.toolbarSystemSheetEditing = false;
    this.resetToolbarAddSheet();
    const pendingAction = this.pendingToolbarSystemSheetAction;
    this.pendingToolbarSystemSheetAction = undefined;
    // A panel remount also unmounts the bound Sheet, which is indistinguishable
    // from a user dismissal here. The owner ignores reports from replaced
    // instances and debounces the rest, so a fast close-then-reopen does not flap.
    this.onToolbarSystemSheetDismissed(this.toolbarSystemSheetInstanceToken);
    if (pendingAction !== undefined) {
      hilog.info(
        ROUTE_ACTION_DIAGNOSTIC_LOG_DOMAIN,
        ROUTE_ACTION_DIAGNOSTIC_LOG_TAG,
        '%{public}s sheet_dismissed_handoff id=%{public}s waitMs=%{public}d',
        ROUTE_ACTION_DIAGNOSTIC_PREFIX,
        pendingAction.id,
        Date.now() - this.toolbarActionTapStartedAt
      );
      this.onAction(pendingAction.id);
    }
  }

  private dispatchHeaderAction(item: BrowserBottomAddressPanelHeaderAction): void {
    if (!item.enabled) {
      if (resourceStrPresent(item.disabledMessage)) {
        this.getUIContext().getPromptAction().showToast({ message: item.disabledMessage, duration: 1500 });
      }
      return;
    }
    if (this.shouldDispatchHeaderActionWithoutEditingStateChange(item.id)) {
      this.onHeaderAction(item.id);
      return;
    }
    this.finishAddressEditing(true);
    this.onHeaderAction(item.id);
  }

  private shouldDispatchHeaderActionWithoutEditingStateChange(actionId: string): boolean {
    return actionId === 'openTabs' || actionId === 'copyAddress';
  }

  private dispatchReliableHeaderAction(item: BrowserBottomAddressPanelHeaderAction): void {
    if (!this.reliableHeaderActionEnabled) {
      return;
    }
    this.reliableHeaderActionEnabled = false;
    this.finishAddressEditing(true);
    this.onHeaderAction(item.id);
    setTimeout(() => {
      this.reliableHeaderActionEnabled = true;
    }, WEB_BOTTOM_RELIABLE_HEADER_ACTION_THROTTLE_MS);
  }

  private findLiveHeaderAction(actionId: string): BrowserBottomAddressPanelHeaderAction | undefined {
    const leadingActions = this.resolveLeadingHeaderActions();
    for (let index = 0; index < leadingActions.length; index += 1) {
      if (leadingActions[index].id === actionId) {
        return leadingActions[index];
      }
    }
    const trailingActions = this.resolveTrailingHeaderActions();
    for (let index = 0; index < trailingActions.length; index += 1) {
      if (trailingActions[index].id === actionId) {
        return trailingActions[index];
      }
    }
    return undefined;
  }

  private isReliableHeaderAction(item: BrowserBottomAddressPanelHeaderAction): boolean {
    return item.triggerPolicy === 'reliableTrigger';
  }

  private handleBottomChromeIntent(intent: BrowserBottomChromeTapIntent): void {
    hilog.info(
      USER_AGENT_ACTION_DIAGNOSTIC_LOG_DOMAIN,
      USER_AGENT_ACTION_DIAGNOSTIC_LOG_TAG,
      `${USER_AGENT_ACTION_DIAGNOSTIC_PREFIX} chrome-intent kind=%{public}s action=%{public}s slot=%{public}s`,
      intent.kind,
      intent.actionId,
      intent.slotId
    );
    if (resourceStrPresent(intent.disabledMessage)) {
      this.getUIContext().getPromptAction().showToast({
        message: intent.disabledMessage,
        duration: 1500
      });
      return;
    }
    if (intent.kind === 'activate-editing') {
      this.enterAddressFocus(true);
      return;
    }
    if (intent.kind === 'clear-input') {
      this.clearAddressInput();
      return;
    }
    if (intent.kind === 'restore-current-address') {
      this.restoreCurrentWebAddress();
      return;
    }
    if (intent.kind === 'dispatch-panel-action') {
      this.onAction(intent.actionId as BrowserBottomAddressPanelActionId);
      return;
    }
    if (intent.kind !== 'dispatch-header-action') {
      return;
    }
    if (intent.actionId === 'bottomChromeMenu') {
      this.openToolbarSystemSheet();
      return;
    }
    const item = this.findLiveHeaderAction(intent.actionId);
    if (item === undefined) {
      this.onHeaderAction(intent.actionId);
      return;
    }
    if (this.isReliableHeaderAction(item)) {
      this.dispatchReliableHeaderAction(item);
      return;
    }
    this.dispatchHeaderAction(item);
  }

  private dispatchHomeSuggestion(suggestion: SearchSuggestion): void {
    this.finishAddressEditing(true);
    this.onOpenSuggestion(suggestion);
  }

  private enterAddressFocus(notifyInvocation: boolean): void {
    if (this.restingChromeSuppressed) {
      return;
    }
    if (notifyInvocation) {
      this.onAddressFocusPrepare();
    }
    if (!this.addressEditable) {
      if (notifyInvocation) {
        this.applyPanelDetent('middle');
      }
      return;
    }
    if (notifyInvocation) {
      this.applyPanelDetent('middle');
    }
    this.applyAddressFocusState(true, false);
    this.beginAddressFocusRequest();
    this.requestAddressFocusIfPending();
  }

  private syncRequestedPanelDetent(): void {
    this.applyRequestedPanelDetent();
    this.resumeOwnerRequestedAddressFocusIfReady();
  }

  private applyLivePresentation(presentation: BrowserBottomPanelLivePresentation): void {
    const nextRequestedAddressFocused = presentation.addressFocused;
    this.requestedAddressFocused = false;
    this.applyLivePanelMotionState(presentation.panelMotionState);
    this.applyBottomChromePresentation(presentation.bottomChromePresentation);
    this.applyLiveActionSnapshot(presentation.actionSnapshot);
    this.applyReadingContinuation(presentation.readingContinuation);
    this.applyAccountCapsule(presentation.accountCapsule);
    this.liveFloatingHeaderVisible = presentation.floatingHeaderVisible;
    this.syncPanelMotionState();
    this.syncBottomChromePresentation();
    this.requestedAddressFocused = nextRequestedAddressFocused;
    this.syncRequestedAddressFocused();
  }

  private applyReadingContinuation(
    presentation: BrowserBottomPanelReadingContinuationPresentation
  ): void {
    const previous = this.liveReadingContinuation;
    if (previous.visible === presentation.visible && previous.title === presentation.title &&
      previous.loading === presentation.loading) {
      return;
    }
    this.liveReadingContinuation = {
      visible: presentation.visible,
      title: presentation.title,
      loading: presentation.loading
    };
    this.liveReadingContinuationRevision += 1;
  }

  private shouldShowReadingContinuation(): boolean {
    return this.liveReadingContinuation.visible && this.shouldRenderUnifiedQuickActionsContent();
  }

  private applyAccountCapsule(presentation: BrowserBottomPanelAccountCapsulePresentation): void {
    const previous = this.liveAccountCapsule;
    if (previous.visible === presentation.visible && previous.label === presentation.label &&
      previous.avatarUri === presentation.avatarUri && previous.signedIn === presentation.signedIn &&
      previous.membershipBadge === presentation.membershipBadge) {
      return;
    }
    this.liveAccountCapsule = {
      visible: presentation.visible,
      label: presentation.label,
      avatarUri: presentation.avatarUri,
      signedIn: presentation.signedIn,
      membershipBadge: presentation.membershipBadge
    };
  }

  /**
   * The capsule shows continue reading when there is one, and the account card otherwise.
   *
   * Continue reading is concrete, in-progress content, so it outranks the account entry; the account
   * card fills the slot the rest of the time instead of leaving it blank.
   */
  private shouldShowAccountCapsule(): boolean {
    return this.liveAccountCapsule.visible && !this.shouldShowReadingContinuation();
  }

  private resolveReadingContinuationHeight(): number {
    return this.shouldShowReadingContinuation() ? WEB_BOTTOM_READING_CONTINUATION_HEIGHT : 0;
  }

  private applyLiveActionSnapshot(snapshot?: BrowserBottomPanelActionSnapshot): void {
    if (snapshot === undefined) {
      return;
    }
    const actionSnapshotChanged = this.liveActionSnapshotRevision !== snapshot.revision;
    this.liveActionSnapshot = snapshot;
    if (actionSnapshotChanged && !this.quickActionReorderActive) {
      this.syncLiveQuickActionOrder(this.resolveBaseUnifiedQuickActions());
    }
    if (actionSnapshotChanged) {
      this.liveActionSnapshotRevision = snapshot.revision;
    }
  }

  private resolveLiveActionSnapshot(): BrowserBottomPanelActionSnapshot | undefined {
    void this.liveActionSnapshotRevision;
    return this.liveActionSnapshot;
  }

  private shouldEnableQuickActionReorder(): boolean {
    return this.shouldEnableToolbarSystemSheetReorder() ||
      (this.livePresentationConnected &&
      !this.quickActionsOnly &&
      !this.viewerInfoActionEnabled &&
      this.isExpandedPanelDetent(this.panelDetent) &&
      this.shouldRenderUnifiedQuickActionsContent());
  }

  private shouldEnableToolbarSystemSheetReorder(): boolean {
    return this.livePresentationConnected &&
      this.toolbarSystemSheetVisible &&
      !this.quickActionsOnly &&
      !this.viewerInfoActionEnabled &&
      this.shouldRenderUnifiedQuickActionsContent();
  }

  private beginQuickActionNativeLongPress(index: number): void {
    // Lift only. Official onDrop fires after a finger-following slide, so a stationary release
    // would otherwise leave quickActionReorderActive set and ignore every later tap.
    const action = this.resolveQuickActionReorderTarget(index);
    if (action === undefined) {
      return;
    }
    this.applyQuickActionReorderGesture('longPress', action);
  }

  private beginQuickActionNativeDrag(index: number): void {
    const action = this.resolveQuickActionReorderTarget(index);
    if (action === undefined) {
      return;
    }
    this.applyQuickActionReorderGesture('dragStart', action);
  }

  private resolveQuickActionReorderTarget(index: number): BrowserBottomAddressPanelAction | undefined {
    if (!this.shouldEnableQuickActionReorder()) {
      return undefined;
    }
    return this.resolveUnifiedQuickActions()[index];
  }

  private moveToolbarSheetVisibleAction(from: number, to: number): void {
    const visible = this.toolbarSheetVisibleActions;
    if (from < 0 || from >= visible.length || from === to) {
      return;
    }
    const safeTargetIndex = Math.max(0, Math.min(to, visible.length - 1));
    const moved = visible.splice(from, 1);
    const movedAction = moved.length > 0 ? moved[0] : undefined;
    if (movedAction === undefined) {
      return;
    }
    visible.splice(safeTargetIndex, 0, movedAction);
    const nextOrder = visible.map(
      (item: BrowserBottomAddressPanelAction): BrowserBottomAddressPanelActionId => item.id
    );
    this.updateLiveQuickActionOrderIds(nextOrder);
    this.dragConsumedQuickActionId = movedAction.id;
    this.persistToolbarSheetMembership(nextOrder, this.toolbarParkedActionIds);
  }

  private handleQuickActionNativeMove(from: number, to: number): void {
    if (!this.shouldEnableQuickActionReorder() || from === to) {
      return;
    }
    if (this.toolbarSystemSheetVisible) {
      this.moveToolbarSheetVisibleAction(from, to);
      return;
    }
    const actions = this.resolveUnifiedQuickActions();
    const action = actions[from];
    if (action === undefined || actions.length <= 0) {
      return;
    }
    const safeTargetIndex = Math.max(0, Math.min(to, actions.length - 1));
    const nextActions = actions.slice();
    const movedActions = nextActions.splice(from, 1);
    const movedAction = movedActions.length > 0 ? movedActions[0] : undefined;
    if (movedAction === undefined) {
      return;
    }
    nextActions.splice(safeTargetIndex, 0, movedAction);
    const nextOrder = nextActions.map(
      (item: BrowserBottomAddressPanelAction): BrowserBottomAddressPanelActionId => item.id
    );
    this.updateLiveQuickActionOrderIds(nextOrder);
    this.dragConsumedQuickActionId = action.id;
    this.toolbarCustomizationCoordinator.persistPrimaryMove(
      action.id,
      safeTargetIndex,
      new BrowserToolbarCustomizationBoundary(
        this.privateMode ? 'session_ephemeral' : 'profile_persistent',
        this.privateMode ? 'private' : 'regular'
      )
    )
      .catch((_error: Error) => {
        this.syncLiveQuickActionOrder(this.resolveBaseUnifiedQuickActions());
        this.getUIContext().getPromptAction().showToast({
          message: $r('app.string.bottom_panel_toolbar_update_failed'),
          duration: 2200
        });
      });
  }

  private endQuickActionNativeDrag(): void {
    this.applyQuickActionReorderGesture('drop', undefined);
  }

  private noteQuickActionGridTouch(type: TouchType): void {
    if (type !== TouchType.Up) {
      return;
    }
    this.applyQuickActionReorderGesture('touchUp', undefined);
  }

  private shouldIgnoreQuickActionGestureClick(item: BrowserBottomAddressPanelAction): boolean {
    return this.applyQuickActionReorderGesture('click', item);
  }

  private applyQuickActionReorderGesture(
    kind: BrowserBottomToolbarReorderGestureKind,
    action: BrowserBottomAddressPanelAction | undefined
  ): boolean {
    const actionId = action === undefined ? '' : action.id;
    const effect = reduceBrowserBottomToolbarReorderGesture(
      this.quickActionReorderActive,
      this.quickActionLiftArmed,
      this.dragConsumedQuickActionId ?? '',
      kind,
      actionId
    );
    this.quickActionReorderActive = effect.reorderActive;
    this.quickActionLiftArmed = effect.liftArmed;
    if (effect.consumption === 'clear') {
      this.dragConsumedQuickActionId = undefined;
    } else if (effect.consumption === 'set' && action !== undefined) {
      this.dragConsumedQuickActionId = action.id;
    }
    if (effect.armClickGuard) {
      this.armQuickActionDragClickGuard();
    } else if (effect.clearClickGuard) {
      this.clearQuickActionDragClickGuard();
    }
    if (effect.performFeedback) {
      this.toolbarCustomizationCoordinator.performReorderFeedback();
    }
    return effect.swallowClick;
  }

  private armQuickActionDragClickGuard(): void {
    this.clearQuickActionDragClickGuard();
    this.quickActionDragClickGuardTimeout = setTimeout(() => {
      this.quickActionDragClickGuardTimeout = -1;
      this.dragConsumedQuickActionId = undefined;
      if (!this.quickActionReorderActive) {
        this.quickActionLiftArmed = false;
      }
    }, WEB_BOTTOM_QUICK_ACTION_DRAG_CLICK_GUARD_MS);
  }

  private syncLiveQuickActionOrder(actions: BrowserBottomAddressPanelAction[]): void {
    const nextOrder = actions.map(
      (item: BrowserBottomAddressPanelAction): BrowserBottomAddressPanelActionId => item.id
    );
    this.updateLiveQuickActionOrderIds(nextOrder);
  }

  private updateLiveQuickActionOrderIds(nextOrder: BrowserBottomAddressPanelActionId[]): void {
    if (this.isSameQuickActionOrder(nextOrder)) {
      return;
    }
    this.liveQuickActionOrderIds = nextOrder;
    this.toolbarOrderRevision += 1;
  }

  private isSameQuickActionOrder(nextOrder: BrowserBottomAddressPanelActionId[]): boolean {
    if (nextOrder.length !== this.liveQuickActionOrderIds.length) {
      return false;
    }
    for (let index = 0; index < nextOrder.length; index += 1) {
      if (nextOrder[index] !== this.liveQuickActionOrderIds[index]) {
        return false;
      }
    }
    return true;
  }

  private resetQuickActionReorderState(): void {
    this.quickActionReorderActive = false;
    this.quickActionLiftArmed = false;
    this.dragConsumedQuickActionId = undefined;
    this.clearQuickActionDragClickGuard();
  }

  private clearQuickActionDragClickGuard(): void {
    if (this.quickActionDragClickGuardTimeout < 0) {
      return;
    }
    clearTimeout(this.quickActionDragClickGuardTimeout);
    this.quickActionDragClickGuardTimeout = -1;
  }

  private syncPanelMotionStateFromProp(): void {
    if (this.livePresentationConnected) {
      return;
    }
    this.applyLivePanelMotionState(this.panelMotionState);
    this.syncPanelMotionState();
  }

  private syncBottomChromePresentationFromProp(): void {
    if (this.livePresentationConnected) {
      return;
    }
    this.applyBottomChromePresentation(this.bottomChromePresentation);
    this.syncBottomChromePresentation();
  }

  private applyRequestedPanelDetent(): void {
    const requestedDetent = this.resolveAllowedPanelDetent(this.livePanelMotionState.targetDetent);
    if (this.panelDetent === requestedDetent && this.panelTargetDetent === requestedDetent) {
      return;
    }
    if (this.shouldDeferRequestedCollapseToLow(requestedDetent)) {
      this.beginFloatingActionContentExit((): void => {
        this.beginDeferredRequestedCollapseToLow();
      });
      return;
    }
    this.applyPanelDetent(requestedDetent, true, true);
  }

  private syncPanelMotionState(): void {
    this.syncRequestedPanelDetent();
    this.syncImmediateLowDetentRequest();
  }

  // Mirrors the shell-owned open request. The shell owns whether the toolbar Sheet
  // should be open, so a layout-driven panel remount reopens it instead of
  // dropping it, and a request version re-opens it even when the requested flag was
  // already true across a fast close-then-reopen.
  private syncFloatingToolbarSearchOpenRequest(): void {
    const requestVersion = this.floatingToolbarSearchOpenRequestVersion;
    if (!this.floatingToolbarSearchRequestReady ||
      requestVersion <= this.handledFloatingToolbarSearchOpenRequestVersion) {
      return;
    }
    this.handledFloatingToolbarSearchOpenRequestVersion = requestVersion;
    this.enterAddressFocus(true);
  }

  private syncToolbarSystemSheetRequest(): void {
    const requestVersion = this.toolbarSystemSheetRequestVersion;
    const isNewRequest = requestVersion > this.handledToolbarSystemSheetRequestVersion;
    if (isNewRequest) {
      this.handledToolbarSystemSheetRequestVersion = requestVersion;
    }
    if (!this.toolbarSystemSheetRequested) {
      if (this.toolbarSystemSheetVisible) {
        this.toolbarSystemSheetVisible = false;
      }
      return;
    }
    // A fresh request always (re)opens; otherwise only a remount (Sheet not yet
    // bound) opens, so an already-open Sheet is left alone.
    if (!isNewRequest && this.toolbarSystemSheetVisible) {
      return;
    }
    // A custom homepage driving `openToolbar()` lands here. The native Sheet is
    // the only toolbar surface, so an unusable request must be reported back
    // instead of leaving the caller waiting on a panel that will never expand.
    if (!this.hasQuickActionSlotsAvailable()) {
      this.onToolbarSystemSheetUnavailable();
      return;
    }
    this.openToolbarSystemSheet();
  }

  private applyLivePanelMotionState(state: BrowserBottomPanelMotionState): void {
    if (Math.abs(this.livePanelMotionState.panelHeight - state.panelHeight) > 0.01) {
      this.toolbarMotionLayoutRevision += 1;
    }
    this.livePanelMotionState = state;
  }

  private syncImmediateLowDetentRequest(): void {
    const requestVersion = this.livePanelMotionState.immediateLowDetentRequestVersion;
    if (requestVersion <= 0 || this.handledImmediateLowDetentRequestVersion === requestVersion) {
      return;
    }
    this.handledImmediateLowDetentRequestVersion = requestVersion;
    const requestedDetent = this.resolveAllowedPanelDetent(this.livePanelMotionState.targetDetent);
    if (requestedDetent !== 'low') {
      return;
    }
    this.applyPanelDetent('low', false, this.shouldDeferRequestedPanelDetentNotification('low'));
  }

  private syncRequestedAddressFocused(): void {
    if (!this.requestedAddressFocused) {
      this.endInactiveAddressInputSession();
      return;
    }
    if (this.addressFocused === this.requestedAddressFocused) {
      this.requestAddressFocusIfPending();
      return;
    }
    this.resumeOwnerRequestedAddressFocusIfReady();
  }

  private resumeOwnerRequestedAddressFocusIfReady(): void {
    if (!this.requestedAddressFocused || this.addressFocused) {
      return;
    }
    this.enterAddressFocus(false);
  }

  private syncBottomChromePresentation(): void {
    const headerChanged = this.lastChromeHeaderPresentation !==
      this.liveBottomChromePresentation.headerPresentation;
    const contentChanged = this.lastChromeContentPresentation !==
      this.liveBottomChromePresentation.contentPresentation;
    this.lastChromeHeaderPresentation = this.liveBottomChromePresentation.headerPresentation;
    this.lastChromeContentPresentation = this.liveBottomChromePresentation.contentPresentation;
    this.syncAddressInputAdapterFromPresentation();
    this.syncEditingAddressTextFromProps();
    if (contentChanged) {
      this.resetToolbarExpansionStage();
    }
    if (!headerChanged && !contentChanged) {
      return;
    }
    this.endInactiveAddressInputSession();
    if (!headerChanged) {
      return;
    }
    this.playHeaderButtonsEnterAnimation();
  }

  private applyBottomChromePresentation(presentation: BrowserBottomChromePresentation): void {
    if (this.liveBottomChromePresentation.contentPresentation !== presentation.contentPresentation) {
      this.invalidateToolbarPresentationSnapshot();
    }
    this.liveBottomChromePresentation = presentation;
    this.liveAddressInput = presentation.addressInput;
    this.liveAddressDisplayText = presentation.centerContent.displayText;
    this.liveAddressPlaceholder = presentation.placeholder;
  }

  private syncAddressInputAdapterFromPresentation(): void {
    const nextActive = this.liveBottomChromePresentation.mode === 'center-active-editing';
    if (this.addressInputAdapterActive === nextActive) {
      return;
    }
    this.addressInputAdapterActive = nextActive;
    this.invalidateToolbarPresentationSnapshot();
    this.editingMotionFocusReady = false;
    if (nextActive) {
      this.resetToolbarExpansionStage();
    }
    if (!nextActive) {
      this.clearAddressSelectAllTimeout();
      this.clearAddressFocusRequest();
      this.restorableWebAddressText = '';
      this.editingAddressText = '';
      return;
    }
    this.editingAddressText = this.resolveInitialEditingAddressText();
    this.restorableWebAddressText = this.isWebContentMode() ? this.editingAddressText.trim() : '';
    if (this.isWebContentMode()) {
      this.onAddressChange(this.editingAddressText);
    }
    this.beginAddressFocusRequest();
  }

  private handleBottomChromeEditingFocusReady(): void {
    if (this.liveBottomChromePresentation.mode !== 'center-active-editing' ||
      !this.addressInputAdapterActive) {
      return;
    }
    this.editingMotionFocusReady = true;
    this.beginAddressFocusRequest();
    this.scheduleAddressFocus();
  }

  private playHeaderButtonsEnterAnimation(): void {
    this.clearHeaderButtonsEnterRequest();
    this.headerButtonsEnterProgress = 0;
    this.headerButtonsEnterTimeout = setTimeout(() => {
      this.headerButtonsEnterTimeout = -1;
      animateTo({
        duration: WEB_BOTTOM_HEADER_BUTTON_ENTER_DURATION_MS,
        curve: 'interpolatingSpring(0, 1, 360, 24)'
      }, () => {
        this.headerButtonsEnterProgress = 1;
      });
    }, WEB_BOTTOM_HEADER_BUTTON_ENTER_DELAY_MS);
  }

  private scheduleAddressFocus(): void {
    this.clearAddressFocusTimeout();
    this.requestAddressFocusIfPending();
  }

  private scheduleAddressFocusRetry(): void {
    if (!this.pendingAddressFocusRequest || this.addressFocusAttemptCount >= WEB_BOTTOM_INPUT_FOCUS_MAX_ATTEMPTS ||
      this.addressFocusTimeout >= 0) {
      return;
    }
    this.addressFocusTimeout = setTimeout(() => {
      this.addressFocusTimeout = -1;
      this.requestAddressFocusIfPending();
    }, WEB_BOTTOM_INPUT_FOCUS_RETRY_DELAY_MS);
  }

  private scheduleWebAddressSelectAll(): void {
    this.clearAddressSelectAllTimeout();
    if (!this.shouldSelectAllWebAddress()) {
      return;
    }
    this.addressSelectAllTimeout = setTimeout(() => {
      this.addressSelectAllTimeout = -1;
      if (!this.shouldSelectAllWebAddress()) {
        return;
      }
      this.addressInputController.setTextSelection(0, this.editingAddressText.length, {
        menuPolicy: MenuPolicy.HIDE
      });
    }, WEB_BOTTOM_INPUT_SELECT_ALL_DELAY_MS);
  }

  private requestAddressFocusIfPending(): void {
    if (this.restingChromeSuppressed) {
      this.clearAddressFocusRequest();
      return;
    }
    if (!this.pendingAddressFocusRequest || !this.addressInputMounted || !this.addressFocused ||
      !this.addressInputAdapterActive || !this.editingMotionFocusReady ||
      this.addressFocusAttemptCount >= WEB_BOTTOM_INPUT_FOCUS_MAX_ATTEMPTS ||
      (this.panelDetent !== 'middle' && this.panelTargetDetent !== 'middle')) {
      return;
    }
    this.clearAddressBlurRequest();
    this.setKeyboardAvoidMode();
    const accepted = focusControl.requestFocus(WEB_BOTTOM_INPUT_FOCUS_ID);
    this.addressFocusAttemptCount += 1;
    if (!accepted) {
      this.scheduleAddressFocusRetry();
      return;
    }
    this.scheduleAddressFocusRetry();
  }

  private acknowledgeAddressFocus(): void {
    this.clearAddressFocusRequest();
  }

  private beginAddressFocusRequest(): void {
    this.pendingAddressFocusRequest = true;
    this.addressFocusAttemptCount = 0;
  }

  private clearAddressFocusRequest(): void {
    this.pendingAddressFocusRequest = false;
    this.addressFocusAttemptCount = 0;
    this.clearAddressFocusTimeout();
  }

  private handleAddressInputChange(value: string): void {
    if (!this.addressInputAdapterActive) {
      return;
    }
    const displayValue = this.normalizeBulkAddressInputChange(value);
    this.editingAddressText = displayValue;
    this.onAddressChange(displayValue);
  }

  private handleAddressInputPaste(content: string, event: PasteEvent): void {
    const extractedUrl = extractFirstUrlFromText(content);
    if (extractedUrl.length === 0 || extractedUrl === content.trim()) {
      return;
    }
    event.preventDefault?.();
    this.handleAddressInputChange(extractedUrl);
  }

  private normalizeBulkAddressInputChange(value: string): string {
    const extractedUrl = extractFirstUrlFromText(value);
    if (extractedUrl.length === 0 || extractedUrl === value.trim()) {
      return value;
    }
    if (!this.isLikelyBulkAddressInputChange(value)) {
      return value;
    }
    return extractedUrl;
  }

  private isLikelyBulkAddressInputChange(value: string): boolean {
    const previousLength = this.editingAddressText.length;
    if (previousLength === 0) {
      return value.trim().length >= WEB_BOTTOM_ADDRESS_BULK_INPUT_MIN_DELTA;
    }
    return Math.abs(value.length - previousLength) >= WEB_BOTTOM_ADDRESS_BULK_INPUT_MIN_DELTA;
  }

  private syncEditingAddressTextFromProps(): void {
    if (!this.addressInputAdapterActive) {
      this.editingAddressText = '';
      return;
    }
    if (this.liveBottomChromePresentation.contentPresentation === 'home') {
      this.editingAddressText = this.liveAddressInput;
    }
  }

  private endInactiveAddressInputSession(): void {
    if (this.requestedAddressFocused) {
      return;
    }
    this.clearAddressFocusRequest();
    this.editingMotionFocusReady = false;
    this.restorableWebAddressText = '';
    this.applyAddressFocusState(false, true);
  }

  private blurAddressInput(): void {
    const ownsInputFocus = this.addressInputActuallyFocused;
    this.clearAddressFocusRequest();
    this.clearAddressBlurRequest();
    if (ownsInputFocus) {
      this.addressInputActuallyFocused = false;
      focusControl.requestFocus('');
      inputMethod.getController().hideTextInput()
        .catch(() => {});
    }
    this.restoreKeyboardAvoidMode();
  }

  private releaseAddressFocusSessionIfOwned(ownsLivePresentation: boolean): void {
    if (!ownsLivePresentation) {
      return;
    }
    this.blurAddressInput();
  }

  private clearAddressFocusTimeout(): void {
    if (this.addressFocusTimeout >= 0) {
      clearTimeout(this.addressFocusTimeout);
      this.addressFocusTimeout = -1;
    }
  }

  private clearAddressSelectAllTimeout(): void {
    if (this.addressSelectAllTimeout >= 0) {
      clearTimeout(this.addressSelectAllTimeout);
      this.addressSelectAllTimeout = -1;
    }
  }

  private clearAddressBlurRequest(): void {
    if (this.addressBlurTimeout >= 0) {
      clearTimeout(this.addressBlurTimeout);
      this.addressBlurTimeout = -1;
    }
  }

  private clearHeaderButtonsEnterRequest(): void {
    if (this.headerButtonsEnterTimeout >= 0) {
      clearTimeout(this.headerButtonsEnterTimeout);
      this.headerButtonsEnterTimeout = -1;
    }
  }

  private clearPanelDetentNotification(): void {
    if (this.panelDetentNotificationTimer >= 0) {
      clearTimeout(this.panelDetentNotificationTimer);
      this.panelDetentNotificationTimer = -1;
    }
    this.pendingPanelDetentNotification = undefined;
  }

  private beginFloatingActionContentExit(completion?: () => void): void {
    this.clearFloatingActionContentEntry();
    if (completion !== undefined) {
      this.pendingFloatingActionContentExitCompletion = completion;
    }
    if (this.floatingActionContentExitActive) {
      return;
    }
    if (!this.floatingActionContentSettled || !this.shouldSequenceFloatingActionContentExit()) {
      this.completeFloatingActionContentExitBarrier();
      return;
    }
    this.floatingActionContentSettled = false;
    this.floatingActionContentExitActive = true;
    this.clearFloatingActionContentExitTimer();
    this.floatingActionContentExitTimer = setTimeout(() => {
      this.floatingActionContentExitTimer = -1;
      this.completeFloatingActionContentExitBarrier();
    }, BROWSER_BOTTOM_PANEL_FLOATING_CONTENT_EXIT_BARRIER_MS);
  }

  private completeFloatingActionContentExitBarrier(): void {
    this.floatingActionContentExitActive = false;
    const completion = this.pendingFloatingActionContentExitCompletion;
    this.pendingFloatingActionContentExitCompletion = undefined;
    if (completion !== undefined) {
      completion();
    }
  }

  private clearFloatingActionContentExitBarrier(): void {
    this.clearFloatingActionContentExitTimer();
    this.pendingFloatingActionContentExitCompletion = undefined;
    this.floatingActionContentExitActive = false;
  }

  private clearFloatingActionContentExitTimer(): void {
    if (this.floatingActionContentExitTimer < 0) {
      return;
    }
    clearTimeout(this.floatingActionContentExitTimer);
    this.floatingActionContentExitTimer = -1;
  }

  private shouldDeferRequestedPanelDetentNotification(detent: HomeSearchPanelDetent): boolean {
    return detent === this.resolveAllowedPanelDetent(this.livePanelMotionState.targetDetent);
  }

  private dispatchPanelDetentChange(
    detent: HomeSearchPanelDetent,
    deferNotification: boolean
  ): void {
    if (!deferNotification) {
      this.clearPanelDetentNotification();
      this.onPanelDetentChange(detent);
      return;
    }
    this.pendingPanelDetentNotification = detent;
    if (this.panelDetentNotificationTimer >= 0) {
      return;
    }
    this.panelDetentNotificationTimer = setTimeout(() => {
      this.panelDetentNotificationTimer = -1;
      const pendingDetent = this.pendingPanelDetentNotification;
      this.pendingPanelDetentNotification = undefined;
      if (pendingDetent === undefined || pendingDetent !== this.panelDetent) {
        return;
      }
      this.onPanelDetentChange(pendingDetent);
    }, 0);
  }

  private applyPanelDetent(
    detent: HomeSearchPanelDetent,
    deferExpandedCollapseUntilSettled: boolean = true,
    deferPanelDetentNotification: boolean = false
  ): void {
    const nextDetent = this.resolveAllowedPanelDetent(detent);
    const previousDetent = this.panelDetent;
    if (nextDetent !== previousDetent) {
      this.panelVerticalMotionActive = true;
    }
    if (nextDetent !== 'middle') {
      this.clearFloatingActionContentEntry();
      this.floatingActionContentGestureRevealed = false;
    }
    if (nextDetent === 'low' &&
      this.isExpandedPanelDetent(previousDetent) &&
      this.floatingActionContentSettled &&
      this.shouldSequenceFloatingActionContentExit()) {
      this.beginFloatingActionContentExit((): void => {
        this.applyPanelDetent(detent, deferExpandedCollapseUntilSettled, deferPanelDetentNotification);
      });
      return;
    }
    this.panelTargetDetent = nextDetent;
    if (nextDetent === 'low' && this.isExpandedPanelDetent(previousDetent)) {
      this.floatingActionContentSettled = false;
    }
    if (deferExpandedCollapseUntilSettled &&
      nextDetent === 'low' &&
      this.isExpandedPanelDetent(previousDetent)) {
      this.panelDragHeight = 0;
      if (this.isHomeHeaderMode()) {
        this.homeDismissAfterLowSettlePending = true;
      }
      if (this.addressInputAdapterActive) {
        this.finishAddressEditing(true);
      }
      return;
    }
    this.panelDetent = nextDetent;
    if (!this.isExpandedPanelDetent(nextDetent)) {
      this.floatingActionContentSettled = false;
      this.resetQuickActionReorderState();
      this.panelDragHeight = 0;
    } else if (nextDetent !== previousDetent || this.panelDragHeight <= 0) {
      this.panelDragHeight = this.resolveFloatingStackMiddlePanelHeight();
    }
    if (this.isCollapsedPanelDetent(previousDetent) && this.isExpandedPanelDetent(nextDetent)) {
      this.resetToolbarExpansionStage();
    }
    if (nextDetent !== 'low') {
      this.homeDismissAfterLowSettlePending = false;
    }
    if (nextDetent !== previousDetent) {
      this.dispatchPanelDetentChange(nextDetent, deferPanelDetentNotification);
    }
    if (previousDetent !== 'low' && nextDetent === 'low') {
      this.resetToolbarExpansionStage();
      this.resetPanelContentScroll();
    }
    if (!this.isExpandedPanelDetent(nextDetent) && this.addressInputAdapterActive) {
      this.finishAddressEditing(true);
    }
  }

  private beginDeferredRequestedCollapseToLow(): void {
    this.clearFloatingActionContentEntry();
    this.panelTargetDetent = 'low';
    this.floatingActionContentSettled = false;
    this.panelDragHeight = 0;
    if (this.isHomeHeaderMode()) {
      this.homeDismissAfterLowSettlePending = true;
    }
  }

  private handleDetentPanelSettled(detent: HomeSearchPanelDetent): void {
    if (this.panelTargetDetent === detent && this.panelDetent !== detent) {
      this.applyPanelDetent(detent, false, this.shouldDeferRequestedPanelDetentNotification(detent));
    }
    this.panelVerticalMotionActive = false;
    if (detent === 'low' && this.homeDismissAfterLowSettlePending) {
      this.homeDismissAfterLowSettlePending = false;
      this.applyAddressFocusState(false, true);
      this.onHomeDismiss();
    }
    if (detent === 'middle') {
      this.panelDragHeight = this.resolveFloatingStackMiddlePanelHeight();
      const nextContentSettled = this.shouldRenderFloatingActionSurface();
      if (nextContentSettled && !this.floatingActionContentSettled &&
        !this.floatingActionContentGestureRevealed) {
        this.beginFloatingActionContentEntry();
      }
      this.floatingActionContentSettled = nextContentSettled;
      this.floatingActionContentGestureRevealed = false;
    } else {
      this.clearFloatingActionContentEntry();
      this.floatingActionContentSettled = false;
      this.floatingActionContentGestureRevealed = false;
    }
    this.onPanelSettled(detent);
  }

  private shouldDeferRequestedCollapseToLow(requestedDetent: HomeSearchPanelDetent): boolean {
    return requestedDetent === 'low' &&
      this.panelTargetDetent !== 'low' &&
      this.isExpandedPanelDetent(this.panelDetent);
  }

  private shouldDeferLowDetentChangeUntilSettled(): boolean {
    return this.panelTargetDetent === 'low' && this.isExpandedPanelDetent(this.panelDetent);
  }

  private shouldDeferHomeDismissUntilLowSettle(): boolean {
    return this.isExpandedPanelDetent(this.panelDetent) ||
      (this.panelTargetDetent === 'low' && this.panelDetent !== 'low');
  }

  private resetPanelContentScroll(): void {
    this.panelContentScroller.scrollTo({
      xOffset: 0,
      yOffset: 0,
      animation: {
        duration: 0,
        curve: Curve.Linear
      }
    });
  }

  private isCollapsedPanelDetent(detent: HomeSearchPanelDetent): boolean {
    return detent === 'peek' || detent === 'low';
  }

  private isExpandedPanelDetent(detent: HomeSearchPanelDetent): boolean {
    return detent === 'middle';
  }

  private resolveAllowedPanelDetent(detent: HomeSearchPanelDetent): HomeSearchPanelDetent {
    if (!this.livePanelMotionState.detentDragEnabled && detent !== 'peek') {
      return 'low';
    }
    if (!this.livePanelMotionState.peekEnabled && detent === 'peek') {
      return 'low';
    }
    return detent;
  }

  private applyAddressFocusState(focused: boolean, dismissKeyboard: boolean): void {
    const previousFocused = this.addressFocused;
    this.addressFocused = focused;
    if (!focused && dismissKeyboard) {
      this.blurAddressInput();
    }
    if (focused !== previousFocused) {
      this.invalidateToolbarPresentationSnapshot();
      this.onAddressFocusStateChange(focused);
    }
  }

  private invalidateToolbarPresentationSnapshot(): void {
    this.toolbarPresentationRevision += 1;
  }

  private finishAddressEditing(dismissKeyboard: boolean): void {
    this.clearAddressSelectAllTimeout();
    this.clearAddressFocusRequest();
    this.editingMotionFocusReady = false;
    this.restorableWebAddressText = '';
    this.applyAddressFocusState(false, dismissKeyboard);
  }

  private setKeyboardAvoidMode(): void {
    this.onKeyboardResizeSessionBegin();
  }

  private restoreKeyboardAvoidMode(): void {
    this.onKeyboardResizeSessionEnd();
  }

  private updatePressedAction(actionId: string, type: TouchType, enabled: boolean): void {
    if (!enabled) {
      this.pressedActionId = '';
      return;
    }
    if (type === TouchType.Down) {
      this.pressedActionId = actionId;
      return;
    }
    if (type === TouchType.Up || type === TouchType.Cancel) {
      this.pressedActionId = '';
    }
  }

  private runHeaderAction(actionId: string, enabled: boolean, action: () => void): void {
    if (!enabled) {
      return;
    }
    const now = Date.now();
    if (this.lastHeaderActionId === actionId && now - this.lastHeaderActionAt < WEB_BOTTOM_HEADER_ACTION_DEDUP_MS) {
      return;
    }
    this.lastHeaderActionId = actionId;
    this.lastHeaderActionAt = now;
    action();
  }

  private getAddressText(): ResourceStr {
    if (resourceStrPresent(this.liveAddressDisplayText)) {
      return this.liveAddressDisplayText;
    }
    if (this.liveAddressInput.trim().length > 0) {
      return this.liveAddressInput;
    }
    return this.liveAddressPlaceholder;
  }

  private shouldShowWebProtectionConfirmation(): boolean {
    const centerContent = this.liveBottomChromePresentation.centerContent;
    return this.liveBottomChromePresentation.effectiveWeb &&
      centerContent.activeLayer === 'display' &&
      centerContent.webProtectionFeedback.visible;
  }

  private resolveInitialEditingAddressText(): string {
    return this.liveAddressInput;
  }

  private clearAddressInput(): void {
    this.editingAddressText = '';
    this.onAddressChange('');
    this.beginAddressFocusRequest();
    this.requestAddressFocusIfPending();
  }

  private restoreCurrentWebAddress(): void {
    const value = this.restorableWebAddressText;
    if (value.length <= 0) {
      this.getUIContext().getPromptAction().showToast({
        message: $r('app.string.bottom_panel_no_editable_address'),
        duration: 1500
      });
      return;
    }
    this.editingAddressText = value;
    this.onAddressChange(value);
    this.beginAddressFocusRequest();
    this.requestAddressFocusIfPending();
    this.scheduleWebAddressSelectAll();
  }

  private shouldUseThreeBlockBottomChrome(): boolean {
    return (this.isHomeContentMode() || this.isWebContentMode()) && !this.viewerInfoActionEnabled;
  }

  private resolveFloatingHeaderInteractionWidth(): number {
    if (this.liveBottomChromePresentation.mode !== 'scroll-compact') {
      return 0;
    }
    return Math.max(1, this.liveBottomChromePresentation.compactFrame.centerWidth);
  }

  private resolveFloatingHeaderInteractionHeight(): number {
    if (this.liveBottomChromePresentation.mode !== 'scroll-compact') {
      return 0;
    }
    return Math.max(1, this.liveBottomChromePresentation.compactFrame.centerHeight);
  }

  private resolveFloatingHeaderInteractionOffsetY(): number {
    if (this.liveBottomChromePresentation.mode !== 'scroll-compact') {
      return 0;
    }
    return BROWSER_BOTTOM_ADDRESS_PANEL_FLOATING_VERTICAL_PADDING +
      BROWSER_BOTTOM_CHROME_LAYOUT_HEIGHT - this.resolveFloatingHeaderInteractionHeight();
  }

  private resolveBottomChromeGestureSource(
    startX: number,
    panelWidth: number
  ): BrowserBottomChromeGestureSource {
    void panelWidth;
    if (!this.shouldUseThreeBlockBottomChrome()) {
      return 'center-capsule';
    }
    return this.liveBottomChromePresentation.resolveGestureSource(startX);
  }

  private shouldOpenToolbarSystemSheetFromGesture(
    targetDetent: HomeSearchPanelDetent,
    offsetY: number,
    source: BrowserBottomChromeGestureSource
  ): boolean {
    void targetDetent;
    return source === 'center-capsule' &&
      this.hasQuickActionSlotsAvailable() &&
      !this.isAddressInputPresentationActive() &&
      !this.tabsOverviewMiddleBarGestureTriggered &&
      this.resolveMiddleBarSwipeUpTarget(source, offsetY) === 'toolbar' &&
      Number.isFinite(offsetY) &&
      offsetY < 0;
  }

  /** Whether the middle bar's upward drag opens the tab overview instead of the toolbar panel. */
  private isTabsOverviewPullEnabled(): boolean {
    return sharedPreferencesRepository.getPreferences().toolbarLayout
      .centerCapsuleSwipeUpActionId === 'tabs';
  }

  /**
   * What the middle bar's upward drag means for this drag.
   *
   * The two outcomes — open the tab overview, or let the toolbar panel have the gesture as it always
   * has — are answered in one place, and every consumer (the per-frame trigger, the release intercept,
   * the toolbar Sheet gate) asks this instead of re-deriving the condition. Deriving it separately is
   * what let the panel expand on release after the overview had already been asked for: the overview's
   * open then tore the freshly revealed panel down, which read as the toolbar panel flashing up and
   * vanishing.
   *
   * `offsetY` is the travel so far, so a release can be judged without waiting for an update frame.
   */
  private resolveMiddleBarSwipeUpTarget(
    source: BrowserBottomChromeGestureSource,
    offsetY: number
  ): 'tabs_overview' | 'toolbar' {
    if (source !== 'center-capsule' ||
      this.isAddressInputPresentationActive() ||
      !this.hasQuickActionSlotsAvailable()) {
      return 'toolbar';
    }
    if (!this.isTabsOverviewPullEnabled()) {
      // The middle bar's own choice: unless the user asked for the tab overview, an upward drag here
      // belongs to the toolbar exactly as it always has.
      return 'toolbar';
    }
    if (this.tabsOverviewMiddleBarGestureTriggered) {
      return 'tabs_overview';
    }
    return this.entryGesturePolicy.shouldClaim(offsetY, false) ? 'tabs_overview' : 'toolbar';
  }

  /**
   * Whether this frame's upward drag on the middle bar should open the tab overview.
   *
   * Claimed once per gesture, on the same small upward travel the toolbar's own reveal uses.
   */
  private shouldOpenTabsOverviewFromMiddleBar(offsetY: number): boolean {
    return !this.tabsOverviewMiddleBarGestureTriggered &&
      this.resolveMiddleBarSwipeUpTarget(this.activeChromeGestureSource, offsetY) === 'tabs_overview';
  }

  /**
   * Ask for the tab overview, and stop the toolbar's own reveal for the rest of this gesture.
   *
   * Latched, so the per-frame trigger and a release that follows it open the overview exactly once.
   */
  private beginMiddleBarTabsOverviewGesture(): void {
    if (this.tabsOverviewMiddleBarGestureTriggered) {
      return;
    }
    this.tabsOverviewMiddleBarGestureTriggered = true;
    // Nothing of the toolbar's own reveal may run under, or after, the overview's entry.
    this.floatingActionSurfacePrepared = false;
    this.floatingActionContentGestureRevealed = false;
    this.suppressBackdropForActiveToolbarSheetGesture = true;
    this.preserveExpandedBackdropForActiveToolbarGesture = false;
    this.clearFloatingActionGestureReveal();
    this.onOpenTabsOverview();
  }

  /**
   * Whether the toolbar's own backdrop work must stand down for this drag.
   *
   * The middle bar's swipe-up decision owns the gesture once it resolves to the overview, so the
   * toolbar's backdrop must not be staged under an overview that is already being opened. Judged from
   * the same decision as everything else, so the two can never disagree.
   */
  private shouldSuppressBackdropForToolbarSystemSheetGesture(
    source: BrowserBottomChromeGestureSource
  ): boolean {
    if (source !== 'center-capsule' ||
      !this.hasQuickActionSlotsAvailable() ||
      this.isAddressInputPresentationActive()) {
      return false;
    }
    return this.resolveMiddleBarSwipeUpTarget(source, 0) === 'tabs_overview';
  }

  private resolveBottomChromeMaterialTint(): ResourceColor {
    return resolveBrowserBottomChromeMaterialTintForMode(this.resolveNeutralThemeMode());
  }

  private bindActiveDownloadIndicator(): void {
    if (!this.activeDownloadIndicatorEnabled || this.downloadIndicatorListenerKey.length > 0) {
      return;
    }
    this.downloadIndicatorListenerKey = sharedDownloadRuntimeService.addCallbacksListener({
      onTaskListChange: (tasks: DownloadV2TaskEntity[]): void => {
        this.downloadIndicatorState = this.downloadToolbarIndicatorViewModel.buildState(tasks);
      }
    });
  }

  private unbindActiveDownloadIndicator(): void {
    if (this.downloadIndicatorListenerKey.length <= 0) {
      return;
    }
    sharedDownloadRuntimeService.removeCallbacksListener(this.downloadIndicatorListenerKey);
    this.downloadIndicatorListenerKey = '';
    this.downloadIndicatorState = createHiddenDownloadToolbarIndicatorState();
  }

  private resolveAddressInputPlaceholder(): ResourceStr {
    return this.addressInputAdapterActive ? this.liveAddressPlaceholder : '';
  }

  private resolveHeaderButtonEnterProgress(): number {
    return Math.max(0, Math.min(1, this.headerButtonsEnterProgress));
  }

  private resolveHeaderButtonEnterOpacity(): number {
    return 0.45 + (this.resolveHeaderButtonEnterProgress() * 0.55);
  }

  private resolveHeaderIconButtonOpacity(enabled: boolean): number {
    return this.resolveHeaderButtonEnterOpacity() * (enabled ? 1 : WEB_BOTTOM_DISABLED_OPACITY);
  }

  private resolveAddressTextOpacity(): number {
    return this.addressInputAdapterActive ? 0 : 1;
  }

  private resolveAddressTextColor(): ResourceColor {
    return resourceStrPresent(this.getAddressText()) ? this.resolvePrimaryTextColor() : this.resolveSecondaryTextColor();
  }

  private resolveHeaderButtonEnterScale(): number {
    return 0.72 + (this.resolveHeaderButtonEnterProgress() * 0.28);
  }

  private shouldHeaderActionReceiveTouch(enabled: boolean): boolean {
    return enabled;
  }

  private isHomeHeaderMode(): boolean {
    return this.liveBottomChromePresentation.headerPresentation === 'home';
  }

  private isHomeContentMode(): boolean {
    return this.liveBottomChromePresentation.contentPresentation === 'home';
  }

  private shouldMountExpandedScrollContent(): boolean {
    if (this.shouldUseFloatingActionPanel()) {
      return this.panelDetent === 'middle' ||
        this.shouldRevealExpandedContentFromDrag();
    }
    if (this.panelDetent === 'middle') {
      return true;
    }
    if (this.shouldRevealExpandedContentFromDrag()) {
      return true;
    }
    return this.isHomeContentMode();
  }

  private buildSearchChromeSurfaceState(): BrowserSearchChromeSurfaceState {
    return this.searchChromeSurfaceViewModel.buildState({
      contentMode: this.liveBottomChromePresentation.contentPresentation,
      panelDetent: this.panelDetent,
      addressEditing: this.addressInputAdapterActive,
      addressFocused: this.addressFocused,
      panelDragHeight: this.panelDragHeight,
      lowPanelDragHeight: this.resolveLowPanelDragHeight(),
      dragRevealThreshold: WEB_BOTTOM_DRAG_EXPANDED_CONTENT_REVEAL_THRESHOLD,
      expandedDragRevealSuppressed: this.livePanelMotionState.suppressExpandedContentFromDrag,
      actionPanelContentReady: this.isFloatingActionContentReady(),
      quickActionsOnly: this.quickActionsOnly,
      quickActionsAvailable: this.hasQuickActionSlotsAvailable(),
      suggestionsVisible: this.homeSuggestionsVisible,
      suggestionCount: this.homeSuggestions.length
    });
  }

  private shouldRenderPrimaryActionsContent(): boolean {
    return !this.shouldRenderUnifiedQuickActionsContent() &&
      this.resolvePrimaryActions().length > 0;
  }

  private shouldRenderUnifiedQuickActionsContent(): boolean {
    return this.hasQuickActionSlotsAvailable();
  }

  private hasQuickActionSlotsAvailable(): boolean {
    return (this.liveBottomChromePresentation.contentPresentation === 'web' ||
      this.isHomeContentMode() || this.quickActionsOnly) &&
      this.resolveQuickActionLimit() > 0 &&
      this.resolveQuickActionColumnCount() > 0;
  }

  private shouldRenderSecondaryActionsContent(): boolean {
    if (this.shouldUseFloatingActionPanel()) {
      return false;
    }
    if (this.shouldRenderFloatingSuggestionPanel()) {
      return false;
    }
    if (this.resolveExpandedSecondaryActions().length <= 0) {
      return false;
    }
    if (this.shouldRenderUnifiedQuickActionsContent()) {
      return false;
    }
    return true;
  }

  private shouldRenderQuickActionArea(): boolean {
    if (this.shouldUseFloatingActionPanel() && this.isAddressInputPresentationActive()) {
      return false;
    }
    return this.shouldRenderUnifiedQuickActionsContent() || this.shouldRenderPrimaryActionsContent();
  }

  private shouldDisableExpandedContentVerticalScroll(): boolean {
    return this.shouldRenderUnifiedQuickActionsContent() &&
      !this.isToolbarFullyExpanded() &&
      !this.shouldRenderSecondaryActionsContent();
  }

  private syncPanelDragHeight(frame: BrowserDetentBottomPanelGestureFrame): void {
    // The detent panel already tracks every pixel. The native toolbar sheet opens on release,
    // so its parent only needs the transition across the content reveal threshold.
    if (frame.phase === 'update' && this.activeChromeGestureSource === 'center-capsule' &&
      this.shouldUseThreeBlockBottomChrome() && !this.isAddressInputPresentationActive() &&
      !this.shouldRenderLegacyFloatingActionSurface()) {
      const threshold = this.resolveLowPanelDragHeight() + WEB_BOTTOM_DRAG_EXPANDED_CONTENT_REVEAL_THRESHOLD;
      if ((frame.panelHeight > threshold) === (this.panelDragHeight > threshold)) {
        return;
      }
    }
    this.panelDragHeight = frame.panelHeight;
  }

  private shouldRevealExpandedContentFromDrag(): boolean {
    if (this.livePanelMotionState.suppressExpandedContentFromDrag) {
      return false;
    }
    return this.panelDragHeight > this.resolveLowPanelDragHeight() + WEB_BOTTOM_DRAG_EXPANDED_CONTENT_REVEAL_THRESHOLD;
  }

  private resolveLowPanelDragHeight(): number {
    return BROWSER_BOTTOM_ADDRESS_PANEL_FLOATING_LOW_HEIGHT + Math.max(0, this.livePanelMotionState.bottomInset);
  }

  private resolveFloatingHeaderSurfaceHeight(): number {
    return BROWSER_BOTTOM_ADDRESS_PANEL_FLOATING_LOW_HEIGHT + Math.max(0, this.livePanelMotionState.bottomInset);
  }

  private buildDetentMotionState(): BrowserBottomPanelMotionState {
    return {
      targetDetent: this.panelTargetDetent,
      immediateLowDetentRequestVersion: this.livePanelMotionState.immediateLowDetentRequestVersion,
      bottomInset: this.livePanelMotionState.bottomInset,
      panelHeight: this.livePanelMotionState.panelHeight,
      middlePanelHeight: this.resolveMiddlePanelHeight(),
      overlayHostHeight: this.livePanelMotionState.overlayHostHeight,
      keyboardOverlayInset: this.livePanelMotionState.keyboardOverlayInset,
      floatingBottomLiftVp: this.livePanelMotionState.floatingBottomLiftVp,
      visible: this.livePanelMotionState.visible,
      detentDragEnabled: this.livePanelMotionState.detentDragEnabled,
      panelExpansionEnabled: this.livePanelMotionState.panelExpansionEnabled,
      suppressExpandedContentFromDrag: this.livePanelMotionState.suppressExpandedContentFromDrag,
      peekEnabled: this.livePanelMotionState.peekEnabled,
      peekGestureEnabled: this.livePanelMotionState.peekGestureEnabled,
      peekToLowAnimationDurationMs: this.livePanelMotionState.peekToLowAnimationDurationMs,
      collapseToPeekAnimationDurationMs: this.livePanelMotionState.collapseToPeekAnimationDurationMs
    };
  }

  private resolveMiddlePanelHeight(): number {
    if (!this.shouldRenderFloatingStackPanel()) {
      return 0;
    }
    const currentMiddleHeight = this.resolveFloatingStackMiddlePanelHeight();
    if (currentMiddleHeight > this.resolveLowPanelDragHeight()) {
      return currentMiddleHeight;
    }
    // The action surface is owned by the native Sheet. The persistent bottom
    // chrome still needs a real middle height so its gesture can track motion
    // while the Sheet is opened from the center capsule.
    if (this.hasQuickActionSlotsAvailable()) {
      return Math.max(
        this.resolveLowPanelDragHeight() + 1,
        this.resolveToolbarSystemSheetPreviewHeight(this.resolveToolbarRenderSnapshot().layoutState)
      );
    }
    return currentMiddleHeight;
  }

  private resolveFloatingStackHeightWithoutSuggestion(): number {
    if (this.shouldRenderFloatingActionSurface()) {
      return this.resolveFloatingActionSurfaceHeight();
    }
    return this.resolveFloatingHeaderSurfaceHeight();
  }

  private resolveFloatingActionSurfaceHeight(): number {
    if (!this.shouldRenderFloatingActionSurface()) {
      return WEB_BOTTOM_EXPANDED_CONTENT_IDLE_HEIGHT;
    }
    const layoutState = this.resolveFloatingQuickActionLayoutState();
    return (this.isToolbarFullyExpanded() ?
      layoutState.fullSurfaceHeight : layoutState.previewSurfaceHeight) + this.resolveReadingContinuationHeight();
  }

  private resolveFloatingExpandedHeaderHorizontalInset(): number {
    if (!this.shouldRenderFloatingActionSurface() || !this.hasQuickActionSlotsAvailable()) {
      return 0;
    }
    return Math.max(0, this.responsiveState.quickActionOuterInset);
  }

  private resolveFloatingStackMiddlePanelHeight(): number {
    const baseHeight = this.resolveFloatingStackHeightWithoutSuggestion();
    const suggestionHeight = this.resolveFloatingSuggestionPanelHeight();
    if (suggestionHeight <= 0) {
      return baseHeight;
    }
    return baseHeight +
      BROWSER_BOTTOM_PANEL_FLOATING_BLOCK_GAP +
      suggestionHeight;
  }

  private isToolbarFullExpansionAvailable(): boolean {
    return this.resolveToolbarRenderSnapshot().fullExpansionAvailable;
  }

  private isToolbarFullyExpanded(): boolean {
    return this.toolbarExpansionStage === 'full' && this.isToolbarFullExpansionAvailable();
  }

  private shouldShowToolbarExpansionHint(): boolean {
    return this.toolbarExpansionViewModel.shouldShowExpansionHint(this.isToolbarFullExpansionAvailable());
  }

  private resolveToolbarExpansionHintRotationAngle(): number {
    return this.toolbarExpansionViewModel.resolveExpansionHintRotationAngle(
      this.toolbarExpansionStage,
      this.isToolbarFullExpansionAvailable()
    );
  }

  private resolveToolbarSurfaceTransitionState(): BrowserBottomToolbarSurfaceTransitionState {
    return this.toolbarExpansionViewModel.resolveSurfaceTransition({
      actionSurfaceMounted: this.shouldMountFloatingActionSurface(),
      currentPanelHeight: this.panelDragHeight,
      lowPanelHeight: this.resolveLowPanelDragHeight(),
      previewPanelHeight: this.resolveFloatingQuickActionLayoutState().previewSurfaceHeight
    });
  }

  private resolveFloatingHeaderPresentationOpacity(): number {
    return this.liveFloatingHeaderVisible ? this.resolveToolbarSurfaceTransitionState().searchOpacity : 0;
  }

  private resetToolbarExpansionStage(): void {
    if (this.toolbarExpansionStage !== 'preview') {
      this.toolbarExpansionStage = 'preview';
    }
  }

  private resolveFloatingSuggestionPanelHeight(): number {
    if (!this.shouldReserveFloatingSuggestionPanelHeight()) {
      return 0;
    }
    const baseHeight = this.resolveFloatingHeaderSurfaceHeight();
    const maxPanelHeight = this.resolveMaxFloatingSuggestionPanelHeight();
    const availableHeight = maxPanelHeight - baseHeight - BROWSER_BOTTOM_PANEL_FLOATING_BLOCK_GAP;
    if (availableHeight <= 0) {
      return 0;
    }
    return availableHeight;
  }

  private resolveMaxFloatingSuggestionPanelHeight(): number {
    const hostHeight = this.livePanelMotionState.overlayHostHeight > 0 ? this.livePanelMotionState.overlayHostHeight :
      (this.livePanelMotionState.panelHeight > 0 ? this.livePanelMotionState.panelHeight :
        this.resolveFloatingStackHeightWithoutSuggestion());
    const bottomGap = BROWSER_BOTTOM_ADDRESS_PANEL_FLOATING_BOTTOM_GAP +
      Math.max(0, this.livePanelMotionState.keyboardOverlayInset) +
      Math.max(0, this.livePanelMotionState.floatingBottomLiftVp);
    const topInset = Math.max(WEB_BOTTOM_SUGGESTION_TOP_SAFE_GAP, this.topSafeInsetVp);
    return Math.max(BROWSER_BOTTOM_ADDRESS_PANEL_FLOATING_LOW_HEIGHT, hostHeight - bottomGap - topInset);
  }

  private shouldUseFloatingActionPanel(): boolean {
    return this.buildSearchChromeSurfaceState().floatingStackEnabled;
  }

  private shouldRenderFloatingStackPanel(): boolean {
    return this.buildSearchChromeSurfaceState().floatingStackEnabled;
  }

  private shouldRenderFloatingActionSurface(): boolean {
    return this.shouldRenderLegacyFloatingActionSurface() &&
      this.buildSearchChromeSurfaceState().actionPanelAvailable;
  }

  private shouldRenderLegacyFloatingActionSurface(): boolean {
    return false;
  }

  private shouldMountFloatingActionSurface(): boolean {
    return this.shouldRenderLegacyFloatingActionSurface() &&
      this.buildSearchChromeSurfaceState().actionPanelMounted;
  }

  private shouldPrepareFloatingActionSurface(): boolean {
    return this.floatingActionSurfacePrepared || this.shouldMountFloatingActionSurface();
  }

  private shouldMountFloatingActionContent(): boolean {
    return this.shouldRenderLegacyFloatingActionSurface() &&
      this.buildSearchChromeSurfaceState().actionPanelContentMounted;
  }

  private isFloatingActionContentReady(): boolean {
    return this.floatingActionContentSettled || this.floatingActionContentGestureRevealed;
  }

  private scheduleFloatingActionContentRevealAtBackdropThreshold(offsetY: number): void {
    if (this.floatingActionContentGestureRevealed || this.floatingActionContentSettled ||
      this.floatingActionGestureRevealTimer >= 0 ||
      this.activeChromeGestureSource !== 'center-capsule' ||
      this.toolbarExpansionStage !== 'preview' ||
      !this.shouldRenderFloatingActionSurface() ||
      !Number.isFinite(offsetY) ||
      offsetY > -BROWSER_BOTTOM_PANEL_FLOATING_CONTENT_REVEAL_DISTANCE) {
      return;
    }
    this.floatingActionGestureRevealTimer = setTimeout(() => {
      this.floatingActionGestureRevealTimer = -1;
      if (this.activeChromeGestureSource !== 'center-capsule' ||
        this.floatingActionContentSettled ||
        !this.shouldRenderFloatingActionSurface()) {
        return;
      }
      this.floatingActionContentGestureRevealed = true;
      this.beginFloatingActionContentEntry();
    }, 0);
  }

  private clearFloatingActionGestureReveal(): void {
    if (this.floatingActionGestureRevealTimer >= 0) {
      clearTimeout(this.floatingActionGestureRevealTimer);
      this.floatingActionGestureRevealTimer = -1;
    }
  }

  private shouldSequenceFloatingActionContentExit(): boolean {
    return this.toolbarExpansionStage === 'preview' &&
      this.isExpandedPanelDetent(this.panelDetent) &&
      this.shouldRenderFloatingActionSurface();
  }

  private isAddressInputPresentationActive(): boolean {
    return this.buildSearchChromeSurfaceState().inputPresentationActive;
  }

  private shouldRenderFloatingSuggestionPanel(): boolean {
    return this.shouldMountFloatingSuggestionPanel();
  }

  private shouldReserveFloatingSuggestionPanelHeight(): boolean {
    if (this.shouldMountFloatingSuggestionPanel()) {
      return true;
    }
    if (!this.isAddressInputPresentationActive()) {
      return false;
    }
    // Keep input geometry stable while suggestions are refreshed or briefly empty.
    return this.panelDetent === 'middle' || this.panelTargetDetent === 'middle';
  }

  private shouldMountFloatingSuggestionPanel(): boolean {
    return this.buildSearchChromeSurfaceState().suggestionsPanelMounted;
  }

  private resolveFloatingLayoutMode(): 'stack' | 'input' {
    return this.buildSearchChromeSurfaceState().floatingLayoutMode;
  }

  private shouldUseLightweightCollapsedSearchMotion(): boolean {
    return this.buildSearchChromeSurfaceState().lightweightCollapsedMotion;
  }

  private shouldSelectAllWebAddress(): boolean {
    return this.isWebContentMode() &&
      this.addressInputAdapterActive &&
      this.addressFocused &&
      this.editingAddressText.length > 0;
  }

  private shouldKeepFloatingHeaderDefaultChrome(): boolean {
    return this.resolveFloatingExpandedHeaderHorizontalInset() > 0;
  }

  private shouldUseCollapsedFloatingHeaderDarkBackground(): boolean {
    return this.resolveFloatingHeaderInsetProgress() <= 0.01;
  }

  private resolveFloatingHeaderInsetProgress(): number {
    if (this.resolveFloatingExpandedHeaderHorizontalInset() <= 0) {
      return 0;
    }
    return this.resolveFloatingHeaderTravelProgress();
  }

  private resolveFloatingHeaderGrayProgress(): number {
    return resolveBrowserBottomFloatingHeaderGrayProgress(this.resolveFloatingHeaderTravelProgress());
  }

  private resolveFloatingHeaderTravelProgress(): number {
    const middleHeight = this.resolveMiddlePanelHeight();
    const lowHeight = this.resolveLowPanelDragHeight();
    if (middleHeight <= lowHeight) {
      return 0;
    }
    if (this.panelDragHeight > 0) {
      const travelDistance = Math.max(1, middleHeight - lowHeight);
      return Math.max(0, Math.min(1, (this.panelDragHeight - lowHeight) / travelDistance));
    }
    if (this.panelDetent === 'middle' || this.panelTargetDetent === 'middle') {
      return 1;
    }
    return 0;
  }

  private resolveSecondaryActionBackgroundColor(
    item: BrowserBottomAddressPanelAction,
    pressKey: string
  ): ResourceColor {
    if (this.pressedActionId === pressKey) {
      return this.resolvePressedBackgroundColor();
    }
    return item.selected === true ? this.storedAccentColor : this.resolveCardBackgroundColorValue();
  }

  private resolveSecondaryActionImageFillColor(item: BrowserBottomAddressPanelAction): ResourceColor | undefined {
    if (item.selected === true) {
      return this.storedSelectedIconForegroundColor;
    }
    return undefined;
  }

  private resolveSecondaryActionTextColor(item: BrowserBottomAddressPanelAction): ResourceColor {
    if (!item.enabled) {
      return this.resolveSecondaryTextColor();
    }
    if (item.selected === true) {
      return this.storedSelectedIconForegroundColor;
    }
    return this.resolvePrimaryTextColor();
  }

  private resolveSecondaryActionTrailingTextColor(item: BrowserBottomAddressPanelAction): ResourceColor {
    if (item.selected === true) {
      return this.storedSelectedIconForegroundColor;
    }
    return this.resolveSecondaryTextColor();
  }

  private resolveSecondaryActionScale(pressKey: string): number {
    return this.pressedActionId === pressKey ? WEB_BOTTOM_SECONDARY_ACTION_PRESSED_SCALE : 1;
  }

  private resolvePressedBackground(actionId: string): ResourceColor {
    return this.pressedActionId === actionId ? this.resolvePressedBackgroundColor() :
      $r('sys.color.ohos_id_color_background_transparent');
  }

  private resolveCardBackgroundColorValue(): ResourceColor {
    return this.resolveNeutralContainerBackgroundColor();
  }

  private resolvePressedBackgroundColor(): ResourceColor {
    return resolveBrowserBottomNeutralPressedColor(this.resolveNeutralThemeMode());
  }

  private resolveIconColor(enabled: boolean): ResourceColor {
    if (!enabled) {
      return this.resolveSecondaryTextColor();
    }
    return this.resolveIconColorValue();
  }

  private resolveIconColorValue(): ResourceColor {
    return this.resolveNeutralPrimaryContentColor();
  }

  private resolveActionIconOpacity(enabled: boolean): number {
    return enabled ? BROWSER_BOTTOM_NEUTRAL_ICON_ENABLED_OPACITY : BROWSER_BOTTOM_NEUTRAL_ICON_DISABLED_OPACITY;
  }

  private resolveItemTextColor(enabled: boolean): ResourceColor {
    return enabled ? this.resolvePrimaryTextColor() : this.resolveSecondaryTextColor();
  }

  private isWebContentMode(): boolean {
    return this.liveBottomChromePresentation.contentPresentation === 'web';
  }

  private resolvePrimaryTextColor(): ResourceColor {
    return this.resolveNeutralPrimaryContentColor();
  }

  private resolveSecondaryTextColor(): ResourceColor {
    return this.resolveNeutralSecondaryContentColor();
  }

  private resolveNeutralContainerBackgroundColor(): ResourceColor {
    return resolveBrowserBottomNeutralContainerColor(this.resolveNeutralThemeMode());
  }

  private resolveNeutralPrimaryContentColor(): ResourceColor {
    return resolveBrowserBottomNeutralPrimaryColor(this.resolveNeutralThemeMode());
  }

  private resolveNeutralSecondaryContentColor(): ResourceColor {
    return resolveBrowserBottomNeutralSecondaryColor(this.resolveNeutralThemeMode());
  }

  private resolveNeutralThemeMode(): string {
    return this.storedResolvedThemeMode;
  }

  private resolveChromeIconTone(): AppChromeIconTone {
    return AppIconResources.chromeToneForResolvedThemeMode(this.storedResolvedThemeMode);
  }

}
