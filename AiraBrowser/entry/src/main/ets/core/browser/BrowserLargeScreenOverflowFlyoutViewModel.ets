import { BookmarkNode, BookmarkStorageScope, HistoryVisit } from '../../common/models/BrowserModels';
import {
  BOOKMARK_OTHER_ROOT_ID,
  BOOKMARK_TOOLBAR_ROOT_ID,
  PRIVATE_BOOKMARK_OTHER_ROOT_ID,
  PRIVATE_BOOKMARK_TOOLBAR_ROOT_ID
} from '../../data/repositories/BookmarkRepositoryCore';
import {
  BROWSER_DESKTOP_MENU_COMPACT_WIDTH_VP,
  BROWSER_DESKTOP_MENU_SHADOW_BLEED_VP,
  BROWSER_DESKTOP_MENU_WIDTH_VP
} from './BrowserDesktopMenuPresentationTokens';

export const BROWSER_LARGE_SCREEN_OVERFLOW_HISTORY_LIMIT: number = 10;
export const BROWSER_LARGE_SCREEN_OVERFLOW_FLYOUT_WIDTH_VP: number = 320;
export const BROWSER_LARGE_SCREEN_OVERFLOW_FLYOUT_GAP_VP: number = 6;
export const BROWSER_LARGE_SCREEN_OVERFLOW_HISTORY_EMPTY_MESSAGE: string = '还没有历史记录';
export const BROWSER_LARGE_SCREEN_OVERFLOW_HISTORY_PRIVATE_MESSAGE: string = '无痕模式不显示历史记录';
export const BROWSER_LARGE_SCREEN_OVERFLOW_HISTORY_LOADING_MESSAGE: string = '正在读取历史记录';
export const BROWSER_LARGE_SCREEN_OVERFLOW_BOOKMARK_EMPTY_MESSAGE: string = '这个文件夹是空的';
export const BROWSER_LARGE_SCREEN_OVERFLOW_OTHER_BOOKMARKS_TITLE: string = '其他书签';

export interface DesktopOverflowMenuLayout {
  popupWidth: number;
  menuWidth: number;
  columnWidth: number;
  columnLimit: number;
}

/** Reserve a stable popup from the button's right edge. Opening a folder must never move that button's menu. */
export function resolveDesktopOverflowLayout(availableWidth: number): DesktopOverflowMenuLayout {
  const gap = BROWSER_LARGE_SCREEN_OVERFLOW_FLYOUT_GAP_VP;
  const preferred = BROWSER_LARGE_SCREEN_OVERFLOW_FLYOUT_WIDTH_VP;
  const minimum = BROWSER_DESKTOP_MENU_WIDTH_VP;
  const bleed = BROWSER_DESKTOP_MENU_SHADOW_BLEED_VP;
  const width = availableWidth > 0 ? Math.max(gap + 2, Math.floor(availableWidth) - bleed) : preferred * 2 + gap;
  const menuWidth = Math.min(preferred, Math.max(Math.floor((width - gap) / 2), width - gap - minimum));
  // In a narrow window, try two compact columns before falling back to click-through navigation.
  const remaining = width - menuWidth;
  const columnLimit = Math.max(remaining >= 2 * (BROWSER_DESKTOP_MENU_COMPACT_WIDTH_VP + gap) ? 2 : 1,
    Math.floor(remaining / (minimum + gap)));
  const columnWidth = Math.min(preferred, Math.floor((width - menuWidth) / columnLimit) - gap);
  return { menuWidth, columnWidth, columnLimit, popupWidth: menuWidth + columnLimit * (columnWidth + gap) + bleed };
}

/** Keep ancestors in place. Beyond the left edge, navigate within the final column using click and Back. */
export function visibleBookmarkColumns(root: string, path: string[], limit: number): string[] {
  const ids = [root].concat(path);
  const count = Math.max(1, limit);
  if (ids.length > count) {
    return [ids[ids.length - 1]].concat(ids.slice(0, count - 1).reverse());
  }
  return ids.reverse();
}

/** Allow diagonal travel across adjacent rows before replacing an already open submenu. */
export class DesktopMenuHover {
  private timer: number = -1;

  schedule(action: () => void, replacing: boolean): void {
    this.cancel();
    this.timer = setTimeout((): void => {
      this.timer = -1;
      action();
    }, replacing ? 250 : 130);
  }

  cancel(): void {
    if (this.timer >= 0) {
      clearTimeout(this.timer);
      this.timer = -1;
    }
  }
}

export interface BrowserLargeScreenOverflowHistoryItem {
  id: string;
  title: string;
  url: string;
}

export interface BrowserLargeScreenOverflowBookmarkItem {
  id: string;
  title: string;
  url: string;
  folder: boolean;
}

export function resolveOverflowBookmarkScope(privateMode: boolean): BookmarkStorageScope {
  return privateMode ? 'private' : 'regular';
}

export function resolveOverflowBookmarkToolbarRootId(scope: BookmarkStorageScope): string {
  return scope === 'private' ? PRIVATE_BOOKMARK_TOOLBAR_ROOT_ID : BOOKMARK_TOOLBAR_ROOT_ID;
}

export function resolveOverflowBookmarkOtherRootId(scope: BookmarkStorageScope): string {
  return scope === 'private' ? PRIVATE_BOOKMARK_OTHER_ROOT_ID : BOOKMARK_OTHER_ROOT_ID;
}

export function resolveOverflowHistoryEmptyMessage(privateMode: boolean, ready: boolean): string {
  if (!ready) {
    return BROWSER_LARGE_SCREEN_OVERFLOW_HISTORY_LOADING_MESSAGE;
  }
  if (privateMode) {
    return BROWSER_LARGE_SCREEN_OVERFLOW_HISTORY_PRIVATE_MESSAGE;
  }
  return BROWSER_LARGE_SCREEN_OVERFLOW_HISTORY_EMPTY_MESSAGE;
}

export function projectOverflowHistoryItems(
  visits: HistoryVisit[],
  privateMode: boolean,
  limit: number = BROWSER_LARGE_SCREEN_OVERFLOW_HISTORY_LIMIT
): BrowserLargeScreenOverflowHistoryItem[] {
  if (privateMode) {
    return [];
  }
  const normalizedLimit = Math.max(1, Math.floor(limit));
  const items: BrowserLargeScreenOverflowHistoryItem[] = [];
  for (let index = 0; index < visits.length && items.length < normalizedLimit; index += 1) {
    const visit = visits[index];
    const url = visit.url.trim();
    if (url.length === 0 || visit.dataScope === 'session_ephemeral') {
      continue;
    }
    items.push({
      id: visit.id,
      title: resolveHistoryTitle(visit, url),
      url: url
    });
  }
  return items;
}

export function projectOverflowBookmarkItems(nodes: BookmarkNode[]): BrowserLargeScreenOverflowBookmarkItem[] {
  const folders: BrowserLargeScreenOverflowBookmarkItem[] = [];
  const bookmarks: BrowserLargeScreenOverflowBookmarkItem[] = [];
  nodes.forEach((node: BookmarkNode): void => {
    if (node.sync.deletedAt !== undefined) {
      return;
    }
    if (node.type === 'folder') {
      folders.push(toBookmarkItem(node, true));
      return;
    }
    const url = (node.url ?? '').trim();
    if (node.type === 'bookmark' && url.length > 0) {
      bookmarks.push(toBookmarkItem(node, false));
    }
  });
  return folders.concat(bookmarks);
}

export function appendOtherBookmarksFolder(
  items: BrowserLargeScreenOverflowBookmarkItem[],
  otherRootId: string,
  otherChildCount: number
): BrowserLargeScreenOverflowBookmarkItem[] {
  if (otherChildCount <= 0 || items.some((item: BrowserLargeScreenOverflowBookmarkItem): boolean =>
    item.id === otherRootId)) {
    return items;
  }
  const next = items.slice();
  next.push({
    id: otherRootId,
    title: BROWSER_LARGE_SCREEN_OVERFLOW_OTHER_BOOKMARKS_TITLE,
    url: '',
    folder: true
  });
  return next;
}

function resolveHistoryTitle(visit: HistoryVisit, url: string): string {
  const title = visit.title.trim();
  if (title.length > 0) {
    return title;
  }
  const host = (visit.host ?? '').trim();
  if (host.length > 0) {
    return host;
  }
  return url;
}

function toBookmarkItem(node: BookmarkNode, folder: boolean): BrowserLargeScreenOverflowBookmarkItem {
  const title = node.title.trim();
  const url = (node.url ?? '').trim();
  return {
    id: node.id,
    title: title.length > 0 ? title : (url.length > 0 ? url : '未命名'),
    url: url,
    folder: folder
  };
}
