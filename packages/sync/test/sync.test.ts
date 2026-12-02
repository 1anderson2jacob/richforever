import { existsSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { afterEach, beforeEach, describe, expect, it } from 'vitest';
import { findForeverFolders, targetFileFor } from '../src/setup';
import { SyncError, looksLikeDataFile, syncOnce } from '../src/sync';
import type { SyncConfig } from '../src/config';

const GOOD = '-- ForeverAHData.lua\nFAHP_Data = {version=1}\n';

let dir: string;
beforeEach(() => {
  dir = mkdtempSync(join(tmpdir(), 'fahp-sync-'));
});
afterEach(() => rmSync(dir, { recursive: true, force: true }));

function fakeServer(responses: Array<{ status: number; body?: string; etag?: string }>) {
  const seen: Headers[] = [];
  const f: typeof fetch = async (_url, init) => {
    seen.push(new Headers(init?.headers));
    const r = responses.shift()!;
    return new Response(r.status === 304 ? null : (r.body ?? ''), { status: r.status, headers: r.etag ? { etag: r.etag } : {} });
  };
  return { f, seen };
}

describe('syncOnce', () => {
  const cfg = (): SyncConfig => ({ serverUrl: 'https://ah.test', token: 'tok', targetFile: join(dir, 'AddOns', 'ForeverAHPlanner', 'Data', 'ForeverAHData.lua') });

  it('writes the file atomically and returns the ETag', async () => {
    const { f, seen } = fakeServer([{ status: 200, body: GOOD, etag: '"abc"' }]);
    const c = cfg();
    const r = await syncOnce(c, f);
    expect(r).toEqual({ status: 'updated', bytes: GOOD.length, etag: '"abc"' });
    expect(readFileSync(c.targetFile, 'utf8')).toBe(GOOD);
    expect(readdirSync(join(dir, 'AddOns', 'ForeverAHPlanner', 'Data'))).toEqual(['ForeverAHData.lua']); // no temp left
    expect(seen[0]!.get('authorization')).toBe('Bearer tok');
  });

  it('sends If-None-Match and leaves the file alone on 304', async () => {
    const c = { ...cfg(), etag: '"abc"' };
    mkdirSync(join(dir, 'AddOns', 'ForeverAHPlanner', 'Data'), { recursive: true });
    writeFileSync(c.targetFile, 'old');
    const { f, seen } = fakeServer([{ status: 304 }]);
    expect(await syncOnce(c, f)).toEqual({ status: 'unchanged' });
    expect(seen[0]!.get('if-none-match')).toBe('"abc"');
    expect(readFileSync(c.targetFile, 'utf8')).toBe('old');
  });

  it('never replaces good data with an error page or truncated body', async () => {
    const c = cfg();
    const { f } = fakeServer([{ status: 200, body: '<html>oops</html>' }, { status: 200, body: 'FAHP_Data = {' }]);
    await expect(syncOnce(c, f)).rejects.toBeInstanceOf(SyncError);
    await expect(syncOnce(c, f)).rejects.toBeInstanceOf(SyncError);
    expect(existsSync(c.targetFile)).toBe(false);
  });

  it('explains auth failures', async () => {
    const { f } = fakeServer([{ status: 401 }]);
    await expect(syncOnce(cfg(), f)).rejects.toThrow(/setup/);
  });
});

describe('data file check', () => {
  it('accepts generated files only', () => {
    expect(looksLikeDataFile(GOOD)).toBe(true);
    expect(looksLikeDataFile('')).toBe(false);
    expect(looksLikeDataFile('FAHP_Data = {')).toBe(false);
  });
});

describe('WoW folder detection', () => {
  it('finds _forever_-style flavor folders under a WoW root', () => {
    const root = join(dir, 'World of Warcraft');
    for (const d of ['_retail_', '_classic_', '_forever_']) mkdirSync(join(root, d), { recursive: true });
    expect(findForeverFolders([root, join(dir, 'missing')])).toEqual([join(root, '_forever_')]);
    expect(targetFileFor(join(root, '_forever_'))).toBe(join(root, '_forever_', 'Interface', 'AddOns', 'ForeverAHPlanner', 'Data', 'ForeverAHData.lua'));
  });
});
