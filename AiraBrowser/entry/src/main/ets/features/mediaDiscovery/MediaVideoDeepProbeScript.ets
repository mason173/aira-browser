import { MEDIA_ELEMENT_RANKING_SCRIPT } from './MediaElementRankingScript';
import { MEDIA_DOCUMENT_POLICY_SCRIPT } from './MediaDocumentPolicyScript';
import { MEDIA_LOCATOR_TEXT_RUNTIME } from './MediaLocatorText';
import { MEDIA_DURATION_PROBE_RUNTIME } from './MediaDurationProbeScript';
import { MediaResourceDomSignal } from '../mediaDiscovery/MediaResourceClassificationModels';

export interface MediaVideoDeepProbeResult {
  url: string;
  source: 'player' | 'manifest_text' | 'performance' | 'script_text' | 'dom';
  signal?: MediaResourceDomSignal;
  mimeType?: string;
  manifestText?: string;
  manifestBaseUrl?: string;
  pairedAudioUrl?: string;
  pairedAudioMimeType?: string;
  codecs?: string;
  bandwidth?: number;
  initializationRange?: string;
  indexRange?: string;
  pairedAudioCodecs?: string;
  pairedAudioBandwidth?: number;
  pairedAudioInitializationRange?: string;
  pairedAudioIndexRange?: string;
  posterUrl?: string;
  durationMs?: number;
  width?: number;
  height?: number;
  referer?: string;
  userAgent?: string;
  originUrl?: string;
  fromBlob: boolean;
}

export interface MediaVideoDeepProbePayload {
  ok: boolean;
  results: MediaVideoDeepProbeResult[];
  sensitiveDocument?: boolean;
  error?: string;
}

export interface MediaVideoDeepProbeConfiguration {
  strategyIds: string[];
  globalConfigNames: string[];
  mediaFieldNames: string[];
  mediaQueryParameterNames: string[];
  playerMethodNames: string[];
}

const DEFAULT_DEEP_PROBE_CONFIGURATION: MediaVideoDeepProbeConfiguration = {
  strategyIds: [
    'metadata', 'player_configs',
    'performance_entries', 'inline_scripts', 'location'
  ],
  globalConfigNames: [
    '__INITIAL_STATE__', '__INITIAL_DATA__', '__NEXT_DATA__', '__NUXT__', '__playinfo__',
    'playerConfig', 'videoConfig', 'playConfig', 'playurl', 'playUrlInfo', 'videoData',
    'playerData', 'videoInfo', 'mediaInfo', 'streamInfo', 'playInfo', 'jwplayerConfig',
    'dplayerOptions', 'videoSources', 'mediaSources'
  ],
  mediaFieldNames: [
    'url3', 'url_next', 'url', 'src', 'file', 'fileUrl', 'file_url', 'source', 'sources',
    'sourceUrl', 'source_url', 'video', 'video_url', 'videoUrl', 'play_url', 'playUrl',
    'playback_url', 'playbackUrl', 'stream', 'stream_url', 'streamUrl', 'media_url', 'mediaUrl',
    'contentUrl', 'content_url', 'downloadUrl', 'download_url', 'baseUrl', 'base_url',
    'backupUrl', 'backup_url', 'm3u8', 'm3u8_2', 'm3u8Url', 'hls', 'hlsUrl', 'hls_url',
    'mpd', 'mpdUrl', 'dash', 'dashUrl', 'dash_url', 'currentSrc', 'href'
  ],
  mediaQueryParameterNames: [
    'file', 'source', 'src', 'video_url', 'video', 'url', 'hls', 'm3u8', 'mpd', 'dash'
  ],
  playerMethodNames: ['loadSource', 'attachSource', 'setSrc', 'load', 'src', 'initialize', 'setup']
};

// A click takes one snapshot. No code from the page is invoked for player
// discovery and all cursors, deduplication and limits live in this invocation.
const DEEP_PROBE_SCRIPT: string = `(function () {
  try {
    ${MEDIA_DOCUMENT_POLICY_SCRIPT}
    if (isSignInDocument()) return JSON.stringify({ ok: true, sensitiveDocument: true, results: [] });

    var deadline = Date.now() + 32;
    var results = [];
    var seen = Object.create(null);
    var remainingChars = 262144;
    var remainingObjects = 64;
    var visited = new WeakSet();
    var probeConfiguration = __AIRA_DEEP_PROBE_CONFIGURATION__;
    function hasScanBudget() {
      return results.length < 80 && Date.now() < deadline;
    }

    ${MEDIA_ELEMENT_RANKING_SCRIPT}
    ${MEDIA_LOCATOR_TEXT_RUNTIME}
    ${MEDIA_DURATION_PROBE_RUNTIME}

    function nameSet(names) {
      var set = Object.create(null);
      for (var i = 0; i < names.length; i++) set[names[i].toLowerCase()] = true;
      return set;
    }
    var strategies = nameSet(probeConfiguration.strategyIds);
    var fields = nameSet(probeConfiguration.mediaFieldNames);
    var methods = nameSet(probeConfiguration.playerMethodNames);
    var mediaExtensionPattern = /\\.(?:m3u8|m3u|mpd|mp4|m4v|mov|webm|mkv|flv|mp3|m4a|aac|wav|flac|ogg|opus)(?:[?#]|$)/i;
    var hlsMime = 'application/vnd.apple.mpegurl';

    function normalizeUrl(value, base) {
      if (typeof value !== 'string' || !value || value.length > 16384) return '';
      try {
        var url = new URL(value, base || document.baseURI || location.href);
        return /^(?:https?:|blob:)$/i.test(url.protocol) ? url.href : '';
      } catch (e) {
        return '';
      }
    }

    function addResult(url, source, signal, mimeType, element) {
      if (!hasScanBudget() || !url || url.length > 16384) return;
      var item = seen[url];
      if (item) {
        if (!item.mimeType && mimeType) item.mimeType = mimeType;
        return item;
      }
      item = {
        url: url,
        source: source,
        signal: signal,
        mimeType: mimeType || undefined,
        referer: location.href,
        userAgent: navigator.userAgent,
        originUrl: location.origin,
        fromBlob: url.indexOf('blob:') === 0
      };
      if (element) {
        item.durationMs = mediaElementDurationMs(element, url);
        item.posterUrl = element.poster || undefined;
        item.width = element.videoWidth || undefined;
        item.height = element.videoHeight || undefined;
      }
      seen[url] = item;
      results.push(item);
      return item;
    }

    function scanElement(el) {
      var signal = String(el.tagName || '').toLowerCase() === 'audio' ? 'audio_element' : 'video_element';
      var base = el.ownerDocument && el.ownerDocument.baseURI;
      visitMediaSources(el, function (value, type) {
        addResult(normalizeUrl(value, base), 'dom', signal, type, el);
      });
    }

    function scanPerformanceEntries() {
      try {
        var entries = performance.getEntriesByType('resource');
        var start = Math.max(0, entries.length - 320);
        for (var i = entries.length - 1; i >= start && hasScanBudget(); i--) {
          var entry = entries[i];
          if (entry.responseStatus >= 400) continue;
          var url = entry.name;
          if (!url || url.length > 16384 || /\\.(?:m4s|ts|cmfv|cmfa)(?:[?#]|$)/i.test(url)) continue;
          var type = entry.contentType || '';
          if (/^(?:video\\/|audio\\/|application\\/(?:vnd\\.apple\\.mpegurl|x-mpegurl|dash\\+xml)(?:;|$))/i.test(type) ||
            /^(?:video|audio)$/.test(entry.initiatorType) || mediaExtensionPattern.test(url)) {
            addResult(normalizeUrl(url), 'performance', 'performance_entry', type);
          }
          if (url.indexOf('?') >= 0) scanQueryValues(url, 'performance', 'performance_entry');
        }
      } catch (e) {
      }
    }

    function addField(key, value, source, signal) {
      if (!hasScanBudget() || !value || value.length > 16384 || /[\\s<>"'{}]/.test(value)) return;
      var hls = /hls|m3u8/i.test(key) || /\\.m3u8(?:[?#]|$)/i.test(value);
      var dash = /mpd|dash/i.test(key) || /\\.mpd(?:[?#]|$)/i.test(value);
      if (!hls && !dash && !mediaExtensionPattern.test(value) &&
        !/\\/(?:obj|media|stream|video)\\/[A-Za-z0-9_-]{24,}(?:[?#]|$)|\\/videoplayback\\?/i.test(value)) return;
      addResult(normalizeUrl(value), source, signal, hls ? hlsMime : dash ? 'application/dash+xml' : undefined);
    }

    function scanQueryValues(text, source, signal) {
      if (!hasScanBudget()) return;
      var values = mediaLocatorQueryValues(text, probeConfiguration.mediaQueryParameterNames);
      for (var i = 0; i < values.length && hasScanBudget(); i++) {
        addField('url', values[i], source, signal);
      }
    }

    function decodeField(value) {
      if (value.length < 24 || value.length > 16384 || !/^[A-Za-z0-9+/_-]+={0,2}$/.test(value)) return '';
      try {
        var binary = atob(value.replace(/-/g, '+').replace(/_/g, '/'));
        if (!/^(?:https?:|\\/\\/|\\/|https?%)/i.test(binary)) return '';
        var bytes = new Uint8Array(binary.length);
        for (var i = 0; i < binary.length; i++) bytes[i] = binary.charCodeAt(i);
        return normalizeMediaLocatorText(new TextDecoder().decode(bytes));
      } catch (e) {
        return '';
      }
    }

    // Only match literals. No eval, runtime player calls or response body access.
    function scanLiterals(value, source, signal) {
      var text = normalizeMediaLocatorText(value);
      var token = /(?:https?:\\/\\/|\\/\\/)[^"'<>\\s]+/ig;
      var match;
      while (hasScanBudget() && (match = token.exec(text)) !== null) {
        if (mediaExtensionPattern.test(match[0])) addField('url', match[0], source, signal);
      }
      var field = /(?<![A-Za-z0-9_$-])([A-Za-z_$][A-Za-z0-9_$-]{0,63})["']?\\s*[:=]\\s*["']([^"'<>\\s]{1,16384})["']/g;
      while (hasScanBudget() && (match = field.exec(text)) !== null) {
        var key = match[1].toLowerCase();
        if (!fields[key] || /^(?:url_next|next_url|urlnext|nexturl)$/.test(key)) continue;
        addField(key, decodeField(match[2]) || match[2], source, signal);
      }
      var method = /\\b([A-Za-z_$][A-Za-z0-9_$]{0,63})\\s*\\([^)]{0,240}?(["'])([^"'<>\\s]{1,16384})\\2/g;
      while (hasScanBudget() && (match = method.exec(text)) !== null) {
        if (methods[match[1].toLowerCase()]) addField('url', match[3], source, signal);
      }
      scanQueryValues(text, source, signal);
    }

    // Read only named data properties. Accessors, player instances and toJSON
    // can execute site code, so avoid property traversal and serialization.
    function ownData(object, key) {
      try {
        var descriptor = Object.getOwnPropertyDescriptor(object, key);
        return descriptor && descriptor.value;
      } catch (e) {
        return undefined;
      }
    }

    function recordManifest(text, locator) {
      if (!hasScanBudget() || typeof text !== 'string' || text.length > 131072 ||
        !/^#EXTM3U(?:\\s|$)/.test(text) || !/#EXT(?:INF|-X-STREAM-INF):/.test(text)) return;
      var url = normalizeUrl(locator);
      if (url && /^https?:/i.test(url)) {
        var result = addResult(url, 'manifest_text', 'script_text', hlsMime);
        if (result) {
          result.manifestText = text;
          result.manifestBaseUrl = url;
        }
      }
      // A standalone master playlist can identify child playlists. Do not
      // manufacture a blob URL or mistake individual segments for downloads.
      var variant = /^#EXT-X-STREAM-INF:[^\\r\\n]*\\r?\\n([^\\r\\n]+)/gm;
      var match;
      while (hasScanBudget() && (match = variant.exec(text)) !== null) {
        addResult(normalizeUrl(match[1].trim(), url), 'manifest_text', 'script_text', hlsMime);
      }
    }

    var configKeys = probeConfiguration.mediaFieldNames.concat([
      'data', 'config', 'player', 'media', 'playlist', 'files', 'streams',
      'props', 'pageProps', 'videoInfo', 'videoData', 'playInfo', 'playback', 'variants'
    ]);
    function scanConfig(value, key, depth) {
      if (!value || depth > 5 || !hasScanBudget() || remainingChars <= 0) return;
      if (typeof value === 'string') {
        if (value.length > Math.min(131072, remainingChars)) return;
        remainingChars -= value.length;
        var text = normalizeMediaLocatorText(value);
        addField(key, text, 'player', 'embedded_attribute');
        if (text.indexOf('?') >= 0) scanQueryValues(text, 'player', 'embedded_attribute');
        if (/^\\s*[\\[{]/.test(text)) scanLiterals(text, 'player', 'embedded_attribute');
        return;
      }
      if (typeof value !== 'object' || visited.has(value) || remainingObjects <= 0) return;
      remainingObjects--;
      visited.add(value);
      if (Array.isArray(value)) {
        var count = Math.min(24, ownData(value, 'length') || 0);
        for (var index = 0; index < count && hasScanBudget(); index++) {
          scanConfig(ownData(value, index), key, depth + 1);
        }
        return;
      }
      var manifest = ownData(value, 'manifestText') || ownData(value, 'manifest');
      if (typeof manifest === 'string' && manifest.length <= remainingChars) {
        remainingChars -= manifest.length;
        recordManifest(manifest, ownData(value, 'manifestBaseUrl') || ownData(value, 'url') ||
          ownData(value, 'src') || ownData(value, 'file'));
      }
      for (var i = 0; i < configKeys.length && hasScanBudget(); i++) {
        var name = configKeys[i];
        scanConfig(ownData(value, name), name, depth + 1);
      }
    }

    function scanText(text, locator, complete) {
      if (!text || !hasScanBudget()) return;
      if (complete && text.indexOf('#EXTM3U') >= 0) {
        if (/^#EXTM3U/.test(text)) {
          recordManifest(text, locator);
          return;
        }
        if (/^\\s*[\\[{]/.test(text)) {
          try {
            scanConfig(JSON.parse(text), '', 0);
          } catch (e) {
          }
        }
      }
      scanLiterals(text, 'script_text', 'script_text');
    }

    function scanInlineScripts() {
      var scripts = document.querySelectorAll('script:not([src])');
      for (var i = 0; i < scripts.length && i < 32 && remainingChars > 0 && hasScanBudget(); i++) {
        var node = scripts[i];
        var limit = Math.min(remainingChars, 163840);
        var child = node.firstChild;
        var text = '';
        var complete = true;
        if (child && child.nodeType === 3) {
          // Avoid materializing a very large script just to read its prefix.
          text = child.substringData(0, limit);
          complete = child.length <= limit && !child.nextSibling;
        } else {
          text = node.textContent || '';
          complete = text.length <= limit;
          text = text.slice(0, limit);
        }
        remainingChars -= text.length;
        if (!complete) {
          // Discard a partial final literal, particularly a signed query string.
          var end = Math.max(text.lastIndexOf('"'), text.lastIndexOf("'"), text.lastIndexOf('\\n'));
          text = text.slice(0, end + 1);
        }
        var locator = node.getAttribute && (node.getAttribute('data-url') || node.getAttribute('data-src'));
        scanText(text, locator, complete);
      }
    }

    function scanMetadata() {
      var nodes = document.querySelectorAll('meta[property], meta[name], [itemprop="contentUrl"], [itemprop="embedUrl"], iframe[src], embed[src], object[data]');
      for (var i = 0; i < nodes.length && i < 96 && hasScanBudget(); i++) {
        var node = nodes[i];
        var key = node.getAttribute('property') || node.getAttribute('name') || node.getAttribute('itemprop') || '';
        var value = node.getAttribute('src') || node.getAttribute('data') || '';
        if (/^(?:og:(?:video|audio)(?::(?:url|secure_url))?|twitter:player(?::stream)?|contenturl|embedurl)$/i.test(key)) {
          value = node.getAttribute('content') || node.getAttribute('href') || value;
        }
        if (!value || value.length > 16384) continue;
        addField('url', value, 'dom', 'embedded_attribute');
        scanQueryValues(value, 'dom', 'embedded_attribute');
      }
    }

    function scanPlayerConfigs() {
      var names = probeConfiguration.globalConfigNames;
      for (var i = 0; i < names.length && hasScanBudget(); i++) {
        scanConfig(ownData(window, names[i]), names[i], 0);
      }
      if (!hasScanBudget()) return;
      var nodes = document.querySelectorAll('[data-setup], [data-config], [data-options], [data-player], [data-sources], [data-video], [data-file], [data-hls], [data-m3u8], [data-dash], [data-mpd], [data-src], [data-url]');
      var attrs = ['data-setup', 'data-config', 'data-options', 'data-player', 'data-sources', 'data-video',
        'data-file', 'data-hls', 'data-m3u8', 'data-dash', 'data-mpd', 'data-src', 'data-url'];
      for (var index = 0; index < nodes.length && index < 64 && hasScanBudget(); index++) {
        for (var a = 0; a < attrs.length && remainingChars > 0 && hasScanBudget(); a++) {
          var value = nodes[index].getAttribute(attrs[a]);
          if (value) scanConfig(value, attrs[a], 0);
        }
      }
    }

    var media = collectRankedMediaElements(64);
    for (var i = 0; i < media.length && i < 48 && hasScanBudget(); i++) scanElement(media[i]);
    if (hasScanBudget() && strategies.performance_entries) scanPerformanceEntries();
    if (hasScanBudget() && strategies.metadata) scanMetadata();
    if (hasScanBudget() && strategies.location && location.href.length <= 16384) {
      addField('url', location.href, 'dom', 'location');
      scanQueryValues(location.href, 'dom', 'location');
    }
    if (hasScanBudget() && strategies.player_configs) scanPlayerConfigs();
    if (hasScanBudget() && strategies.inline_scripts && remainingChars > 0) scanInlineScripts();
    return JSON.stringify({ ok: true, results: results });
  } catch (e) {
    return JSON.stringify({ ok: false, results: [], error: String((e && e.message) || e) });
  }
})();`;

export class MediaVideoDeepProbeScript {
  build(
    userInitiated: boolean = false,
    configuration: MediaVideoDeepProbeConfiguration = DEFAULT_DEEP_PROBE_CONFIGURATION
  ): string {
    if (userInitiated !== true) {
      return 'JSON.stringify({ ok: true, results: [] })';
    }
    return DEEP_PROBE_SCRIPT.replace(
      '__AIRA_DEEP_PROBE_CONFIGURATION__',
      JSON.stringify(configuration)
    );
  }

  parse(raw: string): MediaVideoDeepProbePayload {
    if (raw.length === 0) {
      return { ok: false, results: [], error: 'empty_result' };
    }
    try {
      const parsed: MediaVideoDeepProbePayload = JSON.parse(raw) as MediaVideoDeepProbePayload;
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
