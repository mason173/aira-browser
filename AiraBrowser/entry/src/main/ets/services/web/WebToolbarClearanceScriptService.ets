import { WEB_DOCUMENT_RESTRICTED_EXPRESSION } from './WebDocumentInjectionPolicy';

const TOOLBAR_CLEARANCE_ELEMENT_ID: string = 'aira-toolbar-clearance';

/**
 * Extends the root scroll range by a trailing spacer. Geometry stays out of page CSS rules:
 * a locked viewport (overflow hidden and not already scrolling) is left alone, because a spacer
 * there would steal layout instead of adding scroll room. A parent that lays its children out
 * sideways (row flex, grid) is left alone too: the spacer would become a full-width sibling and
 * push the real content off the screen instead of adding scroll room below it. Fixed page bars
 * are not moved.
 */
export class WebToolbarClearanceScriptService {
  static buildApplyScript(clearancePx: number): string {
    const px = Number.isFinite(clearancePx) ? Math.max(0, Math.round(clearancePx)) : 0;
    return `(() => {
      try {
        if (window !== window.top || ${WEB_DOCUMENT_RESTRICTED_EXPRESSION}) return;
        var px = ${px};
        var id = ${JSON.stringify(TOOLBAR_CLEARANCE_ELEMENT_ID)};
        var runtime = window.__airaToolbarClearance;
        if (!runtime && px === 0) return;
        if (!runtime) {
          runtime = window.__airaToolbarClearance = {
            px: 0,
            observer: null,
            observedBody: null,
            spacer: null,
            timer: 0,
            savedScrollPadding: null
          };
          runtime.locked = function(bodyStyle) {
            var html = document.documentElement;
            var body = document.body;
            if (!html || !body) return true;
            var htmlStyle = getComputedStyle(html);
            var htmlHidden = htmlStyle.overflowY === 'hidden' || htmlStyle.overflowY === 'clip';
            var bodyHidden = bodyStyle.overflowY === 'hidden' || bodyStyle.overflowY === 'clip';
            return (htmlHidden || bodyHidden) && html.scrollHeight <= html.clientHeight + 2 &&
              body.scrollHeight <= body.clientHeight + 2;
          };
          runtime.removeSpacer = function() {
            runtime.spacer = null;
            var node = document.getElementById(id);
            if (node && node.parentNode) node.parentNode.removeChild(node);
            if (runtime.savedScrollPadding !== null && document.documentElement) {
              document.documentElement.style.scrollPaddingBottom = runtime.savedScrollPadding;
              runtime.savedScrollPadding = null;
            }
          };
          runtime.extendsFlow = function(style) {
            try {
              var display = style.display;
              if (display === 'flex' || display === 'inline-flex') {
                return style.flexDirection === 'column' || style.flexDirection === 'column-reverse';
              }
              // Row flex and grid put the spacer beside the real content, so a centered page
              // (body flex + justify-center) is pushed off the screen instead of the spacer
              // adding scroll room below it.
              if (display === 'grid' || display === 'inline-grid') return false;
              return true;
            } catch (_) { return false; }
          };
          runtime.insert = function(next) {
            var body = document.body;
            if (!body) return;
            var node = document.getElementById(id);
            if (!node) {
              node = document.createElement('div');
              node.id = id;
              node.setAttribute('data-aira-toolbar-clearance', '1');
              node.setAttribute('aria-hidden', 'true');
              node.style.cssText = 'display:block;width:100%;margin:0;padding:0;border:0;clear:both;' +
                'flex:0 0 auto;pointer-events:none;';
            }
            node.style.height = next + 'px';
            if (node.parentNode !== body || body.lastElementChild !== node) body.appendChild(node);
            runtime.spacer = node;
            var root = document.documentElement;
            if (root && runtime.savedScrollPadding === null) {
              runtime.savedScrollPadding = root.style.scrollPaddingBottom || '';
            }
            if (root) root.style.scrollPaddingBottom = next + 'px';
          };
          // Portal churn must not force style or layout inside each mutation callback.
          runtime.verify = function() {
            var delay = Math.min(runtime.changedAt + 120, runtime.deadline) - Date.now();
            if (delay > 0) {
              runtime.timer = window.setTimeout(runtime.verify, delay);
              return;
            }
            runtime.ensure(false);
          };
          runtime.bind = function() {
            if (!window.MutationObserver || !document.body) return;
            if (runtime.observer && runtime.observedBody === document.body) return;
            if (runtime.observer) runtime.observer.disconnect();
            runtime.observedBody = document.body;
            runtime.observer = new MutationObserver(function() {
              if (!(runtime.px > 0) || !window.document || !document.body || runtime.repairing) return;
              if (runtime.observedBody !== document.body ||
                  runtime.spacer && runtime.spacer.parentNode !== document.body) {
                if (runtime.timer) window.clearTimeout(runtime.timer);
                runtime.repairing = true;
                runtime.timer = window.setTimeout(function() { runtime.ensure(false); }, 16);
                return;
              }
              runtime.changedAt = Date.now();
              if (!runtime.timer) {
                runtime.deadline = runtime.changedAt + 2000;
                runtime.timer = window.setTimeout(runtime.verify, 120);
              }
            });
            var options = { childList: true, attributes: true, attributeFilter: ['class', 'style', 'hidden'] };
            runtime.observer.observe(document.body, options);
            if (document.documentElement) runtime.observer.observe(document.documentElement, options);
          };
          runtime.ensure = function(force) {
            if (runtime.timer) window.clearTimeout(runtime.timer);
            runtime.timer = 0;
            runtime.repairing = false;
            if (!(runtime.px > 0)) {
              if (runtime.observer) runtime.observer.disconnect();
              runtime.observer = runtime.observedBody = null;
              runtime.removeSpacer();
              return;
            }
            if (!document.body) {
              document.addEventListener('DOMContentLoaded', function() { runtime.ensure(true); }, { once: true });
              return;
            }
            var style = getComputedStyle(document.body);
            if (!runtime.extendsFlow(style)) {
              runtime.removeSpacer();
            } else if (!runtime.locked(style)) {
              if (force || !runtime.spacer || runtime.spacer.parentNode !== document.body) runtime.insert(runtime.px);
            } else if (force || runtime.spacer && runtime.spacer.parentNode !== document.body) {
              runtime.removeSpacer();
            }
            runtime.bind();
          };
        }
        runtime.px = px;
        runtime.ensure(true);
      } catch (error) {}
    })()`;
  }
}
