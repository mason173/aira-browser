import { componentSnapshot, UIContext } from '@kit.ArkUI';
import { image } from '@kit.ImageKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

export interface BrowserWebTopSafeAreaColorSampleRequest {
  uiContext: UIContext;
  componentSnapshotId: string;
  systemTopInsetPx: number;
  contentGapPx: number;
  canRetry?: () => boolean;
}

export interface BrowserWebTopSafeAreaColorSampleResult {
  color: string;
  reason: string;
  sampleWidth: number;
  sampleHeight: number;
  dominantRatio: number;
  confidence: number;
}

interface BrowserWebTopSafeAreaBucket {
  red: number;
  green: number;
  blue: number;
  count: number;
  luminanceTotal: number;
}

const LOG_DOMAIN: number = 0x0000;
const LOG_TAG: string = 'WebTopSafeColor';
const SNAPSHOT_SCALE: number = 0.18;
const SAMPLE_WIDTH: number = 48;
const SAMPLE_MIN_HEIGHT: number = 10;
const SAMPLE_MAX_HEIGHT: number = 28;
const SAMPLE_DEFAULT_HEIGHT: number = 18;
const MIN_VISIBLE_PIXEL_COUNT: number = 24;
const MIN_DOMINANT_RATIO: number = 0.34;
const MIN_CONFIDENCE: number = 0.42;
const BUCKET_SIZE: number = 24;
const BUCKET_CHANNEL_COUNT: number = Math.ceil(256 / BUCKET_SIZE);

export class BrowserWebTopSafeAreaColorSampler {
  async sample(request: BrowserWebTopSafeAreaColorSampleRequest): Promise<BrowserWebTopSafeAreaColorSampleResult> {
    try {
      const snapshotId = request.componentSnapshotId.trim();
      if (snapshotId.length <= 0) {
        return this.emptyResult('missing_snapshot_id');
      }
      const rows = this.resolveSampleHeight(request);
      const region = this.resolveTopRegion(request.uiContext, snapshotId, rows);
      if (region !== undefined) {
        try {
          const result = await this.sampleSource(request.uiContext, snapshotId, rows, region);
          // A transparent strip may be missing the Web surface. A mixed-color
          // strip with adequate coverage is a valid result, even at low confidence.
          if (result.reason !== 'too_few_pixels' || result.sampleWidth * result.sampleHeight < MIN_VISIBLE_PIXEL_COUNT) {
            return result;
          }
        } catch (_error) {
          // Unsupported region or changed geometry. Try the original full source once.
        }
        // The tab may have navigated or started scrolling during readback.
        if (request.canRetry !== undefined && !request.canRetry()) {
          return this.emptyResult('sample_cancelled');
        }
      }
      return await this.sampleSource(request.uiContext, snapshotId, rows);
    } catch (error) {
      hilog.warn(LOG_DOMAIN, LOG_TAG, 'top safe area color sample failed %{public}s', JSON.stringify(error));
      return this.emptyResult('sample_failed');
    }
  }

  private resolveTopRegion(
    uiContext: UIContext,
    snapshotId: string,
    rows: number
  ): componentSnapshot.SnapshotRegion | undefined {
    try {
      const size = uiContext.getComponentUtils().getRectangleById(snapshotId).size;
      // The old crop measures rows *after* scaling. Region bounds use source
      // pixels. Keep one extra scaled row for rounding and cut it off below.
      const bottom = Math.ceil((rows + 1) / SNAPSHOT_SCALE);
      if (!Number.isInteger(size.width) || size.width * SNAPSHOT_SCALE < 1 ||
        !Number.isFinite(size.height) || !Number.isFinite(bottom) || bottom >= size.height) {
        return undefined;
      }
      return { left: 0, top: 0, right: size.width, bottom: bottom };
    } catch (_error) {
      return undefined;
    }
  }

  private matchesScaledSize(actual: number, original: number): boolean {
    const scaled = original * SNAPSHOT_SCALE;
    return actual === Math.floor(scaled) || actual === Math.ceil(scaled);
  }

  private async sampleSource(
    uiContext: UIContext,
    snapshotId: string,
    rows: number,
    region?: componentSnapshot.SnapshotRegion
  ): Promise<BrowserWebTopSafeAreaColorSampleResult> {
    let snapshot: image.PixelMap | undefined = undefined;
    let sample: image.PixelMap | undefined = undefined;
    try {
      const options: componentSnapshot.SnapshotOptions = {
        scale: SNAPSHOT_SCALE,
        waitUntilRenderFinished: false
      };
      if (region !== undefined) {
        options.region = region;
      }
      snapshot = await uiContext.getComponentSnapshot().get(snapshotId, options);
      const imageInfo = snapshot.getImageInfoSync();
      if (region !== undefined) {
        const size = uiContext.getComponentUtils().getRectangleById(snapshotId).size;
        if (size.width !== region.right || !Number.isFinite(size.height) || size.height < region.bottom ||
          !this.matchesScaledSize(imageInfo.size.width, region.right) || imageInfo.size.height < rows ||
          (!this.matchesScaledSize(imageInfo.size.height, region.bottom) &&
            !this.matchesScaledSize(imageInfo.size.height, size.height))) {
          throw new Error('Unexpected top strip dimensions');
        }
      }
      const width = Math.max(1, Math.floor(imageInfo.size.width));
      const height = Math.max(1, Math.floor(imageInfo.size.height));
      const targetWidth = Math.min(SAMPLE_WIDTH, width);
      const targetHeight = Math.min(rows, height);
      sample = await snapshot.createCroppedAndScaledPixelMap({
        x: 0,
        y: 0,
        size: {
          width: width,
          height: targetHeight
        }
      }, targetWidth / width, 1, image.AntiAliasingLevel.LOW);
      const buffer = new ArrayBuffer(sample.getPixelBytesNumber());
      await sample.readPixelsToBuffer(buffer);
      return this.resolveColorFromBuffer(buffer, targetWidth, targetHeight);
    } finally {
      if (sample !== undefined && sample !== snapshot) {
        await sample.release().catch((_error: Error) => {});
      }
      if (snapshot !== undefined) {
        await snapshot.release().catch((_error: Error) => {});
      }
    }
  }

  private resolveSampleHeight(request: BrowserWebTopSafeAreaColorSampleRequest): number {
    const requestedHeight = Math.max(0, Math.ceil(request.systemTopInsetPx + request.contentGapPx));
    if (requestedHeight <= 0) {
      return SAMPLE_DEFAULT_HEIGHT;
    }
    return Math.max(SAMPLE_MIN_HEIGHT, Math.min(SAMPLE_MAX_HEIGHT, requestedHeight));
  }

  private resolveColorFromBuffer(
    buffer: ArrayBuffer,
    sampleWidth: number,
    sampleHeight: number
  ): BrowserWebTopSafeAreaColorSampleResult {
    const pixels = new Uint8Array(buffer);
    const buckets = new Map<number, BrowserWebTopSafeAreaBucket>();
    let visiblePixelCount = 0;
    for (let index = 0; index + 3 < pixels.length; index += 4) {
      const alpha = pixels[index + 3] / 255;
      if (alpha < 0.92) {
        continue;
      }
      const red = pixels[index];
      const green = pixels[index + 1];
      const blue = pixels[index + 2];
      const key = this.buildBucketKey(red, green, blue);
      let bucket = buckets.get(key);
      if (bucket === undefined) {
        bucket = { red: 0, green: 0, blue: 0, count: 0, luminanceTotal: 0 };
        buckets.set(key, bucket);
      }
      bucket.red += red;
      bucket.green += green;
      bucket.blue += blue;
      bucket.count += 1;
      bucket.luminanceTotal += this.resolveLuminance(red, green, blue);
      visiblePixelCount += 1;
    }
    if (visiblePixelCount < MIN_VISIBLE_PIXEL_COUNT) {
      return this.emptyResult('too_few_pixels', sampleWidth, sampleHeight);
    }
    const dominantBucket = this.resolveDominantBucket(buckets);
    if (dominantBucket === undefined) {
      return this.emptyResult('no_dominant_color', sampleWidth, sampleHeight);
    }
    const dominantRatio = dominantBucket.count / visiblePixelCount;
    const confidence = this.resolveConfidence(dominantBucket, dominantRatio);
    if (dominantRatio < MIN_DOMINANT_RATIO || confidence < MIN_CONFIDENCE) {
      return {
        color: '',
        reason: 'low_confidence',
        sampleWidth: sampleWidth,
        sampleHeight: sampleHeight,
        dominantRatio: dominantRatio,
        confidence: confidence
      };
    }
    return {
      color: this.toHexColor(
        Math.round(dominantBucket.red / dominantBucket.count),
        Math.round(dominantBucket.green / dominantBucket.count),
        Math.round(dominantBucket.blue / dominantBucket.count)
      ),
      reason: 'sampled',
      sampleWidth: sampleWidth,
      sampleHeight: sampleHeight,
      dominantRatio: dominantRatio,
      confidence: confidence
    };
  }

  private resolveDominantBucket(
    buckets: Map<number, BrowserWebTopSafeAreaBucket>
  ): BrowserWebTopSafeAreaBucket | undefined {
    let bestBucket: BrowserWebTopSafeAreaBucket | undefined = undefined;
    // Map preserves the first-seen tie break used by the old string keys.
    buckets.forEach((bucket: BrowserWebTopSafeAreaBucket) => {
      if (bestBucket === undefined || bucket.count > bestBucket.count) {
        bestBucket = bucket;
      }
    });
    return bestBucket;
  }

  private resolveConfidence(bucket: BrowserWebTopSafeAreaBucket, dominantRatio: number): number {
    const averageLuminance = bucket.luminanceTotal / Math.max(1, bucket.count);
    const edgeLuminancePenalty = averageLuminance < 0.03 || averageLuminance > 0.98 ? 0.08 : 0;
    return Math.max(0, Math.min(1, dominantRatio - edgeLuminancePenalty));
  }

  private buildBucketKey(red: number, green: number, blue: number): number {
    const redGreen = Math.floor(red / BUCKET_SIZE) * BUCKET_CHANNEL_COUNT + Math.floor(green / BUCKET_SIZE);
    return redGreen * BUCKET_CHANNEL_COUNT + Math.floor(blue / BUCKET_SIZE);
  }

  private resolveLuminance(red: number, green: number, blue: number): number {
    return (0.2126 * red + 0.7152 * green + 0.0722 * blue) / 255;
  }

  private toHexColor(red: number, green: number, blue: number): string {
    return `#${this.toHexChannel(red)}${this.toHexChannel(green)}${this.toHexChannel(blue)}`.toUpperCase();
  }

  private toHexChannel(value: number): string {
    return Math.max(0, Math.min(255, value)).toString(16).padStart(2, '0');
  }

  private emptyResult(
    reason: string,
    sampleWidth: number = 0,
    sampleHeight: number = 0
  ): BrowserWebTopSafeAreaColorSampleResult {
    return {
      color: '',
      reason: reason,
      sampleWidth: sampleWidth,
      sampleHeight: sampleHeight,
      dominantRatio: 0,
      confidence: 0
    };
  }
}
