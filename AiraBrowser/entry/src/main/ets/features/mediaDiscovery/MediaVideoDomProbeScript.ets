import { MEDIA_ELEMENT_RANKING_SCRIPT } from './MediaElementRankingScript';
import { MEDIA_DOCUMENT_POLICY_SCRIPT } from './MediaDocumentPolicyScript';
import { MEDIA_TITLE_PROBE_RUNTIME } from './MediaTitleProbeScript';
import { MEDIA_DURATION_PROBE_RUNTIME } from './MediaDurationProbeScript';
import { MediaResourceDomSignal } from '../mediaDiscovery/MediaResourceClassificationModels';

export interface MediaVideoDomProbeResult {
  url: string;
  mediaTitle?: string;
  signal?: MediaResourceDomSignal;
  mimeType?: string;
  posterUrl?: string;
  durationMs?: number;
  width?: number;
  height?: number;
  isPlaying?: boolean;
  hasPlayed?: boolean;
  readyState?: number;
  visible?: boolean;
  fromBlob: boolean;
}

export interface MediaVideoDomProbePayload {
  ok: boolean;
  sensitiveDocument?: boolean;
  pageTitle?: string;
  results: MediaVideoDomProbeResult[];
  error?: string;
}

// Fallback for an explicit download of a playing element. Only current media
// and its declared sources can carry playback state, dimensions and duration.
const DOM_SCAN_SCRIPT: string = `(function () {
  try {
    ${MEDIA_DOCUMENT_POLICY_SCRIPT}
    if (isSignInDocument()) return JSON.stringify({ ok: true, sensitiveDocument: true, results: [] });

    var deadline = Date.now() + 16;
    var results = [];
    var seen = Object.create(null);
    function hasScanBudget() {
      return results.length < 48 && Date.now() < deadline;
    }

    ${MEDIA_ELEMENT_RANKING_SCRIPT}
    ${MEDIA_TITLE_PROBE_RUNTIME}
    ${MEDIA_DURATION_PROBE_RUNTIME}

    function scanElement(el) {
      var mediaTitle = readMediaElementTitle(el);
      var signal = String(el.tagName || '').toLowerCase() === 'audio' ? 'audio_element' : 'video_element';
      var visible = measureMedia(el).visible;
      visitMediaSources(el, function (value, mimeType) {
        if (!hasScanBudget() || !value || value.length > 16384) return;
        try {
          var base = (el.ownerDocument && el.ownerDocument.baseURI) || document.baseURI || location.href;
          var url = new URL(value, base).href;
          if (!/^(https?:|blob:)/i.test(url) || seen[url]) return;
          seen[url] = true;
          results.push({
            url: url,
            signal: signal,
            mediaTitle: mediaTitle,
            mimeType: mimeType || undefined,
            posterUrl: el.poster || undefined,
            durationMs: mediaElementDurationMs(el, url),
            width: el.videoWidth || undefined,
            height: el.videoHeight || undefined,
            isPlaying: (!el.paused && !el.ended) || undefined,
            hasPlayed: (el.currentTime || 0) > 0 || undefined,
            readyState: el.readyState || 0,
            visible: visible || undefined,
            fromBlob: url.indexOf('blob:') === 0
          });
        } catch (e) {
        }
      });
    }

    var elements = collectRankedMediaElements(48);
    for (var i = 0; i < elements.length && i < 32 && hasScanBudget(); i++) {
      scanElement(elements[i]);
    }
    var pageTitle = hasScanBudget() ? readMediaPageTitle() : undefined;
    return JSON.stringify({ ok: true, pageTitle: pageTitle, results: results });
  } catch (e) {
    return JSON.stringify({ ok: false, results: [], error: String((e && e.message) || e) });
  }
})();`;

export class MediaVideoDomProbeScript {
  build(): string {
    return DOM_SCAN_SCRIPT;
  }

  parse(raw: string): MediaVideoDomProbePayload {
    if (raw.length === 0) {
      return { ok: false, results: [], error: 'empty_result' };
    }
    try {
      const parsed: MediaVideoDomProbePayload = JSON.parse(raw) as MediaVideoDomProbePayload;
      if (typeof parsed.ok !== 'boolean' || !Array.isArray(parsed.results)) {
        return { ok: false, results: [], error: 'bad_shape' };
      }
      return parsed;
    } catch (error) {
      const message = (error as Error)?.message ?? 'parse_error';
      return { ok: false, results: [], error: message };
    }
  }

}
