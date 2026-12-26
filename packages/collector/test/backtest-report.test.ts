import { existsSync, mkdtempSync, readdirSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { afterEach, beforeEach, describe, expect, it } from 'vitest';
import { DAY, HOUR } from '@fahp/shared';
import type { BlizzardClient } from '../src/blizzard/client';
import { Collector, type CollectorConfig } from '../src/collector';
import { configSchema } from '../src/config';
import { getMeta, openDb } from '../src/db/db';
import { silentLogger } from '../src/log';
import { BUCKETS, SALE_METHODS, TREND_ESTIMATORS, type BacktestReport, type Bucket, type HorizonReport, type MethodRow, type Score } from '../src/metrics/backtest';
import { methodName, renderHtml } from '../src/metrics/backtest-page';
import { isPublished, selectPublishHouses } from '../src/publish/build';
import { REPORT_DIR, flags, loadReports, saveReport, verdicts } from '../src/metrics/backtest-report';

const T0 = Date.UTC(2026, 10, 20) / 1000;

const score = (gold: number): Record<Bucket, Score> =>
  Object.fromEntries(BUCKETS.map((b) => [b, { n: 100, typical: gold, mean: gold, bias: 0, gold }])) as Record<Bucket, Score>;
const row = (method: string, gold: number): MethodRow<Score> => ({ method, scores: score(gold) });

/** A one-house report: today's sale window at 0.40, a half-life at `hl`; today's price at 0.20, a trend at 0.195. */
function report(at: number, o: { hl?: number; multiplier?: number; r2Both?: number; cutoffs?: number; days?: number } = {}): BacktestReport {
  const horizon: HorizonReport = {
    days: o.days ?? 3,
    cutoffs: o.cutoffs ?? 5,
    sales: [
      { ...row('flat 14d', 0.4), sellThru: { n: 10, mae: 0.1 } },
      { ...row('half-life 4d', o.hl ?? 0.39), sellThru: { n: 10, mae: 0.1 } },
    ],
    price: [row('no trend (today)', 0.2), row('daily 7d policy', 0.195)],
    trend: [{ estimator: 'daily 7d', n: 100, multiplier: o.multiplier ?? -0.3, directionRight: 0.44, directionN: 50 }],
    risk: [{ estimator: 'daily 7d', n: 100, r2Vol: 0.07, r2Move: 0.07, r2Both: o.r2Both ?? 0.08 }],
  };
  return {
    generatedAt: at,
    options: { horizons: [3], minHistoryDays: 3, minFutureCoverage: 0.5, cap: 0.25, rising: 0.5 },
    houses: [{ key: 'rp-alliance', from: at - 20 * DAY, to: at, coveredDays: 20, items: 100, horizons: [horizon] }],
  };
}

/** Adds the new starting days' own scores to a report's horizon. */
function withFresh(r: BacktestReport, o: Parameters<typeof report>[1]): BacktestReport {
  const { days: _, ...fresh } = report(r.generatedAt, o).houses[0]!.horizons[0]!;
  r.houses[0]!.horizons[0]!.fresh = fresh;
  r.previousAt = r.generatedAt - 7 * DAY;
  return r;
}

describe('backtest findings', () => {
  it('needs two runs', () => {
    expect(flags([report(T0, { hl: 0.3 })])).toEqual([]);
  });

  it('flags a challenger that wins clearly twice running', () => {
    const found = flags([report(T0 + 7 * DAY, { hl: 0.3 }), report(T0, { hl: 0.35 })]);
    expect(found).toHaveLength(1);
    expect(found[0]).toMatch(/half-life 4d.*beat.*flat 14d.*30% vs 40%/);
  });

  it('ignores small wins, one-off wins and thin horizons', () => {
    expect(flags([report(T0 + 7 * DAY, { hl: 0.39 }), report(T0, { hl: 0.39 })])).toEqual([]);
    expect(flags([report(T0 + 7 * DAY, { hl: 0.3 }), report(T0, { hl: 0.45 })])).toEqual([]);
    expect(flags([report(T0 + 7 * DAY, { hl: 0.3, cutoffs: 2 }), report(T0, { hl: 0.3, cutoffs: 2 })])).toEqual([]);
  });

  it('judges every horizon the newest run scored, against the previous run where they share one', () => {
    // The newest run gained a 7-day horizon the previous lacked; it wins there too, so the win at
    // 3 days (shared) counts.
    const latest = report(T0 + 7 * DAY, { hl: 0.3 });
    latest.houses[0]!.horizons.push(report(T0 + 7 * DAY, { days: 7, hl: 0.3 }).houses[0]!.horizons[0]!);
    const found = flags([latest, report(T0, { hl: 0.35 })]);
    expect(found).toHaveLength(1);
    expect(found[0]).toMatch(/next 3 and 7 days: sale rate "half-life 4d"/);
    // Losing at the new 7-day horizon vetoes it, though the previous run never scored 7 days.
    const loses = report(T0 + 7 * DAY, { hl: 0.3 });
    loses.houses[0]!.horizons.push(report(T0 + 7 * DAY, { days: 7, hl: 0.4 }).houses[0]!.horizons[0]!);
    expect(flags([loses, report(T0, { hl: 0.35 })])).toEqual([]);
    // No shared horizon: nothing to compare.
    expect(flags([report(T0 + 7 * DAY, { days: 7, hl: 0.3 }), report(T0, { hl: 0.3 })])).toEqual([]);
  });

  it('needs the win on the new starting days alone, and enough of them', () => {
    const latest = (o: Parameters<typeof report>[1]) => withFresh(report(T0 + 7 * DAY, { hl: 0.3, r2Both: 0.12 }), o);
    const before = report(T0, { hl: 0.35, r2Both: 0.12 });
    const found = flags([latest({ hl: 0.32, r2Both: 0.12, cutoffs: 7 }), before]);
    expect(found).toHaveLength(2);
    expect(found[0]).toMatch(/30% vs 40% at 3 days; 32% vs 40% on the 7 new starting days alone/);
    // The older days carried the win: no finding.
    expect(flags([latest({ hl: 0.39, r2Both: 0.08, cutoffs: 7 }), before])).toEqual([]);
    // Too few new days (a rerun soon after): the second run is the first one's days again.
    const rerun = [latest({ hl: 0.3, r2Both: 0.12, cutoffs: 2 }), before];
    expect(flags(rerun)).toEqual([]);
    expect(verdicts(rerun[0]!.houses[0]!, before.houses[0]!)).toMatchObject([{ question: 'window', status: 'once', before: 'none' }, {}, {}, {}]);
  });

  it('never flags a method the previous run did not score', () => {
    const latest = report(T0 + 7 * DAY, { hl: 0.3 });
    latest.houses[0]!.horizons[0]!.sales.push({ ...row('flat 14d shrink 2', 0.2), sellThru: { n: 10, mae: 0.1 } });
    const found = flags([latest, report(T0, { hl: 0.35 })]);
    expect(found).toHaveLength(1);
    expect(found[0]).toMatch(/half-life 4d/);
  });

  it('judges the window and the shrink apart, so a shrunk window takes no credit for its window', () => {
    const add = (r: BacktestReport, method: string, gold: number) => {
      r.houses[0]!.horizons[0]!.sales.push({ ...row(method, gold), sellThru: { n: 10, mae: 0.1 } });
      return r;
    };
    const runs = [report(T0 + 7 * DAY, { hl: 0.3 }), report(T0, { hl: 0.35 })].map((r) => add(add(r, 'half-life 4d shrink 1', 0.25), 'flat 14d shrink 1', 0.399));
    expect(flags(runs)).toEqual([expect.stringContaining('"half-life 4d" beat')]);
    const [window, shrink] = verdicts(runs[0]!.houses[0]!, runs[1]!.houses[0]!);
    expect(window).toMatchObject({ question: 'window', status: 'change', method: 'half-life 4d' });
    expect(shrink).toMatchObject({ question: 'shrink', status: 'keep', method: 'flat 14d shrink 1' });
  });

  it('says why a winner is not a change yet', () => {
    const latest = report(T0 + 7 * DAY, { hl: 0.3 }).houses[0]!;
    const window = (previous?: BacktestReport) => verdicts(latest, previous?.houses[0]).find((v) => v.question === 'window');
    expect(window()).toMatchObject({ status: 'once', before: 'none' });
    expect(window(report(T0, { hl: 0.39 }))).toMatchObject({ status: 'once', before: [3] });
    const older = report(T0);
    older.houses[0]!.horizons[0]!.sales.pop();
    expect(window(older)).toMatchObject({ status: 'once', before: 'unscored' });
    expect(window(report(T0, { hl: 0.35 }))).toMatchObject({ status: 'change', before: [] });
  });

  it('flags trends that continue and moves that explain risk', () => {
    const found = flags([report(T0 + 7 * DAY, { multiplier: 0.5, r2Both: 0.12 }), report(T0, { multiplier: 0.4, r2Both: 0.1 })]);
    expect(found.some((f) => /continue their trend/.test(f))).toBe(true);
    expect(found.some((f) => /beyond vol/.test(f))).toBe(true);
  });
});

describe('backtest reports', () => {
  let dir: string;
  beforeEach(() => {
    dir = mkdtempSync(join(tmpdir(), 'fahp-bt-'));
  });
  afterEach(() => rmSync(dir, { recursive: true, force: true }));

  it('keeps the newest reports and loads them newest first', () => {
    for (let i = 0; i < 4; i++) saveReport(dir, report(T0 + i * 7 * DAY), 3);
    expect(readdirSync(join(dir, REPORT_DIR))).toHaveLength(3);
    const loaded = loadReports(dir);
    expect(loaded.map((r) => r.generatedAt)).toEqual([T0 + 21 * DAY, T0 + 14 * DAY, T0 + 7 * DAY]);
  });

  const older = report(T0, { hl: 0.35 });

  it('renders a verdict per question, the reason, and the numbers', () => {
    const html = renderHtml([report(T0 + 7 * DAY, { hl: 0.3 }), older]);
    expect(html).toContain('<title>Forecast backtest</title>');
    expect(html).toContain('<strong>Ready to change:</strong> how past sales are averaged (Alliance).');
    expect(html).toMatch(/An average where recent days count more \(half-life 4 days\)<\/strong> misses by 25% less than today/);
    expect(html).toContain('It won in the run before too');
    expect(html).toContain('<code>half-life 4d</code>'); // the log's and the JSON's name for it
    expect(html).toContain(`href="backtest.json?date=${new Date(T0 * 1000).toISOString().slice(0, 10)}"`);
    expect(renderHtml([])).toContain('No backtest has run yet');
  });

  it('words promising and hopeless candidates', () => {
    const promising = renderHtml([report(T0 + 7 * DAY, { hl: 0.3 }), report(T0)]);
    expect(promising).toContain('<strong>Nothing is ready to change.</strong> <strong>Promising, needs another run:</strong> how past sales are averaged (Alliance).');
    expect(promising).toContain('In the run before, it fell short at 3 days ahead; it has to win twice.');
    expect(renderHtml([report(T0 + 7 * DAY, { hl: 0.3 })])).toContain('There is no earlier run to back it up yet.');
    const worse = renderHtml([report(T0 + 7 * DAY, { hl: 0.5 }), report(T0)]);
    expect(worse).toContain("Nothing beats today's. The closest was an average where recent days count more (half-life 4 days): 25% worse at 3 days.");
    // Too little history to judge: says so, and shows no verdicts.
    const thin = renderHtml([report(T0 + 7 * DAY, { cutoffs: 2 })]);
    expect(thin).toContain('Not enough history to judge yet');
    expect(thin).not.toContain('The short version');
  });

  it('shows the new starting days alone', () => {
    expect(renderHtml([report(T0 + 7 * DAY, { hl: 0.3 }), older])).not.toContain('New days only');
    const split = renderHtml([withFresh(report(T0 + 7 * DAY, { hl: 0.3 }), { hl: 0.32, cutoffs: 7 }), older]);
    expect(split).toContain('tested from 5 starting days, 7 new');
    expect(split).toContain('new days: 20% less ✓');
    expect(split).toContain('<th>New days only</th>');
    const oldDays = renderHtml([withFresh(report(T0 + 7 * DAY, { hl: 0.3 }), { hl: 0.4, cutoffs: 7 }), older]);
    expect(oldDays).toContain('But not on the new days alone, so older days carried the win.');
    expect(oldDays).toContain('Nothing is ready to change');
    // No new starting day: a dash, not a perfect score.
    const none = withFresh(report(T0 + 7 * DAY), { cutoffs: 0 });
    for (const r of none.houses[0]!.horizons[0]!.fresh!.sales) r.scores.all = { n: 0, typical: 0, mean: 0, bias: 0, gold: 0 };
    expect(renderHtml([none, older])).not.toContain('<td>0%</td>');
  });

  it("folds away houses that aren't published", () => {
    const latest = report(T0 + 7 * DAY);
    latest.houses.push({ ...latest.houses[0]!, key: 'rp-horde' });
    const html = renderHtml([latest], { published: (k) => k !== 'rp-horde' });
    expect(html).toContain('<th>Alliance</th></tr>');
    expect(html).toContain('<details><summary>Horde</summary>');
    expect(renderHtml([latest])).toContain('<th>Alliance</th><th>Horde</th>');
    expect(renderHtml([latest], { published: () => false })).toContain('<th>Alliance</th><th>Horde</th>');
  });

  it('counts a ruleset\'s Blackwater house as published with its faction house', () => {
    const house = (key: string) => ({ key, ruleset: 'rp' }) as Parameters<typeof selectPublishHouses>[0][number];
    const all = ['rp-alliance', 'rp-horde', 'rp-blackwater'].map(house);
    expect(selectPublishHouses(all, ['rp-alliance']).map((h) => h.key)).toEqual(['rp-alliance', 'rp-blackwater']);
    expect(selectPublishHouses(all, [])).toHaveLength(3);
    // A configured house the map lacks brings nothing along.
    expect(selectPublishHouses(all, ['pvp-alliance'])).toEqual([]);
    expect(selectPublishHouses(all.slice(1), ['rp-alliance'])).toEqual([]);
    expect(isPublished('rp-horde', ['rp-alliance'])).toBe(false);
    expect(isPublished('pvp-blackwater', ['rp-alliance'])).toBe(false);
  });

  it('puts every method it scores into words', () => {
    for (const code of [...SALE_METHODS.map((m) => m.label), ...TREND_ESTIMATORS.flatMap((e) => ['', ' raw', ' shrunk', ' policy'].map((v) => e.label + v)), 'no trend (today)', 'value = latest mv', 'value = 72h median', 'value = mean of both']) {
      expect(methodName(code)).not.toMatch(/shrink|flat|policy|shrunk|raw|mv|\d[dh]\b/);
    }
  });
});

describe('weekly backtest in the collector', () => {
  let dir: string;
  beforeEach(() => {
    dir = mkdtempSync(join(tmpdir(), 'fahp-btc-'));
  });
  afterEach(() => rmSync(dir, { recursive: true, force: true }));

  it('runs over the newest backup once a week', async () => {
    const config: CollectorConfig = configSchema.parse({
      BLIZZARD_CLIENT_ID: 'x', BLIZZARD_CLIENT_SECRET: 'y', SYNC_TOKEN: 'z'.repeat(32),
      OUTPUT_DIR: join(dir, 'out'), BACKUP_DIR: join(dir, 'bk'),
    });
    // A backup with a few days of one selling item.
    const backup = openDb(join(dir, 'bk', 'fahp-2026-11-25.sqlite'));
    backup.prepare("INSERT INTO house (id, name, faction, area, ruleset, key, updated_at) VALUES (1, 'H', 'alliance', 4, 'rp', 'rp-alliance', 0)").run();
    for (let i = 1; i < 6 * 24; i++) {
      const h = T0 + i * HOUR;
      backup.prepare("INSERT INTO snapshot (house_id, feed, fetched_at, last_modified, auctions, items, diffed_seconds) VALUES (1, 'items', ?, ?, 1, 1, ?)").run(h + HOUR, h + HOUR, HOUR);
      backup.prepare("INSERT INTO item_hour (house_id, item_key, hour, mv, qty, listings) VALUES (1, '100', ?, 500, 5, 1)").run(h);
      backup.prepare("INSERT INTO sales_hour (house_id, item_key, hour, sold, ambiguous, events) VALUES (1, '100', ?, 1, 0, 1)").run(h);
    }
    backup.close();

    const db = openDb(':memory:');
    const collector = new Collector({ db, client: {} as BlizzardClient, config, log: silentLogger });
    const now = T0 + 6 * DAY;
    await collector.maybeBacktest(now);
    expect(getMeta(db, 'backtest_at')).toBe(String(now));
    const [r] = loadReports(config.OUTPUT_DIR);
    expect(r!.houses[0]!.key).toBe('rp-alliance');
    expect(r!.houses[0]!.horizons.length).toBeGreaterThan(0);

    // Not again within the week.
    rmSync(join(config.OUTPUT_DIR, REPORT_DIR), { recursive: true });
    await collector.maybeBacktest(now + 6 * DAY);
    expect(existsSync(join(config.OUTPUT_DIR, REPORT_DIR))).toBe(false);
    await collector.maybeBacktest(now + 7 * DAY);
    expect(loadReports(config.OUTPUT_DIR)).toHaveLength(1);
    // The next week's run is measured against the one before.
    await collector.maybeBacktest(now + 14 * DAY);
    const [newest] = loadReports(config.OUTPUT_DIR);
    expect(newest!.previousAt).toBe(now + 7 * DAY);
    expect(newest!.houses[0]!.horizons[0]!.fresh!.cutoffs).toBe(0); // the same backup again
  });

  it('is off at BACKTEST_DAYS=0 and waits for a backup', async () => {
    const base = { BLIZZARD_CLIENT_ID: 'x', BLIZZARD_CLIENT_SECRET: 'y', SYNC_TOKEN: 'z'.repeat(32), OUTPUT_DIR: join(dir, 'out'), BACKUP_DIR: join(dir, 'none') };
    for (const env of [{ ...base, BACKTEST_DAYS: '0' }, base]) {
      const db = openDb(':memory:');
      const c = new Collector({ db, client: {} as BlizzardClient, config: configSchema.parse(env), log: silentLogger });
      await c.maybeBacktest(T0);
      expect(getMeta(db, 'backtest_attempted_at')).toBeNull();
    }
  });
});
