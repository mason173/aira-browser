// Desktop notifications should read as compact status cards instead of a
// toolbar-spanning banner. Narrow windows still use their available width.
export const BROWSER_TOP_FLOATING_PROMPT_MAX_WIDTH_VP: number = 480;
export const EXTERNAL_NAVIGATION_PROMPT_HEIGHT_VP: number = 64;
const EXTERNAL_NAVIGATION_PROMPT_GAP_VP: number = 12;

export interface ExternalNavigationPromptPlacement {
  viewportHeightVp: number;
  safeBottomVp: number;
  keyboardVp: number;
  reservedBottomVp: number;
  toolbarOverlapVp: number;
}

export interface BrowserTopFloatingPromptLayoutInput {
  containerWidthVp: number;
  horizontalMarginVp: number;
}

export interface BrowserTopFloatingPromptLayoutState {
  surfaceWidthVp: number;
  surfaceLeftVp: number;
}

/**
 * Owns responsive sizing for shared prompts and bottom placement for app requests.
 *
 * Narrow containers retain the existing edge margins. Wider desktop
 * containers cap the prompt width and center it without changing the prompt
 * content, actions, queueing, or animation ownership.
 */
export class BrowserTopFloatingPromptLayoutViewModel {
  resolveExternalNavigationTopVp(input: ExternalNavigationPromptPlacement, minimumTopVp: number): number {
    return this.resolveBottomPromptTopVp(input, minimumTopVp, EXTERNAL_NAVIGATION_PROMPT_HEIGHT_VP);
  }

  resolveBottomPromptTopVp(input: ExternalNavigationPromptPlacement, minimumTopVp: number, heightVp: number): number {
    // These measurements share the window's bottom edge, including split and docked toolbars.
    const occupied = Math.max(
      this.normalizeNonNegativeDimension(input.safeBottomVp),
      this.normalizeNonNegativeDimension(input.keyboardVp),
      this.normalizeNonNegativeDimension(input.reservedBottomVp),
      this.normalizeNonNegativeDimension(input.toolbarOverlapVp)
    );
    const bottom = this.normalizeNonNegativeDimension(input.viewportHeightVp) - occupied;
    return Math.max(this.normalizeNonNegativeDimension(minimumTopVp),
      bottom - heightVp - EXTERNAL_NAVIGATION_PROMPT_GAP_VP);
  }

  resolve(input: BrowserTopFloatingPromptLayoutInput): BrowserTopFloatingPromptLayoutState {
    const containerWidthVp = this.normalizeNonNegativeDimension(input.containerWidthVp);
    const horizontalMarginVp = this.normalizeNonNegativeDimension(input.horizontalMarginVp);
    if (containerWidthVp <= 0) {
      return {
        surfaceWidthVp: 0,
        surfaceLeftVp: horizontalMarginVp
      };
    }
    const availableWidthVp = Math.max(1, containerWidthVp - horizontalMarginVp * 2);
    const surfaceWidthVp = Math.min(BROWSER_TOP_FLOATING_PROMPT_MAX_WIDTH_VP, availableWidthVp);
    return {
      surfaceWidthVp: surfaceWidthVp,
      surfaceLeftVp: Math.max(horizontalMarginVp, (containerWidthVp - surfaceWidthVp) / 2)
    };
  }

  private normalizeNonNegativeDimension(value: number): number {
    if (!Number.isFinite(value) || value <= 0) {
      return 0;
    }
    return value;
  }
}
