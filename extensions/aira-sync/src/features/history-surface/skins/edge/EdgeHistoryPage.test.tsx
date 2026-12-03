import 'fake-indexeddb/auto';
import { act, create, type ReactTestRenderer } from 'react-test-renderer';
import { afterEach, beforeEach, expect, test, vi } from 'vitest';
import { EdgeHistoryPage } from './EdgeHistoryPage';
import { HistorySyncModule } from '@/features/sync/history/HistorySyncModule';
import type { HistorySyncDatabase } from '@/features/sync/history/HistorySyncDatabase';
import type { HistoryRuntimeMessage, HistoryRuntimeResponse } from '@/features/sync/history/historyMessages';

vi.mock('react-i18next', () => ({ useTranslation: () => ({ i18n: { language: 'en' } }) }));

const NOW = 1_793_584_800_000;
let accountNumber = 0;
let renderer: ReactTestRenderer | undefined;
let sendMessage: ReturnType<typeof vi.fn<(message: HistoryRuntimeMessage) => Promise<HistoryRuntimeResponse>>>;
const listNode = { scrollTop: 0, clientHeight: 400, scrollHeight: 5000, addEventListener: vi.fn(), removeEventListener: vi.fn() };

beforeEach(async () => {
  vi.stubGlobal('window', {
    location: { search: '' },
    matchMedia: () => ({ matches: false, addEventListener() {}, removeEventListener() {} }),
  });
  vi.stubGlobal('document', { documentElement: { dataset: {} }, body: { classList: { add() {}, remove() {} } } });
  const module = new HistorySyncModule();
  const uid = `edge-surface-${++accountNumber}`;
  const database = (module as unknown as { database: HistorySyncDatabase }).database;
  await database.captureNativeVisits(uid, 'edge', 'Edge test', Array.from({ length: 601 }, (_, i) => ({
    nativeVisitId: String(i), url: `https://example.com/${i}`, title: `Synthetic title ${i}`,
    visitedAt: NOW - i - 1, transition: 'link',
  })), false, NOW);
  sendMessage = vi.fn(async message => ({
    success: true, status: 'ready', page: await module.listTimeline(uid, message),
  }));
  vi.stubGlobal('chrome', {
    runtime: { sendMessage },
    storage: { onChanged: { addListener() {}, removeListener() {} } },
  });
  listNode.scrollTop = 0;
  await act(async () => {
    renderer = create(<EdgeHistoryPage />, { createNodeMock: () => listNode });
  });
  await waitForRows(200);
});

afterEach(() => {
  act(() => renderer?.unmount());
  renderer = undefined;
  vi.unstubAllGlobals();
});

async function waitForRows(count: number) {
  await act(async () => {
    await vi.waitFor(() => {
      expect(renderer!.root.findAllByProps({ className: 'edge-history-row' })).toHaveLength(count);
    });
  });
}

test('search finds a visit outside the first 200 rows', async () => {
  await act(async () => {
    renderer!.root.findByType('input').props.onChange({ target: { value: 'Synthetic title 600' } });
  });
  await waitForRows(1);
  expect(sendMessage.mock.calls.some(([message]) => message.query === 'Synthetic title 600')).toBe(true);
  const row = renderer!.root.findByProps({ className: 'edge-history-row' });
  expect(row.findByProps({ className: 'title' }).children).toEqual(['Synthetic title 600']);
  expect(sendMessage.mock.calls.every(([message]) => message.includeNative === true)).toBe(true);
});

test('scrolling loads every page past both 200 and 500 records', async () => {
  for (const count of [400, 600, 601]) {
    await act(async () => {
      listNode.scrollTop = 4800;
      renderer!.root.findByProps({ className: 'edge-history-list' }).props.onScroll?.({ currentTarget: listNode });
      listNode.scrollTop = 0;
    });
    await waitForRows(count);
  }
  expect(sendMessage.mock.calls.some(([message]) => message.limit === 600)).toBe(true);
});

test('shows the latest matching title and host per day with no duplicate-page switch', async () => {
  const entries = [
    [3, 18, 'news.example/a', 'Article'],
    [3, 17, 'news.example/b', 'Other article'],
    [3, 16, 'news.example/a', 'Article'],
    [3, 15, 'news.example/a?ref=feed', 'Article'],
    [3, 14, 'blog.example/a', 'Article'],
    [3, 13, 'news.example/untitled-a', ''],
    [3, 12, 'news.example/untitled-b', ''],
    [2, 23, 'news.example/a', 'Article'],
  ] as const;
  const visits = entries.map(([day, hour, path, title], i) => ({
    visitId: `phone:${i}`, nativeVisitId: String(i), clientId: 'phone', deviceName: 'Phone',
    url: `https://${path}`, title, visitedAt: new Date(2026, 10, day, hour).getTime(),
    transition: 'link', source: 'native', referrer: '',
  }));
  sendMessage.mockResolvedValue({
    success: true, status: 'ready', page: { visits, total: visits.length, devices: [], lastSyncAt: NOW, lastError: '' },
  });
  await act(async () => {
    renderer!.root.findByType('input').props.onChange({ target: { value: 'example' } });
  });
  await waitForRows(6);
  const sections = renderer!.root.findAllByType('section');
  expect(sections.map(section => section.findAllByProps({ className: 'edge-history-row' }).length)).toEqual([5, 1]);
  const rows = renderer!.root.findAllByProps({ className: 'edge-history-row' });
  expect(rows.map(row => row.findByProps({ className: 'edge-history-time' }).children[0]))
    .toEqual(['18:00', '17:00', '14:00', '13:00', '12:00', '23:00']);
  act(() => renderer!.root.findByProps({ 'aria-label': 'More options' }).props.onClick({ stopPropagation() {} }));
  const menu = renderer!.root.findByProps({ className: 'edge-history-hub-menu' });
  expect(menu.findAllByType('span').map(span => span.children[0])).not.toContain('Show duplicate pages');
});

test('keeps partial results visible and lets the reader retry from the history page', async () => {
  const page = (await sendMessage.mock.results[0].value).page!;
  sendMessage.mockResolvedValueOnce({
    success: true, status: 'ready', page: { ...page, syncNotice: 'interrupted' },
  });
  await act(async () => {
    renderer!.root.findByType('input').props.onChange({ target: { value: 'Synthetic' } });
  });
  const notice = renderer!.root.findByProps({ role: 'status' });
  expect(notice.findByType('span').children).toEqual(['Sync was interrupted. Some history may be missing.']);
  expect(renderer!.root.findAllByProps({ className: 'edge-history-row' })).toHaveLength(200);
  const retry = notice.findByType('button');
  expect(retry.children).toEqual(['Retry sync']);
  await act(async () => { await retry.props.onClick(); });
  expect(sendMessage).toHaveBeenLastCalledWith(expect.objectContaining({
    action: 'sync', includeNative: true, query: 'Synthetic', limit: 200,
  }));
  expect(renderer!.root.findAllByProps({ role: 'status' })).toHaveLength(0);
});
