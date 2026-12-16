import { window } from '@kit.ArkUI';

const WINDOW_MOVE_THRESHOLD_VP: number = 4;

interface BrowserWindowMovePress {
  pointerId: number;
  isCursor: boolean;
  windowX: number;
  windowY: number;
}

interface BrowserLargeScreenWindowChromeBinding {
  leaseId: string;
  mainWindow: window.Window;
  integrated: boolean;
  movePress?: BrowserWindowMovePress;
  onIntegrationChange?: () => void;
}

/**
 * Native Window executor for the Large-Screen browser title bar.
 *
 * Presentation policy remains in BrowserLargeScreenPresentationViewModel.
 * This service only binds concrete main windows, hides/restores their system
 * title text region, and starts system window movement synchronously from
 * TouchType.Move after a press crosses the drag threshold.
 */
export class BrowserLargeScreenWindowChromeService {
  private bindings: Record<string, BrowserLargeScreenWindowChromeBinding | undefined> = {};
  private nextLeaseRevision: number = 0;

  registerWindow(windowId: string, mainWindow: window.Window, onIntegrationChange?: () => void): void {
    const normalizedWindowId = this.normalizeWindowId(windowId);
    const existing = this.bindings[normalizedWindowId];
    if (existing !== undefined && existing.mainWindow === mainWindow) {
      existing.onIntegrationChange = onIntegrationChange;
      return;
    }
    this.bindings[normalizedWindowId] = {
      leaseId: this.createLeaseId(),
      mainWindow: mainWindow,
      integrated: false,
      onIntegrationChange: onIntegrationChange
    };
  }

  rebindWindow(previousWindowId: string, nextWindowId: string, mainWindow: window.Window): void {
    const normalizedPreviousWindowId = this.normalizeWindowId(previousWindowId);
    const normalizedNextWindowId = this.normalizeWindowId(nextWindowId);
    const binding = this.bindings[normalizedPreviousWindowId];
    if (binding !== undefined) {
      binding.movePress = undefined;
    }
    if (normalizedPreviousWindowId === normalizedNextWindowId) {
      if (binding !== undefined) {
        binding.mainWindow = mainWindow;
      } else {
        this.registerWindow(normalizedNextWindowId, mainWindow);
      }
      return;
    }
    if (binding === undefined) {
      this.registerWindow(normalizedNextWindowId, mainWindow);
      return;
    }
    this.bindings = this.filterBindings(normalizedPreviousWindowId);
    binding.mainWindow = mainWindow;
    this.bindings[normalizedNextWindowId] = binding;
  }

  unregisterWindow(windowId: string): void {
    const normalizedWindowId = this.normalizeWindowId(windowId);
    this.bindings = this.filterBindings(normalizedWindowId);
  }

  activate(windowId: string): string {
    const normalizedWindowId = this.normalizeWindowId(windowId);
    const binding = this.bindings[normalizedWindowId];
    if (binding === undefined) {
      return '';
    }
    if (binding.integrated) {
      return binding.leaseId;
    }
    try {
      binding.mainWindow.setWindowDecorVisible(false);
      binding.integrated = true;
      this.notifyIntegrationChanged(binding);
      return binding.leaseId;
    } catch (_error) {
      binding.integrated = false;
      return '';
    }
  }

  restoreLease(leaseId: string): void {
    const binding = this.resolveBindingByLeaseId(leaseId);
    if (binding !== undefined) {
      binding.movePress = undefined;
    }
    if (binding === undefined || !binding.integrated) {
      return;
    }
    try {
      binding.mainWindow.setWindowDecorVisible(true);
    } catch (_error) {
      return;
    }
    binding.integrated = false;
    this.notifyIntegrationChanged(binding);
  }

  isIntegrated(windowId: string): boolean {
    return this.bindings[this.normalizeWindowId(windowId)]?.integrated === true;
  }

  cancelPendingMoveLease(leaseId: string): void {
    const binding = this.resolveBindingByLeaseId(leaseId);
    if (binding !== undefined) {
      binding.movePress = undefined;
    }
  }

  handleMoveTouchLease(leaseId: string, event: TouchEvent, enabled: boolean): void {
    const binding = this.resolveBindingByLeaseId(leaseId);
    if (binding === undefined) {
      return;
    }
    if (!enabled || !binding.integrated || event.type === TouchType.Up ||
      event.type === TouchType.Cancel || event.touches.length !== 1 || event.changedTouches.length === 0) {
      binding.movePress = undefined;
      return;
    }
    const touch = event.changedTouches[0];
    if (!Number.isFinite(touch.windowX) || !Number.isFinite(touch.windowY)) {
      binding.movePress = undefined;
      return;
    }
    if (event.type === TouchType.Down) {
      binding.movePress = {
        pointerId: touch.id,
        isCursor: event.source === SourceType.Mouse || event.sourceTool === SourceTool.MOUSE ||
          event.sourceTool === SourceTool.TOUCHPAD,
        windowX: touch.windowX,
        windowY: touch.windowY
      };
      return;
    }
    const press = binding.movePress;
    if (event.type !== TouchType.Move || press === undefined) {
      return;
    }
    if (touch.id !== press.pointerId) {
      binding.movePress = undefined;
      return;
    }
    const deltaX = touch.windowX - press.windowX;
    const deltaY = touch.windowY - press.windowY;
    if (deltaX * deltaX + deltaY * deltaY <= WINDOW_MOVE_THRESHOLD_VP * WINDOW_MOVE_THRESHOLD_VP) {
      return;
    }
    // Huawei's Window API permits Move after Down. Starting on Down makes even
    // a click enter native dragging, which can restore a maximized window.
    // Clear before handing off so subsequent Move events cannot start it twice.
    binding.movePress = undefined;
    void this.startWindowMove(binding.mainWindow, press);
  }

  private async startWindowMove(mainWindow: window.Window, press: BrowserWindowMovePress): Promise<void> {
    if (!canIUse('SystemCapability.Window.SessionManager')) {
      return;
    }
    try {
      // Invoke startMoving synchronously in onTouch, before yielding to any other work.
      if (!press.isCursor) {
        await mainWindow.startMoving();
        return;
      }
      // A fast first Move can already be far below the title bar. Keep the Down
      // point relative to this window when the system restores it from maximized.
      const context = mainWindow.getUIContext();
      const rect = mainWindow.getWindowProperties().windowRect;
      const xPx = Math.round(context.vp2px(press.windowX));
      const yPx = Math.round(context.vp2px(press.windowY));
      if (!Number.isFinite(xPx) || !Number.isFinite(yPx) || rect.width <= 0 || rect.height <= 0) {
        return;
      }
      await mainWindow.startMoving(
        Math.max(0, Math.min(xPx, rect.width - 1)),
        Math.max(0, Math.min(yPx, rect.height - 1))
      );
    } catch (_error) {
      // A transient window state must not cause a second, unanchored drag.
    }
  }

  private normalizeWindowId(windowId: string): string {
    const normalizedWindowId = windowId.trim();
    return normalizedWindowId.length > 0 ? normalizedWindowId : 'window-main';
  }

  private createLeaseId(): string {
    this.nextLeaseRevision += 1;
    return `large-screen-window-chrome-${this.nextLeaseRevision}`;
  }

  private filterBindings(
    excludedWindowId: string
  ): Record<string, BrowserLargeScreenWindowChromeBinding | undefined> {
    const filtered: Record<string, BrowserLargeScreenWindowChromeBinding | undefined> = {};
    Object.keys(this.bindings).forEach((windowId: string): void => {
      if (windowId !== excludedWindowId) {
        filtered[windowId] = this.bindings[windowId];
      }
    });
    return filtered;
  }

  private resolveBindingByLeaseId(leaseId: string): BrowserLargeScreenWindowChromeBinding | undefined {
    const normalizedLeaseId = leaseId.trim();
    if (normalizedLeaseId.length === 0) {
      return undefined;
    }
    const windowIds = Object.keys(this.bindings);
    for (let index = 0; index < windowIds.length; index += 1) {
      const binding = this.bindings[windowIds[index]];
      if (binding?.leaseId === normalizedLeaseId) {
        return binding;
      }
    }
    return undefined;
  }

  private notifyIntegrationChanged(binding: BrowserLargeScreenWindowChromeBinding): void {
    try {
      binding.onIntegrationChange?.();
    } catch (_error) {
    }
  }
}

export const sharedBrowserLargeScreenWindowChromeService: BrowserLargeScreenWindowChromeService =
  new BrowserLargeScreenWindowChromeService();
