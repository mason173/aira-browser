(function () {
  function safeHref(value) {
    var normalized = String(value || '').trim();
    var lower = normalized.toLowerCase();
    return lower.indexOf('http://') === 0 ||
      lower.indexOf('https://') === 0 ||
      lower.indexOf('mailto:') === 0 ||
      lower.indexOf('tel:') === 0 ||
      lower.indexOf('#') === 0;
  }

  function safeImageSrc(value) {
    var normalized = String(value || '').trim();
    var lower = normalized.toLowerCase();
    if (/^data:image\/(png|jpeg|jpg|webp|gif);base64,/.test(lower)) {
      return true;
    }
    if (/^resource:\/\/rawfile\/[a-z0-9._/-]+\.(png|jpe?g|webp|gif)$/i.test(normalized)) {
      return true;
    }
    return safeHref(normalized);
  }

  function renderMarkdownDocument() {
    var root = document.getElementById('markdown-root');
    var source = document.getElementById('markdown-source');
    var markdownItFactory = typeof globalThis !== 'undefined' &&
      typeof globalThis.markdownit === 'function' ? globalThis.markdownit : window.markdownit;
    if (root === null) {
      return;
    }
    if (source === null || typeof markdownItFactory !== 'function') {
      root.innerHTML = '<p class="error">Markdown 渲染器加载失败。</p>';
      return;
    }
    try {
      var markdown = JSON.parse(source.textContent || '""');
      var markdownIt = markdownItFactory({
        html: false,
        linkify: false,
        typographer: false,
        breaks: false
      });
      markdownIt.validateLink = function (url) {
        return safeHref(url) || safeImageSrc(url);
      };
      var blockedLinks = [];
      var defaultLinkOpen = markdownIt.renderer.rules.link_open;
      var defaultLinkClose = markdownIt.renderer.rules.link_close;
      markdownIt.renderer.rules.link_open = function (tokens, index, options, env, self) {
        var href = tokens[index].attrGet('href') || '';
        var blocked = !safeHref(href);
        blockedLinks.push(blocked);
        if (blocked) {
          return '';
        }
        return defaultLinkOpen ? defaultLinkOpen(tokens, index, options, env, self) :
          self.renderToken(tokens, index, options);
      };
      markdownIt.renderer.rules.link_close = function (tokens, index, options, env, self) {
        if (blockedLinks.pop() === true) {
          return '';
        }
        return defaultLinkClose ? defaultLinkClose(tokens, index, options, env, self) :
          self.renderToken(tokens, index, options);
      };
      root.innerHTML = markdownIt.render(markdown);
      if ((root.textContent || '').trim().length === 0) {
        root.innerHTML = '<p class="empty">这个 Markdown 文件没有内容。</p>';
      }
    } catch (error) {
      root.innerHTML = '<p class="error">Markdown 文档渲染失败。</p>';
    }
  }

  function highlightMarkdownCodeBlocks() {
    if (window.hljs && typeof window.hljs.highlightAll === 'function') {
      window.hljs.highlightAll();
    }
  }

  function renderMermaidDiagrams() {
    if (document.body.classList.contains('code-preview')) return;
    var blocks = Array.from(document.querySelectorAll('#markdown-root pre > code[class~="language-mermaid" i]'))
      .filter(function (code) { return code.textContent.length <= 50000; });
    if (!blocks.length) return;

    var rendererUrl = new URL('markdown-mermaid.html', document.currentScript.src).href;
    var frame;
    var channel;
    var remaining = blocks.length;
    var observer;
    function finish() {
      if (observer) observer.disconnect();
      channel.port1.close();
      frame.remove();
    }

    function accept(event) {
      var result = event.data;
      if (result.unavailable) {
        finish();
        return;
      }
      var code = blocks[result.index];
      if (result.svg) {
        var figure = document.createElement('figure');
        figure.className = 'markdown-diagram';
        figure.style.setProperty('--diagram-width', Math.ceil(result.width) + 'px');
        var image = new Image();
        image.alt = result.title || code.textContent;
        var url = URL.createObjectURL(new Blob([result.svg], { type: 'image/svg+xml' }));
        image.onload = function () {
          figure.appendChild(image);
          code.parentElement.replaceWith(figure);
          URL.revokeObjectURL(url);
        };
        image.onerror = function () { URL.revokeObjectURL(url); };
        image.src = url;
      }
      if (--remaining === 0) finish();
    }

    function enqueue(code, index) {
      if (!frame) {
        channel = new MessageChannel();
        channel.port1.onmessage = accept;
        frame = document.createElement('iframe');
        frame.className = 'markdown-diagram-renderer';
        frame.tabIndex = -1;
        frame.setAttribute('aria-hidden', 'true');
        frame.setAttribute('sandbox', 'allow-scripts');
        frame.onload = function () {
          var scheme = getComputedStyle(document.documentElement).colorScheme;
          var dark = scheme === 'dark' || (scheme !== 'light' && matchMedia('(prefers-color-scheme: dark)').matches);
          frame.contentWindow.postMessage({ dark: dark }, '*', [channel.port2]);
        };
        frame.src = rendererUrl;
        document.body.appendChild(frame);
      }
      channel.port1.postMessage({ index: index, source: code.textContent });
    }

    if (typeof IntersectionObserver !== 'function') {
      blocks.forEach(enqueue);
      return;
    }
    var indexByBlock = new Map();
    observer = new IntersectionObserver(function (entries) {
      entries.forEach(function (entry) {
        if (!entry.isIntersecting) return;
        observer.unobserve(entry.target);
        enqueue(entry.target, indexByBlock.get(entry.target));
      });
    }, { rootMargin: '500px' });
    blocks.forEach(function (code, index) {
      indexByBlock.set(code, index);
      observer.observe(code);
    });
  }

  renderMarkdownDocument();
  renderMermaidDiagrams();
  highlightMarkdownCodeBlocks();
})();
