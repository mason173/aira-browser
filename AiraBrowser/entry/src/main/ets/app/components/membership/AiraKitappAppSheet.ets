import { BrowserThemeViewState } from '../../../core/theme/BrowserThemeViewState';
import { AiraKitappAppDetail } from './AiraKitappAppDetails';

@Component
export struct AiraKitappAppSheet {
  @Prop app: AiraKitappAppDetail;
  @Prop theme: BrowserThemeViewState;
  @Prop openingMarket: boolean = false;
  onOpenMarket: (appId: string) => void = () => {};

  build() {
    Column({ space: 20 }) {
      Scroll() {
        Column({ space: 20 }) {
          Row({ space: 16 }) {
            Image(this.app.icon)
              .width(60)
              .height(60)
              .borderRadius(15)
              .clip(true)
              .objectFit(ImageFit.Contain)
              .draggable(false)
              .accessibilityLevel('no')
            Column({ space: 6 }) {
              Text(this.app.tagline)
                .fontSize(17)
                .fontWeight(FontWeight.Medium)
                .fontColor(this.theme.textPrimary)
              Text() {
                Span($r('app.string.aira_kitapp_individual'))
                Span('  ')
                Span(this.app.price).fontWeight(FontWeight.Medium)
              }
              .fontSize(14)
              .fontColor(this.theme.textSecondary)
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)
          }
          .width('100%')
          .accessibilityGroup(true)
          if (this.app.details.length > 0) {
            Column({ space: 14 }) {
              ForEach(this.app.details, (detail: ResourceStr) => {
                Row({ space: 10 }) {
                  if (this.app.details.length > 1) {
                    SymbolGlyph($r('sys.symbol.checkmark'))
                      .fontSize(16)
                      .fontColor([this.theme.accent])
                      .accessibilityLevel('no')
                  }
                  Text(detail)
                    .fontSize(15)
                    .fontColor(this.theme.textPrimary)
                    .layoutWeight(1)
                }
                .width('100%')
              })
            }
            .width('100%')
            .padding(16)
            .borderRadius(18)
            .backgroundColor(this.theme.controlBackground)
          }
        }
        .width('100%')
        .padding({ top: 12 })
      }
      .width('100%')
      .scrollBar(BarState.Auto)
      .align(Alignment.Top)
      .flexShrink(1)
      Button($r('app.string.app_recommendation_open_market'), { type: ButtonType.Capsule })
        .width('100%')
        .constraintSize({ minHeight: 50 })
        .fontSize(17)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.theme.onAccent)
        .backgroundColor(this.theme.accent)
        .enabled(!this.openingMarket && this.app.storeId.length > 0)
        .onClick(() => { this.onOpenMarket(this.app.id); })
    }
    .width('100%')
    .padding({ left: 20, right: 20, bottom: 24 })
  }
}
