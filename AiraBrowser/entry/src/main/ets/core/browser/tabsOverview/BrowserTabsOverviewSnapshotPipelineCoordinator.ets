import { UIContext } from '@kit.ArkUI';
import { image } from '@kit.ImageKit';
import {
  BrowserTabPreviewCoordinator,
  BrowserTabPreviewState
} from '../BrowserTabPreviewCoordinator';
import {
  BrowserTabsOverviewEntrySnapshotBeginInput,
  BrowserTabsOverviewEntrySnapshotSessionCoordinator,
  BrowserTabsOverviewEntrySnapshotSessionState
} from '../BrowserTabsOverviewEntrySnapshotSessionCoordinator';
import { BrowserTabPreviewImageLeaseStore } from '../BrowserTabPreviewImageLeaseStore';
import { BrowserTabsOverlayRect } from '../BrowserTabsOverlayViewModel';
import { BrowserTabState } from '../../tabs/TabManager';
import {
  BrowserTabPreviewSourceRect,
  BrowserTabPreviewTransitionSource
} from '../../../services/web/BrowserTabPreviewTypes';
import { BrowserWebLayerGeometrySnapshot } from '../BrowserWebLayerGeometryCache';
import { BrowserTabsOverviewThumbnailCoordinator } from './BrowserTabsOverviewThumbnailCoordinator';
import { BrowserTabSnapshotPixelMapCache } from './BrowserTabSnapshotPixelMapCache';

export interface BrowserTabsOverviewSnapshotPipelineState {
  session: BrowserTabsOverviewEntrySnapshotSessionState;
  measuredEntryFrame?: BrowserTabsOverlayRect;
}

interface BrowserTabsOverviewSnapshotPipelineBeginInput {
  tabId: string;
  pixelMap: image.PixelMap;
  fallbackWidth: number;
  fallbackHeight: number;
  transitionSource: BrowserTabPreviewTransitionSource;
}

interface BrowserTabsOverviewSnapshotPipelineBeginResult {
  state: BrowserTabsOverviewSnapshotPipelineState;
  pixelMapToRelease?: image.PixelMap;
  width: number;
  height: number;
  capturedAt: number;
}

export interface BrowserTabsOverviewSnapshotPipelineDependencies {
  previewCoordinator: BrowserTabPreviewCoordinator;
  readState: () => BrowserTabsOverviewSnapshotPipelineState;
  updateState: (state: BrowserTabsOverviewSnapshotPipelineState) => void;
  releasePixelMap: (pixelMap: image.PixelMap) => void;
  notifyChanged: () => void;
  onCapturedEntryReady: (tabId: string, generation: number) => void;
  recordFailure: (eventType: string, error: Error, tabId: string) => void;
}

export interface BrowserTabsOverviewSnapshotPipelineEntryCaptureInput {
  tab: BrowserTabState;
  generation: number;
  uiContext: UIContext;
  componentSnapshotId: string;
  componentSnapshotScale: number;
  fallbackWidth: number;
  fallbackHeight: number;
  transitionSource: BrowserTabPreviewTransitionSource;
  shouldKeepPixelMap: () => boolean;
}

export interface BrowserTabsOverviewSnapshotPipelineExternalCaptureInput {
  tab: BrowserTabState;
  uiContext: UIContext;
  componentSnapshotId: string;
  componentSnapshotScale: number;
  transitionSource: BrowserTabPreviewTransitionSource;
  shouldKeepPixelMap: () => boolean;
}

export interface BrowserTabsOverviewSnapshotWebRectInput {
  showHomePage: boolean;
  rootViewportWidth: number;
  rootViewportHeight: number;
  visualTopInset: number;
  bottomInset: number;
  hostedWebLayerMeasured: boolean;
  hostedWebLayerLeft: number;
  hostedWebLayerTop: number;
  hostedWebLayerWidth: number;
  hostedWebLayerHeight: number;
  reusableGeometry?: BrowserWebLayerGeometrySnapshot;
}

export interface BrowserTabsOverviewEntryMorphSourceInput {
  tabId: string;
  fallbackWebRect: BrowserTabsOverlayRect;
  showHomePage: boolean;
  capturedAt: number;
}

export interface BrowserTabsOverviewExitMorphSourceInput {
  tabId: string;
  fallbackWebRect: BrowserTabsOverlayRect;
  showHomePage: boolean;
  capturedAt: number;
}

export interface BrowserTabsOverviewSnapshotMorphSource {
  previewState?: BrowserTabPreviewState;
  sourceRect: BrowserTabsOverlayRect;
  sourceImageTopInset: number;
}

export class BrowserTabsOverviewSnapshotPipelineCoordinator {
  private readonly dependencies: BrowserTabsOverviewSnapshotPipelineDependencies;
  private sessionCoordinator: BrowserTabsOverviewEntrySnapshotSessionCoordinator =
    new BrowserTabsOverviewEntrySnapshotSessionCoordinator();
  private thumbnailCoordinator: BrowserTabsOverviewThumbnailCoordinator = new BrowserTabsOverviewThumbnailCoordinator();
  private readonly entryReaders: BrowserTabPreviewImageLeaseStore = new BrowserTabPreviewImageLeaseStore();
  private nextExternalCaptureGeneration: number = 0;
  private externalCaptureGenerations: Map<string, number> = new Map();
  private memoryCardIds: Set<string> = new Set();

  constructor(dependencies: BrowserTabsOverviewSnapshotPipelineDependencies) {
    this.dependencies = dependencies;
  }

  buildIdleState(): BrowserTabsOverviewSnapshotPipelineState {
    return {
      session: this.sessionCoordinator.buildIdleState()
    };
  }

  mergePreviewStatesWithEntrySession(
    state: BrowserTabsOverviewSnapshotPipelineState,
    persistedStates: BrowserTabPreviewState[],
    capturedAt: number
  ): BrowserTabPreviewState[] {
    return this.sessionCoordinator.mergePreviewStatesWithEntrySession(state.session, persistedStates, capturedAt);
  }

  buildGalleryPreviewStates(
    state: BrowserTabsOverviewSnapshotPipelineState,
    persistedStates: BrowserTabPreviewState[],
    tabs: BrowserTabState[],
    capturedAt: number
  ): BrowserTabPreviewState[] {
    const mergedStates = this.mergePreviewStatesWithEntrySession(state, persistedStates, capturedAt);
    return this.thumbnailCoordinator.buildGalleryPreviewStates(mergedStates, tabs);
  }

  /**
   * Mirrors the freshest previews into the thumbnail store so the card's
   * snapshotThumbnail asset and the shared-snapshot transition resolve the same
   * capture. The store's capturedAt guard rejects stale writes.
   *
   * This mutates shared state, so it belongs to the preview-change notification
   * path. Keeping it out of the overlay build is what lets the overlay stay
   * mounted without the renderer observing its own writes.
   */
  publishGalleryPreviewStates(
    state: BrowserTabsOverviewSnapshotPipelineState,
    persistedStates: BrowserTabPreviewState[],
    tabs: BrowserTabState[],
    capturedAt: number
  ): BrowserTabPreviewState[] {
    const merged = this.mergePreviewStatesWithEntrySession(state, persistedStates, capturedAt);
    this.thumbnailCoordinator.reconcileFromPreviewStates(merged);
    return this.thumbnailCoordinator.buildGalleryPreviewStates(merged, tabs);
  }

  buildTransitionPreviewState(
    state: BrowserTabsOverviewSnapshotPipelineState,
    tabId: string,
    persistedState: BrowserTabPreviewState | undefined,
    capturedAt: number
  ): BrowserTabPreviewState | undefined {
    if (!this.hasEntryPixelMap(state, tabId)) {
      return this.thumbnailCoordinator.mergeThumbnailAssetIntoTransitionPreviewState(tabId, persistedState);
    }
    return this.thumbnailCoordinator.mergeThumbnailAssetIntoTransitionPreviewState(
      tabId,
      this.sessionCoordinator.buildPreviewState(state.session, persistedState, capturedAt)
    );
  }

  hasEntryPixelMap(state: BrowserTabsOverviewSnapshotPipelineState, tabId: string): boolean {
    return state.session.tabId === tabId && state.session.pixelMap !== undefined;
  }

  /**
   * Owner-facing state accessors keep the Snapshot Pipeline's mutable capture state
   * behind its existing dependency boundary. Tabs Overview owns the transition
   * narrative; the page only supplies the pipeline's platform callbacks.
   */
  hasEntryPixelMapForTab(tabId: string): boolean {
    return this.hasEntryPixelMap(this.dependencies.readState(), tabId);
  }

  buildTransitionPreviewStateForTab(
    tabId: string,
    capturedAt: number
  ): BrowserTabPreviewState | undefined {
    const state = this.dependencies.readState();
    return this.buildTransitionPreviewState(
      state,
      tabId,
      this.dependencies.previewCoordinator.getTransitionSnapshotState(tabId),
      capturedAt
    );
  }

  rememberMeasuredEntryFrameForOwner(rect: BrowserTabsOverlayRect): void {
    const nextState = this.rememberMeasuredEntryFrame(this.dependencies.readState(), rect);
    this.dependencies.updateState(nextState);
  }

  resetMeasuredEntryFrameForOwner(): void {
    const nextState = this.resetMeasuredEntryFrame(this.dependencies.readState());
    this.dependencies.updateState(nextState);
  }

  getMeasuredEntryFrameForOwner(): BrowserTabsOverlayRect | undefined {
    return this.getMeasuredEntryFrame(this.dependencies.readState());
  }

  isEntryFrameMeasuredForOwner(): boolean {
    return this.isEntryFrameMeasured(this.dependencies.readState());
  }

  resolveEntryMorphSourceForOwner(
    input: BrowserTabsOverviewEntryMorphSourceInput
  ): BrowserTabsOverviewSnapshotMorphSource {
    const state = this.dependencies.readState();
    const previewState = this.buildTransitionPreviewState(
      state,
      input.tabId,
      this.dependencies.previewCoordinator.getTransitionSnapshotState(input.tabId),
      input.capturedAt
    );
    const sourceRect = this.resolveEntrySnapshotSourceRect(
      state,
      input.tabId,
      input.fallbackWebRect
    );
    const fallbackTopInset = this.resolveFallbackSourceImageTopInset(input.showHomePage, sourceRect);
    return {
      previewState: previewState,
      sourceRect: sourceRect,
      sourceImageTopInset: this.resolveSourceImageTopInset(previewState?.transitionSource, fallbackTopInset)
    };
  }

  resolveExitMorphSourceForOwner(
    input: BrowserTabsOverviewExitMorphSourceInput
  ): BrowserTabsOverviewSnapshotMorphSource {
    const state = this.dependencies.readState();
    const previewState = this.buildTransitionPreviewState(
      state,
      input.tabId,
      this.dependencies.previewCoordinator.getTransitionSnapshotState(input.tabId),
      input.capturedAt
    );
    const sourceRect = this.resolveTransitionSourceRect(input.fallbackWebRect, previewState?.transitionSource);
    const fallbackTopInset = this.resolveFallbackSourceImageTopInset(input.showHomePage, sourceRect);
    return {
      previewState: previewState,
      sourceRect: sourceRect,
      sourceImageTopInset: this.resolveSourceImageTopInset(previewState?.transitionSource, fallbackTopInset)
    };
  }

  private beginEntrySnapshot(
    state: BrowserTabsOverviewSnapshotPipelineState,
    input: BrowserTabsOverviewSnapshotPipelineBeginInput
  ): BrowserTabsOverviewSnapshotPipelineBeginResult {
    const size = this.resolvePixelMapSize(input.pixelMap, input.fallbackWidth, input.fallbackHeight);
    const beginInput: BrowserTabsOverviewEntrySnapshotBeginInput = {
      tabId: input.tabId,
      pixelMap: input.pixelMap,
      width: size.width,
      height: size.height,
      transitionSource: input.transitionSource
    };
    const result = this.sessionCoordinator.beginSession(state.session, beginInput);
    return {
      state: this.withSession(state, result.state),
      pixelMapToRelease: result.pixelMapToRelease,
      width: size.width,
      height: size.height,
      capturedAt: result.state.capturedAt
    };
  }

  private resolveEntrySnapshotSourceRect(
    state: BrowserTabsOverviewSnapshotPipelineState,
    tabId: string,
    fallbackWebRect: BrowserTabsOverlayRect
  ): BrowserTabsOverlayRect {
    const entryTransitionSource = state.session.transitionSource;
    const entrySourceRect = entryTransitionSource?.sourceRect;
    if (state.session.tabId === tabId && entryTransitionSource !== undefined) {
      if (entryTransitionSource.transitionFrame === 'current-web') {
        return fallbackWebRect;
      }
      if (entrySourceRect !== undefined) {
        return this.buildOverlayRect(entrySourceRect);
      }
    }
    if (!this.hasEntryPixelMap(state, tabId)) {
      return fallbackWebRect;
    }
    return fallbackWebRect;
  }

  rememberMeasuredEntryFrame(
    state: BrowserTabsOverviewSnapshotPipelineState,
    rect: BrowserTabsOverlayRect
  ): BrowserTabsOverviewSnapshotPipelineState {
    return {
      session: state.session,
      measuredEntryFrame: this.roundRect(rect)
    };
  }

  resetMeasuredEntryFrame(
    state: BrowserTabsOverviewSnapshotPipelineState
  ): BrowserTabsOverviewSnapshotPipelineState {
    if (state.measuredEntryFrame === undefined) {
      return state;
    }
    return {
      session: state.session
    };
  }

  getMeasuredEntryFrame(state: BrowserTabsOverviewSnapshotPipelineState): BrowserTabsOverlayRect | undefined {
    return state.measuredEntryFrame;
  }

  isEntryFrameMeasured(state: BrowserTabsOverviewSnapshotPipelineState): boolean {
    return state.measuredEntryFrame !== undefined;
  }

  releaseSession(tabId?: string): void {
    const state = this.dependencies.readState();
    const result = this.sessionCoordinator.releaseSession(state.session, tabId);
    const nextState: BrowserTabsOverviewSnapshotPipelineState = {
      session: result.state
    };
    this.dependencies.updateState(nextState);
    if (result.pixelMapToRelease !== undefined) {
      this.retireEntryImage(state.session.tabId, result.pixelMapToRelease);
    }
  }

  rememberPersistedPreviewState(previewState: BrowserTabPreviewState | undefined): boolean {
    return this.thumbnailCoordinator.rememberPersistedPreviewState(previewState);
  }

  private rememberDrawableSnapshotForGallery(tabId: string, pixelMap: image.PixelMap, capturedAt: number): void {
    this.memoryCardIds.add(tabId);
    BrowserTabSnapshotPixelMapCache.put(tabId, pixelMap, capturedAt);
  }

  async publishOutgoingPreview(tabId: string): Promise<void> {
    const previews = this.dependencies.previewCoordinator;
    const current = previews.getSharedSnapshotState(tabId);
    if (current === undefined) {
      return;
    }
    if ((current.sharedSnapshotImageUri?.length ?? 0) > 0) {
      this.dependencies.notifyChanged();
      return;
    }
    // Private sessions without restore consent and failed encodes have no file.
    // The gallery needs a drawable copy, not the raw component snapshot.
    const lease = previews.acquireSharedSnapshot(tabId);
    if (lease === undefined) {
      return;
    }
    try {
      const raw = lease.state.sharedSnapshotPixelMap;
      if (raw === undefined) {
        return;
      }
      const drawable = await this.copyDrawablePixelMap(raw);
      const latest = previews.getSharedSnapshotState(tabId);
      if (latest === undefined || latest.sharedSnapshotPixelMap !== raw) {
        this.dependencies.releasePixelMap(drawable);
        return;
      }
      // Encoding can finish while the memory fallback is being copied. Publishing
      // that copy now would clear the URI the gallery has just received.
      if ((latest.sharedSnapshotImageUri?.trim().length ?? 0) > 0) {
        this.dependencies.releasePixelMap(drawable);
        this.dependencies.notifyChanged();
        return;
      }
      this.rememberDrawableSnapshotForGallery(tabId, drawable, lease.state.capturedAt);
      this.thumbnailCoordinator.publishMemoryCard(tabId);
      this.dependencies.notifyChanged();
    } catch (error) {
      this.dependencies.recordFailure('tabs_memory_preview_failed', error as Error, tabId);
    } finally {
      lease.release();
    }
  }

  clearMissingTabs(retainedTabs: BrowserTabState[]): boolean {
    if (this.memoryCardIds.size > 0) {
      const live = new Set<string>(retainedTabs.filter((tab: BrowserTabState) => !tab.isHome)
        .map((tab: BrowserTabState) => tab.id));
      this.memoryCardIds.forEach((tabId: string): void => {
        if (!live.has(tabId)) {
          BrowserTabSnapshotPixelMapCache.remove(tabId);
          this.memoryCardIds.delete(tabId);
        }
      });
    }
    return this.thumbnailCoordinator.clearMissingTabs(retainedTabs);
  }

  clearTabThumbnail(tabId: string): boolean {
    this.memoryCardIds.delete(tabId);
    BrowserTabSnapshotPixelMapCache.remove(tabId);
    return this.thumbnailCoordinator.clearTab(tabId);
  }

  buildWindowSourceRect(rootViewportWidth: number, rootViewportHeight: number): BrowserTabPreviewSourceRect {
    return {
      left: 0,
      top: 0,
      width: Math.max(1, rootViewportWidth),
      height: Math.max(1, rootViewportHeight)
    };
  }

  buildEntryVisibleTabSurfaceTransitionSource(
    rootViewportWidth: number,
    rootViewportHeight: number
  ): BrowserTabPreviewTransitionSource {
    return {
      captureSource: 'visible-tab-surface',
      captureScope: 'full-surface',
      transitionFrame: 'captured-surface',
      sourceRect: this.buildWindowSourceRect(rootViewportWidth, rootViewportHeight)
    };
  }

  buildCurrentWebVisibleTabSurfaceTransitionSource(): BrowserTabPreviewTransitionSource {
    return {
      captureSource: 'visible-tab-surface',
      captureScope: 'full-surface',
      transitionFrame: 'current-web'
    };
  }

  buildWebRect(input: BrowserTabsOverviewSnapshotWebRectInput): BrowserTabsOverlayRect {
    const visualTopInset = input.showHomePage ? 0 : Math.max(0, input.visualTopInset);
    const fallbackTop = visualTopInset;
    const fallbackHeight = Math.max(1, input.rootViewportHeight - fallbackTop - Math.max(0, input.bottomInset));
    const shouldUseMeasuredWebLayer = input.hostedWebLayerMeasured &&
      input.hostedWebLayerWidth > 1 && input.hostedWebLayerHeight > 1;
    if (!shouldUseMeasuredWebLayer) {
      return {
        left: 0,
        top: fallbackTop,
        width: Math.max(1, Math.round(input.rootViewportWidth)),
        height: fallbackHeight
      };
    }
    const measuredTop = input.hostedWebLayerTop > 0 ? input.hostedWebLayerTop :
      (input.reusableGeometry?.webTop ?? fallbackTop);
    const measuredLeft = input.hostedWebLayerWidth > 1 ? Math.max(0, input.hostedWebLayerLeft) :
      (input.reusableGeometry?.webLeft ?? 0);
    const measuredWidth = input.hostedWebLayerWidth > 1 ? input.hostedWebLayerWidth :
      (input.reusableGeometry?.webWidth ?? input.rootViewportWidth);
    const measuredHeight = input.hostedWebLayerHeight > 1 ? input.hostedWebLayerHeight :
      (input.reusableGeometry?.webHeight ?? fallbackHeight);
    const sourceTop = Math.max(0, Math.round(measuredTop));
    return {
      left: measuredLeft,
      top: sourceTop,
      width: Math.max(1, Math.min(measuredWidth, input.rootViewportWidth - measuredLeft)),
      height: Math.max(1, Math.min(measuredHeight, input.rootViewportHeight - sourceTop))
    };
  }

  async captureEntryPixelMapBeforeOpen(
    input: BrowserTabsOverviewSnapshotPipelineEntryCaptureInput
  ): Promise<boolean> {
    const tabId = input.tab.id;
    if (tabId.trim().length <= 0 || !input.shouldKeepPixelMap()) {
      return false;
    }
    try {
      const pixelMap = await this.captureVisibleComponentPixelMap(
        input.uiContext, input.componentSnapshotId, input.componentSnapshotScale);
      if (!input.shouldKeepPixelMap()) {
        this.dependencies.releasePixelMap(pixelMap);
        return false;
      }
      await this.handleCapturedEntryPixelMap(input, pixelMap, input.transitionSource);
      return this.hasEntryPixelMap(this.dependencies.readState(), tabId);
    } catch (error) {
      this.dependencies.recordFailure('tabs_entry_snapshot_capture_failed', error as Error, tabId);
      return false;
    }
  }

  async captureAndAdoptExternalTransitionSnapshot(
    input: BrowserTabsOverviewSnapshotPipelineExternalCaptureInput
  ): Promise<boolean> {
    const tabId = input.tab.id;
    if (tabId.trim().length <= 0 || input.tab.isHome || !input.shouldKeepPixelMap()) {
      return false;
    }
    this.nextExternalCaptureGeneration += 1;
    const generation = this.nextExternalCaptureGeneration;
    this.externalCaptureGenerations.set(tabId, generation);
    let pixelMap: image.PixelMap | undefined = undefined;
    let drawable: image.PixelMap | undefined = undefined;
    try {
      // Issued synchronously at gesture entry, before translation changes the composition.
      pixelMap = await this.captureVisibleComponentPixelMap(
        input.uiContext, input.componentSnapshotId, input.componentSnapshotScale);
      if (!input.shouldKeepPixelMap() || this.externalCaptureGenerations.get(tabId) !== generation) {
        return false;
      }
      drawable = await this.copyDrawablePixelMap(pixelMap);
      if (!input.shouldKeepPixelMap() || this.externalCaptureGenerations.get(tabId) !== generation) {
        return false;
      }
      const adopted = drawable;
      drawable = undefined;
      if (!this.dependencies.previewCoordinator.adoptExternalTransitionSnapshot(
        input.tab,
        adopted,
        input.transitionSource,
        (): void => {
          if (this.dependencies.previewCoordinator.hasDistinctSharedSnapshot(tabId)) {
            this.dependencies.notifyChanged();
          }
        }
      )) {
        return false;
      }
      const state = this.dependencies.previewCoordinator.getTransitionSnapshotState(tabId);
      this.rememberDrawableSnapshotForGallery(tabId, adopted, state?.capturedAt ?? Date.now());
      this.dependencies.notifyChanged();
      return state !== undefined;
    } catch (error) {
      this.dependencies.recordFailure('tabs_external_snapshot_capture_failed', error as Error, tabId);
      return false;
    } finally {
      if (this.externalCaptureGenerations.get(tabId) === generation) {
        this.externalCaptureGenerations.delete(tabId);
      }
      if (pixelMap !== undefined) {
        this.dependencies.releasePixelMap(pixelMap);
      }
      if (drawable !== undefined) {
        this.dependencies.releasePixelMap(drawable);
      }
    }
  }

  private captureVisibleComponentPixelMap(uiContext: UIContext, componentId: string,
    scale: number): Promise<image.PixelMap> {
    // The tab button and horizontal swipe use the same already-drawn frame. This never asks
    // ArkWeb to re-layout a document, and callers do not wait for disk persistence.
    return uiContext.getComponentSnapshot().get(componentId, { scale: scale, waitUntilRenderFinished: false });
  }

  private resolveTransitionSourceRect(
    componentRect: BrowserTabsOverlayRect,
    transitionSource?: BrowserTabPreviewTransitionSource
  ): BrowserTabsOverlayRect {
    const rememberedRect = transitionSource?.sourceRect;
    if (transitionSource?.transitionFrame !== 'captured-surface') {
      return componentRect;
    }
    if (rememberedRect !== undefined && rememberedRect.width > 0 && rememberedRect.height > 0) {
      return this.buildOverlayRect(rememberedRect);
    }
    return componentRect;
  }

  private resolveFallbackSourceImageTopInset(showHomePage: boolean, sourceRect: BrowserTabsOverlayRect): number {
    if (showHomePage) {
      return 0;
    }
    return Math.max(0, Math.round(sourceRect.top));
  }

  private resolveSourceImageTopInset(
    transitionSource: BrowserTabPreviewTransitionSource | undefined,
    componentTopInset: number
  ): number {
    const topInset = Math.max(0, Math.round(componentTopInset));
    if (topInset <= 0 || transitionSource?.captureScope !== 'full-surface') {
      return 0;
    }
    return -topInset;
  }

  private installEntrySnapshot(input: BrowserTabsOverviewSnapshotPipelineBeginInput): void {
    const previous = this.dependencies.readState();
    const beginResult = this.beginEntrySnapshot(previous, {
      tabId: input.tabId,
      pixelMap: input.pixelMap,
      fallbackWidth: input.fallbackWidth,
      fallbackHeight: input.fallbackHeight,
      transitionSource: input.transitionSource
    });
    this.dependencies.updateState(beginResult.state);
    if (beginResult.pixelMapToRelease !== undefined) {
      this.retireEntryImage(previous.session.tabId, beginResult.pixelMapToRelease);
    }
    this.dependencies.notifyChanged();
  }

  private async handleCapturedEntryPixelMap(
    input: BrowserTabsOverviewSnapshotPipelineEntryCaptureInput,
    pixelMap: image.PixelMap,
    transitionSource: BrowserTabPreviewTransitionSource
  ): Promise<void> {
    const tabId = input.tab.id;
    if (!input.shouldKeepPixelMap()) {
      this.dependencies.releasePixelMap(pixelMap);
      return;
    }
    this.installEntrySnapshot({
      tabId: tabId,
      pixelMap: pixelMap,
      fallbackWidth: input.fallbackWidth,
      fallbackHeight: input.fallbackHeight,
      transitionSource: transitionSource
    });
    // The page on screen is what shrinks. The card draws a cache copy of this frame, the same
    // split as PixelMapCache: the raw component snapshot is not the image the card paints.
    void this.publishDrawableSnapshotCopy(tabId, pixelMap);
    // The tab-manager button is the fast path: the on-screen snapshot is already
    // in hand, so the overview opens now and the file write finishes afterwards.
    void this.persistEntrySnapshotForGallery(input, pixelMap, transitionSource);
    this.dependencies.onCapturedEntryReady(tabId, input.generation);
  }

  private async publishDrawableSnapshotCopy(tabId: string, pixelMap: image.PixelMap): Promise<void> {
    if (!this.entryReaders.retain(pixelMap)) {
      return;
    }
    try {
      const capturedAt = this.dependencies.readState().session.capturedAt;
      const copy = await this.copyDrawablePixelMap(pixelMap);
      const state = this.dependencies.readState();
      if (state.session.tabId !== tabId || state.session.pixelMap !== pixelMap ||
        state.session.capturedAt !== capturedAt) {
        this.dependencies.releasePixelMap(copy);
        return;
      }
      this.rememberDrawableSnapshotForGallery(tabId, copy, capturedAt);
      this.dependencies.updateState({
        session: {
          tabId: state.session.tabId,
          pixelMap: copy,
          width: state.session.width,
          height: state.session.height,
          capturedAt: state.session.capturedAt,
          transitionSource: state.session.transitionSource
        },
        measuredEntryFrame: state.measuredEntryFrame
      });
      this.retireEntryImage(tabId, pixelMap);
      this.dependencies.notifyChanged();
    } catch (_error) {
      return;
    } finally {
      await this.entryReaders.releaseLease(pixelMap);
    }
  }

  private async copyDrawablePixelMap(pixelMap: image.PixelMap): Promise<image.PixelMap> {
    const info = pixelMap.getImageInfoSync();
    const width = Math.max(1, Math.floor(info.size.width));
    const height = Math.max(1, Math.floor(info.size.height));
    const buffer = new ArrayBuffer(pixelMap.getPixelBytesNumber());
    await pixelMap.readPixelsToBuffer(buffer);
    return image.createPixelMap(buffer, {
      size: { width: width, height: height },
      srcPixelFormat: info.pixelFormat,
      pixelFormat: image.PixelMapFormat.RGBA_8888
    });
  }

  private async persistEntrySnapshotForGallery(
    input: BrowserTabsOverviewSnapshotPipelineEntryCaptureInput,
    pixelMap: image.PixelMap,
    transitionSource: BrowserTabPreviewTransitionSource
  ): Promise<void> {
    if (!this.entryReaders.retain(pixelMap)) {
      return;
    }
    try {
      const persisted = await this.dependencies.previewCoordinator.persistImmediateSharedSnapshot(
        input.tab,
        pixelMap,
        transitionSource
      );
      const previewState = this.dependencies.previewCoordinator.getPreviewState(input.tab.id);
      if (persisted) {
        if (this.dependencies.readState().session.tabId !== input.tab.id) {
          this.retirePersistedDrawable(previewState);
        }
        if (this.rememberPersistedPreviewState(previewState)) {
          this.dependencies.notifyChanged();
        }
      }
    } catch (error) {
      this.dependencies.recordFailure('tabs_entry_snapshot_persist_failed', error as Error, input.tab.id);
    } finally {
      await this.entryReaders.releaseLease(pixelMap);
    }
  }

  private retireEntryImage(tabId: string, pixelMap: image.PixelMap): void {
    if (BrowserTabSnapshotPixelMapCache.wasPublished(pixelMap)) {
      this.retirePersistedDrawable(this.dependencies.previewCoordinator.getPreviewState(tabId));
      return;
    }
    // Both the drawable copy and the encoder read the raw snapshot asynchronously.
    // A replacement or a quick close may retire the session before either finishes.
    void this.entryReaders.requestRelease(pixelMap, (): Promise<void> => {
      this.dependencies.releasePixelMap(pixelMap);
      return Promise.resolve();
    });
  }

  private retirePersistedDrawable(previewState: BrowserTabPreviewState | undefined): void {
    if (previewState !== undefined && (previewState.sharedSnapshotImageUri?.trim().length ?? 0) > 0) {
      BrowserTabSnapshotPixelMapCache.removePersisted(previewState.tabId,
        previewState.transitionCapturedAt ?? previewState.capturedAt);
    }
  }

  private withSession(
    state: BrowserTabsOverviewSnapshotPipelineState,
    session: BrowserTabsOverviewEntrySnapshotSessionState
  ): BrowserTabsOverviewSnapshotPipelineState {
    return {
      session: session,
      measuredEntryFrame: state.measuredEntryFrame
    };
  }

  private resolvePixelMapSize(
    pixelMap: image.PixelMap,
    fallbackWidth: number,
    fallbackHeight: number
  ): BrowserTabsOverlayRect {
    let width = Math.max(1, Math.round(fallbackWidth));
    let height = Math.max(1, Math.round(fallbackHeight));
    try {
      const imageInfo = pixelMap.getImageInfoSync();
      width = Math.max(1, Math.floor(imageInfo.size.width));
      height = Math.max(1, Math.floor(imageInfo.size.height));
    } catch (_error) {
    }
    return {
      left: 0,
      top: 0,
      width: width,
      height: height
    };
  }

  private roundRect(rect: BrowserTabsOverlayRect): BrowserTabsOverlayRect {
    return {
      left: Math.round(rect.left),
      top: Math.round(rect.top),
      width: Math.max(1, Math.round(rect.width)),
      height: Math.max(1, Math.round(rect.height))
    };
  }

  private buildOverlayRect(rect: BrowserTabPreviewSourceRect): BrowserTabsOverlayRect {
    return {
      left: Math.round(rect.left),
      top: Math.round(rect.top),
      width: Math.max(1, Math.round(rect.width)),
      height: Math.max(1, Math.round(rect.height))
    };
  }

}
