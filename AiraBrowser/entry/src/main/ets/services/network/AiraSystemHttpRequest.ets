import { http } from '@kit.NetworkKit';

export type AiraHttpSource =
  | 'media_probe'
  | 'media_manifest'
  | 'video_player'
  | 'script_xhr'
  | 'script_source'
  | 'site_icon'
  | 'search_probe'
  | 'search_suggest'
  | 'translation'
  | 'webdav_sync'
  | 'cloud_bookmarks'
  | 'cloud_history'
  | 'cloud_snapshot'
  | 'personal_server'
  | 'account'
  | 'membership'
  | 'device_tabs'
  | 'page_push'
  | 'adblock_page'
  | 'adblock_rules'
  | 'reader'
  | 'image_action'
  | 'web_manifest'
  | 'dns_probe'
  | 'update'
  | 'wallpaper';

type TraceSource = AiraHttpSource | 'process';
type TracePhase = 'init' | 'foreground' | 'background' | 'start' | 'ok' | 'error' | 'abandon' |
  'defer_release' | 'release' | 'still_active';

export type AiraHttpTraceWriter =
  (id: number, source: TraceSource, phase: TracePhase, active: number) => void;

let writer: AiraHttpTraceWriter | undefined = undefined;
let clearJournal: (() => void) | undefined = undefined;
let suppressed: boolean = false;
let nextId: number = 0;
let visibility: TracePhase = 'init';
const activeRequests: Map<number, AiraHttpSource> = new Map();

function record(id: number, source: TraceSource, phase: TracePhase): void {
  if (writer !== undefined) {
    try {
      writer(id, source, phase, activeRequests.size);
    } catch (_error) {
      // A failed diagnostic sink must never affect a request.
      writer = undefined;
    }
  }
}

// Delayed private requests can outlive their tab. Resume only in a new process.
export function suppressAiraHttpTraceForProcess(): void {
  if (suppressed) {
    return;
  }
  suppressed = true;
  writer = undefined;
  activeRequests.clear();
  try {
    clearJournal?.();
  } catch (_error) {
    // Browsing can continue even when the platform journal is unavailable.
  }
}

export function installAiraHttpTrace(sink: AiraHttpTraceWriter, clear: () => void): void {
  if (suppressed) {
    clear();
    return;
  }
  clearJournal = clear;
  writer = sink;
  record(0, 'process', visibility);
  activeRequests.forEach((source: AiraHttpSource, id: number): void => record(id, source, 'still_active'));
}

export function markAiraHttpVisibility(foreground: boolean): void {
  const phase: TracePhase = foreground ? 'foreground' : 'background';
  if (visibility === phase) {
    return;
  }
  visibility = phase;
  record(0, 'process', phase);
  // Long-lived requests may have started before the oldest entry in the bounded log.
  activeRequests.forEach((source: AiraHttpSource, id: number): void => record(id, source, 'still_active'));
}

/** One handle per request. Keep the native handle alive until its promise settles. */
export class AiraSystemHttpRequest {
  private readonly nativeRequest: http.HttpRequest = http.createHttp();
  private readonly source: AiraHttpSource;
  private readonly id: number = ++nextId;
  private started: boolean = false;
  private pending: boolean = false;
  private releaseRequested: boolean = false;
  private released: boolean = false;

  constructor(source: AiraHttpSource) {
    this.source = source;
  }

  async request(url: string, options: http.HttpRequestOptions): Promise<http.HttpResponse> {
    if (this.started || this.released) {
      throw new Error('System HTTP request handle has already been used.');
    }
    this.started = true;
    this.pending = true;
    if (!suppressed) {
      activeRequests.set(this.id, this.source);
    }
    record(this.id, this.source, 'start');
    try {
      const response = await this.nativeRequest.request(url, options);
      activeRequests.delete(this.id);
      record(this.id, this.source, 'ok');
      return response;
    } catch (error) {
      activeRequests.delete(this.id);
      record(this.id, this.source, 'error');
      throw error as Error;
    } finally {
      this.pending = false;
      if (this.releaseRequested) {
        // Deferred cleanup must not replace the request's actual result or error.
        try {
          this.destroy();
        } catch (_error) {
        }
      }
    }
  }

  markAbandoned(): void {
    record(this.id, this.source, 'abandon');
  }

  destroy(): void {
    if (this.released) {
      return;
    }
    if (this.pending) {
      if (!this.releaseRequested) {
        this.releaseRequested = true;
        record(this.id, this.source, 'defer_release');
      }
      return;
    }
    this.released = true;
    record(this.id, this.source, 'release');
    this.nativeRequest.destroy();
  }
}
