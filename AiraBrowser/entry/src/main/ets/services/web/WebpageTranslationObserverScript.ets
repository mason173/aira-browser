// The page owns visibility and scheduling. Only a native request for a settled
// batch may read paragraph text, assign translation ids or change the page.
export function buildTranslationObserverScript(): string {
  return `
  function createTranslationObserver(options) {
    var pending = options.pending;
    var roots = new Set();
    var stack = [];
    var disposed = false;
    var lastScroll = -Infinity;
    var idleId = null;
    var timer = null;
    var signalTimer = null;
    var visibility = typeof IntersectionObserver === 'function'
      ? new IntersectionObserver(onVisibility, { threshold: 0.01, rootMargin: '360px 80px 480px 80px' })
      : null;
    var mutations = new MutationObserver(onMutations);

    function scrolling() {
      return Date.now() - lastScroll < 180;
    }
    function onScroll() {
      lastScroll = Date.now();
    }
    function notify() {
      if (disposed || signalTimer !== null || !pending.size) return;
      signalTimer = setTimeout(function () {
        signalTimer = null;
        if (disposed || !pending.size) return;
        if (scrolling()) {
          notify();
          return;
        }
        options.onReady();
      }, options.debounceMs);
    }
    function onVisibility(entries) {
      if (disposed) return;
      for (var i = 0; i < entries.length; i++) {
        var entry = entries[i];
        if (entry.isIntersecting) pending.add(entry.target);
        else pending.delete(entry.target);
      }
      notify();
    }
    function enqueue(root) {
      if (!root || disposed) return;
      roots.add(root);
      schedule();
    }
    function onMutations(records) {
      if (disposed) return;
      for (var i = 0; i < records.length; i++) {
        var record = records[i];
        if (record.type === 'characterData') {
          enqueue(record.target);
        } else {
          var nodes = record.addedNodes;
          if (nodes.length > 64) {
            enqueue(record.target);
            continue;
          }
          for (var j = 0; j < nodes.length; j++) enqueue(nodes[j]);
        }
      }
    }
    function attach(root) {
      if (!root) return;
      mutations.observe(root, {childList: true, subtree: true, characterData: true});
      enqueue(root);
    }
    function attachFrame(frame) {
      try {
        if (frame.contentDocument) attach(frame.contentDocument.body);
      } catch (ignoreCrossOrigin) {
      }
    }
    function onLoad(event) {
      if (!disposed && event.target && event.target.tagName === 'IFRAME') attachFrame(event.target);
    }
    function watch(element) {
      if (visibility) visibility.observe(element);
      else pending.add(element);
    }
    function visit(node, parent) {
      if (!node || node.isConnected === false) return;
      if (node.nodeType === Node.TEXT_NODE) {
        var block = options.changedBlock(node);
        if (block) {
          pending.add(block);
          if (visibility) visibility.observe(block);
        }
        return;
      }
      var fragment = node.nodeType === Node.DOCUMENT_FRAGMENT_NODE;
      if (!fragment) {
        if (node.nodeType !== Node.ELEMENT_NODE || !options.canVisit(node)) return;
        if (node.shadowRoot) attach(node.shadowRoot);
        if (node.tagName === 'IFRAME') {
          attachFrame(node);
          return;
        }
      }
      if (!node.firstChild) return;
      var candidate = !fragment && (!parent || parent.fragment || options.isBlock(node));
      if (candidate && parent) parent.hasBlock = true;
      if (!node.firstElementChild) {
        if (candidate) watch(node);
        return;
      }
      stack.push({node:node, next:node.firstElementChild, previous:null, fragment:fragment,
        candidate:candidate, hasBlock:false});
    }
    function step() {
      if (!stack.length) {
        var root = roots.values().next().value;
        roots.delete(root);
        visit(root, null);
        return;
      }
      var frame = stack[stack.length - 1];
      var next = frame.next;
      if (next && next.parentNode !== frame.node) {
        // A virtual list can remove the saved sibling between two slices.
        next = frame.previous && frame.previous.parentNode === frame.node
          ? frame.previous.nextElementSibling : frame.node.firstElementChild;
      }
      if (next) {
        frame.previous = next;
        frame.next = next.nextElementSibling;
        visit(next, frame);
        return;
      }
      stack.pop();
      if (frame.hasBlock && stack.length) stack[stack.length - 1].hasBlock = true;
      if (frame.candidate && !frame.hasBlock && frame.node.isConnected !== false) watch(frame.node);
    }
    function schedule() {
      if (disposed || timer !== null || idleId !== null) return;
      if (scrolling()) {
        timer = setTimeout(function () { timer = null; schedule(); }, 200);
      } else if (typeof requestIdleCallback === 'function') {
        idleId = requestIdleCallback(drain, {timeout: 350});
      } else {
        timer = setTimeout(drain, 32);
      }
    }
    function drain(deadline) {
      idleId = null;
      timer = null;
      if (disposed) return;
      if (!scrolling()) {
        var start = Date.now();
        // Resume from the next sibling, even when most of the tree was
        // rejected. Count visited nodes, never just successful observations.
        for (var i = 0; i < 48 && (stack.length || roots.size); i++) {
          if (i && (Date.now() - start >= 4 || (deadline && deadline.timeRemaining() < 1))) break;
          step();
        }
        notify();
      }
      if (stack.length || roots.size) schedule();
    }
    function disconnect() {
      disposed = true;
      mutations.disconnect();
      if (visibility) visibility.disconnect();
      if (idleId !== null && typeof cancelIdleCallback === 'function') cancelIdleCallback(idleId);
      if (timer !== null) clearTimeout(timer);
      if (signalTimer !== null) clearTimeout(signalTimer);
      window.removeEventListener('scroll', onScroll, true);
      window.removeEventListener('load', onLoad, true);
      roots.clear();
      stack.length = 0;
      pending.clear();
    }
    window.addEventListener('scroll', onScroll, {capture: true, passive: true});
    window.addEventListener('load', onLoad, true);
    attach(document.body);
    return { disconnect: disconnect, scrolling: scrolling, notify: notify };
  }`;
}
