import { DEFAULT_THEME_PALETTE } from '../../../features/theme/palettes/DefaultThemePalette';
import {
  resolveCenteredDialogControllerWidth,
  resolveCenteredDialogSurfaceColor,
  CENTERED_DIALOG_CORNER_RADIUS_VP,
  showCenteredAlertDialog
} from '../common/CenteredDialogSurface';
import { common } from '@kit.AbilityKit';
import router from '@ohos.router';
import {
  UserScriptManagementAction,
  UserScriptManagementEffect,
  UserScriptManagementSessionCoordinator,
  UserScriptManagementSheet,
  UserScriptManagementSnapshot,
  UserScriptManagementSurfaceFacts,
  UserScriptManagementTransition
} from '../../../core/userscripts/UserScriptManagementSessionCoordinator';
import { UserScriptDetailState } from '../../../core/userscripts/UserScriptDetailViewModel';
import {
  createUserScriptManagementSessionCoordinator,
  sharedPreferencesRepository,
  sharedUserScriptInstallSessionCoordinator
} from '../../bootstrap/BrowserAppRuntime';
import {
  BROWSER_SHELL_ROUTE,
  USER_SCRIPT_DETAIL_ROUTE,
  USER_SCRIPT_SOURCE_EDIT_ROUTE
} from '../../router/AppRoutes';
import {
  requestOpenBrowserUrlWithRouteParams
} from '../../../core/navigation/BrowserNativeNavigationRequestCenter';
import { AppServiceModeGateService } from '../../../services/settings/AppServiceModeGateService';
import { UserScriptExportService } from '../../../services/userscripts/UserScriptExportService';
import { DesktopDialogTier } from '../../../core/browser/BrowserDialogPresentationTokens';
import {
  BROWSER_THEME_STORAGE_PAGE_BACKGROUND_KEY
} from '../../../core/theme/BrowserThemeStorageKeys';
import { applyDesktopDialogSheetChrome } from '../common/DesktopDialogSheetChrome';
import { UserScriptDetailDialog } from './UserScriptDetailDialog';
import { UserScriptInstallSheetContent } from './UserScriptInstallSheetContent';
import { UserScriptManualUrlDialog } from './UserScriptManualUrlDialog';
import { UserScriptEditorController } from './UserScriptSourceEditScreen';
import { UserScriptSourceEditDialog } from './UserScriptSourceEditDialog';
import { UserScriptRiskConsentSheet } from './UserScriptRiskConsentSheet';
import { UserScriptUpdateSheet } from './UserScriptUpdateSheet';
import { UserScriptsScreen } from './UserScriptsScreen';
import {
  UserScriptManualSourceEditOwner,
  UserScriptInstallSourceRequest,
  UserScriptInstallSourceResult
} from '../../../core/userscripts/UserScriptInstallSessionCoordinator';
import {
  USER_SCRIPT_MANUAL_SOURCE_EDIT_COMPLETION_REVISION_KEY
} from '../../../core/userscripts/UserScriptManualSourceEditCompletionSignal';
import { UserScriptExternalImportRuntime } from '../../../core/userscripts/UserScriptExternalImportRuntime';
import { BrowserWindowRuntime } from '../../runtime/BrowserWindowRuntime';

export type UserScriptManagementPresentationMode = 'page' | 'native_tab';
type UserScriptManagementActiveSurface = UserScriptManagementSheet | 'install';

@Component
export struct UserScriptManagementHost {
  @Prop @Watch('handleManualSourceHostBoundaryChanged') presentationMode: UserScriptManagementPresentationMode = 'page';
  @Prop settingsWorkspacePresentation: boolean = false;
  @Prop @Watch('handleRefreshRevisionChanged') refreshRevision: number = 0;
  @Prop @Watch('handleManualSourceHostBoundaryChanged') dataScope: string = '';
  @Prop @Watch('handleManualSourceHostBoundaryChanged') privacyMode: string = '';
  @Prop @Watch('handleManualSourceHostBoundaryChanged') boundarySource: string = '';
  onRequestClose: () => void = () => {};
  onRequestOpenGallerySource: (url: string) => void = (_url: string) => {};
  onSettingsChanged: () => void = () => {};

  @StorageProp(BROWSER_THEME_STORAGE_PAGE_BACKGROUND_KEY)
  private storedPageBackgroundColor: string = DEFAULT_THEME_PALETTE.light.pageBackground;
  @StorageLink(USER_SCRIPT_MANUAL_SOURCE_EDIT_COMPLETION_REVISION_KEY)
  @Watch('handleManualSourceEditCompletionRevisionChanged')
  private manualSourceEditCompletionRevision: number = 0;

  private managementSession: UserScriptManagementSessionCoordinator =
    createUserScriptManagementSessionCoordinator();
  private exportService: UserScriptExportService = new UserScriptExportService();
  private appServiceModeGateService: AppServiceModeGateService =
    new AppServiceModeGateService(sharedPreferencesRepository);

  @State private managementSnapshot: UserScriptManagementSnapshot = this.managementSession.snapshot();
  @State private activeSurfaceVisible: boolean = false;
  @State private activeSurface: UserScriptManagementActiveSurface = 'none';
  @State private selectedScriptId: string = '';
  @State private detailState: UserScriptDetailState = this.managementSession.detailSnapshot('');
  @State private manualUrlDraft: string = '';
  private detailDialogOpen: boolean = false;
  private sourceEditDialogController?: CustomDialogController;
  @State private manualSourceInstallClaimToken: string = '';
  private pendingImportToken: string = '';
  private manualSourceEditWindowId: string = '';
  private manualSourceEditSurface: UserScriptManagementPresentationMode = 'page';
  private manualSourceEditDataScope: string = '';
  private manualSourceEditPrivacyMode: string = '';
  private manualSourceEditBoundarySource: string = '';
  private manualSourceInstallHostSessionId: string = '';
  private externalImportListener: () => void = (): void => {
    this.consumePendingExternalImport();
  };
  private manualUrlDialogController: CustomDialogController = new CustomDialogController({
    alignment: DialogAlignment.Center,
    builder: UserScriptManualUrlDialog({
      urlDraft: $manualUrlDraft,
      onConfirm: () => {
        this.loadManualUrl();
      }
    }),
    customStyle: false,
    backgroundColor: resolveCenteredDialogSurfaceColor(),
    backgroundBlurStyle: BlurStyle.NONE,
    cornerRadius: CENTERED_DIALOG_CORNER_RADIUS_VP,
    width: resolveCenteredDialogControllerWidth('s'),
    autoCancel: true
  });
  private detailDialogController: CustomDialogController = new CustomDialogController({
    alignment: DialogAlignment.Center,
    builder: UserScriptDetailDialog({
      state: $detailState,
      onToggleScript: (enabled: boolean): void => {
        this.toggleSelectedScript(enabled);
      },
      onEditScript: (): void => {
        const scriptId = this.selectedScriptId;
        if (scriptId.length > 0) {
          this.closeDetailDialog();
          this.openManualSourceEditor(scriptId);
        }
      },
      onDeleteScript: (): void => {
        this.requestSelectedScriptDelete();
      },
      onClose: (): void => {
        this.closeDetailDialog();
      }
    }),
    customStyle: false,
    backgroundColor: resolveCenteredDialogSurfaceColor(),
    backgroundBlurStyle: BlurStyle.NONE,
    cornerRadius: CENTERED_DIALOG_CORNER_RADIUS_VP,
    width: resolveCenteredDialogControllerWidth('l'),
    autoCancel: true,
    onWillDismiss: (dismissDialogAction: DismissDialogAction): void => {
      this.detailDialogOpen = false;
      this.selectedScriptId = '';
      dismissDialogAction.dismiss();
    }
  });

  aboutToAppear(): void {
    this.manualSourceEditWindowId = BrowserWindowRuntime.resolveWindowIdFromStorage(
      this.getUIContext().getSharedLocalStorage()
    );
    this.manualSourceEditSurface = this.presentationMode;
    this.manualSourceEditDataScope = this.dataScope;
    this.manualSourceEditPrivacyMode = this.privacyMode;
    this.manualSourceEditBoundarySource = this.boundarySource;
    if (!this.ensureOptionalServiceAvailable()) {
      return;
    }
    this.manualSourceInstallHostSessionId = sharedUserScriptInstallSessionCoordinator.registerManualSourceInstallHost(
      this.buildManualSourceEditOwner()
    );
    this.managementSession.setObserver((transition: UserScriptManagementTransition): void => {
      this.applyManagementTransition(transition);
    });
    this.activateManagementSession();
    UserScriptExternalImportRuntime.subscribe(this.externalImportListener);
    this.resumeManualSourceEditIfNeeded();
    this.consumePendingExternalImport();
  }

  private handleRefreshRevisionChanged(): void {
    void this.refreshRevision;
    if (this.ensureOptionalServiceAvailable()) {
      this.activateManagementSession();
      this.resumeManualSourceEditIfNeeded();
      this.handleManualSourceHostBoundaryChanged();
    }
  }

  private handleManualSourceEditCompletionRevisionChanged(): void {
    void this.manualSourceEditCompletionRevision;
    this.resumeManualSourceEditIfNeeded();
    this.handleManualSourceHostBoundaryChanged();
  }

  private handleManualSourceHostBoundaryChanged(): void {
    if (!this.hasManualSourceHostBoundaryChanged()) {
      return;
    }
    if (this.sourceEditDialogController !== undefined) {
      this.closeManualSourceEditor();
      this.showToast($r('app.string.user_script_boundary_changed'));
    }
    if (this.activeSurface === 'install' && this.activeSurfaceVisible) {
      if (!this.isInstallCommitBusy()) {
        this.dismissActiveSurface(this.manualSourceInstallClaimToken);
        this.showToast($r('app.string.user_script_boundary_changed'));
      }
      return;
    }
    this.releasePendingImport();
    this.refreshManualSourceHostBoundaryIfIdle();
  }

  aboutToDisappear(): void {
    this.closeManualSourceEditor();
    this.releasePendingImport();
    if (this.activeSurface === 'install' && this.activeSurfaceVisible &&
      this.manualSourceInstallClaimToken.length > 0) {
      sharedUserScriptInstallSessionCoordinator.releaseManualSourceInstall(
        this.buildManualSourceEditOwner(),
        this.manualSourceInstallClaimToken
      );
    }
    sharedUserScriptInstallSessionCoordinator.unregisterManualSourceInstallHost(
      this.buildManualSourceEditOwner()
    );
    this.manualSourceInstallHostSessionId = '';
    UserScriptExternalImportRuntime.unsubscribe(this.externalImportListener);
    this.managementSession.setObserver(undefined);
  }

  build() {
    if (this.presentationMode === 'native_tab') {
      this.buildNativeTabSurface()
    } else {
      this.buildPageSurface()
    }
  }

  @Builder
  private buildPageSurface() {
    Column() {
      this.buildManagementContent()
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.storedPageBackgroundColor)
    .bindSheet($$this.activeSurfaceVisible, this.buildActiveSurface(), {
      preferType: SheetType.BOTTOM,
      height: this.resolvePhoneSheetHeight(),
      dragBar: true,
      showClose: false,
      radiusRenderStrategy: RenderStrategy.OFFSCREEN,
      onWillDismiss: (dismissDialogAction: DismissDialogAction): void => {
        if (!this.isInstallCommitBusy()) {
          dismissDialogAction.dismiss();
        }
      },
      onDisappear: this.buildSurfaceDisappearHandler()
    })
  }

  @Builder
  private buildNativeTabSurface() {
    Column() {
      this.buildManagementContent()
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.storedPageBackgroundColor)
    .bindSheet($$this.activeSurfaceVisible, this.buildActiveSurface(), this.buildNativeTabSheetOptions())
  }

  @Builder
  private buildManagementContent() {
    Row() {
      UserScriptsScreen({
        state: this.managementSnapshot.settings,
        showNotice: this.managementSnapshot.showNotice,
        valueRecovery: this.managementSnapshot.valueRecovery,
        showBackButton: this.presentationMode === 'page',
        showTitleBar: true,
        useTopSafeInset: this.presentationMode === 'page',
        desktopPresentation: this.settingsWorkspacePresentation,
        useCardLayout: this.presentationMode === 'native_tab',
        onAddFromUrl: () => {
          this.openManualUrlDialog();
        },
        onImportFromFile: () => {
          this.importManualFile();
        },
        onEditSource: () => {
          this.openManualSourceEditor();
        },
        onOpenGallerySource: (url: string) => {
          this.openManualGallerySource(url);
        },
        onToggleScript: (scriptId: string, enabled: boolean) => {
          this.managementSession.action(UserScriptManagementAction.toggleScript(scriptId, enabled));
        },
        onEditScript: (scriptId: string) => {
          this.openManualSourceEditor(scriptId);
        },
        onOpenScriptDetail: (scriptId: string) => {
          this.openScriptDetail(scriptId);
        },
        onUpdateScript: (scriptId: string) => {
          this.managementSession.action(UserScriptManagementAction.checkScriptUpdate(scriptId));
        },
        onExportScript: (scriptId: string) => {
          this.managementSession.action(UserScriptManagementAction.requestExportScript(scriptId));
        },
        onUpdateAllScripts: () => {
          this.managementSession.action(UserScriptManagementAction.checkAllUpdates());
        },
        onAutoUpdateChange: (enabled: boolean) => {
          this.managementSession.action(UserScriptManagementAction.setAutoUpdate(enabled));
        },
        onDeleteScript: (scriptId: string) => {
          this.managementSession.action(UserScriptManagementAction.requestDeleteScript(scriptId));
        },
        onDismissNotice: () => {
          this.managementSession.action(UserScriptManagementAction.dismissNotice());
        },
        onBack: () => {
          this.onRequestClose();
        }
      })
      .width('100%')
      .height('100%')
      .constraintSize({ maxWidth: this.resolveManagementContentMaxWidth() })
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
  }

  @Builder
  private buildActiveSurface() {
    if (this.activeSurface === 'riskConsent') {
      UserScriptRiskConsentSheet({
        state: this.managementSnapshot.riskConsent,
        layoutMode: this.presentationMode === 'native_tab' ? 'large_screen' : 'phone',
        onAccept: () => {
          this.managementSession.action(UserScriptManagementAction.acceptRiskConsent());
        },
        onDecline: () => {
          this.managementSession.action(UserScriptManagementAction.declineRiskConsent());
        }
      })
    } else if (this.activeSurface === 'updateCheck') {
      UserScriptUpdateSheet({
        results: this.managementSnapshot.updateResults,
        checking: this.managementSnapshot.updateChecking,
        updating: this.managementSnapshot.updateInstalling,
        layoutMode: this.presentationMode === 'native_tab' ? 'large_screen' : 'phone',
        onUpdateSelected: () => {
          this.managementSession.action(UserScriptManagementAction.installAvailableUpdates());
        },
        onClose: () => {
          this.managementSession.action(UserScriptManagementAction.sheetDismissed('updateCheck'));
        }
      })
    } else if (this.activeSurface === 'install') {
      ForEach([this.manualSourceInstallClaimToken], (token: string) => {
        UserScriptInstallSheetContent({
          entryMode: 'prepared_manual_install',
          dataScope: this.dataScope,
          privacyMode: this.privacyMode,
          manualSourceInstallOwner: this.buildManualSourceEditOwner(),
          manualSourceInstallToken: token,
          onRequestCloseWithAccess: (manualSourceInstallToken: string) => {
            this.dismissActiveSurface(manualSourceInstallToken);
          },
          onCommitSettled: () => {
            this.handleInstallCommitSettled();
          },
          onInstalled: () => {
            this.dismissActiveSurface(token);
            this.activateManagementSession();
            this.onSettingsChanged();
          }
        })
        .width('100%')
        .height('100%')
      }, (renderKey: string) => renderKey)
    } else {
      Column()
    }
  }

  private buildNativeTabSheetOptions(): SheetOptions {
    const installSurface = this.activeSurface === 'install';
    return applyDesktopDialogSheetChrome({
      preferType: SheetType.BOTTOM,
      height: SheetSize.FIT_CONTENT,
      dragBar: false,
      showClose: false,
      onWillDismiss: (dismissDialogAction: DismissDialogAction): void => {
        if (!this.isInstallCommitBusy()) {
          dismissDialogAction.dismiss();
        }
      },
      onDisappear: this.buildSurfaceDisappearHandler()
    }, this.resolveNativeTabDialogTier(), true, installSurface);
  }

  private resolveNativeTabDialogTier(): DesktopDialogTier {
    return this.activeSurface === 'install' ? 'l' : 'm';
  }

  private activateManagementSession(): void {
    this.managementSession.activate(new UserScriptManagementSurfaceFacts(
      true,
      {
        dataScope: this.dataScope,
        privacyMode: this.privacyMode,
        loggedIn: true
      }
    ));
  }

  private consumePendingExternalImport(): void {
    const owner = this.buildManualSourceEditOwner();
    if (!sharedUserScriptInstallSessionCoordinator.isActiveManualSourceInstallHost(owner)) {
      return;
    }
    const envelope = UserScriptExternalImportRuntime.consume();
    if (envelope === undefined) {
      return;
    }
    if (sharedUserScriptInstallSessionCoordinator.hasManualSourceInstallClaim()) {
      this.showToast($r('app.string.user_script_other_install_pending'));
      return;
    }
    if (envelope.status === 'failed') {
      this.showToast(envelope.errorMessage);
      return;
    }
    const token = sharedUserScriptInstallSessionCoordinator.adoptSourceImport(owner, envelope.importToken);
    if (token.length === 0) {
      sharedUserScriptInstallSessionCoordinator.releaseSourceImport(envelope.importToken);
      this.showToast($r('app.string.user_script_preview_unavailable'));
      return;
    }
    this.openInstallSurface(token);
  }

  private applyManagementTransition(transition: UserScriptManagementTransition): void {
    this.managementSnapshot = transition.snapshot;
    if (this.selectedScriptId.length > 0) {
      this.detailState = this.managementSession.detailSnapshot(this.selectedScriptId);
    }
    this.syncActiveSurface(transition.snapshot.activeSheet);
    transition.effects.forEach((effect: UserScriptManagementEffect): void => {
      this.handleManagementEffect(effect);
    });
  }

  private syncActiveSurface(surface: UserScriptManagementSheet): void {
    if (surface === 'none') {
      if (this.activeSurface !== 'install') {
        this.activeSurfaceVisible = false;
      }
      return;
    }
    this.activeSurface = surface;
    this.activeSurfaceVisible = true;
  }

  private handleManagementEffect(effect: UserScriptManagementEffect): void {
    if (effect.kind === 'exit') {
      this.onRequestClose();
      return;
    }
    if (effect.kind === 'message') {
      this.showToast(effect.message);
      return;
    }
    if (effect.kind === 'settings_changed') {
      this.onSettingsChanged();
      return;
    }
    if (effect.kind === 'confirm_delete_script') {
      this.confirmDeleteScript(effect.scriptId, effect.scriptName);
      return;
    }
    if (effect.kind === 'script_deleted' && effect.scriptId === this.selectedScriptId) {
      this.closeDetailDialog();
      return;
    }
    if (effect.kind === 'export_script' && effect.script !== undefined) {
      this.exportService.exportScript(this.getPickerContext(), effect.script, {
        dataScope: this.dataScope,
        privacyMode: this.privacyMode
      })
        .then((result) => {
          this.showToast(result.message);
        })
        .catch((_error: Error) => {
          this.showToast($r('app.string.user_script_export_failed'));
        });
    }
  }

  private openInstallSurface(manualSourceInstallToken: string): void {
    this.manualSourceInstallClaimToken = manualSourceInstallToken.trim();
    this.activeSurface = 'install';
    this.activeSurfaceVisible = true;
  }

  private openManualUrlDialog(): void {
    if (!this.ensureOptionalServiceAvailable()) {
      return;
    }
    this.manualUrlDraft = '';
    this.manualUrlDialogController.open();
  }

  private loadManualUrl(): void {
    const url = this.manualUrlDraft.trim();
    if (url.length <= 0) {
      this.showToast($r('app.string.user_script_enter_url'));
      return;
    }
    this.loadManualSource({ type: 'url', url: url });
  }

  private importManualFile(): void {
    if (!this.ensureOptionalServiceAvailable()) {
      return;
    }
    this.loadManualSource({ type: 'file', context: this.getPickerContext() });
  }

  private loadManualSource(request: UserScriptInstallSourceRequest): void {
    const owner = this.buildManualSourceEditOwner();
    const token = sharedUserScriptInstallSessionCoordinator.beginSourceImport(owner);
    if (token.length === 0) {
      this.showToast($r('app.string.user_script_busy_another_window_install'));
      return;
    }
    this.pendingImportToken = token;
    void sharedUserScriptInstallSessionCoordinator.loadSource(request, owner, token)
      .then((result: UserScriptInstallSourceResult) => {
        if (this.pendingImportToken !== token) {
          return;
        }
        if (sharedUserScriptInstallSessionCoordinator.isCurrentSourceImport(owner, token)) {
          if (result.status === 'loaded') {
            this.pendingImportToken = '';
            this.openInstallSurface(token);
            return;
          }
          if (result.status === 'failed') {
            this.showToast(result.errorMessage);
          }
        }
        this.releasePendingImport();
      })
      .catch((error: Error) => {
        if (this.pendingImportToken === token) {
          if (sharedUserScriptInstallSessionCoordinator.isCurrentSourceImport(owner, token)) {
            this.showToast(error.message.length > 0 ? error.message : $r('app.string.user_script_read_failed'));
          }
          this.releasePendingImport();
        }
      });
  }

  private releasePendingImport(): void {
    sharedUserScriptInstallSessionCoordinator.releaseSourceImport(this.pendingImportToken);
    this.pendingImportToken = '';
  }

  private openManualSourceEditor(scriptId: string = ''): void {
    if (!this.ensureOptionalServiceAvailable()) {
      return;
    }
    if (!this.refreshManualSourceHostBoundaryIfIdle()) {
      this.showToast($r('app.string.user_script_edit_boundary_stale'));
      return;
    }
    if (this.sourceEditDialogController !== undefined) {
      return;
    }
    const owner = this.buildManualSourceEditOwner();
    // New source returns to this host. An installed script owns its preview inside the editor.
    const editToken = scriptId.length > 0 ? '' : sharedUserScriptInstallSessionCoordinator.beginManualSourceEdit(owner);
    if (scriptId.length === 0 && editToken.length === 0) {
      this.showToast($r('app.string.user_script_busy_another_window_edit'));
      return;
    }
    if (this.presentationMode === 'native_tab') {
      this.openManualSourceEditDialog(owner, scriptId, editToken);
      return;
    }
    router.pushUrl({
      url: USER_SCRIPT_SOURCE_EDIT_ROUTE,
      params: {
        dataScope: owner.dataScope,
        privacyMode: owner.privacyMode,
        boundarySource: owner.boundarySource,
        manualSourceEditToken: editToken,
        scriptId: scriptId
      }
    }).catch((_error: Error) => {
      sharedUserScriptInstallSessionCoordinator.cancelManualSourceEdit(editToken);
      this.showToast($r('app.string.user_script_read_failed'));
    });
  }

  private openManualSourceEditDialog(owner: UserScriptManualSourceEditOwner, scriptId: string, editToken: string): void {
    const editor = new UserScriptEditorController();
    this.sourceEditDialogController = new CustomDialogController({
      alignment: DialogAlignment.Center,
      builder: UserScriptSourceEditDialog({
        editor: editor,
        owner: owner,
        scriptId: scriptId,
        editToken: editToken,
        canEdit: () => this.ensureOptionalServiceAvailable() && !this.hasManualSourceHostBoundaryChanged(),
        onClose: (saved: boolean): void => {
          this.closeManualSourceEditor();
          if (saved) {
            this.activateManagementSession();
            this.onSettingsChanged();
            this.showToast($r('app.string.user_script_edit_saved'));
          }
        }
      }),
      customStyle: false,
      backgroundColor: resolveCenteredDialogSurfaceColor(),
      backgroundBlurStyle: BlurStyle.NONE,
      cornerRadius: CENTERED_DIALOG_CORNER_RADIUS_VP,
      width: resolveCenteredDialogControllerWidth('xl'),
      autoCancel: true,
      onWillDismiss: (action: DismissDialogAction): void => {
        if (editor.back !== undefined) {
          editor.back();
        } else {
          this.sourceEditDialogController = undefined;
          action.dismiss();
        }
      }
    });
    this.sourceEditDialogController.open();
  }

  private closeManualSourceEditor(): void {
    const dialog = this.sourceEditDialogController;
    this.sourceEditDialogController = undefined;
    dialog?.close();
  }

  private resumeManualSourceEditIfNeeded(): void {
    if (this.manualSourceEditWindowId.length === 0) {
      return;
    }
    const owner = this.buildManualSourceEditOwner();
    const completedInstallToken = sharedUserScriptInstallSessionCoordinator.consumeManualSourceEditCompletion(owner);
    if (completedInstallToken.length > 0) {
      this.openInstallSurface(completedInstallToken);
      return;
    }
    const resumedInstallToken = sharedUserScriptInstallSessionCoordinator.resumeManualSourceInstall(owner);
    if (resumedInstallToken.length > 0) {
      this.openInstallSurface(resumedInstallToken);
    }
  }

  private buildManualSourceEditOwner(): UserScriptManualSourceEditOwner {
    return {
      windowId: this.manualSourceEditWindowId,
      surface: this.manualSourceEditSurface,
      dataScope: this.manualSourceEditDataScope,
      privacyMode: this.manualSourceEditPrivacyMode,
      boundarySource: this.manualSourceEditBoundarySource,
      hostSessionId: this.manualSourceInstallHostSessionId
    };
  }

  private refreshManualSourceHostBoundaryIfIdle(): boolean {
    if (this.manualSourceInstallHostSessionId.length === 0) {
      return false;
    }
    if (!this.hasManualSourceHostBoundaryChanged()) {
      return true;
    }
    if (this.activeSurface === 'install' && this.activeSurfaceVisible) {
      return false;
    }
    const currentOwner = this.buildManualSourceEditOwner();
    if (sharedUserScriptInstallSessionCoordinator.hasManualSourceWorkForHost(currentOwner)) {
      return false;
    }
    sharedUserScriptInstallSessionCoordinator.unregisterManualSourceInstallHost(currentOwner);
    this.manualSourceEditSurface = this.presentationMode;
    this.manualSourceEditDataScope = this.dataScope;
    this.manualSourceEditPrivacyMode = this.privacyMode;
    this.manualSourceEditBoundarySource = this.boundarySource;
    this.manualSourceInstallHostSessionId = sharedUserScriptInstallSessionCoordinator.registerManualSourceInstallHost(
      this.buildManualSourceEditOwner()
    );
    return this.manualSourceInstallHostSessionId.length > 0;
  }

  private hasManualSourceHostBoundaryChanged(): boolean {
    return this.manualSourceEditSurface !== this.presentationMode ||
      this.manualSourceEditDataScope !== this.dataScope ||
      this.manualSourceEditPrivacyMode !== this.privacyMode ||
      this.manualSourceEditBoundarySource !== this.boundarySource;
  }

  private openManualGallerySource(url: string): void {
    const targetUrl = url.trim();
    if (targetUrl.length <= 0) {
      return;
    }
    this.releasePendingImport();
    if (this.presentationMode === 'native_tab') {
      this.onRequestOpenGallerySource(targetUrl);
      return;
    }
    router.back({
      url: BROWSER_SHELL_ROUTE,
      params: requestOpenBrowserUrlWithRouteParams(targetUrl, 'current_tab', '', 'userscript_install')
    });
  }

  private dismissActiveSurface(manualSourceInstallToken: string = ''): void {
    if (this.activeSurface === 'install' &&
      manualSourceInstallToken.trim() !== this.manualSourceInstallClaimToken) {
      return;
    }
    if (this.isInstallCommitBusy()) {
      return;
    }
    const dismissedSurface = this.activeSurface;
    this.activeSurfaceVisible = false;
    this.activeSurface = 'none';
    if (dismissedSurface === 'install') {
      if (!sharedUserScriptInstallSessionCoordinator.releaseSourceImport(this.manualSourceInstallClaimToken)) {
        sharedUserScriptInstallSessionCoordinator.releaseManualSourceInstall(
          this.buildManualSourceEditOwner(),
          this.manualSourceInstallClaimToken
        );
      }
      this.manualSourceInstallClaimToken = '';
      this.refreshManualSourceHostBoundaryIfIdle();
      return;
    }
    if (dismissedSurface !== 'none') {
      this.managementSession.action(UserScriptManagementAction.sheetDismissed(dismissedSurface));
    }
  }

  private isInstallCommitBusy(): boolean {
    return this.activeSurface === 'install' &&
      sharedUserScriptInstallSessionCoordinator.isInstallCommitBusy(
        this.buildManualSourceEditOwner(), this.manualSourceInstallClaimToken
      );
  }

  private handleInstallCommitSettled(): void {
    if (this.hasManualSourceHostBoundaryChanged()) {
      this.handleManualSourceHostBoundaryChanged();
    }
  }

  private buildSurfaceDisappearHandler(): () => void {
    // An outgoing sheet may finish its transition after a new draft opens.
    const token = this.manualSourceInstallClaimToken;
    const surface = this.activeSurface;
    return (): void => {
      if (surface === this.activeSurface) {
        this.dismissActiveSurface(token);
      }
    };
  }

  private openScriptDetail(scriptId: string): void {
    const normalizedScriptId = scriptId.trim();
    if (normalizedScriptId.length <= 0) {
      return;
    }
    if (this.presentationMode === 'native_tab') {
      this.selectedScriptId = normalizedScriptId;
      this.detailState = this.managementSession.detailSnapshot(normalizedScriptId);
      this.openDetailDialog();
      return;
    }
    router.pushUrl({
      url: USER_SCRIPT_DETAIL_ROUTE,
      params: {
        scriptId: normalizedScriptId,
        dataScope: this.dataScope,
        privacyMode: this.privacyMode,
        boundarySource: this.boundarySource
      }
    }).catch((_error: Error) => {});
  }

  private resolveManagementContentMaxWidth(): number {
    if (this.presentationMode === 'native_tab' && !this.settingsWorkspacePresentation) {
      return 100000;
    }
    return 1120;
  }

  private openDetailDialog(): void {
    if (this.detailDialogOpen) {
      return;
    }
    this.detailDialogOpen = true;
    this.detailDialogController.open();
  }

  private closeDetailDialog(): void {
    this.selectedScriptId = '';
    if (!this.detailDialogOpen) {
      return;
    }
    this.detailDialogOpen = false;
    try {
      this.detailDialogController.close();
    } catch (_error) {
    }
  }

  private toggleSelectedScript(enabled: boolean): void {
    if (this.selectedScriptId.length > 0) {
      this.managementSession.action(UserScriptManagementAction.toggleScript(this.selectedScriptId, enabled));
    }
  }

  private requestSelectedScriptDelete(): void {
    if (this.selectedScriptId.length > 0) {
      this.managementSession.action(UserScriptManagementAction.requestDeleteScript(this.selectedScriptId));
    }
  }

  private confirmDeleteScript(scriptId: string, scriptName: string): void {
    showCenteredAlertDialog({
      title: $r('app.string.user_script_delete_dialog_title'),
      message: $r('app.string.user_script_delete_dialog_message', scriptName),
      autoCancel: true,
      primaryButton: {
        value: $r('app.string.user_script_action_cancel'),
        action: () => {}
      },
      secondaryButton: {
        value: $r('app.string.user_script_action_delete'),
        fontColor: $r('app.color.permission_blocked'),
        action: () => {
          this.managementSession.action(UserScriptManagementAction.deleteScript(scriptId));
        }
      }
    });
  }

  private resolvePhoneSheetHeight(): SheetSize {
    return SheetSize.LARGE;
  }

  private ensureOptionalServiceAvailable(): boolean {
    if (this.appServiceModeGateService.canUseOptionalService()) {
      return true;
    }
    this.onRequestClose();
    return false;
  }

  private showToast(message: ResourceStr): void {
    try {
      this.getUIContext().getPromptAction().showToast({
        message: message,
        duration: 1800
      });
    } catch (_error) {
    }
  }

  private getPickerContext(): common.UIAbilityContext {
    return this.getUIContext().getHostContext() as common.UIAbilityContext;
  }

}
