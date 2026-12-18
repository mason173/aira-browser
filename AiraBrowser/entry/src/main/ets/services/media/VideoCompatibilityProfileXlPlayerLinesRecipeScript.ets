import { MEDIA_DOCUMENT_POLICY_SCRIPT } from '../../features/mediaDiscovery/MediaDocumentPolicyScript';

// Snapshot only the line lists already published by the player.
export const VIDEO_COMPATIBILITY_XLPLAYER_LINES_SCRIPT: string = `(function(){
  try {
    ${MEDIA_DOCUMENT_POLICY_SCRIPT}
    if (isSignInDocument()) return JSON.stringify({ ok: false, resources: [] });
    var resources = [];
    var seen = Object.create(null);
    function read(object, name) {
      var field = object && Object.getOwnPropertyDescriptor(object, name);
      return field && field.value;
    }

    function addLine(raw) {
      if (typeof raw !== 'string' || !raw || raw.length > 98304) return;
      var values = raw.split(',', 24);
      for (var i = 0; i < values.length && resources.length < 16; i++) {
        if (values[i].length > 4096) continue;
        var value = values[i].trim()
          .replace(/\\\\u002[fF]/g, '/')
          .replace(/\\\\\\//g, '/')
          .replace(/&amp;/g, '&')
          .replace(/\\\\u0026/g, '&')
          .replace(/\\\\u003[dD]/g, '=')
          .replace(/\\\\u003[fF]/g, '?');
        if (!value) continue;
        try {
          var url = new URL(value, location.href);
          if ((url.protocol !== 'https:' && url.protocol !== 'http:') ||
              url.href.length > 4096 || seen[url.href]) continue;
          seen[url.href] = true;
          var path = url.pathname.toLowerCase();
          var mime = path.endsWith('.m3u8') ? 'application/vnd.apple.mpegurl' :
            path.endsWith('.webm') ? 'video/webm' : 'video/mp4';
          resources.push({ url: url.href, mimeType: mime });
        } catch (error) {}
      }
    }

    function collect(list) {
      if (!Array.isArray(list)) return;
      for (var i = 0; i < list.length && i < 24 && resources.length < 16; i++) {
        var line = read(list, i);
        addLine(typeof line === 'string' ? line : read(line, 'url'));
      }
    }

    collect(read(window, 'playLines'));
    collect(read(window, 'lines'));
    return JSON.stringify({
      ok: true,
      origin: location.origin,
      resources: resources,
      userAgent: navigator.userAgent.substring(0, 1024)
    });
  } catch (error) {
    return JSON.stringify({ ok: false, resources: [] });
  }
})()`;
