import { preferences } from '@kit.ArkData';
import { AppRuntimeContext } from '../../app/runtime/AppRuntimeContext';

export interface CookieSnapshotRecord {
  name: string;
  value: string;
  domain: string;
  path: string;
  expiresDate: string;
  isSessionCookie: boolean;
  isHttpOnly: boolean;
  isSecure: boolean;
  samesitePolicy: number;
  updatedAt: number;
}

export interface CookieSnapshot {
  updatedAt: number;
  cookies: CookieSnapshotRecord[];
}

// Each jar owns a dedicated Preferences file. Every window, including Settings,
// must share the same ordering and invalidation barrier for that file.
class CookieSnapshotState {
  readonly name: string;
  readonly key: string;
  readonly sessionOnly: boolean;
  store?: Promise<preferences.Preferences>;
  flushing?: Promise<void>;
  sequence: number = 0;
  committed: number = 0;
  cleared: boolean = false;

  constructor(name: string, key: string, sessionOnly: boolean) {
    this.name = name;
    this.key = key;
    this.sessionOnly = sessionOnly;
  }
}

const REGULAR = new CookieSnapshotState('aira_regular_session_cookie_snapshot', 'session_cookie_snapshot', true);
const PRIVATE = new CookieSnapshotState('aira_private_mode_cookie_snapshot', 'cookie_snapshot', false);

// Each UTF-16 code unit needs at most three UTF-8 bytes, even for a surrogate
// pair. Keep each part safely below the Preferences per-value limit of 16 MiB.
const PART_LENGTH: number = 4 * 1024 * 1024;
const PART_PREFIX: string = 'parts:';

export class CookieSnapshotStorage {
  private readonly state: CookieSnapshotState;

  constructor(mode: 'regular' | 'private') {
    this.state = mode === 'regular' ? REGULAR : PRIVATE;
  }

  beginCapture(): number {
    return ++this.state.sequence;
  }

  snapshotRevision(): number {
    return this.state.committed;
  }

  async saveSnapshot(cookies: CookieSnapshotRecord[], capture: number, foreground: boolean = false): Promise<number> {
    const store = await this.getStore();
    // A late engine response must not replace a more recent login. Drain an
    // earlier asynchronous flush before letting another writer change the file.
    while (this.state.flushing !== undefined) {
      await this.state.flushing;
    }
    if (capture <= this.state.committed) {
      return 0;
    }
    this.state.committed = capture;
    const selected = this.state.sessionOnly ? cookies.filter((item: CookieSnapshotRecord) => item.isSessionCookie) : cookies;
    if (selected.length === 0) {
      store.clearSync();
    } else {
      const snapshot: CookieSnapshot = { updatedAt: Date.now(), cookies: selected };
      this.stageSnapshot(store, JSON.stringify(snapshot));
    }
    this.state.cleared = selected.length === 0;
    if (foreground) {
      const flush = store.flush();
      // Report a failure to the writer, but allow the next write or clear to proceed.
      this.state.flushing = flush.catch(() => {});
      try {
        await flush;
      } finally {
        this.state.flushing = undefined;
      }
    } else {
      store.flushSync();
    }
    return selected.length;
  }

  async clearSnapshot(): Promise<void> {
    // Invalidate even requests that have not yet returned from fetchAllCookies.
    const barrier = this.beginCapture();
    this.state.committed = barrier;
    this.state.cleared = true;
    const store = await this.getStore();
    while (this.state.flushing !== undefined) {
      await this.state.flushing;
    }
    if (barrier === this.state.committed) {
      store.clearSync();
      store.flushSync();
    }
  }

  async readSnapshot(): Promise<CookieSnapshot> {
    const store = await this.getStore();
    const empty: CookieSnapshot = { updatedAt: 0, cookies: [] };
    if (this.state.cleared) {
      return empty;
    }
    const value = this.readValue(store);
    if (!value) {
      return empty;
    }
    try {
      const parsed = JSON.parse(value) as CookieSnapshot;
      if (!Array.isArray(parsed.cookies)) {
        return empty;
      }
      const cookies: CookieSnapshotRecord[] = [];
      parsed.cookies.forEach((cookie: CookieSnapshotRecord) => {
        if (!cookie || (this.state.sessionOnly && cookie.isSessionCookie !== true)) {
          return;
        }
        const name = String(cookie.name ?? '').trim();
        const domain = String(cookie.domain ?? '').trim();
        if (!name || !domain) {
          return;
        }
        cookies.push({
          name: name,
          value: String(cookie.value ?? ''),
          domain: domain,
          path: String(cookie.path ?? '').trim() || '/',
          expiresDate: cookie.isSessionCookie ? '' : String(cookie.expiresDate ?? ''),
          isSessionCookie: cookie.isSessionCookie === true,
          isHttpOnly: cookie.isHttpOnly === true,
          isSecure: cookie.isSecure === true,
          samesitePolicy: typeof cookie.samesitePolicy === 'number' ? cookie.samesitePolicy : 0,
          updatedAt: this.timestamp(cookie.updatedAt)
        });
      });
      return { updatedAt: this.timestamp(parsed.updatedAt), cookies: cookies };
    } catch (_error) {
      return empty;
    }
  }

  private timestamp(value: number): number {
    return Number.isFinite(value) && value > 0 ? value : 0;
  }

  private stageSnapshot(store: preferences.Preferences, value: string): void {
    // Clear the dedicated file's cached values, including obsolete parts. The
    // complete replacement is published by one flush after all parts are ready.
    store.clearSync();
    const key = this.state.key;
    if (value.length <= PART_LENGTH) {
      store.putSync(key, value);
      return;
    }
    let count = 0;
    let start = 0;
    while (start < value.length) {
      let end = Math.min(start + PART_LENGTH, value.length);
      const last = value.charCodeAt(end - 1);
      if (last >= 0xD800 && last <= 0xDBFF && end < value.length) {
        end--;
      }
      store.putSync(`${key}.${count}`, value.slice(start, end));
      start = end;
      count++;
    }
    store.putSync(key, `${PART_PREFIX}${count}`);
  }

  private readValue(store: preferences.Preferences): string {
    const key = this.state.key;
    const header = String(store.getSync(key, ''));
    if (!header.startsWith(PART_PREFIX)) {
      return header; // Includes snapshots written before multipart support.
    }
    const count = Number(header.slice(PART_PREFIX.length));
    if (!Number.isSafeInteger(count) || count <= 0) {
      return '';
    }
    const parts: string[] = [];
    for (let index = 0; index < count; index++) {
      const part = String(store.getSync(`${key}.${index}`, ''));
      if (!part) {
        return '';
      }
      parts.push(part);
    }
    return parts.join('');
  }

  private async getStore(): Promise<preferences.Preferences> {
    if (this.state.store === undefined) {
      if (!AppRuntimeContext.hasApplicationContext()) {
        throw new Error('Cookie snapshot needs the application context first.');
      }
      this.state.store = preferences.getPreferences(AppRuntimeContext.getApplicationContext(), this.state.name)
        .catch((error: Error) => {
          this.state.store = undefined;
          throw error;
        });
    }
    return this.state.store;
  }
}
