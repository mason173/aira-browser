import { BrowserLaunchPayload } from '../../app/runtime/BrowserWindowRuntime';
import { resolveAppResourceText } from '../../core/resources/AppResourceText';
import { BrowserCreateTabOptions, BrowserTabState } from '../../core/tabs/TabManager';
import { DesktopWebEntryRecord } from '../../data/webapps/WebAppInstallModels';
import {
  TabReusePolicyService,
  TabReuseMatchReason
} from '../tabs/TabReusePolicyService';

export type DesktopWebEntryLaunchAction = 'invalid' | 'activate_existing_tab' | 'open_launch_url';

export interface DesktopWebEntryLaunchPlan {
  action: DesktopWebEntryLaunchAction;
  targetUrl: string;
  tabId: string;
  options: BrowserCreateTabOptions;
  reuseReason: TabReuseMatchReason;
  message: string;
}

export class DesktopWebEntryLaunchService {
  private tabReusePolicyService: TabReusePolicyService = new TabReusePolicyService();

  buildPlan(
    payload: BrowserLaunchPayload,
    record: DesktopWebEntryRecord | undefined,
    tabs: BrowserTabState[],
    activeTabId: string
  ): DesktopWebEntryLaunchPlan {
    const shortcut = payload.shortcut;
    if (shortcut === undefined) {
      return this.buildInvalidPlan();
    }
    const targetUrl = this.resolveLaunchUrl(record, payload.uri);
    if (targetUrl.length === 0) {
      return this.buildInvalidPlan();
    }
    // The resume URL changes on navigation. A tab belongs to the configured
    // launch address that created it, even after redirects or a later edit.
    const launchUrl = record?.launchUrl.trim() ?? '';
    const launchContext = this.tabReusePolicyService.buildDesktopWebEntryLaunchContext(
      shortcut.shortcutId,
      launchUrl.length > 0 ? launchUrl : targetUrl,
      record?.launchRevision ?? 0
    );
    const options: BrowserCreateTabOptions = {
      profileId: payload.profileId,
      privacyMode: payload.privacyMode,
      dataScope: payload.dataScope,
      launchContext: launchContext,
      openSource: 'external'
    };
    const entryScopedTabs = tabs.filter((tab: BrowserTabState) => {
      return tab.launchContext.sourceType === 'desktop_web_entry' &&
        launchContext.sourceId.length > 0 &&
        tab.launchContext.sourceId === launchContext.sourceId &&
        tab.launchContext.key === launchContext.key &&
        tab.launchContext.sourceUrl === launchContext.sourceUrl;
    });
    const reusable = this.tabReusePolicyService.findReusableTab(entryScopedTabs, {
      targetUrl: targetUrl,
      activeTabId: '',
      boundary: {
        profileId: payload.profileId,
        privacyMode: payload.privacyMode,
        dataScope: payload.dataScope
      },
      launchContext: launchContext
    });
    if (reusable.tab !== undefined) {
      return {
        action: 'activate_existing_tab',
        targetUrl: targetUrl,
        tabId: reusable.tab.id,
        options: options,
        reuseReason: reusable.reason,
        message: resolveAppResourceText($r('app.string.desktop_shortcut_returned'))
      };
    }
    return {
      action: 'open_launch_url',
      targetUrl: targetUrl,
      tabId: activeTabId,
      options: options,
      reuseReason: 'none',
      message: payload.action.length > 0
        ? resolveAppResourceText($r('app.string.browser_browser_window_launch_application_008'))
        : resolveAppResourceText($r('app.string.desktop_shortcut_opening'))
    };
  }

  private resolveLaunchUrl(record: DesktopWebEntryRecord | undefined, payloadUrl: string): string {
    const currentUrl = record?.currentUrl.trim() ?? '';
    if (record?.installState === 'installed' && currentUrl.length > 0) {
      return currentUrl;
    }
    const recordUrl = record?.launchUrl.trim() ?? '';
    if (recordUrl.length > 0) {
      return recordUrl;
    }
    return payloadUrl.trim();
  }

  private buildInvalidPlan(): DesktopWebEntryLaunchPlan {
    return {
      action: 'invalid',
      targetUrl: '',
      tabId: '',
      options: {},
      reuseReason: 'none',
      message: resolveAppResourceText($r('app.string.desktop_shortcut_entry_invalid'))
    };
  }
}
