import { webview } from '@kit.ArkWeb';
import {
  allowNativeWebCheck,
  nativeWebCheckOrigin,
  publicWeiboPost,
  WEB_CHECK_DESKTOP_URL,
  WEB_CHECK_MOBILE_URL
} from '../../core/settings/NativeWebCheckPolicy';
import { sharedBrowserWebRuntimeSecurityPolicyService } from '../../services/web/BrowserWebRuntimeSecurityPolicyService';
import { sharedSitePolicyService } from '../bootstrap/BrowserAppRuntime';
import { SettingsActionButton } from '../components/settings/SettingsRows';

@Component
export struct NativeWebCheckContent {
  @Prop textColor: ResourceColor = '#111318';
  private controller: webview.WebviewController = new webview.WebviewController();
  @State private initialUrl: string = '';
  @State private origin: string = '';
  @State private post: string = '';
  @State private blocked: boolean = false;

  private canVisit(url: string): boolean {
    const origin = nativeWebCheckOrigin(url);
    if (origin.length === 0) {
      return false;
    }
    const security = sharedBrowserWebRuntimeSecurityPolicyService.resolve(origin);
    const permissions = sharedSitePolicyService.getEffectiveSitePermissionSettings(origin);
    return allowNativeWebCheck(origin, security.javaScriptEnabled,
      sharedSitePolicyService.getSitePermissionRule(permissions, 'clipboard') === 'block');
  }

  private open(url: string): void {
    this.post = '';
    this.blocked = !this.canVisit(url);
    if (!this.blocked) {
      this.origin = nativeWebCheckOrigin(url);
      this.initialUrl = url;
    }
  }

  private shouldBlock(request: WebResourceRequest): boolean {
    const url = request.getRequestUrl();
    if (!request.isMainFrame()) {
      return !url.startsWith('https://') && url !== 'about:blank' && url !== 'about:srcdoc';
    }
    this.blocked = !this.canVisit(url);
    return this.blocked;
  }

  private updateOrigin(url: string): void {
    if (!this.canVisit(url)) {
      this.blocked = true;
      this.initialUrl = '';
      this.origin = '';
      return;
    }
    this.blocked = false;
    this.origin = nativeWebCheckOrigin(url);
  }

  build() {
    Column() {
      if (this.blocked) {
        Text($r('app.string.settings_native_web_blocked'))
          .fontColor(this.textColor)
          .fontSize(14)
          .padding(12)
      }
      if (this.initialUrl.length === 0) {
        Column({ space: 14 }) {
          Text($r('app.string.settings_native_web_help'))
            .fontColor(this.textColor)
            .fontSize(15)
            .width('100%')
          SettingsActionButton({ title: 'm.weibo.cn', onAction: () => this.open(WEB_CHECK_MOBILE_URL) })
          SettingsActionButton({ title: 'weibo.com', onAction: () => this.open(WEB_CHECK_DESKTOP_URL) })
          TextInput({ placeholder: $r('app.string.settings_native_web_post'), text: this.post })
            .maxLength(2048)
            .onChange((value: string) => {
              this.post = value;
            })
          SettingsActionButton({
            title: $r('app.string.settings_native_web_open_post'),
            isEnabled: publicWeiboPost(this.post).length > 0,
            onAction: () => this.open(publicWeiboPost(this.post))
          })
        }
        .width('100%')
        .padding(20)
      } else {
        Text(this.origin)
          .fontColor(this.textColor)
          .fontSize(15)
          .maxLines(1)
          .padding(10)
        Web({ src: this.initialUrl, controller: this.controller })
          .width('100%')
          .layoutWeight(1)
          .javaScriptAccess(true)
          .domStorageAccess(true)
          .geolocationAccess(false)
          .onControllerAttached(() => {
            try {
              this.controller.enableSafeBrowsing(true);
            } catch (_error) {
              // Keep the engine's default if this device does not support the switch.
            }
          })
          .onLoadIntercept((event: OnLoadInterceptEvent) => this.shouldBlock(event.data))
          .onOverrideUrlLoading((request: WebResourceRequest) => this.shouldBlock(request))
          .onNavigationEntryCommitted((details: LoadCommittedDetails) => {
            if (details.isMainFrame) {
              this.updateOrigin(details.url);
            }
          })
      }
    }
    .width('100%')
    .height('100%')
  }
}
