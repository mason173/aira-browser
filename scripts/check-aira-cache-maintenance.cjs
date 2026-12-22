'use strict';
const fs = require('node:fs');
const assert = require('node:assert/strict');
const path = require('node:path');
const vm = require('node:vm');
const {test} = require('node:test');
const ts = require('./lib/deveco-typescript.cjs');
const root = path.join(__dirname,'../AiraBrowser/entry/src/main/ets');
function load(file, deps, globals = {}) {
  const exports = {};
  const code = ts.transpileModule(fs.readFileSync(path.join(root,file+'.ets'),'utf8'),
    {compilerOptions:{target:ts.ScriptTarget.ES2021,module:ts.ModuleKind.CommonJS}}).outputText;
  vm.runInNewContext(code,{exports,require: name => deps[path.basename(name)],...globals});
  return exports;
}
function fixture() {
  const tasks = new Map(), calls = [], state = { busy:false, fail:false };
  let token = 0;
  const {BrowserCacheMaintenanceCoordinator} = load('core/settings/BrowserCacheMaintenanceCoordinator',{
    BrowsingActivitySignal: {sharedBrowsingActivitySignal:{isBrowsingRecently: () => state.busy}},
    BrowserImageFileCache: {maintainBrowserImageCaches:async()=>{calls.push('images');}},
    WebStateSnapshotStore:{WebStateSnapshotStore:class {
      async pruneOrphans(read) {
        calls.push((await read())[0]);
        if (state.fail) throw Error('snapshot');
        return 10;
      }
    }},
    BrowserTabPreviewCacheStore:{BrowserTabPreviewCacheStore:class {
      static async pruneOrphans(read){calls.push((await read())[0]);return 11;}
    }},
    SiteIconService:{SiteIconService:class {async prune(){calls.push('icons');}}}
  },{setTimeout:(fn,ms)=>{tasks.set(++token,{fn,ms});return token;},clearTimeout:id=>tasks.delete(id)});
  const service = new BrowserCacheMaintenanceCoordinator(async()=>['previews'],async()=>['snapshots']);
  return {tasks,calls,state,service,async advance(){
    const [key,task]=tasks.entries().next().value;
    tasks.delete(key); task.fn(); await new Promise(r=>setImmediate(r));
  }};
}
test('one shared 256 MiB target covers the four regenerable file classes',()=>{
  const b = load('services/web/BrowserCacheBudget',{});
  assert.equal(b.BROWSER_READER_BUDGET_BYTES + b.BROWSER_ACTION_BUDGET_BYTES +
    b.BROWSER_ICON_BUDGET_BYTES + b.BROWSER_PREVIEW_BUDGET_BYTES,256*1024*1024);
  assert.equal(b.BROWSER_PREVIEW_BUDGET_BYTES,40*1024*1024);
});
test('maintenance waits out scrolling, shares a single timer and stops in the background',async()=>{
  const f=fixture();
  f.service.notifyForeground(); f.service.notifyForeground();
  assert.equal(f.tasks.size,1);
  assert.ok([...f.tasks.values()][0].ms >= 10000);
  f.state.busy=true; await f.advance();
  assert.deepEqual(f.calls,[]);
  f.service.notifyBackground(); assert.equal(f.tasks.size,0);
  f.service.notifyForeground(); f.state.busy=false;
  await f.advance(); assert.equal(f.calls.length,1);
  f.state.busy=true; await f.advance(); assert.equal(f.calls.length,1);
  f.state.busy=false;
  for(let i=0; i<5 && f.tasks.size; i++) await f.advance();
  assert.deepEqual(f.calls.sort(),['icons','images','previews','snapshots']);
  f.service.notifyForeground();
  assert.equal(f.tasks.size,0);
});
test('two manual requests share cleanup, one failed category does not block the others or the next try',async()=>{
  const f=fixture(); f.state.fail=true;
  const results=await Promise.allSettled([f.service.reclaimObsoleteFiles(),f.service.reclaimObsoleteFiles()]);
  assert.ok(results.every(r=>r.status==='rejected'));
  assert.deepEqual(f.calls.sort(),['icons','previews','snapshots']);
  f.state.fail=false; await f.service.reclaimObsoleteFiles();
  assert.equal(f.calls.length,6);
});

test('icon writes and manual cleanup share an in-flight pass and scroll defers speculative eviction', async()=>{
  let release, calls = 0;
  const wait = new Promise(resolve => {release=resolve;});
  const busy = {value: true};
  const {SiteIconService: Icons}=load('services/siteicons/SiteIconService', {
    SiteIconCacheStore: {SiteIconCacheStore:class {
      async pruneCache({maxBytes}) {
        assert.equal(maxBytes,24*1024*1024);
        calls++;
        await wait;
        return {removedFiles:1};
      }
    }},
    BrowsingActivitySignal: {sharedBrowsingActivitySignal:{isBrowsingRecently:()=>busy.value}},
    BrowserCacheBudget:load('services/web/BrowserCacheBudget',{}),
    SiteIconPixelMapCacheService:{SiteIconPixelMapCacheService:class{}},
    SiteIconDiscoveryService:{SiteIconDiscoveryService:class{}},
    SiteIconResolutionPolicyService:{SiteIconResolutionPolicyService:class{}}
  });
  const first=new Icons(), second=new Icons();
  first.pruneCacheSoon();
  assert.equal(calls,0);
  busy.value=false;
  first.pruneCacheSoon();
  const manual=second.prune();
  release();
  assert.equal((await manual).removedFiles,1);
  assert.equal(calls,1);
});
