import { hasAppResourceText } from '../../../core/resources/AppResourceText';
import {
  ExternalNavigationAppOpenPolicy,
  SitePermissionKind,
  SitePermissionRule
} from '../../../common/models/BrowserModels';
import {
  CENTERED_DIALOG_CORNER_RADIUS_VP,
  resolveCenteredDialogControllerWidth,
  resolveCenteredDialogSurfaceColor,
  showCenteredAlertDialog
} from '../common/CenteredDialogSurface';
import { WebAppUrlEditDialog } from '../webapps/WebAppAddressEditor';
import {
  BrowserBoundaryRouteState,
  isPrivateBoundaryRoute
} from '../../../common/utils/RouteParamUtils';
import {
  SettingsNavigationDetailKind
} from '../../../core/settings/SettingsDestinationNavigationOwner';
import {
  SiteCustomizationManagementCoordinator,
  SiteCustomizationPermissionOptionState,
  SiteJavaScriptPolicy
} from '../../../core/sitecustomization/SiteCustomizationManagementCoordinator';
import {
  WebAppSettingsSessionAction,
  WebAppSettingsSessionActionResult,
  WebAppSettingsSessionCoordinator,
  WebAppSettingsSessionEntry,
  WebAppSettingsSessionEntryKind,
  WebAppSettingsSessionSnapshot
} from '../../../core/webapps/WebAppSettingsSessionCoordinator';
import { AppServiceModeGateService } from '../../../services/settings/AppServiceModeGateService';
import { BrowserDesktopSiteMode } from '../../../services/web/BrowserUserAgentService';
import {
  sharedBrowserSitePrivacyRuleRepository,
  sharedBrowserUserAgentSettingsRepository,
  sharedPreferencesRepository,
  sharedSitePolicyService,
  sharedSavedSiteSettingRepository
} from '../../bootstrap/BrowserAppRuntime';
import { sharedWebAppInstallRepository } from '../../../data/webapps/WebAppInstallRepository';
import { WebAppDetailSettingsScreen } from './WebAppDetailSettingsScreen';
import { WebAppSettingsScreen } from './WebAppSettingsScreen';
import { SettingsHdsScaffold } from './SettingsHdsScaffold';
import { HdsImmersiveMaterialSurface } from '../common/HdsImmersiveMaterialSurface';
import { isHdsMaterialAvailable } from '../common/HdsImmersiveMaterialTokens';
import {
  SettingsGroupCard,
  SettingsGroupDivider,
  SettingsPresentationScrollBody,
  SettingsSection
} from './SettingsLayout';
import { SettingsOptionRow } from './SettingsRows';

export type SettingsWebAppsPanelMode = 'compact' | 'twoPane';

@Component
export struct SettingsWebAppsDetailPanel {
  private sessionCoordinator: WebAppSettingsSessionCoordinator = new WebAppSettingsSessionCoordinator(
    sharedWebAppInstallRepository,
    new SiteCustomizationManagementCoordinator(
      sharedPreferencesRepository,
      sharedBrowserUserAgentSettingsRepository,
      sharedBrowserSitePrivacyRuleRepository,
      sharedSitePolicyService,
      sharedSavedSiteSettingRepository
    ),
    new AppServiceModeGateService(sharedPreferencesRepository)
  );
  private observerKey: string = '';
  @Prop panelMode: SettingsWebAppsPanelMode = 'twoPane';
  @Prop desktopPresentation: boolean = false;
  @Prop @Watch('activateEntry') refreshRevision: number = 0;
  @Prop @Watch('activateEntry') detailKind: SettingsNavigationDetailKind = 'web_apps_root';
  @Prop @Watch('activateEntry') shortcutId: string = '';
  @Prop @Watch('activateEntry') host: string = '';
  @Prop @Watch('activateEntry') origin: string = '';
  @Prop @Watch('activateEntry') permissionKind: SitePermissionKind = 'camera';
  @Prop @Watch('activateEntry') dataScope: string = '';
  @Prop @Watch('activateEntry') privacyMode: string = '';
  @Prop @Watch('activateEntry') boundarySource: string = '';
  @Prop pageBackground: ResourceColor = '';
  @Prop surfaceBackground: ResourceColor = '';
  @Prop headerButtonBackground: ResourceColor = '';
  @Prop accentColor: ResourceColor = '';
  @Prop dividerColor: ResourceColor = '';
  @Prop pressedBackground: ResourceColor = '';
  @Prop primaryTextColor: ResourceColor = '';
  @Prop secondaryTextColor: ResourceColor = '';
  onBack?: () => void;
  onOpenWebAppDetail?: (shortcutId: string) => void;
  onOpenPermission?: (host: string, origin: string, kind: SitePermissionKind) => void;
  onOpenDesktopSite?: (host: string, origin: string) => void;
  onSettingsChanged?: () => void;
  @State private sessionSnapshot: WebAppSettingsSessionSnapshot = this.sessionCoordinator.snapshot();
  @State private sessionReady: boolean = false;

  private urlDialog: CustomDialogController = new CustomDialogController({
    alignment: DialogAlignment.Center,
    builder: WebAppUrlEditDialog({
      shortcutId: this.sessionSnapshot.detailState.shortcutId,
      initialUrl: this.sessionSnapshot.detailState.launchUrl,
      onSave: (id: string, initial: string, url: string) => this.saveLaunchUrl(id, initial, url)
    }),
    customStyle: false,
    backgroundColor: resolveCenteredDialogSurfaceColor(),
    backgroundBlurStyle: BlurStyle.NONE,
    cornerRadius: CENTERED_DIALOG_CORNER_RADIUS_VP,
    width: resolveCenteredDialogControllerWidth('s'),
    autoCancel: true,
    onWillDismiss: (action: DismissDialogAction) => {
      if (!this.sessionSnapshot.operationBusy) {
        action.dismiss();
      }
    }
  });

  aboutToAppear(): void {
    this.bindSession();
    this.activateEntry();
  }

  aboutToDisappear(): void {
    this.urlDialog.close();
    this.unbindSession();
    this.sessionCoordinator.dispose();
  }

  build() {
    Column() {
      if (this.sessionReady) {
        this.buildEntryPage()
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.pageBackground)
    .clip(true)
  }

  @Builder
  private buildEntryPage() {
    Column() {
      if (this.sessionSnapshot.status === 'error' || this.sessionSnapshot.entryKind === 'invalid') {
        this.buildErrorPanel()
      } else if (this.sessionSnapshot.entryKind === 'web_apps_root') {
        this.buildWebAppsRoot()
      } else if (this.sessionSnapshot.entryKind === 'web_app_detail') {
        this.buildWebAppDetail()
      } else if (this.sessionSnapshot.entryKind === 'site_permission') {
        this.buildPermissionPanel()
      } else if (this.sessionSnapshot.entryKind === 'desktop_site') {
        this.buildDesktopSitePanel()
      } else {
        this.buildErrorPanel()
      }
    }
    .width('100%')
    .height('100%')
  }

  @Builder
  private buildWebAppsRoot() {
    WebAppSettingsScreen({
      state: this.sessionSnapshot.listState,
      dataScope: this.dataScope,
      privacyMode: this.privacyMode,
      presentationMode: this.panelMode === 'compact' ? 'standalone' : 'embedded',
      desktopPresentation: this.desktopPresentation,
      onBack: () => {
        this.onBack?.();
      },
      onOpenItem: (shortcutId: string) => {
        this.onOpenWebAppDetail?.(shortcutId);
      }
    })
  }

  @Builder
  private buildWebAppDetail() {
    WebAppDetailSettingsScreen({
      state: this.sessionSnapshot.detailState,
      siteState: this.sessionSnapshot.siteState,
      siteRenderVersion: this.sessionSnapshot.siteRenderVersion,
      dataScope: this.dataScope,
      privacyMode: this.privacyMode,
      presentationMode: this.panelMode === 'compact' ? 'standalone' : 'embedded',
      desktopPresentation: this.desktopPresentation,
      onBack: () => {
        this.onBack?.();
      },
      canEditUrl: this.sessionSnapshot.status === 'ready' && !this.sessionSnapshot.operationBusy,
      onEditUrl: (): void => { this.urlDialog.open(); },
      onDefaultFullscreenChange: (enabled: boolean) => {
        this.runEnabledAction('set_default_fullscreen', enabled);
      },
      onToggleForceDarkDisabled: (disabled: boolean) => {
        this.runEnabledAction('set_force_dark_disabled', disabled);
      },
      onTogglePrivateSite: (enabled: boolean) => {
        this.runEnabledAction('set_private_site', enabled);
      },
      onTogglePrivateSitePreserveCookies: (enabled: boolean) => {
        this.runEnabledAction('set_preserve_cookies', enabled);
      },
      onOpenPermission: (kind: string) => {
        const action = new WebAppSettingsSessionAction('open_permission');
        action.permissionKind = kind as SitePermissionKind;
        this.runAction(action);
      },
      onOpenDesktopSite: () => {
        this.runAction(new WebAppSettingsSessionAction('open_desktop_site'));
      },
      onSelectJavaScriptPolicy: (policy: SiteJavaScriptPolicy) => {
        const action = new WebAppSettingsSessionAction('set_javascript');
        action.javaScriptPolicy = policy;
        this.runAction(action);
      },
      onToggleExternalNavigation: (policy: string, followDefault: boolean) => {
        const action = new WebAppSettingsSessionAction('set_external_navigation');
        action.externalNavigationPolicy = policy as ExternalNavigationAppOpenPolicy;
        action.followDefault = followDefault;
        this.runAction(action);
      },
      onResetSite: () => {
        this.confirmResetSite();
      }
    })
  }

  @Builder
  private buildPermissionPanel() {
    Column() {
      if (!this.desktopPresentation) {
        this.buildEmbeddedBackHeader(this.sessionSnapshot.permissionTitle)
      }
      this.buildPermissionContent()
    }
    .width('100%')
    .height('100%')
  }

  @Builder
  private buildPermissionContent() {
    SettingsPresentationScrollBody({
      desktopPresentation: this.desktopPresentation,
      topPadding: 0,
      bottomPadding: 22
    }) {
      SettingsSection({ title: $r('app.string.settings_web_apps_permissions'), secondaryTextColor: this.secondaryTextColor }) {
        SettingsGroupCard({
          surfaceColor: this.surfaceBackground,
          desktopPresentation: this.desktopPresentation
        }) {
          ForEach(
            this.sessionSnapshot.permissionGroup.options,
            (option: SiteCustomizationPermissionOptionState, index: number) => {
              SettingsOptionRow({
                title: option.label,
                desktopPresentation: this.desktopPresentation,
                rowPosition: this.resolveRowPosition(index, this.sessionSnapshot.permissionGroup.options.length),
                isSelected: option.value === this.sessionSnapshot.permissionGroup.selectedRule,
                isEnabled: !this.sessionSnapshot.operationBusy,
                primaryTextColor: this.primaryTextColor,
                secondaryTextColor: this.secondaryTextColor,
                pressedBackgroundColor: this.pressedBackground,
                selectedIndicatorColor: this.accentColor,
                radioGroup: `settings-web-app-${this.permissionKind}`,
                radioValue: option.value,
                onAction: (): void => {
                  this.selectPermissionRule(option.value);
                }
              })
              if (index < this.sessionSnapshot.permissionGroup.options.length - 1) {
                SettingsGroupDivider({ dividerColor: this.dividerColor })
              }
            },
            (option: SiteCustomizationPermissionOptionState) => option.value
          )
        }
      }
    }
  }

  @Builder
  private buildDesktopSitePanel() {
    Column() {
      if (!this.desktopPresentation) {
        this.buildEmbeddedBackHeader($r('app.string.site_version_preset_title'))
      }
      this.buildDesktopSiteContent()
    }
    .width('100%')
    .height('100%')
  }

  @Builder
  private buildDesktopSiteContent() {
    SettingsPresentationScrollBody({
      desktopPresentation: this.desktopPresentation,
      topPadding: 0,
      bottomPadding: 22
    }) {
      SettingsSection({ title: $r('app.string.settings_site_customization_current_site'), secondaryTextColor: this.secondaryTextColor }) {
        SettingsGroupCard({
          surfaceColor: this.surfaceBackground,
          desktopPresentation: this.desktopPresentation
        }) {
          this.buildDesktopModeRow($r('app.string.settings_site_customization_follow_global'), 'default', 'first')
          SettingsGroupDivider({ dividerColor: this.dividerColor })
          this.buildDesktopModeRow($r('app.string.site_version_mode_mobile'), 'mobile', 'middle')
          SettingsGroupDivider({ dividerColor: this.dividerColor })
          this.buildDesktopModeRow($r('app.string.site_version_mode_desktop'), 'desktop', 'last')
        }
      }
    }
  }

  @Builder
  private buildDesktopModeRow(
    title: ResourceStr,
    mode: BrowserDesktopSiteMode,
    rowPosition: 'single' | 'first' | 'middle' | 'last'
  ) {
    SettingsOptionRow({
      title: title,
      desktopPresentation: this.desktopPresentation,
      rowPosition: rowPosition,
      isSelected: this.sessionSnapshot.desktopSiteMode === mode,
      isEnabled: !this.sessionSnapshot.operationBusy,
      primaryTextColor: this.primaryTextColor,
      secondaryTextColor: this.secondaryTextColor,
      pressedBackgroundColor: this.pressedBackground,
      selectedIndicatorColor: this.accentColor,
      radioGroup: 'settings-web-app-desktop-mode',
      radioValue: mode,
      onAction: (): void => {
        const action = new WebAppSettingsSessionAction('select_desktop_site');
        action.desktopSiteMode = mode;
        this.runAction(action);
      }
    })
  }

  @Builder
  private buildErrorPanel() {
    if (this.panelMode === 'compact') {
      SettingsHdsScaffold({
        title: $r('app.string.settings_web_apps'),
        backIconKind: 'back',
        pageBackground: this.pageBackground,
        headerButtonBackground: this.headerButtonBackground,
        primaryTextColor: this.primaryTextColor,
        dividerColor: this.dividerColor,
        showPrivateIndicator: isPrivateBoundaryRoute(this.dataScope, this.privacyMode),
        onBack: () => {
          this.onBack?.();
        }
      }) {
        this.buildErrorContent()
      }
    } else if (this.desktopPresentation) {
      this.buildErrorContent()
    } else {
      Column() {
        this.buildEmbeddedBackHeader($r('app.string.settings_web_apps'))
        this.buildErrorContent()
      }
      .width('100%')
      .height('100%')
    }
  }

  @Builder
  private buildErrorContent() {
    Column({ space: 10 }) {
      SymbolGlyph($r('sys.symbol.exclamationmark_circle'))
        .fontSize(30)
        .fontColor([this.secondaryTextColor])
      Text(this.resolveErrorMessage())
        .fontSize(15)
        .fontColor(this.primaryTextColor)
        .textAlign(TextAlign.Center)
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
    .padding({ left: 24, right: 24 })
  }

  @Builder
  private buildEmbeddedBackHeader(title: ResourceStr) {
    Row({ space: 10 }) {
      Stack({ alignContent: Alignment.Center }) {
        if (isHdsMaterialAvailable()) {
          HdsImmersiveMaterialSurface({
            plateWidth: 36,
            plateHeight: 36,
            plateRadius: 18
          })
        }
        Button() {
          SymbolGlyph($r('sys.symbol.chevron_left'))
            .fontSize(18)
            .fontWeight(FontWeight.Bold)
            .fontColor([this.secondaryTextColor])
        }
        .width(36)
        .height(36)
        .type(ButtonType.Circle)
        // The material paints the surface; the opaque fill would hide it.
        .backgroundColor(isHdsMaterialAvailable() ?
          $r('sys.color.ohos_id_color_background_transparent') : this.headerButtonBackground)
        .stateEffect(true)
        .onClick(() => {
          this.onBack?.();
        })
      }
      .width(36)
      .height(36)
      .borderRadius(18)

      Text(title)
        .fontSize(20)
        .fontWeight(FontWeight.Bold)
        .fontColor(this.primaryTextColor)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .layoutWeight(1)
    }
    .width('100%')
    .height(56)
    .padding({ left: 4, right: 4 })
    .alignItems(VerticalAlign.Center)
  }

  private bindSession(): void {
    if (this.observerKey.length > 0) {
      return;
    }
    this.observerKey = this.sessionCoordinator.observe((snapshot: WebAppSettingsSessionSnapshot): void => {
      this.sessionSnapshot = snapshot;
    });
    this.sessionSnapshot = this.sessionCoordinator.snapshot();
  }

  private unbindSession(): void {
    if (this.observerKey.length <= 0) {
      return;
    }
    this.sessionCoordinator.unobserve(this.observerKey);
    this.observerKey = '';
  }

  private activateEntry(): void {
    this.sessionCoordinator.activate(new WebAppSettingsSessionEntry(
      this.resolveEntryKind(),
      this.shortcutId,
      this.host,
      this.origin,
      this.permissionKind,
      this.buildBoundaryState()
    ));
    this.sessionReady = true;
  }

  private resolveEntryKind(): WebAppSettingsSessionEntryKind {
    if (this.detailKind === 'web_apps_root' || this.detailKind === 'web_app_detail' ||
      this.detailKind === 'site_permission' || this.detailKind === 'desktop_site') {
      return this.detailKind;
    }
    return 'invalid';
  }

  private async saveLaunchUrl(id: string, initial: string, url: string): Promise<boolean> {
    const action = new WebAppSettingsSessionAction('set_launch_url');
    action.shortcutId = id;
    action.expectedLaunchUrl = initial;
    action.launchUrl = url;
    const result = await this.sessionCoordinator.action(action);
    this.handleActionResult(result);
    return result.changed;
  }

  private runEnabledAction(
    kind: 'set_default_fullscreen' |
      'set_private_site' | 'set_preserve_cookies' | 'set_force_dark_disabled',
    enabled: boolean
  ): void {
    const action = new WebAppSettingsSessionAction(kind);
    action.enabled = enabled;
    this.runAction(action);
  }

  private selectPermissionRule(rule: SitePermissionRule): void {
    const action = new WebAppSettingsSessionAction('select_permission');
    action.permissionRule = rule;
    this.runAction(action);
  }

  private runAction(action: WebAppSettingsSessionAction): void {
    this.sessionCoordinator.action(action)
      .then((result: WebAppSettingsSessionActionResult): void => {
        this.handleActionResult(result);
      })
      .catch((_error: Error): void => {
      });
  }

  private handleActionResult(result: WebAppSettingsSessionActionResult): void {
    if (result.changed) {
      this.onSettingsChanged?.();
    }
    if (result.navigationKind === 'permission') {
      this.onOpenPermission?.(result.host, result.origin, result.permissionKind);
      return;
    }
    if (result.navigationKind === 'desktop_site') {
      this.onOpenDesktopSite?.(result.host, result.origin);
      return;
    }
    if (result.shouldNavigateBack) {
      this.onBack?.();
    }
  }

  private confirmResetSite(): void {
    if (this.sessionSnapshot.operationBusy || !this.sessionSnapshot.detailState.canOpenSiteSettings) {
      return;
    }
    showCenteredAlertDialog({
      title: $r('app.string.settings_web_apps_reset_title'),
      message: $r('app.string.settings_web_apps_reset_message'),
      autoCancel: true,
      primaryButton: {
        value: $r('app.string.settings_web_app_install_cancel'),
        action: () => {
        }
      },
      secondaryButton: {
        value: $r('app.string.settings_site_customization_reset_confirm'),
        fontColor: $r('app.color.permission_blocked'),
        action: () => {
          this.runAction(new WebAppSettingsSessionAction('reset_site'));
        }
      }
    });
  }

  private resolveErrorMessage(): ResourceStr {
    return hasAppResourceText(this.sessionSnapshot.errorMessage)
      ? this.sessionSnapshot.errorMessage
      : $r('app.string.settings_web_apps_open_failed');
  }

  private buildBoundaryState(): BrowserBoundaryRouteState {
    return {
      dataScope: this.dataScope,
      privacyMode: this.privacyMode,
      boundarySource: this.boundarySource
    };
  }

  private resolveRowPosition(index: number, total: number): 'single' | 'first' | 'middle' | 'last' {
    if (total <= 1) {
      return 'single';
    }
    if (index === 0) {
      return 'first';
    }
    if (index === total - 1) {
      return 'last';
    }
    return 'middle';
  }
}
