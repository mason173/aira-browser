import { resolveSplitToolbarWebReserve } from './BrowserToolbarChromeStylePolicy';

/** One snapshot of the rows actually mounted for this window, in layout vp. */
export interface BrowserWebViewportFrameInput {
  hostHeightPx: number;
  fullViewport: boolean;
  largeScreenShellActive: boolean;
  nativeVideoTakeoverActive: boolean;
  // A zero reserve is still a Web App. Only undefined means browser chrome.
  webAppTopInsetVp?: number;
  splitFrameActive: boolean;
  dockActive: boolean;
  barsCollapsed: boolean;
  addressBarCollapsed: boolean;
  statusBarVisible: boolean;
  statusBarStripVp: number;
  stackedChromeHeightVp: number;
  contentGapVp: number;
  addressRowSafeInsetVp: number;
  bottomRowSafeInsetVp: number;
  bottomBlockHeightVp: number;
  systemBottomInsetVp: number;
}

export interface BrowserWebViewportLayerLayoutInput {
  hostHeightPx: number;
  visualTopInsetPx: number;
  visualBottomInsetPx?: number;
  fullViewport: boolean;
  largeScreenShellActive: boolean;
  nativeVideoTakeoverActive: boolean;
}

export interface BrowserWebViewportPresentationState {
  hostHeightPx: number;
  reservedBottomInsetPx: number;
  topSafeOverlayHeightPx: number;
  contentTopPx: number;
  contentHeightPx: number;
  fillParentHeight: boolean;
  barsCollapsed: boolean;
  addressBarCollapsed: boolean;
}

export interface BrowserWebViewportPresentationUpdateInput {
  current: BrowserWebViewportPresentationState;
  next: BrowserWebViewportPresentationState;
}

export class BrowserWebViewportCoordinator {
  /** Browser rows and the native Web viewport must agree even when only the surface changes. */
  static resolveFrame(input: BrowserWebViewportFrameInput): BrowserWebViewportPresentationState {
    const webApp = input.webAppTopInsetVp !== undefined;
    const largeScreenShell = input.largeScreenShellActive && !webApp;
    const browserChrome = !webApp && !largeScreenShell && !input.nativeVideoTakeoverActive && !input.fullViewport;
    const split = browserChrome && input.splitFrameActive;
    const rowsPainted = split && !input.barsCollapsed;
    const addressBarCollapsed = split && !input.dockActive && input.addressBarCollapsed;
    const rows = resolveSplitToolbarWebReserve({
      statusBarVisible: input.statusBarVisible,
      statusBarStripVp: input.statusBarStripVp,
      // Floating immersion hides the entire overlay. Split rows can still be painted.
      stackedChromeHeightVp: input.statusBarVisible || split ? input.stackedChromeHeightVp : 0,
      contentGapVp: input.contentGapVp,
      addressRowSafeInsetVp: input.addressRowSafeInsetVp,
      bottomRowSafeInsetVp: input.bottomRowSafeInsetVp,
      addressRowPainted: rowsPainted && !input.dockActive && !addressBarCollapsed,
      bottomRowPainted: rowsPainted,
      bottomBlockHeightVp: input.bottomBlockHeightVp
    });
    const frame = BrowserWebViewportCoordinator.resolveLayerLayout({
      hostHeightPx: input.hostHeightPx,
      visualTopInsetPx: input.webAppTopInsetVp ?? rows.topVp,
      visualBottomInsetPx: browserChrome ? Math.max(input.systemBottomInsetVp, rows.bottomVp) : 0,
      fullViewport: input.fullViewport,
      largeScreenShellActive: largeScreenShell,
      nativeVideoTakeoverActive: input.nativeVideoTakeoverActive
    });
    frame.barsCollapsed = split && input.barsCollapsed;
    frame.addressBarCollapsed = addressBarCollapsed;
    return frame;
  }

  static resolveLayerLayout(input: BrowserWebViewportLayerLayoutInput): BrowserWebViewportPresentationState {
    const availableHeightPx = Math.max(1, Math.ceil(input.hostHeightPx));
    const fillParentHeight = input.largeScreenShellActive || input.nativeVideoTakeoverActive;
    const topInsetPx = input.fullViewport || fillParentHeight ? 0 : Math.max(0, Math.ceil(input.visualTopInsetPx));
    const bottomInsetPx = input.fullViewport || fillParentHeight ? 0 :
      Math.min(availableHeightPx - 1, Math.max(0, Math.ceil(input.visualBottomInsetPx ?? 0)));
    // Reserve space outside the native viewport. From here on top immersion uses
    // exactly the same geometry as an ordinary screen of this shorter height.
    const hostHeightPx = availableHeightPx - bottomInsetPx;
    const contentHeightPx = input.fullViewport ? hostHeightPx : Math.max(1, hostHeightPx - topInsetPx);
    return {
      hostHeightPx,
      reservedBottomInsetPx: bottomInsetPx,
      topSafeOverlayHeightPx: topInsetPx,
      contentTopPx: topInsetPx,
      contentHeightPx,
      barsCollapsed: false,
      addressBarCollapsed: false,
      fillParentHeight
    };
  }

  static resolvePresentation(input: BrowserWebViewportLayerLayoutInput): BrowserWebViewportPresentationState {
    return BrowserWebViewportCoordinator.resolveLayerLayout(input);
  }

  static resolvePresentationUpdate(
    input: BrowserWebViewportPresentationUpdateInput
  ): BrowserWebViewportPresentationState {
    if (input.current.hostHeightPx === input.next.hostHeightPx &&
      input.current.reservedBottomInsetPx === input.next.reservedBottomInsetPx &&
      input.current.topSafeOverlayHeightPx === input.next.topSafeOverlayHeightPx &&
      input.current.contentTopPx === input.next.contentTopPx &&
      input.current.contentHeightPx === input.next.contentHeightPx &&
      input.current.barsCollapsed === input.next.barsCollapsed &&
      input.current.addressBarCollapsed === input.next.addressBarCollapsed &&
      input.current.fillParentHeight === input.next.fillParentHeight) {
      return input.current;
    }
    return input.next;
  }
}
