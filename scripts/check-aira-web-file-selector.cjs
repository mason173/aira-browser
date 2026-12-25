const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const ts = require('./lib/deveco-typescript.cjs');

const root = path.resolve(__dirname, '../AiraBrowser/entry/src/main/ets');
const FileSelectorMode = {
  FileOpenMode: 0,
  FileOpenMultipleMode: 1,
  FileOpenFolderMode: 2,
  FileSaveMode: 3
};
const sources = new Map();

function load(id, modules) {
  const filename = path.join(root, `${id}.ets`);
  if (!sources.has(id)) {
    sources.set(id, ts.transpileModule(fs.readFileSync(filename, 'utf8'), {
      compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 }, fileName: filename
    }).outputText);
  }
  const module = { exports: {} };
  vm.runInNewContext(sources.get(id), {
    module, exports: module.exports, FileSelectorMode, $r: key => key,
    require: name => modules[name] ?? modules[path.basename(name)] ?? {}
  }, { filename });
  return module.exports;
}

function fixture({ uris = ['file://media/Photo/1/IMG_1/image.jpg'], fail = false } = {}) {
  const calls = [];
  const context = {};
  const lifecycle = [];
  const messages = [];
  const complete = [];
  const modules = {
    AppResourceText: { resolveAppResourceText: resource => resource },
    '@kit.CoreFileKit': { picker: {
      DocumentSelectOptions: class {},
      DocumentSaveOptions: class {},
      DocumentViewPicker: class {
        constructor(abilityContext) { assert.equal(abilityContext, context); }
        async select(options) {
          calls.push({ type: 'file', options });
          return uris;
        }
        async save(options) {
          calls.push({ type: 'save', options });
          if (fail) throw new Error('picker unavailable');
          return uris;
        }
      }
    } },
    '@kit.MediaLibraryKit': { photoAccessHelper: {
      PhotoViewMIMETypes: { IMAGE_TYPE: 'image/*', VIDEO_TYPE: 'video/*', IMAGE_VIDEO_TYPE: '*/*' },
      PhotoSelectOptions: class {},
      PhotoViewPicker: class {
        async select(options) {
          calls.push({ type: 'gallery', options });
          return { photoUris: uris };
        }
      }
    } },
    '@kit.CameraKit': {
      camera: { CameraPosition: { CAMERA_POSITION_BACK: 1 } },
      cameraPicker: {
        PickerMediaType: { PHOTO: 'photo', VIDEO: 'video' },
        async pick(abilityContext, modes, profile) {
          assert.equal(abilityContext, context);
          calls.push({ type: 'camera', modes, profile });
          return { resultCode: uris.length === 0 ? -1 : 0, resultUri: uris[0] ?? '' };
        }
      }
    },
    '@kit.PerformanceAnalysisKit': { hilog: { warn() {}, error() {} } },
    WebPermissionCoordinator: { WebPermissionCoordinator: class {} },
    HttpAuthCredentialPolicyService: { HttpAuthCredentialPolicyService: class {} },
    WebSslErrorPolicyService: { WebSslErrorPolicyService: class {} }
  };
  const { WebRuntimeBridge } = load('core/web/WebRuntimeBridge', modules);
  modules.WebFileSelectorPolicyService = load('services/web/WebFileSelectorPolicyService', modules);
  const { BrowserWebCapabilityPromptApplicationCoordinator } =
    load('core/browser/BrowserWebCapabilityPromptApplicationCoordinator', modules);
  const tabId = 'upload-tab';
  let finish;
  const finished = new Promise(resolve => { finish = resolve; });
  const coordinator = new BrowserWebCapabilityPromptApplicationCoordinator({
    webRuntimeBridge: new WebRuntimeBridge({}),
    backgroundSessionSyncCoordinator: {
      protect: id => lifecycle.push(['protect', id]),
      release: id => { lifecycle.push(['release', id]); finish(); }
    },
    browserFaultClassifier: { classifyFileSelectorFailure: () => ({ userMessage: 'picker error' }) }
  }, {
    resolveAbilityContext: () => context,
    resolveEffectHandler: () => ({ apply: effect => messages.push(effect) })
  });

  const { BrowserWebEventHostCoordinator } = load('core/browser/BrowserWebEventHostCoordinator', modules);
  const callbacks = new BrowserWebEventHostCoordinator().buildCallbacks({
    onShowFileSelector: (id, event) => coordinator.handleShowFileSelector(id, event)
  });

  async function choose({
    mode = FileSelectorMode.FileOpenMode, mimeTypes = [], suffixes = [], capture = false, suggestedName = ''
  } = {}) {
    const handled = callbacks.onShowFileSelector(tabId, {
      fileSelector: {
        getMode: () => mode,
        getMimeTypes: () => mimeTypes,
        getAcceptType: () => suffixes,
        isCapture: () => capture,
        getSuggestedName: () => suggestedName
      },
      result: { handleFileList: result => complete.push(Array.from(result)) }
    });
    if (handled) {
      assert.deepEqual(lifecycle, [['protect', tabId]]);
      await finished;
      assert.deepEqual(lifecycle, [['protect', tabId], ['release', tabId]]);
      assert.equal(complete.length, 1);
    }
    return handled;
  }

  return { calls, choose, complete, lifecycle, messages, uris };
}

function assertArkWebOwnsSelection(fixture) {
  assert.deepEqual(fixture.calls, [], 'Aira must not open a competing picker');
  assert.deepEqual(fixture.complete, [], 'ArkWeb owns completion and cancellation');
  assert.deepEqual(fixture.lifecycle, []);
  assert.deepEqual(fixture.messages, []);
}

test('the same image-only upload request from Gallery or Files opens the ArkWeb chooser', async () => {
  const request = { mimeTypes: ['image/*'], suffixes: ['.jpg', '.png'] };
  for (const entry of ['Gallery', 'Files']) {
    const f = fixture();
    assert.equal(await f.choose(request), false, entry);
    assertArkWebOwnsSelection(f);
  }
});

test('single-file and multiple-file uploads leave type filtering and selection to ArkWeb', async () => {
  for (const request of [
    { mimeTypes: ['application/pdf'], suffixes: ['.pdf'] },
    { mode: FileSelectorMode.FileOpenMultipleMode, mimeTypes: ['image/*'], suffixes: ['.jpg', '.png'] },
    { mode: FileSelectorMode.FileOpenMultipleMode, mimeTypes: ['*/*'] }
  ]) {
    const f = fixture();
    assert.equal(await f.choose(request), false);
    assertArkWebOwnsSelection(f);
  }
});

test('ArkWeb handles explicit capture requests', async () => {
  const f = fixture();
  assert.equal(await f.choose({ mimeTypes: ['image/*'], suffixes: ['.jpg'], capture: true }), false);
  assertArkWebOwnsSelection(f);
});

test('explicit save requests still return the approved document URI', async () => {
  const f = fixture({ uris: ['file://docs/storage/Users/currentUser/image.png'] });
  assert.equal(await f.choose({
    mode: FileSelectorMode.FileSaveMode, suffixes: ['.png'], suggestedName: 'image.png'
  }), true);
  assert.deepEqual(f.complete, [f.uris]);
  assert.deepEqual(f.calls.map(call => call.type), ['save']);
  assert.deepEqual(Array.from(f.calls[0].options.newFileNames), ['image.png']);
  assert.match(f.calls[0].options.fileSuffixChoices.join(','), /\.png/);
});

test('an unsupported folder upload returns an empty list', async () => {
  const f = fixture();
  assert.equal(await f.choose({ mode: FileSelectorMode.FileOpenFolderMode }), true);
  assert.deepEqual(f.complete, [[]]);
  assert.deepEqual(f.calls, []);
});

test('a failed save picker completes the custom request with an empty list', async () => {
  const f = fixture({ fail: true });
  assert.equal(await f.choose({ mode: FileSelectorMode.FileSaveMode, suggestedName: 'image.png' }), true);
  assert.deepEqual(f.complete, [[]]);
  assert.deepEqual(f.calls.map(call => call.type), ['save']);
  assert.equal(f.messages.some(effect => effect.kind === 'error'), true);
});
