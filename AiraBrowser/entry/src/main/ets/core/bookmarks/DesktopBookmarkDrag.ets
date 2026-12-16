import { BookmarkNode } from '../../common/models/BrowserModels';

export interface BookmarkWorkspaceDropTarget {
  anchorId: string;
  placement: 'before' | 'after' | 'inside';
  indicatorTop?: number;
}

/** Resolve against current siblings. A multi-selection moves in list order, regardless of click order. */
export function planDesktopBookmarkReorder(
  siblings: BookmarkNode[],
  nodeIds: string[],
  anchorId: string,
  placement: 'before' | 'after'
): string[] | undefined {
  const selected = new Set<string>(nodeIds);
  if (selected.size === 0 || selected.size !== nodeIds.length || selected.has(anchorId)) {
    return undefined;
  }
  const moving: string[] = [];
  const remaining: string[] = [];
  for (const node of siblings) {
    if (selected.has(node.id)) {
      moving.push(node.id);
    } else {
      remaining.push(node.id);
    }
  }
  const anchorIndex = remaining.indexOf(anchorId);
  if (anchorIndex < 0 || moving.length !== selected.size) {
    return undefined;
  }
  const at = anchorIndex + (placement === 'after' ? 1 : 0);
  const ordered = remaining.slice(0, at).concat(moving, remaining.slice(at));
  return ordered.every((id: string, index: number): boolean => siblings[index].id === id) ? undefined : ordered;
}

/** The list owns all hit testing, including row gaps and empty space below the last item. */
export class BookmarkWorkspaceDrag {
  readonly nodeIds: string[];
  // The mouse still points to a gap when dropping there would leave the order unchanged.
  insertionIndex: number = -1;
  indicatorTop: number = -1;
  private readonly selected: Set<string>;
  private readonly rows: BookmarkNode[];
  private readonly canReorder: boolean;
  private firstSelected: number = -1;
  private lastSelected: number = -1;
  private lastUnselected: number = -1;

  constructor(rows: BookmarkNode[], nodeIds: string[], canReorder: boolean) {
    this.rows = rows;
    this.nodeIds = nodeIds.slice();
    this.selected = new Set<string>(nodeIds);
    this.canReorder = canReorder;
    // Do this once on lift. Pointer movement and native edge scrolling only need one row lookup.
    for (let i = 0; i < rows.length; i++) {
      if (this.selected.has(rows[i].id)) {
        if (this.firstSelected < 0) {
          this.firstSelected = i;
        }
        this.lastSelected = i;
      } else {
        this.lastUnselected = i;
      }
    }
  }

  resolveTarget(contentY: number, rowHeight: number, gap: number): BookmarkWorkspaceDropTarget | undefined {
    this.insertionIndex = -1;
    this.indicatorTop = -1;
    if (this.firstSelected < 0 || this.lastUnselected < 0 || !Number.isFinite(contentY) ||
      contentY < 0 || rowHeight <= 0 || gap < 0) {
      return undefined;
    }
    const stride = rowHeight + gap;
    const index = Math.min(this.rows.length - 1, Math.floor(contentY / stride));
    const row = this.rows[index];
    const y = contentY - index * stride;
    const trailing = index === this.rows.length - 1 && y >= rowHeight;
    const overSource = !trailing && this.selected.has(row.id);
    // Reserve the middle half of a folder for moving into it. Its edges remain insertion targets.
    if (!overSource && row.type === 'folder' && y < rowHeight &&
      (!this.canReorder || (y >= rowHeight / 4 && y < rowHeight * 3 / 4))) {
      return { anchorId: row.id, placement: 'inside' };
    }
    if (!this.canReorder) {
      return undefined;
    }
    const before = y < rowHeight / 2;
    const boundary = before ? index : index + 1;
    if (!overSource || this.nodeIds.length === 1) {
      this.insertionIndex = boundary;
      this.indicatorTop = Math.max(0, boundary * stride - gap);
    }
    if (overSource) {
      return undefined;
    }
    if (this.lastSelected - this.firstSelected + 1 === this.selected.size &&
      (boundary === this.firstSelected || boundary === this.lastSelected + 1)) {
      return undefined;
    }
    return {
      anchorId: trailing ? this.rows[this.lastUnselected].id : row.id,
      placement: before ? 'before' : 'after',
      indicatorTop: this.indicatorTop
    };
  }
}
