// HTTP server behind Caddy. Serves the published files to the sync (bearer token, ETag), a
// health endpoint, and the weekly forecast backtest (public: aggregate error figures only). No
// framework.

import { createHash, timingSafeEqual } from 'node:crypto';
import { readFileSync, statSync } from 'node:fs';
import { createServer, type IncomingMessage, type Server, type ServerResponse } from 'node:http';
import { join } from 'node:path';
import type { Status } from './collector';
import { renderHtml } from './metrics/backtest-page';
import { dateOf, loadReports } from './metrics/backtest-report';
import type { Logger } from './log';
import { JSON_FILE, LUA_FILE } from './publish/build';

export interface ServerOptions {
  outputDir: string;
  syncToken: string;
  status: () => Status;
  log: Logger;
  /** Publishing older than this is reported unhealthy. */
  staleAfterSeconds: number;
  now?: () => number;
  /** Whether a house is in the data file; the backtest page folds the others away. Default: all are. */
  published?: (houseKey: string) => boolean;
}

interface Cached {
  mtimeMs: number;
  size: number;
  body: Buffer;
  etag: string;
}

const ROUTES: Record<string, { file: string; type: string }> = {
  '/v1/addon-data.lua': { file: LUA_FILE, type: 'text/plain; charset=utf-8' },
  '/v1/data.json': { file: JSON_FILE, type: 'application/json' },
};

const digest = (s: string) => createHash('sha256').update(s).digest();

export function createAppServer(opts: ServerOptions): Server {
  const now = opts.now ?? (() => Math.floor(Date.now() / 1000));
  const tokenDigest = digest(opts.syncToken);
  const cache = new Map<string, Cached>();

  function authorized(req: IncomingMessage): boolean {
    const h = req.headers.authorization ?? '';
    const m = /^Bearer (.+)$/.exec(h);
    if (!m) return false;
    // Compare fixed-length digests so timing reveals nothing about the token.
    return timingSafeEqual(digest(m[1]!), tokenDigest);
  }

  function load(file: string): Cached | null {
    const path = join(opts.outputDir, file);
    let st;
    try {
      st = statSync(path);
    } catch {
      return null;
    }
    const c = cache.get(file);
    if (c && c.mtimeMs === st.mtimeMs && c.size === st.size) return c;
    const body = readFileSync(path);
    const fresh = { mtimeMs: st.mtimeMs, size: st.size, body, etag: `"${createHash('sha256').update(body).digest('hex').slice(0, 32)}"` };
    cache.set(file, fresh);
    return fresh;
  }

  function send(res: ServerResponse, status: number, body: string | Buffer, headers: Record<string, string> = {}) {
    res.writeHead(status, { 'Content-Length': String(Buffer.byteLength(body)), ...headers });
    res.end(body);
  }

  return createServer((req, res) => {
    const url = new URL(req.url ?? '/', 'http://localhost');
    if (req.method !== 'GET' && req.method !== 'HEAD') return send(res, 405, 'method not allowed', { Allow: 'GET, HEAD' });

    if (url.pathname === '/healthz') {
      const s = opts.status();
      const stale = s.lastPublishAt === null || now() - s.lastPublishAt > opts.staleAfterSeconds;
      const ok = !s.halted && !stale;
      return send(res, ok ? 200 : 503, JSON.stringify({ ok, stale, ...s }), { 'Content-Type': 'application/json' });
    }

    if (url.pathname === '/backtest' || url.pathname === '/backtest.json') {
      const reports = loadReports(opts.outputDir);
      if (url.pathname === '/backtest') return send(res, 200, renderHtml(reports, { published: opts.published, ruleset: url.searchParams.get('ruleset') }), { 'Content-Type': 'text/html; charset=utf-8', 'Cache-Control': 'no-cache' });
      // ?date=YYYY-MM-DD picks an earlier kept run; without it, the newest.
      const date = url.searchParams.get('date');
      const report = date ? reports.find((r) => dateOf(r.generatedAt) === date) : reports[0];
      if (!report) return send(res, 404, date ? 'no backtest on that date' : 'no backtest yet');
      return send(res, 200, JSON.stringify(report), { 'Content-Type': 'application/json', 'Cache-Control': 'no-cache' });
    }

    const route = ROUTES[url.pathname];
    if (!route) return send(res, 404, 'not found');
    if (!authorized(req)) {
      opts.log.warn('unauthorized request', { path: url.pathname, ip: req.socket.remoteAddress });
      return send(res, 401, 'unauthorized', { 'WWW-Authenticate': 'Bearer' });
    }
    const f = load(route.file);
    if (!f) return send(res, 503, 'no data published yet', { 'Retry-After': '600' });

    const headers = { ETag: f.etag, 'Cache-Control': 'no-cache', 'Last-Modified': new Date(f.mtimeMs).toUTCString() };
    const inm = req.headers['if-none-match'];
    if (inm && inm.split(',').map((s) => s.trim()).includes(f.etag)) {
      res.writeHead(304, headers);
      return res.end();
    }
    res.writeHead(200, { ...headers, 'Content-Type': route.type, 'Content-Length': String(f.body.length) });
    res.end(req.method === 'HEAD' ? undefined : f.body);
  });
}
