import { resolveAppResourceText } from '../resources/AppResourceText';
import { sharedBookmarkBrowseSessionStore } from './BookmarkBrowseSessionStore';
import { BookmarkWorkspaceDropTarget, planDesktopBookmarkReorder } from './DesktopBookmarkDrag';
import {
  BookmarkNode,
  BookmarkStorageScope
} from '../../common/models/BrowserModels';
import { isBookmarkRootNodeId } from '../../data/repositories/BookmarkRepositoryCore';
import { sharedBookmarkSortPreferencesRepository } from '../../data/bookmarks/BookmarkSortPreferencesRepository';
import {
  BookmarkManagementBoundary,
  BookmarkManagementFeature
} from '../../features/bookmarks/BookmarkManagementFeature';
import {
  BookmarkNativeTabRouteState,
  browserNativeTabSceneService
} from '../browser/BrowserNativeTabSceneService';

export interface BookmarkWorkspaceFolderRow {
  id: string;
  title: string;
  depth: number;
  bookmarkCount: number;
  root: boolean;
  hasChildren: boolean;
  expanded: boolean;
}

export type BookmarkWorkspaceSelectionMode = 'replace' | 'toggle' | 'range';

export interface BookmarkWorkspaceSnapshot {
  revision: number;
  scope: BookmarkStorageScope;
  loading: boolean;
  busy: boolean;
  query: string;
  routeUrl: string;
  currentFolderId: string;
  currentFolderTitle: string;
  selectedNodeId: string;
  selectedNodeIds: string[];
  selectionAnchorId: string;
  expandedFolderIds: string[];
  folders: BookmarkWorkspaceFolderRow[];
  rows: BookmarkNode[];
  message: string;
}

export function createEmptyBookmarkWorkspaceSnapshot(): BookmarkWorkspaceSnapshot {
  return {
    revision: 0,
    scope: 'regular',
    loading: true,
    busy: false,
    query: '',
    routeUrl: '',
    currentFolderId: '',
    currentFolderTitle: resolveAppResourceText($r('app.string.app_shortcut_bookmarks')),
    selectedNodeId: '',
    selectedNodeIds: [],
    selectionAnchorId: '',
    expandedFolderIds: [],
    folders: [],
    rows: [],
    message: ''
  };
}

/** Owns one native bookmark tab's location, tree, search, selection, and mutations. */
export class BookmarkWorkspaceSessionCoordinator {
  private readonly bookmarkManagementFeature: BookmarkManagementFeature;
  private readonly managementBoundary: BookmarkManagementBoundary;
  private snapshotState: BookmarkWorkspaceSnapshot = createEmptyBookmarkWorkspaceSnapshot();
  private expandedFolderIds: Set<string> = new Set<string>();
  private initialized: boolean = false;
  private pendingBrowseScrollOffset?: number;
  private pendingDrop?: Promise<BookmarkWorkspaceSnapshot>;

  constructor(
    bookmarkManagementFeature: BookmarkManagementFeature,
    managementBoundary: BookmarkManagementBoundary
  ) {
    this.bookmarkManagementFeature = bookmarkManagementFeature;
    this.managementBoundary = managementBoundary;
  }

  getSnapshot(): BookmarkWorkspaceSnapshot {
    return {
      revision: this.snapshotState.revision,
      scope: this.snapshotState.scope,
      loading: this.snapshotState.loading,
      busy: this.snapshotState.busy,
      query: this.snapshotState.query,
      routeUrl: this.snapshotState.routeUrl,
      currentFolderId: this.snapshotState.currentFolderId,
      currentFolderTitle: this.snapshotState.currentFolderTitle,
      selectedNodeId: this.snapshotState.selectedNodeId,
      selectedNodeIds: this.snapshotState.selectedNodeIds.slice(),
      selectionAnchorId: this.snapshotState.selectionAnchorId,
      expandedFolderIds: this.snapshotState.expandedFolderIds.slice(),
      folders: this.snapshotState.folders.slice(),
      rows: this.snapshotState.rows.slice(),
      message: this.snapshotState.message
    };
  }

  async initialize(scope: BookmarkStorageScope, routeUrl: string = ''): Promise<BookmarkWorkspaceSnapshot> {
    this.snapshotState = createEmptyBookmarkWorkspaceSnapshot();
    this.expandedFolderIds.clear();
    this.bookmarkManagementFeature.configure(this.managementBoundary, scope);
    this.snapshotState.scope = scope;
    this.snapshotState.loading = true;
    this.publish();
    try {
      await this.bookmarkManagementFeature.refresh();
      this.initializeExpandedRoots();
      this.applyEntryRoute(routeUrl, scope);
      this.snapshotState.message = '';
      this.rebuildPresentation();
    } catch (error) {
      this.snapshotState.message = resolveAppResourceText($r('app.string.bookmark_load_failed', this.stringifyError(error as Error)));
    }
    this.snapshotState.loading = false;
    this.initialized = true;
    this.publish();
    return this.getSnapshot();
  }

  async activate(scope: BookmarkStorageScope, routeUrl: string = ''): Promise<BookmarkWorkspaceSnapshot> {
    if (!this.initialized || this.snapshotState.scope !== scope) {
      return this.initialize(scope, routeUrl);
    }
    const normalizedRoute = routeUrl.trim();
    if (normalizedRoute.length > 0 && normalizedRoute !== this.snapshotState.routeUrl) {
      this.applyEntryRoute(normalizedRoute, scope);
      this.rebuildPresentation();
    }
    // The tab can remount before the drop has finished saving. Return its settled state.
    return this.pendingDrop ?? this.refresh();
  }

  rememberBrowseLocation(offset: number): void {
    this.retainBrowseScrollOffset(offset);
    sharedBookmarkBrowseSessionStore.remember(this.snapshotState.scope, this.snapshotState.currentFolderId,
      this.snapshotState.query, offset,
      (id: string): BookmarkNode | undefined => this.bookmarkManagementFeature.findNodeById(id));
  }

  retainBrowseScrollOffset(offset: number): void {
    this.pendingBrowseScrollOffset = Number.isFinite(offset) ? Math.max(0, offset) : 0;
  }

  takeBrowseScrollOffset(): number | undefined {
    const offset = this.pendingBrowseScrollOffset;
    this.pendingBrowseScrollOffset = undefined;
    return offset;
  }

  private applyEntryRoute(routeUrl: string, scope: BookmarkStorageScope): void {
    this.pendingBrowseScrollOffset = undefined;
    const route = this.parseAuthorizedRoute(routeUrl, scope);
    if (route.folderId.length === 0 && route.query.length === 0) {
      const location = sharedBookmarkBrowseSessionStore.resolve(scope,
        (id: string): BookmarkNode | undefined => this.bookmarkManagementFeature.findNodeById(id));
      if (location !== undefined) {
        route.folderId = location.folderId;
        route.query = location.query;
        this.pendingBrowseScrollOffset = location.offset;
      }
    }
    this.applyRouteState(route);
  }

  async refresh(): Promise<BookmarkWorkspaceSnapshot> {
    if (this.snapshotState.loading || this.snapshotState.busy) {
      return this.getSnapshot();
    }
    this.snapshotState.busy = true;
    this.publish();
    try {
      await this.bookmarkManagementFeature.refresh();
      this.snapshotState.message = '';
      this.rebuildPresentation();
    } catch (error) {
      this.snapshotState.message = resolveAppResourceText($r('app.string.bookmark_refresh_failed', this.stringifyError(error as Error)));
    }
    this.snapshotState.busy = false;
    this.publish();
    return this.getSnapshot();
  }

  applyRoute(routeUrl: string): BookmarkWorkspaceSnapshot {
    if (this.snapshotState.loading || routeUrl.trim().length <= 0 ||
      routeUrl === this.snapshotState.routeUrl) {
      return this.getSnapshot();
    }
    this.pendingBrowseScrollOffset = undefined;
    this.applyRouteState(this.parseAuthorizedRoute(routeUrl, this.snapshotState.scope));
    this.rebuildPresentation();
    this.publish();
    return this.getSnapshot();
  }

  setQuery(query: string): BookmarkWorkspaceSnapshot {
    this.pendingBrowseScrollOffset = undefined;
    this.snapshotState.query = query;
    this.clearSelection();
    this.rebuildRows();
    this.refreshRouteUrl();
    this.publish();
    return this.getSnapshot();
  }

  refreshPresentation(): BookmarkWorkspaceSnapshot {
    if (!this.snapshotState.loading) {
      this.rebuildPresentation();
      this.publish();
    }
    return this.getSnapshot();
  }

  selectFolder(folderId: string): BookmarkWorkspaceSnapshot {
    const node = this.bookmarkManagementFeature.findNodeById(folderId);
    if (node === undefined || node.type !== 'folder') {
      return this.getSnapshot();
    }
    this.pendingBrowseScrollOffset = undefined;
    this.snapshotState.currentFolderId = node.id;
    this.snapshotState.currentFolderTitle = node.title;
    this.snapshotState.query = '';
    this.clearSelection();
    this.expandToFolder(node.id);
    this.rebuildPresentation();
    this.refreshRouteUrl();
    this.publish();
    return this.getSnapshot();
  }

  toggleFolder(folderId: string): BookmarkWorkspaceSnapshot {
    const node = this.bookmarkManagementFeature.findNodeById(folderId);
    if (node === undefined || node.type !== 'folder' || !this.hasChildFolders(node.id)) {
      return this.getSnapshot();
    }
    if (this.expandedFolderIds.has(node.id)) {
      this.expandedFolderIds.delete(node.id);
    } else {
      this.expandedFolderIds.add(node.id);
    }
    this.rebuildFolders();
    this.publish();
    return this.getSnapshot();
  }

  selectNode(nodeId: string, mode: BookmarkWorkspaceSelectionMode = 'replace'): BookmarkWorkspaceSnapshot {
    const rowIndex = this.snapshotState.rows.findIndex((row: BookmarkNode): boolean => row.id === nodeId);
    if (rowIndex < 0) {
      return this.getSnapshot();
    }
    if (mode === 'range') {
      this.selectRange(nodeId);
    } else if (mode === 'toggle') {
      this.toggleNodeSelection(nodeId);
    } else {
      this.snapshotState.selectedNodeIds = [nodeId];
      this.snapshotState.selectedNodeId = nodeId;
      this.snapshotState.selectionAnchorId = nodeId;
    }
    this.publish();
    return this.getSnapshot();
  }

  selectAllRows(): BookmarkWorkspaceSnapshot {
    this.snapshotState.selectedNodeIds = this.snapshotState.rows
      .filter((node: BookmarkNode): boolean => !isBookmarkRootNodeId(node.id))
      .map((node: BookmarkNode): string => node.id);
    this.snapshotState.selectedNodeId = this.snapshotState.selectedNodeIds[0] ?? '';
    this.snapshotState.selectionAnchorId = this.snapshotState.selectedNodeId;
    this.publish();
    return this.getSnapshot();
  }

  clearNodeSelection(): BookmarkWorkspaceSnapshot {
    this.clearSelection();
    this.publish();
    return this.getSnapshot();
  }

  findNode(nodeId: string): BookmarkNode | undefined {
    return this.bookmarkManagementFeature.findNodeById(nodeId);
  }

  authorizeNavigation(): void {
    this.bookmarkManagementFeature.authorizeNavigation();
  }

  buildNextFolderTitle(): string {
    const parentId = this.snapshotState.currentFolderId.length > 0
      ? this.snapshotState.currentFolderId
      : undefined;
    return this.bookmarkManagementFeature.buildNextFolderTitle(parentId);
  }

  async createFolder(title: string): Promise<BookmarkWorkspaceSnapshot> {
    const normalizedTitle = title.trim();
    const parentId = this.snapshotState.currentFolderId;
    if (normalizedTitle.length <= 0 || parentId.length <= 0 || this.snapshotState.busy) {
      return this.getSnapshot();
    }
    return this.runMutation($r('app.string.bookmark_create_failed_short'), async (): Promise<void> => {
      const created = await this.bookmarkManagementFeature.createNode({
        type: 'folder',
        title: normalizedTitle,
        parentId: parentId,
        scope: this.snapshotState.scope
      });
      if (created !== undefined) {
        this.expandedFolderIds.add(parentId);
      }
    });
  }

  async updateNode(nodeId: string, title: string, url: string): Promise<BookmarkWorkspaceSnapshot> {
    const node = this.bookmarkManagementFeature.findNodeById(nodeId);
    const normalizedTitle = title.trim();
    const normalizedUrl = url.trim();
    if (node === undefined || isBookmarkRootNodeId(node.id) || normalizedTitle.length <= 0 ||
      (node.type === 'bookmark' && normalizedUrl.length <= 0) || this.snapshotState.busy) {
      return this.getSnapshot();
    }
    return this.runMutation($r('app.string.bookmark_save_failed'), async (): Promise<void> => {
      await this.bookmarkManagementFeature.updateNode({
        id: node.id,
        title: normalizedTitle,
        url: node.type === 'bookmark' ? normalizedUrl : node.url
      });
    });
  }

  async deleteNode(nodeId: string): Promise<BookmarkWorkspaceSnapshot> {
    return this.deleteNodes([nodeId]);
  }

  async deleteSelectedNodes(): Promise<BookmarkWorkspaceSnapshot> {
    return this.deleteNodes(this.snapshotState.selectedNodeIds);
  }

  async deleteNodes(nodeIds: string[]): Promise<BookmarkWorkspaceSnapshot> {
    const deletingIds = this.normalizeMovableNodeIds(nodeIds);
    if (deletingIds.length <= 0 || this.snapshotState.busy) {
      return this.getSnapshot();
    }
    return this.runMutation($r('app.string.history_delete_failed'), async (): Promise<void> => {
      await this.bookmarkManagementFeature.deleteNodes(deletingIds);
      deletingIds.forEach((id: string): void => {
        this.expandedFolderIds.delete(id);
      });
      this.clearSelection();
    });
  }

  async dropSelection(nodeIds: string[], target: BookmarkWorkspaceDropTarget): Promise<BookmarkWorkspaceSnapshot> {
    const state = this.snapshotState;
    if (state.loading || state.busy || nodeIds.length === 0 || nodeIds.length !== state.selectedNodeIds.length ||
      !nodeIds.every((id: string, index: number): boolean => id === state.selectedNodeIds[index])) {
      return this.getSnapshot();
    }
    return this.trackDrop(target.placement === 'inside'
      ? this.moveSelectionToFolder(target.anchorId)
      : this.reorderNodes(state.currentFolderId, nodeIds, target.anchorId, target.placement));
  }

  canDropFolder(folderId: string, target: BookmarkWorkspaceDropTarget): boolean {
    return this.resolveFolderDropParent(folderId, target) !== undefined;
  }

  async dropFolder(folderId: string, target: BookmarkWorkspaceDropTarget): Promise<BookmarkWorkspaceSnapshot> {
    const parentId = this.resolveFolderDropParent(folderId, target);
    if (parentId === undefined) {
      return this.getSnapshot();
    }
    return this.trackDrop(target.placement === 'inside'
      ? this.moveNodesToFolder([folderId], parentId, false)
      : this.reorderNodes(parentId, [folderId], target.anchorId, target.placement));
  }

  // The tree's source may itself be open in the record pane. Never use that pane's selection or parent.
  private resolveFolderDropParent(folderId: string, target: BookmarkWorkspaceDropTarget): string | undefined {
    const state = this.snapshotState;
    if (state.loading || state.busy || folderId === target.anchorId || isBookmarkRootNodeId(folderId)) {
      return undefined;
    }
    const source = this.findNode(folderId);
    if (source?.type !== 'folder' || (source.scope ?? 'regular') !== state.scope || !source.parentId) {
      return undefined;
    }
    if (target.placement === 'inside') {
      return this.canMoveNodesToFolder([folderId], target.anchorId) ? target.anchorId : undefined;
    }
    if (!this.canReorder() || isBookmarkRootNodeId(target.anchorId)) {
      return undefined;
    }
    // Adjacent folders in the tree can have hidden links between them. Leave a visually unchanged drop alone.
    const folders = this.bookmarkManagementFeature.listDisplayChildren(source.parentId, 'workspace')
      .filter((node: BookmarkNode): boolean => node.type === 'folder');
    const from = folders.findIndex((node: BookmarkNode): boolean => node.id === folderId);
    const anchor = folders.findIndex((node: BookmarkNode): boolean => node.id === target.anchorId);
    if (from < 0 || anchor < 0 || from === anchor + (target.placement === 'before' ? -1 : 1)) {
      return undefined;
    }
    return source.parentId;
  }

  private async trackDrop(pending: Promise<BookmarkWorkspaceSnapshot>): Promise<BookmarkWorkspaceSnapshot> {
    this.pendingDrop = pending;
    try {
      return await pending;
    } finally {
      if (this.pendingDrop === pending) {
        this.pendingDrop = undefined;
      }
    }
  }

  private canReorder(): boolean {
    const state = this.snapshotState;
    return state.query.trim().length === 0 && sharedBookmarkSortPreferencesRepository.getMode(state.scope) === 'manual';
  }

  private async reorderNodes(
    parentId: string, nodeIds: string[], anchorId: string, placement: 'before' | 'after'
  ): Promise<BookmarkWorkspaceSnapshot> {
    if (parentId.length === 0 || !this.canReorder() || isBookmarkRootNodeId(anchorId) ||
      nodeIds.some((id: string): boolean => isBookmarkRootNodeId(id))) {
      return this.getSnapshot();
    }
    const siblings = this.bookmarkManagementFeature.listDisplayChildren(parentId, 'workspace');
    const childIds = planDesktopBookmarkReorder(siblings, nodeIds, anchorId, placement);
    if (childIds === undefined) {
      return this.getSnapshot();
    }
    return this.runMutation($r('app.string.bookmark_sort_failed'), async (): Promise<void> => {
      await this.bookmarkManagementFeature.reorderChildren({ parentId: parentId, childIds: childIds });
    });
  }

  private async moveSelectionToFolder(targetFolderId: string): Promise<BookmarkWorkspaceSnapshot> {
    if (!this.canMoveSelectionToFolder(targetFolderId)) {
      return this.getSnapshot();
    }
    const selected = new Set<string>(this.snapshotState.selectedNodeIds);
    const movingIds = this.snapshotState.rows.filter((row: BookmarkNode): boolean =>
      selected.has(row.id) && this.bookmarkManagementFeature.findNodeById(row.id)?.parentId !== targetFolderId)
      .map((row: BookmarkNode): string => row.id);
    if (movingIds.length === 0) {
      return this.getSnapshot();
    }
    return this.moveNodesToFolder(movingIds, targetFolderId, true);
  }

  private async moveNodesToFolder(
    movingIds: string[], targetFolderId: string, clearSelection: boolean
  ): Promise<BookmarkWorkspaceSnapshot> {
    return this.runMutation($r('app.string.bookmark_move_failed'), async (): Promise<void> => {
      await this.bookmarkManagementFeature.moveSubtrees({
        nodeIds: movingIds,
        parentId: targetFolderId,
        targetIndex: 2147483647
      });
      this.expandedFolderIds.add(targetFolderId);
      if (clearSelection) {
        this.clearSelection();
      }
    });
  }

  canMoveSelectionToFolder(targetFolderId: string): boolean {
    return this.canMoveNodesToFolder(this.snapshotState.selectedNodeIds, targetFolderId);
  }

  private canMoveNodesToFolder(ids: string[], targetFolderId: string): boolean {
    if (this.snapshotState.busy || ids.length === 0 || targetFolderId.length === 0) {
      return false;
    }
    // A folder cannot move into itself or a descendant. Only visit the destination's ancestors on hover.
    const excluded = new Set<string>(ids);
    let currentId = targetFolderId;
    while (currentId.length > 0) {
      if (excluded.has(currentId)) {
        return false;
      }
      excluded.add(currentId);
      const folder = this.bookmarkManagementFeature.findNodeById(currentId);
      if (folder === undefined || folder.type !== 'folder' || (folder.scope ?? 'regular') !== this.snapshotState.scope) {
        return false;
      }
      currentId = folder.parentId ?? '';
    }
    let changesFolder = false;
    for (const id of ids) {
      const node = this.bookmarkManagementFeature.findNodeById(id);
      if (node === undefined || isBookmarkRootNodeId(id) || (node.scope ?? 'regular') !== this.snapshotState.scope) {
        return false;
      }
      changesFolder = changesFolder || node.parentId !== targetFolderId;
    }
    return changesFolder;
  }

  private async runMutation(
    failureLabel: ResourceStr,
    operation: () => Promise<void>
  ): Promise<BookmarkWorkspaceSnapshot> {
    this.snapshotState.busy = true;
    this.publish();
    try {
      await operation();
      this.snapshotState.message = '';
      this.rebuildPresentation();
    } catch (error) {
      this.snapshotState.message = resolveAppResourceText($r('app.string.ui_labeled_error', resolveAppResourceText(failureLabel), this.stringifyError(error as Error)));
    }
    this.snapshotState.busy = false;
    this.publish();
    return this.getSnapshot();
  }

  private rebuildPresentation(): void {
    const currentFolder = this.bookmarkManagementFeature.findNodeById(this.snapshotState.currentFolderId);
    if (currentFolder === undefined || currentFolder.type !== 'folder') {
      this.snapshotState.currentFolderId = this.bookmarkManagementFeature.getPrimaryFolderId() ?? '';
    }
    const resolvedFolder = this.bookmarkManagementFeature.findNodeById(this.snapshotState.currentFolderId);
    this.snapshotState.currentFolderTitle = resolvedFolder?.title ?? resolveAppResourceText($r('app.string.app_shortcut_bookmarks'));
    this.expandToFolder(this.snapshotState.currentFolderId);
    this.rebuildFolders();
    this.rebuildRows();
    this.refreshRouteUrl();
  }

  private rebuildRows(): void {
    const query = this.snapshotState.query.trim();
    this.snapshotState.rows = query.length > 0
      ? this.bookmarkManagementFeature.searchBookmarks(query, 500)
      : this.bookmarkManagementFeature.listDisplayChildren(
        this.snapshotState.currentFolderId.length > 0 ? this.snapshotState.currentFolderId : undefined, 'workspace'
      );
    const visibleIds = new Set<string>(this.snapshotState.rows.map((node: BookmarkNode): string => node.id));
    this.snapshotState.selectedNodeIds = this.snapshotState.selectedNodeIds.filter((id: string): boolean =>
      visibleIds.has(id));
    this.snapshotState.selectedNodeId = this.snapshotState.selectedNodeIds[0] ?? '';
    if (!visibleIds.has(this.snapshotState.selectionAnchorId)) {
      this.snapshotState.selectionAnchorId = this.snapshotState.selectedNodeId;
    }
  }

  private rebuildFolders(): void {
    const result: BookmarkWorkspaceFolderRow[] = [];
    const visited: Set<string> = new Set<string>();
    const counts = this.bookmarkManagementFeature.buildFolderBookmarkCounts().counts;
    this.appendFolderRows(result, undefined, 0, visited, counts);
    this.snapshotState.folders = result;
    this.snapshotState.expandedFolderIds = Array.from(this.expandedFolderIds.values());
  }

  private appendFolderRows(
    result: BookmarkWorkspaceFolderRow[],
    parentId: string | undefined,
    depth: number,
    visited: Set<string>,
    counts: Map<string, number>
  ): void {
    this.bookmarkManagementFeature.listDisplayChildren(parentId).forEach((node: BookmarkNode): void => {
      if (node.type !== 'folder' || visited.has(node.id)) {
        return;
      }
      visited.add(node.id);
      const hasChildren = this.hasChildFolders(node.id);
      const expanded = this.expandedFolderIds.has(node.id);
      result.push({
        id: node.id,
        title: node.title,
        depth: depth,
        bookmarkCount: counts.get(node.id) ?? 0,
        root: isBookmarkRootNodeId(node.id),
        hasChildren: hasChildren,
        expanded: expanded
      });
      if (expanded && hasChildren) {
        this.appendFolderRows(result, node.id, depth + 1, visited, counts);
      }
    });
  }

  private initializeExpandedRoots(): void {
    this.bookmarkManagementFeature.listDisplayChildren(undefined).forEach((node: BookmarkNode): void => {
      if (node.type === 'folder') {
        this.expandedFolderIds.add(node.id);
      }
    });
  }

  private expandToFolder(folderId: string): void {
    let currentId = folderId;
    const visited: Set<string> = new Set<string>();
    while (currentId.length > 0 && !visited.has(currentId)) {
      visited.add(currentId);
      this.expandedFolderIds.add(currentId);
      const node = this.bookmarkManagementFeature.findNodeById(currentId);
      currentId = node?.parentId ?? '';
    }
  }

  private hasChildFolders(folderId: string): boolean {
    return this.bookmarkManagementFeature.listDisplayChildren(folderId)
      .some((node: BookmarkNode): boolean => node.type === 'folder');
  }

  private toggleNodeSelection(nodeId: string): void {
    const selected = new Set<string>(this.snapshotState.selectedNodeIds);
    if (selected.has(nodeId)) {
      selected.delete(nodeId);
    } else if (!isBookmarkRootNodeId(nodeId)) {
      selected.add(nodeId);
    }
    this.snapshotState.selectedNodeIds = Array.from(selected.values());
    this.snapshotState.selectedNodeId = this.snapshotState.selectedNodeIds[0] ?? '';
    this.snapshotState.selectionAnchorId = nodeId;
  }

  private selectRange(nodeId: string): void {
    const anchorId = this.snapshotState.selectionAnchorId;
    const anchorIndex = this.snapshotState.rows.findIndex((row: BookmarkNode): boolean => row.id === anchorId);
    const targetIndex = this.snapshotState.rows.findIndex((row: BookmarkNode): boolean => row.id === nodeId);
    if (anchorIndex < 0 || targetIndex < 0) {
      this.snapshotState.selectedNodeIds = [nodeId];
      this.snapshotState.selectedNodeId = nodeId;
      this.snapshotState.selectionAnchorId = nodeId;
      return;
    }
    const startIndex = Math.min(anchorIndex, targetIndex);
    const endIndex = Math.max(anchorIndex, targetIndex);
    this.snapshotState.selectedNodeIds = this.snapshotState.rows.slice(startIndex, endIndex + 1)
      .filter((node: BookmarkNode): boolean => !isBookmarkRootNodeId(node.id))
      .map((node: BookmarkNode): string => node.id);
    this.snapshotState.selectedNodeId = nodeId;
  }

  private clearSelection(): void {
    this.snapshotState.selectedNodeId = '';
    this.snapshotState.selectedNodeIds = [];
    this.snapshotState.selectionAnchorId = '';
  }

  private normalizeMovableNodeIds(nodeIds: string[]): string[] {
    const result: string[] = [];
    const seen: Set<string> = new Set<string>();
    nodeIds.forEach((id: string): void => {
      if (id.length <= 0 || isBookmarkRootNodeId(id) || seen.has(id) ||
        this.bookmarkManagementFeature.findNodeById(id) === undefined) {
        return;
      }
      seen.add(id);
      result.push(id);
    });
    return result;
  }

  private parseAuthorizedRoute(routeUrl: string, scope: BookmarkStorageScope): BookmarkNativeTabRouteState {
    const parsed = browserNativeTabSceneService.parseBookmarkRoute(routeUrl, scope);
    return {
      folderId: parsed.folderId,
      query: parsed.query,
      scope: scope
    };
  }

  private applyRouteState(route: BookmarkNativeTabRouteState): void {
    const folder = this.bookmarkManagementFeature.findNodeById(route.folderId);
    this.snapshotState.currentFolderId = folder?.type === 'folder'
      ? folder.id
      : (this.bookmarkManagementFeature.getPrimaryFolderId() ?? '');
    this.snapshotState.query = route.query;
    this.clearSelection();
    this.expandToFolder(this.snapshotState.currentFolderId);
  }

  private refreshRouteUrl(): void {
    this.snapshotState.routeUrl = browserNativeTabSceneService.buildBookmarkRoute({
      folderId: this.snapshotState.currentFolderId,
      query: this.snapshotState.query,
      scope: this.snapshotState.scope
    });
  }

  private publish(): void {
    this.snapshotState.revision += 1;
  }

  private stringifyError(error: Error): string {
    if (error.message !== undefined && error.message.length > 0) {
      return error.message;
    }
    return JSON.stringify(error);
  }
}
