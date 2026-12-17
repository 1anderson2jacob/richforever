// Forecasting maths shared by the published metrics and the backtest (scripts/backtest.ts):
// sale rates over a weighted window of hourly sales, and the trend of an item's price. Pure
// functions over plain arrays, so the backtest can replay any past moment exactly.

import { DAY, HOUR } from '@fahp/shared';

/**
 * How past hours are weighted when averaging sales. `flat`: every hour in the last `days`
 * counts the same (what the data file publishes today, 14 days). `halfLife`: an hour's weight
 * halves every `days`, ignoring hours older than `maxDays`.
 */
export type SaleWindow = { kind: 'flat'; days: number } | { kind: 'halfLife'; days: number; maxDays: number };

export const windowLabel = (w: SaleWindow): string => (w.kind === 'flat' ? `flat ${w.days}d` : `half-life ${w.days}d`);

/** Weight of an hour whose midpoint is `ageDays` before now (0 for the future or out of range). */
export function hourWeight(w: SaleWindow, ageDays: number): number {
  if (ageDays < 0) return 0;
  if (w.kind === 'flat') return ageDays < w.days ? 1 : 0;
  return ageDays < w.maxDays ? 2 ** (-ageDays / w.days) : 0;
}

const ageOf = (hour: number, now: number) => (now - hour - HOUR / 2) / DAY;

/** One hour of covered time: the seconds of that hour sales were inferred for. */
export interface CoveredHour {
  hour: number;
  seconds: number;
}

/**
 * Weighted days of coverage before `now`: the denominator of a sale rate. The same for every
 * item of a house, so callers compute it once per moment and window.
 */
export function coveredDays(coverage: readonly CoveredHour[], now: number, w: SaleWindow): number {
  let s = 0;
  for (const c of coverage) {
    if (c.hour >= now) continue;
    s += hourWeight(w, ageOf(c.hour, now)) * c.seconds;
  }
  return s / DAY;
}

/** One hour of an item's inferred sales (sales_hour). */
export interface SaleHour {
  hour: number;
  sold: number;
  ambiguous: number;
  events: number;
}

export interface SaleRate {
  /** Units sold per covered day, before SOLD_DISCOUNT. */
  perDay: number;
  /** sold / (sold + ambiguous), before SOLD_DISCOUNT; 0 with nothing seen. */
  sellThru: number;
}

/** An item's weighted sale rate before `now`, given the house's weighted coverage (coveredDays). */
export function saleRate(sales: readonly SaleHour[], now: number, w: SaleWindow, covered: number): SaleRate {
  let sold = 0;
  let amb = 0;
  for (const s of sales) {
    if (s.hour >= now) continue;
    const wt = hourWeight(w, ageOf(s.hour, now));
    if (wt === 0) continue;
    sold += wt * s.sold;
    amb += wt * s.ambiguous;
  }
  return {
    perDay: covered > 0 ? sold / covered : 0,
    sellThru: sold + amb > 0 ? sold / (sold + amb) : 0,
  };
}

/**
 * A sale rate shrunk toward zero for thin items: rate x events / (events + k), events being the
 * item's sale events in the 14 days before. Items are picked because they sold lately, and some
 * of those sold by chance, so their past rate overstates what follows; the fewer events, the
 * more so. k = 0 leaves the rate as is.
 */
export function shrinkRate(perDay: number, events: number, k: number): number {
  return k > 0 && events > 0 ? (perDay * events) / (events + k) : perDay;
}

/** One hourly market value (item_hour.mv), copper per unit. */
export interface PricePoint {
  hour: number;
  mv: number;
}

/**
 * A price trend: the slope of ln(market value) per day and its standard error. A slope of 0.05
 * means about +5% a day.
 */
export interface Trend {
  slope: number;
  se: number;
  /** Points the fit used. */
  n: number;
}

/** Points a trend fit needs, and the span they must cover (hours). */
export const TREND_MIN_POINTS = 12;
export const TREND_MIN_SPAN_HOURS = 24;

/** Least-squares line through (x, y); null when x has no spread. */
function fitLine(xs: number[], ys: number[]): { slope: number; resid: number[]; sxx: number } | null {
  const n = xs.length;
  let mx = 0;
  let my = 0;
  for (let i = 0; i < n; i++) {
    mx += xs[i]!;
    my += ys[i]!;
  }
  mx /= n;
  my /= n;
  let sxx = 0;
  let sxy = 0;
  for (let i = 0; i < n; i++) {
    const dx = xs[i]! - mx;
    sxx += dx * dx;
    sxy += dx * (ys[i]! - my);
  }
  if (sxx <= 0) return null;
  const slope = sxy / sxx;
  const resid = xs.map((x, i) => ys[i]! - my - slope * (x - mx));
  return { slope, resid, sxx };
}

/**
 * Trend of the hourly market values in the `days` before `now`: least squares on ln(mv) against
 * time in days. Neighbouring hours share most of their listings, so their errors are correlated
 * and plain least squares would overstate its certainty; the standard error is widened by the
 * residuals' lag-1 autocorrelation r, by sqrt((1 + r) / (1 - r)). Null with too few points.
 */
export function hourlyTrend(points: readonly PricePoint[], now: number, days: number): Trend | null {
  const from = now - days * DAY;
  const xs: number[] = [];
  const ys: number[] = [];
  for (const p of points) {
    if (p.hour < from || p.hour >= now || p.mv <= 0) continue;
    xs.push((p.hour - now) / DAY);
    ys.push(Math.log(p.mv));
  }
  const n = xs.length;
  if (n < TREND_MIN_POINTS || (xs[n - 1]! - xs[0]!) * 24 < TREND_MIN_SPAN_HOURS) return null;
  const fit = fitLine(xs, ys);
  if (!fit) return null;
  let sse = 0;
  let lag = 0;
  for (let i = 0; i < n; i++) {
    sse += fit.resid[i]! ** 2;
    if (i > 0) lag += fit.resid[i]! * fit.resid[i - 1]!;
  }
  const r = sse > 0 ? Math.min(0.95, Math.max(0, lag / sse)) : 0;
  const se = Math.sqrt(sse / (n - 2) / fit.sxx) * Math.sqrt((1 + r) / (1 - r));
  return { slope: fit.slope, se, n };
}

/**
 * Trend of daily medians: the median ln(mv) of each UTC day's hours in the `days` before `now`
 * (days with fewer than 6 hours skipped), least squares through them. Slower to react than the
 * hourly fit but blind to one odd hour. Needs 3 days.
 */
export function dailyTrend(points: readonly PricePoint[], now: number, days: number): Trend | null {
  const from = now - days * DAY;
  const byDay = new Map<number, number[]>();
  for (const p of points) {
    if (p.hour < from || p.hour >= now || p.mv <= 0) continue;
    const d = Math.floor(p.hour / DAY);
    let l = byDay.get(d);
    if (!l) byDay.set(d, (l = []));
    l.push(Math.log(p.mv));
  }
  const xs: number[] = [];
  const ys: number[] = [];
  for (const [d, l] of [...byDay].sort((a, b) => a[0] - b[0])) {
    if (l.length < 6) continue;
    xs.push((d * DAY + DAY / 2 - now) / DAY);
    ys.push(median(l));
  }
  const n = xs.length;
  if (n < 3) return null;
  const fit = fitLine(xs, ys);
  if (!fit) return null;
  const sse = fit.resid.reduce((s, e) => s + e * e, 0);
  return { slope: fit.slope, se: Math.sqrt(sse / Math.max(1, n - 2) / fit.sxx), n };
}

export function median(xs: readonly number[]): number {
  const s = [...xs].sort((a, b) => a - b);
  const m = s.length >> 1;
  return s.length % 2 ? s[m]! : (s[m - 1]! + s[m]!) / 2;
}

/**
 * Spread of real trends across items, as a variance of slopes: the variance of the fitted
 * slopes minus the part their standard errors explain (method of moments), over the fits given
 * as parallel arrays. The largest 1% of squared slopes are dropped so one wild item can't set
 * it. 0 when the slopes are no wider than their noise.
 */
export function trendSpread(slopes: readonly number[], ses: readonly number[]): number {
  if (!slopes.length) return 0;
  const order = slopes.map((_, i) => i).sort((a, b) => slopes[a]! ** 2 - slopes[b]! ** 2);
  const keep = order.slice(0, Math.max(1, Math.ceil(order.length * 0.99)));
  let s2 = 0;
  let e2 = 0;
  for (const i of keep) {
    s2 += slopes[i]! ** 2;
    e2 += ses[i]! ** 2;
  }
  return Math.max(0, (s2 - e2) / keep.length);
}

/**
 * Volatility as the data file publishes it: the coefficient of variation (population) of the
 * daily mean market value over the `days` before `now`. Null with under 3 days of prices.
 */
export function dailyVol(points: readonly PricePoint[], now: number, days: number): number | null {
  const from = now - days * DAY;
  const sums = new Map<number, { s: number; n: number }>();
  for (const p of points) {
    if (p.hour < from || p.hour >= now) continue;
    const d = Math.floor(p.hour / DAY);
    const e = sums.get(d) ?? { s: 0, n: 0 };
    e.s += p.mv;
    e.n++;
    sums.set(d, e);
  }
  if (sums.size < 3) return null;
  const means = [...sums.values()].map((e) => e.s / e.n);
  const m = means.reduce((a, b) => a + b, 0) / means.length;
  if (m <= 0) return 0;
  return Math.sqrt(means.reduce((a, x) => a + (x - m) ** 2, 0) / means.length) / m;
}

export interface ProjectOptions {
  /** Spread of real trends (trendSpread); the slope is shrunk by spread / (spread + se^2). Null: no shrinking. */
  spread: number | null;
  /** Share of a rising trend applied (falling ones apply fully). */
  rising: number;
  /** Largest change applied either way, as a fraction (0.25 = within -25% .. +25%). */
  cap: number;
}

/** The slope actually applied: shrunk toward 0 by its uncertainty, rising trends scaled down. */
export function appliedSlope(t: Trend, o: Pick<ProjectOptions, 'spread' | 'rising'>): number {
  let s = t.slope;
  if (o.spread !== null) s *= o.spread + t.se * t.se > 0 ? o.spread / (o.spread + t.se * t.se) : 0;
  return s > 0 ? s * o.rising : s;
}

/** `value` carried `days` ahead along trend `t` (unchanged without one), within the cap. */
export function project(value: number, t: Trend | null, days: number, o: ProjectOptions): number {
  if (!t) return value;
  const lo = Math.log(1 - o.cap);
  const hi = Math.log(1 + o.cap);
  return value * Math.exp(Math.min(hi, Math.max(lo, appliedSlope(t, o) * days)));
}
