import { afterEach, describe, expect, it, vi } from 'vitest';
import { createBookmarkSyncBrowserLocalAdapter } from '@/features/sync/bookmarks/BookmarkSyncModule';
import { LEAFTAB_BOOKMARK_MAPPING_KEY } from '@/features/sync/app/leafTabSyncStorageKeys';
import { createLeafTabSyncBaseline, LeafTabSyncExtensionStorageBaselineStore } from './baseline';
import { LeafTabSyncEngine } from './engine';
import { LeafTabSyncExtensionStorageHistoryStore, LeafTabSyncTombstoneLifecycle } from './historyLifecycle';
import type { LeafTabSyncRemoteState, LeafTabSyncWriteStateParams } from './remoteStore';
import type { LeafTabSyncHistoryDescriptor, LeafTabSyncSnapshot } from './schema';

const toolbarId = 'browser_root_toolbar';
const folderId = 'bkf_local_other-device_10';
const itemIds = ['bkm_local_other-device_11', 'bkm_local_other-device_12'];
const history: LeafTabSyncHistoryDescriptor = {
  version: 1, epochId: 'bookmark-history-v1-origin', retainedFrom: '1970-01-01T00:00:00.000Z',
};
type Node = chrome.bookmarks.BookmarkTreeNode;
type Failure = 'create' | 'final mapping' | 'new node binding';

function installBrowser() {
  const existing: Node = { id: '9', parentId: '2', title: 'Existing', url: 'https://existing.test/', syncing: false };
  const toolbar: Node = { id: '1', title: 'Favorites bar', children: [], syncing: false };
  const other: Node = { id: '2', title: 'Other favorites', children: [existing], syncing: false };
  const nodes = new Map([toolbar, other, existing].map(node => [node.id, node]));
  const records: Record<string, unknown> = {};
  const runtime: { lastError?: { message: string } } = {};
  let failure: Failure | undefined;
  let nextId = 100;
  let visitedLastNode = false;
  const bookmarks = {
    getTree(done: (roots: Node[]) => void) {
      done(structuredClone([{ id: '0', title: '', children: [toolbar, other], syncing: false }]));
    },
    create(details: chrome.bookmarks.CreateDetails, done: (node?: Node) => void) {
      if (failure === 'create' && nextId === 102) {
        runtime.lastError = { message: 'injected create failure' };
        done();
        delete runtime.lastError;
        return;
      }
      const node: Node = {
        id: String(nextId++), parentId: details.parentId, title: details.title!, syncing: false,
        ...(details.url ? { url: details.url } : { children: [] }),
      };
      nodes.set(node.id, node);
      nodes.get(node.parentId!)!.children!.splice(details.index!, 0, node);
      done(structuredClone(node));
    },
    move(id: string, destination: chrome.bookmarks.MoveDestination, done: (node: Node) => void) {
      const node = nodes.get(id)!;
      if (id === existing.id) visitedLastNode = true;
      const siblings = nodes.get(node.parentId!)!.children!;
      siblings.splice(siblings.indexOf(node), 1);
      node.parentId = destination.parentId;
      nodes.get(node.parentId!)!.children!.splice(destination.index!, 0, node);
      done(structuredClone(node));
    },
    remove(id: string, done: () => void) {
      const node = nodes.get(id)!;
      expect(node.children ?? []).toHaveLength(0);
      const siblings = nodes.get(node.parentId!)!.children!;
      siblings.splice(siblings.indexOf(node), 1);
      nodes.delete(id);
      done();
    },
  };
  const storage = {
    async get(key: string | string[]) {
      return Object.fromEntries([key].flat().map(k => [k, structuredClone(records[k])]));
    },
    async set(values: Record<string, unknown>) {
      if (LEAFTAB_BOOKMARK_MAPPING_KEY in values) {
        if (failure === 'final mapping' && visitedLastNode) throw new Error('injected final mapping failure');
        if (failure === 'new node binding' && nextId === 103) throw new Error('injected binding failure');
      }
      Object.assign(records, structuredClone(values));
    },
    async remove() {},
  };
  const start = () => vi.stubGlobal('chrome', { runtime, bookmarks: { ...bookmarks }, storage: { local: storage } });
  start();
  return { toolbar, start, createdCount: () => nextId - 100, fail: (mode?: Failure) => { failure = mode; } };
}

function addRemoteFolder(base: LeafTabSyncSnapshot): LeafTabSyncSnapshot {
  const snapshot = structuredClone(base);
  const metadata = { ...snapshot.bookmarkFolders[toolbarId], updatedBy: 'other-device' };
  snapshot.bookmarkFolders[folderId] = {
    ...metadata, type: 'bookmark-folder', id: folderId, parentId: toolbarId, title: 'Reading',
  };
  for (const id of itemIds) {
    // Both copies are intentional. Identity recovery must preserve their distinct native nodes.
    snapshot.bookmarkItems[id] = {
      ...metadata, type: 'bookmark-item', id, parentId: folderId, title: 'Article', url: 'https://example.test/',
    };
  }
  snapshot.bookmarkOrders[toolbarId] = { ...base.bookmarkOrders[toolbarId], ids: [folderId], revision: 2 };
  snapshot.bookmarkOrders[folderId] = { ...snapshot.bookmarkOrders[toolbarId], parentId: folderId, ids: [...itemIds] };
  return snapshot;
}

describe('ordinary bookmark sync after an interrupted browser writeback', () => {
  afterEach(() => vi.unstubAllGlobals());

  it('still recovers legacy baseline identities from an older provisional mapping', async () => {
    const browser = installBrowser();
    const key = 'legacy-baseline';
    const local = createBookmarkSyncBrowserLocalAdapter({
      deviceId: 'current-device', requestPermission: false, invalidRootOrderMessage: 'invalid roots',
    });
    const base = await local.buildSnapshot(key);
    const [oldId] = Object.keys(base.bookmarkItems);
    const canonical = { ...base.bookmarkItems[oldId], id: 'legacy-existing' };
    base.bookmarkItems = { [canonical.id]: canonical };
    base.bookmarkOrders.browser_root_other.ids = [canonical.id];
    await new LeafTabSyncExtensionStorageBaselineStore(key).save(createLeafTabSyncBaseline({
      snapshot: base, history, commitId: 'base',
    }));
    await chrome.storage.local.set({ [LEAFTAB_BOOKMARK_MAPPING_KEY]: JSON.stringify({
      version: 1, nodeIdToEntityId: { '9': 'bkm_local_previous-device_9' },
    }) });
    browser.start();
    expect(Object.keys((await local.buildSnapshot(key)).bookmarkItems)).toEqual([canonical.id]);
  });

  it.each(['create', 'final mapping', 'new node binding'] as const)('retries a %s failure without duplicating the remote subtree', async failure => {
    const browser = installBrowser();
    const deviceId = 'this-device';
    const key = 'test-provider-baseline';
    const local = createBookmarkSyncBrowserLocalAdapter({
      deviceId, requestPermission: false, invalidRootOrderMessage: 'invalid roots',
    });
    const base = await local.buildSnapshot(key);
    const baselineStore = new LeafTabSyncExtensionStorageBaselineStore(key);
    await baselineStore.save(createLeafTabSyncBaseline({ snapshot: base, history, commitId: 'base' }));
    const target = addRemoteFolder(base);
    let head: LeafTabSyncRemoteState = { snapshot: target, history, commitId: 'remote-add' };
    const writeState = vi.fn(async (params: LeafTabSyncWriteStateParams) => {
      expect(params.parentCommitId).toBe(head.commitId);
      head = { snapshot: structuredClone(params.snapshot), history: params.history, commitId: 'next' };
      return { commitId: 'next', writtenAt: params.snapshot.meta.generatedAt };
    });
    const sync = () => new LeafTabSyncEngine({
      deviceId, baselineStore, remoteStore: { readState: async () => structuredClone(head), writeState },
      historyLifecycle: new LeafTabSyncTombstoneLifecycle(new LeafTabSyncExtensionStorageHistoryStore('test-history')),
      buildLocalSnapshot: () => local.buildSnapshot(key), createEmptySnapshot: () => base,
      applyLocalSnapshot: local.applySnapshot, verifyLocalSnapshot: local.verifySnapshot,
      adoptLocalIdentity: remote => local.adoptIdentity(key, remote),
    }).sync();

    browser.fail(failure);
    await expect(sync()).rejects.toThrow('injected');
    expect((await baselineStore.load())?.commitId).toBe('base');
    expect(writeState).not.toHaveBeenCalled();
    const savedFolder = browser.toolbar.children![0];
    const savedFirstId = savedFolder.children![0].id;

    browser.fail();
    browser.start(); // Cold browser API and draft cache, same physical nodes and extension storage.
    await sync();
    expect(browser.toolbar.children).toHaveLength(1);
    expect(browser.toolbar.children![0].id).toBe(savedFolder.id);
    expect(savedFolder.children).toHaveLength(2);
    expect(savedFolder.children![0].id).toBe(savedFirstId);
    expect(Object.keys(head.snapshot!.bookmarkItems).sort()).toEqual(Object.keys(target.bookmarkItems).sort());
    expect(Object.keys(head.snapshot!.bookmarkFolders).sort()).toEqual(Object.keys(target.bookmarkFolders).sort());
    expect(head.snapshot!.bookmarkOrders[folderId].ids).toEqual(itemIds);
    if (failure !== 'new node binding') expect(browser.createdCount()).toBe(3);
    expect((await baselineStore.load())?.commitId).toBe(head.commitId);
    const nativeIds = savedFolder.children!.map(node => node.id);
    expect((await sync()).kind).toBe('noop');
    expect(savedFolder.children!.map(node => node.id)).toEqual(nativeIds);
  });
});
