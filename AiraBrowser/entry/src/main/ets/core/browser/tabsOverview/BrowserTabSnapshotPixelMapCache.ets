import { image } from '@kit.ImageKit';

interface BrowserTabDrawableSnapshot {
  pixelMap: image.PixelMap;
  capturedAt: number;
  generation: number;
}

/**
 * The gallery and morph read the drawable copy directly. An Image may still hold it
 * after a cache replacement, so retiring a published drawable drops the strong
 * reference and lets the last reader determine its lifetime.
 */
const snapshots: Map<string, BrowserTabDrawableSnapshot> = new Map();
const publishedDrawables: WeakSet<image.PixelMap> = new WeakSet();

export class BrowserTabSnapshotPixelMapCache {
  static put(tabId: string, pixelMap: image.PixelMap, capturedAt: number = Date.now()): void {
    const key = tabId.trim();
    if (key.length === 0) {
      return;
    }
    publishedDrawables.add(pixelMap);
    snapshots.set(key, {
      pixelMap: pixelMap,
      capturedAt: capturedAt,
      generation: (snapshots.get(key)?.generation ?? 0) + 1
    });
  }

  static get(tabId: string): image.PixelMap | undefined {
    return snapshots.get(tabId.trim())?.pixelMap;
  }

  static generation(tabId: string): number {
    return snapshots.get(tabId.trim())?.generation ?? 0;
  }

  static wasPublished(pixelMap: image.PixelMap): boolean {
    return publishedDrawables.has(pixelMap);
  }

  static removePersisted(tabId: string, capturedAt: number): void {
    const key = tabId.trim();
    const snapshot = snapshots.get(key);
    if (snapshot !== undefined && snapshot.capturedAt <= capturedAt) {
      snapshots.delete(key);
    }
  }

  static remove(tabId: string, expected?: image.PixelMap): void {
    const key = tabId.trim();
    if (expected === undefined || snapshots.get(key)?.pixelMap === expected) {
      snapshots.delete(key);
    }
  }

  static clear(): void {
    snapshots.clear();
  }
}
