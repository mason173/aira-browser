import { resolveAppResourceText } from '../../../core/resources/AppResourceText';
import {
  BROWSER_BOTTOM_ADDRESS_PANEL_FLOATING_BOTTOM_GAP,
  BROWSER_BOTTOM_ADDRESS_PANEL_FLOATING_HORIZONTAL_INSET,
  BROWSER_BOTTOM_ADDRESS_PANEL_FLOATING_VERTICAL_PADDING
} from '../../../core/browser/BrowserBottomAddressPanelMetrics';
import { BrowserBottomPanelResponsiveViewModel } from '../../../core/browser/BrowserBottomPanelResponsiveViewModel';
import { BrowserTabsOverviewSection } from '../../../core/browser/tabsOverview/BrowserTabsOverviewSectionPolicy';
import { resolveTabsOverviewCloseAllMenuSection } from '../../../core/browser/tabsOverview/BrowserTabsOverviewBottomChromeViewModel';
import { BrowserTabsOverviewSwipeFeedbackService } from '../../../core/browser/tabsOverview/BrowserTabsOverviewSwipeFeedbackService';
import { AppChromeIconTone } from '../../../core/resources/AppIconResources';
import { AiraRenderableIconId } from '../../../core/resources/GeneratedAiraIconCatalog';
import {
  resolveBrowserBottomNeutralPrimaryColor,
  resolveBrowserBottomNeutralSecondaryColor
} from '../../../core/theme/BrowserBottomPanelNeutralTheme';
import { AiraIcon } from '../common/AiraIcon';
import { FloatingGlassMaterialSurface } from '../common/FloatingGlassMaterialSurface';

export const BROWSER_TABS_OVERVIEW_BOTTOM_CHROME_HEIGHT: number = 44;
export const BROWSER_TABS_OVERVIEW_BOTTOM_CHROME_CONTENT_GAP: number = 16;
export const BROWSER_TABS_OVERVIEW_BOTTOM_CHROME_BOTTOM_CLEARANCE: number =
  BROWSER_BOTTOM_ADDRESS_PANEL_FLOATING_BOTTOM_GAP + BROWSER_BOTTOM_ADDRESS_PANEL_FLOATING_VERTICAL_PADDING;

export const BROWSER_TABS_OVERVIEW_BOTTOM_CHROME_OUTER_SIZE: number = 44;
export const BROWSER_TABS_OVERVIEW_BOTTOM_CHROME_BLOCK_GAP: number = 8;
const BROWSER_TABS_OVERVIEW_BOTTOM_CHROME_ICON_SIZE: number = 22;
export const BROWSER_TABS_OVERVIEW_BOTTOM_CHROME_SEGMENT_INSET: number = 4;
// The ordinary-tabs segment draws its own icon: a framed tab count instead of a glyph.
const BROWSER_TABS_OVERVIEW_BOTTOM_CHROME_COUNT_FRAME_WIDTH: number = 24;
const BROWSER_TABS_OVERVIEW_BOTTOM_CHROME_COUNT_FRAME_HEIGHT: number = 20;
const BROWSER_TABS_OVERVIEW_BOTTOM_CHROME_COUNT_FRAME_RADIUS: number = 6;
const BROWSER_TABS_OVERVIEW_BOTTOM_CHROME_COUNT_FRAME_BORDER: number = 1.8;
const BROWSER_TABS_OVERVIEW_BOTTOM_CHROME_COUNT_OVERFLOW: number = 99;
// Keep selection distinct from the transient system touch light.
const BROWSER_TABS_OVERVIEW_BOTTOM_CHROME_SEGMENT_SELECTED_LIGHT: string = '#E6FFFFFF';
const BROWSER_TABS_OVERVIEW_BOTTOM_CHROME_SEGMENT_SELECTED_DARK: string = '#47FFFFFF';
const BROWSER_TABS_OVERVIEW_CLOSE_ALL_MENU_LONG_PRESS_MS: number = 450;
const BROWSER_TABS_OVERVIEW_CLOSE_ALL_MENU_WIDTH: number = 128;
const BROWSER_TABS_OVERVIEW_CLOSE_ALL_MENU_HEIGHT: number = 44;
const BROWSER_TABS_OVERVIEW_CLOSE_ALL_MENU_RADIUS: number =
  BROWSER_TABS_OVERVIEW_CLOSE_ALL_MENU_HEIGHT / 2;
// Clear the pressing finger, but stay close enough that the pill still reads as belonging
// to the segment. 56vp floated too high; 40vp keeps a gap without leaving the bar.
const BROWSER_TABS_OVERVIEW_CLOSE_ALL_MENU_TARGET_SPACE: number = 40;
const BROWSER_TABS_OVERVIEW_CLOSE_ALL_MENU_ICON_SIZE: number = 18;
const BROWSER_TABS_OVERVIEW_CLOSE_ALL_MENU_TEXT_SIZE: number = 15;
const BROWSER_TABS_OVERVIEW_CLOSE_ALL_MENU_CONTENT_GAP: number = 6;
const BROWSER_TABS_OVERVIEW_CLOSE_ALL_MENU_LIFT_GUARD_MS: number = 200;
const BROWSER_TABS_OVERVIEW_CLOSE_ALL_MENU_LABEL: string = '关闭全部';

@Component
export struct BrowserTabsOverviewBottomChrome {
  @Prop @Watch('handleCloseAllMenuContextChanged') selectedSection: BrowserTabsOverviewSection = 'tabs';
  @Prop regularTabCount: number = 0;
  @Prop regularTabsLabel: string = '0 个标签页';
  @Prop privacyTabsLabel: string = '隐私标签页';
  @Prop crossDeviceTabsLabel: string = '跨设备标签页';
  @Prop viewportWidth: number = 390;
  @Prop viewportHeight: number = 844;
  @Prop bottomChromeLiftVp: number = 0;
  @Prop surfaceOpacity: number = 1;
  @Prop @Watch('handleCloseAllMenuContextChanged') chromeInteractionEnabled: boolean = true;
  @Prop regularChromeIconTone: AppChromeIconTone = 'light';
  @Prop adaptiveForeground: boolean = true;
  @State private closeAllMenuSection: string = '';
  private suppressNextSegmentClick: boolean = false;
  private closeAllMenuFingerDown: boolean = false;
  private closeAllMenuIgnoreDismiss: boolean = false;
  private closeAllMenuIgnoreDismissTimer: number = 0;

  onReturn: () => void = () => {};
  onCreateHome: () => void = () => {};
  onSwitchToTabs: () => void = () => {};
  onSwitchToPrivacy: () => void = () => {};
  onOpenDeviceTabs: () => void = () => {};
  onCloseAll: () => void = () => {};
  onCloseAllHintDiscovered: () => void = () => {};

  private responsiveViewModel: BrowserBottomPanelResponsiveViewModel = new BrowserBottomPanelResponsiveViewModel();

  aboutToDisappear(): void {
    this.dismissCloseAllMenu();
    this.clearCloseAllMenuLiftGuard();
  }

  build() {
    Row({ space: BROWSER_TABS_OVERVIEW_BOTTOM_CHROME_BLOCK_GAP }) {
      this.buildOuterButton('return', 'browser.toolbar.back', resolveAppResourceText($r('app.string.browser_ui_browser_tabs_overview_bottom_chrome_003')))
      this.buildSectionSwitcher()
      this.buildOuterButton('create-home', 'browser.tabs.overviewAdd', resolveAppResourceText($r('app.string.browser_ui_browser_tabs_overview_bottom_chrome_002')))
    }
    .width(this.resolveChromeWidth())
    .height(BROWSER_TABS_OVERVIEW_BOTTOM_CHROME_HEIGHT)
    .position({
      x: this.resolveChromeLeft(),
      y: this.resolveChromeTop()
    })
    .opacity(this.resolveSurfaceOpacity())
    .hitTestBehavior(this.chromeInteractionEnabled ? HitTestMode.Transparent : HitTestMode.None)
  }

  @Builder
  private buildOuterButton(target: string, iconId: AiraRenderableIconId, accessibilityText: string) {
    Stack({ alignContent: Alignment.Center }) {
      FloatingGlassMaterialSurface({
        surfaceWidth: BROWSER_TABS_OVERVIEW_BOTTOM_CHROME_OUTER_SIZE,
        surfaceHeight: BROWSER_TABS_OVERVIEW_BOTTOM_CHROME_HEIGHT,
        surfaceRadius: BROWSER_TABS_OVERVIEW_BOTTOM_CHROME_HEIGHT / 2,
        materialEnabled: true,
        backgroundBlurEnabled: true,
        fallbackColor: $r('app.color.browser_bottom_toolbar_glass_background'),
        fallbackShadow: ShadowStyle.OUTER_DEFAULT_SM
      }) {
        Button({ type: ButtonType.Circle }) {
          AiraIcon({
            airaIconId: iconId,
            iconSize: BROWSER_TABS_OVERVIEW_BOTTOM_CHROME_ICON_SIZE,
            iconColor: this.resolvePrimaryColor()
          })
            .hitTestBehavior(HitTestMode.None)
        }
        .width('100%')
        .height('100%')
        .padding(0)
        .backgroundColor(Color.Transparent)
        .stateEffect(true)
        .accessibilityText(accessibilityText)
        .onClick(() => {
          this.dispatchOuterAction(target);
        })
      }
    }
    .width(BROWSER_TABS_OVERVIEW_BOTTOM_CHROME_OUTER_SIZE)
    .height(BROWSER_TABS_OVERVIEW_BOTTOM_CHROME_HEIGHT)
  }

  @Builder
  private buildSectionSwitcher() {
    Stack({ alignContent: Alignment.Center }) {
      FloatingGlassMaterialSurface({
        surfaceWidth: this.resolveSectionSwitcherWidth(),
        surfaceHeight: BROWSER_TABS_OVERVIEW_BOTTOM_CHROME_HEIGHT,
        surfaceRadius: BROWSER_TABS_OVERVIEW_BOTTOM_CHROME_HEIGHT / 2,
        materialEnabled: true,
        backgroundBlurEnabled: true,
        fallbackColor: $r('app.color.browser_bottom_toolbar_glass_background'),
        fallbackShadow: ShadowStyle.OUTER_DEFAULT_SM
      }) {
        Row() {
          // Privacy, then the ordinary-tab count, then cross-device: the same three
          // sibling views the bottom bar carries, so the framed count stays the pivot.
          this.buildSegment('privacy', 'browser.toolbar.privacyMode')
          this.buildTabCountSegment()
          this.buildSegment('device', 'settings.themeMode.system')
        }
        .width('100%')
        .height(BROWSER_TABS_OVERVIEW_BOTTOM_CHROME_HEIGHT)
        .padding(BROWSER_TABS_OVERVIEW_BOTTOM_CHROME_SEGMENT_INSET)
        .alignItems(VerticalAlign.Center)
      }
    }
    .layoutWeight(1)
    .constraintSize({ minWidth: 1 })
    .height(BROWSER_TABS_OVERVIEW_BOTTOM_CHROME_HEIGHT)
    .borderRadius(BROWSER_TABS_OVERVIEW_BOTTOM_CHROME_HEIGHT / 2)
  }

  /**
   * Both arguments are constants at every call site, so the builder's by-value parameters cannot
   * go stale; everything that changes — selection, colours, labels — is read from
   * `this` inside the builder.
   *
   * The segment is a `layoutWeight(1)` cell inside the capsule's padded row. Every segment
   * therefore takes exactly one third of what the inset leaves, so the three plates are equal
   * width, and a selected plate lands at the same inset on every side — the capsule is fully
   * packed by whichever segment is selected.
   */
  @Builder
  private buildSegment(target: string, iconId: AiraRenderableIconId) {
    Stack({ alignContent: Alignment.Center }) {
      AiraIcon({
        airaIconId: iconId,
        iconSize: BROWSER_TABS_OVERVIEW_BOTTOM_CHROME_ICON_SIZE,
        iconColor: this.resolveSegmentContentColor(target)
      })
        .hitTestBehavior(HitTestMode.None)
    }
    .layoutWeight(1)
    .constraintSize({ minWidth: 1 })
    .height(this.resolveSegmentHeight())
    .backgroundColor(this.resolveSegmentBackground(target))
    .borderRadius(this.resolveSegmentHeight() / 2)
    .accessibilityText(this.resolveSegmentAccessibilityText(target))
    .accessibilityDescription(target === 'privacy'
      ? resolveAppResourceText($r('app.string.tabs_guide_close_all')) : '')
    .onTouch((event: TouchEvent) => {
      this.handleSegmentTouch(target, event.type);
    })
    .onClick(() => {
      this.handleSegmentClick(target);
    })
    .gesture(
      LongPressGesture({
        fingers: 1,
        repeat: false,
        duration: BROWSER_TABS_OVERVIEW_CLOSE_ALL_MENU_LONG_PRESS_MS
      })
        .onAction(() => {
          this.handleSegmentLongPress(target);
        })
    )
    .bindPopup(this.closeAllMenuSection === target, {
      builder: this.buildCloseAllMenu,
      placement: Placement.Top,
      popupColor: $r('sys.color.ohos_id_color_background_transparent'),
      enableArrow: false,
      autoCancel: true,
      onStateChange: (event: PopupStateChangeParam): void => {
        if (!event.isVisible && this.closeAllMenuSection === target) {
          this.dismissCloseAllMenu();
        }
      },
      onWillDismiss: (action: DismissPopupAction): void => {
        this.handleCloseAllMenuWillDismiss(action);
      },
      showInSubWindow: false,
      mask: false,
      targetSpace: BROWSER_TABS_OVERVIEW_CLOSE_ALL_MENU_TARGET_SPACE,
      width: BROWSER_TABS_OVERVIEW_CLOSE_ALL_MENU_WIDTH,
      radius: BROWSER_TABS_OVERVIEW_CLOSE_ALL_MENU_RADIUS,
      shadow: { radius: 0, color: Color.Transparent },
      backgroundBlurStyle: BlurStyle.NONE,
      focusable: false
    })
  }

  /**
   * The ordinary-tabs segment is its own icon: a rounded frame that carries the live tab
   * count, so the bar reports a number where the neighbouring segments show a glyph.
   */
  @Builder
  private buildTabCountSegment() {
    Stack({ alignContent: Alignment.Center }) {
      Stack({ alignContent: Alignment.Center }) {
        Text(this.resolveTabCountText())
          .fontSize(this.resolveTabCountFontSize())
          .fontWeight(FontWeight.Medium)
          .fontColor(this.resolveSegmentContentColor('tabs'))
          .minFontScale(1)
          .maxFontScale(1)
          .maxLines(1)
          .textAlign(TextAlign.Center)
          .hitTestBehavior(HitTestMode.None)
      }
      .width(BROWSER_TABS_OVERVIEW_BOTTOM_CHROME_COUNT_FRAME_WIDTH)
      .height(BROWSER_TABS_OVERVIEW_BOTTOM_CHROME_COUNT_FRAME_HEIGHT)
      .borderRadius(BROWSER_TABS_OVERVIEW_BOTTOM_CHROME_COUNT_FRAME_RADIUS)
      .border({
        width: BROWSER_TABS_OVERVIEW_BOTTOM_CHROME_COUNT_FRAME_BORDER,
        color: this.resolveSegmentContentColor('tabs')
      })
    }
    .layoutWeight(1)
    .constraintSize({ minWidth: 1 })
    .height(this.resolveSegmentHeight())
    .backgroundColor(this.resolveSegmentBackground('tabs'))
    .borderRadius(this.resolveSegmentHeight() / 2)
    .accessibilityText(this.regularTabsLabel)
    .accessibilityDescription(resolveAppResourceText($r('app.string.tabs_guide_close_all')))
    .onTouch((event: TouchEvent) => {
      this.handleSegmentTouch('tabs', event.type);
    })
    .onClick(() => {
      this.handleSegmentClick('tabs');
    })
    .gesture(
      LongPressGesture({
        fingers: 1,
        repeat: false,
        duration: BROWSER_TABS_OVERVIEW_CLOSE_ALL_MENU_LONG_PRESS_MS
      })
        .onAction(() => {
          this.handleSegmentLongPress('tabs');
        })
    )
    .bindPopup(this.closeAllMenuSection === 'tabs', {
      builder: this.buildCloseAllMenu,
      placement: Placement.Top,
      popupColor: $r('sys.color.ohos_id_color_background_transparent'),
      enableArrow: false,
      autoCancel: true,
      onStateChange: (event: PopupStateChangeParam): void => {
        if (!event.isVisible && this.closeAllMenuSection === 'tabs') {
          this.dismissCloseAllMenu();
        }
      },
      onWillDismiss: (action: DismissPopupAction): void => {
        this.handleCloseAllMenuWillDismiss(action);
      },
      showInSubWindow: false,
      mask: false,
      targetSpace: BROWSER_TABS_OVERVIEW_CLOSE_ALL_MENU_TARGET_SPACE,
      width: BROWSER_TABS_OVERVIEW_CLOSE_ALL_MENU_WIDTH,
      radius: BROWSER_TABS_OVERVIEW_CLOSE_ALL_MENU_RADIUS,
      shadow: { radius: 0, color: Color.Transparent },
      backgroundBlurStyle: BlurStyle.NONE,
      focusable: false
    })
  }

  /**
   * A glass pill in the same family as the bar. It is anchored above the segment
   * that was held; the lift that ends that press must not dismiss it.
   */
  @Builder
  private buildCloseAllMenu() {
    Stack({ alignContent: Alignment.Center }) {
      FloatingGlassMaterialSurface({
        surfaceWidth: BROWSER_TABS_OVERVIEW_CLOSE_ALL_MENU_WIDTH,
        surfaceHeight: BROWSER_TABS_OVERVIEW_CLOSE_ALL_MENU_HEIGHT,
        surfaceRadius: BROWSER_TABS_OVERVIEW_CLOSE_ALL_MENU_RADIUS,
        materialEnabled: true,
        backgroundBlurEnabled: true,
        fallbackColor: $r('app.color.browser_bottom_toolbar_glass_background'),
        fallbackShadow: ShadowStyle.OUTER_DEFAULT_SM
      }) {
        Button() {
          Row({ space: BROWSER_TABS_OVERVIEW_CLOSE_ALL_MENU_CONTENT_GAP }) {
            AiraIcon({
              airaIconId: 'browser.tabs.overviewClose',
              iconSize: BROWSER_TABS_OVERVIEW_CLOSE_ALL_MENU_ICON_SIZE,
              iconColor: this.resolvePrimaryColor()
            })
              .hitTestBehavior(HitTestMode.None)
            Text(resolveAppResourceText($r('app.string.tabs_overview_close_all')))
              .fontSize(BROWSER_TABS_OVERVIEW_CLOSE_ALL_MENU_TEXT_SIZE)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.resolvePrimaryColor())
              .minFontScale(1)
              .maxFontScale(1)
              .maxLines(1)
              .hitTestBehavior(HitTestMode.None)
          }
          .justifyContent(FlexAlign.Center)
          .alignItems(VerticalAlign.Center)
        }
        .width('100%')
        .height('100%')
        .type(ButtonType.Normal)
        .backgroundColor(Color.Transparent)
        .borderRadius(BROWSER_TABS_OVERVIEW_CLOSE_ALL_MENU_RADIUS)
        .stateEffect(true)
        .accessibilityText(this.resolveCloseAllMenuAccessibilityText())
        .onClick(() => {
          this.confirmCloseAllFromMenu();
        })
      }
    }
    .width('100%')
    .height(BROWSER_TABS_OVERVIEW_CLOSE_ALL_MENU_HEIGHT)
  }

  private handleSegmentTouch(target: string, touchType: TouchType): void {
    if (touchType === TouchType.Down) {
      this.suppressNextSegmentClick = false;
      // A press that starts while the menu is already open is an outside tap, not the
      // long press that opened it, so it must still be allowed to dismiss the menu.
      if (this.closeAllMenuSection === '') {
        this.closeAllMenuFingerDown = true;
      }
    } else if (touchType === TouchType.Up || touchType === TouchType.Cancel) {
      this.closeAllMenuFingerDown = false;
      this.armCloseAllMenuLiftGuard();
    }
  }

  private handleSegmentClick(target: string): void {
    if (this.suppressNextSegmentClick) {
      this.suppressNextSegmentClick = false;
      return;
    }
    this.dispatchSegmentAction(target);
  }

  private handleSegmentLongPress(target: string): void {
    if (!this.chromeInteractionEnabled) {
      return;
    }
    const section = resolveTabsOverviewCloseAllMenuSection(this.selectedSection, target);
    if (section === '') {
      return;
    }
    this.onCloseAllHintDiscovered();
    this.suppressNextSegmentClick = true;
    this.closeAllMenuSection = section;
    BrowserTabsOverviewSwipeFeedbackService.performLongPressFeedback();
  }

  private handleCloseAllMenuContextChanged(): void {
    if (!this.chromeInteractionEnabled ||
      resolveTabsOverviewCloseAllMenuSection(this.selectedSection, this.closeAllMenuSection) === '') {
      this.dismissCloseAllMenu();
    }
  }

  private handleCloseAllMenuWillDismiss(action: DismissPopupAction): void {
    if (this.closeAllMenuFingerDown || this.closeAllMenuIgnoreDismiss) {
      return;
    }
    action.dismiss();
  }

  private confirmCloseAllFromMenu(): void {
    if (!this.chromeInteractionEnabled || this.closeAllMenuSection === '') {
      this.dismissCloseAllMenu();
      return;
    }
    this.dismissCloseAllMenu();
    this.onCloseAll();
  }

  private dismissCloseAllMenu(): void {
    this.closeAllMenuSection = '';
  }

  private armCloseAllMenuLiftGuard(): void {
    if (this.closeAllMenuSection === '') {
      return;
    }
    this.closeAllMenuIgnoreDismiss = true;
    if (this.closeAllMenuIgnoreDismissTimer !== 0) {
      clearTimeout(this.closeAllMenuIgnoreDismissTimer);
    }
    this.closeAllMenuIgnoreDismissTimer = setTimeout(() => {
      this.closeAllMenuIgnoreDismissTimer = 0;
      this.closeAllMenuIgnoreDismiss = false;
    }, BROWSER_TABS_OVERVIEW_CLOSE_ALL_MENU_LIFT_GUARD_MS);
  }

  private clearCloseAllMenuLiftGuard(): void {
    if (this.closeAllMenuIgnoreDismissTimer !== 0) {
      clearTimeout(this.closeAllMenuIgnoreDismissTimer);
      this.closeAllMenuIgnoreDismissTimer = 0;
    }
    this.closeAllMenuIgnoreDismiss = false;
    this.closeAllMenuFingerDown = false;
    this.suppressNextSegmentClick = false;
  }

  private resolveCloseAllMenuAccessibilityText(): string {
    return this.closeAllMenuSection === 'privacy'
      ? resolveAppResourceText($r('app.string.tabs_overview_close_all_private'))
      : resolveAppResourceText($r('app.string.tabs_overview_close_all_regular'));
  }

  private dispatchSegmentAction(target: string): void {
    if (!this.chromeInteractionEnabled) {
      return;
    }
    if (target === 'device') {
      // The cross-device segment is a section tab like its neighbours, but entering it is
      // gated: the shell resolves entitlement and sign-in before the section may be shown,
      // so the segment reports the request instead of switching on its own.
      if (this.selectedSection === 'devices') {
        return;
      }
      this.onOpenDeviceTabs();
      return;
    }
    this.dispatchSectionAction(target as BrowserTabsOverviewSection);
  }

  private isSegmentSelected(target: string): boolean {
    if (target === 'tabs') {
      return this.selectedSection === 'tabs';
    }
    if (target === 'privacy') {
      return this.selectedSection === 'privacy';
    }
    return this.selectedSection === 'devices';
  }

  private resolveSegmentHeight(): number {
    return BROWSER_TABS_OVERVIEW_BOTTOM_CHROME_HEIGHT -
      BROWSER_TABS_OVERVIEW_BOTTOM_CHROME_SEGMENT_INSET * 2;
  }

  private resolveSegmentBackground(target: string): ResourceColor {
    if (this.isSegmentSelected(target)) {
      return this.resolveSelectedSegmentColor();
    }
    return $r('sys.color.ohos_id_color_background_transparent');
  }

  private resolveSelectedSegmentColor(): ResourceColor {
    return this.resolveMaterialMode() === 'dark' ? BROWSER_TABS_OVERVIEW_BOTTOM_CHROME_SEGMENT_SELECTED_DARK :
      BROWSER_TABS_OVERVIEW_BOTTOM_CHROME_SEGMENT_SELECTED_LIGHT;
  }

  private resolveSegmentContentColor(target: string): ResourceColor {
    if (this.isSegmentSelected(target)) {
      return this.resolvePrimaryColor();
    }
    return this.resolveSecondaryColor();
  }

  private resolveSegmentAccessibilityText(target: string): string {
    if (target === 'privacy') {
      return this.privacyTabsLabel === '隐私标签页'
        ? resolveAppResourceText($r('app.string.browser_ui_browser_tabs_overview_bottom_chrome_004'))
        : this.privacyTabsLabel;
    }
    if (target === 'device') {
      return this.crossDeviceTabsLabel === '跨设备标签页'
        ? resolveAppResourceText($r('app.string.settings_link_tabs'))
        : this.crossDeviceTabsLabel;
    }
    return this.regularTabsLabel;
  }

  private resolveTabCountText(): string {
    const count = this.resolveNormalizedTabCount();
    return count > BROWSER_TABS_OVERVIEW_BOTTOM_CHROME_COUNT_OVERFLOW ?
      `${BROWSER_TABS_OVERVIEW_BOTTOM_CHROME_COUNT_OVERFLOW}+` : `${count}`;
  }

  private resolveTabCountFontSize(): number {
    const digits = this.resolveTabCountText().length;
    if (digits <= 1) {
      return 13;
    }
    return digits === 2 ? 11 : 8;
  }

  private resolveNormalizedTabCount(): number {
    if (!Number.isFinite(this.regularTabCount)) {
      return 0;
    }
    return Math.max(0, Math.floor(this.regularTabCount));
  }

  private resolveSecondaryColor(): ResourceColor {
    return this.adaptiveForeground ? $r('sys.color.font_secondary') :
      resolveBrowserBottomNeutralSecondaryColor(this.resolveMaterialMode());
  }

  private dispatchOuterAction(target: string): void {
    if (!this.chromeInteractionEnabled) {
      return;
    }
    if (target === 'return') {
      this.onReturn();
      return;
    }
    this.onCreateHome();
  }

  private dispatchSectionAction(section: BrowserTabsOverviewSection): void {
    if (!this.chromeInteractionEnabled || section === this.selectedSection) {
      return;
    }
    if (section === 'privacy') {
      this.onSwitchToPrivacy();
      return;
    }
    this.onSwitchToTabs();
  }

  private resolveSectionSwitcherWidth(): number {
    const reserved = (BROWSER_TABS_OVERVIEW_BOTTOM_CHROME_OUTER_SIZE +
      BROWSER_TABS_OVERVIEW_BOTTOM_CHROME_BLOCK_GAP) * 2;
    return Math.max(1, this.resolveChromeWidth() - reserved);
  }

  private resolvePrimaryColor(): ResourceColor {
    return this.adaptiveForeground ? $r('sys.color.icon_primary') :
      resolveBrowserBottomNeutralPrimaryColor(this.resolveMaterialMode());
  }

  private resolveChromeTone(): AppChromeIconTone {
    return this.regularChromeIconTone;
  }

  private resolveMaterialMode(): string {
    return this.resolveChromeTone() === 'dark' ? 'dark' : 'light';
  }

  private resolveChromeWidth(): number {
    return this.responsiveViewModel.buildState({
      viewportWidth: this.viewportWidth,
      viewportHeight: this.viewportHeight
    }).panelWidth;
  }

  private resolveChromeLeft(): number {
    const responsiveState = this.responsiveViewModel.buildState({
      viewportWidth: this.viewportWidth,
      viewportHeight: this.viewportHeight
    });
    if (responsiveState.panelWidth > 0) {
      return responsiveState.panelOffsetX;
    }
    return Math.max(0, BROWSER_BOTTOM_ADDRESS_PANEL_FLOATING_HORIZONTAL_INSET);
  }

  private resolveChromeTop(): number {
    return Math.max(0, this.viewportHeight - this.resolveBottomClearance() -
      BROWSER_TABS_OVERVIEW_BOTTOM_CHROME_HEIGHT);
  }

  private resolveBottomClearance(): number {
    const lift = Number.isFinite(this.bottomChromeLiftVp) ? Math.max(0, this.bottomChromeLiftVp) : 0;
    return BROWSER_TABS_OVERVIEW_BOTTOM_CHROME_BOTTOM_CLEARANCE + lift;
  }

  private resolveSurfaceOpacity(): number {
    if (!Number.isFinite(this.surfaceOpacity)) {
      return 1;
    }
    return Math.max(0, Math.min(1, this.surfaceOpacity));
  }
}
