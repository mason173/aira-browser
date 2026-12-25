import { BrowserThemeViewState } from '../../../core/theme/BrowserThemeViewState';
import { AiraKitappAppDetail, buildAiraKitappIncludedApps } from './AiraKitappAppDetails';

@Component
export struct AiraKitappIncludedApps {
  @Prop theme: BrowserThemeViewState;
  onOpenApp: (app: AiraKitappAppDetail) => void = () => {};
  private readonly apps: AiraKitappAppDetail[] = buildAiraKitappIncludedApps();

  build() {
    Column() {
      Row({ space: 12 }) {
        Text($r('app.string.aira_kitapp_summary', this.apps.length))
          .layoutWeight(1)
          .fontSize(17)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.theme.textPrimary)
        Text($r('app.string.aira_kitapp_individual'))
          .fontSize(13)
          .fontColor(this.theme.textSecondary)
          .constraintSize({ maxWidth: '42%' })
          .padding({ right: 18 })
          .textAlign(TextAlign.End)
      }
      .width('100%')
      .padding({ bottom: 8 })
      ForEach(this.apps, (app: AiraKitappAppDetail) => {
        this.buildApp(app)
      }, (app: AiraKitappAppDetail): string => app.id)
    }
    .width('100%')
  }

  @Builder
  private buildApp(app: AiraKitappAppDetail) {
    Row({ space: 12 }) {
      Image(app.icon)
        .width(40)
        .height(40)
        .objectFit(ImageFit.Contain)
        .borderRadius(10)
        .clip(true)
        .draggable(false)
        .accessibilityLevel('no')
      Column({ space: 3 }) {
        Text(app.name)
          .fontSize(16)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.theme.textPrimary)
        Text(app.tagline)
          .fontSize(13)
          .fontColor(this.theme.textSecondary)
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      Row({ space: 6 }) {
        Text(app.price)
          .fontSize(15)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.theme.textPrimary)
          .textAlign(TextAlign.End)
          .flexShrink(1)
        SymbolGlyph($r('sys.symbol.chevron_right'))
          .fontSize(12)
          .fontColor([this.theme.textSecondary])
          .accessibilityLevel('no')
      }
      .constraintSize({ maxWidth: '40%' })
    }
    .width('100%')
    .padding({ top: 10, bottom: 10 })
    .accessibilityGroup(true)
    .accessibilityDescription($r('app.string.aira_kitapp_app_details'))
    .onClick(() => { this.onOpenApp(app); })
  }
}
