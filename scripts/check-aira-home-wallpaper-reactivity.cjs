// Replay the actual ArkUI image update. Bing and custom photos share the same branch,
// so changing the selection must not require mounting a new HomeWallpaperLayer.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const ts = require('./lib/deveco-typescript.cjs');

const mode = process.argv[2] || 'debug';
assert.ok(['debug', 'release'].includes(mode));
const file = path.resolve(__dirname, '../AiraBrowser/entry/build/default/cache/default/default@CompileArkTS',
  `esmodule/${mode}/entry/src/main/ets/app/components/browser/HomeWallpaperLayer.ts`);
const source = fs.readFileSync(file, 'utf8');
const builder = source.match(/    private buildStillImage\([\s\S]*?\n    \}/);
const mount = source.match(/this\.state\.kind === 'image'[\s\S]*?(this\.buildStillImage\.bind\(this\)\(.*?\);)/);
assert.ok(builder && mount, 'expected the compiled home image builder and its mount call');
const probe = ts.transpileModule(`class Layer {
  mount() { ${mount[1]} }
  ${builder[0]}
}
new Layer();`, { compilerOptions: { target: ts.ScriptTarget.ES2020 } }).outputText;

let imagePath;
let update;
const noop = () => {};
const layer = vm.runInNewContext(probe, {
  Image: {
    create(value) { imagePath = value; },
    width: noop, height: noop, objectFit: noop, interpolation: noop, backgroundColor: noop, hitTestBehavior: noop
  },
  ImageFit: {}, ImageInterpolation: {}, HitTestMode: {}
}, { filename: file });
layer.resolveThemeBackgroundColor = noop;
layer.observeComponentCreation2 = callback => { update = callback; callback(1, true); };
layer.state = { kind: 'image', mode: 'bing', imagePath: 'bing-today.jpg' };
layer.mount();
assert.equal(imagePath, 'bing-today.jpg');
for (const [mode, next] of [['custom', 'photo.jpg'], ['custom', 'replacement.jpg'],
  ['bing', 'bing-today.jpg'], ['bing', 'bing-tomorrow.jpg']]) {
  layer.state = { kind: 'image', mode, imagePath: next };
  update(1, false);
  assert.equal(imagePath, next, `mounted Home must switch to ${next} immediately, still showing ${imagePath}`);
}
console.log('Home wallpaper switches between Bing and custom photos on the same mounted image.');
