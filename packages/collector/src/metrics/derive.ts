// Derived per-item metrics for one house, as written into the data file.

import { DAY, HOUR, clamp, dayStart, hourStart, itemRow, round, type ItemRow } from '@fahp/shared';
import type { DB } from '../db/db';

export const WINDOW_DAYS = 14;
export const HOURLY_WINDOW_DAYS = 30;
/** Window for mvMed, the median of hourly market values. */
export const MEDIAN_WINDOW_HOURS = 72;
/** Coverage after which confidence stops growing with more observed hours. */
const FULL_COVERAGE_HOURS = 7 * 24;
/** Sale events an item needs before its best selling hours are published. */
const MIN_EVENTS_FOR_HOURLY = 20;
const BEST_HOURS = 4;

export interface DeriveOptions {
  now: number;
  /** Multiplier on inferred sales (cancels and relists inflate them). */
  soldDiscount: number;
}

export interface HouseMetrics {
  snapshotAt: number;
  items: Record<string, ItemRow>;
  hourly: Record<string, number[]>;
}

interface DayRow {
  item_key: string;
  day: number;
  mv: number | null;
  sold: number;
  ambiguous: number;
  events: number;
}

const mean = (xs: number[]) => xs.reduce((s, x) => s + x, 0) / xs.length;

/** Hours of snapshot-diff coverage for a house since `from`, by feed, taking the worst feed. */
function coverageHours(db: DB, houseId: number, from: number): number {
  const rows = db.prepare(`
    SELECT feed, SUM(diffed_seconds) AS s FROM snapshot
    WHERE house_id = ? AND last_modified >= ? GROUP BY feed`).all(houseId, from) as { feed: string; s: number }[];
  if (!rows.length) return 0;
  return Math.min(...rows.map((r) => r.s)) / HOUR;
}

/** Covered seconds per UTC hour of day (interval midpoints), averaged over feeds. */
function coverageByHourOfDay(db: DB, houseId: number, from: number): number[] {
  const rows = db.prepare(`
    SELECT feed, last_modified AS lm, diffed_seconds AS d FROM snapshot
    WHERE house_id = ? AND last_modified >= ? AND diffed_seconds > 0`).all(houseId, from) as { feed: string; lm: number; d: number }[];
  const out = Array<number>(24).fill(0);
  const feeds = new Set(rows.map((r) => r.feed)).size || 1;
  for (const r of rows) {
    const hod = Math.floor(((r.lm - r.d / 2) % DAY) / HOUR);
    out[hod]! += r.d / feeds;
  }
  return out;
}

export function deriveHouse(db: DB, houseId: number, opts: DeriveOptions): HouseMetrics | null {
  const latestByFeed = db.prepare('SELECT feed, MAX(last_modified) AS lm FROM snapshot WHERE house_id = ? GROUP BY feed').all(houseId) as { feed: string; lm: number }[];
  if (!latestByFeed.length) return null;
  const snapshotAt = Math.max(...latestByFeed.map((r) => r.lm));
  const latestHour = Math.min(...latestByFeed.map((r) => hourStart(r.lm)));

  interface LatestRow {
    item_key: string; min_buyout: number | null; p10: number | null; p25: number | null; mv: number | null; qty: number;
  }
  const latest = new Map<string, LatestRow>();
  const latestRows = db.prepare(`
    SELECT item_key, min_buyout, p10, p25, mv, qty, MAX(hour) AS hour FROM item_hour
    WHERE house_id = ? AND hour >= ? GROUP BY item_key`).all(houseId, latestHour) as LatestRow[];
  for (const r of latestRows) latest.set(r.item_key, r);

  const today = dayStart(opts.now);
  const windowStart = today - (WINDOW_DAYS - 1) * DAY;
  const days = new Map<string, DayRow[]>();
  const dayRows = db.prepare(`
    SELECT item_key, day, mv, sold, ambiguous, events FROM item_day
    WHERE house_id = ? AND day >= ? ORDER BY day`).all(houseId, windowStart) as DayRow[];
  for (const r of dayRows) {
    let l = days.get(r.item_key);
    if (!l) days.set(r.item_key, (l = []));
    l.push(r);
  }

  const mvMed = medianHourlyMv(db, houseId, latestHour - (MEDIAN_WINDOW_HOURS - 1) * HOUR);
  const covHours = coverageHours(db, houseId, windowStart);
  const covDays = covHours / 24;
  const coverageFrac = Math.min(1, covHours / FULL_COVERAGE_HOURS);
  const d = opts.soldDiscount;

  const items: Record<string, ItemRow> = {};
  for (const key of new Set([...latest.keys(), ...days.keys()])) {
    const now = latest.get(key);
    const hist = days.get(key) ?? [];
    const mvSeries = hist.filter((h) => h.mv !== null);
    const mv = now?.mv ?? mvSeries[mvSeries.length - 1]?.mv ?? null;
    if (mv === null) continue; // no market in the window

    const series = mvSeries.map((h) => h.mv!);
    let trendPct = 0;
    if (series.length >= 4) {
      const recent = mvSeries.filter((h) => h.day >= today - 2 * DAY).map((h) => h.mv!);
      if (recent.length) trendPct = (mean(recent) / mean(series) - 1) * 100;
    }
    let vol = 0;
    if (series.length >= 3) {
      const m = mean(series);
      vol = m > 0 ? Math.sqrt(mean(series.map((x) => (x - m) ** 2))) / m : 0;
    }

    const sold = hist.reduce((s, h) => s + h.sold, 0);
    const ambiguous = hist.reduce((s, h) => s + h.ambiguous, 0);
    const events = hist.reduce((s, h) => s + h.events, 0);
    const soldPerDay = covDays >= 0.25 ? (sold / covDays) * d : 0;
    const sellThru = sold + ambiguous > 0 ? (d * sold) / (sold + ambiguous) : 0;
    const conf = coverageFrac * (1 - Math.exp(-events / 10));

    items[key] = itemRow({
      mv,
      min: now?.min_buyout ?? 0,
      qty: now?.qty ?? 0,
      soldPerDay: round(soldPerDay, 2),
      sellThru: round(clamp(sellThru, 0, 1), 3),
      trendPct: round(trendPct, 1),
      vol: round(vol, 3),
      conf: round(clamp(conf, 0, 1), 2),
      // Depth of the cheap end of the order book, so the planner can size buys. 0 when the
      // item is not listed now (like min).
      p10: now?.p10 ?? 0,
      p25: now?.p25 ?? 0,
      mvMed: mvMed.get(key) ?? mv,
    });
  }

  return { snapshotAt, items, hourly: bestHours(db, houseId, opts.now, items) };
}

/**
 * Median of each item's hourly market value since `from`. Robust to a snapshot where the cheap
 * supply sold out and only an overpriced listing is left, which drags the latest mv far above
 * what the item sells for.
 */
function medianHourlyMv(db: DB, houseId: number, from: number): Map<string, number> {
  const series = new Map<string, number[]>();
  const rows = db.prepare('SELECT item_key, mv FROM item_hour WHERE house_id = ? AND hour >= ? AND mv IS NOT NULL').iterate(houseId, from) as Iterable<{
    item_key: string; mv: number;
  }>;
  for (const r of rows) {
    let l = series.get(r.item_key);
    if (!l) series.set(r.item_key, (l = []));
    l.push(r.mv);
  }
  const out = new Map<string, number>();
  for (const [key, l] of series) {
    l.sort((a, b) => a - b);
    const m = l.length >> 1;
    out.set(key, l.length % 2 ? l[m]! : Math.round((l[m - 1]! + l[m]!) / 2));
  }
  return out;
}

/** Best UTC hours to sell: sales per covered hour, for items with enough observed sales. */
function bestHours(db: DB, houseId: number, now: number, items: Record<string, ItemRow>): Record<string, number[]> {
  const from = hourStart(now) - HOURLY_WINDOW_DAYS * DAY;
  const cov = coverageByHourOfDay(db, houseId, from);
  const rows = db.prepare(`
    SELECT item_key, (hour % 86400) / 3600 AS hod, SUM(sold) AS sold, SUM(events) AS events
    FROM sales_hour WHERE house_id = ? AND hour >= ? GROUP BY item_key, hod`).all(houseId, from) as {
    item_key: string; hod: number; sold: number; events: number;
  }[];

  const byItem = new Map<string, { hod: number; rate: number; events: number }[]>();
  for (const r of rows) {
    if (!(r.item_key in items) || r.sold <= 0) continue;
    const covered = cov[r.hod]! / HOUR;
    if (covered < 1) continue;
    let l = byItem.get(r.item_key);
    if (!l) byItem.set(r.item_key, (l = []));
    l.push({ hod: r.hod, rate: r.sold / covered, events: r.events });
  }

  const out: Record<string, number[]> = {};
  for (const [key, hours] of byItem) {
    if (hours.reduce((s, h) => s + h.events, 0) < MIN_EVENTS_FOR_HOURLY) continue;
    out[key] = hours.sort((a, b) => b.rate - a.rate || a.hod - b.hod).slice(0, BEST_HOURS).map((h) => h.hod);
  }
  return out;
}
