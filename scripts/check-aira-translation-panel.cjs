// Follow the actual component arguments down to both backdrop surfaces without an ArkUI renderer.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { test } = require('node:test');
const vm = require('node:vm');
const ts = require('./lib/deveco-typescript.cjs');

const components = new Map();
for (const file of ['translation/WebpageTranslationPanel', 'browser/BrowserTopActionPromptCard',
  'common/FloatingPromptCard', 'common/TopFloatingSurface', 'common/FloatingGlassMaterialSurface']) {
  const source = fs.readFileSync(path.resolve(__dirname, '../AiraBrowser/entry/src/main/ets/app/components',
    file + '.ets'), 'utf8').replace(/export struct /g, 'export class ');
  const tree = ts.createSourceFile(file + '.ts', source, ts.ScriptTarget.Latest, true);
  for (const item of tree.statements.filter(ts.isClassDeclaration)) components.set(item.name.text, item);
}

function childStyle(parent, child, input = {}) {
  const calls = [];
  function visit(node) {
    if (ts.isCallExpression(node) && node.expression.getText() === child) calls.push(node.arguments[0]);
    ts.forEachChild(node, visit);
  }
  visit(components.get(parent));
  assert.equal(calls.length, 1, parent + ' → ' + child);
  const style = {};
  for (const key of ['useSolidBackground', 'backgroundBlurEnabled', 'fallbackColor', 'materialEnabled']) {
    const entry = calls[0].properties.find(prop => prop.name?.text === key) ??
      components.get(child).members.find(prop => prop.name?.text === key);
    if (entry) {
      style[key] = vm.runInNewContext(entry.initializer.getText(), {
        $r: name => name, storedFloatingSurfaceColor: '#242426', storedControlBackgroundColor: '#2C2C2E', ...input
      });
    }
  }
  return style;
}

function backdrops(prompt, button) {
  const card = childStyle(prompt, 'FloatingPromptCard');
  const surface = childStyle('FloatingPromptCard', 'TopFloatingSurface', card);
  return [
    childStyle('TopFloatingSurface', 'FloatingGlassMaterialSurface', surface),
    childStyle(button, 'FloatingGlassMaterialSurface', childStyle(prompt, button))
  ];
}

for (const button of ['FloatingPromptActionButton', 'FloatingPromptMenuButton']) {
  test('translation card and ' + button + ' do not sample the moving page', () => {
    const layers = backdrops('WebpageTranslationPanel', button);
    assert.equal(layers.filter(layer => layer.backgroundBlurEnabled || layer.materialEnabled).length, 0);
    assert.deepEqual(layers.map(layer => layer.fallbackColor), ['#242426', '#2C2C2E']);
  });
}

test('ordinary action prompts retain their glass backgrounds', () => {
  const layers = backdrops('BrowserTopActionPromptCard', 'FloatingPromptActionButton');
  for (const layer of layers) {
    assert.equal(layer.backgroundBlurEnabled, true);
    assert.equal(layer.fallbackColor, 'app.color.browser_bottom_toolbar_glass_background');
  }
});

test('showing the idle card arms no timer and a finished job releases its tip timer', () => {
  const panel = components.get('WebpageTranslationPanel');
  const methods = panel.members.filter(node => ts.isMethodDeclaration(node) &&
    /^(aboutToAppear|aboutToDisappear|.*TipTimer)$/.test(node.name.text));
  const source = 'class TimerOwner {\n' + methods.map(m => m.getText()).join('\n') + '\n}';
  let count = 0;
  const owner = vm.runInNewContext(ts.transpile(source, {target: ts.ScriptTarget.ES2020}) +
    '\nnew TimerOwner()', {
    setInterval() { count++; return 1; },
    clearInterval() { count--; }
  });
  Object.assign(owner, {state:{canCancel:false}, translatingTipIndex:0, translatingTipTimer:0});
  owner.aboutToAppear();
  assert.equal(count, 0);
  const state = panel.members.find(member => member.name?.text === 'state');
  const handler = /@Watch\('([a-zA-Z]+)'\)/.exec(state.getText())[1];
  owner.state.canCancel = true;
  owner[handler]();
  owner[handler]();
  assert.equal(count, 1);
  owner.state.canCancel = false;
  owner[handler]();
  assert.equal(count, 0);
  owner.aboutToDisappear();
  assert.equal(count, 0);
});
