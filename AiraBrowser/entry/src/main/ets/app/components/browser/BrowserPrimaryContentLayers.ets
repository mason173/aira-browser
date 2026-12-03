/** Both browser layouts present a live tab through the same Web layer. */
@Component
export struct BrowserPrimaryContentLayers {
  @Prop homeLiveContentMounted: boolean = false;
  @Prop homeBackdropLayerMounted: boolean = false;
  @Prop webLayerMounted: boolean = false;

  @BuilderParam homeSurface: () => void = this.emptyBuilder;
  @BuilderParam homeBackdropSurface: () => void = this.emptyBuilder;
  @BuilderParam webSurface: () => void = this.emptyBuilder;

  build() {
    Stack({ alignContent: Alignment.Top }) {
      if (this.homeLiveContentMounted) {
        this.homeSurface()
      }

      if (this.homeBackdropLayerMounted) {
        this.homeBackdropSurface()
      }

      if (this.webLayerMounted) {
        Stack({ alignContent: Alignment.Top }) {
          this.webSurface()
        }
        .width('100%')
        .height('100%')
      }
    }
    .width('100%')
    .height('100%')
  }

  @Builder
  private emptyBuilder() {
  }
}
