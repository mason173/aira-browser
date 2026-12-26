import { BrowserTabsOverviewLayoutStyle } from '../../../common/models/BrowserModels';
import { SiteIconListRenderState } from '../../siteicons/SiteIconListPresenter';
import { BrowserTabState } from '../../tabs/TabManager';
import { BrowserTabPreviewState } from '../BrowserTabPreviewCoordinator';
import {
  BrowserTabOverviewItemPresentation,
  BrowserTabOverviewPreviewKind,
  BrowserTabsOverlayViewModel
} from '../BrowserTabsOverlayViewModel';
import { BrowserTabsOverviewSection, BrowserTabsOverviewSectionPolicy } from './BrowserTabsOverviewSectionPolicy';

export interface BrowserTabsOverviewCollectionInput {
  tabs: BrowserTabState[];
  section: BrowserTabsOverviewSection;
  layout: BrowserTabsOverviewLayoutStyle;
  activeTabId: string;
  removed: string[];
  previews: BrowserTabPreviewState[];
  icons: SiteIconListRenderState[];
  blurPrivate: boolean;
  openVersion: number;
}

// A slot can participate in ordering, positioning and dismissal before the UI
// needs its title, favicon or snapshot. Only a rendered card requests those.
export class BrowserTabsFloatingItem {
  readonly id: string;
  readonly index: number;
  private readonly tab: BrowserTabState;
  private readonly preview?: BrowserTabPreviewState;
  private readonly icon?: SiteIconListRenderState;
  private readonly blurPrivate: boolean;
  private readonly presenter: BrowserTabsOverlayViewModel;
  private content?: BrowserTabOverviewItemPresentation;

  constructor(tab: BrowserTabState, index: number, presenter: BrowserTabsOverlayViewModel,
    preview: BrowserTabPreviewState | undefined, icon: SiteIconListRenderState | undefined, blurPrivate: boolean) {
    this.id = tab.id;
    this.index = index;
    this.tab = tab;
    this.presenter = presenter;
    this.preview = preview;
    this.icon = icon;
    this.blurPrivate = blurPrivate;
  }

  get previewKind(): BrowserTabOverviewPreviewKind {
    return this.presenter.resolvePreviewKind(this.tab, this.preview);
  }

  get presentation(): BrowserTabOverviewItemPresentation {
    if (this.content === undefined) {
      this.content = this.presenter.buildItemPresentation(this.tab, this.preview, this.icon, this.blurPrivate);
    }
    return this.content;
  }
}

/** One ordered collection per data revision. Layout geometry and gestures are independent. */
export class BrowserTabsOverviewCollection {
  readonly items: BrowserTabsFloatingItem[] = [];
  readonly ids: string[] = [];
  private readonly indices: Map<string, number> = new Map<string, number>();
  private readonly source: BrowserTabsOverviewCollectionInput;

  constructor(input: BrowserTabsOverviewCollectionInput, sectionPolicy: BrowserTabsOverviewSectionPolicy,
    presenter: BrowserTabsOverlayViewModel, stackOrder: (tabs: BrowserTabState[]) => BrowserTabState[]) {
    this.source = input;
    const tabs = input.layout === 'stack' ? stackOrder(input.tabs) : input.tabs;
    const section = sectionPolicy.resolveTabsForSection(tabs, input.section);
    if (input.layout === 'list') {
      // The active tab wins ties at the bottom. The other layouts keep their own order.
      section.sort((a: BrowserTabState, b: BrowserTabState): number => {
        if (a.lastActiveAt !== b.lastActiveAt) {
          return a.lastActiveAt - b.lastActiveAt;
        }
        return Number(a.id === input.activeTabId) - Number(b.id === input.activeTabId);
      });
    }
    const removed = new Set<string>(input.removed);
    const previews = new Map<string, BrowserTabPreviewState>();
    for (const preview of input.previews) {
      previews.set(preview.tabId, preview);
    }
    const icons = presenter.indexIdentityIcons(input.icons);
    for (const tab of section) {
      if (removed.has(tab.id)) {
        continue;
      }
      const index = this.items.length;
      this.indices.set(tab.id, index);
      this.ids.push(tab.id);
      this.items.push(new BrowserTabsFloatingItem(tab, index, presenter,
        previews.get(tab.id), icons.get(tab.id), input.blurPrivate));
    }
  }

  indexOf(id: string): number {
    return this.indices.get(id) ?? -1;
  }

  matches(input: BrowserTabsOverviewCollectionInput): boolean {
    const previous = this.source;
    return previous.tabs === input.tabs && previous.section === input.section && previous.layout === input.layout &&
      previous.removed === input.removed && previous.previews === input.previews && previous.icons === input.icons &&
      previous.blurPrivate === input.blurPrivate && previous.openVersion === input.openVersion &&
      (input.layout !== 'list' || previous.activeTabId === input.activeTabId);
  }
}

// Only the grid has trailing empty cells. LazyForEach needs one source for all
// of its children, so generate keys for these cells only when ArkUI asks.
export type BrowserTabsOverviewGridSlot = BrowserTabsFloatingItem | string;

export class BrowserTabsOverviewDataSource implements IDataSource {
  private readonly listeners: Set<DataChangeListener> = new Set<DataChangeListener>();
  private items: BrowserTabsFloatingItem[] = [];
  private blanks: number = 0;

  totalCount(): number {
    return this.items.length + this.blanks;
  }

  getData(index: number): BrowserTabsOverviewGridSlot {
    return this.items[index] ?? `blank-${index}`;
  }

  registerDataChangeListener(listener: DataChangeListener): void {
    this.listeners.add(listener);
  }

  unregisterDataChangeListener(listener: DataChangeListener): void {
    this.listeners.delete(listener);
  }

  replace(items: BrowserTabsFloatingItem[], blanks: number = 0): void {
    const changed = blanks !== this.blanks || this.items.length !== items.length ||
      (items !== this.items && items.some((item: BrowserTabsFloatingItem, index: number): boolean =>
        this.items[index].id !== item.id));
    // Mounted cards read the latest presentation by ID. Future lookups also
    // need the new objects, but an icon/thumbnail change must not reset scroll.
    this.items = items;
    this.blanks = blanks;
    if (changed) {
      this.listeners.forEach((listener: DataChangeListener): void => listener.onDataReloaded());
    }
  }
}
