import { HdsTabs, HdsTabsController } from '@kit.UIDesignKit';
import { buildExquisiteFloatingStyle } from '../../../core/theme/BrowserMaterialPolicy';

// Only the background belongs to HDS. The full-size controls above it keep their
// gestures, focus and accessibility independently of the native tab item's insets.
@Component
export struct ExquisiteFloatingMaterialSurface {
  @Prop surfaceWidth: Length = 1;
  @Prop surfaceHeight: number = 1;
  @Prop surfaceRadius: number = 0;
  @Prop interactiveContent: boolean = false;
  @State private measuredWidth: number = 1;
  @BuilderParam content: () => void = this.emptyItem;
  private readonly controller: HdsTabsController = new HdsTabsController();

  build() {
    Stack({ alignContent: Alignment.Center }) {
      this.buildMaterial()
      this.content()
    }
    .width(this.surfaceWidth)
    .height(this.surfaceHeight)
    .borderRadius(this.surfaceRadius)
    .clip(true)
    .hitTestBehavior(this.interactiveContent ? HitTestMode.Default : HitTestMode.BLOCK_DESCENDANTS)
    .onAreaChange((_oldArea: Area, area: Area) => {
      // Percentage-width selectors need a concrete width for all three HDS breakpoints.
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
  private buildMaterial() {
    HdsTabs({ controller: this.controller }) {
      TabContent() {
        Column()
      }
      .tabBar(this.emptyItem)
    }
    .vertical(false)
    .scrollable(false)
    .barMode(BarMode.Fixed)
    .barPosition(BarPosition.End)
    .barOverlap(true)
    .barWidth(this.resolveBarWidth())
    .barHeight(Math.max(1, this.surfaceHeight))
    .barBackgroundColor(Color.Transparent)
    .barBackgroundBlurStyle(BlurStyle.NONE)
    .barFloatingStyle(buildExquisiteFloatingStyle(this.resolveBarWidth()))
    .width('100%')
    .height('100%')
    .hitTestBehavior(HitTestMode.None)
    .accessibilityLevel('no-hide-descendants')
  }

  @Builder
  private emptyItem() {
    Column()
      .width('100%')
      .height('100%')
  }
}
