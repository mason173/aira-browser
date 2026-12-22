import { sharedBrowserCacheMaintenance, sharedPreferencesRepository } from '../../bootstrap/BrowserAppRuntime';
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

type CacheSlice = 'total' | 'web' | 'app' | 'other';
const APP_COLOR: string = '#40AF91';
const OTHER_COLOR: string = '#9AA0B2';

@Component
export struct CacheCleanupContent {
  private coordinator: CacheCleanupCoordinator = new CacheCleanupCoordinator(
    sharedPreferencesRepository, () => sharedBrowserCacheMaintenance.reclaimObsoleteFiles()
  );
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

  private bytes(slice: CacheSlice): number | undefined {
    if (slice === 'web') {
      return this.state.storage?.webBytes;
    }
    if (slice === 'app') {
      return this.state.appBytes;
    }
    if (slice === 'other') {
      return this.state.otherBytes === undefined ? undefined :
        this.state.otherBytes + (this.state.storage?.platformImageBytes ?? 0);
    }
    return this.state.storage?.systemBytes;
  }

  private label(slice: CacheSlice): Resource {
    if (slice === 'web') {
      return $r('app.string.settings_cache_cleanup_engine');
    }
    if (slice === 'app') {
      return $r('app.string.settings_cache_cleanup_app');
    }
    return slice === 'other' ? $r('app.string.settings_cache_cleanup_other') :
      $r('app.string.settings_cache_cleanup_system');
  }

  private sizeText(bytes?: number): string {
    return bytes === undefined ? '—' : formatCacheSize(bytes);
  }

  private percent(slice: CacheSlice): string {
    const total = this.bytes('total') ?? 0;
    const value = this.bytes(slice);
    return value === undefined || total <= 0 || this.state.otherBytes === undefined ? '—' :
      Math.round(value * 100 / total).toString() + '%';
  }

  private segmentColor(slice: CacheSlice, color: ResourceColor): ResourceColor {
    return this.selection === 'total' || this.selection === slice ? color : this.control;
  }

  private inUseBytes(): number {
    return this.state.usage?.actions.inUseBytes ?? 0;
  }

  private cleaned(): boolean {
    return this.state.result !== undefined && !this.state.result.hasError;
  }

  private resultText(): ResourceStr {
    if (this.state.result?.webCacheUnavailable) {
      return $r('app.string.settings_cache_cleanup_web_unavailable');
    }
    if (this.state.result?.hasError) {
      return $r('app.string.settings_cache_cleanup_failed');
    }
    return $r('app.string.settings_cache_cleanup_complete');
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
        if ((this.bytes('total') ?? 0) > 0 && this.state.otherBytes !== undefined) {
          DataPanel({
            values: [this.bytes('web') ?? 0, this.bytes('app') ?? 0, this.bytes('other') ?? 0],
            max: this.bytes('total') ?? 0,
            type: DataPanelType.Circle })
            .width(148).height(148).strokeWidth(15).closeEffect(true).trackBackgroundColor(this.control)
            .valueColors([this.segmentColor('web', this.accent), this.segmentColor('app', APP_COLOR),
              this.segmentColor('other', OTHER_COLOR)])
            .accessibilityLevel('no')
        } else {
          Circle().width(136).height(136).fill(Color.Transparent).stroke(this.control).strokeWidth(15)
        }
        Column({ space: 1 }) {
          Text(this.label(this.selection)).fontSize(12).fontColor(this.secondary)
            .maxLines(2).width(106).textAlign(TextAlign.Center)
          Text(this.sizeText(this.bytes(this.selection)).split(' ')[0])
            .fontSize(37).minFontSize(23).maxFontSize(37).maxLines(1).fontWeight(FontWeight.Bold)
            .textAlign(TextAlign.Center).width(106).fontColor(this.primary)
          if (this.bytes(this.selection) !== undefined) {
            Text(this.sizeText(this.bytes(this.selection)).split(' ')[1]).fontSize(13).fontColor(this.secondary)
          }
        }.alignItems(HorizontalAlign.Center)
      }.width(176).height(176)
      Row({ space: 4 }) {
        this.legend('web', this.accent)
        this.legend('app', APP_COLOR)
        this.legend('other', OTHER_COLOR)
      }.width('100%').justifyContent(FlexAlign.Center)
      if (this.state.phase === 'loading' || (this.state.phase === 'ready' && this.state.storage?.systemBytes === undefined)) {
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
    .enabled(this.state.otherBytes !== undefined && this.state.phase === 'ready')
    .onClick(() => { this.selection = this.selection === slice ? 'total' : slice; })
  }

  @Builder
  private detailCard() {
    Column({ space: 8 }) {
      Text($r('app.string.settings_cache_cleanup_details')).fontSize(14).fontWeight(FontWeight.Medium)
        .fontColor(this.secondary)
      Column() {
        this.detailRow('settings.webApps', $r('app.string.settings_cache_cleanup_web'),
          this.sizeText(this.state.storage?.webBytes))
        if (this.state.storage?.webResourceBytes !== undefined) {
          Text($r('app.string.settings_cache_cleanup_included',
            this.sizeText(this.state.storage?.webResourceBytes)))
            .width('100%').padding({ left: 38, bottom: 10 }).fontSize(12).fontColor(this.secondary)
        }
        Divider().color(this.divider)
        this.detailRow('browser.toolbar.reader', $r('app.string.settings_cache_cleanup_reader'),
          this.sizeText(this.state.usage?.reader.bytes))
        Divider().color(this.divider)
        this.detailRow('browser.toolbar.sharePage', $r('app.string.settings_cache_cleanup_actions'),
          this.sizeText(this.state.usage?.actions.bytes))
        Divider().color(this.divider)
        this.detailRow('browser.toolbar.tabs', $r('app.string.settings_cache_cleanup_previews'),
          this.sizeText(this.state.storage?.previewBytes))
        Divider().color(this.divider)
        this.detailRow('settings.webFeatures', $r('app.string.settings_cache_cleanup_snapshots'),
          this.sizeText(this.state.storage?.snapshotBytes))
        Divider().color(this.divider)
        this.detailRow('settings.siteSettings', $r('app.string.settings_cache_cleanup_icons'),
          this.sizeText(this.state.storage?.iconBytes))
        Divider().color(this.divider)
        this.detailRow('settings.general', $r('app.string.settings_cache_cleanup_platform_images'),
          this.sizeText(this.state.storage?.platformImageBytes))
        Divider().color(this.divider)
        this.detailRow('settings.general', $r('app.string.settings_cache_cleanup_unclassified'),
          this.sizeText(this.state.otherBytes))
      }.width('100%').padding({ left: 14, right: 14 }).borderRadius(18).backgroundColor(this.surface)
      Text($r('app.string.settings_cache_cleanup_scope')).fontSize(12).fontColor(this.secondary)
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
        (this.cleaned() ? $r('app.string.settings_cache_cleanup_done') : $r('app.string.settings_cache_cleanup_title')),
        { type: ButtonType.Normal })
        .height(48).width('100%').borderRadius(16).fontSize(16).fontWeight(FontWeight.Medium)
        .backgroundColor(this.accent).fontColor(this.onAccent).enabled(this.state.phase === 'ready' && !this.cleaned())
        .onClick(() => {
          this.selection = 'total';
          void this.coordinator.clear();
        })
      if (this.state.result !== undefined) {
        Text(this.resultText()).fontSize(13).fontColor(this.primary).textAlign(TextAlign.Center)
        if (this.state.beforeBytes !== undefined && this.state.storage?.systemBytes !== undefined) {
          Text($r('app.string.settings_cache_cleanup_comparison', this.sizeText(this.state.beforeBytes),
            this.sizeText(this.state.storage?.systemBytes)))
            .fontSize(13).fontColor(this.secondary).textAlign(TextAlign.Center)
        }
      }
    }.width('100%')
  }
}
