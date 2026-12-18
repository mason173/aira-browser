#!/usr/bin/env node
'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { test } = require('node:test');
const vm = require('node:vm');
const ts = require('./lib/deveco-typescript.cjs');

const root = path.resolve(__dirname, '../AiraBrowser/entry/src/main/ets');
const modules = new Map();
function load(filename) {
  if (modules.has(filename)) return modules.get(filename);
  const exports = {};
  const code = ts.transpileModule(fs.readFileSync(filename, 'utf8'), {
    compilerOptions: { target: ts.ScriptTarget.ES2021, module: ts.ModuleKind.CommonJS }
  }).outputText;
  vm.runInNewContext(code, {
    exports,
    require(id) {
      if (id === '@ohos.url') return { default: { URL: { parseURL: value => new URL(value) } } };
      assert.ok(id.startsWith('.'), 'Unexpected platform dependency ' + id);
      return load(path.resolve(path.dirname(filename), id + '.ets'));
    }
  }, { filename });
  modules.set(filename, exports);
  return exports;
}
const { createVideoCompatibilityProfileAcquisitionCapability: createRecipe } =
  load(path.join(root, 'services/media/VideoCompatibilityProfileAcquisitionRecipeService.ets'));

const videoUrl = 'https://cdn.example.test/video.mp4';
const audioUrl = 'https://cdn.example.test/audio.m4a';
const watchUrl = 'https://www.youtube.com/watch?v=abcdefghijk';

async function scan(recipe, pageUrl, globals, actualUrl = pageUrl, sensitiveForm = false) {
  const effects = [];
  const location = new URL(actualUrl);
  const page = {
    ...globals, location, URL, navigator: { userAgent: 'fixture' },
    document: { querySelector: () => sensitiveForm ? {} : null, get documentElement() { effects.push('read entire document'); return {}; } }
  };
  for (const name of ['XMLHttpRequest', 'fetch', 'setTimeout', 'setInterval', 'addEventListener',
    'MutationObserver', 'localStorage', 'sessionStorage', 'ytcfg']) {
    Object.defineProperty(page, name, { get() { effects.push(name); throw new Error(name); } });
  }
  page.window = new Proxy(page, {
    set(target, field) { effects.push('window write ' + String(field)); return false; }
  });
  let calls = 0;
  const controller = {
    async runJavaScript(script) {
      calls++;
      return vm.runInNewContext(script, page, { timeout: 200 });
    }
  };
  const capability = createRecipe(recipe, 'fixture');
  assert.equal(capability.getScheduler, undefined);
  const report = await capability.acquire(controller, pageUrl, Date.now(), 'private');
  assert.equal(calls, 1);
  assert.deepEqual(effects, []);
  return Array.from(report?.resources ?? [], item => item.url);
}

test('XLPlayer reads only existing lines and leaves no request state behind', async () => {
  const url = 'https://example.test/watch';
  const lines = { playLines: [{ url: videoUrl }], lines: [videoUrl, '/index.m3u8'] };
  assert.deepEqual(await scan('xlplayer_lines', url, lines), [videoUrl, 'https://example.test/index.m3u8']);
  assert.deepEqual(await scan('xlplayer_lines', url, { pid: 7 }), []);
  assert.deepEqual(await scan('xlplayer_lines', url, lines, 'https://elsewhere.example/'), []);
  assert.deepEqual(await scan('xlplayer_lines', url, { lines: [videoUrl + 'a'.repeat(5000)] }), []);
  assert.deepEqual(await scan('xlplayer_lines', url, { lines: [videoUrl.replaceAll('/', '\\/')] }), [videoUrl]);
});

test('Bilibili reads a bounded set of play info tracks, including nested JSON', async () => {
  const url = 'https://www.bilibili.com/video/demo';
  const video = [{ baseUrl: videoUrl }];
  video.length = 100000000;
  const globals = { __playinfo__: { data: { dash: { video, audio: [{ base_url: audioUrl }] } } } };
  Object.defineProperty(globals.__playinfo__, 'playInfo', { get() { throw new Error('page getter'); } });
  assert.deepEqual(await scan('bilibili_play_info', url, globals), [videoUrl, audioUrl]);
  const nested = { props: { pageProps: { playInfo: JSON.stringify({ data: { durl: [{ url: videoUrl }] } }) } } };
  assert.deepEqual(await scan('bilibili_play_info', url, { __NEXT_DATA__: nested }), [videoUrl]);
  assert.deepEqual(await scan('bilibili_play_info', url, globals, 'https://elsewhere.example/'), []);
});

test('YouTube reads a matching player response without page config, full DOM or extra requests', async () => {
  const response = {
    videoDetails: { videoId: 'abcdefghijk' },
    playabilityStatus: { status: 'OK' },
    streamingData: {
      formats: [{ itag: 18, url: videoUrl, mimeType: 'video/mp4; codecs="avc1, mp4a"' }]
    }
  };
  const fromArgs = { ytplayer: { config: { args: { player_response: JSON.stringify(response) } } } };
  assert.deepEqual(await scan('youtube_player', watchUrl, fromArgs), [videoUrl]);
  const globals = { ytInitialPlayerResponse: response };
  Object.defineProperty(response, 'metadata', { enumerable: true, get() { throw new Error('unrelated data'); } });
  assert.deepEqual(await scan('youtube_player', watchUrl, globals), [videoUrl]);
  assert.deepEqual(await scan('youtube_player', watchUrl, globals, watchUrl + '&t=4'), []);
  response.playabilityStatus.status = 'LOGIN_REQUIRED';
  assert.deepEqual(await scan('youtube_player', watchUrl, globals), []);
  response.playabilityStatus.status = 'OK';
  response.videoDetails.videoId = 'another0000';
  assert.deepEqual(await scan('youtube_player', watchUrl, globals), []);
  assert.deepEqual(await scan('youtube_player', watchUrl, {}), []);
});

test('YouTube keeps existing paired tracks and skips encrypted or incomplete formats', async () => {
  const tracks = [
    { itag: 137, mimeType: 'video/mp4', url: videoUrl },
    { itag: 140, mimeType: 'audio/mp4', url: audioUrl }
  ];
  const globals = { ytInitialPlayerResponse: {
    videoDetails: { videoId: 'abcdefghijk' }, streamingData: { adaptiveFormats: tracks }
  } };
  assert.deepEqual(await scan('youtube_player', watchUrl, globals), [videoUrl, audioUrl]);
  tracks[0].signatureCipher = 'unsupported';
  assert.deepEqual(await scan('youtube_player', watchUrl, globals), []);
  delete tracks[0].signatureCipher;
  tracks[1].url = '';
  assert.deepEqual(await scan('youtube_player', watchUrl, globals), []);
});

test('a sign-in form appearing between generic and site scans cancels the site read', async () => {
  const url = 'https://example.test/watch';
  assert.deepEqual(await scan('xlplayer_lines', url, { lines: [videoUrl] }, url, true), []);
  const bilibili = 'https://www.bilibili.com/video/demo';
  const info = { __playinfo__: { data: { durl: [{ url: videoUrl }] } } };
  assert.deepEqual(await scan('bilibili_play_info', bilibili, info, bilibili, true), []);
  const response = { videoDetails: { videoId: 'abcdefghijk' }, playabilityStatus: { status: 'OK' },
    streamingData: { formats: [{ itag: 18, url: videoUrl, mimeType: 'video/mp4' }] } };
  assert.deepEqual(await scan('youtube_player', watchUrl, { ytInitialPlayerResponse: response }, watchUrl, true), []);
});
