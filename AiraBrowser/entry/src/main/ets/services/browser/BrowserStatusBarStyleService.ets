import { common } from '@kit.AbilityKit';
import { window } from '@kit.ArkUI';

export const BROWSER_STATUS_BAR_DARK_CONTENT_COLOR: string = '#FF000000';
export const BROWSER_STATUS_BAR_LIGHT_CONTENT_COLOR: string = '#FFFFFFFF';
const BROWSER_STATUS_BAR_TRANSPARENT_COLOR: string = '#00000000';
const NOVEL_READER_STATUS_BAR_SOURCE: string = 'novel-reader-setting';

interface StatusBarColorRequest {
  context: common.UIAbilityContext;
  color: string;
  force: boolean;
}

export class BrowserStatusBarStyleService {
  private appliedColor: string = '';
  private pending?: StatusBarColorRequest;
  private applying: boolean = false;

  applyLightContentStyle(
    context: common.UIAbilityContext,
    lightContentActive: boolean,
    forceApply: boolean = false
  ): void {
    const color = lightContentActive
      ? BROWSER_STATUS_BAR_LIGHT_CONTENT_COLOR
      : BROWSER_STATUS_BAR_DARK_CONTENT_COLOR;
    if (!this.applying && !forceApply && this.appliedColor === color) {
      return;
    }
    if (this.pending !== undefined) {
      this.pending.context = context;
      this.pending.color = color;
      this.pending.force = this.pending.force || forceApply;
      return;
    }
    this.pending = { context: context, color: color, force: forceApply };
    if (!this.applying) {
      this.applying = true;
      void this.flushContentStyle();
    }
  }

  private async flushContentStyle(): Promise<void> {
    // Collapse synchronous changes before crossing the window boundary. While a
    // write is in flight only the final requested color needs to follow it.
    await Promise.resolve();
    while (this.pending !== undefined) {
      const request = this.pending;
      this.pending = undefined;
      if (!request.force && this.appliedColor === request.color) {
        continue;
      }
      try {
        await this.applyStatusBarContentColor(request.context, request.color);
        this.appliedColor = request.color;
      } catch (_error) {
        // A later request for this same color must still be able to retry.
        this.appliedColor = '';
      }
    }
    this.applying = false;
  }

  restoreDefaultStyle(context: common.UIAbilityContext): void {
    this.applyLightContentStyle(context, false);
  }

  applyVisibility(
    context: common.UIAbilityContext,
    visible: boolean,
    source: string,
    shouldApply: () => boolean
  ): Promise<boolean> {
    return window.getLastWindow(context)
      .then((mainWindow: window.Window) => {
        if (!shouldApply()) {
          return false;
        }
        if (source !== NOVEL_READER_STATUS_BAR_SOURCE) {
          return mainWindow.setSpecificSystemBarEnabled('status', visible, true)
            .then((): boolean => true);
        }
        const enabledBars: Array<'status' | 'navigation'> = visible ? ['status'] : [];
        return mainWindow.setWindowSystemBarEnable(enabledBars)
          .then(() => {
            if (!shouldApply()) {
              return false;
            }
            return mainWindow.setSpecificSystemBarEnabled('navigationIndicator', true, false)
              .then(() => {
                if (!shouldApply()) {
                  return false;
                }
                return mainWindow.setSpecificSystemBarEnabled('status', visible, false)
                  .then((): boolean => true);
              });
          });
      });
  }

  private applyStatusBarContentColor(
    context: common.UIAbilityContext,
    contentColor: string
  ): Promise<void> {
    return window.getLastWindow(context)
      .then((mainWindow: window.Window) => {
        const properties: window.SystemBarProperties = {
          statusBarColor: BROWSER_STATUS_BAR_TRANSPARENT_COLOR,
          statusBarContentColor: contentColor,
          isStatusBarLightIcon: contentColor === BROWSER_STATUS_BAR_LIGHT_CONTENT_COLOR
        };
        return mainWindow.setWindowSystemBarProperties(properties).then(() => {
          const applied = mainWindow.getWindowSystemBarProperties();
          if (applied.statusBarContentColor !== contentColor &&
            (this.pending === undefined || this.pending.color === contentColor)) {
            return mainWindow.setWindowSystemBarProperties(properties);
          }
          return Promise.resolve();
        });
      });
  }
}
