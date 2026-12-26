// Weekly backtest reports: stored as JSON in OUTPUT_DIR/backtest/, and judged: per house, five
// questions, each with a verdict (change, once, keep). The log's findings and the /backtest page
// (backtest-page.ts) both come from these verdicts. See docs/spec.md, "Forecast backtest".

import { mkdirSync, readFileSync, readdirSync, rmSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import {
  type BacktestReport,
  CURRENT_PRICE_METHOD,
  CURRENT_SALE_WINDOW,
  type HorizonReport,
  type HorizonScores,
  type HouseReport,
  type MethodRow,
  type Score,
} from './backtest';

export const REPORT_DIR = 'backtest';
/** Weekly reports kept: half a year. */
export const REPORTS_KEPT = 26;
/** A challenger must cut the gold-weighted error to this share of today's to count as a clear win. */
export const CLEAR_WIN = 0.95;
/** Trend multiplier from which prices count as continuing their trend. */
export const CONTINUES = 0.3;
/** Extra share of price-error spread a recent move must explain beyond vol to be worth adding to risk. */
export const RISK_GAIN = 0.02;
/** Starting days a horizon needs before its numbers feed a flag. */
export const MIN_CUTOFFS = 3;

/** A report's UTC date (YYYY-MM-DD): its file name, and `/backtest.json?date=`. */
export const dateOf = (t: number) => new Date(t * 1000).toISOString().slice(0, 10);

export function saveReport(outputDir: string, report: BacktestReport, keep = REPORTS_KEPT): string {
  const dir = join(outputDir, REPORT_DIR);
  mkdirSync(dir, { recursive: true });
  const file = join(dir, `${dateOf(report.generatedAt)}.json`);
  writeFileSync(file, JSON.stringify(report));
  for (const f of listReports(dir).slice(keep)) rmSync(join(dir, f));
  return file;
}

function listReports(dir: string): string[] {
  try {
    return readdirSync(dir).filter((f) => /^\d{4}-\d{2}-\d{2}\.json$/.test(f)).sort().reverse();
  } catch {
    return [];
  }
}

/** Stored reports, newest first. */
export function loadReports(outputDir: string, limit = REPORTS_KEPT): BacktestReport[] {
  const dir = join(outputDir, REPORT_DIR);
  const out: BacktestReport[] = [];
  for (const f of listReports(dir).slice(0, limit)) {
    try {
      out.push(JSON.parse(readFileSync(join(dir, f), 'utf8')) as BacktestReport);
    } catch {
      // A half-written or foreign file: skip it.
    }
  }
  return out;
}

/** A house's horizons scored on enough starting days, shortest first. */
const wellScored = (h: HouseReport | undefined) => (h?.horizons ?? []).filter((x) => x.cutoffs >= MIN_CUTOFFS).sort((x, y) => x.days - y.days);

/** Whether a horizon's new starting days are enough to judge (reports from before they were scored apart always pass). */
const enoughFresh = (h: HorizonReport) => !h.fresh || h.fresh.cutoffs >= MIN_CUTOFFS;

/** What each run is asked, one decision each. */
export const QUESTIONS = ['window', 'shrink', 'price', 'trend', 'risk'] as const;
export type Question = (typeof QUESTIONS)[number];

/**
 * How a question compares a candidate with today's setting. `today` and `other` are the figures
 * compared (NaN when a run didn't score the method); `edge` is how far ahead the candidate is.
 */
interface Contest {
  methods: (h: HorizonScores) => string[];
  today: (h: HorizonScores, method: string) => number;
  other: (h: HorizonScores, method: string) => number;
  edge: (today: number, other: number) => number;
  /** The edge that counts as a clear win. */
  clear: number;
}

const goldOf = (rows: MethodRow<Score>[], method: string) => rows.find((r) => r.method === method)?.scores.all.gold ?? NaN;
const SHRUNK = / shrink \d+$/;

function errorContest(rows: (h: HorizonScores) => MethodRow<Score>[], current: string, candidate: (method: string) => boolean): Contest {
  return {
    methods: (h) => rows(h).map((r) => r.method).filter((m) => m !== current && candidate(m)),
    today: (h) => goldOf(rows(h), current),
    other: (h, m) => goldOf(rows(h), m),
    edge: (today, other) => 1 - other / today,
    clear: 1 - CLEAR_WIN,
  };
}

const CONTESTS: Record<Question, Contest> = {
  // The window and the shrink are separate decisions, so a shrunk window never takes the credit for
  // its window's win: windows compete unshrunk, and shrinks on today's window.
  window: errorContest((h) => h.sales, CURRENT_SALE_WINDOW, (m) => !SHRUNK.test(m)),
  shrink: errorContest((h) => h.sales, CURRENT_SALE_WINDOW, (m) => m.startsWith(`${CURRENT_SALE_WINDOW} shrink `)),
  price: errorContest((h) => h.price, CURRENT_PRICE_METHOD, () => true),
  trend: {
    methods: (h) => h.trend.map((t) => t.estimator),
    today: () => 0,
    other: (h, m) => h.trend.find((t) => t.estimator === m)?.multiplier ?? NaN,
    edge: (_, other) => other,
    clear: CONTINUES,
  },
  risk: {
    methods: (h) => h.risk.map((r) => r.estimator),
    today: (h, m) => h.risk.find((r) => r.estimator === m)?.r2Vol ?? NaN,
    other: (h, m) => h.risk.find((r) => r.estimator === m)?.r2Both ?? NaN,
    edge: (today, other) => other - today,
    clear: RISK_GAIN,
  },
};

export interface Comparison {
  cutoffs: number;
  today: number;
  other: number;
  edge: number;
  /** A clear win for the candidate. */
  win: boolean;
}

export interface Verdict {
  question: Question;
  /**
   * change: a candidate won clearly in the newest two runs. once: it won in the newest, but the run
   * before doesn't back it (yet). keep: none did.
   */
  status: 'change' | 'once' | 'keep';
  /** The winning candidate, or for keep the one that came closest. */
  method: string;
  /** The newest run, per well-scored horizon, shortest first; `fresh`: its new starting days alone. */
  spans: (Comparison & { days: number; fresh?: Comparison })[];
  /**
   * The run before, for the same candidate: `none` if there is nothing to compare (no such run, no
   * shared horizon, or too few new starting days since), `unscored` if it didn't score the candidate,
   * else the horizons where it fell short.
   */
  before: 'none' | 'unscored' | number[];
}

/**
 * One house's verdicts. A candidate must win clearly at every well-scored horizon of the newest run,
 * so a win at one that loses at another is no verdict; and on that run's new starting days alone,
 * since each run replays the whole history. For a change it must also have won in the run before, at
 * the horizons both scored well (at least one). A horizon with too few new starting days isn't
 * shared: the second run would be the first one's days again.
 */
export function verdicts(house: HouseReport, previous: HouseReport | undefined): Verdict[] {
  const newest = wellScored(house);
  if (!newest.length) return [];
  const shared = wellScored(previous).filter((b) => newest.some((a) => a.days === b.days && enoughFresh(a)));
  const longest = newest[newest.length - 1]!;

  return QUESTIONS.flatMap((question): Verdict[] => {
    const c = CONTESTS[question];
    const compare = (h: HorizonScores, m: string): Comparison => {
      const [today, other] = [c.today(h, m), c.other(h, m)];
      const edge = c.edge(today, other);
      return { cutoffs: h.cutoffs, today, other, edge, win: edge >= c.clear - 1e-9 };
    };
    const candidates = c.methods(longest).map((method) => {
      const spans = newest.map((h) => ({ days: h.days, ...compare(h, method), ...(h.fresh && enoughFresh(h) ? { fresh: compare(h.fresh, method) } : {}) }));
      const scored = shared.filter((h) => !Number.isNaN(c.other(h, method)));
      const before: Verdict['before'] = !shared.length ? 'none' : !scored.length ? 'unscored' : shared.filter((h) => !compare(h, method).win).map((h) => h.days);
      return {
        question, method, spans, before,
        wins: spans.every((s) => s.win),
        freshWins: spans.every((s) => s.fresh?.win ?? true),
        lead: spans[spans.length - 1]!.edge,
        worst: Math.min(...spans.map((s) => (Number.isNaN(s.edge) ? -Infinity : s.edge))),
      };
    });
    type Candidate = (typeof candidates)[number];
    const best = (by: 'lead' | 'worst', of: Candidate[]) => [...of].sort((x, y) => y[by] - x[by])[0];
    const won = candidates.filter((x) => x.wins && x.freshWins);
    const change = best('lead', won.filter((x) => Array.isArray(x.before) && !x.before.length));
    const once = best('lead', won);
    const pick = change ?? once ?? best('lead', candidates.filter((x) => x.wins)) ?? best('worst', candidates);
    if (!pick) return [];
    return [{ question, status: change ? 'change' : once ? 'once' : 'keep', method: pick.method, spans: pick.spans, before: pick.before }];
  });
}

/** "1 day", "1 and 3 days", "1, 3 and 7 days". */
export function daysText(days: number[]): string {
  const d = [...days].sort((x, y) => x - y);
  const list = d.length > 1 ? `${d.slice(0, -1).join(', ')} and ${d[d.length - 1]}` : String(d[0]);
  return `${list} day${d.length === 1 && d[0] === 1 ? '' : 's'}`;
}

export const pct = (x: number) => `${Math.round(x * 100)}%`;

/** The verdicts to change something, as log lines: figures at the newest run's longest horizon. */
export function flags(history: BacktestReport[]): string[] {
  const [latest, previous] = history;
  if (!latest || !previous) return [];
  return latest.houses.flatMap((house) =>
    verdicts(house, previous.houses.find((h) => h.key === house.key))
      .filter((v) => v.status === 'change')
      .map((v) => {
        const a = v.spans[v.spans.length - 1]!;
        const where = `${house.key}, next ${daysText(v.spans.map((s) => s.days))}`;
        const at = `at ${daysText([a.days])}`;
        if (v.question === 'trend') return `${where}: prices now continue their trend (${v.method}, multiplier ${a.other.toFixed(2)} ${at}); a trend in the planner's price may pay.`;
        if (v.question === 'risk') return `${where}: a recent price move (${v.method}) explains price errors beyond vol (${pct(a.today)} → ${pct(a.other)} of their spread ${at}); worth adding to risk.`;
        const [kind, current] = v.question === 'price' ? ['price', CURRENT_PRICE_METHOD] : ['sale rate', CURRENT_SALE_WINDOW];
        const alone = a.fresh ? `; ${pct(a.fresh.other)} vs ${pct(a.fresh.today)} on the ${a.fresh.cutoffs} new starting days alone` : '';
        return `${where}: ${kind} "${v.method}" beat today's "${current}" two runs in a row (gold-weighted error ${pct(a.other)} vs ${pct(a.today)} ${at}${alone}).`;
      }),
  );
}
