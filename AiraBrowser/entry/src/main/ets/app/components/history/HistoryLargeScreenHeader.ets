import {
  BROWSER_THEME_STORAGE_ACCENT_KEY,
  BROWSER_THEME_STORAGE_CONTROL_BACKGROUND_KEY,
  BROWSER_THEME_STORAGE_PRESSED_BACKGROUND_KEY,
  BROWSER_THEME_STORAGE_RESOLVED_MODE_KEY,
  BROWSER_THEME_STORAGE_TEXT_PRIMARY_KEY,
  BROWSER_THEME_STORAGE_TEXT_SECONDARY_KEY
} from '../../../core/theme/BrowserThemeStorageKeys';
import { HistoryViewMode } from '../../../features/history/HistoryViewModel';
import { DEFAULT_THEME_PALETTE } from '../../../features/theme/palettes/DefaultThemePalette';
import { AiraIcon } from '../common/AiraIcon';
import { SegmentedTabOption, SegmentedTabs } from '../common/SegmentedTabs';
import { FloatingGlassMaterialSurface } from '../common/FloatingGlassMaterialSurface';
import { resolveFloatingGlassMaterialTintForMode } from '../common/FloatingGlassMaterialTokens';

export const HISTORY_LARGE_SCREEN_SEARCH_FOCUS_KEY: string = 'history-large-screen-search';
const HISTORY_VIEW_MODE_OPTIONS: SegmentedTabOption[] = [
  { id: 'timeline', title: $r('app.string.history_timeline') },
  { id: 'sites', title: $r('app.string.history_by_site') }
];

@Component
export struct HistoryLargeScreenHeader {
  @StorageProp(BROWSER_THEME_STORAGE_RESOLVED_MODE_KEY)
  private storedResolvedThemeMode: string = 'light';
  @StorageProp(BROWSER_THEME_STORAGE_ACCENT_KEY)
  private storedAccentColor: string = DEFAULT_THEME_PALETTE.light.accent;
  @StorageProp(BROWSER_THEME_STORAGE_CONTROL_BACKGROUND_KEY)
  private storedControlBackgroundColor: string = DEFAULT_THEME_PALETTE.light.controlBackground;
  @StorageProp(BROWSER_THEME_STORAGE_PRESSED_BACKGROUND_KEY)
  private storedPressedBackgroundColor: string = DEFAULT_THEME_PALETTE.light.pressedBackground;
  @StorageProp(BROWSER_THEME_STORAGE_TEXT_PRIMARY_KEY)
  private storedPrimaryTextColor: string = DEFAULT_THEME_PALETTE.light.textPrimary;
  @StorageProp(BROWSER_THEME_STORAGE_TEXT_SECONDARY_KEY)
  private storedSecondaryTextColor: string = DEFAULT_THEME_PALETTE.light.textSecondary;

  @Prop query: string = '';
  @Prop viewMode: HistoryViewMode = 'timeline';
  @Prop site: string = '';
  @Prop visitCount: number = 0;
  @Prop selectedCount: number = 0;
  @Prop loading: boolean = false;
  @Prop busy: boolean = false;
  @Prop privateMode: boolean = false;
  @State private clearAllHovered: boolean = false;
  onQueryChange: (query: string) => void = (_query: string): void => {};
  onViewModeChange: (viewMode: HistoryViewMode) => void = (_viewMode: HistoryViewMode): void => {};
  onOpenSelection: () => void = (): void => {};
  onDeleteSelection: () => void = (): void => {};
  onClearSelection: () => void = (): void => {};
  onClearAll: () => void = (): void => {};

  build() {
    Column({ space: 10 }) {
      this.buildTitleRow()

      if (this.selectedCount === 0) {
        this.buildSearchField()

        FloatingGlassMaterialSurface({
          surfaceWidth: '100%',
          surfaceHeight: 36,
          surfaceRadius: 18,
          tintColor: resolveFloatingGlassMaterialTintForMode(this.storedResolvedThemeMode),
          fallbackColor: this.storedControlBackgroundColor,
          controlsAboveGlass: true,
          materialEnabled: true
        }) {
          SegmentedTabs({
            options: HISTORY_VIEW_MODE_OPTIONS,
            selectedId: this.viewMode,
            barHeight: 36,
            itemHeight: 30,
            fontSize: 14,
            barPadding: 3,
            onSelect: (id: string): void => {
              this.onViewModeChange(id as HistoryViewMode);
            }
          })
            .width('100%')
            .height(36)
        }
      }
    }
    .width('100%')
    .padding({ top: 14, bottom: 12 })
  }

  @Builder
  private buildTitleRow() {
    Row({ space: 10 }) {
      Column({ space: 2 }) {
        Text(this.site.length > 0 ? this.site : $r('app.string.app_shortcut_history'))
          .width('100%')
          .fontSize(22)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.storedPrimaryTextColor)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })

        if (this.site.length > 0) {
          Text($r('app.string.history_site_history'))
            .fontSize(12)
            .fontColor(this.storedSecondaryTextColor)
        } else if (this.selectedCount > 0) {
          Text(this.privateMode ? $r('app.string.history_regular_selected', this.selectedCount) : $r('app.string.history_selected', this.selectedCount))
            .fontSize(12)
            .fontColor(this.storedSecondaryTextColor)
        }
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)

      if (this.privateMode && this.selectedCount === 0) {
        Text($r('app.string.history_regular'))
          .fontSize(12)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.storedAccentColor)
          .padding({ left: 8, right: 8, top: 4, bottom: 4 })
          .backgroundColor(this.storedControlBackgroundColor)
          .borderRadius(10)
      } else if (this.selectedCount > 0) {
        Button($r('app.string.ui_open'))
          .height(36)
          .fontSize(13)
          .fontColor(this.storedPrimaryTextColor)
          .type(ButtonType.Normal)
          .buttonStyle(ButtonStyleMode.TEXTUAL)
          .backgroundColor(this.storedControlBackgroundColor)
          .borderRadius(18)
          .enabled(!this.busy)
          .onClick((): void => {
            this.onOpenSelection();
          })

        Button($r('app.string.settings_delete'))
          .height(36)
          .fontSize(13)
          .fontColor(this.storedPrimaryTextColor)
          .type(ButtonType.Normal)
          .buttonStyle(ButtonStyleMode.TEXTUAL)
          .backgroundColor(this.storedControlBackgroundColor)
          .borderRadius(18)
          .enabled(!this.busy)
          .onClick((): void => {
            this.onDeleteSelection();
          })

        Button($r('app.string.ui_done'))
          .height(36)
          .fontSize(13)
          .fontColor(this.storedAccentColor)
          .type(ButtonType.Normal)
          .buttonStyle(ButtonStyleMode.TEXTUAL)
          .backgroundColor(this.storedControlBackgroundColor)
          .borderRadius(18)
          .onClick((): void => {
            this.onClearSelection();
          })
      } else {
        if (!this.loading) {
          Text($r('app.string.history_item_count', this.visitCount))
            .fontSize(12)
            .fontColor(this.storedSecondaryTextColor)
        }

        Button() {
          Row({ space: 6 }) {
            AiraIcon({
              airaIconId: 'browser.tabs.delete',
              iconSize: 15,
              iconColor: this.storedSecondaryTextColor
            })
            Text($r('app.string.ui_clear'))
              .fontSize(13)
              .fontColor(this.storedSecondaryTextColor)
          }
        }
        .height(36)
        .type(ButtonType.Normal)
        .buttonStyle(ButtonStyleMode.TEXTUAL)
        .padding({ left: 12, right: 12 })
        .backgroundColor(this.clearAllHovered
          ? this.storedPressedBackgroundColor
          : this.storedControlBackgroundColor)
        .borderRadius(18)
        .clip(true)
        .stateEffect(false)
        .hoverEffect(HoverEffect.None)
        .enabled(!this.busy && this.visitCount > 0)
        .onHover((hovered: boolean): void => {
          this.clearAllHovered = hovered;
        })
        .onClick((): void => {
          this.onClearAll();
        })
      }
    }
    .width('100%')
    .height(44)
    .alignItems(VerticalAlign.Center)
  }

  @Builder
  private buildSearchField() {
    FloatingGlassMaterialSurface({
      surfaceWidth: '100%',
      surfaceHeight: 40,
      surfaceRadius: 20,
      tintColor: resolveFloatingGlassMaterialTintForMode(this.storedResolvedThemeMode),
      fallbackColor: this.storedControlBackgroundColor,
      backgroundBlurEnabled: false
    }) {
      Row({ space: 8 }) {
        AiraIcon({
          airaIconId: 'settings.search',
          iconSize: 16,
          iconColor: this.storedSecondaryTextColor
        })

        TextInput({ text: this.query, placeholder: $r('app.string.history_search') })
          .key(HISTORY_LARGE_SCREEN_SEARCH_FOCUS_KEY)
          .layoutWeight(1)
          .height(36)
          .fontSize(15)
          .fontColor(this.storedPrimaryTextColor)
          .placeholderColor(this.storedSecondaryTextColor)
          .backgroundColor($r('sys.color.ohos_id_color_background_transparent'))
          .padding(0)
          .onChange((value: string): void => {
            this.onQueryChange(value);
          })

        if (this.query.length > 0) {
          Button() {
            AiraIcon({
              airaIconId: 'browser.toolbar.clearInput',
              iconSize: 14,
              iconColor: this.storedSecondaryTextColor
            })
          }
          .width(30)
          .height(30)
          .type(ButtonType.Circle)
          .buttonStyle(ButtonStyleMode.TEXTUAL)
          .backgroundColor($r('sys.color.ohos_id_color_background_transparent'))
          .accessibilityText($r('app.string.history_clear_search_short'))
          .onClick((): void => {
            this.onQueryChange('');
          })
        }
      }
      .width('100%')
      .height(40)
      .padding({ left: 14, right: 5 })
    }
  }
}
