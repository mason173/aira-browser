#!/usr/bin/env node
'use strict';

// Replay the production title-bar callbacks and Window service. The native stub
// models a maximized window restoring as soon as startMoving is requested.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const { test } = require('node:test');
const ts = require('./lib/deveco-typescript.cjs');
const sourceRoot = path.resolve(__dirname, '../AiraBrowser/entry/src/main/ets');
const TouchType = { Down: 0, Up: 1, Move: 2, Cancel: 3 };
const SourceType = { Mouse: 1, TouchScreen: 2 };
const SourceTool = { Finger: 1, MOUSE: 3, TOUCHPAD: 4 };

function evaluate(source, globals = {}) {
  const exports = {};
  const code = ts.transpileModule(source, {
    compilerOptions: { target: ts.ScriptTarget.ES2021, module: ts.ModuleKind.CommonJS }
  }).outputText;
  vm.runInNewContext(code, { exports, TouchType, SourceType, SourceTool,
    canIUse: capability => capability === 'SystemCapability.Window.SessionManager', require: () => ({}), ...globals });
  return exports;
}

const { BrowserLargeScreenWindowChromeService } = evaluate(fs.readFileSync(
  path.join(sourceRoot, 'services/browser/BrowserLargeScreenWindowChromeService.ets'), 'utf8'));

function callback(service, surface) {
  const source = fs.readFileSync(path.join(sourceRoot,
    `app/components/browser/BrowserLargeScreen${surface}.ets`), 'utf8');
  let match;
  if (surface === 'NavigationToolbarSurface') {
    const dragArea = source.slice(source.indexOf('.width(BROWSER_LARGE_SCREEN_TITLE_BAR_MIN_DRAG_WIDTH_VP)'));
    match = dragArea.match(/\.onTouch\(\(event: TouchEvent\): void => \{([\s\S]*?)\n            \}\)/);
  } else {
    match = source.match(/private handleWindowMoveTouch\(event: TouchEvent\): void \{([\s\S]*?)\n  \}/);
  }
  assert.ok(match, `${surface} must retain a title-bar touch callback`);
  return evaluate(`export function handle(event: TouchEvent): void {${match[1]}\n}`, {
    sharedBrowserLargeScreenWindowChromeService: service
  }).handle;
}

function fixture(surface = 'TabStripSurface', service = new BrowserLargeScreenWindowChromeService(), id = 'main') {
  const native = {
    status: 'MAXIMIZE', anchors: [], density: 1,
    rect: { left: 0, top: 28, width: 1080, height: 692 },
    get moves() { return this.anchors.length; },
    getUIContext() { return { vp2px: value => value * this.density }; },
    getWindowProperties() { return { windowRect: this.rect }; },
    setWindowDecorVisible() {},
    startMoving(...offsets) { this.anchors.push(offsets); this.status = 'FLOATING'; return Promise.resolve(); }
  };
  service.registerWindow(id, native);
  const lease = service.activate(id);
  const ui = { windowChromeLeaseId: lease, windowMoveEnabled: true, presentation: { windowMoveEnabled: true } };
  const handle = callback(service, surface);
  return { service, native, lease, ui,
    send(type, x = 100, y = 20, pointerId = 1, extraTouches = [], input = {}) {
      const point = {
        id: pointerId, x: x - 50, y: y - 4, windowX: x, windowY: y,
        displayX: x + native.rect.left / native.density, displayY: y + native.rect.top / native.density
      };
      handle.call(ui, { type, source: SourceType.Mouse, sourceTool: SourceTool.MOUSE, ...input,
        changedTouches: [point], touches: [point, ...extraTouches] });
    }
  };
}

for (const surface of ['TabStripSurface', 'VerticalTabsSidebar', 'NavigationToolbarSurface']) {
  test(`${surface}: clicking a maximized title bar preserves its size`, () => {
    const f = fixture(surface);
    f.send(TouchType.Down);
    assert.equal(f.native.status, 'MAXIMIZE', 'a press must not restore the window');
    f.send(TouchType.Up);
    assert.equal(f.native.moves, 0);
  });

  test(`${surface}: jitter is ignored and an intentional drag starts exactly once`, () => {
    const f = fixture(surface);
    f.send(TouchType.Move, 150);
    assert.equal(f.native.moves, 0, 'movement without a press must not drag');
    f.send(TouchType.Down);
    f.send(TouchType.Move, 102, 22);
    assert.equal(f.native.moves, 0, 'small pointer jitter must preserve maximization');
    f.send(TouchType.Move, 108);
    f.send(TouchType.Move, 120);
    assert.equal(f.native.moves, 1);
    f.send(TouchType.Up, 120);
    f.send(TouchType.Down, 120);
    f.send(TouchType.Move, 120, 30);
    assert.equal(f.native.moves, 2, 'the next gesture can drag vertically');
    assert.deepEqual(f.native.anchors, [[100, 20], [120, 20]]);
  });

  for (const end of [TouchType.Up, TouchType.Cancel]) {
    test(`${surface}: ${end === TouchType.Up ? 'release' : 'cancel'} clears the pending drag`, () => {
      const f = fixture(surface);
      f.send(TouchType.Down);
      f.send(end);
      f.send(TouchType.Move, 120);
      assert.equal(f.native.moves, 0);
    });
  }
}

// Approximate screen positions in the 1080 x 720 recording. The title bar starts at y=28.
for (const [downX, downY, moveX, moveY] of [[737, 44, 700, 135], [813, 52, 798, 75]]) {
  test(`fast drag from maximized at (${downX}, ${downY}) passes the original window-local grab point in px`, () => {
    const f = fixture();
    f.native.density = 1.5;
    const sendScreenPoint = (type, x, y) =>
      f.send(type, x / f.native.density, (y - f.native.rect.top) / f.native.density);
    sendScreenPoint(TouchType.Down, downX, downY);
    sendScreenPoint(TouchType.Move, moveX, moveY);
    assert.deepEqual(f.native.anchors, [[downX, downY - 28]]);
    sendScreenPoint(TouchType.Move, moveX, moveY + 80);
    assert.equal(f.native.moves, 1);
  });
}

test('a touchpad drag uses the floating window density and stays inside its pixel bounds', () => {
  const first = fixture();
  const f = fixture('VerticalTabsSidebar', first.service, 'second');
  f.native.status = 'FLOATING';
  f.native.rect = { left: 350, top: 160, width: 720, height: 450 };
  f.native.density = 2;
  const pad = { source: SourceType.TouchScreen, sourceTool: SourceTool.TOUCHPAD };
  f.send(TouchType.Down, 359.9, 10.8, 1, [], pad);
  f.send(TouchType.Move, 380, 60, 1, [], pad);
  assert.deepEqual(f.native.anchors, [[719, 22]]);
  assert.equal(first.native.moves, 0);
});

test('finger dragging keeps the system touch tracking path', () => {
  const f = fixture();
  const finger = { source: SourceType.TouchScreen, sourceTool: SourceTool.Finger };
  f.send(TouchType.Down, 100, 20, 1, [], finger);
  f.send(TouchType.Move, 120, 40, 1, [], finger);
  assert.deepEqual(f.native.anchors, [[]]);
});

test('invalid coordinates or a missing window area discard the drag without an unanchored retry', () => {
  const f = fixture();
  f.send(TouchType.Down, NaN);
  f.send(TouchType.Move, 150);
  f.send(TouchType.Down);
  f.send(TouchType.Move, Infinity);
  f.send(TouchType.Move, 150);
  f.send(TouchType.Down);
  f.native.rect.width = 0;
  f.send(TouchType.Move, 150);
  f.native.rect.width = 1080;
  f.send(TouchType.Move, 180);
  assert.equal(f.native.moves, 0);
});

test('a native error consumes just one drag and never retries without the cursor position', async () => {
  const f = fixture();
  const startMoving = f.native.startMoving;
  f.native.startMoving = function (...offsets) {
    this.anchors.push(offsets);
    if (this.moves === 1) throw new Error('window changing state');
    return Promise.reject(new Error('move rejected'));
  };
  for (const x of [100, 200]) {
    f.send(TouchType.Down, x);
    f.send(TouchType.Move, x + 12);
    await Promise.resolve();
    f.send(TouchType.Move, x + 24);
    f.send(TouchType.Up);
  }
  f.native.startMoving = startMoving;
  f.send(TouchType.Down, 300);
  f.send(TouchType.Move, 320);
  assert.deepEqual(f.native.anchors, [[100, 20], [200, 20], [300, 20]]);
  assert.equal(f.native.status, 'FLOATING');
});

test('a different pointer or a multi-touch gesture cannot start the pending drag', () => {
  const f = fixture();
  f.send(TouchType.Down);
  f.send(TouchType.Move, 140, 20, 2);
  assert.equal(f.native.moves, 0);
  f.send(TouchType.Down);
  f.send(TouchType.Down, 100, 20, 2, [{ id: 1, windowX: 100, windowY: 20 }]);
  f.send(TouchType.Move, 140);
  assert.equal(f.native.moves, 0);
});

test('each native window owns its pending gesture', () => {
  const first = fixture();
  const second = fixture('TabStripSurface', first.service, 'second');
  first.send(TouchType.Down);
  second.send(TouchType.Move, 140);
  assert.equal(second.native.moves, 0);
  first.send(TouchType.Move, 140);
  assert.equal(first.native.moves, 1);
});

test('restoring system chrome or rebinding a window invalidates its pending gesture', () => {
  const f = fixture();
  f.send(TouchType.Down);
  f.service.restoreLease(f.lease);
  f.service.activate('main');
  f.send(TouchType.Move, 140);
  assert.equal(f.native.moves, 0);
  f.send(TouchType.Down);
  f.service.rebindWindow('main', 'renamed', f.native);
  f.send(TouchType.Move, 140);
  assert.equal(f.native.moves, 0);
});

test('disabled movement and empty touch data discard a pending gesture', () => {
  const f = fixture();
  f.send(TouchType.Down);
  f.ui.presentation.windowMoveEnabled = false;
  f.send(TouchType.Move, 140);
  f.ui.presentation.windowMoveEnabled = true;
  f.send(TouchType.Move, 150);
  assert.equal(f.native.moves, 0);
  f.send(TouchType.Down);
  callback(f.service, 'TabStripSurface').call(f.ui, { type: TouchType.Move, touches: [], changedTouches: [] });
  f.send(TouchType.Move, 150);
  assert.equal(f.native.moves, 0);
});
