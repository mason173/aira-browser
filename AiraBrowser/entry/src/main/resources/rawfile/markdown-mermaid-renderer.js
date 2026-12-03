(function () {
  async function render(port, item) {
    try {
      var result = await window.mermaid.render('aira-diagram-' + item.index, item.source);
      var svg = new DOMParser().parseFromString(result.svg, 'image/svg+xml').documentElement;
      var width = svg.viewBox.baseVal.width;
      if (svg.localName !== 'svg' || !Number.isFinite(width) || width <= 0) throw new Error();
      var title = svg.querySelector('title');
      port.postMessage({ index: item.index, svg: result.svg, width: width, title: title && title.textContent });
    } catch (_) {
      port.postMessage({ index: item.index });
    }
  }

  function connect(event) {
    if (event.source !== parent || !event.ports[0]) return;
    window.removeEventListener('message', connect);
    var port = event.ports[0];
    if (!window.mermaid) {
      port.postMessage({ unavailable: true });
      port.close();
      return;
    }
    window.mermaid.initialize({
      startOnLoad: false, securityLevel: 'strict', suppressErrorRendering: true,
      theme: event.data.dark ? 'dark' : 'default'
    });
    var queue = Promise.resolve();
    port.onmessage = function (message) {
      queue = queue.then(function () { return render(port, message.data); });
    };
  }
  window.addEventListener('message', connect);
})();
