import { resolveAppResourceText } from '../../../core/resources/AppResourceText';
import {
  BROWSER_THEME_STORAGE_ACCENT_KEY,
  BROWSER_THEME_STORAGE_CONTROL_BACKGROUND_KEY,
  BROWSER_THEME_STORAGE_DIVIDER_KEY,
  BROWSER_THEME_STORAGE_FLOATING_SURFACE_KEY,
  BROWSER_THEME_STORAGE_ON_PRIMARY_KEY,
  BROWSER_THEME_STORAGE_OUTLINE_KEY,
  BROWSER_THEME_STORAGE_TEXT_PRIMARY_KEY,
  BROWSER_THEME_STORAGE_TEXT_SECONDARY_KEY
} from '../../../core/theme/BrowserThemeStorageKeys';
import {
  DocumentViewerFileInfo,
  DocumentViewerInfoRow
} from '../../../services/viewer/DocumentViewerService';
import {
  SiteReportReasonId,
  SiteReportReasonOption
} from '../../../core/browser/SiteReportDialogViewModel';
import {
  BrowserHttpAuthDialogPresentation,
  BrowserWebPromptDialogPresentation
} from '../../../core/browser/BrowserWebCapabilityPromptApplicationCoordinator';
import {
  WebAppInstallDialogAction,
  WebAppInstallDialogSnapshot
} from '../../../core/webapps/WebAppInstallCoordinator';
import { HomeShortcutEditDraft } from '../../../features/newtab/HomeShortcutTypes';
import { SiteIconView } from '../common/SiteIconView';
import { CENTERED_DIALOG_SYSTEM_SURFACE_MODIFIER } from '../common/CenteredDialogSurface';
import { BrowserSheetActionButton } from './BrowserModalBottomSheet';

@CustomDialog
export struct DocumentViewerFileInfoDialog {
  @StorageProp(BROWSER_THEME_STORAGE_ACCENT_KEY) private storedAccentColor: string = '#0A59F7';
  @StorageProp(BROWSER_THEME_STORAGE_TEXT_PRIMARY_KEY) private storedPrimaryTextColor: string = '#111318';
  @StorageProp(BROWSER_THEME_STORAGE_TEXT_SECONDARY_KEY) private storedSecondaryTextColor: string = '#5F6875';
  controller?: CustomDialogController;
  @Link fileInfo: DocumentViewerFileInfo;

  build() {
    Column({ space: 16 }) {
      Text($r('app.string.bottom_panel_action_viewer_info'))
        .width('100%')
        .fontSize(20)
        .fontWeight(FontWeight.Bold)
        .fontColor(this.storedPrimaryTextColor)
        .textAlign(TextAlign.Center)

      Column({ space: 12 }) {
        ForEach(this.fileInfo.rows, (row: DocumentViewerInfoRow) => {
          this.buildInfoRow(row)
        }, (row: DocumentViewerInfoRow) => row.label)
      }
      .width('100%')

      BrowserSheetActionButton({
        stacked: true,
        label: $r('app.string.settings_advanced_backup_confirm'),
        emphasis: 'primary',
        accentColor: this.storedAccentColor,
        fillAvailableWidth: false,
        buttonWidth: '100%',
        buttonHeight: 44,
        fontSize: 15,
        onAction: () => {
          this.controller?.close();
        }
      })
    }
    .attributeModifier(CENTERED_DIALOG_SYSTEM_SURFACE_MODIFIER)
  }

  @Builder
  private buildInfoRow(row: DocumentViewerInfoRow) {
    Row({ space: 12 }) {
      Text(row.label)
        .width(72)
        .fontSize(13)
        .fontColor(this.storedSecondaryTextColor)
        .textAlign(TextAlign.Start)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })

      Text(row.value)
        .layoutWeight(1)
        .fontSize(13)
        .fontColor(this.storedPrimaryTextColor)
        .textAlign(TextAlign.End)
        .maxLines(row.multiline ? 2 : 1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .width('100%')
    .alignItems(VerticalAlign.Top)
  }
}

@CustomDialog
export struct HomeShortcutEditDialog {
  @StorageProp(BROWSER_THEME_STORAGE_CONTROL_BACKGROUND_KEY) private storedControlBackgroundColor: string = '#EEF2F6';
  @StorageProp(BROWSER_THEME_STORAGE_DIVIDER_KEY) private storedDividerColor: string = '#E3E8EF';
  @StorageProp(BROWSER_THEME_STORAGE_TEXT_PRIMARY_KEY) private storedPrimaryTextColor: string = '#111318';
  @StorageProp(BROWSER_THEME_STORAGE_TEXT_SECONDARY_KEY) private storedSecondaryTextColor: string = '#5F6875';
  controller?: CustomDialogController;
  @Link draft: HomeShortcutEditDraft;
  confirm: () => void = () => {};

  build() {
    Column({ space: 16 }) {
      this.buildIcon()

      Text($r('app.string.browser_ui_browser_shell_dialogs_003'))
        .width('100%')
        .fontSize(20)
        .fontWeight(FontWeight.Bold)
        .fontColor(this.storedPrimaryTextColor)
        .textAlign(TextAlign.Center)

      TextInput({ text: this.draft.title, placeholder: $r('app.string.ui_name') })
        .width('100%')
        .height(44)
        .fontSize(15)
        .fontColor(this.storedPrimaryTextColor)
        .placeholderColor(this.storedSecondaryTextColor)
        .backgroundColor($r('sys.color.ohos_id_color_background_transparent'))
        .border({ width: { bottom: 1 }, color: this.storedDividerColor })
        .borderRadius(0)
        .padding({ left: 0, right: 0 })
        .onChange((value: string) => {
          const nextDraft: HomeShortcutEditDraft = {
            shortcutId: this.draft.shortcutId,
            title: value,
            url: this.draft.url,
            iconPath: this.draft.iconPath
          };
          this.draft = nextDraft;
        })

      TextInput({ text: this.draft.url, placeholder: $r('app.string.ui_url') })
        .width('100%')
        .height(44)
        .fontSize(15)
        .fontColor(this.storedPrimaryTextColor)
        .placeholderColor(this.storedSecondaryTextColor)
        .backgroundColor($r('sys.color.ohos_id_color_background_transparent'))
        .border({ width: { bottom: 1 }, color: this.storedDividerColor })
        .borderRadius(0)
        .padding({ left: 0, right: 0 })
        .onChange((value: string) => {
          const nextDraft: HomeShortcutEditDraft = {
            shortcutId: this.draft.shortcutId,
            title: this.draft.title,
            url: value,
            iconPath: this.draft.iconPath
          };
          this.draft = nextDraft;
        })

      Column({ space: 8 }) {
        BrowserSheetActionButton({
          label: $r('app.string.ui_save'),
          emphasis: 'primary',
          stacked: true,
          buttonHeight: 44,
          fontSize: 15,
          onAction: () => {
            this.confirm();
            this.controller?.close();
          }
        })

        BrowserSheetActionButton({
          label: $r('app.string.settings_custom_home_cancel'),
          emphasis: 'ghost',
          stacked: true,
          buttonHeight: 44,
          fontSize: 15,
          onAction: () => {
            this.controller?.close();
          }
        })
      }
      .width('100%')
    }
    .attributeModifier(CENTERED_DIALOG_SYSTEM_SURFACE_MODIFIER)
  }

  @Builder
  private buildIcon() {
    Row() {
      if (this.draft.iconPath.length > 0) {
        Image(this.draft.iconPath)
          .width(34)
          .height(34)
          .objectFit(ImageFit.Contain)
      } else {
        SymbolGlyph($r('sys.symbol.bookmark_fill'))
          .fontSize(32)
          .fontColor([this.storedSecondaryTextColor])
      }
    }
    .width(56)
    .height(56)
    .justifyContent(FlexAlign.Center)
    .alignItems(VerticalAlign.Center)
    .backgroundColor(this.storedControlBackgroundColor)
    .borderRadius(18)
  }
}

@CustomDialog
export struct SiteReportDialog {
  @StorageProp(BROWSER_THEME_STORAGE_ACCENT_KEY) private storedAccentColor: string = '#0A59F7';
  @StorageProp(BROWSER_THEME_STORAGE_CONTROL_BACKGROUND_KEY) private storedControlBackgroundColor: string = '#EEF2F6';
  @StorageProp(BROWSER_THEME_STORAGE_DIVIDER_KEY) private storedDividerColor: string = '#E3E8EF';
  @StorageProp(BROWSER_THEME_STORAGE_FLOATING_SURFACE_KEY) private storedFloatingSurfaceColor: string = '#FFFFFF';
  @StorageProp(BROWSER_THEME_STORAGE_TEXT_PRIMARY_KEY) private storedPrimaryTextColor: string = '#111318';
  @StorageProp(BROWSER_THEME_STORAGE_TEXT_SECONDARY_KEY) private storedSecondaryTextColor: string = '#5F6875';
  controller?: CustomDialogController;
  @Link selectedReasonId: SiteReportReasonId;
  @Link remark: string;
  reasons: SiteReportReasonOption[] = [];
  confirm: () => void = () => {};

  build() {
    Column({ space: 16 }) {
      Row() {
        SymbolGlyph($r('sys.symbol.exclamationmark_triangle_fill'))
          .fontSize(30)
          .fontColor([this.storedAccentColor])
      }
      .width(56)
      .height(56)
      .justifyContent(FlexAlign.Center)
      .alignItems(VerticalAlign.Center)
      .backgroundColor(this.storedControlBackgroundColor)
      .borderRadius(18)

      Text($r('app.string.bottom_panel_action_report_site'))
        .width('100%')
        .fontSize(20)
        .fontWeight(FontWeight.Bold)
        .fontColor(this.storedPrimaryTextColor)
        .textAlign(TextAlign.Center)

      Column({ space: 0 }) {
        ForEach(this.reasons, (reason: SiteReportReasonOption, index: number) => {
          this.buildReasonRow(reason, index)
        }, (reason: SiteReportReasonOption) => reason.id)
      }
      .width('100%')
      .backgroundColor(this.storedFloatingSurfaceColor)
      .borderRadius(16)
      .clip(true)

      TextArea({ text: this.remark, placeholder: $r('app.string.browser_ui_browser_shell_dialogs_001') })
        .width('100%')
        .height(88)
        .fontSize(15)
        .fontColor(this.storedPrimaryTextColor)
        .placeholderColor(this.storedSecondaryTextColor)
        .backgroundColor($r('sys.color.ohos_id_color_background_transparent'))
        .border({ width: { bottom: 1 }, color: this.storedDividerColor })
        .borderRadius(0)
        .padding({ left: 0, right: 0, top: 10, bottom: 10 })
        .onChange((value: string) => {
          this.remark = value;
        })

      Column({ space: 8 }) {
        BrowserSheetActionButton({
          label: $r('app.string.ui_ok'),
          emphasis: 'primary',
          stacked: true,
          buttonHeight: 44,
          fontSize: 15,
          onAction: () => {
            this.confirm();
            this.controller?.close();
          }
        })

        BrowserSheetActionButton({
          label: $r('app.string.settings_custom_home_cancel'),
          emphasis: 'ghost',
          stacked: true,
          buttonHeight: 44,
          fontSize: 15,
          onAction: () => {
            this.controller?.close();
          }
        })
      }
      .width('100%')
    }
    .attributeModifier(CENTERED_DIALOG_SYSTEM_SURFACE_MODIFIER)
  }

  @Builder
  private buildReasonRow(reason: SiteReportReasonOption, index: number) {
    Row({ space: 10 }) {
      Text(reason.label)
        .layoutWeight(1)
        .fontSize(15)
        .fontColor(this.storedPrimaryTextColor)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })

      Radio({
        value: reason.id,
        group: 'site-report-reason'
      })
        .checked(this.selectedReasonId === reason.id)
        .hitTestBehavior(HitTestMode.None)
        .radioStyle({
          checkedBackgroundColor: this.storedAccentColor
        })
    }
    .width('100%')
    .height(48)
    .padding({ left: 14, right: 12 })
    .alignItems(VerticalAlign.Center)
    .backgroundColor(this.storedFloatingSurfaceColor)
    .border({
      width: { bottom: index < this.reasons.length - 1 ? 0.5 : 0 },
      color: this.storedControlBackgroundColor
    })
    .onClick(() => {
      this.selectedReasonId = reason.id;
    })
  }
}

@CustomDialog
export struct DesktopShortcutNameDialog {
  @StorageProp(BROWSER_THEME_STORAGE_ACCENT_KEY) private accent: string = '#0A59F7';
  @StorageProp(BROWSER_THEME_STORAGE_ON_PRIMARY_KEY) private onAccent: string = '#FFFFFF';
  @StorageProp(BROWSER_THEME_STORAGE_CONTROL_BACKGROUND_KEY) private control: string = '#EEF2F6';
  @StorageProp(BROWSER_THEME_STORAGE_DIVIDER_KEY) private divider: string = '#E3E8EF';
  @StorageProp(BROWSER_THEME_STORAGE_FLOATING_SURFACE_KEY) private surface: string = '#FFFFFF';
  @StorageProp(BROWSER_THEME_STORAGE_OUTLINE_KEY) private iconOutlineColor: string = '#26000000';
  @StorageProp(BROWSER_THEME_STORAGE_TEXT_PRIMARY_KEY) private primary: string = '#111318';
  @StorageProp(BROWSER_THEME_STORAGE_TEXT_SECONDARY_KEY) private secondary: string = '#5F6875';
  controller?: CustomDialogController;
  @Link snapshot: WebAppInstallDialogSnapshot;
  onAction: (action: WebAppInstallDialogAction) => void = (_action: WebAppInstallDialogAction): void => {};
  @State private focusedField: string = '';

  build() {
    Scroll() {
      Column({ space: 18 }) {
        Row({ space: 12 }) {
          Text($r('app.string.settings_web_app_install_title'))
            .layoutWeight(1)
            .fontSize(20)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.primary)
          Button({ type: ButtonType.Circle }) {
            SymbolGlyph($r('sys.symbol.xmark'))
              .fontSize(16)
              .fontWeight(FontWeight.Medium)
              .fontColor([this.secondary])
          }
          .width(32)
          .height(32)
          .padding(0)
          .responseRegion({ x: -6, y: -6, width: 44, height: 44 })
          .backgroundColor(this.control)
          .accessibilityText($r('app.string.ui_close'))
          .onClick(() => {
            this.onAction({ type: 'dismiss' });
            this.controller?.close();
          })
        }
        .width('100%')

        this.buildIconPreview()
        this.buildFields()
        BrowserSheetActionButton({
          label: $r('app.string.settings_web_app_install_confirm'),
          emphasis: 'primary',
          accentColor: this.accent,
          flat: true,
          stacked: true,
          actionEnabled: this.canInstall(),
          buttonHeight: 46,
          fontSize: 16,
          onAction: () => this.submit()
        })
      }
      .width('100%')
    }
    .scrollBar(BarState.Auto)
    .attributeModifier(CENTERED_DIALOG_SYSTEM_SURFACE_MODIFIER)
  }

  @Builder
  private buildIconPreview() {
    Column({ space: 4 }) {
      Button({ type: ButtonType.Normal }) {
        Stack({ alignContent: Alignment.BottomEnd }) {
          Stack({ alignContent: Alignment.Center }) {
            SiteIconView({
              iconUri: this.snapshot.iconUri,
              fallbackLabel: this.snapshot.title,
              iconSize: 76,
              cornerRadius: 20,
              frameBorderWidth: 0.5,
              imageContentScale: 1,
              fallbackFontSize: 30,
              containerBackgroundColor: this.control,
              frameBorderColor: this.iconOutlineColor,
              textColor: this.secondary,
              fit: this.snapshot.iconCustomized ? ImageFit.Cover : ImageFit.Contain,
              syncLoad: true,
              hitTestMode: HitTestMode.None
            })
          }
          .width(86)
          .height(86)
          Stack({ alignContent: Alignment.Center }) {
            if (this.snapshot.iconProcessing) {
              LoadingProgress().width(16).height(16).color(this.onAccent)
            } else {
              SymbolGlyph($r('sys.symbol.camera_fill'))
                .fontSize(15)
                .fontColor([this.onAccent])
            }
          }
          .width(28)
          .height(28)
          .borderRadius(14)
          .backgroundColor(this.accent)
          .border({ width: 2, color: this.surface })
        }
        .hitTestBehavior(HitTestMode.None)
      }
      .width(86)
      .height(86)
      .padding(0)
      .borderRadius(20)
      .backgroundColor(Color.Transparent)
      .enabled(!this.snapshot.iconProcessing)
      .accessibilityText(this.snapshot.iconProcessing ? $r('app.string.settings_web_app_install_icon_processing') :
        $r('app.string.settings_web_app_install_change_icon'))
      .onClick(() => this.onAction({ type: 'select_icon' }))

      if (this.snapshot.iconCustomized) {
        Button($r('app.string.settings_web_app_install_icon_restore'), { type: ButtonType.Normal })
          .fontSize(13)
          .fontColor(this.accent)
          .height(32)
          .backgroundColor(Color.Transparent)
          .enabled(!this.snapshot.iconProcessing)
          .onClick(() => this.onAction({ type: 'restore_default_icon' }))
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Center)
  }

  @Builder
  private buildFields() {
    Column({ space: 6 }) {
      Column() {
        this.buildField('name')
        Divider().color(this.divider).strokeWidth(0.5)
        this.buildField('url')
      }
      .width('100%')
      .backgroundColor(this.control)
      .borderRadius(16)
      .padding({ left: 16, right: 12 })
      if (this.snapshot.url !== this.snapshot.initialUrl || !this.snapshot.urlValid) {
        Row({ space: 8 }) {
          Text(this.snapshot.urlNotice)
            .layoutWeight(1)
            .fontSize(13)
            .lineHeight(18)
            .fontColor(this.snapshot.urlValid ? this.secondary : $r('app.color.permission_blocked'))
          if (this.snapshot.url !== this.snapshot.initialUrl) {
            Button($r('app.string.settings_web_app_url_restore'), { type: ButtonType.Normal })
              .height(32)
              .padding({ left: 6, right: 4 })
              .fontSize(13)
              .fontColor(this.accent)
              .backgroundColor(Color.Transparent)
              .onClick(() => this.onAction({ type: 'update_url', url: this.snapshot.initialUrl }))
          }
        }
        .width('100%')
        .padding({ left: 4 })
      }
    }
    .width('100%')
  }

  @Builder
  private buildField(field: 'name' | 'url') {
    Row({ space: 8 }) {
      Text(field === 'name' ? $r('app.string.ui_name') : $r('app.string.ui_url'))
        .width(48)
        .fontSize(14)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.focusedField === field ? this.accent : this.secondary)
      TextInput({
        text: field === 'name' ? this.snapshot.title : this.snapshot.url,
        placeholder: field === 'name' ? $r('app.string.settings_web_app_install_name_placeholder') : 'https://example.com'
      })
        .layoutWeight(1)
        .height(52)
        .padding(0)
        .borderRadius(0)
        .backgroundColor(Color.Transparent)
        .fontSize(15)
        .fontColor(this.primary)
        .placeholderColor(this.secondary)
        .type(field === 'name' ? InputType.Normal : InputType.URL)
        .enterKeyType(field === 'name' ? EnterKeyType.Next : EnterKeyType.Done)
        .cancelButton({ style: CancelButtonStyle.INPUT })
        .accessibilityText(field === 'name' ? $r('app.string.settings_web_app_install_name_placeholder') :
          $r('app.string.settings_web_app_launch_url'))
        .onFocus(() => { this.focusedField = field; })
        .onBlur(() => {
          if (this.focusedField === field) {
            this.focusedField = '';
          }
        })
        .onChange((value: string) => {
          if (field === 'name') {
            this.onAction({ type: 'update_title', title: value });
          } else {
            this.onAction({ type: 'update_url', url: value });
          }
        })
        .onSubmit(() => {
          if (field === 'url') {
            this.submit();
          }
        })
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
  }

  private canInstall(): boolean {
    return !this.snapshot.iconProcessing && this.snapshot.urlValid;
  }

  private submit(): void {
    if (this.canInstall()) {
      this.onAction({ type: 'confirm' });
      this.controller?.close();
    }
  }
}

@CustomDialog
export struct BrowserShellWebPromptDialog {
  @StorageProp(BROWSER_THEME_STORAGE_CONTROL_BACKGROUND_KEY) private storedControlBackgroundColor: string = '#EEF2F6';
  @StorageProp(BROWSER_THEME_STORAGE_DIVIDER_KEY) private storedDividerColor: string = '#E3E8EF';
  @StorageProp(BROWSER_THEME_STORAGE_TEXT_PRIMARY_KEY) private storedPrimaryTextColor: string = '#111318';
  @StorageProp(BROWSER_THEME_STORAGE_TEXT_SECONDARY_KEY) private storedSecondaryTextColor: string = '#5F6875';
  controller?: CustomDialogController;
  @Link presentation: BrowserWebPromptDialogPresentation;
  confirm: (value: string) => void = (_value: string) => {};
  cancel: () => void = () => {};

  build() {
    Column({ space: 16 }) {
      Text(this.presentation.title.length > 0 ? this.presentation.title : resolveAppResourceText($r('app.string.browser_ui_browser_shell_dialogs_004')))
        .width('100%')
        .fontSize(20)
        .fontWeight(FontWeight.Bold)
        .fontColor(this.storedPrimaryTextColor)
        .textAlign(TextAlign.Center)

      if (this.presentation.message.length > 0) {
        Text(this.presentation.message)
          .width('100%')
          .fontSize(14)
          .lineHeight(20)
          .fontColor(this.storedSecondaryTextColor)
          .textAlign(TextAlign.Center)
      }

      TextInput({ text: this.presentation.inputValue, placeholder: this.presentation.defaultValue })
        .width('100%')
        .height(44)
        .fontSize(15)
        .fontColor(this.storedPrimaryTextColor)
        .placeholderColor(this.storedSecondaryTextColor)
        .backgroundColor($r('sys.color.ohos_id_color_background_transparent'))
        .border({ width: { bottom: 1 }, color: this.storedDividerColor })
        .borderRadius(0)
        .padding({ left: 0, right: 0 })
        .onChange((value: string) => {
          this.presentation = {
            title: this.presentation.title,
            message: this.presentation.message,
            defaultValue: this.presentation.defaultValue,
            inputValue: value
          };
        })

      Column({ space: 8 }) {
        BrowserSheetActionButton({
          label: $r('app.string.ui_ok'),
          emphasis: 'primary',
          stacked: true,
          buttonHeight: 44,
          fontSize: 15,
          onAction: () => {
            this.confirm(this.presentation.inputValue);
            this.controller?.close();
          }
        })

        BrowserSheetActionButton({
          label: $r('app.string.settings_custom_home_cancel'),
          emphasis: 'ghost',
          stacked: true,
          buttonHeight: 44,
          fontSize: 15,
          onAction: () => {
            this.cancel();
            this.controller?.close();
          }
        })
      }
      .width('100%')
    }
    .attributeModifier(CENTERED_DIALOG_SYSTEM_SURFACE_MODIFIER)
  }
}

@CustomDialog
export struct BrowserShellHttpAuthDialog {
  @StorageProp(BROWSER_THEME_STORAGE_CONTROL_BACKGROUND_KEY) private storedControlBackgroundColor: string = '#EEF2F6';
  @StorageProp(BROWSER_THEME_STORAGE_DIVIDER_KEY) private storedDividerColor: string = '#E3E8EF';
  @StorageProp(BROWSER_THEME_STORAGE_TEXT_PRIMARY_KEY) private storedPrimaryTextColor: string = '#111318';
  @StorageProp(BROWSER_THEME_STORAGE_TEXT_SECONDARY_KEY) private storedSecondaryTextColor: string = '#5F6875';
  controller?: CustomDialogController;
  @Link presentation: BrowserHttpAuthDialogPresentation;
  confirm: (username: string, password: string) => void = (_username: string, _password: string) => {};
  cancel: () => void = () => {};

  build() {
    Column({ space: 16 }) {
      Text(this.presentation.host.length > 0 ? this.presentation.host : resolveAppResourceText($r('app.string.browser_ui_browser_shell_dialogs_005')))
        .width('100%')
        .fontSize(20)
        .fontWeight(FontWeight.Bold)
        .fontColor(this.storedPrimaryTextColor)
        .textAlign(TextAlign.Center)

      if (this.presentation.realm.length > 0) {
        Text(this.presentation.realm)
          .width('100%')
          .fontSize(14)
          .lineHeight(20)
          .fontColor(this.storedSecondaryTextColor)
          .textAlign(TextAlign.Center)
      }

      TextInput({ text: this.presentation.username, placeholder: $r('app.string.settings_app_proxy_field_username') })
        .width('100%')
        .height(44)
        .fontSize(15)
        .fontColor(this.storedPrimaryTextColor)
        .placeholderColor(this.storedSecondaryTextColor)
        .backgroundColor($r('sys.color.ohos_id_color_background_transparent'))
        .border({ width: { bottom: 1 }, color: this.storedDividerColor })
        .borderRadius(0)
        .padding({ left: 0, right: 0 })
        .enabled(!this.presentation.usernameLocked)
        .onChange((value: string) => {
          this.presentation = {
            host: this.presentation.host,
            realm: this.presentation.realm,
            username: value,
            password: this.presentation.password,
            usernameLocked: this.presentation.usernameLocked
          };
        })

      TextInput({ text: this.presentation.password, placeholder: $r('app.string.settings_app_proxy_field_password') })
        .width('100%')
        .height(44)
        .fontSize(15)
        .fontColor(this.storedPrimaryTextColor)
        .placeholderColor(this.storedSecondaryTextColor)
        .backgroundColor($r('sys.color.ohos_id_color_background_transparent'))
        .border({ width: { bottom: 1 }, color: this.storedDividerColor })
        .borderRadius(0)
        .padding({ left: 0, right: 0 })
        .type(InputType.Password)
        .onChange((value: string) => {
          this.presentation = {
            host: this.presentation.host,
            realm: this.presentation.realm,
            username: this.presentation.username,
            password: value,
            usernameLocked: this.presentation.usernameLocked
          };
        })

      Column({ space: 8 }) {
        BrowserSheetActionButton({
          label: $r('app.string.browser_ui_browser_shell_dialogs_002'),
          emphasis: 'primary',
          stacked: true,
          buttonHeight: 44,
          fontSize: 15,
          onAction: () => {
            this.confirm(this.presentation.username, this.presentation.password);
            this.controller?.close();
          }
        })

        BrowserSheetActionButton({
          label: $r('app.string.settings_custom_home_cancel'),
          emphasis: 'ghost',
          stacked: true,
          buttonHeight: 44,
          fontSize: 15,
          onAction: () => {
            this.cancel();
            this.controller?.close();
          }
        })
      }
      .width('100%')
    }
    .attributeModifier(CENTERED_DIALOG_SYSTEM_SURFACE_MODIFIER)
  }
}

