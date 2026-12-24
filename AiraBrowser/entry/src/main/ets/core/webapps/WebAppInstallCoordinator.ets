import { common } from '@kit.AbilityKit';
import { fileUri } from '@kit.CoreFileKit';
import { image } from '@kit.ImageKit';
import { AIRA_FEATURE_WEBAPP_INSTALL } from '../../common/constants/MembershipFeatureKeys';
import {
  WebAppInstallRepository,
  sharedWebAppInstallRepository
} from '../../data/webapps/WebAppInstallRepository';
import { MembershipFeature } from '../../features/membership/MembershipFeature';
import { EntitlementContext } from '../../services/membership/EntitlementService';
import {
  DesktopShortcutResult,
  DesktopShortcutService
} from '../../services/shortcuts/DesktopShortcutService';
import {
  WebAppInstallIconSelection,
  WebAppInstallIconSelectionService
} from '../../services/webapps/WebAppInstallIconSelectionService';
import {
  WebAppInstallDraft,
  WebAppInstallPolicyService
} from '../../services/webapps/WebAppInstallPolicyService';
import { sharedWebAppDesktopInstallSyncService } from '../../services/webapps/WebAppDesktopInstallSyncService';
import { BrowserRuntimeLifecyclePort } from '../../services/web/BrowserRuntimeLifecyclePort';
import { WebAppLaunchTarget } from '../../data/webapps/WebAppInstallModels';
import { parseWebAppLaunchAddress, resolveWebAppLaunchTarget } from './WebAppLaunchAddress';
import { FeatureGateCoordinator } from '../membership/FeatureGateCoordinator';

export interface WebAppInstallShellSnapshot {
  context: common.UIAbilityContext;
  entitlementContext: EntitlementContext;
  tabId: string;
  url: string;
  title: string;
  favicon?: image.PixelMap;
}

export interface WebAppInstallDialogSnapshot {
  title: string;
  url: string;
  initialUrl: string;
  urlValid: boolean;
  urlNotice: ResourceStr;
  iconUri: string;
  iconCustomized: boolean;
  iconProcessing: boolean;
}

export interface WebAppInstallUpdateTitleAction {
  type: 'update_title';
  title: string;
}

export interface WebAppInstallUpdateUrlAction {
  type: 'update_url';
  url: string;
}

export interface WebAppInstallSelectIconAction {
  type: 'select_icon';
}

export interface WebAppInstallRestoreDefaultIconAction {
  type: 'restore_default_icon';
}

export interface WebAppInstallDismissAction {
  type: 'dismiss';
}

export interface WebAppInstallConfirmAction {
  type: 'confirm';
}

export type WebAppInstallDialogAction =
  WebAppInstallUpdateTitleAction |
  WebAppInstallUpdateUrlAction |
  WebAppInstallSelectIconAction |
  WebAppInstallRestoreDefaultIconAction |
  WebAppInstallDismissAction |
  WebAppInstallConfirmAction;

export interface WebAppInstallShell {
  captureSnapshot: () => WebAppInstallShellSnapshot;
  publishDialogSnapshot: (snapshot: WebAppInstallDialogSnapshot) => void;
  openDialog: () => void;
  showToast: (message: ResourceStr) => void;
}

interface WebAppInstallSession {
  id: number;
  snapshot: WebAppInstallShellSnapshot;
  draft: WebAppInstallDraft;
  defaultIconPath: string;
  customIcon?: WebAppInstallIconSelection;
}

export class WebAppInstallCoordinator {
  private membershipFeature: MembershipFeature;
  private featureGateCoordinator: FeatureGateCoordinator;
  private runtimeLifecyclePort: BrowserRuntimeLifecyclePort;
  private shell: WebAppInstallShell;
  private policyService: WebAppInstallPolicyService;
  private shortcutService: DesktopShortcutService;
  private iconSelectionService: WebAppInstallIconSelectionService;
  private installRepository: WebAppInstallRepository;
  private session?: WebAppInstallSession;
  private sessionSequence: number = 0;
  private dialogSnapshot: WebAppInstallDialogSnapshot = {
    title: '',
    url: '',
    initialUrl: '',
    urlValid: false,
    urlNotice: '',
    iconUri: '',
    iconCustomized: false,
    iconProcessing: false
  };

  constructor(
    membershipFeature: MembershipFeature,
    featureGateCoordinator: FeatureGateCoordinator,
    runtimeLifecyclePort: BrowserRuntimeLifecyclePort,
    shell: WebAppInstallShell,
    policyService: WebAppInstallPolicyService = new WebAppInstallPolicyService(),
    shortcutService: DesktopShortcutService = new DesktopShortcutService(),
    iconSelectionService: WebAppInstallIconSelectionService = new WebAppInstallIconSelectionService(),
    installRepository: WebAppInstallRepository = sharedWebAppInstallRepository
  ) {
    this.membershipFeature = membershipFeature;
    this.featureGateCoordinator = featureGateCoordinator;
    this.runtimeLifecyclePort = runtimeLifecyclePort;
    this.shell = shell;
    this.policyService = policyService;
    this.shortcutService = shortcutService;
    this.iconSelectionService = iconSelectionService;
    this.installRepository = installRepository;
  }

  getDialogSnapshot(): WebAppInstallDialogSnapshot {
    return this.dialogSnapshot;
  }

  async begin(): Promise<void> {
    const requestId = this.sessionSequence + 1;
    this.sessionSequence = requestId;
    const previousSession = this.session;
    this.session = undefined;
    await this.iconSelectionService.discard(previousSession?.customIcon);
    await sharedWebAppDesktopInstallSyncService.sync();
    const currentUsage = (await this.installRepository.getAll()).length;
    const accessSnapshot = this.shell.captureSnapshot();
    const entitlementContext: EntitlementContext = {
      dataScope: accessSnapshot.entitlementContext.dataScope,
      privacyMode: accessSnapshot.entitlementContext.privacyMode,
      loggedIn: accessSnapshot.entitlementContext.loggedIn,
      currentUsage: currentUsage
    };
    if (!await this.featureGateCoordinator.ensureAccess(AIRA_FEATURE_WEBAPP_INSTALL, entitlementContext) ||
      requestId !== this.sessionSequence) {
      return;
    }
    const snapshot = this.shell.captureSnapshot();
    const currentUrl = snapshot.url.trim();
    if (currentUrl.length === 0) {
      this.shell.showToast($r('app.string.settings_web_app_install_no_url'));
      return;
    }
    const currentTitle = snapshot.title.trim().length > 0 ? snapshot.title.trim() : currentUrl;
    const draftPromise = this.buildDraft(snapshot, currentUrl, currentTitle);
    const defaultIconPromise = this.prepareDefaultIcon(snapshot, currentUrl);
    const draft = await draftPromise;
    const defaultIconPath = await defaultIconPromise;
    if (requestId !== this.sessionSequence) {
      return;
    }
    const session: WebAppInstallSession = {
      id: requestId,
      snapshot: snapshot,
      draft: draft,
      defaultIconPath: defaultIconPath
    };
    this.session = session;
    const initialUrl = draft.launchUrl.trim() || currentUrl;
    this.publishForm(session, draft.defaultTitle.trim() || currentTitle, initialUrl, false);
    this.shell.openDialog();
  }

  handleDialogAction(action: WebAppInstallDialogAction): void {
    switch (action.type) {
      case 'update_title':
        this.updateText(action.title, this.dialogSnapshot.url);
        return;
      case 'update_url':
        this.updateText(this.dialogSnapshot.title, action.url);
        return;
      case 'select_icon':
        void this.selectCustomIcon();
        return;
      case 'restore_default_icon':
        this.restoreDefaultIcon();
        return;
      case 'dismiss':
        void this.handleDialogDismissed();
        return;
      case 'confirm':
        this.confirm();
        return;
    }
  }

  async handleDialogDismissed(): Promise<void> {
    const session = this.session;
    if (session === undefined) {
      return;
    }
    this.session = undefined;
    this.sessionSequence += 1;
    if (this.dialogSnapshot.iconProcessing) {
      this.publishIconSnapshot(session, false);
    }
    await this.iconSelectionService.discard(session.customIcon);
  }

  private updateText(title: string, url: string): void {
    const snapshot = this.dialogSnapshot;
    if (this.session === undefined || (title === snapshot.title && url === snapshot.url)) {
      return;
    }
    this.publishForm(this.session, title, url, snapshot.iconProcessing);
  }

  private async selectCustomIcon(): Promise<void> {
    const session = this.session;
    if (session === undefined || this.dialogSnapshot.iconProcessing) {
      return;
    }
    this.publishIconSnapshot(session, true);
    try {
      const selection = await this.iconSelectionService.pickAndPrepare(session.snapshot.context);
      if (this.session?.id !== session.id) {
        await this.iconSelectionService.discard(selection);
        return;
      }
      if (selection === undefined) {
        this.publishIconSnapshot(session, false);
        return;
      }
      const previousSelection = session.customIcon;
      session.customIcon = selection;
      this.publishIconSnapshot(session, false);
      await this.iconSelectionService.discard(previousSelection);
    } catch (error) {
      if (this.session?.id !== session.id) {
        return;
      }
      this.publishIconSnapshot(session, false);
      this.shell.showToast(this.resolveIconErrorMessage(error));
    }
  }

  private restoreDefaultIcon(): void {
    const session = this.session;
    if (session === undefined || this.dialogSnapshot.iconProcessing || session.customIcon === undefined) {
      return;
    }
    const previousSelection = session.customIcon;
    session.customIcon = undefined;
    this.publishIconSnapshot(session, false);
    void this.iconSelectionService.discard(previousSelection);
  }

  private confirm(): void {
    const session = this.session;
    if (session === undefined) {
      this.shell.showToast($r('app.string.settings_web_app_install_stale'));
      return;
    }
    if (this.dialogSnapshot.iconProcessing) {
      this.shell.showToast($r('app.string.settings_web_app_install_icon_busy'));
      return;
    }
    const address = parseWebAppLaunchAddress(this.dialogSnapshot.url);
    if (address === undefined) {
      this.shell.showToast($r('app.string.settings_web_app_url_invalid'));
      return;
    }
    const target = resolveWebAppLaunchTarget(session.draft, address);
    this.session = undefined;
    this.sessionSequence += 1;
    void this.confirmDetachedSession(session, this.dialogSnapshot.title, target);
  }

  private async confirmDetachedSession(
    session: WebAppInstallSession,
    title: string,
    target: WebAppLaunchTarget
  ): Promise<void> {
    const launchUrl = target.launchUrl;
    const label = title.trim().length > 0 ? title.trim() : launchUrl;
    const context = session.snapshot.context;
    this.shell.showToast($r('app.string.settings_web_app_install_opening'));
    try {
      const result: DesktopShortcutResult = await this.shortcutService.addWebPageShortcut(context, {
        url: launchUrl,
        title: label,
        bundleName: context.abilityInfo.bundleName,
        moduleName: context.abilityInfo.moduleName,
        abilityName: context.abilityInfo.name,
        favicon: session.snapshot.favicon,
        preparedIconPath: session.defaultIconPath,
        customIconPath: session.customIcon?.filePath,
        origin: target.origin,
        scope: target.scope,
        manifestUrl: target.manifestUrl,
        themeColor: target.themeColor,
        backgroundColor: target.backgroundColor,
        display: target.display,
        currentUrl: launchUrl
      });
      if (result.ok) {
        try {
          await this.membershipFeature.recordUsage(AIRA_FEATURE_WEBAPP_INSTALL);
        } catch (_error) {
        }
      }
      this.shell.showToast(result.message);
    } catch (_error) {
      this.shell.showToast($r('app.string.settings_web_app_install_failed'));
    } finally {
      await this.iconSelectionService.discard(session.customIcon);
    }
  }

  private async buildDraft(
    snapshot: WebAppInstallShellSnapshot,
    currentUrl: string,
    currentTitle: string
  ): Promise<WebAppInstallDraft> {
    try {
      return await this.policyService.buildDraftForCurrentPageFromLifecyclePort(
        this.runtimeLifecyclePort,
        snapshot.tabId,
        currentUrl,
        currentTitle
      );
    } catch (_error) {
      return this.policyService.buildDefaultDraft(currentUrl, currentTitle);
    }
  }

  private async prepareDefaultIcon(snapshot: WebAppInstallShellSnapshot, currentUrl: string): Promise<string> {
    try {
      return await this.shortcutService.prepareWebPageShortcutIcon(snapshot.context, {
        url: currentUrl,
        favicon: snapshot.favicon
      });
    } catch (_error) {
      return '';
    }
  }

  private publishIconSnapshot(session: WebAppInstallSession, iconProcessing: boolean): void {
    this.publishForm(session, this.dialogSnapshot.title, this.dialogSnapshot.url, iconProcessing);
  }

  private publishForm(session: WebAppInstallSession, title: string, url: string, iconProcessing: boolean): void {
    const initialUrl = session.draft.launchUrl.trim() || session.snapshot.url.trim();
    const address = parseWebAppLaunchAddress(url);
    let notice: ResourceStr = '';
    if (address === undefined) {
      notice = $r('app.string.settings_web_app_url_invalid');
    } else if (url !== initialUrl && address.origin !== parseWebAppLaunchAddress(initialUrl)?.origin) {
      notice = $r('app.string.settings_web_app_url_site', address.origin);
    }
    this.dialogSnapshot = {
      title: title,
      url: url,
      initialUrl: initialUrl,
      urlValid: address !== undefined,
      urlNotice: notice,
      iconUri: session.customIcon?.previewUri ?? this.toPreviewUri(session.defaultIconPath),
      iconCustomized: session.customIcon !== undefined,
      iconProcessing: iconProcessing
    };
    this.shell.publishDialogSnapshot(this.dialogSnapshot);
  }

  private toPreviewUri(path: string): string {
    const normalized = path.trim();
    if (normalized.length === 0 || normalized.startsWith('file://')) {
      return normalized;
    }
    return fileUri.getUriFromPath(normalized);
  }

  private resolveIconErrorMessage(error: Object | undefined): ResourceStr {
    if (error instanceof Error && error.message.trim().length > 0) {
      return error.message.trim();
    }
    return $r('app.string.settings_web_app_install_icon_invalid');
  }
}
