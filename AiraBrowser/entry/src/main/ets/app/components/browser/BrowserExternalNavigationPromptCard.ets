import {
  ExternalNavigationPromptState,
  ExternalNavigationPromptViewModel
} from '../../../core/browser/ExternalNavigationPromptViewModel';
import { EXTERNAL_NAVIGATION_PROMPT_HEIGHT_VP } from '../../../core/browser/BrowserTopFloatingPromptLayoutViewModel';
import { BrowserExternalNavigationPromptUserAction } from '../../../core/browser/BrowserUnifiedLinkApplicationCoordinator';
import { AppIconResources } from '../../../core/resources/AppIconResources';
import {
  BROWSER_THEME_STORAGE_ACCENT_KEY,
  BROWSER_THEME_STORAGE_FLOATING_SURFACE_KEY,
  BROWSER_THEME_STORAGE_TEXT_PRIMARY_KEY,
  BROWSER_THEME_STORAGE_TEXT_SECONDARY_KEY
} from '../../../core/theme/BrowserThemeStorageKeys';
import { FLOATING_PROMPT_CARD_ICON_SIZE } from '../common/FloatingPromptCard';
import { BrowserTopPromptIcon } from './BrowserTopPromptIcon';

const PROMPT_RADIUS_VP: number = 22;
const ACTION_SIZE_VP: number = 44;

@Component
export struct BrowserExternalNavigationPromptCard {
  @StorageProp(BROWSER_THEME_STORAGE_FLOATING_SURFACE_KEY) private storedFloatingSurfaceColor: string = '#FFFFFF';
  @StorageProp(BROWSER_THEME_STORAGE_ACCENT_KEY) private accent: string = '#0A59F7';
  @StorageProp(BROWSER_THEME_STORAGE_TEXT_PRIMARY_KEY) private primaryText: string = '#111318';
  @StorageProp(BROWSER_THEME_STORAGE_TEXT_SECONDARY_KEY) private secondaryText: string = '#5F6875';
  @Prop state: ExternalNavigationPromptState = new ExternalNavigationPromptViewModel().createHiddenState();
  onAction: (action: BrowserExternalNavigationPromptUserAction) => void = () => {};

  build() {
    Row() {
      this.buildLeadingIcon()

      Column({ space: 2 }) {
        Text($r('app.string.external_nav_prompt_title'))
          .width('100%')
          .fontSize(15)
          .minFontSize(12)
          .maxFontSize(15)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.primaryText)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(this.state.appName)
          .width('100%')
          .fontSize(13)
          .fontColor(this.secondaryText)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .layoutWeight(1)
      .margin({ left: 10, right: 4 })
      .alignItems(HorizontalAlign.Start)

      Button($r('app.string.ui_open'))
        .type(ButtonType.Normal)
        .width(56)
        .height(ACTION_SIZE_VP)
        .padding(0)
        .borderRadius(16)
        .fontSize(16)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.accent)
        .backgroundColor(Color.Transparent)
        .enabled(this.state.visible)
        .onClick(() => this.onAction('open'))

      Button() {
        SymbolGlyph($r('sys.symbol.xmark'))
          .fontSize(18)
          .fontWeight(FontWeight.Regular)
          .fontColor([this.primaryText])
      }
      .type(ButtonType.Circle)
      .width(ACTION_SIZE_VP)
      .height(ACTION_SIZE_VP)
      .padding(0)
      .backgroundColor(Color.Transparent)
      .accessibilityText($r('app.string.ui_close'))
      .enabled(this.state.visible)
      .onClick(() => this.onAction('dismiss'))
    }
    .width('100%')
    .height(EXTERNAL_NAVIGATION_PROMPT_HEIGHT_VP)
    .padding({ left: 14, right: 6 })
    .alignItems(VerticalAlign.Center)
    .backgroundColor(this.storedFloatingSurfaceColor)
    .borderRadius(PROMPT_RADIUS_VP)
    .shadow({ radius: 16, color: $r('app.color.background_open_prompt_shadow'), offsetY: 4 })
  }

  @Builder
  private buildLeadingIcon() {
    if (this.state.appIconId !== undefined) {
      Image(AppIconResources.externalAppSearch(this.state.appIconId))
        .width(FLOATING_PROMPT_CARD_ICON_SIZE)
        .height(FLOATING_PROMPT_CARD_ICON_SIZE)
        .borderRadius(11)
        .objectFit(ImageFit.Contain)
        .accessibilityLevel('no')
    } else {
      BrowserTopPromptIcon({
        iconUri: this.state.iconUri,
        iconPixelMap: this.state.favicon,
        fallbackLabel: this.state.originLabel || this.state.appName
      })
    }
  }
}
