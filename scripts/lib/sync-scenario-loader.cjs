'use strict';

// Execute production ArkTS coordinators. Keep platform and storage dependencies in memory.
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const ts = require('./deveco-typescript.cjs');
const root = path.resolve(__dirname, '../../AiraBrowser/entry/src/main/ets');
const modules = new Map();
const noop = async () => {};

function load(relative) {
  if (modules.has(relative)) return modules.get(relative);
  const filename = path.join(root, relative + '.ets');
  const code = ts.transpileModule(fs.readFileSync(filename, 'utf8'), {
    compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 }, fileName: filename
  }).outputText;
  const exports = {};
  vm.runInNewContext(code, { exports, Error, $r: name => name, require(name) {
    if (/\/(AiraSyncModels|AiraCloudBookmarkV4BootstrapModels|MembershipFeatureKeys|HistorySyncService|CrossDeviceLinkViewModel|PersonalizationSyncModels)$/.test(name)) {
      return load(path.posix.normalize(path.posix.join(path.posix.dirname(relative), name)));
    }
    if (name === '@kit.PerformanceAnalysisKit') return { hilog: { warn() {}, error() {} } };
    if (name.endsWith('/AiraDistributionCapabilityOwner')) {
      return { AIRA_DISTRIBUTION_CAPABILITY_OWNER: { isAvailable: () => true } };
    }
    if (name.endsWith('/AiraSyncJankProbe')) return { AiraSyncJankProbe: {
      measure: (_, work) => work(), beginStage() {}, endStage() {}, mark() {}, end() {}, endExtra() {}
    } };
    if (name.endsWith('/SyncRecoveryJournal')) {
      return { sharedSyncRecoveryJournal: { open: async () => ({ mark: noop, complete: noop }) } };
    }
    if (name.endsWith('/PersonalizationSyncRecovery')) return { PersonalizationSyncRecovery: class {
      rebase(snapshot) { return snapshot; } plan() {} needsCheckpoint() { return false; }
    } };
    return new Proxy({}, { get(_, key) { throw new Error('Unexpected dependency ' + name + '.' + String(key)); } });
  } }, { filename });
  modules.set(relative, exports);
  return exports;
}

module.exports = { load };
