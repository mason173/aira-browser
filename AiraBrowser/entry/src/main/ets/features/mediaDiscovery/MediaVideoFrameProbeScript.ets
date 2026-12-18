import { COMPACT_MEDIA_VIDEO_FRAME_PROBE_SCRIPT } from './MediaVideoFrameProbeGenerated';
import { resolveAppResourceText } from '../../core/resources/AppResourceText';

export const MEDIA_VIDEO_FRAME_PROBE_PROTOCOL: string = 'aira.media_frame_probe.v1';
export const MEDIA_VIDEO_FRAME_PROBE_SOURCE: string = 'aira_frame_probe_v1';
export const MEDIA_VIDEO_FRAME_PROBE_CHANNEL_KIND: string = 'aira_media_frame_probe_v1';
export const MEDIA_VIDEO_FRAME_COMMAND_PROTOCOL: string = 'aira.media_frame_command.v1';
export const MEDIA_VIDEO_FRAME_COMMAND_KIND_PREFIX: string = 'aira_media_frame_command_v1:';

export class MediaVideoFrameProbeScript {
  private cachedError: string = '';
  private cachedScript: string = '';

  buildDocumentStartScriptItem(): ScriptItem {
    const error = resolveAppResourceText($r('app.string.video_player_control_failed'));
    if (this.cachedScript.length === 0 || this.cachedError !== error) {
      this.cachedScript = COMPACT_MEDIA_VIDEO_FRAME_PROBE_SCRIPT.split('__AIRA_VIDEO_CONTROL_FAILED__')
        .join(JSON.stringify(error));
      this.cachedError = error;
    }
    return { script: this.cachedScript, scriptRules: ['*'] };
  }
}
