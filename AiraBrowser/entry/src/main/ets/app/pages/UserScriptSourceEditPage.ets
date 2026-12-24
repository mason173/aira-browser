import router from '@ohos.router';
import { DEFAULT_THEME_PALETTE } from '../../features/theme/palettes/DefaultThemePalette';
import { UserScriptEditorController, UserScriptSourceEditScreen } from '../components/userscripts/UserScriptSourceEditScreen';
import { BROWSER_THEME_STORAGE_PAGE_BACKGROUND_KEY } from '../../core/theme/BrowserThemeStorageKeys';
import { sharedPreferencesRepository } from '../bootstrap/BrowserAppRuntime';
import { AppServiceModeGateService } from '../../services/settings/AppServiceModeGateService';
import { readBrowserBoundaryRouteState } from '../../common/utils/RouteParamUtils';
import { BrowserWindowRuntime } from '../runtime/BrowserWindowRuntime';
import { UserScriptManualSourceEditOwner } from '../../core/userscripts/UserScriptInstallSessionCoordinator';

@Entry
@Component
struct UserScriptSourceEditPage {
  @StorageProp(BROWSER_THEME_STORAGE_PAGE_BACKGROUND_KEY) private storedPageBackgroundColor: string = DEFAULT_THEME_PALETTE.light.pageBackground;
  private editor: UserScriptEditorController = new UserScriptEditorController();
  private appServiceModeGateService: AppServiceModeGateService =
    new AppServiceModeGateService(sharedPreferencesRepository);
  private editToken: string = '';
  private scriptId: string = '';
  private owner: UserScriptManualSourceEditOwner = {
    windowId: '', surface: 'page', dataScope: '', privacyMode: '', boundarySource: '', hostSessionId: ''
  };

  aboutToAppear(): void {
    const params = router.getParams() as Record<string, string | undefined> | undefined;
    const boundary = readBrowserBoundaryRouteState();
    this.owner = {
      windowId: BrowserWindowRuntime.resolveWindowIdFromStorage(this.getUIContext().getSharedLocalStorage()),
      surface: 'page',
      dataScope: boundary.dataScope,
      privacyMode: boundary.privacyMode,
      boundarySource: boundary.boundarySource,
      hostSessionId: ''
    };
    this.editToken = params?.manualSourceEditToken ?? '';
    this.scriptId = params?.scriptId ?? '';
    this.ensureOptionalServiceRoute();
  }

  onBackPress(): boolean {
    if (this.editor.back === undefined) {
      return false;
    }
    this.editor.back();
    return true;
  }

  build() {
    Column() {
      UserScriptSourceEditScreen({
        editor: this.editor,
        owner: this.owner,
        editToken: this.editToken,
        scriptId: this.scriptId,
        canEdit: () => this.ensureOptionalServiceRoute(),
        onClose: (saved: boolean) => {
          if (saved) {
            this.getUIContext().getPromptAction().showToast({ message: $r('app.string.user_script_edit_saved') });
          }
          router.back();
        }
      })
        .width('100%')
        .height('100%')
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.storedPageBackgroundColor)
    .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
  }

  private ensureOptionalServiceRoute(): boolean {
    if (this.appServiceModeGateService.canUseOptionalService()) {
      return true;
    }
    router.back();
    return false;
  }
}
