import {
  BROWSER_THEME_STORAGE_ACCENT_KEY,
  BROWSER_THEME_STORAGE_TEXT_SECONDARY_KEY
} from '../../../core/theme/BrowserThemeStorageKeys';
import { BrowserClipboardService } from '../../../services/share/BrowserClipboardService';

@Component
export struct SyncBookmarkFailureDetails {
  @StorageProp(BROWSER_THEME_STORAGE_ACCENT_KEY) private accent: string = '#0A59F7';
  @StorageProp(BROWSER_THEME_STORAGE_TEXT_SECONDARY_KEY) private secondary: string = '#5F6875';
  @Prop @Watch('resetDetails') diagnostics: string = '';
  @State private expanded: boolean = false;

  private resetDetails(): void {
    this.expanded = false;
  }

  private async copyDetails(): Promise<void> {
    const result = await new BrowserClipboardService().copyText({
      value: this.diagnostics,
      emptyMessage: $r('app.string.settings_sync_advanced_copy_empty'),
      successMessage: $r('app.string.settings_sync_advanced_copied')
    });
    this.getUIContext().getPromptAction().showToast({ message: result.message, duration: 1800 });
  }

  build() {
    Column({ space: 4 }) {
      Row({ space: 8 }) {
        Button(this.expanded ? $r('app.string.settings_sync_bookmark_fail_huawei_hide')
          : $r('app.string.settings_sync_bookmark_fail_huawei_details'))
          .buttonStyle(ButtonStyleMode.TEXTUAL)
          .fontSize(13)
          .fontColor(this.accent)
          .constraintSize({ minHeight: 40 })
          .onClick(() => {
            this.expanded = !this.expanded;
          })
        if (this.expanded) {
          Button($r('app.string.settings_sync_advanced_copy_details'))
            .buttonStyle(ButtonStyleMode.TEXTUAL)
            .fontSize(13)
            .fontColor(this.accent)
            .constraintSize({ minHeight: 40 })
            .onClick(() => {
              void this.copyDetails();
            })
        }
      }
      if (this.expanded) {
        Text(this.diagnostics)
          .width('100%')
          .fontSize(12)
          .lineHeight(18)
          .fontColor(this.secondary)
          .textAlign(TextAlign.Center)
      }
    }
    .width('100%')
  }
}
