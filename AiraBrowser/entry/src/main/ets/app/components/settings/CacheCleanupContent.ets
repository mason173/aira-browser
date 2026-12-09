import { sharedPreferencesRepository } from '../../bootstrap/BrowserAppRuntime';
import { CacheCleanupCoordinator, CacheCleanupState, formatCacheSize } from '../../../core/settings/CacheCleanupCoordinator';
import { AiraRenderableIconId } from '../../../core/resources/GeneratedAiraIconCatalog';
import {
  BROWSER_THEME_STORAGE_ACCENT_KEY,
  BROWSER_THEME_STORAGE_ON_ACCENT_KEY,
  BROWSER_THEME_STORAGE_CONTROL_BACKGROUND_KEY,
  BROWSER_THEME_STORAGE_DIVIDER_KEY,
  BROWSER_THEME_STORAGE_SURFACE_BACKGROUND_KEY,
  BROWSER_THEME_STORAGE_TEXT_PRIMARY_KEY,
  BROWSER_THEME_STORAGE_TEXT_SECONDARY_KEY
} from '../../../core/theme/BrowserThemeStorageKeys';
import { DEFAULT_THEME_PALETTE } from '../../../features/theme/palettes/DefaultThemePalette';
import { AiraIcon } from '../common/AiraIcon';

type CacheSlice = 'total' | 'reader' | 'actions';
const ACTION_IMAGE_COLOR: string = '#8FBDF0';

@Component
export struct CacheCleanupContent {
  private coordinator: CacheCleanupCoordinator = new CacheCleanupCoordinator(sharedPreferencesRepository);
  @Prop @Watch('reload') dataScope: string = '';
  @Prop @Watch('reload') privacyMode: string = '';
  @StorageProp(BROWSER_THEME_STORAGE_ACCENT_KEY) private accent: string = DEFAULT_THEME_PALETTE.light.accent;
  @StorageProp(BROWSER_THEME_STORAGE_ON_ACCENT_KEY) private onAccent: string = DEFAULT_THEME_PALETTE.light.onAccent;
  @StorageProp(BROWSER_THEME_STORAGE_SURFACE_BACKGROUND_KEY) private surface: string =
    DEFAULT_THEME_PALETTE.light.surfaceBackground;
  @StorageProp(BROWSER_THEME_STORAGE_CONTROL_BACKGROUND_KEY) private control: string =
    DEFAULT_THEME_PALETTE.light.controlBackground;
  @StorageProp(BROWSER_THEME_STORAGE_DIVIDER_KEY) private divider: string = DEFAULT_THEME_PALETTE.light.divider;
  @StorageProp(BROWSER_THEME_STORAGE_TEXT_PRIMARY_KEY) private primary: string = DEFAULT_THEME_PALETTE.light.textPrimary;
  @StorageProp(BROWSER_THEME_STORAGE_TEXT_SECONDARY_KEY) private secondary: string =
    DEFAULT_THEME_PALETTE.light.textSecondary;
  @State private state: CacheCleanupState = { phase: 'loading' };
  @State private selection: CacheSlice = 'total';

  aboutToAppear(): void {
    this.reload();
  }

  aboutToDisappear(): void {
    this.coordinator.close();
  }

  private reload(): void {
    this.selection = 'total';
    void this.coordinator.open({ dataScope: this.dataScope, privacyMode: this.privacyMode },
      (state: CacheCleanupState): void => { this.state = state; });
  }

  private bytes(slice: CacheSlice): number {
    const usage = this.state.usage;
    if (usage === undefined) {
      return 0;
    }
    if (slice === 'reader') {
      return usage.reader.bytes;
    }
    return slice === 'actions' ? usage.actions.bytes : usage.reader.bytes + usage.actions.bytes;
  }

  private label(slice: CacheSlice): Resource {
    if (slice === 'reader') {
      return $r('app.string.settings_cache_cleanup_reader');
    }
    return slice === 'actions' ? $r('app.string.settings_cache_cleanup_actions') : $r('app.string.settings_cache_cleanup_measured');
  }

  private measured(slice: CacheSlice): string {
    return this.state.usage === undefined ? '—' : formatCacheSize(this.bytes(slice));
  }

  private percent(slice: CacheSlice): string {
    const total = this.bytes('total');
    if (total === 0) {
      return '—';
    }
    const readerPercent = Math.round(this.bytes('reader') * 100 / total);
    return `${slice === 'reader' ? readerPercent : 100 - readerPercent}%`;
  }

  private inUseBytes(): number {
    return this.state.usage?.actions.inUseBytes ?? 0;
  }

  private cleaned(): boolean {
    return this.state.result !== undefined && !this.state.result.hasError;
  }

  private finished(): boolean {
    return this.cleaned() && this.state.usage !== undefined && this.bytes('total') <= this.inUseBytes();
  }

  build() {
    Column({ space: 16 }) {
      if (this.state.phase === 'private') {
        Text($r('app.string.settings_cache_cleanup_private')).fontSize(14).fontColor(this.secondary)
      } else {
        this.chartCard()
        this.detailCard()
        this.cleanupAction()
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  private chartCard() {
    Column({ space: 10 }) {
      Row() {
        Text($r('app.string.settings_cache_cleanup_composition'))
          .fontSize(15).fontWeight(FontWeight.Medium).fontColor(this.primary).layoutWeight(1)
        Button($r('app.string.settings_cache_cleanup_refresh'), { type: ButtonType.Capsule })
          .fontSize(12).fontColor(this.accent).backgroundColor(Color.Transparent)
          .padding({ left: 10, right: 10 }).height(36)
          .enabled(this.state.phase === 'ready').onClick(() => this.reload())
      }.width('100%')
      Stack({ alignContent: Alignment.Center }) {
        Circle().width(168).height(168).fill(Color.Transparent)
          .stroke(this.divider).strokeWidth(2).strokeDashArray([1, 5])
        if (this.bytes('total') > 0) {
          DataPanel({ values: [this.bytes('reader'), this.bytes('actions')], max: this.bytes('total'),
            type: DataPanelType.Circle })
            .width(148).height(148).strokeWidth(15).closeEffect(true).trackBackgroundColor(this.control)
            .valueColors([this.selection === 'actions' ? this.control : this.accent,
              this.selection === 'reader' ? this.control : ACTION_IMAGE_COLOR])
            .accessibilityLevel('no')
        } else {
          Circle().width(136).height(136).fill(Color.Transparent).stroke(this.control).strokeWidth(15)
        }
        Column({ space: 1 }) {
          Text(this.label(this.selection)).fontSize(12).fontColor(this.secondary)
          Text(this.measured(this.selection).split(' ')[0])
            .fontSize(37).minFontSize(23).maxFontSize(37).maxLines(1).fontWeight(FontWeight.Bold)
            .textAlign(TextAlign.Center).width(106).fontColor(this.primary)
          if (this.state.usage !== undefined) {
            Text(this.measured(this.selection).split(' ')[1]).fontSize(13).fontColor(this.secondary)
          }
        }.alignItems(HorizontalAlign.Center)
      }.width(176).height(176)
      Row({ space: 4 }) {
        this.legend('reader', this.accent)
        this.legend('actions', ACTION_IMAGE_COLOR)
      }.width('100%').justifyContent(FlexAlign.Center)
      if (this.state.phase === 'loading' || (this.state.phase === 'ready' && this.state.usage === undefined)) {
        Text(this.state.phase === 'loading' ? $r('app.string.settings_cache_cleanup_loading') :
          $r('app.string.settings_cache_cleanup_measure_error')).fontSize(13).fontColor(this.secondary)
      }
    }
    .width('100%').padding({ left: 12, right: 12, top: 8, bottom: 12 })
    .borderRadius(20).backgroundColor(this.surface)
  }

  @Builder
  private legend(slice: CacheSlice, color: ResourceColor) {
    Button({ type: ButtonType.Normal }) {
      Row({ space: 4 }) {
        Circle().width(8).height(8).fill(color)
        Text(this.label(slice)).fontSize(12).fontColor(this.primary).maxLines(2).flexShrink(1)
        Text(this.percent(slice)).fontSize(12).fontColor(this.secondary)
      }
    }.layoutWeight(1).constraintSize({ minHeight: 40 }).padding({ left: 4, right: 4, top: 4, bottom: 4 }).borderRadius(10)
    .backgroundColor(this.selection === slice ? this.control : Color.Transparent)
    .enabled(this.bytes('total') > 0 && this.state.phase === 'ready')
    .onClick(() => { this.selection = this.selection === slice ? 'total' : slice; })
  }

  @Builder
  private detailCard() {
    Column({ space: 8 }) {
      Text($r('app.string.settings_cache_cleanup_details')).fontSize(14).fontWeight(FontWeight.Medium)
        .fontColor(this.secondary)
      Column() {
        this.detailRow('browser.toolbar.reader', this.label('reader'), this.measured('reader'))
        Divider().color(this.divider)
        this.detailRow('browser.toolbar.sharePage', this.label('actions'), this.measured('actions'))
        Divider().color(this.divider)
        this.detailRow('settings.webApps', $r('app.string.settings_cache_cleanup_web'),
          this.cleaned() ? $r('app.string.settings_cache_cleanup_done') : $r('app.string.settings_cache_cleanup_web_unknown'))
      }.width('100%').padding({ left: 14, right: 14 }).borderRadius(18).backgroundColor(this.surface)
      if (this.inUseBytes() > 0) {
        Text($r('app.string.settings_cache_cleanup_in_use', formatCacheSize(this.inUseBytes())))
          .fontSize(12).fontColor(this.secondary)
      }
    }.width('100%').alignItems(HorizontalAlign.Start)
  }

  @Builder
  private detailRow(icon: AiraRenderableIconId, name: Resource, value: ResourceStr) {
    Row({ space: 10 }) {
      Stack() {
        AiraIcon({ airaIconId: icon, iconSize: 16, iconColor: this.accent })
      }.width(28).height(28).borderRadius(8).backgroundColor(this.control).accessibilityLevel('no')
      Text(name).fontSize(14).fontColor(this.primary).layoutWeight(1)
      Text(value).fontSize(12).fontColor(this.secondary).constraintSize({ maxWidth: '52%' }).textAlign(TextAlign.End)
    }.width('100%').constraintSize({ minHeight: 48 }).padding({ top: 7, bottom: 7 })
  }

  @Builder
  private cleanupAction() {
    Column({ space: 10 }) {
      Row({ space: 6 }) {
        AiraIcon({ airaIconId: 'browser.toolbar.connectionSecurity', iconSize: 15, iconColor: this.secondary })
        Text($r('app.string.settings_cache_cleanup_protected')).fontSize(12).fontColor(this.secondary).layoutWeight(1)
      }.width('100%')
      Button(this.state.phase === 'clearing' ? $r('app.string.settings_cache_cleanup_cleaning') :
        (this.finished() ? $r('app.string.settings_cache_cleanup_done') : $r('app.string.settings_cache_cleanup_title')),
        { type: ButtonType.Normal })
        .height(48).width('100%').borderRadius(16).fontSize(16).fontWeight(FontWeight.Medium)
        .backgroundColor(this.accent).fontColor(this.onAccent).enabled(this.state.phase === 'ready' && !this.finished())
        .onClick(() => {
          this.selection = 'total';
          void this.coordinator.clear();
        })
      if (this.state.result !== undefined) {
        Text(this.state.result.hasError ? $r('app.string.settings_cache_cleanup_failed') :
          ((this.state.result.clearedImageBytes ?? 0) > 0 ?
            $r('app.string.settings_cache_cleanup_released', formatCacheSize(this.state.result.clearedImageBytes ?? 0)) :
            $r('app.string.settings_cache_cleanup_web_done')))
          .fontSize(13).fontColor(this.primary).textAlign(TextAlign.Center)
      }
    }.width('100%')
  }
}
