import { BusinessError, deviceInfo } from '@kit.BasicServicesKit';
import { webview } from '@kit.ArkWeb';
import { fileIo } from '@kit.CoreFileKit';
import { AppRuntimeContext } from '../../app/runtime/AppRuntimeContext';

// Earlier releases store Cookies under cache/web. Keep only weak references
// to regular Web instances so a closed tab can never be kept alive for cleanup.
const SEPARATE_COOKIE_STORAGE_API: number = 26;
const RECENT_CONTROLLERS: number = 8;
let controllers: WeakRef<webview.WebviewController>[] = [];

export function rememberRegularWebController(controller: webview.WebviewController, incognito: boolean): void {
  if (incognito) {
    return;
  }
  controllers = controllers.filter((entry: WeakRef<webview.WebviewController>): boolean => {
    const current = entry.deref();
    return current !== undefined && current !== controller;
  });
  controllers.unshift(new WeakRef(controller));
  if (controllers.length > RECENT_CONTROLLERS) {
    controllers.pop();
  }
}

// The storage change landed partway through API 26. Check only for the
// absence of the old file. Permission and I/O failures are not evidence of it.
async function hasSeparateCookieStorage(): Promise<boolean> {
  if (deviceInfo.sdkApiVersion < SEPARATE_COOKIE_STORAGE_API) {
    return false;
  }
  try {
    const root = AppRuntimeContext.getApplicationContext().cacheDir;
    await fileIo.lstat(`${root}/web/Cookies`);
    return false;
  } catch (error) {
    return (error as BusinessError).code === 13900002;
  }
}

// Only invoked after a user-requested clear. Never fall back to removing a
// directory, or to a wider clear if an old controller has detached.
export async function clearWebResourceCache(
  controller?: webview.WebviewController,
  clearCookies: boolean = false
): Promise<boolean> {
  if (controller !== undefined) {
    controller.removeCache(true);
    return true;
  }
  if (clearCookies || await hasSeparateCookieStorage()) {
    webview.WebviewController.removeAllCache(true);
    return true;
  }
  for (const entry of controllers) {
    const current = entry.deref();
    if (current !== undefined) {
      try {
        current.removeCache(true);
        return true;
      } catch (_error) {
        // A detached Web controller can still be awaiting garbage collection.
      }
    }
  }
  return false;
}
