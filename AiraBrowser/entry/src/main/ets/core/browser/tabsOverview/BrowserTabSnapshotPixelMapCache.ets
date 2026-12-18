import { image } from '@kit.ImageKit';

/**
 * The drawable copy of a tab's component snapshot.
 *
 * Huawei keeps this in PixelMapCache and the card's image reads it back with
 * getPixelMapCache. The object returned by component snapshot itself is not what
 * Image paints.
 */
const pixelMapsByTabId: Map<string, image.PixelMap> = new Map();
const generationByTabId: Map<string, number> = new Map();

export class BrowserTabSnapshotPixelMapCache {
  static put(tabId: string, pixelMap: image.PixelMap): void {
    const key = tabId.trim();
    if (key.length === 0) {
      return;
    }
    pixelMapsByTabId.set(key, pixelMap);
    generationByTabId.set(key, (generationByTabId.get(key) ?? 0) + 1);
  }

  static get(tabId: string): image.PixelMap | undefined {
    return pixelMapsByTabId.get(tabId.trim());
  }

  static generation(tabId: string): number {
    return generationByTabId.get(tabId.trim()) ?? 0;
  }

  static remove(tabId: string): void {
    const key = tabId.trim();
    pixelMapsByTabId.delete(key);
    generationByTabId.delete(key);
  }

  static clear(): void {
    pixelMapsByTabId.clear();
    generationByTabId.clear();
  }
}
