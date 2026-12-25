import { HistoryViewMode } from '../../../features/history/HistoryViewModel';
import { SegmentedTabOption, SegmentedTabs } from '../common/SegmentedTabs';
import {
  BROWSER_THEME_STORAGE_CONTROL_BACKGROUND_KEY,
  BROWSER_THEME_STORAGE_RESOLVED_MODE_KEY
} from '../../../core/theme/BrowserThemeStorageKeys';
import { DEFAULT_THEME_PALETTE } from '../../../features/theme/palettes/DefaultThemePalette';
import { FloatingGlassMaterialSurface } from '../common/FloatingGlassMaterialSurface';
import { resolveFloatingGlassMaterialTintForMode } from '../common/FloatingGlassMaterialTokens';

const HISTORY_VIEW_MODE_BAR_HEIGHT: number = 36;
const HISTORY_VIEW_MODE_BAR_HORIZONTAL_PADDING: number = 16;

const HISTORY_VIEW_MODE_OPTIONS: SegmentedTabOption[] = [
  { id: 'timeline', title: $r('app.string.history_timeline') },
  { id: 'sites', title: $r('app.string.history_sites') }
];

@Component
export struct HistoryManagerHeader {
  @StorageProp(BROWSER_THEME_STORAGE_CONTROL_BACKGROUND_KEY)
  private storedControlBackgroundColor: string = DEFAULT_THEME_PALETTE.light.controlBackground;
  @StorageProp(BROWSER_THEME_STORAGE_RESOLVED_MODE_KEY) private storedResolvedThemeMode: string = 'light';
  @Prop viewMode: HistoryViewMode = 'timeline';
  onChangeViewMode: (mode: HistoryViewMode) => void = (_mode: HistoryViewMode) => {};

  build() {
    Column() {
      this.buildViewModeBar()
    }
    .width('100%')
    .padding({
      left: HISTORY_VIEW_MODE_BAR_HORIZONTAL_PADDING,
      right: HISTORY_VIEW_MODE_BAR_HORIZONTAL_PADDING,
      top: 0,
      bottom: 8
    })
  }

  @Builder
  private buildViewModeBar() {
    FloatingGlassMaterialSurface({
      surfaceWidth: '100%',
      surfaceHeight: HISTORY_VIEW_MODE_BAR_HEIGHT,
      surfaceRadius: HISTORY_VIEW_MODE_BAR_HEIGHT / 2,
      tintColor: resolveFloatingGlassMaterialTintForMode(this.storedResolvedThemeMode),
      fallbackColor: this.storedControlBackgroundColor,
      controlsAboveGlass: true,
      materialEnabled: true
    }) {
      SegmentedTabs({
        options: HISTORY_VIEW_MODE_OPTIONS,
        selectedId: this.viewMode,
        barHeight: HISTORY_VIEW_MODE_BAR_HEIGHT,
        itemHeight: HISTORY_VIEW_MODE_BAR_HEIGHT - 6,
        fontSize: 14,
        barPadding: 3,
        onSelect: (id: string) => {
          this.onChangeViewMode(id as HistoryViewMode);
        }
      })
        .width('100%')
        .height(HISTORY_VIEW_MODE_BAR_HEIGHT)
    }
  }
}
