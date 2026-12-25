import { HdsTabs, HdsTabsController } from '@kit.UIDesignKit';

export interface SegmentedTabOption {
  id: string;
  title: ResourceStr;
}

@Component
export struct SegmentedTabs {
  @Prop @Watch('handleOptionsChanged') options: SegmentedTabOption[] = [];
  @Prop
  @Watch('syncSelectedIndex')
  selectedId: string = '';
  @Prop barHeight: number = 36;
  @Prop itemHeight: number = 30;
  @Prop fontSize: number = 14;
  @Prop barPadding: number = 3;
  @Prop indicatorBackgroundColor: ResourceColor = $r('sys.color.comp_background_primary');
  @Prop selectedTextColor: ResourceColor = $r('sys.color.font_primary');
  @Prop secondaryTextColor: ResourceColor = $r('sys.color.font_secondary');
  @State private selectedIndex: number = 0;
  // The tab bar is keyed by option id, so a changed title under the same id would
  // never repaint. This revision is bumped only when a title really changes and is
  // folded into the key to force that one rebuild.
  @State private optionsRevision: number = 0;
  private cachedOptionTitles: string = '';
  private tabsController: HdsTabsController = new HdsTabsController();
  private synchronizingController: boolean = false;
  onSelect: (id: string) => void = (_id: string) => {};

  aboutToAppear(): void {
    this.cachedOptionTitles = this.buildOptionTitlesSignature();
    this.syncSelectedIndex();
  }

  build() {
    HdsTabs({ controller: this.tabsController }) {
      ForEach(this.options, (option: SegmentedTabOption) => {
        TabContent() {
          // SegmentedTabs is embedded beside the page content. HdsTabs owns the
          // tab semantics and bar, while the caller owns the selected content.
          Column() {
            Blank()
              .width(1)
              .height(0)
          }
        }
          .tabBar(this.buildTabBar(option))
      }, (option: SegmentedTabOption) => `${option.id}:${this.optionsRevision}`)
    }
    .vertical(false)
    .scrollable(false)
    .barMode(BarMode.Fixed)
    .barPosition(BarPosition.End)
    .barHeight(this.barHeight)
    // FloatingGlassMaterialSurface owns the single material and the fallback.
    .barBackgroundColor(Color.Transparent)
    .barBackgroundBlurStyle(BlurStyle.NONE)
    // Page content lives outside TabContent. onChange fires after the default
    // 300ms tab animation, which measured ~307ms after finger-up. onSelected
    // fires on the click, so the caller can switch immediately. onChange still
    // arrives later and is ignored once this index is already current.
    .onSelected((index: number) => {
      this.handleTabChange(index);
    })
    .onChange((index: number) => {
      this.handleTabChange(index);
    })
    .width('100%')
    .height(this.barHeight)
    .borderRadius(this.barHeight / 2)
    .clip(true)
  }

  @Builder
  private buildTabBar(option: SegmentedTabOption) {
    Row() {
      Stack({ alignContent: Alignment.Center }) {
        Text(option.title)
          .fontSize(this.fontSize)
          .fontWeight(this.isSelected(option.id) ? FontWeight.Medium : FontWeight.Regular)
          .fontColor(this.isSelected(option.id)
            ? this.resolveSelectedTextColor()
            : this.resolveSecondaryTextColor())
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .textAlign(TextAlign.Center)
          .hitTestBehavior(HitTestMode.None)
      }
      .layoutWeight(1)
      .height(this.itemHeight)
      .backgroundColor(this.isSelected(option.id) ? this.resolveIndicatorBackgroundColor() :
        $r('sys.color.ohos_id_color_background_transparent'))
      .borderRadius(this.itemHeight / 2)
    }
    .width('100%')
    .height(this.barHeight)
    .padding({ left: this.barPadding, right: this.barPadding })
    .justifyContent(FlexAlign.Center)
    .alignItems(VerticalAlign.Center)
  }

  private handleTabChange(index: number): void {
    if (index < 0 || index >= this.options.length) {
      return;
    }
    const alreadyCurrent = this.selectedIndex === index;
    this.selectedIndex = index;
    if (this.synchronizingController || alreadyCurrent) {
      return;
    }
    this.onSelect(this.options[index].id);
  }

  private resolveSelectedIndex(): number {
    const selectedIndex = this.options.findIndex((option: SegmentedTabOption) => option.id === this.selectedId);
    return selectedIndex >= 0 ? selectedIndex : 0;
  }

  private isSelected(id: string): boolean {
    return this.options.length > 0 && this.options[this.selectedIndex]?.id === id;
  }

  private syncSelectedIndex(): void {
    const nextIndex = this.resolveSelectedIndex();
    if (nextIndex === this.selectedIndex) {
      return;
    }
    this.selectedIndex = nextIndex;
    this.synchronizingController = true;
    this.tabsController.changeIndex(nextIndex);
    this.synchronizingController = false;
  }

  /**
   * A caller may pass a fresh options array on every render, so an object-identity
   * watch alone would churn. Only a real title change needs the tab bar rebuilt,
   * and rebuilding the TabContent nodes can reset the controller's own index, so
   * the current selection is re-applied here.
   */
  private handleOptionsChanged(): void {
    const signature = this.buildOptionTitlesSignature();
    if (signature === this.cachedOptionTitles) {
      return;
    }
    this.cachedOptionTitles = signature;
    this.optionsRevision += 1;
    const nextIndex = this.resolveSelectedIndex();
    this.selectedIndex = nextIndex;
    this.synchronizingController = true;
    this.tabsController.changeIndex(nextIndex);
    this.synchronizingController = false;
  }

  private buildOptionTitlesSignature(): string {
    return this.options.map((option: SegmentedTabOption) =>
      `${option.id}:${this.resourceStrKey(option.title)}`).join('|');
  }

  private resourceStrKey(value: ResourceStr): string {
    if (typeof value === 'string') {
      return value;
    }
    return `resource:${value.id}`;
  }

  private resolveIndicatorBackgroundColor(): ResourceColor {
    return this.indicatorBackgroundColor;
  }

  private resolveSecondaryTextColor(): ResourceColor {
    return this.secondaryTextColor;
  }

  private resolveSelectedTextColor(): ResourceColor {
    return this.selectedTextColor;
  }
}
