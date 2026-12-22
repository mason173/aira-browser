import { AdBlockRepository } from '../../data/adblock/AdBlockRepository';
import urlUtils from '@ohos.url';
import { isRestrictedWebDocument } from '../../services/web/WebDocumentInjectionPolicy';
import { AdBlockCosmeticInjectionService } from '../../services/adblock/AdBlockCosmeticInjectionService';
import { AdBlockCosmeticRuntimeScriptService } from '../../services/adblock/AdBlockCosmeticRuntimeScriptService';
import { AdBlockCosmeticDiscoveryRuntimeScriptService } from '../../services/adblock/AdBlockCosmeticDiscoveryRuntimeScriptService';
import { AdBlockRustCosmeticResourceAdapterService } from '../../services/adblock/AdBlockRustCosmeticResourceAdapterService';
import { AdBlockPolicyService } from '../../services/adblock/AdBlockPolicyService';
import { BrowserTabState } from '../tabs/TabManager';
import { AdBlockDocumentStartScriptProvider } from './AdBlockDocumentStartScriptProviderRegistry';
import { AdBlockRuntimeGenerationCoordinator } from './AdBlockRuntimeGenerationCoordinator';

export class AdBlockDocumentStartCoordinator implements AdBlockDocumentStartScriptProvider {
  private repository: AdBlockRepository;
  private runtimeGeneration: AdBlockRuntimeGenerationCoordinator;
  private cosmeticRuntimeScriptService: AdBlockCosmeticRuntimeScriptService = new AdBlockCosmeticRuntimeScriptService();
  private discoveryRuntimeScriptService: AdBlockCosmeticDiscoveryRuntimeScriptService =
    new AdBlockCosmeticDiscoveryRuntimeScriptService();
  private cosmeticResourceAdapter: AdBlockRustCosmeticResourceAdapterService =
    new AdBlockRustCosmeticResourceAdapterService();
  private policyService: AdBlockPolicyService = new AdBlockPolicyService();

  constructor(repository: AdBlockRepository) {
    this.repository = repository;
    this.runtimeGeneration = AdBlockRuntimeGenerationCoordinator.forRepository(repository);
  }

  buildForTab(tab: BrowserTabState): ScriptItem[] {
    const settings = this.repository.getSettings();
    if (!settings.preferences.enabled) {
      return [];
    }
    AdBlockCosmeticInjectionService.noteDocumentStartScriptsPrepared();
    const targetUrl = tab.pendingUrl.trim().length > 0 ? tab.pendingUrl : tab.url;
    if (isRestrictedWebDocument(targetUrl)) {
      // Retain the guarded bootstrap for redirects away from the login document.
      return [this.discoveryRuntimeScriptService.buildDocumentStartScriptItem()];
    }
    const host = this.resolveHost(targetUrl);
    const allowlisted = this.policyService.isHostAllowlisted(settings, host, tab.profileId);
    const resources = allowlisted ? undefined : this.runtimeGeneration.resolveNativeCosmeticResources(targetUrl);
    const scriptletScript = resources?.injectedScript.trim() ?? '';
    const scriptletScriptItem: ScriptItem | undefined = scriptletScript.length <= 0
      ? undefined
      : {
        script: this.cosmeticRuntimeScriptService.buildInjectedScriptExecutionScript(
          scriptletScript,
          host,
          targetUrl
        ),
        scriptRules: [urlUtils.URL.parseURL(targetUrl).origin]
      };
    const scriptItems: ScriptItem[] = [];
    if (resources !== undefined && host.length > 0) {
      const cosmeticPlan = this.cosmeticResourceAdapter.buildExecutionPlan(resources);
      if (cosmeticPlan.cssSelectors.length > 0) {
        // ArkWeb document-start runs after the root exists and before the page content loads.
        // Keep this pass to Rust-selected CSS; page-end still discovers generic class/id rules
        // and installs the bounded procedural runtime.
        scriptItems.push({
          script: this.cosmeticRuntimeScriptService.buildDocumentStartCssInjectionScript(
            cosmeticPlan.cssSelectors,
            targetUrl
          ),
          scriptRules: [urlUtils.URL.parseURL(targetUrl).origin]
        });
      }
    }
    if (scriptletScriptItem !== undefined) {
      scriptItems.push(scriptletScriptItem);
    }
    // A redirect can change the destination after this array was built. The bridge resolves the
    // calling document's URL and policy again, including redirects out of an allowlisted origin.
    scriptItems.push(this.discoveryRuntimeScriptService.buildDocumentStartScriptItem());
    return scriptItems;
  }

  buildCacheKey(tab: BrowserTabState): string {
    const settings = this.repository.getSettings();
    const targetUrl = tab.pendingUrl.trim().length > 0 ? tab.pendingUrl.trim() : tab.url.trim();
    const host = this.resolveHost(targetUrl);
    const allowlisted = this.policyService.isHostAllowlisted(settings, host, tab.profileId);
    return [
      'adblock-document-start-v5',
      settings.updatedAt,
      settings.preferences.enabled ? 'enabled' : 'disabled',
      settings.lastRuleUpdateAt,
      this.runtimeGeneration.getRuntimeRefreshGeneration(),
      tab.profileId,
      targetUrl,
      allowlisted ? 'allowlisted' : 'filtered'
    ].join('|');
  }

  private resolveHost(url: string): string {
    try {
      return urlUtils.URL.parseURL(url).hostname.trim().toLowerCase();
    } catch (_error) {
      return '';
    }
  }
}
