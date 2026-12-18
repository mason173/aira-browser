import { MEDIA_DOCUMENT_POLICY_SCRIPT } from '../mediaDiscovery/MediaDocumentPolicyScript';

// Only the current player's direct format metadata crosses the page boundary.
const YOUTUBE_PAGE_PROBE_SCRIPT_PREFIX: string = `(function () {
  ${MEDIA_DOCUMENT_POLICY_SCRIPT}
  if (isSignInDocument()) return JSON.stringify({ ok: false });
  var expectedVideoId = `;

const YOUTUBE_PAGE_PROBE_SCRIPT_SUFFIX: string = `;
  function read(object, name) {
    var field = object && Object.getOwnPropertyDescriptor(object, name);
    return field && field.value;
  }

  function text(value, limit) {
    return typeof value === 'string' && value.length <= limit ? value : undefined;
  }

  function numeric(value) {
    return typeof value === 'number' && isFinite(value) ? value : text(value, 24);
  }

  function range(source) {
    if (source) return { start: numeric(read(source, 'start')), end: numeric(read(source, 'end')) };
  }

  function formats(list) {
    var result = [];
    if (!Array.isArray(list)) return result;
    var fields = ['itag', 'width', 'height', 'fps', 'bitrate', 'averageBitrate',
      'audioSampleRate', 'audioChannels', 'contentLength', 'approxDurationMs'];
    for (var i = 0; i < list.length && i < 64; i++) {
      var item = read(list, i);
      if (!item || read(item, 'signatureCipher') || read(item, 'cipher')) continue;
      var url = text(read(item, 'url'), 4096);
      var mimeType = text(read(item, 'mimeType'), 256);
      if (!url || !mimeType || !/^https?:\\/\\//i.test(url)) continue;
      var format = { url: url, mimeType: mimeType,
        initRange: range(read(item, 'initRange')), indexRange: range(read(item, 'indexRange')) };
      for (var j = 0; j < fields.length; j++) {
        format[fields[j]] = numeric(read(item, fields[j]));
      }
      result.push(format);
    }
    return result;
  }

  function project(source) {
    var details = read(source, 'videoDetails');
    if (!expectedVideoId || read(details, 'videoId') !== expectedVideoId) return;
    var status = read(read(source, 'playabilityStatus'), 'status');
    if (status && status !== 'OK') return { playabilityStatus: { status: 'UNPLAYABLE' } };
    var data = read(source, 'streamingData');
    if (!data) return;
    return {
      videoDetails: { videoId: expectedVideoId, lengthSeconds: numeric(read(details, 'lengthSeconds')) },
      streamingData: {
        expiresInSeconds: numeric(read(data, 'expiresInSeconds')),
        formats: formats(read(data, 'formats')),
        adaptiveFormats: formats(read(data, 'adaptiveFormats')),
        hlsManifestUrl: text(read(data, 'hlsManifestUrl'), 4096)
      }
    };
  }

  try {
    var player = project(read(window, 'ytInitialPlayerResponse'));
    if (!player) {
      var args = read(read(read(window, 'ytplayer'), 'config'), 'args');
      var json = text(read(args, 'player_response'), 262144);
      if (json) player = project(JSON.parse(json));
    }
    var result = player && text(JSON.stringify(player), 131072);
    return JSON.stringify({
      ok: !!result,
      pageUrl: text(location.href, 8192),
      videoId: expectedVideoId,
      playerResponseJson: result,
      userAgent: text(navigator.userAgent, 1024)
    });
  } catch (error) {
    return JSON.stringify({ ok: false });
  }
})();`;

export class YoutubePageProbeScript {
  build(expectedVideoId: string): string {
    return YOUTUBE_PAGE_PROBE_SCRIPT_PREFIX + JSON.stringify(expectedVideoId.trim()) + YOUTUBE_PAGE_PROBE_SCRIPT_SUFFIX;
  }
}
