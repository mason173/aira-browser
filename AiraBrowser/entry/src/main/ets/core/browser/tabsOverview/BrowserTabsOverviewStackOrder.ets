import { BrowserTabState } from '../../tabs/TabManager';

/**
 * Per-window foreground history for the stacked overview. The last slot paints on top.
 * Record only ids: a background title or preview update can also change lastActiveAt.
 */
export class BrowserTabsOverviewStackOrder {
  private readonly visits: Set<string> = new Set<string>();
  private activeId: string = '';
  private tabCount: number = 0;
  private frontId: string = '';
  private openOrder?: string[];

  reconcile(tabIds: string[], activeTabId: string): void {
    if (tabIds.length < this.tabCount || this.visits.size > tabIds.length) {
      const live = new Set<string>(tabIds);
      this.visits.forEach((id: string): void => {
        if (!live.has(id)) {
          this.visits.delete(id);
        }
      });
    }
    this.tabCount = tabIds.length;
    if (this.activeId === activeTabId) {
      return;
    }
    this.activeId = activeTabId;
    if (activeTabId.length > 0) {
      this.visits.delete(activeTabId);
      this.visits.add(activeTabId);
    }
  }

  beginOpen(activeTabId: string): void {
    this.frontId = activeTabId;
    this.openOrder = undefined;
  }

  // Only the stacked style requests this projection. Capture once per open, before
  // selection can activate another page underneath its outgoing snapshot.
  project(tabs: BrowserTabState[]): BrowserTabState[] {
    if (this.openOrder === undefined) {
      // Restored and never-visited tabs keep their saved activity order behind live visits.
      const ids = tabs.filter((tab: BrowserTabState): boolean =>
        tab.id !== this.frontId && !this.visits.has(tab.id))
        .sort((a: BrowserTabState, b: BrowserTabState): number => a.lastActiveAt - b.lastActiveAt)
        .map((tab: BrowserTabState): string => tab.id);
      this.visits.forEach((id: string): void => {
        if (id !== this.frontId) {
          ids.push(id);
        }
      });
      if (this.frontId.length > 0) {
        ids.push(this.frontId);
      }
      this.openOrder = ids;
    }

    const remaining = new Map<string, BrowserTabState>();
    for (const tab of tabs) {
      remaining.set(tab.id, tab);
    }
    const ordered: BrowserTabState[] = [];
    for (const id of this.openOrder) {
      const tab = remaining.get(id);
      if (tab !== undefined) {
        ordered.push(tab);
        remaining.delete(id);
      }
    }
    // Keep cards added during the transition behind the current page.
    return remaining.size === 0 ? ordered : Array.from(remaining.values()).concat(ordered);
  }
}
