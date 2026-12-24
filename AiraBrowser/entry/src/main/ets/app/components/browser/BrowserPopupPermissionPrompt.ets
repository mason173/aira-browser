import {
  BrowserPopupPromptAction,
  BrowserPopupPromptState,
  hiddenPopupPrompt
} from '../../../core/browser/BrowserPopupPermissionCoordinator';
import {
  BrowserTopFloatingPromptLayoutViewModel,
  ExternalNavigationPromptPlacement
} from '../../../core/browser/BrowserTopFloatingPromptLayoutViewModel';
import {
  BROWSER_THEME_STORAGE_ACCENT_KEY,
  BROWSER_THEME_STORAGE_FLOATING_SURFACE_KEY,
  BROWSER_THEME_STORAGE_TEXT_PRIMARY_KEY,
  BROWSER_THEME_STORAGE_TEXT_SECONDARY_KEY
} from '../../../core/theme/BrowserThemeStorageKeys';

const POPUP_PROMPT_HEIGHT: number = 128;

@Component
export struct BrowserPopupPermissionPrompt {
  @StorageProp(BROWSER_THEME_STORAGE_FLOATING_SURFACE_KEY) private surface: string = '#FFFFFF';
  @StorageProp(BROWSER_THEME_STORAGE_ACCENT_KEY) private accent: string = '#0A59F7';
  @StorageProp(BROWSER_THEME_STORAGE_TEXT_PRIMARY_KEY) private primary: string = '#111318';
  @StorageProp(BROWSER_THEME_STORAGE_TEXT_SECONDARY_KEY) private secondary: string = '#5F6875';
  @Prop state: BrowserPopupPromptState = hiddenPopupPrompt();
  @Prop placement: ExternalNavigationPromptPlacement;
  @Prop viewportWidth: number = 0;
  @Prop minimumTop: number = 0;
  onAction: (id: number, action: BrowserPopupPromptAction) => void = () => {};
  private layout: BrowserTopFloatingPromptLayoutViewModel = new BrowserTopFloatingPromptLayoutViewModel();

  build() {
    Column() {
      Text($r('app.string.popup_prompt_title'))
        .width('100%')
        .fontSize(15)
        .minFontSize(12)
        .maxFontSize(15)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.primary)
        .maxLines(2)
        .textAlign(TextAlign.Center)

      Text(this.state.origin)
        .width('100%')
        .fontSize(13)
        .minFontSize(11)
        .maxFontSize(13)
        .fontColor(this.secondary)
        .maxLines(2)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .textAlign(TextAlign.Center)
        .margin({ top: 3, bottom: 6 })

      Row({ space: 4 }) {
        this.choice('dismiss', $r('app.string.popup_prompt_dismiss'))
        this.choice('once', $r('app.string.popup_prompt_once'))
        this.choice('always', this.state.sessionOnly ? $r('app.string.popup_prompt_session') :
          $r('app.string.popup_prompt_always'))
      }
      .width('100%')
    }
    .justifyContent(FlexAlign.Center)
    .padding({ left: 12, right: 12 })
    .height(POPUP_PROMPT_HEIGHT)
    .width(this.layout.resolve({ containerWidthVp: this.viewportWidth, horizontalMarginVp: 12 }).surfaceWidthVp)
    .position({
      x: this.layout.resolve({ containerWidthVp: this.viewportWidth, horizontalMarginVp: 12 }).surfaceLeftVp,
      y: this.layout.resolveBottomPromptTopVp(this.placement, this.minimumTop, POPUP_PROMPT_HEIGHT)
    })
    .backgroundColor(this.surface)
    .borderRadius(22)
    .shadow({ radius: 16, color: $r('app.color.background_open_prompt_shadow'), offsetY: 4 })
    .hitTestBehavior(HitTestMode.Default)
  }

  @Builder
  private choice(action: BrowserPopupPromptAction, label: Resource) {
    Button() {
      Text(label)
        .fontSize(15)
        .minFontSize(11)
        .maxFontSize(15)
        .maxLines(2)
        .fontWeight(FontWeight.Medium)
        .fontColor(action === 'dismiss' ? this.secondary : this.accent)
        .textAlign(TextAlign.Center)
    }
    .type(ButtonType.Normal)
    .layoutWeight(1)
    .height(44)
    .padding(0)
    .borderRadius(14)
    .backgroundColor(Color.Transparent)
    .enabled(!this.state.saving)
    .accessibilityText(label)
    .onClick(() => this.onAction(this.state.id, action))
  }
}
