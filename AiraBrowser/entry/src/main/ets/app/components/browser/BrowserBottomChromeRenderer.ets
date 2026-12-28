import { BrowserAddressBarTabSwipeEvent } from '../../../core/browser/BrowserAddressBarTabSwipePolicy';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { accessibility } from '@kit.AccessibilityKit';
import {
  BROWSER_BOTTOM_PANEL_MOTION_DURATION_MS,
  buildBrowserBottomChromeMorphKeyframes,
  resolveBrowserBottomChromeCrossfadeCurve
} from '../../../core/browser/BrowserBottomPanelMotionTokens';
import {
  BrowserBottomAddressContextAction,
  BrowserBottomChromeFrame,
  BrowserBottomChromeMorph,
  BrowserBottomChromeMotionDirective,
  BrowserBottomChromePresentation,
  BrowserBottomChromeTapIntent,
  BrowserBottomChromeTapTarget,
  DEFAULT_BROWSER_BOTTOM_CHROME_PRESENTATION
} from '../../../core/browser/BrowserBottomChromePresentationViewModel';
import {
  SearchEngineId,
  SearchEngineRecord
} from '../../../common/models/BrowserModels';
import { AppChromeIconTone } from '../../../core/resources/AppIconResources';
import { resolveAppResourceText } from '../../../core/resources/AppResourceText';
import { resourceStrKey, resourceStrPresent } from '../../../core/browser/BrowserBottomPanelText';
import {
  BROWSER_BOTTOM_CHROME_LAYOUT_HEIGHT,
  BROWSER_BOTTOM_CHROME_RENDER_HEIGHT,
  BROWSER_BOTTOM_CHROME_TEXT_LINE_HEIGHT,
  BROWSER_BOTTOM_CHROME_TEXT_SIZE
} from '../../../core/browser/BrowserBottomAddressPanelMetrics';
import { AiraIcon } from '../common/AiraIcon';
import { SearchEngineIconResources } from '../search/SearchEngineIconResources';
import { BrowserSearchEnginePopupLayoutViewModel } from
  '../../../core/browser/BrowserSearchEnginePopupLayoutViewModel';
import {
  DownloadToolbarIndicatorState,
  createHiddenDownloadToolbarIndicatorState
} from '../../../core/download/DownloadToolbarIndicatorViewModel';
import { BrowserBottomChromeImmersiveMaterialSurface } from './BrowserBottomChromeImmersiveMaterialSurface';
import { ExquisiteFloatingMaterialSurface } from '../common/ExquisiteFloatingMaterialSurface';
import { BROWSER_EXQUISITE_MATERIAL_KEY } from '../../../core/theme/BrowserMaterialPolicy';
import { ArkUiFloatingMaterialSurface } from '../common/ArkUiFloatingMaterialSurface';
import { createInteractiveFloatingBarStyle, shouldInvertFloatingToolbarColors } from '../common/ArkUiMaterialAccess';
import {
  BROWSER_BOTTOM_CHROME_LIGHT_EDGE_HIGHLIGHT_COLOR
} from './BrowserFloatingGlassMaterialTokens';
import {
  createFloatingGlassMaterialIfAvailable,
  resolveFloatingGlassMaterialBackgroundColor,
  systemMaterialModifier
} from '../common/FloatingGlassMaterialTokens';

const BROWSER_BOTTOM_CHROME_ICON_SIZE: number = 22;
const BROWSER_BOTTOM_CHROME_EDGE_HIGHLIGHT_WIDTH: number = 0.5;
const BROWSER_SEARCH_ENGINE_POPUP_SHADOW_RADIUS: number = 40;
const BROWSER_BOTTOM_CHROME_ENABLED_OPACITY: number = 1;
const BROWSER_BOTTOM_CHROME_DISABLED_OPACITY: number = 0.42;
const BROWSER_BOTTOM_CHROME_PROGRESS_EPSILON: number = 0.001;
const BROWSER_BOTTOM_CHROME_UNIT_SCALE: ScaleOptions = { x: 1, y: 1 };
// Above this collapse progress the expanded rail is visually gone, so its nodes must stop taking
// touches and leave the compact capsule as the only live surface.
const BROWSER_BOTTOM_CHROME_COMPACT_HIT_TEST_PROGRESS: number = 0.5;
const EMPTY_BROWSER_BOTTOM_CHROME_TAP_TARGET: BrowserBottomChromeTapTarget =
  new BrowserBottomChromeTapTarget(new BrowserBottomChromeTapIntent('none'), false, '');
const BROWSER_BOTTOM_CHROME_DOWNLOAD_RING_SIZE: number = BROWSER_BOTTOM_CHROME_ICON_SIZE + 6;
const BROWSER_BOTTOM_CHROME_DOWNLOAD_RING_STROKE_WIDTH: number = 2;
const BROWSER_SEARCH_ENGINE_POPUP_WIDTH: number = 224;
const BROWSER_SEARCH_ENGINE_POPUP_ROW_HEIGHT: number = 48;
const BROWSER_SEARCH_ENGINE_POPUP_MAX_VISIBLE_ROWS: number = 6;
const BROWSER_SEARCH_ENGINE_POPUP_CONTENT_PADDING: number = 6;
const BROWSER_SEARCH_ENGINE_POPUP_TARGET_SPACE: number = 8;
const BROWSER_SEARCH_ENGINE_POPUP_RADIUS: number = 16;
const BROWSER_SEARCH_ENGINE_POPUP_ROW_RADIUS: number = 12;
const BROWSER_SEARCH_ENGINE_POPUP_ROW_HORIZONTAL_PADDING: number = 12;
const BROWSER_SEARCH_ENGINE_POPUP_ROW_GAP: number = 12;
const BROWSER_BOTTOM_ADDRESS_CONTEXT_MENU_LONG_PRESS_MS: number = 450;
const BROWSER_BOTTOM_ADDRESS_CONTEXT_MENU_WIDTH: number = 200;
const BROWSER_BOTTOM_ADDRESS_PASTE_BUTTON_HEIGHT: number = 44;
const BROWSER_BOTTOM_ADDRESS_PASTE_BUTTON_TEXT_SIZE: number = 16;
const BROWSER_BOTTOM_ADDRESS_PASTE_BUTTON_HORIZONTAL_PADDING: number = 12;
const BROWSER_BOTTOM_ADDRESS_PASTE_BUTTON_RADIUS: number = 6;
const BROWSER_WEB_PROTECTION_FEEDBACK_CROSSFADE_DURATION_MS: number = 180;
const PROTECTION_DEBUG_DOMAIN: number = 0x0000;
const PROTECTION_DEBUG_TAG: string = 'ProtectionCountDiag';
const PROTECTION_DEBUG_PREFIX: string = '[DEBUG-protection-count-20260808]';

@Component
struct BrowserBottomToolbarSurface {
  barStyle: FloatingTabBarStyle | undefined = undefined;
  @Prop useExquisiteMaterial: boolean = false;
  @Prop surfaceWidth: number = 1;
  @Prop surfaceHeight: number = 1;
  @Prop surfaceRadius: number = 0;
  @Prop interactiveContent: boolean = false;
  @Prop edgeHighlightColor: ResourceColor = BROWSER_BOTTOM_CHROME_LIGHT_EDGE_HIGHLIGHT_COLOR;
  @BuilderParam content: () => void = this.emptyBuilder;

  build() {
    if (this.useExquisiteMaterial) {
      ExquisiteFloatingMaterialSurface({
        surfaceWidth: this.surfaceWidth,
        surfaceHeight: this.surfaceHeight,
        surfaceRadius: this.surfaceRadius,
        interactiveContent: this.interactiveContent
      }) {
        this.content()
      }
    } else if (this.barStyle !== undefined) {
      ArkUiFloatingMaterialSurface({
        barStyle: this.barStyle,
        surfaceWidth: this.surfaceWidth,
        surfaceHeight: this.surfaceHeight,
        surfaceRadius: this.surfaceRadius,
        interactiveContent: this.interactiveContent,
        insetControls: true
      }) {
        this.content()
      }
    } else {
      Stack() {
        BrowserBottomChromeImmersiveMaterialSurface({
          surfaceWidth: this.surfaceWidth,
          surfaceHeight: this.surfaceHeight,
          surfaceRadius: this.surfaceRadius,
          edgeHighlightWidth: BROWSER_BOTTOM_CHROME_EDGE_HIGHLIGHT_WIDTH,
          edgeHighlightColor: this.edgeHighlightColor
        }) {
          this.content()
        }
      }
      .borderRadius(this.surfaceRadius)
      .shadow(ShadowStyle.OUTER_DEFAULT_SM)
    }
  }

  @Builder
  private emptyBuilder() {
  }
}

@Component
export struct BrowserBottomChromeRenderer {
  @State private animatedFrame: BrowserBottomChromeFrame = DEFAULT_BROWSER_BOTTOM_CHROME_PRESENTATION.frame;
  // Layout stays fixed. Only the visual transforms exist during the scroll transition.
  @State private scrollMorph: BrowserBottomChromeMorph | undefined = undefined;
  @State private animatedScrollCompactProgress: number = 0;
  // Keep both layouts mounted, but only paint both sets of glass during a cross-fade.
  @State private railCrossfadeActive: boolean = false;
  @State private outgoingDisplayText: ResourceStr = DEFAULT_BROWSER_BOTTOM_CHROME_PRESENTATION.centerContent.displayText;
  @State private incomingDisplayText: ResourceStr = DEFAULT_BROWSER_BOTTOM_CHROME_PRESENTATION.centerContent.displayText;
  @State private outgoingDisplayUsesSecondaryTone: boolean =
    DEFAULT_BROWSER_BOTTOM_CHROME_PRESENTATION.centerContent.displayUsesSecondaryTone;
  @State private incomingDisplayUsesSecondaryTone: boolean =
    DEFAULT_BROWSER_BOTTOM_CHROME_PRESENTATION.centerContent.displayUsesSecondaryTone;
  @State private outgoingDisplayViewportWidth: number = DEFAULT_BROWSER_BOTTOM_CHROME_PRESENTATION.frame.centerViewportWidth;
  @State private incomingDisplayViewportWidth: number = DEFAULT_BROWSER_BOTTOM_CHROME_PRESENTATION.frame.centerViewportWidth;
  @State private displaySwapProgress: number = 1;
  @State private promptText: ResourceStr = DEFAULT_BROWSER_BOTTOM_CHROME_PRESENTATION.centerContent.promptText;
  @State private webProtectionFeedbackVisible: boolean = false;
  @State private webProtectionFeedbackDisplayText: string = '';
  @State private webProtectionFeedbackAccessibilityLabel: string = '';
  @State private webProtectionFeedbackCrossfadeProgress: number = 0;
  @State private editingLayerHitTestEnabled: boolean = false;
  @State private addressContextMenuVisible: boolean = false;
  @State private searchEnginePopupVisible: boolean = false;
  /**
   * Global top of the search-engine popup's anchor. The popup is capped to the space above it so
   * the framework never flips the menu onto the keyboard. Deliberately not reactive: it is
   * refreshed on layout and on touch-down, both of which run before the popup reads it, so it
   * needs no render of its own.
   */
  private searchEnginePopupAnchorTopVp: number = 0;
  private searchEnginePopupLayout: BrowserSearchEnginePopupLayoutViewModel =
    new BrowserSearchEnginePopupLayoutViewModel();
  private pressedTargetIntent: BrowserBottomChromeTapIntent | undefined;
  private pressedTargetIntentKey: string = '';
  @State private leadingOuterVisualEnabled: boolean = false;
  @State private centerLeadingVisualEnabled: boolean = false;
  @State private centerPrimaryVisualEnabled: boolean = false;
  @State private trailingOuterVisualEnabled: boolean = false;
  private currentPresentation: BrowserBottomChromePresentation = DEFAULT_BROWSER_BOTTOM_CHROME_PRESENTATION;
  private targetFrame: BrowserBottomChromeFrame = DEFAULT_BROWSER_BOTTOM_CHROME_PRESENTATION.frame;
  /**
   * Fixed geometry of the collapsed capsule. It is read by build() rather than animated, which is
   * what lets the compact rail stay laid out for the whole lifetime of this component.
   */
  @State private compactFrame: BrowserBottomChromeFrame = DEFAULT_BROWSER_BOTTOM_CHROME_PRESENTATION.compactFrame;
  private targetScrollCompactProgress: number = 0;
  private motionVersion: number = 0;
  private focusReadyDispatched: boolean = false;
  private focusReadyTimer: number = -1;
  private lastDebugProtectionFeedbackVisible: boolean = false;
  private lastDebugProtectionFeedbackMode: string = '';
  @Prop
  @Watch('syncPresentation')
  presentation: BrowserBottomChromePresentation = DEFAULT_BROWSER_BOTTOM_CHROME_PRESENTATION;
  @Prop materialTint: ResourceColor = '';
  @StorageProp(BROWSER_EXQUISITE_MATERIAL_KEY) private exquisiteMaterial: boolean = false;
  // Keep one automatic material per renderer across all segments and both rails.
  // GENTLE and SMOOTH retain their separate, non-inverting TabBar materials.
  private readonly invertToolbarColors: boolean = shouldInvertFloatingToolbarColors();
  private readonly centerBarStyle: FloatingTabBarStyle | undefined =
    createInteractiveFloatingBarStyle(this.invertToolbarColors);
  private readonly leadingBarStyle: FloatingTabBarStyle | undefined =
    this.invertToolbarColors ? this.centerBarStyle : createInteractiveFloatingBarStyle(false);
  private readonly trailingBarStyle: FloatingTabBarStyle | undefined =
    this.invertToolbarColors ? this.centerBarStyle : createInteractiveFloatingBarStyle(false);
  private readonly compactBarStyle: FloatingTabBarStyle | undefined =
    this.invertToolbarColors ? this.centerBarStyle : createInteractiveFloatingBarStyle(false);
  @Prop materialShadowColor: ResourceColor = '';
  @Prop edgeHighlightColor: ResourceColor = BROWSER_BOTTOM_CHROME_LIGHT_EDGE_HIGHLIGHT_COLOR;
  @Prop primaryIconColor: ResourceColor = '';
  @Prop disabledIconColor: ResourceColor = '';
  @Prop primaryTextColor: ResourceColor = '';
  @Prop secondaryTextColor: ResourceColor = '';
  /**
   * API 26's color inversion only resolves when the material subtree receives
   * special system color resources. Keep the explicit colors as a fallback for
   * callers that render this component without adaptive material support.
   */
  @Prop adaptiveForeground: boolean = true;
  @Prop pressedBackgroundColor: ResourceColor = '';
  @Prop downloadProgressColor: ResourceColor = '';
  @Prop downloadIndicatorState: DownloadToolbarIndicatorState = createHiddenDownloadToolbarIndicatorState();
  @Prop chromeIconTone: AppChromeIconTone = 'light';
  @Prop tabSwipeEnabled: boolean = false;
  @Prop tabSwipeActive: boolean = false;
  @Prop tabSwipeOffsetRatio: number = 0;
  @Prop tabSwipeTargetAddress: string = '';
  @Prop tabSwipeDirection: number = 0;
  onTabSwipe: (event: BrowserAddressBarTabSwipeEvent) => void = (_event: BrowserAddressBarTabSwipeEvent) => {};
  private tabSwipeGestureStarted: boolean = false;
  private tabSwipeLastOffsetX: number = 0;
  private tabSwipeLastOffsetY: number = 0;
  @Prop reliableActionsEnabled: boolean = true;
  @Prop addressContextMenuEnabled: boolean = false;
  /** Window top safe inset, used to bound the search-engine popup to the space above its anchor. */
  @Prop topSafeInsetVp: number = 0;
  @BuilderParam editingLayer: () => void = this.emptyBuilder;
  onIntent: (intent: BrowserBottomChromeTapIntent) => void = (_intent: BrowserBottomChromeTapIntent) => {};
  onLongPressIntent: (intent: BrowserBottomChromeTapIntent) => void =
    (_intent: BrowserBottomChromeTapIntent) => {};
  onAddressContextAction: (action: BrowserBottomAddressContextAction) => void =
    (_action: BrowserBottomAddressContextAction) => {};
  onSelectSearchEngine: (engineId: SearchEngineId) => void = (_engineId: SearchEngineId) => {};
  onEditingFocusReady: () => void = () => {};

  aboutToAppear(): void {
    this.currentPresentation = this.presentation;
    this.targetFrame = this.presentation.frame;
    this.animatedFrame = this.presentation.frame;
    this.compactFrame = this.presentation.compactFrame;
    this.targetScrollCompactProgress = this.presentation.scrollCompactProgress;
    this.animatedScrollCompactProgress = this.presentation.scrollCompactProgress;
    this.railCrossfadeActive = false;
    this.scrollMorph = undefined;
    this.initializeDisplayContent(this.presentation);
    this.applyPresentationMetadata(this.presentation);
    this.webProtectionFeedbackCrossfadeProgress =
      this.shouldPresentWebProtectionFeedback(this.presentation) ? 1 : 0;
    if (this.presentation.mode === 'center-active-editing') {
      this.scheduleImmediateFocusReady();
    }
  }

  aboutToDisappear(): void {
    this.cancelTabSwipe();
    this.invalidateActiveMotion();
    this.clearFocusReadyTimer();
    this.searchEnginePopupVisible = false;
    this.addressContextMenuVisible = false;
    this.clearPressedTargetIntent();
  }

  build() {
    Stack({ alignContent: Alignment.Top }) {
      this.buildExpandedRail()
      this.buildCompactRail()
    }
    .width('100%')
    .height(BROWSER_BOTTOM_CHROME_LAYOUT_HEIGHT)
    // While the capsule is the presented chrome this rail-sized box must not answer for itself;
    // children stay live, so the capsule layer keeps working.
    .hitTestBehavior(this.isCompactChromePresented() ? HitTestMode.None : HitTestMode.Transparent)
  }

  @Builder
  private buildExpandedRail() {
    Row({ space: 0 }) {
      this.buildLeadingOuterMaterial()
      Blank()
        .width(this.animatedFrame.leadingGap)
        .height(1)
        .hitTestBehavior(HitTestMode.None)
      this.buildCenterMaterialRail()
      Blank()
        .width(this.animatedFrame.trailingGap)
        .height(1)
        .hitTestBehavior(HitTestMode.None)
      this.buildTrailingOuterMaterial()
    }
    .width('100%')
    .height(BROWSER_BOTTOM_CHROME_RENDER_HEIGHT)
    .justifyContent(FlexAlign.Center)
    .alignItems(VerticalAlign.Top)
    .opacity(this.scrollMorph?.expandedOpacity ?? (1 - this.resolveScrollCompactProgress()))
    .transition(TransitionEffect.IDENTITY)
    .visibility(this.railCrossfadeActive || this.animatedScrollCompactProgress < 1 ?
      Visibility.Visible : Visibility.Hidden)
    // Faded out, this rail is still mounted and still spans the full width. Disowning the subtree
    // keeps the invisible rail from claiming taps beside the capsule; siblings are untouched, so the
    // capsule fades in over it and stays live.
    .hitTestBehavior(this.isCompactChromePresented() ?
      HitTestMode.BLOCK_DESCENDANTS : HitTestMode.Transparent)
  }

  // The native surface and its restore button share the same bottom-aligned box.
  @Builder
  private buildCompactRail() {
    Stack({ alignContent: Alignment.Bottom }) {
      Stack({ alignContent: Alignment.Center }) {
        BrowserBottomToolbarSurface({
          barStyle: this.compactBarStyle,
          useExquisiteMaterial: this.exquisiteMaterial,
          surfaceWidth: this.compactFrame.centerWidth,
          surfaceHeight: this.compactFrame.centerHeight,
          surfaceRadius: this.compactFrame.centerRadius,
          edgeHighlightColor: this.edgeHighlightColor
        }) {
          Stack({ alignContent: Alignment.Center }) {
            // The inset pads the display text only. Keeping it off the tap surface lets the whole
            // 96x32 capsule answer the restore tap instead of the 76x24 content box, so the capsule's
            // visible edge is not a dead band that falls through to the page.
            Stack({ alignContent: Alignment.Center }) {
              Text(this.presentation.centerContent.displayText)
                .width(this.compactFrame.centerViewportWidth)
                .height(BROWSER_BOTTOM_CHROME_TEXT_LINE_HEIGHT)
                .fontSize(BROWSER_BOTTOM_CHROME_TEXT_SIZE)
                .lineHeight(BROWSER_BOTTOM_CHROME_TEXT_LINE_HEIGHT)
                .halfLeading(true)
                .textVerticalAlign(TextVerticalAlign.CENTER)
                .fontColor(this.presentation.centerContent.displayUsesSecondaryTone ?
                  this.resolveSecondaryTextForeground() : this.resolvePrimaryTextForeground())
                .fontWeight(FontWeight.Regular)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .textAlign(TextAlign.Center)
                .opacity(this.tabSwipeActive ? 0 : (this.scrollMorph?.compactLabelOpacity ?? 1))
                .scale(this.scrollMorph?.compactLabelScale ?? {
                  x: this.compactFrame.centerDisplayScale,
                  y: this.compactFrame.centerDisplayScale
                })
                .hitTestBehavior(HitTestMode.None)
            }
            .width('100%')
            .height('100%')
            .padding({
              left: this.compactFrame.centerHorizontalPadding,
              right: this.compactFrame.centerHorizontalPadding,
              top: this.compactFrame.centerVerticalPadding,
              bottom: this.compactFrame.centerVerticalPadding
            })
            .hitTestBehavior(HitTestMode.None)
            if (this.tabSwipeActive) {
              this.buildTabSwipeText(this.compactFrame.centerViewportWidth, this.compactFrame.centerDisplayScale)
            }
          }
          .width('100%')
          .height('100%')
        }
        this.buildCompactTapSurface()
      }
      .width(this.compactFrame.centerWidth)
      .height(this.compactFrame.centerHeight)
      .borderRadius(this.compactFrame.centerRadius)
      .scale(this.scrollMorph?.compactScale ?? BROWSER_BOTTOM_CHROME_UNIT_SCALE)
      .translate({ y: this.scrollMorph?.compactY ?? 0 })
    }
    .width(this.compactFrame.centerWidth)
    .height(BROWSER_BOTTOM_CHROME_LAYOUT_HEIGHT)
    .opacity(this.scrollMorph?.compactOpacity ?? this.resolveScrollCompactProgress())
    .transition(TransitionEffect.IDENTITY)
    .visibility(this.railCrossfadeActive || this.animatedScrollCompactProgress > 0 ?
      Visibility.Visible : Visibility.Hidden)
    // This rail stays above the address field even at zero opacity. None only excludes the rail
    // itself; its material/layout descendants can still swallow the address field's center touches.
    .hitTestBehavior(this.isCompactChromePresented() ? HitTestMode.None : HitTestMode.BLOCK_DESCENDANTS)
  }

  @Builder
  private buildCompactTapSurface() {
    Button()
      .width('100%')
      .height('100%')
      .type(ButtonType.Normal)
      .backgroundColor($r('sys.color.ohos_id_color_background_transparent'))
      .borderRadius(this.compactFrame.centerRadius)
      .stateEffect(true)
      .focusable(false)
      .focusOnTouch(false)
      .enabled(this.isPhysicalTargetInteractive('compact-body'))
      .accessibilityText(resolveAppResourceText(this.resolveLiveTapTarget('compact-body').accessibilityText))
      // Collapsed, the capsule is the only chrome and the header host no longer blocks the page, so
      // the blocking lives here instead: confined to the capsule's own box.
      .hitTestBehavior(this.isPhysicalTargetInteractive('compact-body') ?
        HitTestMode.BLOCK_HIERARCHY : HitTestMode.None)
      .onTouch((event: TouchEvent) => {
        if (event.type === TouchType.Down) {
          this.capturePressedTargetIntent('compact-body');
        } else if (event.type === TouchType.Cancel) {
          this.clearPressedTargetIntent();
        }
      })
      .gesture(
        GestureGroup(
          GestureMode.Exclusive,
          PanGesture({ fingers: 1, direction: PanDirection.Horizontal, distance: 12 })
            .onActionStart((event: GestureEvent) => { this.startTabSwipe(event); })
            .onActionUpdate((event: GestureEvent) => { this.emitTabSwipe('update', event); })
            .onActionEnd((event: GestureEvent) => { this.emitTabSwipe('end', event); })
            .onActionCancel(() => { this.cancelTabSwipe(); }),
          TapGesture().onAction(() => { this.handleTap('compact-body'); })
        )
      )
      .onGestureJudgeBegin((info: GestureInfo, event: BaseGestureEvent) => {
        return this.judgeTabSwipe(info, event);
      })
  }

  @Builder
  private buildLeadingOuterMaterial() {
    Stack({ alignContent: Alignment.Center }) {
      BrowserBottomToolbarSurface({
        barStyle: this.leadingBarStyle,
        useExquisiteMaterial: this.exquisiteMaterial,
        surfaceWidth: this.animatedFrame.leadingOuterWidth,
        surfaceHeight: this.resolveOuterVisualSize(this.animatedFrame.leadingOuterWidth),
        surfaceRadius: this.resolveOuterVisualSize(this.animatedFrame.leadingOuterWidth) / 2,
        edgeHighlightColor: this.edgeHighlightColor
      }) {
        Stack({ alignContent: Alignment.Center }) {
          AiraIcon({
            airaIconId: this.presentation.leadingOuterIconId,
            iconSize: BROWSER_BOTTOM_CHROME_ICON_SIZE,
            iconColor: this.resolveIconForeground(this.leadingOuterVisualEnabled)
          })
            .opacity(this.resolveVisualIconOpacity(this.leadingOuterVisualEnabled))
            .hitTestBehavior(HitTestMode.None)
        }
        .width('100%')
        .height('100%')
      }
      this.buildTapSurface('leading-outer')
    }
    .width(this.animatedFrame.leadingOuterWidth)
    .height(this.resolveOuterVisualSize(this.animatedFrame.leadingOuterWidth))
    .borderRadius(this.resolveOuterVisualSize(this.animatedFrame.leadingOuterWidth) / 2)
    .opacity(this.scrollMorph?.outerOpacity ?? this.animatedFrame.outerOpacity)
    .scale(this.scrollMorph?.outerScale ?? BROWSER_BOTTOM_CHROME_UNIT_SCALE)
    .translate({
      x: this.scrollMorph?.outerTravel ?? 0,
      y: this.resolveOuterVisualOffsetY(this.animatedFrame.leadingOuterWidth) + (this.scrollMorph?.expandedY ?? 0)
    })
    .hitTestBehavior(this.isPhysicalTargetInteractive('leading-outer') ?
      HitTestMode.Default : HitTestMode.None)
  }

  @Builder
  private buildTrailingOuterMaterial() {
    Stack({ alignContent: Alignment.Center }) {
      BrowserBottomToolbarSurface({
        barStyle: this.trailingBarStyle,
        useExquisiteMaterial: this.exquisiteMaterial,
        surfaceWidth: this.animatedFrame.trailingOuterWidth,
        surfaceHeight: this.resolveOuterVisualSize(this.animatedFrame.trailingOuterWidth),
        surfaceRadius: this.resolveOuterVisualSize(this.animatedFrame.trailingOuterWidth) / 2,
        edgeHighlightColor: this.edgeHighlightColor
      }) {
        Stack({ alignContent: Alignment.Center }) {
          if (this.presentation.trailingOuterIconId === 'browser.toolbar.tabs') {
            AiraIcon({
              airaIconId: 'browser.toolbar.tabs',
              iconSize: BROWSER_BOTTOM_CHROME_ICON_SIZE,
              iconColor: this.resolveIconForeground(this.trailingOuterVisualEnabled)
            })
              .opacity(this.resolveVisualIconOpacity(this.trailingOuterVisualEnabled))
              .hitTestBehavior(HitTestMode.None)
          } else {
            AiraIcon({
              airaIconId: this.presentation.trailingOuterIconId,
              iconSize: BROWSER_BOTTOM_CHROME_ICON_SIZE,
              iconColor: this.resolveIconForeground(this.trailingOuterVisualEnabled)
            })
              .opacity(this.resolveVisualIconOpacity(this.trailingOuterVisualEnabled))
              .hitTestBehavior(HitTestMode.None)
          }
        }
        .width('100%')
        .height('100%')
      }
      this.buildTapSurface('trailing-outer')
    }
    .width(this.animatedFrame.trailingOuterWidth)
    .height(this.resolveOuterVisualSize(this.animatedFrame.trailingOuterWidth))
    .borderRadius(this.resolveOuterVisualSize(this.animatedFrame.trailingOuterWidth) / 2)
    .opacity(this.scrollMorph?.outerOpacity ?? this.animatedFrame.outerOpacity)
    .scale(this.scrollMorph?.outerScale ?? BROWSER_BOTTOM_CHROME_UNIT_SCALE)
    .translate({
      x: -(this.scrollMorph?.outerTravel ?? 0),
      y: this.resolveOuterVisualOffsetY(this.animatedFrame.trailingOuterWidth) + (this.scrollMorph?.expandedY ?? 0)
    })
    .hitTestBehavior(this.isPhysicalTargetInteractive('trailing-outer') ?
      HitTestMode.Default : HitTestMode.None)
  }

  @Builder
  private buildCenterMaterialRail() {
    Stack({ alignContent: Alignment.Top }) {
      Stack({ alignContent: Alignment.Center }) {
        BrowserBottomToolbarSurface({
          barStyle: this.centerBarStyle,
          useExquisiteMaterial: this.exquisiteMaterial,
          interactiveContent: true,
          surfaceWidth: this.animatedFrame.centerWidth,
          surfaceHeight: this.animatedFrame.centerHeight,
          surfaceRadius: this.animatedFrame.centerRadius,
          edgeHighlightColor: this.edgeHighlightColor
        }) {
          Row({ space: 0 }) {
            this.buildCenterLeadingSlot()
            this.buildCenterViewport()
            this.buildCenterPrimarySlot()
            Stack()
              .width(this.animatedFrame.centerAccessoryGap)
              .height(1)
              .hitTestBehavior(HitTestMode.None)
            this.buildCenterSecondarySlot()
          }
          .width('100%')
          .height('100%')
          .alignItems(VerticalAlign.Center)
          .padding({
            left: this.animatedFrame.centerHorizontalPadding,
            right: this.animatedFrame.centerHorizontalPadding,
            top: this.animatedFrame.centerVerticalPadding,
            bottom: this.animatedFrame.centerVerticalPadding
          })
        }
      }
      .width(this.animatedFrame.centerWidth)
      .height(this.animatedFrame.centerHeight)
      .borderRadius(this.animatedFrame.centerRadius)
      .scale(this.scrollMorph?.expandedScale ?? BROWSER_BOTTOM_CHROME_UNIT_SCALE)
      .translate({ y: this.scrollMorph?.expandedY ?? 0 })
    }
    .width(this.animatedFrame.centerWidth)
    .height(BROWSER_BOTTOM_CHROME_RENDER_HEIGHT)
    .hitTestBehavior(HitTestMode.Transparent)
  }

  @Builder
  private buildCenterLeadingSlot() {
    Stack({ alignContent: Alignment.Center }) {
      if (this.shouldShowDownloadIndicator()) {
        Progress({
          value: this.downloadIndicatorState.progressValue,
          total: 100,
          type: ProgressType.Ring
        })
          .width(BROWSER_BOTTOM_CHROME_DOWNLOAD_RING_SIZE)
          .height(BROWSER_BOTTOM_CHROME_DOWNLOAD_RING_SIZE)
          .style({
            strokeWidth: BROWSER_BOTTOM_CHROME_DOWNLOAD_RING_STROKE_WIDTH,
            enableSmoothEffect: true,
            status: this.resolveDownloadProgressStatus()
          })
          .color(this.downloadProgressColor)
          .backgroundColor(this.disabledIconColor)
          .opacity(this.animatedFrame.menuOpacity + this.animatedFrame.editingOpacity)
          .hitTestBehavior(HitTestMode.None)

        AiraIcon({
          airaIconId: 'browser.toolbar.activeDownload',
          iconSize: BROWSER_BOTTOM_CHROME_ICON_SIZE,
          iconColor: this.resolvePrimaryIconForeground()
        })
          .opacity(this.animatedFrame.menuOpacity + this.animatedFrame.editingOpacity)
          .hitTestBehavior(HitTestMode.None)
        this.buildTapSurface('center-leading')
      } else if (this.isSearchEngineMenuVisible()) {
        if (this.resolveSelectedSearchEngineIcon() !== undefined) {
          Image(this.resolveSelectedSearchEngineIcon() as Resource)
            .width(BROWSER_BOTTOM_CHROME_ICON_SIZE)
            .height(BROWSER_BOTTOM_CHROME_ICON_SIZE)
            .objectFit(ImageFit.Contain)
            .opacity(this.animatedFrame.editingOpacity)
            .hitTestBehavior(HitTestMode.None)
        } else {
          AiraIcon({
            airaIconId: 'browser.toolbar.search',
            iconSize: BROWSER_BOTTOM_CHROME_ICON_SIZE,
            iconColor: this.resolvePrimaryIconForeground()
          })
            .opacity(this.animatedFrame.editingOpacity)
            .hitTestBehavior(HitTestMode.None)
        }
        this.buildSearchEngineMenuTapSurface()
      } else {
          AiraIcon({
            airaIconId: this.presentation.centerLeadingIconId,
            iconSize: BROWSER_BOTTOM_CHROME_ICON_SIZE,
            iconColor: this.resolveIconForeground(this.centerLeadingVisualEnabled)
          })
            .opacity(this.animatedFrame.menuOpacity *
              this.resolveVisualIconOpacity(this.centerLeadingVisualEnabled))
          .hitTestBehavior(HitTestMode.None)
        this.buildTapSurface('center-leading')
      }
    }
    .width(this.animatedFrame.centerLeadingWidth)
    .height(this.animatedFrame.centerViewportHeight)
    .borderRadius(BROWSER_BOTTOM_CHROME_RENDER_HEIGHT / 2)
    .clip(true)
    .hitTestBehavior(this.isPhysicalTargetInteractive('center-leading') ?
      HitTestMode.Default : HitTestMode.None)
  }

  @Builder
  private buildSearchEngineMenuTapSurface() {
    Button()
      .width('100%')
      .height('100%')
      .type(ButtonType.Normal)
      .backgroundColor($r('sys.color.ohos_id_color_background_transparent'))
      .stateEffect(this.centerBarStyle === undefined)
      .focusable(false)
      .focusOnTouch(false)
      .enabled(this.isTargetEnabled(this.resolveLiveTapTarget('center-leading')))
      .accessibilityText(resolveAppResourceText(this.resolveLiveTapTarget('center-leading').accessibilityText))
      .hitTestBehavior(this.isTargetEnabled(this.resolveLiveTapTarget('center-leading')) ?
        HitTestMode.Default : HitTestMode.None)
      // The popup's own height is derived from this, so it must reflect the anchor's real
      // on-screen top rather than its untransformed layout slot.
      .onAreaChange((_oldArea: Area, newArea: Area) => {
        this.rememberSearchEnginePopupAnchorTop(this.parseAreaPosition(newArea.globalPosition.y));
      })
      .onTouch((event: TouchEvent) => {
        if (event.type === TouchType.Down) {
          // The frame that opens the popup has to know the anchor's top already, and onAreaChange
          // has not necessarily reported it for this mount yet, so take it from the press itself.
          this.rememberSearchEnginePopupAnchorTop(this.parseAreaPosition(event.target.area.globalPosition.y));
        }
      })
      .onClick(() => {
        if (!this.isTargetEnabled(this.resolveLiveTapTarget('center-leading'))) {
          return;
        }
        this.searchEnginePopupVisible = !this.searchEnginePopupVisible;
      })
      .bindPopup(this.searchEnginePopupVisible, {
        builder: this.buildSearchEnginePopup,
        placement: Placement.Top,
        popupColor: $r('sys.color.ohos_id_color_background_transparent'),
        enableArrow: false,
        autoCancel: true,
        onStateChange: (event: PopupStateChangeParam) => {
          this.searchEnginePopupVisible = event.isVisible;
        },
        showInSubWindow: false,
        mask: false,
        targetSpace: BROWSER_SEARCH_ENGINE_POPUP_TARGET_SPACE,
        width: BROWSER_SEARCH_ENGINE_POPUP_WIDTH,
        radius: BROWSER_SEARCH_ENGINE_POPUP_RADIUS,
        shadow: this.resolveSearchEnginePopupShadow(),
        backgroundBlurStyle: BlurStyle.NONE,
        focusable: false,
        keyboardAvoidMode: KeyboardAvoidMode.DEFAULT
      })
  }

  @Builder
  private buildSearchEnginePopup() {
    BrowserBottomChromeImmersiveMaterialSurface({
      surfaceWidth: '100%',
      surfaceHeight: this.resolveSearchEnginePopupHeight(),
      surfaceRadius: BROWSER_SEARCH_ENGINE_POPUP_RADIUS,
      materialTint: this.materialTint
    }) {
      Scroll() {
        Column({ space: 0 }) {
          ForEach(this.presentation.searchEnginePresentation.searchEngines, (engine: SearchEngineRecord) => {
            this.buildSearchEnginePopupRow(engine)
          }, (engine: SearchEngineRecord) => engine.id)
        }
        .width('100%')
      }
      .width('100%')
      .height('100%')
      .padding(BROWSER_SEARCH_ENGINE_POPUP_CONTENT_PADDING)
      .scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.None)
    }
  }

  @Builder
  private buildSearchEnginePopupRow(engine: SearchEngineRecord) {
    Button() {
      Row({ space: BROWSER_SEARCH_ENGINE_POPUP_ROW_GAP }) {
        if (SearchEngineIconResources.builtInIcon(engine.id) !== undefined) {
          Image(SearchEngineIconResources.builtInIcon(engine.id) as Resource)
            .width(BROWSER_BOTTOM_CHROME_ICON_SIZE)
            .height(BROWSER_BOTTOM_CHROME_ICON_SIZE)
            .objectFit(ImageFit.Contain)
            .hitTestBehavior(HitTestMode.None)
        } else {
          AiraIcon({
            airaIconId: 'browser.toolbar.search',
            iconSize: BROWSER_BOTTOM_CHROME_ICON_SIZE,
            iconColor: this.resolvePrimaryIconForeground()
          })
            .hitTestBehavior(HitTestMode.None)
        }
        Text(engine.name)
          .layoutWeight(1)
          .fontSize(BROWSER_BOTTOM_CHROME_TEXT_SIZE)
          .fontColor(this.resolvePrimaryTextForeground())
          .fontWeight(this.isSelectedSearchEngine(engine.id) ? FontWeight.Medium : FontWeight.Regular)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .textAlign(TextAlign.Start)
          .hitTestBehavior(HitTestMode.None)
      }
      .width('100%')
      .height('100%')
      .padding({
        left: BROWSER_SEARCH_ENGINE_POPUP_ROW_HORIZONTAL_PADDING,
        right: BROWSER_SEARCH_ENGINE_POPUP_ROW_HORIZONTAL_PADDING
      })
    }
    .width('100%')
    .height(BROWSER_SEARCH_ENGINE_POPUP_ROW_HEIGHT)
    .type(ButtonType.Normal)
    .backgroundColor(this.isSelectedSearchEngine(engine.id) ? this.pressedBackgroundColor :
      $r('sys.color.ohos_id_color_background_transparent'))
    .borderRadius(BROWSER_SEARCH_ENGINE_POPUP_ROW_RADIUS)
    .stateEffect(true)
    .focusable(false)
    .focusOnTouch(false)
    .accessibilityText($r('app.string.bottom_panel_switch_search_engine', engine.name))
    .onClick(() => {
      this.searchEnginePopupVisible = false;
      this.onSelectSearchEngine(engine.id);
    })
  }

  @Builder
  private buildCenterPrimarySlot() {
    Stack({ alignContent: Alignment.Center }) {
      AiraIcon({
        airaIconId: this.presentation.centerPrimaryIconId,
        iconSize: BROWSER_BOTTOM_CHROME_ICON_SIZE,
        iconColor: this.resolveIconForeground(this.centerPrimaryVisualEnabled)
      })
        .opacity(this.animatedFrame.refreshOpacity *
          this.resolveVisualIconOpacity(this.centerPrimaryVisualEnabled))
        .hitTestBehavior(HitTestMode.None)
      AiraIcon({
        airaIconId: 'browser.address.expandedCopy',
        iconSize: BROWSER_BOTTOM_CHROME_ICON_SIZE,
        iconColor: this.resolvePrimaryIconForeground()
      })
        .opacity(this.animatedFrame.copyOpacity)
        .hitTestBehavior(HitTestMode.None)
      AiraIcon({
        airaIconId: 'browser.toolbar.clearInput',
        iconSize: BROWSER_BOTTOM_CHROME_ICON_SIZE,
        iconColor: this.resolvePrimaryIconForeground()
      })
        .opacity(this.animatedFrame.clearOpacity)
        .hitTestBehavior(HitTestMode.None)
      this.buildTapSurface('center-primary')
    }
    .width(this.animatedFrame.centerPrimaryWidth)
    .height(this.animatedFrame.centerViewportHeight)
    .borderRadius(BROWSER_BOTTOM_CHROME_RENDER_HEIGHT / 2)
    .clip(true)
    .hitTestBehavior(this.isPhysicalTargetInteractive('center-primary') ?
      HitTestMode.Default : HitTestMode.None)
  }

  @Builder
  private buildCenterSecondarySlot() {
    Stack({ alignContent: Alignment.Center }) {
      AiraIcon({
        airaIconId: 'browser.address.expandedEdit',
        iconSize: BROWSER_BOTTOM_CHROME_ICON_SIZE,
        iconColor: this.resolvePrimaryIconForeground()
      })
        .opacity(this.animatedFrame.editOpacity)
        .hitTestBehavior(HitTestMode.None)
      this.buildTapSurface('center-secondary')
    }
    .width(this.animatedFrame.centerSecondaryWidth)
    .height(this.animatedFrame.centerViewportHeight)
    .borderRadius(BROWSER_BOTTOM_CHROME_RENDER_HEIGHT / 2)
    .clip(true)
    .hitTestBehavior(this.isTargetEnabled(this.resolveLiveTapTarget('center-secondary')) ?
      HitTestMode.Default : HitTestMode.None)
  }

  @Builder
  private buildCenterViewport() {
    Stack({ alignContent: Alignment.Center }) {
      Text(this.outgoingDisplayText)
        .width(this.outgoingDisplayViewportWidth)
        .constraintSize({ maxWidth: '100%' })
        .height(BROWSER_BOTTOM_CHROME_TEXT_LINE_HEIGHT)
        .fontSize(BROWSER_BOTTOM_CHROME_TEXT_SIZE)
        .lineHeight(BROWSER_BOTTOM_CHROME_TEXT_LINE_HEIGHT)
        .halfLeading(true)
        .textVerticalAlign(TextVerticalAlign.CENTER)
        .fontColor(this.outgoingDisplayUsesSecondaryTone ? this.resolveSecondaryTextForeground() :
          this.resolvePrimaryTextForeground())
        .fontWeight(FontWeight.Regular)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .textAlign(TextAlign.Center)
        .opacity(this.tabSwipeActive ? 0 : this.resolveOutgoingDisplayOpacity() * this.resolveAddressCrossfadeOpacity())
        .position({ x: this.resolveOutgoingDisplayLeft(), y: this.resolveDisplayTextTop() })
        .scale(this.scrollMorph?.expandedLabelScale ??
          { x: this.animatedFrame.centerDisplayScale, y: this.animatedFrame.centerDisplayScale })
        .hitTestBehavior(HitTestMode.None)

      Text(this.incomingDisplayText)
        .width(this.incomingDisplayViewportWidth)
        .constraintSize({ maxWidth: '100%' })
        .height(BROWSER_BOTTOM_CHROME_TEXT_LINE_HEIGHT)
        .fontSize(BROWSER_BOTTOM_CHROME_TEXT_SIZE)
        .lineHeight(BROWSER_BOTTOM_CHROME_TEXT_LINE_HEIGHT)
        .halfLeading(true)
        .textVerticalAlign(TextVerticalAlign.CENTER)
        .fontColor(this.incomingDisplayUsesSecondaryTone ? this.resolveSecondaryTextForeground() :
          this.resolvePrimaryTextForeground())
        .fontWeight(FontWeight.Regular)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .textAlign(TextAlign.Center)
        .opacity(this.tabSwipeActive ? 0 : this.resolveIncomingDisplayOpacity() * this.resolveAddressCrossfadeOpacity())
        .position({ x: this.resolveIncomingDisplayLeft(), y: this.resolveDisplayTextTop() })
        .scale(this.scrollMorph?.expandedLabelScale ??
          { x: this.animatedFrame.centerDisplayScale, y: this.animatedFrame.centerDisplayScale })
        .hitTestBehavior(HitTestMode.None)

      this.buildWebProtectionConfirmation()

      Text(this.promptText)
        .width('100%')
        .height(BROWSER_BOTTOM_CHROME_TEXT_LINE_HEIGHT)
        .fontSize(BROWSER_BOTTOM_CHROME_TEXT_SIZE)
        .lineHeight(BROWSER_BOTTOM_CHROME_TEXT_LINE_HEIGHT)
        .halfLeading(true)
        .textVerticalAlign(TextVerticalAlign.CENTER)
        .fontColor(this.resolvePrimaryTextForeground())
        .fontWeight(FontWeight.Regular)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .textAlign(TextAlign.Center)
        .opacity(this.animatedFrame.returnHomeOpacity)
        .position({ x: 0, y: this.resolveDisplayTextTop() })
        .scale({ x: this.animatedFrame.centerDisplayScale, y: this.animatedFrame.centerDisplayScale })
        .hitTestBehavior(HitTestMode.None)

      if (this.tabSwipeActive) {
        this.buildTabSwipeText(this.animatedFrame.centerViewportWidth, this.animatedFrame.centerDisplayScale)
      }
      this.buildCenterBodyTapSurface()

      Stack({ alignContent: Alignment.Center }) {
        this.editingLayer()
      }
      .width('100%')
      .height('100%')
      .opacity(this.animatedFrame.editingOpacity)
      .hitTestBehavior(this.editingLayerHitTestEnabled ? HitTestMode.Default : HitTestMode.None)
    }
    // A floating TabBar can inset its item. Reserve the actual button widths first and
    // let only the address take the remaining space inside the item.
    .layoutWeight(1)
    .height(this.animatedFrame.centerViewportHeight)
    .clip(true)
  }

  @Builder
  private buildWebProtectionConfirmation() {
    Row({ space: 6 }) {
      Stack({ alignContent: Alignment.Center }) {
        AiraIcon({
          airaIconId: 'settings.privacySecurity',
          iconSize: 23,
          iconColor: this.resolvePrimaryTextForeground()
        })
      }
      .width(24)
      .height(24)

      Text(this.webProtectionFeedbackDisplayText)
        .fontSize(BROWSER_BOTTOM_CHROME_TEXT_SIZE)
        .lineHeight(BROWSER_BOTTOM_CHROME_TEXT_LINE_HEIGHT)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.resolvePrimaryTextForeground())
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .alignItems(VerticalAlign.Center)
    .opacity(this.tabSwipeActive ? 0 : this.animatedFrame.displayOpacity * this.webProtectionFeedbackCrossfadeProgress)
    .scale({ x: this.animatedFrame.centerDisplayScale, y: this.animatedFrame.centerDisplayScale })
    .accessibilityText(this.webProtectionFeedbackVisible ? this.webProtectionFeedbackAccessibilityLabel : '')
    .hitTestBehavior(HitTestMode.None)
  }

  @Builder
  private buildTapSurface(targetKey: string) {
    if (this.shouldUseToolbarInteractionGesture(targetKey)) {
      this.buildProfileTapSurface(targetKey)
    } else {
      this.buildLegacyTapSurface(targetKey)
    }
  }

  @Builder
  private buildCenterBodyTapSurface() {
    Button()
      .width('100%')
      .height('100%')
      .type(ButtonType.Normal)
      .backgroundColor($r('sys.color.ohos_id_color_background_transparent'))
      .stateEffect(this.centerBarStyle === undefined)
      .focusable(false)
      .focusOnTouch(false)
      .enabled(this.isPhysicalTargetInteractive('center-body'))
      .accessibilityText(resolveAppResourceText(this.resolveLiveTapTarget('center-body').accessibilityText))
      .hitTestBehavior(this.isPhysicalTargetInteractive('center-body') ? HitTestMode.Default : HitTestMode.None)
      .onTouch((event: TouchEvent) => {
        if (event.type === TouchType.Down) {
          this.capturePressedTargetIntent('center-body');
        } else if (event.type === TouchType.Cancel) {
          this.clearPressedTargetIntent();
        }
      })
      .gesture(
        GestureGroup(
          GestureMode.Exclusive,
          PanGesture({ fingers: 1, direction: PanDirection.Horizontal, distance: 12 })
            .onActionStart((event: GestureEvent) => { this.startTabSwipe(event); })
            .onActionUpdate((event: GestureEvent) => { this.emitTabSwipe('update', event); })
            .onActionEnd((event: GestureEvent) => { this.emitTabSwipe('end', event); })
            .onActionCancel(() => { this.cancelTabSwipe(); }),
          LongPressGesture({
            fingers: 1,
            repeat: false,
            duration: BROWSER_BOTTOM_ADDRESS_CONTEXT_MENU_LONG_PRESS_MS
          })
            .onAction(() => {
              this.openAddressContextMenu();
            }),
          TapGesture()
            .onAction(() => {
              this.handleTap('center-body');
            })
        )
      )
      .onGestureJudgeBegin((info: GestureInfo, event: BaseGestureEvent) => {
        return this.judgeTabSwipe(info, event);
      })
      .bindContextMenu(this.addressContextMenuVisible, this.buildAddressContextMenu(), {
        placement: Placement.Top,
        modalMode: ModalMode.TARGET_WINDOW,
        onDisappear: () => {
          this.addressContextMenuVisible = false;
        }
      })
  }

  @Builder
  private buildAddressContextMenu() {
    Menu() {
      MenuItem({ content: $r('app.string.bottom_panel_action_copy_link') })
        .enabled(this.isAddressContextCopyLinkEnabled())
        .onClick(() => {
          if (!this.isAddressContextCopyLinkEnabled()) {
            return;
          }
          this.dispatchAddressContextAction('copy_link');
        })

      MenuItem(this.buildPasteAndGoMenuItem)
    }
    .width(BROWSER_BOTTOM_ADDRESS_CONTEXT_MENU_WIDTH)
    .fontColor(this.resolvePrimaryTextForeground())
    .backgroundColor(resolveFloatingGlassMaterialBackgroundColor(
      $r('app.color.surface_floating_background')
    ))
    .attributeModifier(systemMaterialModifier(createFloatingGlassMaterialIfAvailable(this.materialTint)))
  }

  @Builder
  private buildPasteAndGoMenuItem() {
    PasteButton({ text: PasteDescription.PASTE, buttonType: ButtonType.Normal })
      .width('100%')
      .height(BROWSER_BOTTOM_ADDRESS_PASTE_BUTTON_HEIGHT)
      .padding({
        left: BROWSER_BOTTOM_ADDRESS_PASTE_BUTTON_HORIZONTAL_PADDING,
        right: BROWSER_BOTTOM_ADDRESS_PASTE_BUTTON_HORIZONTAL_PADDING,
        top: 0,
        bottom: 0
      })
      .align(Alignment.Start)
      .fontSize(BROWSER_BOTTOM_ADDRESS_PASTE_BUTTON_TEXT_SIZE)
      .fontWeight(FontWeight.Regular)
      .fontColor(this.resolvePrimaryTextForeground())
      .backgroundColor(this.resolveAddressContextPasteBackground())
      .borderWidth(0)
      .borderRadius(BROWSER_BOTTOM_ADDRESS_PASTE_BUTTON_RADIUS)
      .minFontScale(1)
      .maxFontScale(1)
      .maxLines(1)
      .onClick((_event: ClickEvent, result: PasteButtonOnClickResult) => {
        if (result !== PasteButtonOnClickResult.SUCCESS) {
          this.dispatchAddressContextAction('paste_authorization_failed');
          return;
        }
        this.dispatchAddressContextAction('paste_and_go');
      })
  }

  @Builder
  private buildProfileTapSurface(targetKey: string) {
    Button()
      .width('100%')
      .height('100%')
      .type(ButtonType.Normal)
      .backgroundColor($r('sys.color.ohos_id_color_background_transparent'))
      .borderRadius(BROWSER_BOTTOM_CHROME_RENDER_HEIGHT / 2)
      .stateEffect(this.centerBarStyle === undefined || targetKey === 'leading-outer' || targetKey === 'trailing-outer')
      .focusable(false)
      .focusOnTouch(false)
      .enabled(this.isPhysicalTargetInteractive(targetKey))
      .accessibilityText(resolveAppResourceText(this.resolveLiveTapTarget(targetKey).accessibilityText))
      .hitTestBehavior(this.isPhysicalTargetInteractive(targetKey) ?
        HitTestMode.Default : HitTestMode.None)
      .onTouch((event: TouchEvent) => {
        if (event.type === TouchType.Down) {
          this.capturePressedTargetIntent(targetKey);
        } else if (event.type === TouchType.Cancel) {
          this.clearPressedTargetIntent();
        }
      })
      .gesture(
        GestureGroup(
          GestureMode.Exclusive,
          LongPressGesture({ fingers: 1, repeat: false, duration: 450 })
            .onAction(() => {
              this.handleLongPress(targetKey);
            }),
          TapGesture()
            .onAction(() => {
              this.handleTap(targetKey);
            })
        )
      )
  }

  @Builder
  private buildLegacyTapSurface(targetKey: string) {
    Button()
      .width('100%')
      .height('100%')
      .type(ButtonType.Normal)
      .backgroundColor($r('sys.color.ohos_id_color_background_transparent'))
      .borderRadius(BROWSER_BOTTOM_CHROME_RENDER_HEIGHT / 2)
      .stateEffect(this.centerBarStyle === undefined || targetKey === 'leading-outer' || targetKey === 'trailing-outer')
      .focusable(false)
      .focusOnTouch(false)
      .enabled(this.isPhysicalTargetInteractive(targetKey))
      .accessibilityText(resolveAppResourceText(this.resolveLiveTapTarget(targetKey).accessibilityText))
      .hitTestBehavior(this.isPhysicalTargetInteractive(targetKey) ?
        HitTestMode.Default : HitTestMode.None)
      .onTouch((event: TouchEvent) => {
        if (event.type === TouchType.Down) {
          this.capturePressedTargetIntent(targetKey);
        } else if (event.type === TouchType.Cancel) {
          this.clearPressedTargetIntent();
        }
      })
      .onClick(() => {
        this.handleTap(targetKey);
      })
  }

  @Builder
  private buildTabSwipeText(width: number, displayScale: number) {
    Stack({ alignContent: Alignment.Center }) {
      this.buildTabSwipeTextLine(this.presentation.centerContent.displayText, width, displayScale,
        this.resolveTabSwipeTextOffset(width))
      if (this.tabSwipeTargetAddress.length > 0) {
        this.buildTabSwipeTextLine(this.tabSwipeTargetAddress, width, displayScale,
          this.resolveTabSwipeTextOffset(width) - this.tabSwipeDirection * width)
      }
    }
    .width(width)
    .height('100%')
    .clip(true)
    .hitTestBehavior(HitTestMode.None)
  }

  @Builder
  private buildTabSwipeTextLine(text: ResourceStr, width: number, displayScale: number, offsetX: number) {
    Text(text)
      .width(width)
      .height(BROWSER_BOTTOM_CHROME_TEXT_LINE_HEIGHT)
      .fontSize(BROWSER_BOTTOM_CHROME_TEXT_SIZE)
      .lineHeight(BROWSER_BOTTOM_CHROME_TEXT_LINE_HEIGHT)
      .halfLeading(true)
      .textVerticalAlign(TextVerticalAlign.CENTER)
      .fontColor(this.presentation.centerContent.displayUsesSecondaryTone ?
        this.resolveSecondaryTextForeground() : this.resolvePrimaryTextForeground())
      .fontWeight(FontWeight.Regular)
      .maxLines(1)
      .textOverflow({ overflow: TextOverflow.Ellipsis })
      .textAlign(TextAlign.Center)
      .scale({ x: displayScale, y: displayScale })
      .translate({ x: offsetX })
      .hitTestBehavior(HitTestMode.None)
  }

  private resolveTabSwipeTextOffset(width: number): number {
    const ratio = Number.isFinite(this.tabSwipeOffsetRatio) ?
      Math.max(-1, Math.min(1, this.tabSwipeOffsetRatio)) : 0;
    const offset = ratio * width;
    return this.tabSwipeTargetAddress.length > 0 ? offset : Math.max(-24, Math.min(24, offset));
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
    return this.tabSwipeEnabled && !this.tabSwipeActive && !this.addressContextMenuVisible &&
      !this.searchEnginePopupVisible && Math.abs(pan.offsetX) > 1.2 * Math.abs(pan.offsetY) ?
      GestureJudgeResult.CONTINUE : GestureJudgeResult.REJECT;
  }

  private startTabSwipe(event: GestureEvent): void {
    if (!this.tabSwipeEnabled || this.tabSwipeActive || this.addressContextMenuVisible ||
      this.searchEnginePopupVisible || this.tabSwipeGestureStarted) {
      return;
    }
    this.tabSwipeGestureStarted = true;
    this.clearPressedTargetIntent();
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
    this.clearPressedTargetIntent();
    this.onTabSwipe({
      phase: 'cancel',
      offsetX: this.tabSwipeLastOffsetX,
      offsetY: this.tabSwipeLastOffsetY,
      velocityX: 0
    });
  }

  @Builder
  private emptyBuilder() {
  }

  private resolveOuterVisualSize(width: number): number {
    return Math.max(0, Math.min(BROWSER_BOTTOM_CHROME_RENDER_HEIGHT, width));
  }

  private resolveOuterVisualOffsetY(width: number): number {
    return Math.max(0, (BROWSER_BOTTOM_CHROME_RENDER_HEIGHT - this.resolveOuterVisualSize(width)) / 2);
  }

  private syncPresentation(): void {
    const previous = this.currentPresentation;
    const previousProtectionFeedbackVisible = this.shouldPresentWebProtectionFeedback(previous);
    const frameChanged = !this.targetFrame.isEquivalent(this.presentation.frame);
    const compactChanged = !this.isCompactProgressSettled();
    const displaySwapNeeded = this.shouldSwapDisplayContent(previous, this.presentation);
    this.currentPresentation = this.presentation;
    if (!this.compactFrame.isEquivalent(this.presentation.compactFrame)) {
      this.compactFrame = this.presentation.compactFrame;
    }
    this.applyPresentationMetadata(this.presentation);
    this.syncWebProtectionFeedbackCrossfade(
      previousProtectionFeedbackVisible,
      this.shouldPresentWebProtectionFeedback(this.presentation)
    );
    if (!this.isAddressContextMenuEligible()) {
      this.addressContextMenuVisible = false;
    }
    if (!this.isSearchEngineMenuVisible()) {
      this.searchEnginePopupVisible = false;
    }
    if (this.presentation.mode !== 'center-active-editing') {
      this.focusReadyDispatched = false;
      this.clearFocusReadyTimer();
    }
    if (displaySwapNeeded) {
      this.prepareDisplaySwap(this.presentation);
    }
    if (!frameChanged && !compactChanged && !displaySwapNeeded) {
      return;
    }
    this.targetFrame = this.presentation.frame;
    this.targetScrollCompactProgress = this.presentation.scrollCompactProgress;
    if (compactChanged && !frameChanged && !displaySwapNeeded && !this.tabSwipeActive &&
      ((previous.mode === 'resting-three-block' && this.presentation.mode === 'scroll-compact') ||
        (previous.mode === 'scroll-compact' && this.presentation.mode === 'resting-three-block')) &&
      !this.prefersReducedMotion()) {
      this.startScrollMorph();
      return;
    }
    this.scrollMorph = undefined;
    const directive = this.presentation.resolveMotionFrom(previous);
    if (directive.kind !== 'animated' || directive.durationMs <= 0 || directive.curve === undefined) {
      this.invalidateActiveMotion();
      this.railCrossfadeActive = false;
      if (frameChanged) {
        this.animatedFrame = this.presentation.frame;
      }
      this.animatedScrollCompactProgress = this.targetScrollCompactProgress;
      if (displaySwapNeeded) {
        this.commitDisplayContent(this.presentation);
      } else {
        this.displaySwapProgress = 1;
      }
      this.maybeScheduleImmediateFocusReady(directive);
      return;
    }
    if (compactChanged) {
      this.railCrossfadeActive = true;
    }
    this.startMotion(directive, frameChanged);
  }

  private isCompactProgressSettled(): boolean {
    return Math.abs(this.targetScrollCompactProgress - this.presentation.scrollCompactProgress) <=
      BROWSER_BOTTOM_CHROME_PROGRESS_EPSILON;
  }

  private applyPresentationMetadata(presentation: BrowserBottomChromePresentation): void {
    const feedback = presentation.centerContent.webProtectionFeedback;
    this.promptText = presentation.centerContent.promptText;
    this.webProtectionFeedbackVisible = feedback.visible;
    this.webProtectionFeedbackDisplayText = feedback.displayText;
    this.webProtectionFeedbackAccessibilityLabel = feedback.accessibilityLabel;
    if (this.lastDebugProtectionFeedbackVisible !== feedback.visible ||
      this.lastDebugProtectionFeedbackMode !== presentation.mode) {
      this.lastDebugProtectionFeedbackVisible = feedback.visible;
      this.lastDebugProtectionFeedbackMode = presentation.mode;
      hilog.info(
        PROTECTION_DEBUG_DOMAIN,
        PROTECTION_DEBUG_TAG,
        '%{public}s renderer feedback visible=%{public}d mode=%{public}s generation=%{public}d toolbar=%{public}s',
        PROTECTION_DEBUG_PREFIX,
        feedback.visible ? 1 : 0,
        presentation.mode,
        feedback.navigationGeneration,
        this.exquisiteMaterial ? 'hds-exquisite' :
          (this.centerBarStyle === undefined ? 'blur' : (this.invertToolbarColors ? 'arkui-auto' : 'arkui-no-invert'))
      );
    }
    this.editingLayerHitTestEnabled = presentation.centerContent.activeLayer === 'editing';
    // The hidden rail loses its tap targets immediately. Keep its glyphs at their previous
    // brightness while they fade away, including when an in-flight collapse is reversed.
    if (presentation.mode === 'scroll-compact') {
      return;
    }
    this.leadingOuterVisualEnabled = presentation.leadingOuterVisualEnabled;
    this.centerLeadingVisualEnabled = presentation.centerLeadingVisualEnabled;
    this.centerPrimaryVisualEnabled = presentation.centerPrimaryVisualEnabled;
    this.trailingOuterVisualEnabled = presentation.trailingOuterVisualEnabled;
  }

  private prefersReducedMotion(): boolean {
    try {
      return accessibility.isAnimationReduceEnabledSync();
    } catch (_) {
      return false;
    }
  }

  private startScrollMorph(): void {
    this.invalidateActiveMotion();
    const version = this.motionVersion;
    const target = this.targetScrollCompactProgress;
    const full = this.animatedFrame;
    const capsule = this.compactFrame;
    const finish = (): void => {
      if (version === this.motionVersion) {
        this.railCrossfadeActive = false;
        this.scrollMorph = undefined;
      }
    };
    const apply = (progress: number): void => {
      if (version === this.motionVersion) {
        this.scrollMorph = new BrowserBottomChromeMorph(full, capsule, progress);
      }
    };
    const reversing = this.scrollMorph !== undefined;
    if (!reversing) {
      apply(1 - target);
    }
    this.railCrossfadeActive = true;
    this.animatedScrollCompactProgress = target;
    const context = this.getUIContext();
    if (reversing) {
      // A tap can reverse the transition before it even reaches the first keyframe.
      // Let ArkUI retarget the current visual values directly to the new endpoint.
      context.animateTo({
        duration: BROWSER_BOTTOM_PANEL_MOTION_DURATION_MS,
        curve: resolveBrowserBottomChromeCrossfadeCurve(),
        onFinish: finish
      }, () => apply(target));
      return;
    }
    context.keyframeAnimateTo({ onFinish: finish }, buildBrowserBottomChromeMorphKeyframes(target, apply));
  }

  private startMotion(directive: BrowserBottomChromeMotionDirective, frameChanged: boolean): void {
    this.invalidateActiveMotion();
    const version = this.motionVersion;
    const targetFrame = this.presentation.frame;
    const targetScrollCompactProgress = this.targetScrollCompactProgress;
    const curve = directive.curve as ICurve;
    this.scheduleFocusReady(directive, version);
    this.getUIContext().animateTo({
      duration: directive.durationMs,
      curve,
      onFinish: () => {
        if (this.motionVersion !== version) {
          return;
        }
        this.railCrossfadeActive = false;
        this.dispatchFocusReadyIfNeeded(directive, 1);
      }
    }, () => {
      if (this.motionVersion !== version) {
        return;
      }
      if (frameChanged) {
        this.animatedFrame = targetFrame;
      }
      this.animatedScrollCompactProgress = targetScrollCompactProgress;
      this.displaySwapProgress = 1;
    });
  }

  private initializeDisplayContent(presentation: BrowserBottomChromePresentation): void {
    const content = presentation.centerContent;
    this.outgoingDisplayText = content.displayText;
    this.incomingDisplayText = content.displayText;
    this.outgoingDisplayUsesSecondaryTone = content.displayUsesSecondaryTone;
    this.incomingDisplayUsesSecondaryTone = content.displayUsesSecondaryTone;
    this.outgoingDisplayViewportWidth = presentation.frame.centerViewportWidth;
    this.incomingDisplayViewportWidth = presentation.frame.centerViewportWidth;
    this.displaySwapProgress = 1;
  }

  private shouldSwapDisplayContent(
    previous: BrowserBottomChromePresentation,
    next: BrowserBottomChromePresentation
  ): boolean {
    return previous.centerContent.displayKey !== next.centerContent.displayKey ||
      Math.abs(previous.frame.centerViewportWidth - next.frame.centerViewportWidth) > BROWSER_BOTTOM_CHROME_PROGRESS_EPSILON;
  }

  private prepareDisplaySwap(presentation: BrowserBottomChromePresentation): void {
    const useIncomingAsOutgoing = this.resolveDisplaySwapProgress() >= 0.5;
    this.outgoingDisplayText = useIncomingAsOutgoing ? this.incomingDisplayText : this.outgoingDisplayText;
    this.outgoingDisplayUsesSecondaryTone = useIncomingAsOutgoing ? this.incomingDisplayUsesSecondaryTone :
      this.outgoingDisplayUsesSecondaryTone;
    this.outgoingDisplayViewportWidth = useIncomingAsOutgoing ? this.incomingDisplayViewportWidth :
      this.outgoingDisplayViewportWidth;
    this.incomingDisplayText = presentation.centerContent.displayText;
    this.incomingDisplayUsesSecondaryTone = presentation.centerContent.displayUsesSecondaryTone;
    this.incomingDisplayViewportWidth = presentation.frame.centerViewportWidth;
    this.displaySwapProgress = 0;
  }

  private commitDisplayContent(presentation: BrowserBottomChromePresentation): void {
    const content = presentation.centerContent;
    this.outgoingDisplayText = content.displayText;
    this.incomingDisplayText = content.displayText;
    this.outgoingDisplayUsesSecondaryTone = content.displayUsesSecondaryTone;
    this.incomingDisplayUsesSecondaryTone = content.displayUsesSecondaryTone;
    this.outgoingDisplayViewportWidth = presentation.frame.centerViewportWidth;
    this.incomingDisplayViewportWidth = presentation.frame.centerViewportWidth;
    this.displaySwapProgress = 1;
  }

  private resolveDisplaySwapProgress(): number {
    return Math.max(0, Math.min(1, this.displaySwapProgress));
  }

  private resolveOutgoingDisplayOpacity(): number {
    return this.animatedFrame.displayOpacity * (1 - this.resolveDisplaySwapProgress());
  }

  private resolveIncomingDisplayOpacity(): number {
    return this.animatedFrame.displayOpacity * this.resolveDisplaySwapProgress();
  }

  private resolveOutgoingDisplayLeft(): number {
    return (this.animatedFrame.centerViewportWidth - this.outgoingDisplayViewportWidth) / 2;
  }

  private resolveIncomingDisplayLeft(): number {
    return (this.animatedFrame.centerViewportWidth - this.incomingDisplayViewportWidth) / 2;
  }

  private resolveDisplayTextTop(): number {
    return Math.max(0,
      (this.animatedFrame.centerViewportHeight - BROWSER_BOTTOM_CHROME_TEXT_LINE_HEIGHT) / 2);
  }

  private syncWebProtectionFeedbackCrossfade(previousVisible: boolean, nextVisible: boolean): void {
    if (previousVisible === nextVisible) {
      return;
    }
    if (!nextVisible && this.presentation.mode !== 'resting-three-block') {
      this.webProtectionFeedbackCrossfadeProgress = 0;
      return;
    }
    animateTo({
      duration: BROWSER_WEB_PROTECTION_FEEDBACK_CROSSFADE_DURATION_MS,
      curve: Curve.EaseInOut
    }, () => {
      this.webProtectionFeedbackCrossfadeProgress = nextVisible ? 1 : 0;
    });
  }

  private shouldPresentWebProtectionFeedback(presentation: BrowserBottomChromePresentation): boolean {
    return presentation.effectiveWeb &&
      presentation.mode === 'resting-three-block' &&
      presentation.centerContent.activeLayer === 'display' &&
      presentation.centerContent.webProtectionFeedback.visible;
  }

  private resolveAddressCrossfadeOpacity(): number {
    return (1 - this.webProtectionFeedbackCrossfadeProgress) * (1 - (this.scrollMorph?.compactLabelOpacity ?? 0));
  }

  private invalidateActiveMotion(): void {
    this.motionVersion += 1;
    this.clearFocusReadyTimer();
  }

  private scheduleFocusReady(directive: BrowserBottomChromeMotionDirective, version: number): void {
    if (directive.focusReadyProgress < 0 || this.currentPresentation.mode !== 'center-active-editing') {
      return;
    }
    const delayMs = Math.max(0, Math.round(directive.durationMs * directive.focusReadyProgress));
    this.focusReadyTimer = setTimeout(() => {
      this.focusReadyTimer = -1;
      if (this.motionVersion !== version) {
        return;
      }
      this.dispatchFocusReadyIfNeeded(directive, directive.focusReadyProgress);
    }, delayMs);
  }

  private dispatchFocusReadyIfNeeded(
    directive: BrowserBottomChromeMotionDirective,
    progress: number
  ): void {
    if (this.focusReadyDispatched ||
      directive.focusReadyProgress < 0 ||
      progress + BROWSER_BOTTOM_CHROME_PROGRESS_EPSILON < directive.focusReadyProgress ||
      this.currentPresentation.mode !== 'center-active-editing') {
      return;
    }
    this.focusReadyDispatched = true;
    this.onEditingFocusReady();
  }

  private maybeScheduleImmediateFocusReady(directive: BrowserBottomChromeMotionDirective): void {
    if (directive.focusReadyProgress < 0 || this.currentPresentation.mode !== 'center-active-editing') {
      return;
    }
    this.scheduleImmediateFocusReady();
  }

  private scheduleImmediateFocusReady(): void {
    if (this.focusReadyDispatched || this.focusReadyTimer >= 0) {
      return;
    }
    this.focusReadyTimer = setTimeout(() => {
      this.focusReadyTimer = -1;
      if (this.focusReadyDispatched || this.currentPresentation.mode !== 'center-active-editing') {
        return;
      }
      this.focusReadyDispatched = true;
      this.onEditingFocusReady();
    }, 0);
  }

  private clearFocusReadyTimer(): void {
    if (this.focusReadyTimer < 0) {
      return;
    }
    clearTimeout(this.focusReadyTimer);
    this.focusReadyTimer = -1;
  }

  private isTargetEnabled(target: BrowserBottomChromeTapTarget): boolean {
    return !this.tabSwipeActive && target.enabled && (!target.reliable || this.reliableActionsEnabled);
  }

  private capturePressedTargetIntent(targetKey: string): void {
    const target = this.resolveLiveTapTarget(targetKey);
    if (!this.isTargetPresent(target)) {
      this.clearPressedTargetIntent();
      return;
    }
    this.pressedTargetIntentKey = targetKey;
    this.pressedTargetIntent = new BrowserBottomChromeTapIntent(
      target.intent.kind,
      target.intent.actionId,
      target.intent.slotId,
      target.intent.disabledMessage
    );
  }

  private handleTap(targetKey: string): void {
    if (this.tabSwipeActive || this.tabSwipeGestureStarted) {
      this.clearPressedTargetIntent();
      return;
    }
    const pressedIntent = this.pressedTargetIntentKey === targetKey ? this.pressedTargetIntent : undefined;
    this.clearPressedTargetIntent();
    if (pressedIntent !== undefined) {
      const target = this.resolveLiveTapTarget(targetKey);
      if (!target.reliable || this.reliableActionsEnabled) {
        this.onIntent(pressedIntent);
      }
      return;
    }
    const liveTarget = this.resolveLiveTapTarget(targetKey);
    if (this.isTargetPresent(liveTarget) && (!liveTarget.reliable || this.reliableActionsEnabled)) {
      this.onIntent(liveTarget.intent);
    }
  }

  private handleLongPress(targetKey: string): void {
    if (this.tabSwipeActive || this.tabSwipeGestureStarted) {
      return;
    }
    this.clearPressedTargetIntent();
    const target = this.resolveLiveLongPressTarget(targetKey);
    if (this.isTargetPresent(target)) {
      this.onLongPressIntent(target.intent);
    }
  }

  private openAddressContextMenu(): void {
    this.clearPressedTargetIntent();
    if (!this.isAddressContextMenuEligible()) {
      return;
    }
    this.addressContextMenuVisible = true;
  }

  private dispatchAddressContextAction(action: BrowserBottomAddressContextAction): void {
    this.addressContextMenuVisible = false;
    this.onAddressContextAction(action);
  }

  private isAddressContextMenuEligible(): boolean {
    return !this.tabSwipeActive && !this.tabSwipeGestureStarted && this.addressContextMenuEnabled &&
      (this.currentPresentation.scene === 'home' || this.currentPresentation.scene === 'web') &&
      (this.currentPresentation.mode === 'resting-three-block' ||
        this.currentPresentation.mode === 'center-active-tools') &&
      this.currentPresentation.centerContent.activeLayer === 'display' &&
      resourceStrPresent(this.currentPresentation.centerContent.displayText);
  }

  private isAddressContextCopyLinkEnabled(): boolean {
    return this.currentPresentation.scene === 'web' &&
      resourceStrPresent(this.currentPresentation.centerContent.displayText);
  }

  private isPhysicalTargetInteractive(targetKey: string): boolean {
    // Keep the recognizer's node enabled throughout drag and settle; actions are gated separately.
    if (targetKey === 'center-body' || targetKey === 'compact-body') {
      if (targetKey === 'center-body' && this.isCompactChromePresented()) {
        return false;
      }
      return this.tabSwipeGestureStarted || this.tabSwipeActive ||
        this.isTargetEnabled(this.resolveLiveTapTarget(targetKey));
    }
    if (this.tabSwipeActive || this.tabSwipeGestureStarted) {
      return false;
    }
    // The expanded rail stays mounted behind the collapsed capsule. Once the compact capsule is the
    // presented chrome it must not swallow touches aimed at the expanded clusters, and vice versa:
    // keying this off the restore target rather than opacity alone keeps taps alive mid-transition.
    if (targetKey !== 'compact-body' && this.isCompactChromePresented()) {
      return false;
    }
    if (!this.shouldUseToolbarInteractionGesture(targetKey)) {
      return this.isTargetEnabled(this.resolveLiveTapTarget(targetKey));
    }
    return this.isTargetPresent(this.resolveLiveTapTarget(targetKey)) ||
      this.isTargetPresent(this.resolveLiveLongPressTarget(targetKey));
  }

  /**
   * True while the collapsed capsule is the chrome the user is actually looking at. The restore
   * target only exists for Scroll-Compact, so this is false for the whole reveal direction and the
   * expanded clusters keep receiving taps until they are the presented state again.
   */
  private isCompactChromePresented(): boolean {
    return this.resolveScrollCompactProgress() >= BROWSER_BOTTOM_CHROME_COMPACT_HIT_TEST_PROGRESS &&
      this.isTargetPresent(this.presentation.compactBodyTarget);
  }

  private shouldUseToolbarInteractionGesture(targetKey: string): boolean {
    if (!this.presentation.toolbarInteractionProfileActive ||
      (this.presentation.mode !== 'resting-three-block' && this.presentation.mode !== 'center-active-tools')) {
      return false;
    }
    return targetKey === 'leading-outer' || targetKey === 'center-leading' ||
      targetKey === 'center-primary' || targetKey === 'trailing-outer';
  }

  private isTargetPresent(target: BrowserBottomChromeTapTarget): boolean {
    return target.intent.kind !== 'none';
  }

  private resolveLiveLongPressTarget(targetKey: string): BrowserBottomChromeTapTarget {
    if (targetKey === 'compact-body') {
      return EMPTY_BROWSER_BOTTOM_CHROME_TAP_TARGET;
    }
    if (targetKey === 'leading-outer') {
      return this.presentation.leadingOuterLongPressTarget;
    }
    if (targetKey === 'center-leading') {
      return this.presentation.centerLeadingLongPressTarget;
    }
    if (targetKey === 'center-primary') {
      return this.presentation.centerPrimaryLongPressTarget;
    }
    if (targetKey === 'trailing-outer') {
      return this.presentation.trailingOuterLongPressTarget;
    }
    return DEFAULT_BROWSER_BOTTOM_CHROME_PRESENTATION.centerBodyTarget;
  }

  private resolveLiveTapTarget(targetKey: string): BrowserBottomChromeTapTarget {
    if (targetKey === 'leading-outer') {
      return this.presentation.leadingOuterTarget;
    }
    if (targetKey === 'compact-body') {
      return this.presentation.compactBodyTarget;
    }
    if (targetKey === 'center-body') {
      return this.presentation.centerBodyTarget;
    }
    if (targetKey === 'center-leading') {
      if (this.shouldShowDownloadIndicator()) {
        return new BrowserBottomChromeTapTarget(
          new BrowserBottomChromeTapIntent('dispatch-panel-action', 'downloads'),
          true,
          this.downloadIndicatorState.accessibilityText()
        );
      }
      return this.presentation.centerLeadingTarget;
    }
    if (targetKey === 'center-primary') {
      return this.presentation.centerPrimaryTarget;
    }
    if (targetKey === 'center-secondary') {
      return this.presentation.centerSecondaryTarget;
    }
    return this.presentation.trailingOuterTarget;
  }

  private shouldShowDownloadIndicator(): boolean {
    return this.downloadIndicatorState.visible;
  }

  private resolveDownloadProgressStatus(): ProgressStatus {
    return this.downloadIndicatorState.progressKnown ?
      ProgressStatus.PROGRESSING : ProgressStatus.LOADING;
  }

  private clearPressedTargetIntent(): void {
    this.pressedTargetIntentKey = '';
    this.pressedTargetIntent = undefined;
  }

  /**
   * Collapse progress drives opacity only, so no geometry, material plate or shadow has to be
   * rebuilt while the finger is still on the page.
   */
  private resolveScrollCompactProgress(): number {
    return Math.max(0, Math.min(1, this.animatedScrollCompactProgress));
  }

  private resolveVisualIconOpacity(enabled: boolean): number {
    return enabled ? BROWSER_BOTTOM_CHROME_ENABLED_OPACITY : BROWSER_BOTTOM_CHROME_DISABLED_OPACITY;
  }

  private isSearchEngineMenuVisible(): boolean {
    return this.presentation.centerLeadingTarget.intent.kind === 'open-search-engine-menu';
  }

  private isSelectedSearchEngine(engineId: SearchEngineId): boolean {
    return this.presentation.searchEnginePresentation.selectedSearchEngine === engineId;
  }

  /**
   * The menu is capped to the space above its own anchor so `Placement.Top` stays satisfiable.
   * Anything taller lets the framework flip the popup downwards onto the keyboard, which this
   * window never treats as occupied. Rows that no longer fit stay reachable through the popup's
   * Scroll.
   */
  private resolveSearchEnginePopupHeight(): number {
    const preferredRowCount = Math.max(1, Math.min(
      BROWSER_SEARCH_ENGINE_POPUP_MAX_VISIBLE_ROWS,
      this.presentation.searchEnginePresentation.searchEngines.length
    ));
    return this.searchEnginePopupLayout.resolve({
      anchorTopVp: this.searchEnginePopupAnchorTopVp,
      topSafeInsetVp: this.topSafeInsetVp,
      rowHeightVp: BROWSER_SEARCH_ENGINE_POPUP_ROW_HEIGHT,
      contentPaddingVp: BROWSER_SEARCH_ENGINE_POPUP_CONTENT_PADDING,
      preferredRowCount: preferredRowCount,
      anchorGapVp: BROWSER_SEARCH_ENGINE_POPUP_TARGET_SPACE
    }).heightVp;
  }

  private parseAreaDimension(value: Length): number {
    if (typeof value === 'number') {
      return value;
    }
    const parsed = Number.parseFloat(`${value}`);
    return Number.isFinite(parsed) ? parsed : 0;
  }

  private parseAreaPosition(value?: Length): number {
    return value === undefined ? 0 : this.parseAreaDimension(value);
  }

  /**
   * A zero or negative reading means the host has not measured the anchor; the popup policy keeps
   * the full menu in that case rather than collapsing to a single row on a bad measurement.
   */
  private rememberSearchEnginePopupAnchorTop(anchorTop: number): void {
    if (!Number.isFinite(anchorTop) || anchorTop <= 0) {
      return;
    }
    if (Math.abs(anchorTop - this.searchEnginePopupAnchorTopVp) < 1) {
      return;
    }
    this.searchEnginePopupAnchorTopVp = anchorTop;
  }

  private resolveSelectedSearchEngineIcon(): Resource | undefined {
    return SearchEngineIconResources.searchEntryIcon(
      this.presentation.searchEnginePresentation.selectedSearchEngine,
      this.chromeIconTone
    );
  }

  private resolveIconForeground(enabled: boolean): ResourceColor {
    return enabled ? this.resolvePrimaryIconForeground() : this.resolveDisabledIconForeground();
  }

  private resolvePrimaryIconForeground(): ResourceColor {
    return this.adaptiveForeground ? $r('sys.color.icon_primary') : this.primaryIconColor;
  }

  private resolveDisabledIconForeground(): ResourceColor {
    // Keep the disabled opacity animation in the renderer; the adaptive
    // resource supplies the complementary foreground for the material.
    return this.adaptiveForeground ? $r('sys.color.icon_primary') : this.disabledIconColor;
  }

  private resolvePrimaryTextForeground(): ResourceColor {
    return this.adaptiveForeground ? $r('sys.color.font_primary') : this.primaryTextColor;
  }

  private resolveSecondaryTextForeground(): ResourceColor {
    return this.adaptiveForeground ? $r('sys.color.font_secondary') : this.secondaryTextColor;
  }

  /**
   * The paste row is a security control, which forces any background alpha below 0x1a up to opaque.
   * A transparent background therefore paints an opaque tile, and the raw system transparent color
   * resolves to white in both themes, hiding the white dark-mode label. Reuse the menu surface token
   * so the row keeps the same themed background as the copy-link row.
   */
  private resolveAddressContextPasteBackground(): ResourceColor {
    return $r('app.color.surface_floating_background');
  }

  private resolveSearchEnginePopupShadow(): ShadowOptions {
    return {
      radius: BROWSER_SEARCH_ENGINE_POPUP_SHADOW_RADIUS,
      color: this.materialShadowColor,
      offsetX: 0,
      offsetY: 0
    };
  }
}
