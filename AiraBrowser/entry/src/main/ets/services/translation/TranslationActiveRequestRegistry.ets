/** Tracks translation handles through logical cancellation until each native request settles. */

/** One in-flight translation request, reduced to the single capability this registry needs: destroying it once. */
export class TranslationRequestHandle {
  private readonly destroyAction: () => void;
  private destroyed: boolean = false;

  private readonly abandonAction?: () => void;

  constructor(destroyAction: () => void, abandonAction?: () => void) {
    this.abandonAction = abandonAction;
    this.destroyAction = destroyAction;
  }

  markAbandoned(): void {
    this.abandonAction?.();
  }

  /** Destroys the underlying request, at most once across the handle's lifetime. */
  destroyOnce(): void {
    if (this.destroyed) {
      return;
    }
    this.destroyed = true;
    this.destroyAction();
  }
}

export class TranslationActiveRequestRegistry {
  private active: TranslationRequestHandle[] = [];
  private abandoned: TranslationRequestHandle[] = [];

  /** Records a request that has just started. */
  track(handle: TranslationRequestHandle): void {
    this.active.push(handle);
  }

  /** Retain handles after a cancelled batch until the owning promises settle. */
  abandon(): void {
    for (const handle of this.active) {
      handle.markAbandoned();
      this.abandoned.push(handle);
    }
    this.active = [];
  }

  /**
   * The request has settled: destroy it, exactly once, whether or not the batch was abandoned in the meantime.
   *
   * Calls after the first are a no-op, so a request that was already destroyed cannot be destroyed twice.
   */
  settle(handle: TranslationRequestHandle): void {
    const activeIndex = this.active.indexOf(handle);
    if (activeIndex >= 0) {
      this.active.splice(activeIndex, 1);
      handle.destroyOnce();
      return;
    }
    const abandonedIndex = this.abandoned.indexOf(handle);
    if (abandonedIndex >= 0) {
      this.abandoned.splice(abandonedIndex, 1);
      handle.destroyOnce();
    }
  }
}
