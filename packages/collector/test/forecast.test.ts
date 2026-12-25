import { describe, expect, it } from 'vitest';
import { DAY, HOUR } from '@fahp/shared';
import { openDb, type DB } from '../src/db/db';
import { houseCoverage, runBacktest } from '../src/metrics/backtest';
import {
  type CoveredHour,
  type PricePoint,
  appliedSlope,
  coveredDays,
  dailyTrend,
  dailyVol,
  hourWeight,
  hourlyTrend,
  project,
  saleRate,
  shrinkRate,
  trendSpread,
} from '../src/metrics/forecast';

const T0 = Date.UTC(2026, 10, 20) / 1000; // midnight UTC

/** Deterministic noise in [-1, 1]. */
function noise(seed: number): () => number {
  let s = seed;
  return () => {
    s = (s * 1103515245 + 12345) % 2147483648;
    return (s / 2147483648) * 2 - 1;
  };
}

const fullCoverage = (from: number, hours: number): CoveredHour[] =>
  Array.from({ length: hours }, (_, i) => ({ hour: from + i * HOUR, seconds: HOUR }));

describe('sale windows', () => {
  it('weights hours flat or by half-life', () => {
    expect(hourWeight({ kind: 'flat', days: 14 }, 13.9)).toBe(1);
    expect(hourWeight({ kind: 'flat', days: 14 }, 14)).toBe(0);
    expect(hourWeight({ kind: 'halfLife', days: 4, maxDays: 28 }, 4)).toBeCloseTo(0.5);
    expect(hourWeight({ kind: 'halfLife', days: 4, maxDays: 28 }, 28)).toBe(0);
    expect(hourWeight({ kind: 'flat', days: 14 }, -0.1)).toBe(0);
  });

  it('divides weighted sales by weighted coverage', () => {
    const now = T0 + 4 * DAY;
    const cov = fullCoverage(T0, 4 * 24);
    // 1 sold an hour for the first 3 days, 0.25 an hour on the last day.
    const sales = cov.map((c, i) => ({ hour: c.hour, sold: i < 72 ? 1 : 0.25, ambiguous: 1, events: 1 }));
    const flat = { kind: 'flat', days: 14 } as const;
    const flatRate = saleRate(sales, now, flat, coveredDays(cov, now, flat));
    expect(flatRate.perDay).toBeCloseTo((72 + 6) / 4);
    const hl = { kind: 'halfLife', days: 1, maxDays: 28 } as const;
    const hlRate = saleRate(sales, now, hl, coveredDays(cov, now, hl));
    // Leans toward the recent 6 a day.
    expect(hlRate.perDay).toBeLessThan(flatRate.perDay);
    expect(hlRate.perDay).toBeGreaterThan(6);
    expect(flatRate.sellThru).toBeCloseTo(78 / (78 + 96));
  });

  it('shrinks thin items\' rates toward zero, busy ones barely', () => {
    expect(shrinkRate(2, 1, 1)).toBe(1);
    expect(shrinkRate(2, 99, 1)).toBeCloseTo(1.98);
    expect(shrinkRate(2, 3, 0)).toBe(2);
    expect(shrinkRate(2, 0, 1)).toBe(2);
  });

  it('ignores sales and coverage from `now` on', () => {
    const cov = fullCoverage(T0, 48);
    const sales = cov.map((c) => ({ hour: c.hour, sold: 1, ambiguous: 0, events: 1 }));
    const w = { kind: 'flat', days: 14 } as const;
    const now = T0 + DAY;
    expect(coveredDays(cov, now, w)).toBeCloseTo(1);
    expect(saleRate(sales, now, w, coveredDays(cov, now, w)).perDay).toBeCloseTo(24);
  });
});

describe('price trends', () => {
  const series = (slope: number, days: number, amp: number, seed = 7): PricePoint[] => {
    const r = noise(seed);
    return Array.from({ length: days * 24 }, (_, i) => ({ hour: T0 + i * HOUR, mv: Math.round(10000 * Math.exp((slope * i) / 24 + amp * r())) }));
  };

  it('recovers a falling trend from hourly prices', () => {
    const t = hourlyTrend(series(-0.05, 14, 0.05), T0 + 14 * DAY, 14)!;
    expect(t.slope).toBeCloseTo(-0.05, 2);
    expect(t.se).toBeLessThan(0.01);
    expect(t.n).toBe(14 * 24);
  });

  it('recovers a trend from daily medians', () => {
    const t = dailyTrend(series(0.03, 14, 0.1), T0 + 14 * DAY, 14)!;
    expect(t.slope).toBeCloseTo(0.03, 2);
    expect(t.n).toBe(14);
  });

  it('needs enough points and span', () => {
    expect(hourlyTrend(series(0, 14, 0.05).slice(0, 10), T0 + 14 * DAY, 14)).toBeNull();
    expect(dailyTrend(series(0, 2, 0.05), T0 + 2 * DAY, 14)).toBeNull();
  });

  it('widens the standard error for correlated hours', () => {
    // A slow wave around a flat price: neighbouring hours share their error.
    const wave: PricePoint[] = Array.from({ length: 7 * 24 }, (_, i) => ({ hour: T0 + i * HOUR, mv: Math.round(10000 * Math.exp(0.1 * Math.sin(i / 10))) }));
    const t = hourlyTrend(wave, T0 + 7 * DAY, 7)!;
    expect(Math.abs(t.slope) / t.se).toBeLessThan(3);
  });

  it('estimates the spread of real trends net of noise', () => {
    const slopes = Array.from({ length: 200 }, (_, i) => (i % 2 ? 0.1 : -0.1));
    expect(trendSpread(slopes, slopes.map(() => 0))).toBeCloseTo(0.01);
    expect(trendSpread(slopes, slopes.map(() => 0.1))).toBe(0);
    expect(trendSpread([], [])).toBe(0);
  });

  it('measures volatility of daily means like the data file', () => {
    const pts: PricePoint[] = [];
    [100, 200, 300].forEach((mv, d) => {
      for (let h = 0; h < 24; h++) pts.push({ hour: T0 + d * DAY + h * HOUR, mv });
    });
    expect(dailyVol(pts, T0 + 3 * DAY, 14)).toBeCloseTo(Math.sqrt(20000 / 3) / 200);
    expect(dailyVol(pts.slice(0, 48), T0 + 3 * DAY, 14)).toBeNull();
  });

  it('shrinks noisy slopes, halves rising ones and caps the change', () => {
    const t = { slope: 0.1, se: 0.1, n: 100 };
    expect(appliedSlope(t, { spread: null, rising: 1 })).toBeCloseTo(0.1);
    expect(appliedSlope(t, { spread: 0.01, rising: 1 })).toBeCloseTo(0.05);
    expect(appliedSlope(t, { spread: 0.01, rising: 0.5 })).toBeCloseTo(0.025);
    expect(appliedSlope({ ...t, slope: -0.1 }, { spread: 0.01, rising: 0.5 })).toBeCloseTo(-0.05);
    expect(project(1000, { slope: -1, se: 0, n: 100 }, 3, { spread: null, rising: 1, cap: 0.25 })).toBeCloseTo(750);
    expect(project(1000, null, 3, { spread: null, rising: 1, cap: 0.25 })).toBe(1000);
  });
});

describe('backtest', () => {
  /** A house with `days` of hourly snapshots: a steady seller and an item whose price falls 5% a day. */
  function seed(days: number): DB {
    const db = openDb(':memory:');
    db.prepare("INSERT INTO house (id, name, faction, area, ruleset, key, updated_at) VALUES (1, 'H', 'alliance', 4, 'rp', 'rp-alliance', 0)").run();
    const snap = db.prepare("INSERT INTO snapshot (house_id, feed, fetched_at, last_modified, auctions, items, diffed_seconds) VALUES (1, ?, ?, ?, 1, 1, ?)");
    const hour = db.prepare('INSERT INTO item_hour (house_id, item_key, hour, mv, qty, listings) VALUES (1, ?, ?, ?, 10, 1)');
    const sale = db.prepare('INSERT INTO sales_hour (house_id, item_key, hour, sold, ambiguous, events) VALUES (1, ?, ?, ?, ?, ?)');
    const r = noise(3);
    for (let i = 0; i < days * 24; i++) {
      const h = T0 + i * HOUR;
      for (const feed of ['items', 'commodities']) snap.run(feed, h + HOUR, h + HOUR, i ? HOUR : 0);
      if (i === 0) continue;
      hour.run('100', h, 5000);
      sale.run('100', h, 2, 1, 2);
      hour.run('200', h, Math.round(10000 * Math.exp((-0.05 * i) / 24 + 0.02 * r())));
      sale.run('200', h, 1, 0, 1);
    }
    return db;
  }

  it('takes the worst feed per hour', () => {
    const db = seed(2);
    db.prepare("UPDATE snapshot SET diffed_seconds = 0 WHERE feed = 'items' AND last_modified = ?").run(T0 + 6 * HOUR);
    const cov = houseCoverage(db, 1);
    expect(cov.find((c) => c.hour === T0 + 5 * HOUR)).toBeUndefined();
    expect(cov.find((c) => c.hour === T0 + 6 * HOUR)?.seconds).toBe(HOUR);
  });

  it('scores a steady seller as exact and finds the falling price', async () => {
    const report = await runBacktest(seed(10), { horizons: [1, 3] }, T0 + 10 * DAY);
    const h = report.houses[0]!;
    expect(h.key).toBe('rp-alliance');
    expect(h.items).toBe(2);
    const one = h.horizons.find((x) => x.days === 1)!;
    expect(one.cutoffs).toBeGreaterThanOrEqual(5);
    const flat14 = one.sales.find((r) => r.method === 'flat 14d')!;
    expect(flat14.scores.all.typical).toBeLessThan(0.01);
    expect(flat14.sellThru.mae).toBeLessThan(0.2);
    // Shrunk candidates are scored too, and only ever lower the forecast.
    const shrunk = one.sales.find((r) => r.method === 'flat 14d shrink 4')!;
    expect(one.sales.map((r) => r.method)).toContain('half-life 3d shrink 1');
    expect(shrunk.scores.all.bias).toBeLessThanOrEqual(flat14.scores.all.bias);
    expect(shrunk.sellThru).toEqual(flat14.sellThru);
    const none = one.price.find((r) => r.method === 'no trend (today)')!;
    const trend = one.price.find((r) => r.method === 'hourly 7d raw')!;
    expect(none.scores.all.bias).toBeGreaterThan(0); // a falling price is overestimated without a trend
    expect(trend.scores.all.mean).toBeLessThan(none.scores.all.mean);
    // The falling item's trend continued.
    expect(one.trend.find((t) => t.estimator === 'hourly 7d')!.multiplier).toBeGreaterThan(0.5);
    expect(one.price.map((r) => r.method)).toContain('value = latest mv');
    expect(one.risk).toHaveLength(5);
  });

  it('scores the starting days the previous run could not apart', async () => {
    const options = { horizons: [1, 3] };
    const previous = await runBacktest(seed(10), options, T0 + 10 * DAY);
    const plain = await runBacktest(seed(17), options, T0 + 17 * DAY);
    const latest = await runBacktest(seed(17), { ...options, previous }, T0 + 17 * DAY);
    expect(plain.houses[0]!.horizons.every((h) => h.fresh === undefined)).toBe(true);
    expect(previous.previousAt).toBeUndefined();
    expect(latest.previousAt).toBe(T0 + 10 * DAY);
    for (const days of [1, 3]) {
      const at = (r: typeof latest) => r.houses[0]!.horizons.find((h) => h.days === days)!;
      const [old, all, whole] = [at(previous), at(latest), at(plain)];
      const fresh = all.fresh!;
      expect(fresh.cutoffs).toBe(7);
      expect(old.cutoffs + fresh.cutoffs).toBe(all.cutoffs);
      expect(all.cutoffs).toBe(whole.cutoffs);
      // Old and new days add up to the whole, and splitting them leaves the whole's scores as they were.
      const total = (h: typeof fresh, i: number) => h.price[i]!.scores.all.n * Math.log1p(h.price[i]!.scores.all.mean);
      all.price.forEach((_, i) => expect(total(old, i) + total(fresh, i)).toBeCloseTo(total(all, i), 8));
      all.sales.forEach((r, i) => {
        expect(r.scores.all.typical).toBe(whole.sales[i]!.scores.all.typical);
        expect(r.scores.all.gold).toBeCloseTo(whole.sales[i]!.scores.all.gold, 10);
        expect(r.sellThru.mae).toBeCloseTo(whole.sales[i]!.sellThru.mae, 10);
      });
      all.trend.forEach((r, i) => expect(r.multiplier).toBeCloseTo(whole.trend[i]!.multiplier, 10));
      all.risk.forEach((r, i) => expect(r.r2Both).toBeCloseTo(whole.risk[i]!.r2Both, 8));
    }
  });

  it('has no new starting days when nothing was added since the previous run', async () => {
    const previous = await runBacktest(seed(10), { horizons: [1] }, T0 + 10 * DAY);
    const again = await runBacktest(seed(10), { horizons: [1], previous }, T0 + 10 * DAY + HOUR);
    expect(again.houses[0]!.horizons[0]!.fresh!.cutoffs).toBe(0);
    expect(again.houses[0]!.horizons[0]!.cutoffs).toBe(previous.houses[0]!.horizons[0]!.cutoffs);
  });

  it('reports no horizons without enough history', async () => {
    const report = await runBacktest(seed(2), {}, T0 + 2 * DAY);
    expect(report.houses[0]!.horizons).toEqual([]);
  });
});
