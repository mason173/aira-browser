import { BookmarkWorkspaceFolderRow } from '../../../core/bookmarks/BookmarkWorkspaceSessionCoordinator';
import { BookmarkWorkspaceDropTarget } from '../../../core/bookmarks/DesktopBookmarkDrag';
import { BookmarkTouchDrag } from './BookmarkTouchDrag';

export const BOOKMARK_MOUSE_PAN: string = 'bookmark-workspace-move';
export const BOOKMARK_TREE_ROW: number = 34;
export const BOOKMARK_TREE_GAP: number = 3;

export class BookmarkPaneBounds {
  left: number = 0;
  top: number = 0;
  width: number = 0;
  height: number = 0;

  measure(area: Area): void {
    this.left = Number(area.globalPosition.x);
    this.top = Number(area.globalPosition.y);
    this.width = Number(area.width);
    this.height = Number(area.height);
  }

  contains(x: number, y: number): boolean {
    return x >= this.left && x < this.left + this.width && y >= this.top && y < this.top + this.height;
  }
}

/** Keep pointer ownership in the workspace even after scrolling recycles a pressed ListItem. */
export class BookmarkWorkspacePointer {
  readonly touch: BookmarkTouchDrag = new BookmarkTouchDrag();
  readonly workspace: BookmarkPaneBounds = new BookmarkPaneBounds();
  readonly records: BookmarkPaneBounds = new BookmarkPaneBounds();
  readonly tree: BookmarkPaneBounds = new BookmarkPaneBounds();
  readonly treeScroller: Scroller = new Scroller();
  sourceId: string = '';
  fromTree: boolean = false;
  active: boolean = false;
  x: number = 0;
  y: number = 0;
  private startX: number = 0;
  private startY: number = 0;
  private edgeScroller?: Scroller;
  private edgeStep: number = 0;
  private timer: number = -1;

  noteMouse(id: string, tree: boolean, event: MouseEvent): void {
    if (this.active || this.touch.armed) {
      return;
    }
    if (event.action === MouseAction.Press) {
      this.sourceId = event.button === MouseButton.Left ? id : '';
      this.fromTree = tree;
      this.startX = event.windowX;
      this.startY = event.windowY;
    } else if (event.action === MouseAction.Release) {
      this.sourceId = '';
    }
  }

  accepts(event: BaseGestureEvent): boolean {
    return !this.touch.armed && this.sourceId.length > 0 && event.source === SourceType.Mouse &&
      (event.axisHorizontal ?? 0) === 0 && (event.axisVertical ?? 0) === 0;
  }

  update(event: GestureEvent): void {
    const point = event.fingerInfos?.[0] ?? event.fingerList?.[0];
    this.x = point?.globalX ?? this.startX + event.offsetX;
    this.y = point?.globalY ?? this.startY + event.offsetY;
  }

  measureTree(area: Area): void {
    this.tree.measure(area);
    // Keep an unscrolled origin. The sidebar may scroll without a new layout notification.
    this.tree.top += this.treeScroller.offset()?.yOffset ?? 0;
  }

  treeTarget(folders: BookmarkWorkspaceFolderRow[], manual: boolean): BookmarkWorkspaceDropTarget | undefined {
    const y = this.y + (this.treeScroller.offset()?.yOffset ?? 0);
    if (!this.workspace.contains(this.x, this.y) || !this.tree.contains(this.x, y)) {
      return undefined;
    }
    const stride = BOOKMARK_TREE_ROW + BOOKMARK_TREE_GAP;
    const index = Math.floor((y - this.tree.top) / stride);
    const folder = folders[index];
    if (folder === undefined) {
      return undefined;
    }
    const local = y - this.tree.top - index * stride;
    const center = local >= BOOKMARK_TREE_ROW / 4 && local < BOOKMARK_TREE_ROW * 3 / 4;
    if (!this.fromTree || !manual || folder.root || center) {
      return { anchorId: folder.id, placement: 'inside' };
    }
    const before = local < BOOKMARK_TREE_ROW / 2;
    let boundary = index;
    if (!before) {
      // The next sibling starts below all of this folder's expanded descendants.
      boundary++;
      while (boundary < folders.length && folders[boundary].depth > folder.depth) {
        boundary++;
      }
    }
    return {
      anchorId: folder.id, placement: before ? 'before' : 'after',
      indicatorTop: Math.max(0, boundary * stride - BOOKMARK_TREE_GAP - 1)
    };
  }

  trackEdge(scroller: Scroller | undefined, viewport: BookmarkPaneBounds, refresh: () => void): void {
    const edge = Math.min(28, viewport.height / 4);
    const y = this.y - viewport.top;
    this.edgeStep = y < edge ? -9 : (y > viewport.height - edge ? 9 : 0);
    this.edgeScroller = scroller;
    if (!scroller || !this.edgeStep) {
      this.stopScroll();
    } else if (this.timer < 0) {
      this.timer = setInterval((): void => {
        this.edgeScroller?.scrollBy(0, this.edgeStep);
        refresh();
      }, 24);
    }
  }

  private stopScroll(): void {
    if (this.timer >= 0) {
      clearInterval(this.timer);
      this.timer = -1;
    }
    this.edgeScroller = undefined;
  }

  clear(): void {
    this.touch.clear();
    this.stopScroll();
    this.active = false;
    this.sourceId = '';
    this.fromTree = false;
  }
}
