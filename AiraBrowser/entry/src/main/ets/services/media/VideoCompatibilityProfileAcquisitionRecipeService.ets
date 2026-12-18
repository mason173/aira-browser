import { MEDIA_DOCUMENT_POLICY_SCRIPT } from '../../features/mediaDiscovery/MediaDocumentPolicyScript';

import { webview } from '@kit.ArkWeb';
import urlUtils from '@ohos.url';
import { BrowserSessionPrivacyMode } from '../../common/models/BrowserModels';
import { MediaEvidenceScope } from '../../features/mediaDiscovery/MediaEvidenceGraphModels';
import { MediaVideoDeepProbeResult } from '../../features/mediaDiscovery/MediaVideoDeepProbeScript';
import { YoutubeUrlMatcher } from '../../features/youtubeTakeover/YoutubeUrlMatcher';
import {
  YoutubeFormat,
  YoutubePlaybackPlan
} from '../../features/youtubeTakeover/YoutubeModels';
import { YoutubeFormatSelection } from '../../features/youtubeTakeover/YoutubeFormatSelector';
import { YoutubeExtractorService } from '../youtube/YoutubeExtractorService';
import {
  VIDEO_COMPATIBILITY_XLPLAYER_LINES_SCRIPT
} from './VideoCompatibilityProfileXlPlayerLinesRecipeScript';

export type VideoCompatibilityAcquisitionResourceFamily = 'video' | 'audio';
export type VideoCompatibilityAcquisitionResourceKind = 'dash' | 'progressive';
export type VideoCompatibilityAcquisitionResourceProvenance = 'profile_acquisition';
export type VideoCompatibilityReplacedGenericDeepProbeStrategyId = 'vendor_adapters';

/**
 * A site-neutral resource fact emitted by an Acquisition Recipe. It is deliberately not a MediaSignal or
 * MediaCandidate: callers cannot use it to create Session, route, eligibility, or candidate authority.
 */
export interface VideoCompatibilityAcquisitionResource {
  url: string;
  family: VideoCompatibilityAcquisitionResourceFamily;
  kind: VideoCompatibilityAcquisitionResourceKind;
  mimeType: string;
  codecs?: string;
  bandwidth?: number;
  contentLength?: number;
  fps?: number;
  audioSampleRate?: number;
  audioChannels?: number;
  initializationRange?: string;
  indexRange?: string;
  width?: number;
  height?: number;
  durationMs?: number;
  provenance: VideoCompatibilityAcquisitionResourceProvenance;
  profileAttribution: string;
  observedAt: number;
}

/**
 * Ephemeral access facts emitted by a compiled Recipe. They are applied to the current MediaSignal only;
 * the Profile Catalog, diagnostics, and persisted data never receive headers, cookies, or credentials.
 */
export interface VideoCompatibilityAcquisitionAccessContext {
  pageUrl: string;
  referer?: string;
  userAgent?: string;
  originUrl?: string;
}

export interface VideoCompatibilityAcquisitionReport {
  resources: VideoCompatibilityAcquisitionResource[];
  accessContext?: VideoCompatibilityAcquisitionAccessContext;
}

export interface VideoCompatibilityAcquisitionShadowComparison {
  recipeResourceCount: number;
  legacyResourceCount: number;
  recipeVideoCount: number;
  legacyVideoCount: number;
  recipeAudioCount: number;
  legacyAudioCount: number;
  trackFactsMatch: boolean;
  resourceIdentityMatch: boolean;
}

export interface VideoCompatibilityProfileAcquisitionCapability {
  acquire(
    controller: webview.WebviewController | undefined,
    pageUrl: string,
    observedAt: number,
    privacyMode?: BrowserSessionPrivacyMode
  ): Promise<VideoCompatibilityAcquisitionReport | undefined>;
  getReplacedGenericDeepProbeStrategyIds(): VideoCompatibilityReplacedGenericDeepProbeStrategyId[];
}

export class VideoCompatibilityProfileAcquisitionLease {
  private readonly scope: MediaEvidenceScope;
  private readonly pageUrl: string;
  private readonly profileAttribution: string;

  constructor(scope: MediaEvidenceScope, pageUrl: string, profileAttribution: string) {
    this.scope = {
      tabId: scope.tabId,
      generationId: scope.generationId,
      routeEpochId: scope.routeEpochId
    };
    this.pageUrl = pageUrl;
    this.profileAttribution = profileAttribution;
  }

  isCurrent(scope: MediaEvidenceScope, pageUrl: string, profileAttribution: string): boolean {
    return this.scope.tabId === scope.tabId &&
      this.scope.generationId === scope.generationId &&
      this.scope.routeEpochId === scope.routeEpochId &&
      this.pageUrl === pageUrl &&
      this.profileAttribution === profileAttribution;
  }
}

interface VideoCompatibilityBilibiliAcquisitionRawResource {
  url?: string;
  family?: string;
  kind?: string;
  mimeType?: string;
  codecs?: string;
  bandwidth?: number;
  initializationRange?: string;
  indexRange?: string;
  width?: number;
  height?: number;
  durationMs?: number;
}

interface VideoCompatibilityBilibiliAcquisitionRawPayload {
  ok?: boolean;
  origin?: string;
  resources?: VideoCompatibilityBilibiliAcquisitionRawResource[];
}

const MAX_ACQUISITION_RESOURCE_COUNT: number = 16;
const MAX_RESOURCE_URL_LENGTH: number = 4096;
const MAX_MIME_TYPE_LENGTH: number = 128;
const MAX_CODEC_LENGTH: number = 256;
const MAX_RANGE_LENGTH: number = 64;
const MAX_BANDWIDTH: number = 500000000;
const MAX_CONTENT_LENGTH: number = 9007199254740991;
const MAX_DIMENSION: number = 16384;
const MAX_DURATION_MS: number = 172800000;
const MAX_RAW_PAYLOAD_LENGTH: number = 131072;

/**
 * The compiled Bilibili play-info Acquisition Recipe. The injected script is App-authored, has a closed
 * read-only input set, and returns only bounded resource facts. It never receives Profile content or identity.
 */
export class VideoCompatibilityBilibiliAcquisitionRecipeService {
  async probe(
    controller: webview.WebviewController | undefined,
    pageUrl: string,
    profileAttribution: string,
    observedAt: number = Date.now()
  ): Promise<VideoCompatibilityAcquisitionReport | undefined> {
    if (controller === undefined || profileAttribution.trim().length <= 0) {
      return undefined;
    }
    try {
      const raw = await controller.runJavaScript(this.buildScript());
      if (raw === null || raw === undefined || raw.length <= 0 || raw.length > MAX_RAW_PAYLOAD_LENGTH) {
        return undefined;
      }
      return this.normalizePayload(
        this.unwrapJsonString(raw),
        pageUrl,
        profileAttribution,
        observedAt
      );
    } catch (_error) {
      return undefined;
    }
  }

  /**
   * This fixture seam normalizes the bounded payload shape that the compiled page script returns. It accepts
   * no page objects and has no side effects, which keeps parity fixtures outside an ArkWeb runtime.
   */
  normalizePayload(
    raw: string,
    pageUrl: string,
    profileAttribution: string,
    observedAt: number
  ): VideoCompatibilityAcquisitionReport | undefined {
    if (raw.length <= 0 || raw.length > MAX_RAW_PAYLOAD_LENGTH) {
      return undefined;
    }
    const expectedOrigin = this.resolveOrigin(pageUrl);
    const attribution = profileAttribution.trim();
    if (expectedOrigin.length <= 0 || attribution.length <= 0 || attribution.length > 96) {
      return undefined;
    }
    const payload = this.parsePayload(raw);
    if (payload === undefined || payload.ok !== true || payload.origin !== expectedOrigin ||
      payload.resources === undefined || payload.resources.length > MAX_ACQUISITION_RESOURCE_COUNT) {
      return undefined;
    }
    const normalizedObservedAt = this.normalizeObservedAt(observedAt);
    const resources: VideoCompatibilityAcquisitionResource[] = [];
    for (let index: number = 0; index < payload.resources.length; index += 1) {
      const resource = this.normalizeResource(payload.resources[index], attribution, normalizedObservedAt);
      if (resource === undefined || this.containsResourceIdentity(resources, resource)) {
        continue;
      }
      resources.push(resource);
    }
    return { resources: resources };
  }

  /**
   * Compares only sanitized aggregate and equality facts with a frozen migration fixture representing the
   * previous Bilibili extraction shape. It returns no resource URL or other private browsing data.
   */
  compareWithLegacyBilibiliDeepProbe(
    recipeReport: VideoCompatibilityAcquisitionReport,
    legacyBilibiliResults: MediaVideoDeepProbeResult[]
  ): VideoCompatibilityAcquisitionShadowComparison {
    const recipeResources = recipeReport.resources.slice();
    const legacyResources = this.normalizeLegacyBilibiliResults(legacyBilibiliResults);
    const recipeVideoCount = this.countFamily(recipeResources, 'video');
    const legacyVideoCount = this.countFamily(legacyResources, 'video');
    const recipeAudioCount = this.countFamily(recipeResources, 'audio');
    const legacyAudioCount = this.countFamily(legacyResources, 'audio');
    return {
      recipeResourceCount: recipeResources.length,
      legacyResourceCount: legacyResources.length,
      recipeVideoCount: recipeVideoCount,
      legacyVideoCount: legacyVideoCount,
      recipeAudioCount: recipeAudioCount,
      legacyAudioCount: legacyAudioCount,
      trackFactsMatch: this.haveEquivalentResources(recipeResources, legacyResources, false),
      resourceIdentityMatch: this.haveEquivalentResources(recipeResources, legacyResources, true)
    };
  }

  private buildScript(): string {
    return [
      '(function(){',
      'try {',
      MEDIA_DOCUMENT_POLICY_SCRIPT,
      'if (isSignInDocument()) return JSON.stringify({ok: false, origin: "", resources: []});',
      'var output = [];',
      'var parseBudget = 262144;',
      'function read(object, name) {',
      '  var field = object && Object.getOwnPropertyDescriptor(object, name);',
      '  return field && field.value;',
      '}',
      'function isHttpUrl(value) { return /^https?:\\/\\//i.test(String(value || "").trim()); }',
      'function boundedText(value, maximum) {',
      '  if (typeof value !== "string" || value.length > maximum) return "";',
      '  var text = value.trim();',
      '  return text.length > 0 && text.length <= maximum ? text : "";',
      '}',
      'function boundedInteger(value, minimum, maximum) {',
      '  if (typeof value !== "number" || !isFinite(value)) return undefined;',
      '  var integer = Math.floor(value);',
      '  return integer >= minimum && integer <= maximum ? integer : undefined;',
      '}',
      'function boundedRange(value) {',
      '  var text = boundedText(value, 64);',
      '  return /^\\d+-\\d+$/.test(text) ? text : undefined;',
      '}',
      'function firstString(item, names) {',
      '  if (!item) return "";',
      '  for (var i = 0; i < names.length; i++) {',
      '    var value = read(item, names[i]);',
      '    if (typeof value === "string" && value.length > 0) return value;',
      '  }',
      '  return "";',
      '}',
      'function firstMediaUrl(item) {',
      '  var direct = firstString(item, ["baseUrl", "base_url", "url"]);',
      '  if (direct) return boundedText(direct, 4096);',
      '  if (!item) return "";',
      '  var backup = read(item, "backupUrl") || read(item, "backup_url") || read(item, "backup_url_list");',
      '  if (!Array.isArray(backup)) return "";',
      '  for (var i = 0; i < backup.length && i < 8; i++) {',
      '    var url = boundedText(read(backup, i), 4096);',
      '    if (url) return url;',
      '  }',
      '  return "";',
      '}',
      'function numberValue(item, name) {',
      '  var value = read(item, name);',
      '  return typeof value === "number" && isFinite(value) ? value : 0;',
      '}',
      'function segmentRange(item, name) {',
      '  var base = read(item, "SegmentBase") || read(item, "segmentBase") || read(item, "segment_base");',
      '  var value = read(base, name);',
      '  return typeof value === "string" ? value : "";',
      '}',
      'function append(item) {',
      '  if (!item || output.length >= 16) return false;',
      '  var url = boundedText(item.url, 4096);',
      '  var family = item.family === "video" ? "video" : item.family === "audio" ? "audio" : "";',
      '  var kind = item.kind === "dash" ? "dash" : item.kind === "progressive" ? "progressive" : "";',
      '  var mimeType = boundedText(item.mimeType, 128);',
      '  if (!isHttpUrl(url) || !family || !kind || !mimeType) return false;',
      '  output.push({',
      '    url: url, family: family, kind: kind, mimeType: mimeType,',
      '    codecs: boundedText(item.codecs, 256) || undefined,',
      '    bandwidth: boundedInteger(item.bandwidth, 1, 500000000),',
      '    initializationRange: boundedRange(item.initializationRange),',
      '    indexRange: boundedRange(item.indexRange),',
      '    width: family === "video" ? boundedInteger(item.width, 1, 16384) : undefined,',
      '    height: family === "video" ? boundedInteger(item.height, 1, 16384) : undefined,',
      '    durationMs: boundedInteger(item.durationMs, 1, 172800000)',
      '  });',
      '  return true;',
      '}',
      'function bestVideo(items) {',
      '  if (!Array.isArray(items)) return undefined;',
      '  var best; var score = -1;',
      '  for (var i = 0; i < items.length && i < 64; i++) {',
      '    var item = read(items, i);',
      '    if (!firstMediaUrl(item)) continue;',
      '    var candidateScore = numberValue(item, "id") * 1000000 + numberValue(item, "bandwidth") +',
      '      numberValue(item, "height") * 1000 + numberValue(item, "width");',
      '    if (!best || candidateScore > score) { best = item; score = candidateScore; }',
      '  }',
      '  return best;',
      '}',
      'function bestAudio(items) {',
      '  if (!Array.isArray(items)) return undefined;',
      '  var best; var score = -1;',
      '  for (var i = 0; i < items.length && i < 64; i++) {',
      '    var item = read(items, i);',
      '    if (!firstMediaUrl(item)) continue;',
      '    var candidateScore = numberValue(item, "bandwidth") + numberValue(item, "id");',
      '    if (!best || candidateScore > score) { best = item; score = candidateScore; }',
      '  }',
      '  return best;',
      '}',
      'function appendDash(data) {',
      '  var dash = read(data, "dash") || data;',
      '  if (!dash) return false;',
      '  var video = bestVideo(read(dash, "video"));',
      '  var audio = bestAudio(read(dash, "audio") || read(read(dash, "dolby"), "audio"));',
      '  if (!audio) audio = read(read(dash, "flac"), "audio");',
      '  var videoUrl = firstMediaUrl(video); var audioUrl = firstMediaUrl(audio);',
      '  if (!videoUrl || !audioUrl) return false;',
      '  append({url: videoUrl, family: "video", kind: "dash",',
      '    mimeType: firstString(video, ["mimeType", "mime_type"]) || "video/mp4",',
      '    codecs: firstString(video, ["codecs"]), bandwidth: numberValue(video, "bandwidth") || undefined,',
      '    initializationRange: segmentRange(video, "Initialization") || undefined,',
      '    indexRange: segmentRange(video, "indexRange") || undefined,',
      '    width: numberValue(video, "width") || undefined, height: numberValue(video, "height") || undefined,',
      '    durationMs: numberValue(data, "timelength") || undefined});',
      '  append({url: audioUrl, family: "audio", kind: "dash",',
      '    mimeType: firstString(audio, ["mimeType", "mime_type"]) || "audio/mp4",',
      '    codecs: firstString(audio, ["codecs"]), bandwidth: numberValue(audio, "bandwidth") || undefined,',
      '    initializationRange: segmentRange(audio, "Initialization") || undefined,',
      '    indexRange: segmentRange(audio, "indexRange") || undefined,',
      '    durationMs: numberValue(data, "timelength") || undefined});',
      '  return true;',
      '}',
      'function appendDurl(data) {',
      '  var durl = read(data, "durl");',
      '  if (!Array.isArray(durl)) return false;',
      '  var added = false;',
      '  for (var i = 0; i < durl.length && i < 8; i++) {',
      '    var item = read(durl, i); var url = firstMediaUrl(item);',
      '    if (!url) continue;',
      '    added = append({url: url, family: "video", kind: "progressive",',
      '      mimeType: url.toLowerCase().indexOf(".mp4") >= 0 ? "video/mp4" : "video/x-flv",',
      '      durationMs: numberValue(item, "length") || numberValue(data, "timelength") || undefined}) || added;',
      '  }',
      '  return added;',
      '}',
      'var roots = ["__playinfo__", "__INITIAL_STATE__", "__INITIAL_DATA__", "__NEXT_DATA__"];',
      'var keys = ["playinfo", "playInfo", "playUrlInfo", "data", "result", "videoData", "epInfo",',
      '  "props", "pageProps", "videoInfo", "playurl", "playUrl", "video_info", "play_info"];',
      'var found = []; var seen = [];',
      'function collect(root, depth) {',
      '  if (!root || found.length >= 8 || depth > 6 || seen.length >= 96) return;',
      '  if (typeof root === "string") {',
      '    if (root.length > parseBudget) return;',
      '    parseBudget -= root.length;',
      '    try { root = JSON.parse(root); } catch (_error) { return; }',
      '  }',
      '  if (!root || typeof root !== "object" || seen.indexOf(root) >= 0) return;',
      '  seen.push(root);',
      '  if (read(read(root, "dash"), "video") || Array.isArray(read(root, "durl")) ||',
      '      (read(root, "video") && read(root, "audio"))) found.push(root);',
      '  for (var i = 0; i < keys.length && found.length < 8; i++) {',
      '    collect(read(root, keys[i]), depth + 1);',
      '  }',
      '}',
      'for (var i = 0; i < roots.length; i++) collect(read(window, roots[i]), 0);',
      'for (var durlIndex = 0; durlIndex < found.length; durlIndex++) { if (appendDurl(found[durlIndex])) break; }',
      'if (output.length <= 0) {',
      '  for (var dashIndex = 0; dashIndex < found.length; dashIndex++) { if (appendDash(found[dashIndex])) break; }',
      '}',
      'return JSON.stringify({ok: true, origin: window.location.origin || "", resources: output.slice(0, 16)});',
      '} catch (_error) {',
      'return JSON.stringify({ok: false, origin: "", resources: []});',
      '}',
      '})()'
    ].join('\n');
  }

  private parsePayload(raw: string): VideoCompatibilityBilibiliAcquisitionRawPayload | undefined {
    try {
      const parsed = JSON.parse(raw) as VideoCompatibilityBilibiliAcquisitionRawPayload;
      return parsed === undefined || parsed === null ? undefined : parsed;
    } catch (_error) {
      return undefined;
    }
  }

  private normalizeResource(
    raw: VideoCompatibilityBilibiliAcquisitionRawResource,
    profileAttribution: string,
    observedAt: number
  ): VideoCompatibilityAcquisitionResource | undefined {
    const url = raw.url?.trim() ?? '';
    const family = raw.family;
    const kind = raw.kind;
    const mimeType = this.normalizeText(raw.mimeType, MAX_MIME_TYPE_LENGTH);
    if (!this.isHttpUrl(url) || url.length > MAX_RESOURCE_URL_LENGTH ||
      (family !== 'video' && family !== 'audio') ||
      (kind !== 'dash' && kind !== 'progressive') || mimeType.length <= 0) {
      return undefined;
    }
    return {
      url: url,
      family: family,
      kind: kind,
      mimeType: mimeType,
      codecs: this.optionalText(raw.codecs, MAX_CODEC_LENGTH),
      bandwidth: this.optionalInteger(raw.bandwidth, 1, MAX_BANDWIDTH),
      initializationRange: this.optionalRange(raw.initializationRange),
      indexRange: this.optionalRange(raw.indexRange),
      width: family === 'video' ? this.optionalInteger(raw.width, 1, MAX_DIMENSION) : undefined,
      height: family === 'video' ? this.optionalInteger(raw.height, 1, MAX_DIMENSION) : undefined,
      durationMs: this.optionalInteger(raw.durationMs, 1, MAX_DURATION_MS),
      provenance: 'profile_acquisition',
      profileAttribution: profileAttribution,
      observedAt: observedAt
    };
  }

  private normalizeLegacyBilibiliResults(
    legacyResults: MediaVideoDeepProbeResult[]
  ): VideoCompatibilityAcquisitionResource[] {
    const resources: VideoCompatibilityAcquisitionResource[] = [];
    for (let index: number = 0; index < legacyResults.length && resources.length < MAX_ACQUISITION_RESOURCE_COUNT; index += 1) {
      const item = legacyResults[index];
      const video = this.fromLegacyResult(item, 'video');
      if (video !== undefined && !this.containsResourceIdentity(resources, video)) {
        resources.push(video);
      }
      if (resources.length >= MAX_ACQUISITION_RESOURCE_COUNT || item.pairedAudioUrl === undefined) {
        continue;
      }
      const audio = this.fromLegacyResult(item, 'audio');
      if (audio !== undefined && !this.containsResourceIdentity(resources, audio)) {
        resources.push(audio);
      }
    }
    return resources;
  }

  private fromLegacyResult(
    item: MediaVideoDeepProbeResult,
    family: VideoCompatibilityAcquisitionResourceFamily
  ): VideoCompatibilityAcquisitionResource | undefined {
    const isAudio = family === 'audio';
    const url = (isAudio ? item.pairedAudioUrl : item.url)?.trim() ?? '';
    const mimeType = (isAudio ? item.pairedAudioMimeType : item.mimeType)?.trim() ?? '';
    if (!this.isHttpUrl(url) || url.length > MAX_RESOURCE_URL_LENGTH || mimeType.length <= 0) {
      return undefined;
    }
    return {
      url: url,
      family: family,
      kind: item.pairedAudioUrl !== undefined ? 'dash' : 'progressive',
      mimeType: mimeType,
      codecs: isAudio ? item.pairedAudioCodecs : item.codecs,
      bandwidth: isAudio ? item.pairedAudioBandwidth : item.bandwidth,
      initializationRange: isAudio ? item.pairedAudioInitializationRange : item.initializationRange,
      indexRange: isAudio ? item.pairedAudioIndexRange : item.indexRange,
      width: isAudio ? undefined : item.width,
      height: isAudio ? undefined : item.height,
      durationMs: item.durationMs,
      provenance: 'profile_acquisition',
      profileAttribution: 'legacy_fixture',
      observedAt: 1
    };
  }

  private haveEquivalentResources(
    left: VideoCompatibilityAcquisitionResource[],
    right: VideoCompatibilityAcquisitionResource[],
    includeIdentity: boolean
  ): boolean {
    if (left.length !== right.length) {
      return false;
    }
    const consumed: boolean[] = [];
    for (let index: number = 0; index < right.length; index += 1) {
      consumed.push(false);
    }
    for (let leftIndex: number = 0; leftIndex < left.length; leftIndex += 1) {
      let matched = false;
      for (let rightIndex: number = 0; rightIndex < right.length; rightIndex += 1) {
        if (consumed[rightIndex] || !this.sameTrackFacts(left[leftIndex], right[rightIndex], includeIdentity)) {
          continue;
        }
        consumed[rightIndex] = true;
        matched = true;
        break;
      }
      if (!matched) {
        return false;
      }
    }
    return true;
  }

  private sameTrackFacts(
    left: VideoCompatibilityAcquisitionResource,
    right: VideoCompatibilityAcquisitionResource,
    includeIdentity: boolean
  ): boolean {
    return left.family === right.family && left.kind === right.kind && left.mimeType === right.mimeType &&
      left.codecs === right.codecs && left.bandwidth === right.bandwidth &&
      left.initializationRange === right.initializationRange && left.indexRange === right.indexRange &&
      left.width === right.width && left.height === right.height && left.durationMs === right.durationMs &&
      (!includeIdentity || left.url === right.url);
  }

  private countFamily(resources: VideoCompatibilityAcquisitionResource[], family: VideoCompatibilityAcquisitionResourceFamily): number {
    let count = 0;
    for (let index: number = 0; index < resources.length; index += 1) {
      if (resources[index].family === family) {
        count += 1;
      }
    }
    return count;
  }

  private containsResourceIdentity(
    resources: VideoCompatibilityAcquisitionResource[],
    candidate: VideoCompatibilityAcquisitionResource
  ): boolean {
    for (let index: number = 0; index < resources.length; index += 1) {
      if (resources[index].url === candidate.url && resources[index].family === candidate.family) {
        return true;
      }
    }
    return false;
  }

  private optionalText(value: string | undefined, maximumLength: number): string | undefined {
    const normalized = this.normalizeText(value, maximumLength);
    return normalized.length > 0 ? normalized : undefined;
  }

  private normalizeText(value: string | undefined, maximumLength: number): string {
    const normalized = value?.trim() ?? '';
    if (normalized.length <= 0 || normalized.length > maximumLength) {
      return '';
    }
    for (let index: number = 0; index < normalized.length; index += 1) {
      const code = normalized.charCodeAt(index);
      if (code < 32 || code > 126) {
        return '';
      }
    }
    return normalized;
  }

  private optionalInteger(value: number | undefined, minimum: number, maximum: number): number | undefined {
    if (value === undefined || !Number.isFinite(value)) {
      return undefined;
    }
    const normalized = Math.floor(value);
    return normalized >= minimum && normalized <= maximum ? normalized : undefined;
  }

  private optionalRange(value: string | undefined): string | undefined {
    const normalized = this.normalizeText(value, MAX_RANGE_LENGTH);
    if (normalized.length <= 0) {
      return undefined;
    }
    const divider = normalized.indexOf('-');
    if (divider <= 0 || divider !== normalized.lastIndexOf('-')) {
      return undefined;
    }
    const left = normalized.substring(0, divider);
    const right = normalized.substring(divider + 1);
    return this.isDigits(left) && this.isDigits(right) ? normalized : undefined;
  }

  private isDigits(value: string): boolean {
    if (value.length <= 0) {
      return false;
    }
    for (let index: number = 0; index < value.length; index += 1) {
      const code = value.charCodeAt(index);
      if (code < 48 || code > 57) {
        return false;
      }
    }
    return true;
  }

  private normalizeObservedAt(value: number): number {
    return Number.isFinite(value) && value > 0 ? Math.floor(value) : Date.now();
  }

  private isHttpUrl(value: string): boolean {
    const normalized = value.toLowerCase();
    return normalized.startsWith('https://') || normalized.startsWith('http://');
  }

  private resolveOrigin(pageUrl: string): string {
    try {
      const parsed = urlUtils.URL.parseURL(pageUrl.trim());
      const protocol = parsed.protocol.trim().toLowerCase();
      const hostname = parsed.hostname.trim().toLowerCase();
      const port = parsed.port?.trim() ?? '';
      if ((protocol !== 'http:' && protocol !== 'https:') || hostname.length <= 0) {
        return '';
      }
      const isDefaultPort = (protocol === 'http:' && port === '80') ||
        (protocol === 'https:' && port === '443');
      return protocol + '//' + hostname + (port.length > 0 && !isDefaultPort ? ':' + port : '');
    } catch (_error) {
      return '';
    }
  }

  private unwrapJsonString(raw: string): string {
    if (raw.length >= 2 && raw.charAt(0) === '"' && raw.charAt(raw.length - 1) === '"') {
      try {
        const decoded = JSON.parse(raw) as string;
        return typeof decoded === 'string' ? decoded : raw;
      } catch (_error) {
      }
    }
    return raw;
  }
}

interface VideoCompatibilityXlPlayerRawResource {
  url?: string;
  mimeType?: string;
}

interface VideoCompatibilityXlPlayerRawPayload {
  ok?: boolean;
  origin?: string;
  resources?: VideoCompatibilityXlPlayerRawResource[];
  userAgent?: string;
}

class VideoCompatibilityXlPlayerAcquisitionRecipeService implements VideoCompatibilityProfileAcquisitionCapability {
  private readonly profileAttribution: string;

  constructor(profileAttribution: string) {
    this.profileAttribution = profileAttribution.trim();
  }

  getReplacedGenericDeepProbeStrategyIds(): VideoCompatibilityReplacedGenericDeepProbeStrategyId[] {
    return ['vendor_adapters'];
  }

  async acquire(
    controller: webview.WebviewController | undefined,
    pageUrl: string,
    observedAt: number,
    _privacyMode: BrowserSessionPrivacyMode = 'regular'
  ): Promise<VideoCompatibilityAcquisitionReport | undefined> {
    if (controller === undefined || this.profileAttribution.length <= 0) {
      return undefined;
    }
    try {
      const raw = await controller.runJavaScript(VIDEO_COMPATIBILITY_XLPLAYER_LINES_SCRIPT);
      if (raw === null || raw === undefined || raw.length <= 0 || raw.length > MAX_RAW_PAYLOAD_LENGTH) {
        return undefined;
      }
      return this.normalizePayload(this.unwrapJsonString(raw), pageUrl, observedAt);
    } catch (_error) {
      return undefined;
    }
  }

  private normalizePayload(
    raw: string,
    pageUrl: string,
    observedAt: number
  ): VideoCompatibilityAcquisitionReport | undefined {
    if (raw.length <= 0 || raw.length > MAX_RAW_PAYLOAD_LENGTH) {
      return undefined;
    }
    let payload: VideoCompatibilityXlPlayerRawPayload;
    try {
      payload = JSON.parse(raw) as VideoCompatibilityXlPlayerRawPayload;
    } catch (_error) {
      return undefined;
    }
    const expectedOrigin = this.resolveOrigin(pageUrl);
    if (payload === undefined || payload === null || payload.ok !== true || expectedOrigin.length <= 0 ||
      payload.origin !== expectedOrigin || !Array.isArray(payload.resources) ||
      payload.resources.length > MAX_ACQUISITION_RESOURCE_COUNT) {
      return undefined;
    }
    const normalizedObservedAt = this.normalizeObservedAt(observedAt);
    const resources: VideoCompatibilityAcquisitionResource[] = [];
    for (let index: number = 0; index < payload.resources.length; index += 1) {
      const rawResource = payload.resources[index];
      const url = rawResource.url?.trim() ?? '';
      const mimeType = rawResource.mimeType?.trim() ?? '';
      if (!this.isHttpUrl(url) || url.length > MAX_RESOURCE_URL_LENGTH ||
        mimeType.length <= 0 || mimeType.length > MAX_MIME_TYPE_LENGTH || this.containsUrl(resources, url)) {
        continue;
      }
      resources.push({
        url: url,
        family: 'video',
        kind: 'progressive',
        mimeType: mimeType,
        provenance: 'profile_acquisition',
        profileAttribution: this.profileAttribution,
        observedAt: normalizedObservedAt
      });
    }
    const userAgent = payload.userAgent?.trim() ?? '';
    if (resources.length === 0) {
      return undefined;
    }
    return {
      resources: resources,
      accessContext: {
        pageUrl: pageUrl,
        referer: pageUrl,
        userAgent: userAgent.length > 0 && userAgent.length <= 1024 ? userAgent : undefined,
        originUrl: expectedOrigin
      }
    };
  }

  private containsUrl(resources: VideoCompatibilityAcquisitionResource[], url: string): boolean {
    for (let index: number = 0; index < resources.length; index += 1) {
      if (resources[index].url === url) {
        return true;
      }
    }
    return false;
  }

  private normalizeObservedAt(value: number): number {
    return Number.isFinite(value) && value > 0 ? Math.floor(value) : Date.now();
  }

  private isHttpUrl(value: string): boolean {
    const normalized = value.toLowerCase();
    return normalized.startsWith('https://') || normalized.startsWith('http://');
  }

  private resolveOrigin(pageUrl: string): string {
    try {
      const parsed = urlUtils.URL.parseURL(pageUrl.trim());
      const protocol = parsed.protocol.trim().toLowerCase();
      const hostname = parsed.hostname.trim().toLowerCase();
      const port = parsed.port?.trim() ?? '';
      if ((protocol !== 'http:' && protocol !== 'https:') || hostname.length <= 0) {
        return '';
      }
      const isDefaultPort = (protocol === 'http:' && port === '80') ||
        (protocol === 'https:' && port === '443');
      return protocol + '//' + hostname + (port.length > 0 && !isDefaultPort ? ':' + port : '');
    } catch (_error) {
      return '';
    }
  }

  private unwrapJsonString(raw: string): string {
    if (raw.length >= 2 && raw.charAt(0) === '"' && raw.charAt(raw.length - 1) === '"') {
      try {
        const decoded = JSON.parse(raw) as string;
        return typeof decoded === 'string' ? decoded : raw;
      } catch (_error) {
      }
    }
    return raw;
  }
}

class VideoCompatibilityYoutubeAcquisitionRecipeService implements VideoCompatibilityProfileAcquisitionCapability {
  private readonly profileAttribution: string;
  private readonly urlMatcher: YoutubeUrlMatcher = new YoutubeUrlMatcher();
  private readonly extractor: YoutubeExtractorService = new YoutubeExtractorService();

  constructor(profileAttribution: string) {
    this.profileAttribution = profileAttribution.trim();
  }

  getReplacedGenericDeepProbeStrategyIds(): VideoCompatibilityReplacedGenericDeepProbeStrategyId[] {
    return [];
  }

  async acquire(
    controller: webview.WebviewController | undefined,
    pageUrl: string,
    observedAt: number,
    _privacyMode: BrowserSessionPrivacyMode = 'regular'
  ): Promise<VideoCompatibilityAcquisitionReport | undefined> {
    if (controller === undefined || this.profileAttribution.length <= 0) {
      return undefined;
    }
    const match = this.urlMatcher.match(pageUrl);
    if (!match.isYoutubePage || (match.videoId?.trim().length ?? 0) <= 0) {
      return undefined;
    }
    const extraction = await this.extractor.extract(controller, pageUrl, match.videoId ?? '');
    return this.buildReport(extraction.plan, extraction.selection, observedAt);
  }

  private buildReport(
    plan: YoutubePlaybackPlan,
    selection: YoutubeFormatSelection,
    observedAt: number
  ): VideoCompatibilityAcquisitionReport {
    const normalizedObservedAt = this.normalizeObservedAt(observedAt);
    const expiredByPlan = (plan.expiresAtMs ?? 0) > 0 && (plan.expiresAtMs ?? 0) <= normalizedObservedAt;
    const resources: VideoCompatibilityAcquisitionResource[] = [];
    if (!expiredByPlan && this.extractor.isProgressivePlayable(plan, selection)) {
      const progressive = this.fromYoutubeFormat(selection.progressive, 'video', 'progressive', normalizedObservedAt);
      if (progressive !== undefined) {
        resources.push(progressive);
      }
    } else if (!expiredByPlan && this.extractor.isAdaptiveOnly(plan, selection)) {
      const video = this.fromYoutubeFormat(selection.video, 'video', 'dash', normalizedObservedAt);
      const audio = this.fromYoutubeFormat(selection.audio, 'audio', 'dash', normalizedObservedAt);
      if (video !== undefined && audio !== undefined) {
        resources.push(video);
        resources.push(audio);
      }
    } else if (!expiredByPlan && plan.status === 'ok' && this.isHttpUrl(plan.hlsManifestUrl ?? '') &&
      (plan.hlsManifestUrl?.length ?? 0) <= MAX_RESOURCE_URL_LENGTH) {
      resources.push({
        url: (plan.hlsManifestUrl ?? '').trim(),
        family: 'video',
        kind: 'progressive',
        mimeType: 'application/vnd.apple.mpegurl',
        durationMs: this.optionalInteger(plan.durationMs, 1, MAX_DURATION_MS),
        provenance: 'profile_acquisition',
        profileAttribution: this.profileAttribution,
        observedAt: normalizedObservedAt
      });
    }
    return {
      resources: resources,
      accessContext: {
        pageUrl: plan.pageUrl,
        referer: 'https://www.youtube.com/',
        userAgent: plan.userAgent,
        originUrl: 'https://www.youtube.com'
      }
    };
  }

  private fromYoutubeFormat(
    format: YoutubeFormat | undefined,
    family: VideoCompatibilityAcquisitionResourceFamily,
    kind: VideoCompatibilityAcquisitionResourceKind,
    observedAt: number
  ): VideoCompatibilityAcquisitionResource | undefined {
    const url = format?.url.trim() ?? '';
    const mimeType = this.normalizeMimeType(format?.mimeType);
    if (!this.isHttpUrl(url) || url.length > MAX_RESOURCE_URL_LENGTH || mimeType.length <= 0) {
      return undefined;
    }
    return {
      url: url,
      family: family,
      kind: kind,
      mimeType: mimeType,
      codecs: this.optionalText(format?.codecs, MAX_CODEC_LENGTH),
      bandwidth: this.optionalInteger(format?.bitrate, 1, MAX_BANDWIDTH),
      contentLength: this.optionalInteger(format?.contentLength, 1, MAX_CONTENT_LENGTH),
      fps: family === 'video' ? this.optionalInteger(format?.fps, 1, 240) : undefined,
      audioSampleRate: family === 'audio' ? this.optionalInteger(format?.audioSampleRate, 1, 384000) : undefined,
      audioChannels: family === 'audio' ? this.optionalInteger(format?.audioChannels, 1, 32) : undefined,
      initializationRange: this.optionalRange(format?.initializationRange),
      indexRange: this.optionalRange(format?.indexRange),
      width: family === 'video' ? this.optionalInteger(format?.width, 1, MAX_DIMENSION) : undefined,
      height: family === 'video' ? this.optionalInteger(format?.height, 1, MAX_DIMENSION) : undefined,
      durationMs: this.optionalInteger(format?.durationMs, 1, MAX_DURATION_MS),
      provenance: 'profile_acquisition',
      profileAttribution: this.profileAttribution,
      observedAt: observedAt
    };
  }

  private normalizeMimeType(value: string | undefined): string {
    const raw = value?.split(';')[0].trim() ?? '';
    return this.optionalText(raw, MAX_MIME_TYPE_LENGTH) ?? '';
  }

  private optionalText(value: string | undefined, maximumLength: number): string | undefined {
    const normalized = value?.trim() ?? '';
    return normalized.length > 0 && normalized.length <= maximumLength ? normalized : undefined;
  }

  private optionalInteger(value: number | undefined, minimum: number, maximum: number): number | undefined {
    if (value === undefined || !Number.isFinite(value)) {
      return undefined;
    }
    const normalized = Math.floor(value);
    return normalized >= minimum && normalized <= maximum ? normalized : undefined;
  }

  private optionalRange(value: string | undefined): string | undefined {
    const normalized = value?.trim() ?? '';
    if (normalized.length <= 0 || normalized.length > MAX_RANGE_LENGTH) {
      return undefined;
    }
    const divider = normalized.indexOf('-');
    if (divider <= 0 || divider !== normalized.lastIndexOf('-')) {
      return undefined;
    }
    return this.isDigits(normalized.substring(0, divider)) && this.isDigits(normalized.substring(divider + 1)) ?
      normalized : undefined;
  }

  private isDigits(value: string): boolean {
    if (value.length <= 0) {
      return false;
    }
    for (let index: number = 0; index < value.length; index += 1) {
      const code = value.charCodeAt(index);
      if (code < 48 || code > 57) {
        return false;
      }
    }
    return true;
  }

  private normalizeObservedAt(value: number): number {
    return Number.isFinite(value) && value > 0 ? Math.floor(value) : Date.now();
  }

  private isHttpUrl(value: string): boolean {
    const normalized = value.trim().toLowerCase();
    return normalized.startsWith('https://') || normalized.startsWith('http://');
  }
}

class VideoCompatibilityBilibiliAcquisitionCapability implements VideoCompatibilityProfileAcquisitionCapability {
  private readonly profileAttribution: string;
  private readonly recipeService: VideoCompatibilityBilibiliAcquisitionRecipeService =
    new VideoCompatibilityBilibiliAcquisitionRecipeService();

  constructor(profileAttribution: string) {
    this.profileAttribution = profileAttribution;
  }

  async acquire(
    controller: webview.WebviewController | undefined,
    pageUrl: string,
    observedAt: number,
    _privacyMode?: BrowserSessionPrivacyMode
  ): Promise<VideoCompatibilityAcquisitionReport | undefined> {
    const report = await this.recipeService.probe(
      controller,
      pageUrl,
      this.profileAttribution,
      observedAt
    );
    if (report === undefined) {
      return undefined;
    }
    return report;
  }

  getReplacedGenericDeepProbeStrategyIds(): VideoCompatibilityReplacedGenericDeepProbeStrategyId[] {
    return [];
  }
}

export function createVideoCompatibilityProfileAcquisitionCapability(
  recipeIdentity: string | undefined,
  profileAttribution: string
): VideoCompatibilityProfileAcquisitionCapability | undefined {
  const attribution = profileAttribution.trim();
  if (attribution.length <= 0) {
    return undefined;
  }
  if (recipeIdentity === 'bilibili_play_info') {
    return new VideoCompatibilityBilibiliAcquisitionCapability(attribution);
  }
  if (recipeIdentity === 'youtube_player') {
    return new VideoCompatibilityYoutubeAcquisitionRecipeService(attribution);
  }
  if (recipeIdentity === 'xlplayer_lines') {
    return new VideoCompatibilityXlPlayerAcquisitionRecipeService(attribution);
  }
  return undefined;
}
