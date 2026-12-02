// Blizzard Game Data API client: OAuth client-credentials token, retries with backoff on 429/5xx
// and network errors, and conditional GETs (If-Modified-Since) for auction snapshots.

import type { z } from 'zod';
import type { Logger } from '../log';
import { silentLogger } from '../log';

export type Region = 'us' | 'eu' | 'kr' | 'tw';

export interface ClientOptions {
  region: Region;
  clientId: string;
  clientSecret: string;
  fetch?: typeof fetch;
  sleep?: (ms: number) => Promise<void>;
  log?: Logger;
  maxAttempts?: number;
  /** Override hosts (tests). */
  apiBase?: string;
  oauthUrl?: string;
}

export class ApiError extends Error {
  constructor(
    readonly status: number,
    readonly path: string,
    detail = '',
  ) {
    super(`Blizzard API HTTP ${status} for ${path}${detail ? `: ${detail}` : ''}`);
  }
}

/** A response did not match the shape we expect; publishing must halt rather than write bad data. */
export class ShapeError extends Error {
  constructor(
    readonly path: string,
    readonly issues: string,
  ) {
    super(`Unexpected API response shape for ${path}: ${issues}`);
  }
}

export type StreamResult =
  | { status: 'not-modified' }
  | { status: 'ok'; lastModified: number | null; body: ReadableStream<Uint8Array> };

const defaultSleep = (ms: number) => new Promise<void>((r) => setTimeout(r, ms));

export function parseHttpDate(v: string | null): number | null {
  if (!v) return null;
  const ms = Date.parse(v);
  return Number.isFinite(ms) ? Math.floor(ms / 1000) : null;
}

export class BlizzardClient {
  readonly region: Region;
  readonly dynamicNs: string;
  readonly staticNs: string;
  private readonly fetch: typeof fetch;
  private readonly sleep: (ms: number) => Promise<void>;
  private readonly log: Logger;
  private readonly maxAttempts: number;
  private readonly apiBase: string;
  private readonly oauthUrl: string;
  private token: { value: string; expiresAt: number } | null = null;
  private tokenPromise: Promise<string> | null = null;

  constructor(private readonly opts: ClientOptions) {
    this.region = opts.region;
    this.dynamicNs = `dynamic-forever-${opts.region}`;
    this.staticNs = `static-forever-${opts.region}`;
    this.fetch = opts.fetch ?? globalThis.fetch;
    this.sleep = opts.sleep ?? defaultSleep;
    this.log = opts.log ?? silentLogger;
    this.maxAttempts = opts.maxAttempts ?? 5;
    this.apiBase = opts.apiBase ?? `https://${opts.region}.api.blizzard.com`;
    this.oauthUrl = opts.oauthUrl ?? 'https://oauth.battle.net/token';
  }

  private async getToken(force = false): Promise<string> {
    if (!force && this.token && this.token.expiresAt > Date.now() + 60_000) return this.token.value;
    // Share one in-flight token request between concurrent callers.
    this.tokenPromise ??= (async () => {
      try {
        const basic = Buffer.from(`${this.opts.clientId}:${this.opts.clientSecret}`).toString('base64');
        const r = await this.fetch(this.oauthUrl, {
          method: 'POST',
          headers: { Authorization: `Basic ${basic}`, 'Content-Type': 'application/x-www-form-urlencoded' },
          body: 'grant_type=client_credentials',
        });
        if (!r.ok) throw new ApiError(r.status, 'oauth/token', await r.text().catch(() => ''));
        const j = (await r.json()) as { access_token?: string; expires_in?: number };
        if (!j.access_token) throw new ShapeError('oauth/token', 'no access_token');
        this.token = { value: j.access_token, expiresAt: Date.now() + (j.expires_in ?? 3600) * 1000 };
        return this.token.value;
      } finally {
        this.tokenPromise = null;
      }
    })();
    return this.tokenPromise;
  }

  url(path: string, params: Record<string, string | number> = {}): URL {
    const u = new URL(path, this.apiBase);
    for (const [k, v] of Object.entries(params)) u.searchParams.set(k, String(v));
    return u;
  }

  /** GET with auth, retries and backoff. Returns the raw Response for status 200 or 304. */
  async request(path: string, params: Record<string, string | number>, headers: Record<string, string> = {}): Promise<Response> {
    const url = this.url(path, params);
    let refreshedToken = false;
    for (let attempt = 1; ; attempt++) {
      let r: Response;
      try {
        r = await this.fetch(url, { headers: { ...headers, Authorization: `Bearer ${await this.getToken()}` } });
      } catch (e) {
        if (attempt >= this.maxAttempts) throw e;
        await this.backoff(attempt, null, path, String(e));
        continue;
      }
      if (r.status === 200 || r.status === 304) return r;
      if (r.status === 401 && !refreshedToken) {
        refreshedToken = true;
        await r.body?.cancel();
        await this.getToken(true);
        attempt--; // a token refresh is not a failed attempt
        continue;
      }
      if ((r.status === 429 || r.status >= 500) && attempt < this.maxAttempts) {
        await r.body?.cancel();
        await this.backoff(attempt, r.headers.get('retry-after'), path, `HTTP ${r.status}`);
        continue;
      }
      const detail = await r.text().catch(() => '');
      throw new ApiError(r.status, path, detail.slice(0, 200));
    }
  }

  private async backoff(attempt: number, retryAfter: string | null, path: string, why: string) {
    const ra = retryAfter && /^\d+$/.test(retryAfter) ? Number(retryAfter) * 1000 : 0;
    const ms = Math.max(ra, 1000 * 2 ** (attempt - 1)) + Math.floor(Math.random() * 250);
    this.log.warn('blizzard request retry', { path, attempt, why, waitMs: ms });
    await this.sleep(ms);
  }

  /** GET and validate JSON against a zod schema. */
  async getJson<S extends z.ZodType>(
    path: string,
    params: Record<string, string | number>,
    schema: S,
  ): Promise<{ data: z.infer<S>; lastModified: number | null }> {
    const r = await this.request(path, params);
    const body: unknown = await r.json();
    const parsed = schema.safeParse(body);
    if (!parsed.success) throw new ShapeError(path, parsed.error.issues.slice(0, 5).map((i) => `${i.path.join('.')}: ${i.message}`).join('; '));
    return { data: parsed.data, lastModified: parseHttpDate(r.headers.get('last-modified')) };
  }

  /**
   * Conditional GET for a large snapshot. Returns the body as a stream so it can be parsed
   * without holding the whole document in memory.
   */
  async getStream(path: string, params: Record<string, string | number>, ifModifiedSince: number | null): Promise<StreamResult> {
    const headers: Record<string, string> = {};
    if (ifModifiedSince) headers['If-Modified-Since'] = new Date(ifModifiedSince * 1000).toUTCString();
    const r = await this.request(path, params, headers);
    const lastModified = parseHttpDate(r.headers.get('last-modified'));
    // Some endpoints ignore If-Modified-Since; compare Last-Modified ourselves too.
    if (r.status === 304 || (ifModifiedSince && lastModified && lastModified <= ifModifiedSince)) {
      await r.body?.cancel();
      return { status: 'not-modified' };
    }
    if (!r.body) throw new ShapeError(path, 'empty body');
    return { status: 'ok', lastModified, body: r.body };
  }
}
