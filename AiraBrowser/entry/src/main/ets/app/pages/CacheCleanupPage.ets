import { BrowserThemeViewState } from '../../core/theme/BrowserThemeViewState';
import { CacheCleanupContent } from '../components/settings/CacheCleanupContent';
import { SettingsHdsScaffold } from '../components/settings/SettingsHdsScaffold';
import { SettingsScrollBody } from '../components/settings/SettingsLayout';
import { SettingsNavigationCoordinator } from '../router/SettingsNavigationCoordinator';
import { BrowserBoundaryRouteState, readBrowserBoundaryRouteState } from '../../common/utils/RouteParamUtils';
import {
  sharedBrowserThemeViewStateFactory,
  sharedPreferencesRepository
} from '../bootstrap/BrowserAppRuntime';

@Entry
@Component
struct CacheCleanupPage {
  private readonly navigationCoordinator: SettingsNavigationCoordinator = new SettingsNavigationCoordinator();
  @State private theme: BrowserThemeViewState =
    sharedBrowserThemeViewStateFactory.build(sharedPreferencesRepository.getPreferences());
  @State private boundary: BrowserBoundaryRouteState = { dataScope: '', privacyMode: '', boundarySource: '' };

  aboutToAppear(): void {
    this.boundary = readBrowserBoundaryRouteState(this.boundary);
    this.theme = sharedBrowserThemeViewStateFactory.build(sharedPreferencesRepository.getPreferences());
  }

  build() {
    Column() {
      SettingsHdsScaffold({
        title: $r('app.string.settings_cache_cleanup_title'),
        backIconKind: 'back',
        pageBackground: this.theme.pageBackground,
        headerButtonBackground: this.theme.pressedBackground,
        primaryTextColor: this.theme.textPrimary,
        dividerColor: this.theme.divider,
        onBack: (): void => this.navigationCoordinator.back()
      }) {
        SettingsScrollBody({ topPadding: 16 }) {
          CacheCleanupContent({
            dataScope: this.boundary.dataScope,
            privacyMode: this.boundary.privacyMode
          })
        }
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.theme.pageBackground)
  }
}
