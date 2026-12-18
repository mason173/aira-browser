import { WEB_DOCUMENT_RESTRICTED_EXPRESSION } from './WebDocumentInjectionPolicy';

// A bounded list of edited controls is enough to protect unsaved work. Never
// inspect values or rescan the document during a media or editing heartbeat.
export const WEB_DOCUMENT_EDITS_SCRIPT: string = `
  function hasEdits(fields, event) {
    var reset = event && event.type === 'reset';
    var target = event && event.target;
    for (var i = fields.length - 1; i >= 0; i--) {
      var field = fields[i];
      if (!field.isConnected || (reset && (target === document || field.form === target))) fields.splice(i, 1);
    }
    if (target && !reset && target.nodeType === 1 && fields.indexOf(target) < 0 &&
        (target.isContentEditable || target.matches('textarea, [role="textbox"], [role="searchbox"]') ||
          (target.tagName === 'INPUT' && !/^(button|checkbox|color|file|hidden|image|radio|range|reset|submit)$/i.test(target.type)))) {
      if (fields.length >= 16) fields.shift();
      fields.push(target);
    }
    return fields.length > 0;
  }
`;

// Only the top document can ask its controller to start the playback runtime.
// A request has no source, URL or player command. The receiving document has
// to hold the same ticket and still be playing before the runtime can attach.
export const WEB_DOCUMENT_ACTIVITY_SCRIPT: string = `
(function () {
  if (window !== window.top || ${WEB_DOCUMENT_RESTRICTED_EXPRESSION}) return;
  ${WEB_DOCUMENT_EDITS_SCRIPT}
  var fields = [], editing = false, hidden = false, heartbeat = 0, pending = null;
  function signal() {
    if (hidden) return;
    try {
      var bridge = window.__airaPageBehaviorNativeBridge;
      if (bridge) bridge.onSignal(JSON.stringify({
        source: 'editing', timestamp: Date.now(), isUserEditing: editing,
        isScreenCapture: false, isMediaPlaying: false, isVideoPlaying: false
      }));
    } catch (_) {}
    if (editing && !heartbeat) heartbeat = setTimeout(function () {
      heartbeat = 0;
      editing = hasEdits(fields);
      signal();
    }, 5000);
  }
  function edit(event) {
    var next = hasEdits(fields, event);
    if (editing === next) return;
    editing = next;
    if (!editing) { clearTimeout(heartbeat); heartbeat = 0; }
    signal();
  }
  function detach() {
    document.removeEventListener('input', edit, true);
    document.removeEventListener('reset', edit, true);
    document.removeEventListener('play', start, true);
    document.removeEventListener('playing', start, true);
    window.removeEventListener('pagehide', hide, true);
    window.removeEventListener('pageshow', restore, true);
    clearTimeout(heartbeat);
    pending = null;
    delete window.__airaPendingPlayback;
  }
  function start(event) {
    var media = event.target;
    if (hidden || !media || !/^(audio|video)$/i.test(media.tagName) ||
        media.paused || media.ended || window.__airaPageBehaviorSignalInstalled) return;
    if (pending && Date.now() - pending.since < 250) { pending.media = media; return; }
    var bridge = window.__airaPageBehaviorNativeBridge;
    if (!bridge || typeof bridge.requestPlayback !== 'function' ||
        ${WEB_DOCUMENT_RESTRICTED_EXPRESSION}) return;
    var id = Date.now().toString(36) + '-' + Math.random().toString(36).slice(2);
    pending = { since: Date.now(), media: media, id: id, consume: function () {
      var node = pending && pending.media;
      if (!node || hidden || node.paused || node.ended || !node.isConnected || node.ownerDocument !== document) {
        pending = null;
        delete window.__airaPendingPlayback;
        return null;
      }
      detach();
      return { media: node, fields: fields };
    }};
    try {
      Object.defineProperty(window, '__airaPendingPlayback', { value: pending, configurable: true });
      bridge.requestPlayback(id);
    } catch (_) { pending = null; delete window.__airaPendingPlayback; }
  }
  function hide() {
    hidden = true;
    clearTimeout(heartbeat);
    heartbeat = 0;
    if (pending) { pending = null; delete window.__airaPendingPlayback; }
  }
  function restore(event) {
    hidden = false;
    if (editing) signal();
    if (!event.persisted) return;
    for (var tag of ['video','audio']) {
      var media = document.getElementsByTagName(tag);
      for (var i = 0; i < Math.min(media.length, 24); i++) {
        if (!media[i].paused && !media[i].ended) { start({ target: media[i] }); return; }
      }
    }
  }
  document.addEventListener('input', edit, true);
  document.addEventListener('reset', edit, true);
  document.addEventListener('play', start, true);
  document.addEventListener('playing', start, true);
  window.addEventListener('pagehide', hide, true);
  window.addEventListener('pageshow', restore, true);
})();
`;

export function buildPlaybackActivationScript(ticket: string, runtime: string): string {
  return `(function(){
    if (window !== window.top || window.__airaPageBehaviorSignalInstalled ||
        ${WEB_DOCUMENT_RESTRICTED_EXPRESSION}) return;
    var pending = window.__airaPendingPlayback;
    if (!pending || pending.id !== ${JSON.stringify(ticket)} || typeof pending.consume !== 'function') return;
    var initialPlayback = pending.consume();
    if (!initialPlayback) return;
    ${runtime}
  })();`;
}
