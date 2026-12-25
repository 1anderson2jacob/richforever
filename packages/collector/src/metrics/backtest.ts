// Backtest: replay the collector's history as if it were an earlier day, forecast what happened
// next with each candidate method, and score the forecasts against what did happen. Used to tune
// the sale-rate window and the price trend (docs/spec.md, "Forecast backtest").
//
// At each UTC midnight T with enough history before it, for each horizon H (days):
// - Sales: each window's sale rate before T (some also shrunk toward zero for thin items), times
//   the covered days in [T, T+H), against the units sold in [T, T+H).
//   Error = ln((forecast + 1) / (actual + 1)).
// - Sell-through: each window's sold / (sold + ambiguous) against [T, T+H)'s.
// - Price: a value at T (the planner's: the lower of the latest market value and its 72 h
//   median; or another choice), possibly carried H/2 days along a trend, against the median
//   hourly market value in [T, T+H). Error = ln(forecast / actual).
// - Trend diagnostics: whether a fitted trend continues (the multiplier on it that best fits the
//   change that followed: 1 continues, 0 says nothing, below 0 reverses), and whether the size
//   of a recent move explains the size of price errors beyond volatility (vol), which risk
//   already uses.
// Items count at T when they had at least one sale event in the 14 days before it: the planner
// only sells items with a sale rate. They are grouped by those sale events (thin to busy), and
// every group also gets a gold-weighted error (weight: value x units sold in those 14 days).
//
// Each run replays the whole history, so most of its starting days were in the run before too. Given
// that run's report, the starting days it could not score yet (T+H past the end of its data) are
// also scored on their own (`fresh`), so two runs agreeing means two sets of starting days. Their
// outcomes still overlap a little: the first new windows share up to H-1 days with the last old ones.
//
// Memory stays flat as history grows: errors go into fixed histograms (medians to 0.2%), and
// the trend spread is found in a first pass over the items, so nothing is kept per item.

import { DAY, HOUR, dayStart, hourStart } from '@fahp/shared';
import type { DB } from '../db/db';
import {
  type CoveredHour,
  type PricePoint,
  type ProjectOptions,
  type SaleHour,
  type SaleWindow,
  type Trend,
  coveredDays,
  dailyTrend,
  dailyVol,
  hourlyTrend,
  median,
  project,
  saleRate,
  shrinkRate,
  trendSpread,
  windowLabel,
} from './forecast';

/** The sale window the data file publishes today; the others are challengers. */
export const CURRENT_SALE_WINDOW = 'flat 14d';
/** The price method the planner uses today. */
export const CURRENT_PRICE_METHOD = 'no trend (today)';

export const SALE_WINDOWS: SaleWindow[] = [
  { kind: 'flat', days: 14 },
  { kind: 'flat', days: 7 },
  { kind: 'flat', days: 3 },
  ...[1, 2, 3, 4, 6, 8].map((days): SaleWindow => ({ kind: 'halfLife', days, maxDays: 28 })),
];

/** Pseudo-events k in rate x events / (events + k) (forecast.ts shrinkRate), each tried on these windows. */
const SALE_SHRINKS = [1, 2, 4];
const SHRUNK_WINDOWS = ['flat 14d', 'half-life 3d'];

/** Every sale-rate candidate: each window as is, then the shrunk ones. */
export const SALE_METHODS: { label: string; window: number; shrink: number }[] = [
  ...SALE_WINDOWS.map((w, i) => ({ label: windowLabel(w), window: i, shrink: 0 })),
  ...SHRUNK_WINDOWS.flatMap((label) => {
    const window = SALE_WINDOWS.findIndex((w) => windowLabel(w) === label);
    return SALE_SHRINKS.map((k) => ({ label: `${label} shrink ${k}`, window, shrink: k }));
  }),
];

interface Estimator {
  label: string;
  fit: (points: readonly PricePoint[], now: number) => Trend | null;
}

export const TREND_ESTIMATORS: Estimator[] = [
  { label: 'hourly 3d', fit: (p, t) => hourlyTrend(p, t, 3) },
  { label: 'hourly 7d', fit: (p, t) => hourlyTrend(p, t, 7) },
  { label: 'hourly 14d', fit: (p, t) => hourlyTrend(p, t, 14) },
  { label: 'daily 7d', fit: (p, t) => dailyTrend(p, t, 7) },
  { label: 'daily 14d', fit: (p, t) => dailyTrend(p, t, 14) },
];

/** Ways to pick the value at T, scored without a trend. The first is the planner's. */
const VALUES: { label: string; pick: (latest: number, med: number) => number }[] = [
  { label: CURRENT_PRICE_METHOD, pick: (l, m) => Math.min(l, m) },
  { label: 'value = latest mv', pick: (l) => l },
  { label: 'value = 72h median', pick: (_, m) => m },
  { label: 'value = mean of both', pick: (l, m) => Math.sqrt(l * m) },
];

/** How each estimator's slope is applied: as fitted, shrunk by its noise, and shrunk with rising trends at `rising`. */
const VARIANTS = ['raw', 'shrunk', 'policy'] as const;
type Variant = (typeof VARIANTS)[number];

export const BUCKETS = ['all', '1-4', '5-24', '25+'] as const;
export type Bucket = (typeof BUCKETS)[number];
const bucketOf = (events: number): Bucket => (events < 5 ? '1-4' : events < 25 ? '5-24' : '25+');

/** Errors as factors: typical = exp(median |error|) - 1, mean = exp(mean |error|) - 1, bias = exp(mean error) - 1. */
export interface Score {
  n: number;
  typical: number;
  mean: number;
  bias: number;
  /** Gold-weighted mean |error|, as a factor like `mean`. */
  gold: number;
}

export interface SellThruScore {
  n: number;
  /** Mean |forecast - actual|, weighted by the auctions that left the AH in [T, T+H). */
  mae: number;
}

export interface MethodRow<S> {
  method: string;
  scores: Record<Bucket, S>;
}

export interface TrendDiagnostic {
  estimator: string;
  n: number;
  /** Least-squares multiplier on the projected change that best fits the change that followed. */
  multiplier: number;
  /** Share of clear moves (both over 2%) whose direction the trend got right. */
  directionRight: number;
  directionN: number;
}

export interface RiskDiagnostic {
  estimator: string;
  n: number;
  /** Share of the spread in |price error| explained by vol alone, the move alone, and both. */
  r2Vol: number;
  r2Move: number;
  r2Both: number;
}

/** Every method's scores at one horizon, over a set of starting days. */
export interface HorizonScores {
  /** Starting days scored. */
  cutoffs: number;
  sales: (MethodRow<Score> & { sellThru: SellThruScore })[];
  price: MethodRow<Score>[];
  trend: TrendDiagnostic[];
  risk: RiskDiagnostic[];
}

export interface HorizonReport extends HorizonScores {
  days: number;
  /** The same over only the starting days the previous run could not score; absent without one. */
  fresh?: HorizonScores;
}

export interface HouseReport {
  key: string;
  /** First and last hour with sale coverage. */
  from: number;
  to: number;
  coveredDays: number;
  items: number;
  horizons: HorizonReport[];
}

export interface BacktestReport {
  generatedAt: number;
  /** generatedAt of the run `fresh` scores are measured against. */
  previousAt?: number;
  options: Required<Omit<BacktestOptions, 'houses' | 'yieldEvery' | 'previous'>>;
  houses: HouseReport[];
}

export interface BacktestOptions {
  /** House keys; default every house with sale coverage. */
  houses?: string[];
  horizons?: number[];
  /** Days of history a cutoff needs before it. */
  minHistoryDays?: number;
  /** Share of a horizon that must be covered for it to be scored. */
  minFutureCoverage?: number;
  cap?: number;
  rising?: number;
  /** Items between pauses that let the event loop run (the collector's HTTP server). */
  yieldEvery?: number;
  /** The run before: starting days it could not score are also scored on their own. */
  previous?: BacktestReport;
}

const DEFAULTS = { horizons: [1, 3, 7], minHistoryDays: 3, minFutureCoverage: 0.5, cap: 0.25, rising: 0.5 };
/** Sale events (14 days) an item needs before its trend counts toward the trend spread. */
const SPREAD_MIN_EVENTS = 5;
const TREND_DAYS = 14;
/** Histogram of |log error|: bins of 0.002 up to 5 (a factor of 148), the rest in the last bin. */
const BIN = 0.002;
const BINS = 2500;

/** Accumulates errors for one method and bucket. */
class Acc {
  hist = new Uint32Array(BINS + 1);
  n = 0;
  sumAbs = 0;
  sumSigned = 0;
  goldAbs = 0;
  goldW = 0;

  add(err: number, gold: number): void {
    const a = Math.abs(err);
    this.hist[Math.min(BINS, Math.floor(a / BIN))]!++;
    this.n++;
    this.sumAbs += a;
    this.sumSigned += err;
    this.goldAbs += gold * a;
    this.goldW += gold;
  }

  merge(o: Acc): void {
    for (let i = 0; i <= BINS; i++) this.hist[i]! += o.hist[i]!;
    this.n += o.n;
    this.sumAbs += o.sumAbs;
    this.sumSigned += o.sumSigned;
    this.goldAbs += o.goldAbs;
    this.goldW += o.goldW;
  }

  private median(): number {
    let seen = 0;
    for (let i = 0; i <= BINS; i++) {
      seen += this.hist[i]!;
      if (seen * 2 >= this.n) return (i + 0.5) * BIN;
    }
    return BINS * BIN;
  }

  score(): Score {
    const n = this.n;
    if (!n) return { n: 0, typical: 0, mean: 0, bias: 0, gold: 0 };
    return {
      n,
      typical: Math.expm1(this.median()),
      mean: Math.expm1(this.sumAbs / n),
      bias: Math.expm1(this.sumSigned / n),
      gold: this.goldW > 0 ? Math.expm1(this.goldAbs / this.goldW) : 0,
    };
  }
}

class StAcc {
  n = 0;
  sum = 0;
  w = 0;

  add(err: number, w: number): void {
    this.n++;
    this.sum += w * Math.abs(err);
    this.w += w;
  }

  merge(o: StAcc): void {
    this.n += o.n;
    this.sum += o.sum;
    this.w += o.w;
  }

  score(): SellThruScore {
    return { n: this.n, mae: this.w > 0 ? this.sum / this.w : 0 };
  }
}

/** Does the projected change predict the change that followed? */
class TrendAcc {
  n = 0;
  sxy = 0;
  sxx = 0;
  agree = 0;
  clear = 0;

  add(x: number, y: number): void {
    this.n++;
    this.sxy += x * y;
    this.sxx += x * x;
    if (Math.abs(x) > 0.02 && Math.abs(y) > 0.02) {
      this.clear++;
      if (Math.sign(x) === Math.sign(y)) this.agree++;
    }
  }

  merge(o: TrendAcc): void {
    this.n += o.n;
    this.sxy += o.sxy;
    this.sxx += o.sxx;
    this.agree += o.agree;
    this.clear += o.clear;
  }

  result(estimator: string): TrendDiagnostic {
    return {
      estimator,
      n: this.n,
      multiplier: this.sxx > 0 ? this.sxy / this.sxx : 0,
      directionRight: this.clear ? this.agree / this.clear : 0,
      directionN: this.clear,
    };
  }
}

/** Least squares of |error| on vol and the move's size: sums for one and two predictors. */
class RiskAcc {
  n = 0;
  s = { a: 0, b: 0, y: 0, aa: 0, bb: 0, yy: 0, ab: 0, ay: 0, by: 0 };

  add(a: number, b: number, y: number): void {
    const s = this.s;
    this.n++;
    s.a += a;
    s.b += b;
    s.y += y;
    s.aa += a * a;
    s.bb += b * b;
    s.yy += y * y;
    s.ab += a * b;
    s.ay += a * y;
    s.by += b * y;
  }

  merge(o: RiskAcc): void {
    this.n += o.n;
    for (const k of Object.keys(this.s) as (keyof RiskAcc['s'])[]) this.s[k] += o.s[k];
  }

  result(estimator: string): RiskDiagnostic {
    const { n, s } = this;
    const out = { estimator, n, r2Vol: 0, r2Move: 0, r2Both: 0 };
    if (n < 3) return out;
    // Centred sums of squares and products.
    const caa = s.aa - (s.a * s.a) / n;
    const cbb = s.bb - (s.b * s.b) / n;
    const cyy = s.yy - (s.y * s.y) / n;
    const cab = s.ab - (s.a * s.b) / n;
    const cay = s.ay - (s.a * s.y) / n;
    const cby = s.by - (s.b * s.y) / n;
    if (cyy <= 0) return out;
    if (caa > 0) out.r2Vol = (cay * cay) / (caa * cyy);
    if (cbb > 0) out.r2Move = (cby * cby) / (cbb * cyy);
    const det = caa * cbb - cab * cab;
    if (det > 0) {
      const ba = (cbb * cay - cab * cby) / det;
      const bb = (caa * cby - cab * cay) / det;
      out.r2Both = (ba * cay + bb * cby) / cyy;
    } else out.r2Both = Math.max(out.r2Vol, out.r2Move);
    return out;
  }
}

const accs = () => Object.fromEntries(BUCKETS.map((b) => [b, new Acc()])) as Record<Bucket, Acc>;
const scores = (a: Record<Bucket, Acc>) => Object.fromEntries(BUCKETS.map((b) => [b, a[b].score()])) as Record<Bucket, Score>;

/** Every accumulator for one horizon over one set of starting days. */
class HorizonAcc {
  cutoffs = new Set<number>();
  sales = SALE_METHODS.map(accs);
  st = SALE_METHODS.map(() => new StAcc());
  values = VALUES.map(accs);
  trends = TREND_ESTIMATORS.map(() => Object.fromEntries(VARIANTS.map((v) => [v, accs()])) as Record<Variant, Record<Bucket, Acc>>);
  cont = TREND_ESTIMATORS.map(() => new TrendAcc());
  risk = TREND_ESTIMATORS.map(() => new RiskAcc());

  merge(o: HorizonAcc): void {
    for (const t of o.cutoffs) this.cutoffs.add(t);
    const each = (a: Record<Bucket, Acc>, b: Record<Bucket, Acc>) => BUCKETS.forEach((k) => a[k].merge(b[k]));
    this.sales.forEach((a, i) => each(a, o.sales[i]!));
    this.st.forEach((a, i) => a.merge(o.st[i]!));
    this.values.forEach((a, i) => each(a, o.values[i]!));
    this.trends.forEach((a, i) => VARIANTS.forEach((v) => each(a[v], o.trends[i]![v])));
    this.cont.forEach((a, i) => a.merge(o.cont[i]!));
    this.risk.forEach((a, i) => a.merge(o.risk[i]!));
  }

  result(): HorizonScores {
    const price: MethodRow<Score>[] = VALUES.map((v, i) => ({ method: v.label, scores: scores(this.values[i]!) }));
    TREND_ESTIMATORS.forEach((e, i) => {
      for (const v of VARIANTS) price.push({ method: `${e.label} ${v}`, scores: scores(this.trends[i]![v]) });
    });
    return {
      cutoffs: this.cutoffs.size,
      sales: SALE_METHODS.map((m, i) => ({ method: m.label, scores: scores(this.sales[i]!), sellThru: this.st[i]!.score() })),
      price,
      trend: TREND_ESTIMATORS.map((e, i) => this.cont[i]!.result(e.label)),
      risk: TREND_ESTIMATORS.map((e, i) => this.risk[i]!.result(e.label)),
    };
  }
}

const clampAbs = (x: number, m: number) => Math.max(-m, Math.min(m, x));
const pause = () => new Promise<void>((r) => setImmediate(r));

/** First index in `xs` (sorted by hour) whose hour is >= `t`. */
function lowerBound<T extends { hour: number }>(xs: readonly T[], t: number): number {
  let lo = 0;
  let hi = xs.length;
  while (lo < hi) {
    const mid = (lo + hi) >> 1;
    if (xs[mid]!.hour < t) lo = mid + 1;
    else hi = mid;
  }
  return lo;
}

const between = <T extends { hour: number }>(xs: readonly T[], from: number, to: number): readonly T[] =>
  xs.slice(lowerBound(xs, from), lowerBound(xs, to));

/**
 * Covered seconds per hour for a house: each diffed snapshot covers [last_modified - gap,
 * last_modified], spread over the hours it overlaps; per hour the worst feed counts (as the
 * published sale rates take the worst feed).
 */
export function houseCoverage(db: DB, houseId: number): CoveredHour[] {
  const rows = db.prepare(`
    SELECT feed, last_modified AS lm, diffed_seconds AS d FROM snapshot
    WHERE house_id = ? AND diffed_seconds > 0`).all(houseId) as { feed: string; lm: number; d: number }[];
  const feeds = new Map<string, Map<number, number>>();
  for (const r of rows) {
    let m = feeds.get(r.feed);
    if (!m) feeds.set(r.feed, (m = new Map()));
    for (let t = r.lm - r.d; t < r.lm; ) {
      const h = hourStart(t);
      const end = Math.min(r.lm, h + HOUR);
      m.set(h, Math.min(HOUR, (m.get(h) ?? 0) + end - t));
      t = end;
    }
  }
  const all = [...feeds.values()];
  const hours = new Set(all.flatMap((m) => [...m.keys()]));
  return [...hours]
    .sort((a, b) => a - b)
    .map((hour) => ({ hour, seconds: Math.min(...all.map((m) => m.get(hour) ?? 0)) }))
    .filter((c) => c.seconds > 0);
}

/** Price rows a batch holds at most, so memory stays bounded as history grows. */
const BATCH_PRICE_ROWS = 1_000_000;

function batchCount(db: DB, houseId: number): number {
  const { n } = db.prepare('SELECT COUNT(*) AS n FROM item_hour WHERE house_id = ?').get(houseId) as { n: number };
  return Math.max(1, Math.ceil(n / BATCH_PRICE_ROWS));
}

/** Stable hash of an item key into one of `n` batches. */
function batchOf(key: string, n: number): number {
  let h = 5381;
  for (let i = 0; i < key.length; i++) h = ((h * 33) ^ key.charCodeAt(i)) >>> 0;
  return h % n;
}

/**
 * Every item with sales, with its sales and prices in hour order, a batch of items at a time.
 * The history tables are keyed (house, hour, item), so each batch reads the house's rows in key
 * order (sequential on disk) and keeps its own items; per-item lookups would jump all over the
 * file, which the VM's disk can't afford.
 */
async function* itemBatches(
  db: DB,
  houseId: number,
  batches: number,
  yieldEvery: number,
): AsyncGenerator<[string, { sales: SaleHour[]; prices: PricePoint[] }]> {
  const salesQ = db.prepare('SELECT item_key AS k, hour, sold, ambiguous, events FROM sales_hour WHERE house_id = ?');
  const priceQ = db.prepare('SELECT item_key AS k, hour, mv FROM item_hour WHERE house_id = ? AND mv IS NOT NULL');
  const rowsPerPause = yieldEvery * 250;
  for (let b = 0; b < batches; b++) {
    const items = new Map<string, { sales: SaleHour[]; prices: PricePoint[] }>();
    let n = 0;
    for (const r of salesQ.iterate(houseId) as Iterable<{ k: string } & SaleHour>) {
      if (++n % rowsPerPause === 0) await pause();
      if (batches > 1 && batchOf(r.k, batches) !== b) continue;
      let e = items.get(r.k);
      if (!e) items.set(r.k, (e = { sales: [], prices: [] }));
      e.sales.push({ hour: r.hour, sold: r.sold, ambiguous: r.ambiguous, events: r.events });
    }
    for (const r of priceQ.iterate(houseId) as Iterable<{ k: string; hour: number; mv: number }>) {
      if (++n % rowsPerPause === 0) await pause();
      const e = items.get(r.k); // only items with sales count
      if (e) e.prices.push({ hour: r.hour, mv: r.mv });
    }
    for (const [key, e] of items) {
      // Key order is (house, hour, item); keep each series in hour order regardless.
      e.sales.sort((x, y) => x.hour - y.hour);
      e.prices.sort((x, y) => x.hour - y.hour);
      yield [key, e];
    }
  }
}

/** What one item looked like at one cutoff. */
interface ItemAt {
  events: number;
  soldPast: number;
  latest: number;
  med: number;
  value: number;
  before: readonly PricePoint[];
}

function itemAt(sales: readonly SaleHour[], prices: readonly PricePoint[], t: number): ItemAt | null {
  const past14 = between(sales, t - 14 * DAY, t);
  let events = 0;
  let soldPast = 0;
  for (const x of past14) {
    events += x.events;
    soldPast += x.sold;
  }
  if (events === 0) return null;
  const before = between(prices, t - TREND_DAYS * DAY, t);
  const latest = before[before.length - 1]?.mv ?? 0;
  const recent = between(before, t - 72 * HOUR, t).map((p) => p.mv);
  const med = recent.length ? median(recent) : latest;
  return { events, soldPast, latest, med, value: latest > 0 ? Math.min(latest, med) : 0, before };
}

/** End of the last complete UTC day in a house's data: no window past it is scored. */
const scoredUntil = (to: number) => dayStart(to + HOUR);

async function backtestHouse(
  db: DB,
  house: { id: number; key: string },
  o: typeof DEFAULTS,
  yieldEvery: number,
  previous: HouseReport | undefined,
): Promise<HouseReport | null> {
  const coverage = houseCoverage(db, house.id);
  if (!coverage.length) return null;
  const from = coverage[0]!.hour;
  const to = coverage[coverage.length - 1]!.hour;
  const lastEnd = scoredUntil(to);
  const previousEnd = previous ? scoredUntil(previous.to) : Infinity;
  const covered = (a: number, b: number) => between(coverage, a, b).reduce((s, c) => s + c.seconds, 0) / DAY;

  // Cutoffs, and per cutoff the horizons that fit in the data.
  const cutoffs: { t: number; horizons: number[]; covered: number[] }[] = [];
  for (let t = dayStart(from + o.minHistoryDays * DAY); t < lastEnd; t += DAY) {
    if (t - from < o.minHistoryDays * DAY) continue;
    const horizons = o.horizons.filter((h) => t + h * DAY <= lastEnd && covered(t, t + h * DAY) >= o.minFutureCoverage * h);
    if (horizons.length) cutoffs.push({ t, horizons, covered: SALE_WINDOWS.map((w) => coveredDays(coverage, t, w)) });
  }
  const report: HouseReport = { key: house.key, from, to, coveredDays: covered(from, to + HOUR), items: 0, horizons: [] };
  if (!cutoffs.length) return report;

  const batches = batchCount(db, house.id);
  // Pass 1: the spread of real trends at each cutoff, from items with enough sales.
  const fits = new Map(cutoffs.map((c) => [c.t, TREND_ESTIMATORS.map(() => ({ slopes: [] as number[], ses: [] as number[] }))]));
  let done = 0;
  for await (const [, { sales, prices }] of itemBatches(db, house.id, batches, yieldEvery)) {
    if (++done % yieldEvery === 0) await pause();
    for (const c of cutoffs) {
      const it = itemAt(sales, prices, c.t);
      if (!it || it.value <= 0 || it.events < SPREAD_MIN_EVENTS) continue;
      const lists = fits.get(c.t)!;
      TREND_ESTIMATORS.forEach((e, i) => {
        const t = e.fit(it.before, c.t);
        if (t) {
          lists[i]!.slopes.push(t.slope);
          lists[i]!.ses.push(t.se);
        }
      });
    }
  }
  const spreads = new Map([...fits].map(([t, lists]) => [t, lists.map((l) => trendSpread(l.slopes, l.ses))]));
  fits.clear();

  // Pass 2: score every forecast.
  // Starting days the previous run also had, and new ones, apart; merged for the full scores.
  const H = new Map(o.horizons.map((h) => [h, { seen: new HorizonAcc(), fresh: new HorizonAcc() }]));
  const maxDays = Math.max(...SALE_WINDOWS.map((w) => (w.kind === 'flat' ? w.days : w.maxDays)));
  const items = new Set<string>();
  done = 0;
  for await (const [key, { sales, prices }] of itemBatches(db, house.id, batches, yieldEvery)) {
    if (++done % yieldEvery === 0) await pause();
    for (const c of cutoffs) {
      const it = itemAt(sales, prices, c.t);
      if (!it) continue;
      items.add(key);
      const bucket = bucketOf(it.events);
      const gold = it.value * it.soldPast;
      const pastSales = between(sales, c.t - maxDays * DAY, c.t);
      const rates = SALE_WINDOWS.map((w, i) => saleRate(pastSales, c.t, w, c.covered[i]!));
      const trends = it.value > 0 ? TREND_ESTIMATORS.map((e) => e.fit(it.before, c.t)) : [];
      const vol = it.value > 0 ? dailyVol(it.before, c.t, TREND_DAYS) : null;
      const sp = spreads.get(c.t)!;

      for (const h of c.horizons) {
        const end = c.t + h * DAY;
        const acc = H.get(h)![end > previousEnd ? 'fresh' : 'seen'];
        acc.cutoffs.add(c.t);
        const future = between(sales, c.t, end);
        let sold = 0;
        let left = 0;
        for (const x of future) {
          sold += x.sold;
          left += x.sold + x.ambiguous;
        }
        const days = covered(c.t, end);
        SALE_METHODS.forEach((m, i) => {
          const r = rates[m.window]!;
          const err = Math.log((shrinkRate(r.perDay, it.events, m.shrink) * days + 1) / (sold + 1));
          acc.sales[i]!.all.add(err, gold);
          acc.sales[i]![bucket].add(err, gold);
          if (left > 0) acc.st[i]!.add(r.sellThru - sold / left, left);
        });

        if (it.value <= 0) continue;
        const ahead = between(prices, c.t, end).map((p) => p.mv);
        if (ahead.length < 3) continue;
        const actual = median(ahead);
        const add = (a: Record<Bucket, Acc>, forecast: number) => {
          const err = Math.log(forecast / actual);
          a.all.add(err, gold);
          a[bucket].add(err, gold);
        };
        VALUES.forEach((v, i) => add(acc.values[i]!, v.pick(it.latest, it.med)));
        const change = clampAbs(Math.log(actual / it.value), 2);
        TREND_ESTIMATORS.forEach((_, i) => {
          const t = trends[i] ?? null;
          const opts: Record<Variant, ProjectOptions> = {
            raw: { spread: null, rising: 1, cap: o.cap },
            shrunk: { spread: sp[i]!, rising: 1, cap: o.cap },
            policy: { spread: sp[i]!, rising: o.rising, cap: o.cap },
          };
          for (const v of VARIANTS) add(acc.trends[i]![v], project(it.value, t, h / 2, opts[v]));
          if (!t) return;
          const move = clampAbs((t.slope * h) / 2, 1);
          acc.cont[i]!.add(move, change);
          if (vol !== null) acc.risk[i]!.add(Math.min(vol, 3), Math.abs(move), Math.abs(change));
        });
      }
    }
  }
  report.items = items.size;

  for (const h of o.horizons) {
    const { seen, fresh } = H.get(h)!;
    const own = previous ? fresh.result() : undefined;
    seen.merge(fresh);
    if (!seen.cutoffs.size) continue;
    report.horizons.push({ days: h, ...seen.result(), ...(own ? { fresh: own } : {}) });
  }
  return report;
}

export async function runBacktest(db: DB, options: BacktestOptions = {}, now = Math.floor(Date.now() / 1000)): Promise<BacktestReport> {
  const { houses: wantedKeys, yieldEvery = 200, previous, ...rest } = options;
  const o = { ...DEFAULTS, ...Object.fromEntries(Object.entries(rest).filter(([, v]) => v !== undefined)) } as typeof DEFAULTS;
  const all = db.prepare('SELECT id, key FROM house WHERE key IS NOT NULL ORDER BY id').all() as { id: number; key: string }[];
  const wanted = wantedKeys?.length ? all.filter((h) => wantedKeys.includes(h.key)) : all;
  const houses: HouseReport[] = [];
  for (const h of wanted) {
    const r = await backtestHouse(db, h, o, yieldEvery, previous?.houses.find((x) => x.key === h.key));
    if (r) houses.push(r);
  }
  return { generatedAt: now, ...(previous ? { previousAt: previous.generatedAt } : {}), options: o, houses };
}
