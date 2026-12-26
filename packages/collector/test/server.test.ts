import { mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import type { AddressInfo } from 'node:net';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import type { Server } from 'node:http';
import { afterAll, beforeAll, describe, expect, it } from 'vitest';
import type { Status } from '../src/collector';
import { silentLogger } from '../src/log';
import { saveReport } from '../src/metrics/backtest-report';
import { createAppServer } from '../src/server';

const TOKEN = 't'.repeat(40);
let dir: string;
let server: Server;
let base: string;
const status: Status = {
  startedAt: 0, lastPollAt: 100, lastPollUpdatedFeeds: 2, lastPublishAt: 1000, lastPublishBytes: 10, halted: null, feedErrors: {},
  recipeSources: { commit: null, acceptedAt: null, checkedAt: null, held: null },
  clientTables: { build: '1.60.1.71542', held: null },
};

beforeAll(async () => {
  dir = mkdtempSync(join(tmpdir(), 'fahp-srv-'));
  server = createAppServer({ outputDir: dir, syncToken: TOKEN, status: () => status, log: silentLogger, staleAfterSeconds: 3600, now: () => 1500 });
  await new Promise<void>((r) => server.listen(0, '127.0.0.1', r));
  base = `http://127.0.0.1:${(server.address() as AddressInfo).port}`;
});

afterAll(() => {
  server.close();
  rmSync(dir, { recursive: true, force: true });
});

const auth = { Authorization: `Bearer ${TOKEN}` };

describe('server', () => {
  it('requires the bearer token', async () => {
    expect((await fetch(`${base}/v1/addon-data.lua`)).status).toBe(401);
    expect((await fetch(`${base}/v1/addon-data.lua`, { headers: { Authorization: 'Bearer nope' } })).status).toBe(401);
  });

  it('returns 503 before anything is published', async () => {
    expect((await fetch(`${base}/v1/addon-data.lua`, { headers: auth })).status).toBe(503);
  });

  it('serves the file with an ETag and honors If-None-Match', async () => {
    writeFileSync(join(dir, 'ForeverAHData.lua'), 'FAHP_Data = {}\n');
    const r1 = await fetch(`${base}/v1/addon-data.lua`, { headers: auth });
    expect(r1.status).toBe(200);
    expect(await r1.text()).toBe('FAHP_Data = {}\n');
    const etag = r1.headers.get('etag')!;
    expect(etag).toMatch(/^"[0-9a-f]{32}"$/);

    const r2 = await fetch(`${base}/v1/addon-data.lua`, { headers: { ...auth, 'If-None-Match': etag } });
    expect(r2.status).toBe(304);

    writeFileSync(join(dir, 'ForeverAHData.lua'), 'FAHP_Data = {version=1}\n');
    const r3 = await fetch(`${base}/v1/addon-data.lua`, { headers: { ...auth, 'If-None-Match': etag } });
    expect(r3.status).toBe(200);
    expect(r3.headers.get('etag')).not.toBe(etag);
  });

  it('reports health without auth', async () => {
    const r = await fetch(`${base}/healthz`);
    expect(r.status).toBe(200);
    expect(await r.json()).toMatchObject({ ok: true, stale: false });
    status.halted = 'shape mismatch';
    expect((await fetch(`${base}/healthz`)).status).toBe(503);
    status.halted = null;
  });

  it('serves the backtest page and report without auth', async () => {
    const empty = await fetch(`${base}/backtest`);
    expect(empty.status).toBe(200);
    expect(await empty.text()).toContain('No backtest has run yet');
    expect((await fetch(`${base}/backtest.json`)).status).toBe(404);

    saveReport(dir, { generatedAt: 1000, options: { horizons: [1], minHistoryDays: 3, minFutureCoverage: 0.5, cap: 0.25, rising: 0.5 }, houses: [] });
    const page = await fetch(`${base}/backtest`);
    expect(page.headers.get('content-type')).toMatch(/text\/html/);
    expect(await page.text()).toContain('Run of 1 Jan 1970');
    const json = await fetch(`${base}/backtest.json`);
    expect(json.status).toBe(200);
    expect(await json.json()).toMatchObject({ generatedAt: 1000 });

    // ?ruleset= reaches the page.
    const h = { from: 0, to: 0, coveredDays: 1, items: 0, horizons: [] };
    saveReport(dir, { generatedAt: 1000, options: { horizons: [1], minHistoryDays: 3, minFutureCoverage: 0.5, cap: 0.25, rising: 0.5 }, houses: [{ key: 'rp-alliance', ...h }] });
    expect(await (await fetch(`${base}/backtest?ruleset=normal`)).text()).toContain('No backtest for Normal yet');
    expect(await (await fetch(`${base}/backtest`)).text()).not.toContain('No backtest for');

    // An earlier run by date; the newest without one.
    saveReport(dir, { generatedAt: 1000 + 7 * 86400, options: { horizons: [1], minHistoryDays: 3, minFutureCoverage: 0.5, cap: 0.25, rising: 0.5 }, houses: [] });
    expect(await (await fetch(`${base}/backtest.json`)).json()).toMatchObject({ generatedAt: 1000 + 7 * 86400 });
    expect(await (await fetch(`${base}/backtest.json?date=1970-01-01`)).json()).toMatchObject({ generatedAt: 1000 });
    expect((await fetch(`${base}/backtest.json?date=1999-01-01`)).status).toBe(404);
  });

  it('404s unknown paths', async () => {
    expect((await fetch(`${base}/v1/other`, { headers: auth })).status).toBe(404);
  });
});
