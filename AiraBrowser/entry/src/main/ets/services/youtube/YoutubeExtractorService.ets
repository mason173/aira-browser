import { webview } from '@kit.ArkWeb';
import { YoutubePlaybackPlan } from '../../features/youtubeTakeover/YoutubeModels';
import { YoutubeStreamingDataParser } from '../../features/youtubeTakeover/YoutubeStreamingDataParser';
import { YoutubeFormatSelector, YoutubeFormatSelection } from '../../features/youtubeTakeover/YoutubeFormatSelector';
import { YoutubePageProbeService } from './YoutubePageProbeService';

export interface YoutubeExtractionResult {
  plan: YoutubePlaybackPlan;
  selection: YoutubeFormatSelection;
}

export class YoutubeExtractorService {
  private probeService: YoutubePageProbeService = new YoutubePageProbeService();
  private parser: YoutubeStreamingDataParser = new YoutubeStreamingDataParser();
  private selector: YoutubeFormatSelector = new YoutubeFormatSelector();

  async extract(
    controller: webview.WebviewController,
    pageUrl: string,
    expectedVideoId: string
  ): Promise<YoutubeExtractionResult> {
    const probe = await this.probeService.probe(controller, pageUrl, expectedVideoId);
    const plan = this.parser.parse(probe.ok ? (probe.playerResponseJson ?? '') : '', pageUrl, expectedVideoId);
    if (plan.videoId !== expectedVideoId) {
      return { plan: this.parser.parse('', pageUrl, expectedVideoId), selection: {} };
    }
    plan.userAgent = probe.userAgent;
    return { plan: plan, selection: this.selector.selectDefault(plan) };
  }

  isProgressivePlayable(plan: YoutubePlaybackPlan, selection: YoutubeFormatSelection): boolean {
    if (plan.status !== 'ok') {
      return false;
    }
    return this.selector.isSafeProgressiveDirectFormat(selection.progressive);
  }

  isAdaptiveOnly(plan: YoutubePlaybackPlan, selection: YoutubeFormatSelection): boolean {
    if (plan.status !== 'ok') {
      return false;
    }
    const hasVideo = selection.video !== undefined && selection.video.url.length > 0;
    const hasAudio = selection.audio !== undefined && selection.audio.url.length > 0;
    return hasVideo && hasAudio;
  }
}
