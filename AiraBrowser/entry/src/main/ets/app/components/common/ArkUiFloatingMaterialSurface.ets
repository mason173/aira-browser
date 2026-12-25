/**
 * API 26 applies the floating material to a horizontal, overlapping bottom TabBar.
 * The native tab item clips touch dispatch to its inset content box, even for
 * oversized children. Only controls laid out inside that box can handle taps here.
 * The concrete width prevents single-item bars from shrinking to their label.
 */
@Component
export struct ArkUiFloatingMaterialSurface {
  barStyle: FloatingTabBarStyle | undefined = undefined;
  @Prop surfaceWidth: Length = 1;
  @State private measuredWidth: number = 1;
  @Prop surfaceHeight: number = 1;
  @Prop surfaceRadius: number = 0;
  @Prop insetControls: boolean = false;
  @Prop interactiveContent: boolean = false;
  @BuilderParam content: () => void = this.emptyBuilder;

  build() {
    Tabs({ barPosition: BarPosition.End }) {
      TabContent() {
        Column()
          .hitTestBehavior(HitTestMode.None)
      }
      .tabBar(this.buildControls)
    }
    .vertical(false)
    .scrollable(false)
    .barOverlap(true)
    .barMode(BarMode.Fixed)
    .barWidth(this.resolveBarWidth())
    .barHeight(Math.max(1, this.surfaceHeight))
    .barFloatingStyle(this.barStyle)
    .width(this.surfaceWidth)
    .height(this.surfaceHeight)
    .clip(false)
    .hitTestBehavior(this.interactiveContent ? HitTestMode.Default : HitTestMode.BLOCK_DESCENDANTS)
    .accessibilityLevel(this.interactiveContent ? 'no' : 'no-hide-descendants')
    .onAreaChange((_oldArea: Area, area: Area) => {
      if (typeof this.surfaceWidth !== 'number') {
        const width = Number(area.width);
        if (Number.isFinite(width) && width > 0 && width !== this.measuredWidth) {
          this.measuredWidth = width;
        }
      }
    })
  }

  private resolveBarWidth(): number {
    return typeof this.surfaceWidth === 'number' ? Math.max(1, this.surfaceWidth) : this.measuredWidth;
  }

  @Builder
  private buildControls() {
    // The address row fits the system insets. Decorative glyphs stay centered
    // in the full frame, independent of the native tab item's hit area.
    Stack({ alignContent: Alignment.Center }) {
      Stack({ alignContent: Alignment.Center }) {
        this.content()
      }
      .width(this.insetControls ? '100%' : this.resolveBarWidth())
      .height(this.insetControls ? '100%' : this.surfaceHeight)
      .borderRadius(this.surfaceRadius)
      .clip(true)
    }
    .width('100%')
    .height('100%')
    .clip(false)
  }

  @Builder
  private emptyBuilder() {
  }
}
