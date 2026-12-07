import { act, create, type ReactTestRenderer } from 'react-test-renderer';
import { afterEach, expect, it, vi } from 'vitest';
import type { LeafTabPendingBookmarkConflict, LeafTabSyncFacade } from '../app/LeafTabSyncContracts';
import {
  LEAFTAB_BACKGROUND_STORAGE_KEYS, LEAFTAB_PENDING_BOOKMARK_CONFLICT_KEY,
  LEAFTAB_SELECTED_SYNC_SOURCE_KEY, LEAFTAB_SYNC_DEVICE_ID_KEY,
} from '../app/leafTabSyncStorageKeys';
import { BookmarkSyncPopupRuntime } from './BookmarkSyncPopupRuntime';
import { useBookmarkSyncRuntimeController } from './useBookmarkSyncRuntimeController';

let renderer: ReactTestRenderer;
afterEach(async () => {
  if (renderer) await act(async () => renderer.unmount());
  vi.restoreAllMocks();
  vi.unstubAllGlobals();
});

it('defers the same reminder across refreshes and popup sessions while keeping the conflict actionable', async () => {
  const records: Record<string, unknown> = {
    [LEAFTAB_SYNC_DEVICE_ID_KEY]: 'desktop',
    [LEAFTAB_SELECTED_SYNC_SOURCE_KEY]: 'aira-cloud',
  };
  const cache = new Map<string, string>();
  vi.stubGlobal('window', new EventTarget());
  vi.stubGlobal('localStorage', {
    getItem: (key: string) => cache.get(key) ?? null,
    setItem: (key: string, value: string) => cache.set(key, value),
    removeItem: (key: string) => cache.delete(key),
  });
  type Listener = (changes: Record<string, chrome.storage.StorageChange>, area: string) => void;
  const listeners = new Set<Listener>();
  vi.stubGlobal('chrome', { storage: {
    local: {
      get: async () => ({ ...records }),
      set: async (updates: Record<string, unknown>) => { Object.assign(records, updates); },
      remove: async () => {},
    },
    onChanged: {
      addListener: (fn: Listener) => listeners.add(fn),
      removeListener: (fn: Listener) => listeners.delete(fn),
    },
  } });
  let pending: LeafTabPendingBookmarkConflict = {
    provider: 'aira-cloud', sourceIdentity: 'account-a', remoteCommitId: 'head-1',
    detectedAt: '2026-12-05T12:00:00Z', summary: 'One conflict',
  };
  vi.spyOn(BookmarkSyncPopupRuntime.prototype, 'readPendingConflict').mockImplementation(async () => pending);
  vi.spyOn(BookmarkSyncPopupRuntime.prototype, 'readOverview').mockResolvedValue({
    sourceIdentity: 'account-a', overview: null, baselineOverview: null,
  });
  const result = {
    kind: 'conflict' as const, summaryText: 'One conflict', remoteCommitId: pending.remoteCommitId,
    snapshotSummary: { bookmarkItems: 691, bookmarkFolders: 121, tombstones: 0 },
    snapshot: { meta: { version: 2 as const, deviceId: 'desktop', generatedAt: pending.detectedAt },
      bookmarkItems: {}, bookmarkFolders: {}, bookmarkOrders: {}, tombstones: {} },
  };
  const syncNow = vi.spyOn(BookmarkSyncPopupRuntime.prototype, 'syncNow')
    .mockImplementation(async () => ({ type: 'conflict', pendingConflict: pending, result }));

  let runtime: LeafTabSyncFacade;
  function Probe() {
    runtime = useBookmarkSyncRuntimeController({
      desktopConnectionProfile: null, openWebdavConfig: () => {}, openPersonalServerConfig: () => {},
    });
    return null;
  }
  const mount = () => act(async () => { renderer = create(<Probe />); });
  const refresh = (key: string) => act(async () => {
    listeners.forEach(listener => listener({ [key]: { newValue: 'changed' } }, 'local'));
  });

  await mount();
  expect(runtime!.state.leafTabSyncProgress.open).toBe(true);
  await act(async () => runtime!.actions.handleDismissSyncProgress());
  await refresh(LEAFTAB_BACKGROUND_STORAGE_KEYS.nextRemoteProbeAt);
  expect(runtime!.state.leafTabSyncProgress.open).toBe(false);
  expect(runtime!.state.topNavSyncStatus).toBe('conflict');

  await act(async () => renderer.unmount());
  await mount();
  expect(runtime!.state.leafTabSyncProgress.open).toBe(false);
  expect(runtime!.state.leafTabPendingBookmarkConflict).toEqual(pending);
  await act(async () => { await runtime!.actions.handleActiveSyncNowFromCenter(); });
  expect(syncNow).toHaveBeenCalledOnce();
  expect(runtime!.state.leafTabSyncProgress.open).toBe(true);

  await act(async () => runtime!.actions.handleDismissSyncProgress());
  // A later detection can report a new local conflict even against the same remote commit.
  pending = { ...pending, detectedAt: '2026-12-06T12:00:00Z' };
  await refresh(LEAFTAB_PENDING_BOOKMARK_CONFLICT_KEY);
  expect(runtime!.state.leafTabSyncProgress.open).toBe(true);
});
