import { BrowserDataScope, BrowserProfileId, SitePermissionRule } from '../../common/models/BrowserModels';
import { SiteIdentityService } from '../../services/web/SiteIdentityService';
import { SitePolicyService } from '../../services/web/SitePolicyService';
import { BrowserTabState } from '../tabs/TabManager';

export type BrowserPopupPromptAction = 'once' | 'always' | 'dismiss';

export interface BrowserPopupPromptState {
  id: number;
  visible: boolean;
  origin: string;
  sessionOnly: boolean;
  saving: boolean;
}

export interface BrowserPopupPermissionHost {
  activeTab: () => BrowserTabState | undefined;
  liveUrl: (tabId: string) => string;
  publish: (state: BrowserPopupPromptState) => void;
  toast: (message: ResourceStr) => void;
}

interface PopupSource {
  tabId: string;
  profileId: BrowserProfileId;
  dataScope: BrowserDataScope;
  origin: string;
}

interface PopupAttempt {
  source: PopupSource;
  destination: string;
  id: number;
}

interface PopupRetry {
  attempt: PopupAttempt;
  expiresAt: number;
}

export function hiddenPopupPrompt(): BrowserPopupPromptState {
  return { id: 0, visible: false, origin: '', sessionOnly: false, saving: false };
}

const POPUP_RETRY_MS: number = 60000;

// The native request has already been settled when the user sees the prompt. Only a
// fresh window.open can preserve the site's opener, form body and document state.
export class BrowserPopupPermissionCoordinator {
  private readonly identity: SiteIdentityService = new SiteIdentityService();
  private readonly policy: SitePolicyService;
  private readonly host: BrowserPopupPermissionHost;
  private nextId: number = 0;
  private pending?: PopupAttempt;
  private retry?: PopupRetry;
  private dismissed?: PopupSource;
  private saving: boolean = false;

  constructor(policy: SitePolicyService, host: BrowserPopupPermissionHost) {
    this.policy = policy;
    this.host = host;
  }

  ruleForRequest(tabId: string, targetUrl: string, now: number): SitePermissionRule {
    const source = this.source(tabId);
    if (source === undefined) {
      return 'ask';
    }
    const rule = this.readRule(source);
    if (rule === 'block') {
      this.reset(tabId);
      return 'block';
    }
    const destination = this.destination(targetUrl, source.origin);
    if (destination.length === 0) {
      return 'ask';
    }
    if (rule === 'allow') {
      this.reset(tabId);
      return 'allow';
    }
    const retry = this.retry;
    if (retry !== undefined) {
      if (now >= retry.expiresAt || !this.matches(retry.attempt.source, source)) {
        this.retry = undefined;
      } else if (retry.attempt.destination === destination) {
        this.retry = undefined;
        return 'allow';
      }
    }
    return 'ask';
  }

  didBlock(tabId: string, targetUrl: string): void {
    if (this.pending !== undefined) {
      return;
    }
    const source = this.source(tabId);
    if (source === undefined || this.matches(this.dismissed, source)) {
      return;
    }
    const destination = this.destination(targetUrl, source.origin);
    if (destination.length === 0) {
      return;
    }
    this.nextId += 1;
    const attempt: PopupAttempt = { source: source, destination: destination, id: this.nextId };
    this.publish(attempt);
    this.pending = attempt;
  }

  async respond(id: number, action: BrowserPopupPromptAction): Promise<void> {
    const attempt = this.pending;
    if (attempt === undefined || attempt.id !== id || this.saving) {
      return;
    }
    const source = attempt.source;
    if (!this.matches(source, this.source(source.tabId)) || this.readRule(source) !== 'ask') {
      this.reset();
      return;
    }
    if (action === 'dismiss') {
      this.dismissed = source;
      this.hide();
      return;
    }
    if (action === 'once') {
      this.retry = { attempt: attempt, expiresAt: Date.now() + POPUP_RETRY_MS };
      this.hide();
      this.host.toast($r('app.string.popup_retry_once'));
      return;
    }
    this.saving = true;
    this.publish(attempt);
    try {
      await this.policy.persistPermissionRuleForOrigins(
        [source.origin], ['popup'], 'allow', source.profileId, source.dataScope
      );
    } catch (_error) {
      if (this.pending === attempt) {
        this.saving = false;
        this.publish(attempt);
        this.host.toast($r('app.string.settings_site_info_permission_save_failed'));
      }
      return;
    }
    if (this.pending === attempt) {
      this.reset();
      this.host.toast($r('app.string.popup_retry_site'));
    }
  }

  reset(tabId?: string): void {
    if (tabId === undefined || this.retry?.attempt.source.tabId === tabId) {
      this.retry = undefined;
    }
    if (tabId === undefined || this.dismissed?.tabId === tabId) {
      this.dismissed = undefined;
    }
    if (this.pending !== undefined && (tabId === undefined || this.pending.source.tabId === tabId)) {
      this.hide();
    }
  }

  private hide(): void {
    this.pending = undefined;
    this.saving = false;
    this.host.publish(hiddenPopupPrompt());
  }

  private publish(attempt: PopupAttempt): void {
    this.host.publish({
      id: attempt.id,
      visible: true,
      origin: attempt.source.origin,
      sessionOnly: attempt.source.dataScope === 'session_ephemeral',
      saving: this.saving
    });
  }

  private readRule(source: PopupSource): SitePermissionRule {
    const settings = this.policy.getEffectiveSitePermissionSettings(source.origin, source.profileId, source.dataScope);
    return this.policy.getSitePermissionRule(settings, 'popup');
  }

  private source(tabId: string): PopupSource | undefined {
    const tab = this.host.activeTab();
    if (tab === undefined || tab.id !== tabId || tab.isHome) {
      return undefined;
    }
    // Never grant against pending URL/address-bar text or inherit an opener from an opaque document.
    const origin = this.webOrigin(this.host.liveUrl(tabId));
    if (origin.length === 0 || origin !== this.webOrigin(tab.url)) {
      return undefined;
    }
    return {
      tabId: tab.id,
      profileId: tab.profileId,
      dataScope: tab.privacyMode === 'private' ? 'session_ephemeral' : tab.dataScope,
      origin: origin
    };
  }

  private matches(left: PopupSource | undefined, right: PopupSource | undefined): boolean {
    return left !== undefined && right !== undefined && left.tabId === right.tabId && left.origin === right.origin &&
      left.profileId === right.profileId && left.dataScope === right.dataScope;
  }

  private webOrigin(value: string): string {
    return /^https?:\/\//i.test(value) ? this.identity.resolve(value).primaryOrigin : '';
  }

  private destination(targetUrl: string, origin: string): string {
    const url = targetUrl.trim();
    if (url.length === 0 || /^about:blank([?#]|$)/i.test(url)) {
      return 'about:blank';
    }
    if (/^blob:/i.test(url) && this.webOrigin(url.substring(5)) === origin) {
      return 'blob';
    }
    if (/^data:application\/pdf[;,]/i.test(url)) {
      return 'pdf';
    }
    // External app schemes, local files and script URLs are never covered by a popup exception.
    return this.webOrigin(url);
  }
}
