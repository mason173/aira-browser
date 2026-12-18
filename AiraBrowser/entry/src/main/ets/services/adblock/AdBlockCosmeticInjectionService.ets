import { webview } from '@kit.ArkWeb';
import {
  AdBlockCosmeticExecutionPlan,
  AdBlockCosmeticExecutionRule,
  AdBlockCosmeticSelectorCandidates
} from './AdBlockCosmeticExecutionModels';
import { AdBlockCosmeticRuntimeScriptService } from './AdBlockCosmeticRuntimeScriptService';
import { AdBlockCosmeticDiscoveryRuntimeScriptService } from './AdBlockCosmeticDiscoveryRuntimeScriptService';

export interface AdBlockCosmeticInjectionSummary {
  injectedSelectorCount: number;
  hiddenElementCount: number;
  placeholderCollapsedCount: number;
  totalActionCount: number;
  hiddenClickRectCount: number;
  guardListenerCount: number;
  selectors: string[];
  skipped: boolean;
  reason: string;
}

export class AdBlockCosmeticInjectionService {
  // A registered script can survive redirects, a controller handoff or a
  // back/forward restore. Once filtering could have run, always clean up.
  private static mayNeedCleanup: boolean = false;
  private runtimeScriptService: AdBlockCosmeticRuntimeScriptService = new AdBlockCosmeticRuntimeScriptService();
  private discoveryScriptService: AdBlockCosmeticDiscoveryRuntimeScriptService =
    new AdBlockCosmeticDiscoveryRuntimeScriptService();

  static noteDocumentStartScriptsPrepared(): void {
    AdBlockCosmeticInjectionService.mayNeedCleanup = true;
  }

  async installDiscoveryForPage(controller: webview.WebviewController | undefined): Promise<void> {
    if (controller === undefined) {
      return;
    }
    AdBlockCosmeticInjectionService.mayNeedCleanup = true;
    try {
      await controller.runJavaScript(this.discoveryScriptService.buildDocumentStartScriptItem().script);
    } catch (_error) {
    }
  }

  async collectSelectorCandidates(
    controller: webview.WebviewController | undefined
  ): Promise<AdBlockCosmeticSelectorCandidates> {
    if (controller === undefined) {
      return { classes: [], ids: [] };
    }
    try {
      const rawResult = await controller.runJavaScript(
        this.runtimeScriptService.buildSelectorCandidateCollectionScript()
      );
      return this.runtimeScriptService.parseSelectorCandidates(rawResult);
    } catch (_error) {
      return { classes: [], ids: [] };
    }
  }

  async executeInjectedScript(
    controller: webview.WebviewController | undefined,
    injectedScript: string,
    pageUrl: string = ''
  ): Promise<void> {
    if (controller === undefined || injectedScript.trim().length <= 0) {
      return;
    }
    AdBlockCosmeticInjectionService.mayNeedCleanup = true;
    try {
      await controller.runJavaScript(
        this.runtimeScriptService.buildInjectedScriptExecutionScript(injectedScript, '', pageUrl)
      );
    } catch (_error) {
    }
  }

  async injectForPage(
    controller: webview.WebviewController | undefined,
    pageUrl: string,
    plan: AdBlockCosmeticExecutionPlan,
    enabledForPage: boolean
  ): Promise<AdBlockCosmeticInjectionSummary> {
    if (controller === undefined) {
      return this.skipped('missing_controller');
    }
    if (!enabledForPage) {
      await this.clearForPage(controller, pageUrl);
      return this.skipped('disabled');
    }
    if (plan.skipped) {
      await this.clearForPage(controller, pageUrl);
      return this.skipped(plan.reason);
    }
    let rawResult = '';
    const script = this.runtimeScriptService.buildInjectionScript(plan.rules, plan.cssSelectors, pageUrl);
    AdBlockCosmeticInjectionService.mayNeedCleanup = true;
    try {
      rawResult = await controller.runJavaScript(script);
    } catch (_error) {
      return this.skipped('injection_failed');
    }
    const runtimeResult = this.runtimeScriptService.parseRuntimeResult(rawResult);
    return {
      injectedSelectorCount: plan.cssSelectors.length,
      hiddenElementCount: runtimeResult.hiddenElementCount,
      placeholderCollapsedCount: runtimeResult.placeholderCollapsedCount,
      totalActionCount: runtimeResult.totalActionCount,
      hiddenClickRectCount: runtimeResult.hiddenClickRectCount,
      guardListenerCount: runtimeResult.guardListenerCount,
      selectors: plan.rules.map((rule: AdBlockCosmeticExecutionRule) => this.describeRule(rule)),
      skipped: false,
      reason: ''
    };
  }

  async clearForPage(controller: webview.WebviewController | undefined, pageUrl: string = ''): Promise<void> {
    if (controller === undefined || !AdBlockCosmeticInjectionService.mayNeedCleanup) {
      return;
    }
    try {
      await controller.runJavaScript(this.runtimeScriptService.buildClearScript(pageUrl));
    } catch (_error) {
    }
  }

  private describeRule(rule: AdBlockCosmeticExecutionRule): string {
    if (rule.action === 'remove') {
      return `${rule.selector}:remove()`;
    }
    if (rule.action === 'style') {
      return `${rule.selector}:style(${rule.value})`;
    }
    if (rule.action === 'remove-attr') {
      return `${rule.selector}:remove-attr(${rule.value})`;
    }
    if (rule.action === 'remove-class') {
      return `${rule.selector}:remove-class(${rule.value})`;
    }
    return rule.selector;
  }

  private skipped(reason: string): AdBlockCosmeticInjectionSummary {
    return {
      injectedSelectorCount: 0,
      hiddenElementCount: 0,
      placeholderCollapsedCount: 0,
      totalActionCount: 0,
      hiddenClickRectCount: 0,
      guardListenerCount: 0,
      selectors: [],
      skipped: true,
      reason: reason
    };
  }
}
