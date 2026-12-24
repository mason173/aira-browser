export const TRANSLATION_RUNTIME_NAME: string = '__aira_translation__';
export const TRANSLATION_RUNTIME_VERSION: string = 'wrapper_cache_v23_scroll_idle';
export const TRANSLATION_RUNTIME_MISSING: string = 'not_installed';

export class WebpageTranslationRuntimeProtocolScriptService {
  // The controller survives navigation. Check the receiving document in the same JS turn as the command.
  private command(expression: string): string {
    return `(r => r?.installed === true && r.runtimeVersion === '${TRANSLATION_RUNTIME_VERSION}' ? (${expression}) : '${TRANSLATION_RUNTIME_MISSING}')(window.${TRANSLATION_RUNTIME_NAME})`;
  }

  buildExtractVisibleBatchScript(limitNodes: number, limitChars: number): string {
    return this.command(`r.extractVisibleBatch?.(${limitNodes}, ${limitChars}) || ''`);
  }

  buildExtractPageQueueScript(limitNodes: number, limitChars: number, maxItemChars: number): string {
    return this.command(`r.extractPageQueue?.(${limitNodes}, ${limitChars}, ${maxItemChars}) || ''`);
  }

  buildExtractPendingBatchScript(limitNodes: number, limitChars: number): string {
    return this.command(`r.extractPendingBatch?.(${limitNodes}, ${limitChars}) || ''`);
  }

  buildApplyTranslationsScript(payloadJson: string): string {
    return this.command(`r.applyTranslations?.(${JSON.stringify(payloadJson)})`);
  }

  buildMarkLoadingScript(payloadJson: string): string {
    return this.command(`r.markLoading?.(${JSON.stringify(payloadJson)})`);
  }

  buildClearLoadingScript(payloadJson: string): string {
    return this.command(`r.clearLoading?.(${JSON.stringify(payloadJson)})`);
  }

  buildMarkFailedScript(payloadJson: string): string {
    return this.command(`r.markFailed?.(${JSON.stringify(payloadJson)})`);
  }

  buildClearTransientStatesScript(): string {
    return this.command('r.clearTransientStates?.()');
  }

  buildConfigureCacheScript(namespace: string): string {
    return this.command(`r.configureCache?.(${JSON.stringify(namespace)})`);
  }

  buildRestoreOriginalsScript(): string {
    return this.command('r.restoreOriginals?.()');
  }

  buildShowBilingualTranslationsScript(): string {
    return this.command('r.showBilingualTranslations?.()');
  }

  buildShowTranslationOnlyScript(): string {
    return this.command('r.showTranslationOnly?.()');
  }

  buildClearScript(): string {
    return this.command('r.clear?.()');
  }

  buildStartObserverScript(debounceMs: number): string {
    return this.command(`r.installSpaHooks(), r.startObserver(${debounceMs}) === 'observer_started' ? ${this.signals()} : ''`);
  }

  buildStopObserverScript(): string {
    return this.command('r.stopObserver?.()');
  }

  buildGetSignalVersionsScript(): string {
    return this.command(this.signals());
  }

  private signals(): string {
    return "r.getRouteSignalVersion() + '|' + r.getPageSignalVersion()";
  }
}
