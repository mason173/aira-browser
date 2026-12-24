// Exercise the package index and GM manifest together across process interruptions.
const assert = require('node:assert/strict');
const { test } = require('node:test');
const { environment, storage, platformRoot } = require('./lib/aira-userscript-fixture.cjs');

const settings = 'aira_browser_userscripts';
const indexOf = data => JSON.parse(data.preferences.get(settings).get('user_script_settings'));
const id = 'script-0';
const pendingManifest = platformRoot + '/manifest.json.pending';
const dataForTest = () => storage({ count: 2, hint: true, valueBytes: 8, sourceBytes: 96, dependencyBytes: 2, resourceBytes: 1 });
const snapshot = data => ({
  files: new Map([...data.files].map(([name, bytes]) => [name, Buffer.from(bytes)])),
  preferences: new Map([...data.preferences].map(([name, values]) => [name, new Map(values)]))
});
async function open(data, options = {}) {
  const e = environment(data, options);
  await e.readiness.initializeExecutionState();
  return e;
}
function verify(e, retained) {
  assert.equal(e.repository.findScript(id)?.enabled, retained ? true : undefined);
  assert.equal(e.readiness.findExecutionReadyScript(id)?.enabled, retained ? true : undefined);
  assert.equal(e.values.readCommittedValueJson(id, 'fixture-value'), retained ? '"vvvvvvvv"' : undefined);
  assert.equal(e.values.readCommittedValueJson('script-1', 'fixture-value'), '"vvvvvvvv"');
}

test('failed package intent never touches GM data or diagnostics and can be retried', async () => {
  const data = dataForTest();
  let armed = false;
  const e = await open(data, { beforeFlush(name) {
    if (armed && name === settings) throw Error('index unavailable');
  } });
  const lifecycle = e.lifecycle();
  const resets = [];
  lifecycle.runtimeStateRepository = { deleteScriptState: async target => resets.push(target) };
  armed = true;
  await assert.rejects(lifecycle.deleteScript(id), /index unavailable/);
  assert.deepEqual(resets, []);
  assert.ok(!e.metrics.fileWrites.some(entry => entry.filename === pendingManifest));
  verify(e, true);
  verify(await open(snapshot(data)), true);
  armed = false;
  await lifecycle.deleteScript(id);
  assert.deepEqual(resets, [id]);
  verify(await open(data), false);
});

test('restart resolves the same intent on either side of the manifest commit', async () => {
  const data = dataForTest();
  let before, after;
  const e = await open(data, {
    beforeWrite(filename) {
      if (filename === pendingManifest) before = snapshot(data);
    },
    beforeUnlink(filename) {
      if (filename.startsWith(platformRoot + '/scripts/') && !after) after = snapshot(data);
    }
  });
  await e.lifecycle().deleteScript(id);
  for (const [copy, keep] of [[before, true], [after, false]]) {
    assert.equal(indexOf(copy).pendingRemovalId, id);
    const locked = snapshot(copy);
    const manifest = platformRoot + '/manifest.json';
    const original = locked.files.get(manifest);
    let failRead = true;
    const blocked = environment(locked, { beforeRead(filename) {
      if (failRead && filename === manifest) throw Error('manifest unavailable');
    } });
    await assert.rejects(blocked.readiness.initializeExecutionState());
    assert.equal(indexOf(locked).pendingRemovalId, id);
    assert.equal(locked.files.get(manifest), original);
    failRead = false;
    await blocked.readiness.initializeExecutionState();
    verify(blocked, keep);
    const reopened = await open(copy);
    verify(reopened, keep);
    assert.equal([...copy.files.keys()].filter(path => path.includes('/scripts/')).length, keep ? 2 : 1);
    assert.equal(indexOf(copy).pendingRemovalId, undefined);
    assert.equal(indexOf(copy).packages.length, keep ? 2 : 1);
    verify(await open(copy), keep);
  }
});

test('an unreadable or missing manifest never decides whether an interrupted deletion committed', async () => {
  const data = dataForTest();
  let crashed;
  const e = await open(data, {
    beforeWrite(filename) { if (filename === pendingManifest) crashed = snapshot(data); }
  });
  await e.lifecycle().deleteScript(id);
  const manifest = platformRoot + '/manifest.json';
  for (const bytes of [undefined, Buffer.from('{')]) {
    const copy = snapshot(crashed);
    if (bytes) copy.files.set(manifest, bytes);
    else copy.files.delete(manifest);
    await assert.rejects(open(copy));
    assert.equal(indexOf(copy).pendingRemovalId, id);
    assert.equal(copy.files.get(manifest), bytes);
    assert.equal([...copy.files.keys()].filter(path => path.includes('/scripts/')).length, 2);
  }
});

test('failed manifest readback rolls back both stores even if intent rollback is interrupted', async () => {
  const data = dataForTest();
  let armed = false, writes = 0;
  const e = await open(data, {
    beforeRead(filename) {
      if (armed && filename === pendingManifest) throw Error('readback failed');
    },
    beforeUnlink(filename) {
      if (armed && filename === platformRoot + '/manifest.json') throw Error('manifest locked');
    },
    beforeFlush(name) {
      if (armed && name === settings && ++writes === 2) throw Error('rollback interrupted');
    }
  });
  armed = true;
  await assert.rejects(e.lifecycle().deleteScript(id));
  verify(e, true);
  assert.equal(indexOf(data).pendingRemovalId, id);
  verify(await open(data), true);
  assert.equal(indexOf(data).pendingRemovalId, undefined);
});

test('after manifest ACK a failed final index write cannot revive the script or block reinstallation', async () => {
  const data = dataForTest();
  let armed = false, writes = 0;
  const e = await open(data, { beforeFlush(name) {
    if (armed && name === settings && ++writes === 2) throw Error('finalization interrupted');
  } });
  const original = e.repository.findScript(id);
  const lifecycle = e.lifecycle();
  lifecycle.runtimeStateRepository = { deleteScriptState: async () => { throw Error('diagnostics unavailable'); } };
  armed = true;
  await lifecycle.deleteScript(id);
  verify(e, false);
  assert.equal(indexOf(data).pendingRemovalId, id);
  await new Promise(resolve => setImmediate(resolve));
  const reopened = await open(data);
  verify(reopened, false);
  assert.equal(indexOf(data).pendingRemovalId, undefined);
  await reopened.repository.saveInstalledState(original);
  const final = await open(data);
  assert.ok(final.readiness.findExecutionReadyScript(id));
  assert.equal(final.values.readCommittedKeys(id).length, 0);
});

test('retirement stops late writes, preserves queued settings and lets another script commit', async () => {
  const data = dataForTest();
  let announce, release, fail = false;
  const started = new Promise(resolve => { announce = resolve; });
  const gate = new Promise(resolve => { release = resolve; });
  const e = await open(data, {
    beforeWrite(filename) { if (filename === pendingManifest) announce(); },
    manifestWriteGate: gate,
    beforeRead(filename) {
      if (fail && filename === pendingManifest) throw Error('rollback');
    }
  });
  const change = key => [{ operation: 'set', key, valueJson: '123' }];
  const first = e.values.commitMutations(id, change('queued'));
  const deleting = e.lifecycle().deleteScript(id);
  await started;
  assert.equal(e.readiness.findExecutionReadyScript(id), undefined);
  assert.ok(e.readiness.findExecutionReadyScript('script-1'));
  await assert.rejects(e.values.commitMutations(id, change('late')), /unavailable/);
  const unrelated = e.values.commitMutations('script-1', change('unrelated'));
  fail = true;
  release();
  await first;
  await assert.rejects(deleting);
  await unrelated;
  verify(e, true);
  const reopened = await open(data);
  verify(reopened, true);
  assert.equal(reopened.values.readCommittedValueJson(id, 'queued'), '123');
  assert.equal(reopened.values.readCommittedValueJson(id, 'late'), undefined);
  assert.equal(reopened.values.readCommittedValueJson('script-1', 'unrelated'), '123');
});
