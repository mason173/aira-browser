// Browser integration check. Requires playwright-core and a Chromium executable.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const { test } = require('node:test');
const { chromium } = require('playwright-core');
const ts = require('./lib/deveco-typescript.cjs');

const root = path.resolve(__dirname, '../AiraBrowser/entry/src/main');
const raw = path.join(root, 'resources/rawfile');
const origin = 'https://bundled-assets.test/';
const viewerFile = path.join(root, 'ets/services/markdown/MarkdownDocumentViewerService.ets');
const code = ts.transpileModule(fs.readFileSync(viewerFile, 'utf8'), { compilerOptions: {
  module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2021
} }).outputText;
const moduleExports = {};
vm.runInNewContext(code, { exports: moduleExports, require: () => ({}) });
const viewer = new moduleExports.MarkdownDocumentViewerService();

test('renders bundled diagrams offline and retains the source on failure', { timeout: 45000 }, async () => {
  const browser = await chromium.launch({ executablePath: process.env.CHROMIUM_EXECUTABLE_PATH });
  try {
    const context = await browser.newContext({ offline: true, viewport: { width: 360, height: 800 } });
    const assets = new Set(['markdown-it.min.js', 'markdown-render-bootstrap.js', 'highlight.min.js',
      'highlight-github-dark.min.css', 'markdown-mermaid.html', 'markdown-mermaid-renderer.js', 'mermaid.min.js']);
    const requests = [];
    let missingLibrary = false;
    // Supply only packaged resources. Chromium has no HarmonyOS resource:// handler.
    await context.route('**/*', async route => {
      const url = route.request().url();
      requests.push(url);
      const name = url.slice(origin.length);
      if (!url.startsWith(origin) || !assets.has(name) || (missingLibrary && name === 'mermaid.min.js')) {
        return route.abort();
      }
      const contentType = { '.html': 'text/html', '.js': 'text/javascript', '.css': 'text/css' }[path.extname(name)];
      return route.fulfill({ body: fs.readFileSync(path.join(raw, name)), contentType });
    });
    const page = await context.newPage();
    async function open(payload) {
      const html = payload.data.replaceAll('resource://rawfile/', origin);
      await page.goto('data:text/html;charset=utf-8,' + encodeURIComponent(html));
      await page.locator('#markdown-root pre code').first().waitFor({ state: 'attached' });
    }
    const documentPayload = markdown => viewer.buildPayloadFromMarkdown({ title: 'Fixture', sourceUri: 'file://fixture.md', markdown });
    const fence = (source, language = 'mermaid') => '~~~' + language + '\n' + source + '\n~~~';
    const flow = 'flowchart LR\n  A --> B';
    await open(documentPayload(fence(flow, 'text')));
    await open(viewer.buildCodeBlockPayload({ code: flow, language: 'mermaid' }));
    assert.ok(!requests.some(url => url.includes('mermaid')), 'plain text and code inspection should not load the engine');

    const wide = 'flowchart LR\n  ' + Array.from({ length: 20 }, (_, i) => 'Node' + i).join(' --> ');
    const items = [flow, 'invalid-diagram', 'sequenceDiagram\n  A->>B: Hello', 'classDiagram\n  Animal <|-- Duck', wide];
    await open(documentPayload(items.map((s, i) => fence(s, i === 0 ? 'Mermaid' : 'mermaid')).concat(fence('const n = 1;', 'js')).join('\n\n')));
    const figures = page.locator('figure.markdown-diagram');
    for (const count of [1, 2, 3, 4]) {
      await figures.nth(count - 1).waitFor();
      await figures.nth(count - 1).evaluate(node => node.scrollIntoView());
    }
    assert.deepEqual((await page.locator('#markdown-root pre code').allTextContents()).map(s => s.trim()),
      ['invalid-diagram', 'const n = 1;']);
    assert.equal(await figures.count(), 4);
    assert.equal(await page.evaluate(() => navigator.onLine), false);
    assert.ok(await figures.last().evaluate(node => node.scrollWidth > node.clientWidth));
    assert.ok(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth));
    assert.equal(requests.filter(url => url.endsWith('/mermaid.min.js')).length, 1);

    const paragraphs = Array.from({ length: 100 }, (_, i) => 'Paragraph ' + i).join('\n\n');
    await open(documentPayload(paragraphs + '\n\n' + fence(flow)));
    await page.evaluate(() => new Promise(done => requestAnimationFrame(() => requestAnimationFrame(done))));
    assert.equal(await page.locator('.markdown-diagram-renderer').count(), 0);
    assert.equal(requests.filter(url => url.endsWith('/mermaid.min.js')).length, 1);
    await page.locator('pre code').scrollIntoViewIfNeeded();
    await figures.first().waitFor();
    assert.equal(requests.filter(url => url.endsWith('/mermaid.min.js')).length, 2);

    missingLibrary = true;
    await open(documentPayload(fence(flow)));
    await page.waitForFunction(() => !document.querySelector('.markdown-diagram-renderer') &&
      performance.getEntriesByType('resource').some(entry => entry.name.endsWith('markdown-mermaid.html')));
    assert.equal((await page.locator('#markdown-root pre code').textContent()).trim(), flow);
    assert.ok(requests.every(url => url.startsWith(origin)));
  } finally {
    await browser.close();
  }
});
