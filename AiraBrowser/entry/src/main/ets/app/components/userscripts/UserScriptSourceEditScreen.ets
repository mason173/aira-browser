import { DEFAULT_THEME_PALETTE } from '../../../features/theme/palettes/DefaultThemePalette';
import { ManagementHdsMenuAction, ManagementHdsScaffold } from '../common/ManagementHdsScaffold';
import {
  BROWSER_THEME_STORAGE_ACCENT_KEY,
  BROWSER_THEME_STORAGE_DIVIDER_KEY,
  BROWSER_THEME_STORAGE_PAGE_BACKGROUND_KEY,
  BROWSER_THEME_STORAGE_SURFACE_BACKGROUND_KEY,
  BROWSER_THEME_STORAGE_TEXT_PRIMARY_KEY
} from '../../../core/theme/BrowserThemeStorageKeys';
import { UserScriptCodeDocument } from '../../../core/userscripts/UserScriptCodeDocument';
import { UserScriptManualSourceEditOwner } from '../../../core/userscripts/UserScriptInstallSessionCoordinator';
import { sharedUserScriptInstallSessionCoordinator as session } from '../../bootstrap/BrowserAppRuntime';
import { BrowserLargeScreenModalHeader } from '../browser/BrowserLargeScreenModalHeader';
import { BrowserSheetActionButton } from '../browser/BrowserModalBottomSheet';
import { CENTERED_DIALOG_HORIZONTAL_PADDING_VP, showCenteredAlertDialog } from '../common/CenteredDialogSurface';
import { UserScriptCodeEditor } from './UserScriptCodeEditor';
import { UserScriptInstallSheetContent } from './UserScriptInstallSheetContent';

export class UserScriptEditorController {
  back?: () => void;
}

@Component
export struct UserScriptSourceEditScreen {
  @StorageProp(BROWSER_THEME_STORAGE_ACCENT_KEY) private storedAccentColor: string = '#0A59F7';
  @StorageProp(BROWSER_THEME_STORAGE_DIVIDER_KEY) private storedDividerColor: string = '#E3E8EF';
  @StorageProp(BROWSER_THEME_STORAGE_PAGE_BACKGROUND_KEY) private storedPageBackgroundColor: string = DEFAULT_THEME_PALETTE.light.pageBackground;
  @StorageProp(BROWSER_THEME_STORAGE_SURFACE_BACKGROUND_KEY) private storedSurfaceBackgroundColor: string = '#FFFFFF';
  @StorageProp(BROWSER_THEME_STORAGE_TEXT_PRIMARY_KEY) private storedPrimaryTextColor: string = '#111318';
  editor: UserScriptEditorController = new UserScriptEditorController();
  owner: UserScriptManualSourceEditOwner = {
    windowId: '', surface: 'page', dataScope: '', privacyMode: '', boundarySource: '', hostSessionId: ''
  };
  scriptId: string = '';
  editToken: string = '';
  canEdit: () => boolean = () => true;
  onClose: (saved: boolean) => void = (_saved: boolean) => {};
  private document: UserScriptCodeDocument = new UserScriptCodeDocument();
  @State private previewing: boolean = false;
  @State private dirty: boolean = false;

  aboutToAppear(): void {
    if (this.scriptId.length > 0) {
      // The details page can also be opened directly, without a management page underneath.
      this.owner.hostSessionId = session.registerManualSourceInstallHost(this.owner);
      this.editToken = session.beginManualSourceEdit(this.owner, this.scriptId);
    }
    if (this.editToken.length === 0) {
      this.showError($r('app.string.user_script_busy_another_window_edit'));
      this.onClose(false);
      return;
    }
    this.document = new UserScriptCodeDocument(session.getManualSourceEditSource(this.editToken));
    this.editor.back = () => this.requestBack();
  }

  aboutToDisappear(): void {
    this.editor.back = undefined;
    if (this.previewing) {
      session.releaseManualSourceInstall(this.owner, this.editToken);
    } else {
      session.abandonManualSourceEdit(this.editToken);
    }
    if (this.scriptId.length > 0) {
      session.unregisterManualSourceInstallHost(this.owner);
    }
  }

  build() {
    if (this.owner.surface === 'native_tab') {
      Column() {
        BrowserLargeScreenModalHeader({
          title: this.screenTitle(),
          dialogMode: true,
          showBackButton: this.previewing,
          onBack: () => this.requestBack(),
          onClose: () => this.requestBack()
        })
        Column() {
          this.buildEditorContent()
        }
        .width('100%')
        .layoutWeight(1)
        if (!this.previewing) {
          Row({ space: 12 }) {
            Text('Ctrl+S')
              .fontSize(12)
              .fontColor(this.storedPrimaryTextColor)
              .opacity(this.dirty ? 0.7 : 0.4)
            BrowserSheetActionButton({
              label: this.actionLabel(),
              emphasis: 'primary',
              accentColor: this.storedAccentColor,
              fillAvailableWidth: false,
              buttonWidth: 120,
              buttonHeight: 40,
              fontSize: 14,
              actionEnabled: this.dirty,
              onAction: () => this.reviewSource()
            })
          }
          .width('100%')
          .padding({ left: 24, right: 24, top: 8, bottom: 20 })
          .justifyContent(FlexAlign.End)
        }
      }
      .width('100%')
      .height('100%')
    } else {
      ManagementHdsScaffold({
        title: this.screenTitle(),
        backIconKind: 'back',
        pageBackground: this.storedPageBackgroundColor,
        primaryTextColor: this.storedPrimaryTextColor,
        dividerColor: this.storedDividerColor,
        menuActions: this.buildHeaderMenuActions(),
        onBack: () => this.requestBack()
      }) {
        this.buildEditorContent()
      }
    }
  }

  @Builder
  private buildEditorContent() {
    if (this.previewing) {
      UserScriptInstallSheetContent({
        entryMode: 'prepared_manual_install',
        dataScope: this.owner.dataScope,
        privacyMode: this.owner.privacyMode,
        manualSourceInstallOwner: this.owner,
        manualSourceInstallToken: this.editToken,
        onRequestClose: () => this.requestBack(),
        onInstalled: () => this.onClose(true)
      })
      .width('100%')
      .height('100%')
    } else {
      Column() {
        UserScriptCodeEditor({
          document: this.document,
          desktop: this.owner.surface === 'native_tab',
          onReview: () => this.reviewSource(),
          onDirtyChange: (dirty: boolean) => {
            this.dirty = dirty;
          }
        })
          .backgroundColor(this.storedSurfaceBackgroundColor)
          .borderRadius(12)
          .border({ width: 1, color: this.storedDividerColor })
          .clip(true)
      }
      .width('100%')
      .height('100%')
      .padding(this.owner.surface === 'native_tab' ?
        { left: CENTERED_DIALOG_HORIZONTAL_PADDING_VP, right: CENTERED_DIALOG_HORIZONTAL_PADDING_VP, top: 4, bottom: 8 } :
        { left: 10, right: 10, top: 8, bottom: 16 })
    }
  }

  private screenTitle(): ResourceStr {
    if (this.previewing) {
      return $r('app.string.user_script_edit_preview');
    }
    return this.scriptId.length > 0 ? $r('app.string.user_script_edit_code') : $r('app.string.user_script_source_title');
  }

  private actionLabel(): ResourceStr {
    return this.scriptId.length > 0 ? $r('app.string.user_script_edit_review') : $r('app.string.user_script_action_done');
  }

  private buildHeaderMenuActions(): ManagementHdsMenuAction[] {
    if (this.previewing) {
      return [];
    }
    return [{
      label: this.actionLabel(),
      icon: $r('sys.symbol.checkmark'),
      enabled: this.dirty,
      action: () => this.reviewSource()
    }];
  }

  private reviewSource(): void {
    if (!this.dirty || this.previewing || !this.canEdit()) {
      return;
    }
    const source = this.document.getSource();
    if (this.scriptId.length === 0) {
      if (session.completeManualSourceEdit(this.editToken, source)) {
        this.onClose(false);
      } else {
        this.showError($r('app.string.user_script_edit_session_expired'));
      }
      return;
    }
    const error = session.prepareInstalledSourceEditPreview(this.owner, this.editToken, source);
    if (error.length > 0) {
      this.showError(error);
      return;
    }
    this.previewing = true;
  }

  private requestBack(): void {
    if (this.previewing) {
      if (session.returnToInstalledSourceEdit(this.owner, this.editToken)) {
        this.previewing = false;
      } else if (session.getStateForInstallSurface(this.owner, this.editToken) === undefined) {
        this.showError($r('app.string.user_script_edit_session_expired'));
        this.onClose(false);
      }
      return;
    }
    if (!this.document.isDirty()) {
      this.onClose(false);
      return;
    }
    showCenteredAlertDialog({
      title: $r('app.string.user_script_edit_discard_title'),
      message: $r('app.string.user_script_edit_discard_message'),
      primaryButton: { value: $r('app.string.user_script_edit_continue'), action: () => {} },
      secondaryButton: {
        value: $r('app.string.user_script_edit_discard'),
        fontColor: $r('app.color.permission_blocked'),
        action: () => this.onClose(false)
      }
    });
  }

  private showError(message: ResourceStr): void {
    this.getUIContext().getPromptAction().showToast({ message: message, duration: 2500 });
  }
}
