// Synthetic pixels and a fake UIContext only. No system snapshot API is called.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { test } = require('node:test');
const vm = require('node:vm');
const ts = require('./lib/deveco-typescript.cjs');
const filename = path.resolve(__dirname,
  '../AiraBrowser/entry/src/main/ets/services/browser/BrowserWebTopSafeAreaColorSampler.ets');
const code = ts.transpileModule(fs.readFileSync(filename, 'utf8'), {
  compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 }
}).outputText;
const api = {};
vm.runInNewContext(code, { exports: api, require(name) {
  if (name === '@kit.ImageKit') return { image: { AntiAliasingLevel: { LOW: 1 } } };
  if (name === '@kit.PerformanceAnalysisKit') return { hilog: { warn() {} } };
  throw new Error(name);
} }, { filename });
const sampler = new api.BrowserWebTopSafeAreaColorSampler();

// The old string buckets broke ties by first appearance. Keep this oracle independent
// of the numeric key implementation, including the near-black / near-white penalty.
function reference(bytes) {
  const buckets = {};
  let visible = 0;
  for (let offset = 0; offset + 3 < bytes.length; offset += 4) {
    const [r, g, b, alpha] = bytes.subarray(offset, offset + 4);
    if (alpha / 255 < 0.92) continue;
    const key = [r, g, b].map(n => Math.floor(n / 24)).join(':');
    const bucket = buckets[key] ??= { values: [0, 0, 0], count: 0, luminance: 0 };
    bucket.values[0] += r;
    bucket.values[1] += g;
    bucket.values[2] += b;
    bucket.luminance += (0.2126 * r + 0.7152 * g + 0.0722 * b) / 255;
    bucket.count++;
    visible++;
  }
  if (visible < 24) return { color: '', reason: 'too_few_pixels', dominantRatio: 0, confidence: 0 };
  const best = Object.values(buckets).sort((a, b) => b.count - a.count)[0];
  const dominantRatio = best.count / visible;
  const y = best.luminance / best.count;
  const confidence = Math.max(0, dominantRatio - (y < 0.03 || y > 0.98 ? 0.08 : 0));
  const ok = dominantRatio >= 0.34 && confidence >= 0.42;
  const hex = best.values.map(n => Math.round(n / best.count).toString(16).padStart(2, '0')).join('');
  return { color: ok ? '#' + hex.toUpperCase() : '', reason: ok ? 'sampled' : 'low_confidence',
    dominantRatio, confidence };
}

test('bucket order, opacity, confidence and rounded RGB match the original algorithm', () => {
  let seed = 91;
  const random = () => (seed = seed * 16807 % 2147483647) % 256;
  const white = [255, 255, 255, 255], black = [0, 0, 0, 255];
  const patches = [
    [white, black], [black, white], [[24, 48, 72, 235], [47, 71, 95, 255]],
    [[255, 0, 0, 234], [23, 47, 71, 235]], [white, black, [255, 0, 255, 255]]
  ];
  for (let n = 0; n < 56; n++) {
    const size = n === 5 ? 23 : n === 6 ? 24 : 48 * 28;
    const bytes = new Uint8Array(4 * size);
    for (let i = 0; i < size; i++) {
      const row = patches[n];
      bytes.set(row ? row[i % row.length] : i < n * 24 ? white : [random(), random(), random(), 255], 4 * i);
    }
    const { sampleWidth, sampleHeight, ...actual } = sampler.resolveColorFromBuffer(bytes.buffer, size, 1);
    assert.deepEqual(actual, reference(bytes));
  }
});

function fixture({ width = 1200, height = 2600, inset = 16, round = Math.floor, fault, canRetry } = {}) {
  const requests = [], releases = [], crops = [];
  const size = { width, height };
  let bytes;
  const uiContext = {
    getComponentUtils() {
      if (fault === 'geometry') throw new Error('no layout');
      return { getRectangleById: () => ({ size: { ...size } }) };
    },
    getComponentSnapshot: () => ({ async get(id, options) {
      const region = options.region;
      requests.push({ id, ...options });
      if (fault === 'all' || (region && fault === 'unsupported')) throw new Error('unavailable');
      if (region && fault === 'resize') size.width += 200;
      const w = round((region?.right ?? size.width) * options.scale);
      const h = round((fault === 'ignored' ? size.height : region?.bottom ?? size.height) * options.scale);
      const snapshot = {
        getImageInfoSync() {
          if (region && fault === 'info') throw new Error('no dimensions');
          return { size: { width: region && fault === 'width' ? w - 10 : w,
            height: region && fault === 'short' ? 5 : h } };
        },
        async createCroppedAndScaledPixelMap(crop, xScale, yScale, filter) {
          crops.push({ x: crop.x, y: crop.y, ...crop.size, xScale, yScale, filter });
          if (region && fault === 'crop') throw new Error('crop');
          const outWidth = Math.round(crop.size.width * xScale);
          bytes = new Uint8Array(outWidth * crop.size.height * 4);
          for (let y = 0; y < crop.size.height; y++) {
            for (let x = 0; x < outWidth; x++) {
              const red = fault === 'mixed' ? (x % 4) * 48 : 48 + y % 20;
              bytes.set([red, 96 + x % 20, 240 + y % 16, 255], 4 * (y * outWidth + x));
            }
          }
          if (region && fault === 'transparent') bytes.fill(0);
          const sample = {
            getPixelBytesNumber: () => bytes.length,
            async readPixelsToBuffer(buffer) {
              if (region && fault === 'read') throw new Error('read');
              new Uint8Array(buffer).set(bytes);
            },
            async release() { releases.push('sample'); }
          };
          return fault === 'alias' ? Object.assign(snapshot, {
            getPixelBytesNumber: sample.getPixelBytesNumber, readPixelsToBuffer: sample.readPixelsToBuffer
          }) : sample;
        },
        async release() { releases.push('snapshot'); }
      };
      return snapshot;
    } })
  };
  const run = (componentSnapshotId = '  tab  ') => sampler.sample({
    componentSnapshotId, uiContext, systemTopInsetPx: inset, contentGapPx: inset ? 16 : 0, canRetry
  });
  return { run, requests, releases, crops, pixels: () => bytes };
}

test('the source strip spans the original width and retains all scaled sample rows', async () => {
  for (const round of [Math.floor, Math.ceil, Math.round]) {
    for (const [width, inset, rows] of [[1200, 16, 28], [1081, 0, 18], [731, 5.5, 22], [239, 1, 17]]) {
      const f = fixture({ width, inset, round });
      const result = await f.run();
      assert.equal(f.requests.length, 1);
      const { id, region, scale, waitUntilRenderFinished } = f.requests[0];
      assert.equal(id, 'tab');
      assert.equal(scale, 0.18);
      assert.equal(waitUntilRenderFinished, false);
      assert.ok(region && region.left === 0 && region.top === 0 && region.right === width);
      assert.ok(region.bottom * scale >= rows && region.bottom <= 220);
      const oldWidth = round(width * scale), sampleWidth = Math.min(48, oldWidth);
      assert.deepEqual(f.crops, [{ x: 0, y: 0, width: oldWidth, height: rows,
        xScale: sampleWidth / oldWidth, yScale: 1, filter: 1 }]);
      assert.deepEqual({ ...result }, { ...reference(f.pixels()), sampleWidth, sampleHeight: rows });
      assert.deepEqual(f.releases, ['sample', 'snapshot']);
    }
  }
});

test('uncertain bounds use the original path, and rejected or short regional reads retry once', async () => {
  for (const options of [{ fault: 'geometry' }, { height: 87 }, { width: 1200.4 }]) {
    const f = fixture(options);
    const result = await f.run();
    assert.equal(f.requests.length, 1);
    assert.equal(f.requests[0].region, undefined);
    assert.equal(result.sampleHeight, options.height ? Math.floor(87 * 0.18) : 28);
  }
  for (const fault of ['unsupported', 'width', 'short', 'info', 'crop', 'read', 'resize']) {
    const f = fixture({ fault });
    const result = await f.run();
    assert.equal(f.requests.length, 2, fault);
    assert.ok(f.requests[0].region && !f.requests[1].region, fault);
    assert.equal(result.color, reference(f.pixels()).color, fault);
    assert.equal(result.sampleHeight, 28);
    const failed = fault === 'unsupported' ? [] : fault === 'read' ? ['sample', 'snapshot'] : ['snapshot'];
    assert.deepEqual(f.releases, [...failed, 'sample', 'snapshot'], fault);
  }
});

test('a stale caller vetoes retry, aliases release once, and failed reads return an empty result', async () => {
  const stale = fixture({ fault: 'read', canRetry: () => false });
  assert.equal((await stale.run()).color, '');
  assert.equal(stale.requests.length, 1);
  assert.deepEqual(stale.releases, ['sample', 'snapshot']);
  const alias = fixture({ fault: 'alias', width: 240 });
  assert.equal((await alias.run()).reason, 'sampled');
  assert.deepEqual(alias.releases, ['snapshot']);
  const error = fixture({ fault: 'all' });
  assert.equal((await error.run('  ')).reason, 'missing_snapshot_id');
  assert.equal(error.requests.length, 0);
  assert.equal((await error.run()).reason, 'sample_failed');
  assert.equal(error.requests.length, 2);
});

test('a transparent strip can recover the Web surface, while mixed colors or an ignored region need no retry', async () => {
  let checks = 0;
  const canRetry = () => { checks++; return true; };
  const skipped = fixture({ fault: 'ignored', canRetry });
  assert.equal((await skipped.run()).reason, 'sampled');
  assert.equal(skipped.requests.length, 1);
  const mixed = fixture({ fault: 'mixed', canRetry });
  assert.equal((await mixed.run()).reason, 'low_confidence');
  assert.equal(mixed.requests.length, 1);
  assert.equal(checks, 0);
  const missing = fixture({ fault: 'transparent', canRetry });
  assert.equal((await missing.run()).reason, 'sampled');
  assert.equal(checks, 1);
  assert.equal(missing.requests.length, 2);
  assert.deepEqual(missing.releases, ['sample', 'snapshot', 'sample', 'snapshot']);
});
