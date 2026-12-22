import { WEB_DOCUMENT_RESTRICTED_EXPRESSION } from './WebDocumentInjectionPolicy';

// Read-only page runtime. Geometry is owned by the native viewport, never by injected CSS.
// Events invalidate bounded observations; an idle document has no recurring work.
export class WebBottomSafeAreaScriptService {
  static buildSampleScript(): string {
    return `(${WebBottomSafeAreaScriptService.buildDetectorFunction()})(null, function() {})`;
  }

  private static buildDetectorFunction(): string {
    return `function(cached, remember) {
      try {
        var deadline = performance.now() + 4;
        if (document.hidden || document.fullscreenElement) return 'suspended';
        var viewport = window.visualViewport;
        // Our own reserve is about 100px. Only a much larger shrink is the keyboard.
        if (viewport && (Math.abs(viewport.scale - 1) > 0.05 ||
          viewport.height < window.innerHeight - 180)) return 'suspended';
        var width = document.documentElement.clientWidth;
        var height = window.innerHeight;
        if (width < 180 || height < 200) return 'suspended';
        var remainingNodes = 192;
        var deferred = false;
        function withinBudget() {
          if (--remainingNodes < 0 || performance.now() > deadline) {
            deferred = true;
            return false;
          }
          return true;
        }
        var visited = [];
        function visible(style, rect) {
          return rect.width > 0 && rect.height > 0 && style.display !== 'none' &&
            style.visibility === 'visible' && Number(style.opacity) > 0 &&
            style.pointerEvents !== 'none';
        }
        function fitsBar(style, rect, slack) {
          if (rect.width < width * 0.65 || rect.height < 28 ||
            rect.height > Math.min(140, height * 0.24) ||
            rect.left > width * 0.2 || rect.right < width * 0.8 ||
            Math.abs(height - rect.bottom) > slack || !visible(style, rect)) return false;
          return true;
        }
        function insideDialog(node) {
          return !!node.closest('[role="dialog"], [aria-modal="true"], dialog');
        }
        function stickyRejected(style, rect) {
          // A sticky footer in normal flow is not enough: require a bottom constraint.
          return style.position === 'sticky' && (style.bottom === 'auto' ||
            Math.abs(height - rect.bottom - parseFloat(style.bottom)) > 4);
        }
        function isOverlay(node, style) {
          // Chat shells are often absolute. Body counts only when its own box fills
          // the viewport; a scroll lock that shifts body fails the bottom-edge test.
          if (style.position !== 'fixed' && style.position !== 'absolute') return false;
          var rect = node.getBoundingClientRect();
          if (rect.width <= 0 || rect.height <= 0 || style.display === 'none' ||
            style.visibility === 'hidden' || Number(style.opacity) <= 0) return false;
          if (rect.width < width * 0.65 || rect.height < height * 0.25 ||
            rect.left > width * 0.2 || rect.right < width * 0.8 ||
            Math.abs(height - rect.bottom) > 32) return false;
          return Math.abs(node.scrollTop || 0) <= 1 && Math.abs(node.scrollLeft || 0) <= 1;
        }
        function nearestOverlay(node) {
          // The document root is never an overlay. Body is, when isOverlay accepts it.
          var parent = node.parentElement;
          while (parent && parent !== document.documentElement) {
            if (!withinBudget()) return null;
            var style = getComputedStyle(parent);
            if (isOverlay(parent, style)) return parent;
            parent = parent.parentElement;
          }
          return null;
        }
        function chainUnscrolled(node, overlay) {
          var parent = node.parentElement;
          while (parent && parent !== overlay) {
            if (Math.abs(parent.scrollTop || 0) > 1 || Math.abs(parent.scrollLeft || 0) > 1) return false;
            var style = getComputedStyle(parent);
            if (style.position === 'sticky' || style.position === 'fixed') {
              var rect = parent.getBoundingClientRect();
              // A pinned composer stays at the bottom while the list behind it scrolls.
              if (style.bottom !== 'auto' &&
                Math.abs(height - rect.bottom - parseFloat(style.bottom)) <= 4 &&
                Math.abs(height - rect.bottom) <= 48) return true;
            }
            parent = parent.parentElement;
          }
          return true;
        }
        function hasTargets(node, rect, minimum, relax) {
          var walker = document.createTreeWalker(node, 1);
          var controls = [];
          var child;
          var budget = 96;
          while (budget-- > 0 && (child = walker.nextNode())) {
            if (!withinBudget()) return false;
            var role = child.getAttribute('role');
            var interactive = child.tagName === 'A' && child.hasAttribute('href') ||
              child.tagName === 'BUTTON' || role === 'tab' || role === 'button' ||
              role === 'link' || child.hasAttribute('onclick') ||
              getComputedStyle(child).cursor === 'pointer';
            if (!interactive) continue;
            // A disabled action is still covered by the browser bar. Only the classic
            // two-target bar keeps the enabled-control requirement.
            if (!relax && (child.disabled || child.getAttribute('aria-disabled') === 'true')) continue;
            var item = child.getBoundingClientRect();
            if (!visible(getComputedStyle(child), item) || item.width < 20 || item.height < 20 ||
              item.width > rect.width * (relax ? 1 : 0.6) || item.top < rect.top - 2 ||
              item.bottom > rect.bottom + 2) continue;
            if (controls.some(function(entry) { return entry.node.contains(child); })) continue;
            var centerX = (item.left + item.right) / 2;
            var centerY = (item.top + item.bottom) / 2;
            var hit = document.elementFromPoint(centerX, centerY);
            // contains() does not include the node itself, and that node is often the hit.
            if (!hit || (hit !== child && !child.contains(hit))) continue;
            if (minimum < 2) return true;
            controls.push({ node: child, x: centerX, y: centerY });
            // Two horizontally separated, visible click targets are sufficient. This also
            // supports framework div-based tabs whose only signal is cursor:pointer.
            for (var i = 0; i < controls.length - 1; i++) {
              if (Math.abs(controls[i].x - centerX) >= rect.width * 0.35 &&
                Math.abs(controls[i].y - centerY) <= 24) return true;
            }
          }
          return false;
        }
        function isEditor(node) {
          if (!node || node.nodeType !== 1) return false;
          var tag = node.tagName;
          if (tag === 'TEXTAREA') return true;
          if (tag === 'INPUT') {
            var type = (node.getAttribute('type') || 'text').toLowerCase();
            return type !== 'hidden' && type !== 'checkbox' && type !== 'radio' &&
              type !== 'button' && type !== 'submit' && type !== 'file' && type !== 'range';
          }
          var editable = node.getAttribute('contenteditable');
          return editable === '' || editable === 'true' || node.isContentEditable === true;
        }
        function containsEditor(node) {
          if (isEditor(node)) return true;
          var shadow = node.shadowRoot;
          if (shadow && shadow.querySelector &&
            shadow.querySelector('textarea, input, [contenteditable="true"], [contenteditable=""]')) {
            return true;
          }
          if (!document.createTreeWalker) return false;
          var walker = document.createTreeWalker(node, 1);
          var child;
          var budget = 24;
          while (budget-- > 0 && (child = walker.nextNode())) {
            if (!withinBudget()) return false;
            if (isEditor(child)) return true;
          }
          return false;
        }
        function pinnedComposer(node, style, rect) {
          // Wider than a tab row: a chat field can be taller than 140px and sit a little
          // above the screen edge, still inside the floating toolbar's cover.
          if (rect.width < width * 0.5 || rect.height < 28 || rect.height > 240 ||
            rect.left > width * 0.25 || rect.right < width * 0.75 ||
            Math.abs(height - rect.bottom) > 96 || !visible(style, rect) || !containsEditor(node)) return false;
          if ((style.position === 'fixed' || style.position === 'sticky') &&
            !stickyRejected(style, rect) && !insideDialog(node)) return true;
          if (style.position === 'absolute') {
            var overlay = nearestOverlay(node);
            return !!overlay && chainUnscrolled(node, overlay) && !insideDialog(node);
          }
          // Flex and normal-flow footers of a full-viewport shell can stay pinned too.
          return !insideDialog(node) && unscrolledFooter(node);
        }
        function fullShell(node) {
          var rect = node.getBoundingClientRect();
          if (rect.width < width * 0.85 || rect.height < height * 0.8 || Math.abs(rect.top) > 8) {
            return false;
          }
          return Math.abs(height - rect.bottom) <= 32;
        }
        function unscrolledFooter(node) {
          var parent = node.parentElement;
          var guard = 8;
          while (parent && parent !== document.documentElement && guard-- > 0) {
            if (!withinBudget()) return false;
            if (Math.abs(parent.scrollTop || 0) > 1) return false;
            if (fullShell(parent)) return true;
            parent = parent.parentElement;
          }
          return false;
        }
        function bottomIsland(node, style, rect) {
          // A glass capsule sets pointer-events:none on the full-width shell and puts the
          // buttons in a shorter centered pill. Hit-testing skips the shell, and the buttons
          // are too close together to satisfy a full-width two-target rule.
          if (style.position !== 'fixed' && style.position !== 'sticky') return false;
          if (style.display === 'none' || style.visibility === 'hidden' || Number(style.opacity) <= 0) return false;
          if (stickyRejected(style, rect) || insideDialog(node)) return false;
          if (rect.width < width * 0.85 || rect.height < 36 || rect.height > 96 ||
            rect.left > width * 0.12 || rect.right < width * 0.88 ||
            Math.abs(height - rect.bottom) > 28) return false;
          var controls = [];
          var walker = document.createTreeWalker(node, 1);
          var child;
          var budget = 64;
          while (budget-- > 0 && (child = walker.nextNode())) {
            if (!withinBudget()) return false;
            var role = child.getAttribute('role');
            var interactive = child.tagName === 'A' && child.hasAttribute('href') ||
              child.tagName === 'BUTTON' || role === 'tab' || role === 'button' ||
              role === 'link' || child.hasAttribute('onclick') ||
              getComputedStyle(child).cursor === 'pointer';
            if (!interactive) continue;
            var item = child.getBoundingClientRect();
            var childStyle = getComputedStyle(child);
            if (item.width < 20 || item.height < 20 || childStyle.pointerEvents === 'none' ||
              childStyle.display === 'none' || childStyle.visibility === 'hidden' ||
              Number(childStyle.opacity) <= 0 || item.top < rect.top - 2 ||
              item.bottom > rect.bottom + 8) continue;
            if (controls.some(function(entry) { return entry.contains(child); })) continue;
            var center = (item.left + item.right) / 2;
            var hit = document.elementFromPoint(center, (item.top + item.bottom) / 2);
            if (!hit || (hit !== child && !child.contains(hit) && !node.contains(hit))) continue;
            for (var i = 0; i < controls.length; i++) {
              var other = controls[i].getBoundingClientRect();
              if (Math.abs((other.left + other.right) / 2 - center) >= 24) return true;
            }
            controls.push(child);
          }
          return false;
        }
        function matches(node) {
          // All four tests run in one synchronous pass over the same layout.
          var rect = node.getBoundingClientRect();
          var style = getComputedStyle(node);
          if (pinnedComposer(node, style, rect) || bottomIsland(node, style, rect)) return true;
          var positioned = style.position === 'fixed' || style.position === 'sticky';
          if (positioned && fitsBar(style, rect, 32) && !stickyRejected(style, rect) &&
            !insideDialog(node) && hasTargets(node, rect, 2, false)) return true;
          // Action row of a tall bottom overlay. The row may sit in normal flow under
          // an inner dialog, or under a sticky composer in an absolute full-screen shell.
          // One target is enough, including a disabled send button.
          if (!fitsBar(style, rect, 48) || (positioned && stickyRejected(style, rect))) return false;
          var overlay = nearestOverlay(node);
          if (!overlay || !chainUnscrolled(node, overlay)) return false;
          return hasTargets(node, rect, 1, true);
        }
        if (cached && cached.isConnected && withinBudget() && matches(cached)) {
          if (deferred || performance.now() > deadline) return 'deferred';
          remember(cached);
          return 'detected';
        }
        var depths = [4, 24, 56, 96];
        var columns = [0.1, 0.3, 0.5, 0.7, 0.9];
        for (var y = 0; y < depths.length; y++) {
          for (var x = 0; x < columns.length; x++) {
            var node = document.elementFromPoint(width * columns[x], height - depths[y]);
            for (var level = 0; node && level < 14 && visited.length < 80; level++) {
              if (visited.indexOf(node) >= 0) break;
              if (!withinBudget()) return 'deferred';
              visited.push(node);
              var detected = matches(node);
              if (deferred || performance.now() > deadline) return 'deferred';
              if (detected) { remember(node); return 'detected'; }
              var root = node.getRootNode && node.getRootNode();
              node = node.parentElement || (root && root.host) || null;
            }
          }
        }
        return 'absent';
      } catch (_) { return 'unavailable'; }
    }`;
  }

  static buildCommandScript(token: string, command: string): string {
    return `(() => { var runtime = window.__airaBottomSafeAreaRuntime;
      if (runtime && runtime.token === ${JSON.stringify(token)}) runtime[${JSON.stringify(command)}]();
    })()`;
  }

  static buildInstallScript(token: string): string {
    return `(() => {
      if (${WEB_DOCUMENT_RESTRICTED_EXPRESSION}) return;
      if (window !== window.top) return;
      var token = ${JSON.stringify(token)};
      var previous = window.__airaBottomSafeAreaRuntime;
      if (previous && previous.token === token) { previous.resume(); return; }
      if (previous) previous.dispose();
      var sample = ${WebBottomSafeAreaScriptService.buildDetectorFunction()};
      var candidate = null;
      var lastResult = '';
      var sequence = 0;
      var active = false;
      var hostEnabled = true;
      var disposed = false;
      var timer = 0;
      var pending = false;
      var touched = false;
      var lastInput = -10000;
      var lastScan = -10000;
      var weakSince = -1;
      var weakAt = -1;
      var retries = 0;
      var missing = 0;
      var roots = [];
      var force = false;
      var listeners = [];
      var lifecycle = [];
      var mutation;
      var chain = [];
      var attributes = ['class', 'id', 'style', 'hidden', 'aria-hidden', 'disabled', 'aria-disabled',
        'role', 'href', 'onclick', 'contenteditable', 'type', 'open'];
      var resize;
      var quietMs = 650;
      function listen(list, target, name, fn, capture) {
        if (!target || !target.addEventListener) return;
        var options = { passive: true, capture: !!capture };
        target.addEventListener(name, fn, options);
        list.push(function() { target.removeEventListener(name, fn, options); });
      }
      function remove(list) { while (list.length) list.pop()(); }
      function report(result) {
        if (result === lastResult) return;
        var bridge = window.__airaPageBehaviorNativeBridge;
        if (!bridge || typeof bridge.onSignal !== 'function') return;
        try {
          bridge.onSignal(JSON.stringify({ kind: 'bottom-safe-area', token: token,
            sequence: ++sequence, result: result }));
          lastResult = result;
        } catch (_) {}
      }
      function queue(delay) {
        if (!active || timer || touched || !pending) return;
        timer = setTimeout(flush, Math.max(delay || 120, quietMs - (Date.now() - lastInput),
          300 - (Date.now() - lastScan)));
      }
      function invalidate(unconditional) {
        if (!active) return;
        force = force || unconditional || touched || Date.now() - lastInput < quietMs;
        // A guaranteed check sees the final DOM. Skip intermediate batches during
        // loading, a gesture, or a burst of changes to the same bottom controls.
        if (force) {
          if (mutation) mutation.disconnect();
          roots = [];
        }
        pending = true;
        retries = 0;
        queue(120);
      }
      function marker(node) {
        if (!node || node.nodeType !== 1) return false;
        var tag = node.tagName;
        if (tag === 'STYLE' || tag === 'LINK' || tag === 'NAV' || tag === 'FOOTER' ||
          tag === 'BUTTON' || tag === 'A' || tag === 'DIALOG' || tag === 'TEXTAREA' ||
          tag === 'INPUT' || node.hasAttribute('contenteditable')) return true;
        var hint = (node.getAttribute('id') || '') + ' ' + (node.getAttribute('class') || '') + ' ' +
          (node.getAttribute('role') || '') + ' ' + (node.getAttribute('style') || '');
        return /bottom|footer|tab.?bar|navigation|fixed|sticky|dialog|tablist|button/i.test(hint);
      }
      function interestingRoots() {
        // No whole-document selector collection. Stop after 64 newly changed elements.
        var budget = 64;
        for (var i = 0; i < roots.length && budget > 0; i++) {
          var root = roots[i];
          budget--;
          if (!root || root.nodeType !== 1) continue;
          if (marker(root)) return true;
          var walker = document.createTreeWalker(root, 1);
          var child;
          while (budget-- > 0 && (child = walker.nextNode())) if (marker(child)) return true;
        }
        return false;
      }
      function observeCandidate(node) {
        if (candidate === node) return;
        candidate = node;
        if (resize) { resize.disconnect(); if (candidate) resize.observe(candidate); }
      }
      function watchChanges() {
        if (!mutation) return;
        mutation.disconnect();
        chain = [];
        var root = document.documentElement || document;
        // A cached bar needs its own descendants and the direct edges to the
        // document, not mutations inside sibling feeds. Rebuild after a move.
        var node = candidate;
        while (node && chain.length < 32) {
          chain.push(node);
          node = node.parentElement;
        }
        if (!candidate || node || !candidate.isConnected) {
          // Discovery also covers unusually deep component trees.
          mutation.observe(root, { childList: true, subtree: true, attributes: true, attributeFilter: attributes });
        } else {
          for (var i = 0; i < chain.length; i++) {
            mutation.observe(chain[i], { childList: true, subtree: i === 0,
              attributes: true, attributeFilter: attributes });
          }
        }
        // Text edits in the feed or in a composer never need a layout scan.
        if (document.head) mutation.observe(document.head, {
          childList: true, subtree: true, characterData: true, attributes: true,
          attributeFilter: ['href', 'media', 'disabled']
        });
      }
      function flush() {
        timer = 0;
        if (!active || !pending || touched) return;
        if (Date.now() - lastInput < quietMs) { queue(120); return; }
        var relevant = force || candidate && !candidate.isConnected || interestingRoots();
        roots = [];
        // Unmarked elements can still become a bottom sheet through CSS. Give
        // animation bursts one quiet check, with a bound for continuous changes.
        if (!relevant && weakSince >= 0) {
          var now = Date.now();
          var wait = Math.min(180 - (now - weakAt), 1800 - (now - weakSince));
          if (wait > 0) { queue(wait); return; }
          relevant = true;
        }
        weakSince = -1;
        force = false;
        pending = false;
        if (!relevant) return;
        lastScan = Date.now();
        var found = null;
        var result = sample(candidate, function(node) { found = node; });
        if (result === 'deferred' || result === 'unavailable') {
          // At most two recovery attempts per invalidation, never an idle polling loop.
          if (retries++ < 2) { force = pending = true; queue(500); return; }
        } else if (result === 'detected') {
          missing = 0;
          observeCandidate(found);
          report(result);
        } else if (result === 'absent') {
          // Confirm removal once to avoid reacting to a framework's transient replacement.
          if (candidate && ++missing < 2) { force = pending = true; queue(300); return; }
          missing = 0;
          observeCandidate(null);
          report(result);
        } else report(result);
        watchChanges();
      }
      function onMutation(records) {
        if (!active || force) return;
        if (!candidate && (touched || Date.now() - lastInput < quietMs)) { check(); return; }
        var relevant = false;
        var weak = false;
        // Inspect identity and inline attributes only. Computed styles and geometry wait for flush.
        for (var i = 0; i < records.length && i < 48; i++) {
          var record = records[i];
          var target = record.target;
          if (candidate) {
            var index = chain.indexOf(target);
            if (!candidate.isConnected || candidate.contains(target) ||
              index > 0 && chain[index - 1].parentElement !== target ||
              record.type === 'attributes' && target.contains(candidate) ||
              target.tagName === 'STYLE' || target.tagName === 'HEAD' || target.tagName === 'LINK' ||
              target.parentElement && target.parentElement.tagName === 'STYLE') {
              force = relevant = true;
              break;
            }
            // Unrelated news/feed mutations do not revalidate an already known bar.
            continue;
          }
          if (record.type === 'attributes') {
            var inline = target.style;
            var position = inline && inline.position;
            if ((record.attributeName === 'style' || record.attributeName === 'class') &&
                target.tagName !== 'NAV' && target.tagName !== 'FOOTER' && target.tagName !== 'DIALOG' &&
                position !== 'fixed' && position !== 'sticky' && position !== 'absolute' &&
                target !== document.body && target !== document.documentElement) {
              weak = true;
              continue;
            }
            force = relevant = true;
            break;
          }
          if (target.tagName === 'STYLE' || target.tagName === 'HEAD' ||
              target.parentElement && target.parentElement.tagName === 'STYLE') { force = relevant = true; break; }
          if (record.addedNodes && record.addedNodes.length > 16 - roots.length) weak = true;
          for (var j = 0; record.addedNodes && j < record.addedNodes.length && j < 16 && roots.length < 16; j++) {
            var node = record.addedNodes[j];
            if (node.nodeType === 1 && roots.indexOf(node) < 0) { roots.push(node); relevant = true; }
          }
        }
        // A truncated batch merits one bounded fallback; do not walk the remaining records.
        if (records.length > 48) weak = true;
        if (weak) {
          weakAt = Date.now();
          if (weakSince < 0) weakSince = weakAt;
          relevant = true;
        }
        if (relevant) invalidate(force);
      }
      function input(event) {
        lastInput = Date.now();
        if (event.type === 'touchstart') touched = true;
        if (event.type === 'touchend' || event.type === 'touchcancel')
          touched = !!(event.touches && event.touches.length);
        // Scrolling itself does not request another detector pass.
        if (pending && !force) invalidate(true);
        if (pending) queue(quietMs);
      }
      function check() { if (!force) invalidate(true); }
      function effect(event) {
        if (force) return;
        var target = event.target;
        if (!candidate ? marker(target) : candidate.contains(target) || target.contains(candidate) ||
          target.tagName === 'LINK' || target.tagName === 'STYLE') check();
      }
      function stop() {
        active = false;
        if (timer) clearTimeout(timer);
        timer = 0;
        pending = force = false;
        weakSince = -1;
        roots = [];
        chain = [];
        touched = false;
        if (mutation) mutation.disconnect();
        if (resize) resize.disconnect();
        remove(listeners);
      }
      function start() {
        if (disposed || !hostEnabled || document.hidden) return;
        if (active) { check(); return; }
        active = true;
        if (typeof MutationObserver === 'function') {
          mutation = new MutationObserver(onMutation);
        }
        if (typeof ResizeObserver === 'function') {
          resize = new ResizeObserver(check);
          if (candidate) resize.observe(candidate);
        }
        ['scroll', 'touchstart', 'touchmove', 'touchend', 'touchcancel', 'wheel'].forEach(function(name) {
          listen(listeners, document, name, input, true);
        });
        ['resize', 'orientationchange', 'popstate', 'hashchange'].forEach(function(name) {
          listen(listeners, window, name, check);
        });
        listen(listeners, window.visualViewport, 'resize', check);
        listen(listeners, document, 'fullscreenchange', check);
        listen(listeners, document, 'DOMContentLoaded', check);
        listen(listeners, window, 'load', check);
        listen(listeners, document, 'load', effect, true);
        listen(listeners, document, 'transitionend', effect, true);
        listen(listeners, document, 'animationend', effect, true);
        check();
      }
      listen(lifecycle, document, 'visibilitychange', function() { if (document.hidden) stop(); else start(); });
      listen(lifecycle, window, 'pagehide', stop);
      listen(lifecycle, window, 'pageshow', start);
      var runtime = {
        token: token,
        resume: function() {
          if (!active) lastResult = '';
          hostEnabled = true; start();
        },
        pause: function() { hostEnabled = false; stop(); },
        check: check,
        dispose: function() {
          disposed = true;
          hostEnabled = false;
          stop();
          remove(lifecycle);
          candidate = null;
          if (window.__airaBottomSafeAreaRuntime === runtime) delete window.__airaBottomSafeAreaRuntime;
        }
      };
      window.__airaBottomSafeAreaRuntime = runtime;
      start();
    })()`;
  }
}
