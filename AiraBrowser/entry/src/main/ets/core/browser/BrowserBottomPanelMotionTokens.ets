import { curves } from '@kit.ArkUI';

export const BROWSER_BOTTOM_PANEL_MOTION_DURATION_MS: number = 180;
export const BROWSER_BOTTOM_CHROME_MORPH_DURATION_MS: number = 280;
export const BROWSER_BOTTOM_PANEL_MIDDLE_SNAP_DURATION_MS: number = 220;
export const BROWSER_BOTTOM_PANEL_PEEK_TO_LOW_ANIMATION_DURATION_MS: number = 320;
export const BROWSER_BOTTOM_PANEL_COLLAPSE_TO_PEEK_ANIMATION_DURATION_MS: number = 170;
export const BROWSER_BOTTOM_PANEL_FLOATING_CONTENT_EXIT_DURATION_MS: number = 110;
export const BROWSER_BOTTOM_PANEL_FLOATING_CONTENT_EXIT_BARRIER_MS: number =
  BROWSER_BOTTOM_PANEL_FLOATING_CONTENT_EXIT_DURATION_MS + 16;
export const BROWSER_SEARCH_BACKDROP_FULL_PROGRESS_DISTANCE: number = 180;
export const BROWSER_BOTTOM_PANEL_FLOATING_CONTENT_REVEAL_DISTANCE: number = 120;

export function resolveBrowserBottomPanelMotionCurve(): ICurve {
  return curves.springMotion(0.5, 0.72);
}

export function resolveBrowserBottomChromeCrossfadeCurve(): ICurve {
  // Opacity must reach its endpoint once, even when the user reverses a scroll.
  return curves.cubicBezierCurve(0.2, 0, 0.2, 1);
}

// Sample just the two intermediate poses and the destination. ArkUI interpolates the
// transforms between them. Match the slopes at the joins so the address never pauses.
export function buildBrowserBottomChromeMorphKeyframes(
  target: number,
  apply: (progress: number) => void
): KeyframeState[] {
  const start = 1 - target;
  const distance = target - start;
  const accelerationMs = 96;
  const handoffMs = 60;
  return [
    { duration: accelerationMs, curve: curves.cubicBezierCurve(0.33, 0, 0.67, 0.472),
      event: () => apply(start + distance / 3) },
    { duration: handoffMs, curve: curves.cubicBezierCurve(0.33, 0.33, 0.67, 0.67),
      event: () => apply(start + 2 * distance / 3) },
    { duration: BROWSER_BOTTOM_CHROME_MORPH_DURATION_MS - accelerationMs - handoffMs,
      curve: curves.cubicBezierCurve(0.3, 0.62, 0.52, 1), event: () => apply(target) }
  ];
}

export function resolveBrowserBottomPanelMiddleSnapCurve(): ICurve {
  return curves.springMotion(0.38, 0.78);
}

export function resolveBrowserBottomPanelFastExitCurve(): Curve {
  return Curve.FastOutSlowIn;
}
