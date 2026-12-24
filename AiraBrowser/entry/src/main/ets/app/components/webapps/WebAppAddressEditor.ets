import {
  BROWSER_THEME_STORAGE_ACCENT_KEY,
  BROWSER_THEME_STORAGE_CONTROL_BACKGROUND_KEY,
  BROWSER_THEME_STORAGE_TEXT_PRIMARY_KEY,
  BROWSER_THEME_STORAGE_TEXT_SECONDARY_KEY
} from '../../../core/theme/BrowserThemeStorageKeys';
import { parseWebAppLaunchAddress } from '../../../core/webapps/WebAppLaunchAddress';
import { BrowserSheetActionButton } from '../browser/BrowserModalBottomSheet';
import { CENTERED_DIALOG_SYSTEM_SURFACE_MODIFIER } from '../common/CenteredDialogSurface';

@Component
export struct WebAppAddressField {
  @StorageProp(BROWSER_THEME_STORAGE_ACCENT_KEY) private accent: string = '#0A59F7';
  @StorageProp(BROWSER_THEME_STORAGE_CONTROL_BACKGROUND_KEY) private control: string = '#EEF2F6';
  @StorageProp(BROWSER_THEME_STORAGE_TEXT_PRIMARY_KEY) private primary: string = '#111318';
  @StorageProp(BROWSER_THEME_STORAGE_TEXT_SECONDARY_KEY) private secondary: string = '#5F6875';
  @Prop value: string = '';
  @Prop initialUrl: string = '';
  @Prop editingInstalled: boolean = false;
  @Prop saving: boolean = false;
  @Prop saveFailed: boolean = false;
  @State private focused: boolean = false;
  onChange: (value: string) => void = () => {};
  onSubmit: () => void = () => {};

  build() {
    Column({ space: 6 }) {
      Row({ space: 8 }) {
        Text($r('app.string.settings_web_app_launch_url'))
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.primary)
          .layoutWeight(1)
        if (this.value !== this.initialUrl) {
          Button($r('app.string.settings_web_app_url_restore'), { type: ButtonType.Normal })
            .padding({ left: 8, right: 0 })
            .height(32)
            .fontSize(13)
            .fontColor(this.accent)
            .backgroundColor(Color.Transparent)
            .enabled(!this.saving)
            .onClick(() => this.onChange(this.initialUrl))
        }
      }
      .constraintSize({ minHeight: 32 })
      .width('100%')
      TextInput({ text: this.value, placeholder: 'https://example.com' })
        .width('100%')
        .height(46)
        .type(InputType.URL)
        .enterKeyType(EnterKeyType.Done)
        .cancelButton({ style: CancelButtonStyle.INPUT })
        .fontSize(15)
        .fontColor(this.primary)
        .placeholderColor(this.secondary)
        .backgroundColor(this.control)
        .borderRadius(12)
        .border({ width: 1, color: this.hasError() ? $r('app.color.permission_blocked') :
          (this.focused ? this.accent : Color.Transparent) })
        .padding({ left: 12, right: 10 })
        .accessibilityText($r('app.string.settings_web_app_launch_url'))
        .enabled(!this.saving)
        .defaultFocus(this.editingInstalled)
        .onFocus(() => { this.focused = true; })
        .onBlur(() => { this.focused = false; })
        .onChange((value: string) => this.onChange(value))
        .onSubmit(() => this.onSubmit())

      if (this.hasError() || this.editingInstalled || this.value !== this.initialUrl) {
        Text(this.helper())
          .width('100%')
          .fontSize(13)
          .lineHeight(18)
          .fontColor(this.hasError() ? $r('app.color.permission_blocked') : this.secondary)
      }
    }
    .width('100%')
  }

  private hasError(): boolean {
    return this.saveFailed || parseWebAppLaunchAddress(this.value) === undefined;
  }

  private helper(): ResourceStr {
    if (this.saveFailed) {
      return $r('app.string.settings_web_apps_save_failed');
    }
    const address = parseWebAppLaunchAddress(this.value);
    if (address === undefined) {
      return $r('app.string.settings_web_app_url_invalid');
    }
    if (address.origin !== parseWebAppLaunchAddress(this.initialUrl)?.origin) {
      return $r('app.string.settings_web_app_url_site', address.origin);
    }
    return $r('app.string.settings_web_app_url_hint');
  }
}

@Component
export struct WebAppFormActions {
  @Prop confirmLabel: ResourceStr = '';
  @Prop canConfirm: boolean = false;
  @Prop saving: boolean = false;
  onConfirm: () => void = () => {};
  onCancel: () => void = () => {};

  build() {
    Column({ space: 8 }) {
      BrowserSheetActionButton({
        label: this.confirmLabel,
        emphasis: 'primary',
        stacked: true,
        actionEnabled: this.canConfirm && !this.saving,
        buttonHeight: 44,
        fontSize: 15,
        onAction: () => this.onConfirm()
      })
      BrowserSheetActionButton({
        label: $r('app.string.settings_web_app_install_cancel'),
        emphasis: 'ghost',
        stacked: true,
        actionEnabled: !this.saving,
        buttonHeight: 44,
        fontSize: 15,
        onAction: () => this.onCancel()
      })
    }
    .width('100%')
  }
}

@CustomDialog
export struct WebAppUrlEditDialog {
  @StorageProp(BROWSER_THEME_STORAGE_TEXT_PRIMARY_KEY) private primary: string = '#111318';
  controller?: CustomDialogController;
  shortcutId: string = '';
  initialUrl: string = '';
  onSave: (id: string, initial: string, url: string) => Promise<boolean> = async () => false;
  @State private draft: string = '';
  @State private saving: boolean = false;
  @State private saveFailed: boolean = false;

  aboutToAppear(): void {
    this.draft = this.initialUrl;
  }

  build() {
    Scroll() {
      Column({ space: 16 }) {
        Text($r('app.string.settings_web_app_url_edit'))
          .width('100%')
          .fontSize(20)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.primary)
          .textAlign(TextAlign.Center)
        WebAppAddressField({
          value: this.draft,
          initialUrl: this.initialUrl,
          editingInstalled: true,
          saving: this.saving,
          saveFailed: this.saveFailed,
          onChange: (value: string) => {
            this.draft = value;
            this.saveFailed = false;
          },
          onSubmit: () => { void this.save(); }
        })
        WebAppFormActions({
          confirmLabel: $r('app.string.ui_save'),
          canConfirm: this.canSave(),
          saving: this.saving,
          onConfirm: () => { void this.save(); },
          onCancel: (): void => { this.controller?.close(); }
        })
      }
      .width('100%')
    }
    .scrollBar(BarState.Auto)
    .attributeModifier(CENTERED_DIALOG_SYSTEM_SURFACE_MODIFIER)
  }

  private canSave(): boolean {
    const address = parseWebAppLaunchAddress(this.draft);
    return !this.saving && this.draft.trim() !== this.initialUrl.trim() &&
      address !== undefined && address.launchUrl !== this.initialUrl;
  }

  private async save(): Promise<void> {
    if (!this.canSave()) {
      return;
    }
    this.saving = true;
    try {
      if (await this.onSave(this.shortcutId, this.initialUrl, this.draft)) {
        this.controller?.close();
        return;
      }
      this.saveFailed = true;
    } catch (_error) {
      this.saveFailed = true;
    } finally {
      this.saving = false;
    }
  }
}
