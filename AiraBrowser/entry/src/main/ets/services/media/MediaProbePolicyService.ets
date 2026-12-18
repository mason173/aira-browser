import { isSensitiveMediaPage } from '../../features/mediaDiscovery/MediaDocumentPolicyScript';

export interface MediaProbePolicyContext {
  fullAppServiceMode: boolean;
  mediaResourcesPanelOpen: boolean;
  webPageVisible: boolean;
}

export type MediaProbeUserIntent = 'resource_panel' | 'deep_scan' | 'userscript' | 'playback_download';

/** The player preference never grants discovery permission. Check again before accepting delayed work. */
export class MediaProbePolicyService {
  allows(
    context: MediaProbePolicyContext,
    pageUrl: string,
    tabActive: boolean,
    intent: MediaProbeUserIntent,
    privateMode: boolean = false
  ): boolean {
    if (!context.fullAppServiceMode || !context.webPageVisible || !tabActive || isSensitiveMediaPage(pageUrl)) {
      return false;
    }
    if (intent === 'playback_download') {
      return true;
    }
    return context.mediaResourcesPanelOpen && (intent !== 'userscript' || !privateMode);
  }
}
