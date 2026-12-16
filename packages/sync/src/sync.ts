// One sync: conditional GET of the data file, then an atomic replace of the addon's copy.
// The file is written to a temp file in the same folder and renamed over the old one, so WoW
// can never load a half-written file.

import { closeSync, mkdirSync, openSync, readSync, renameSync, rmSync, writeFileSync } from 'node:fs';
import { dirname } from 'node:path';
import type { SyncConfig } from './config';

export type SyncResult = { status: 'updated'; bytes: number; etag: string | null } | { status: 'unchanged' };

export class SyncError extends Error {}

/** Cheap sanity check so an error page or truncated body never replaces good data. */
export function looksLikeDataFile(body: string): boolean {
  return body.length > 0 && /^FAHP_Data = \{/m.test(body) && body.endsWith('\n');
}

const sleep = (ms: number) => new Promise((r) => setTimeout(r, ms));

/** Rename with retries: on Windows the target can be briefly locked (antivirus, WoW reading it). */
export async function replaceFile(tmp: string, target: string, attempts = 5): Promise<void> {
  for (let i = 1; ; i++) {
    try {
      renameSync(tmp, target);
      return;
    } catch (e) {
      const code = (e as NodeJS.ErrnoException).code;
      if (i >= attempts || !(code === 'EPERM' || code === 'EBUSY' || code === 'EACCES')) {
        rmSync(tmp, { force: true });
        throw e;
      }
      await sleep(500 * i);
    }
  }
}

export async function syncOnce(cfg: SyncConfig, fetchImpl: typeof fetch = fetch): Promise<SyncResult> {
  const url = new URL('/v1/addon-data.lua', cfg.serverUrl);
  const headers: Record<string, string> = { Authorization: `Bearer ${cfg.token}` };
  if (cfg.etag) headers['If-None-Match'] = cfg.etag;

  const r = await fetchImpl(url, { headers, signal: AbortSignal.timeout(120_000) });
  if (r.status === 304) return { status: 'unchanged' };
  if (r.status === 401) throw new SyncError('server rejected the token (401); re-run "fahp-sync setup"');
  if (r.status === 503) throw new SyncError('server has no data published yet (503); try again later');
  if (!r.ok) throw new SyncError(`server returned HTTP ${r.status}`);

  const body = await r.text();
  if (!looksLikeDataFile(body)) throw new SyncError('download does not look like a data file; not replacing the current one');

  mkdirSync(dirname(cfg.targetFile), { recursive: true });
  const tmp = `${cfg.targetFile}.download`;
  writeFileSync(tmp, body);
  await replaceFile(tmp, cfg.targetFile);
  return { status: 'updated', bytes: Buffer.byteLength(body), etag: r.headers.get('etag') };
}

/** When the collector built the data file, from its "-- Generated <ISO time>" header line. */
export function dataGeneratedAt(file: string): Date | null {
  let head: string;
  try {
    const fd = openSync(file, 'r');
    try {
      const buf = Buffer.alloc(512);
      head = buf.toString('utf8', 0, readSync(fd, buf, 0, buf.length, 0));
    } finally {
      closeSync(fd);
    }
  } catch {
    return null;
  }
  const m = /^-- Generated (\S+)$/m.exec(head);
  const d = m ? new Date(m[1]!) : null;
  return d && !Number.isNaN(d.getTime()) ? d : null;
}
