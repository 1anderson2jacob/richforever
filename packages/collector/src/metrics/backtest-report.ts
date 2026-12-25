// Weekly backtest reports: stored as JSON in OUTPUT_DIR/backtest/, checked for settings that beat
// today's two weeks running, and rendered as the /backtest page. See docs/spec.md, "Forecast
// backtest".

import { mkdirSync, readFileSync, readdirSync, rmSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import {
  BUCKETS,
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

const goldOf = (r: MethodRow<Score> | undefined) => r?.scores.all.gold ?? Infinity;

/** The challenger with the lowest gold-weighted error, and today's row. */
function contest(rows: MethodRow<Score>[], current: string) {
  const cur = rows.find((r) => r.method === current);
  const best = rows.filter((r) => r.method !== current).sort((a, b) => goldOf(a) - goldOf(b))[0];
  return { cur, best };
}

/** The longest horizon scored on enough starting days. */
function mainHorizon(h: HouseReport | undefined): HorizonReport | undefined {
  return h?.horizons.filter((x) => x.cutoffs >= MIN_CUTOFFS).sort((a, b) => b.days - a.days)[0];
}

/** A house's horizons scored on enough starting days, longest first. */
const wellScored = (h: HouseReport | undefined) => (h?.horizons ?? []).filter((x) => x.cutoffs >= MIN_CUTOFFS).sort((x, y) => y.days - x.days);

/** Whether a horizon's new starting days are enough to judge (reports from before they were scored apart always pass). */
const enoughFresh = (h: HorizonReport) => !h.fresh || h.fresh.cutoffs >= MIN_CUTOFFS;

/**
 * The horizons a finding is judged on: every well-scored one in the newest run, and those the
 * previous run also scored well (which must be at least one). A finding must hold at all of them,
 * so a win at one horizon that loses at another is no verdict, and a run that gained a longer
 * horizon still compares with the run before at the horizons they share. Each run replays the whole
 * history, so it must also hold on the newest run's new starting days alone (`fresh`), and a horizon
 * with too few of them isn't shared: the second run would be the first one's days again.
 */
function judgedHorizons(latest: HouseReport, previous: HouseReport | undefined): { newest: HorizonReport[]; fresh: HorizonScores[]; shared: HorizonReport[] } {
  const newest = wellScored(latest);
  const before = wellScored(previous);
  return {
    newest,
    fresh: newest.flatMap((h) => (h.fresh && enoughFresh(h) ? [h.fresh] : [])),
    shared: before.filter((b) => newest.some((a) => a.days === b.days && enoughFresh(a))),
  };
}

/** Whether the newest two reports share a judged horizon in any house, so findings could be compared. */
function comparable(history: BacktestReport[]): boolean {
  const [latest, previous] = history;
  return !!latest && !!previous && latest.houses.some((h) => judgedHorizons(h, previous.houses.find((x) => x.key === h.key)).shared.length > 0);
}

/** "1 day", "1 and 3 days", "1, 3 and 7 days". */
function daysText(days: number[]): string {
  const d = [...days].sort((x, y) => x - y);
  const list = d.length > 1 ? `${d.slice(0, -1).join(', ')} and ${d[d.length - 1]}` : String(d[0]);
  return `${list} day${d.length === 1 && d[0] === 1 ? '' : 's'}`;
}

const pct = (x: number) => `${Math.round(x * 100)}%`;

/**
 * Findings that held in the newest two reports, and on the newest's new starting days alone, at
 * every horizon judged (judgedHorizons), as sentences: a setting that beat today's by a clear
 * margin, prices continuing their trend, a recent move explaining price errors beyond vol. Figures
 * quoted are the newest run's at its longest.
 */
export function flags(history: BacktestReport[]): string[] {
  const [latest, previous] = history;
  if (!latest || !previous) return [];
  const out: string[] = [];
  for (const house of latest.houses) {
    const { newest, fresh, shared } = judgedHorizons(house, previous.houses.find((h) => h.key === house.key));
    if (!shared.length) continue;
    const runs: HorizonScores[] = [...newest, ...fresh, ...shared];
    const a = newest[0]!;
    const own = a.fresh && enoughFresh(a) ? a.fresh : undefined;
    const before = shared[0]!;
    const where = `${house.key}, next ${daysText(newest.map((x) => x.days))}`;

    for (const [kind, current, rowsOf] of [
      ['sale rate', CURRENT_SALE_WINDOW, (h: HorizonScores): MethodRow<Score>[] => h.sales],
      ['price', CURRENT_PRICE_METHOD, (h: HorizonScores): MethodRow<Score>[] => h.price],
    ] as const) {
      const gold = (h: HorizonScores, method: string) => goldOf(rowsOf(h).find((r) => r.method === method));
      // A method a run didn't score (added since) has no second run yet: Infinity never wins.
      const wins = (h: HorizonScores, method: string) => Number.isFinite(gold(h, current)) && gold(h, method) <= CLEAR_WIN * gold(h, current);
      const best = rowsOf(a)
        .filter((r) => r.method !== current && runs.every((h) => wins(h, r.method)))
        .sort((x, y) => goldOf(x) - goldOf(y))[0];
      if (best) {
        const alone = own ? `; ${pct(gold(own, best.method))} vs ${pct(gold(own, current))} on the ${own.cutoffs} new starting days alone` : '';
        out.push(`${where}: ${kind} "${best.method}" beat today's "${current}" two runs in a row (gold-weighted error ${pct(goldOf(best))} vs ${pct(gold(a, current))} at ${daysText([a.days])}${alone}).`);
      }
    }

    const multiplier = (h: HorizonScores, e: string) => h.trend.find((t) => t.estimator === e)?.multiplier ?? -Infinity;
    const cont = a.trend
      .filter((t) => runs.every((h) => multiplier(h, t.estimator) >= CONTINUES))
      .sort((x, y) => y.multiplier - x.multiplier)[0];
    if (cont) {
      out.push(`${where}: prices now continue their trend (${cont.estimator}, multiplier ${cont.multiplier.toFixed(2)} at ${daysText([a.days])}, before ${multiplier(before, cont.estimator).toFixed(2)} at ${daysText([before.days])}); a trend in the planner's price may pay.`);
    }

    const gain = (r: { r2Both: number; r2Vol: number } | undefined) => (r ? r.r2Both - r.r2Vol : -Infinity);
    const risk = a.risk
      .filter((r) => runs.every((h) => gain(h.risk.find((x) => x.estimator === r.estimator)) >= RISK_GAIN))
      .sort((x, y) => gain(y) - gain(x))[0];
    if (risk) {
      out.push(`${where}: a recent price move (${risk.estimator}) explains price errors beyond vol (${pct(risk.r2Vol)} → ${pct(risk.r2Both)} of their spread at ${daysText([a.days])}); worth adding to risk.`);
    }
  }
  return out;
}

// ---------------------------------------------------------------------------------------------
// HTML page

const esc = (s: string) => s.replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' })[c]!);
const signed = (x: number) => `${x >= 0 ? '+' : '−'}${Math.round(Math.abs(x) * 100)}%`;

const goldCell = (r: MethodRow<Score> | undefined) => (r?.scores.all.n ? pct(r.scores.all.gold) : '–');

function scoreTable(title: string, rows: (MethodRow<Score> & { sellThru?: { mae: number } })[], current: string, fresh?: MethodRow<Score>[]): string {
  const best = Math.min(...rows.map((r) => (r.scores.all.n ? r.scores.all.gold : Infinity)));
  const st = rows.some((r) => r.sellThru);
  const head = ['Method', 'n', 'Typical', 'Mean', 'Bias', 'Gold-weighted', ...(fresh ? ['New days'] : []), ...BUCKETS.slice(1).map((b) => `${b} sales`), ...(st ? ['Sell-through'] : [])];
  const body = rows
    .map((r) => {
      const a = r.scores.all;
      const cls = [r.method === current ? 'current' : '', a.n && a.gold === best ? 'best' : ''].filter(Boolean).join(' ');
      const cells = [
        esc(r.method),
        String(a.n),
        pct(a.typical),
        pct(a.mean),
        signed(a.bias),
        pct(a.gold),
        ...(fresh ? [goldCell(fresh.find((f) => f.method === r.method))] : []),
        ...BUCKETS.slice(1).map((b) => (r.scores[b].n ? pct(r.scores[b].typical) : '–')),
        ...(st ? [r.sellThru ? `${(r.sellThru.mae * 100).toFixed(1)} pts` : ''] : []),
      ];
      return `<tr${cls ? ` class="${cls}"` : ''}>${cells.map((c) => `<td>${c}</td>`).join('')}</tr>`;
    })
    .join('');
  return `<h4>${title}</h4><div class="scroll"><table><thead><tr>${head.map((h) => `<th>${h}</th>`).join('')}</tr></thead><tbody>${body}</tbody></table></div>`;
}

function horizonSection(h: HorizonReport): string {
  const f = h.fresh;
  const freshTrend = (e: string) => f?.trend.find((x) => x.estimator === e);
  const freshRisk = (e: string) => f?.risk.find((x) => x.estimator === e);
  const trend = h.trend
    .map((t) => `<tr><td>${esc(t.estimator)}</td><td>${t.n}</td><td>${t.multiplier.toFixed(2)}</td><td>${t.directionN ? pct(t.directionRight) : '–'}</td>${f ? `<td>${freshTrend(t.estimator)?.n ? freshTrend(t.estimator)!.multiplier.toFixed(2) : '–'}</td>` : ''}</tr>`)
    .join('');
  const risk = h.risk
    .map((r) => `<tr><td>${esc(r.estimator)}</td><td>${r.n}</td><td>${pct(r.r2Vol)}</td><td>${pct(r.r2Move)}</td><td>${pct(r.r2Both)}</td>${f ? `<td>${freshRisk(r.estimator)?.n ? `${pct(freshRisk(r.estimator)!.r2Vol)} → ${pct(freshRisk(r.estimator)!.r2Both)}` : '–'}</td>` : ''}</tr>`)
    .join('');
  return `<section><h3>Next ${h.days} day${h.days === 1 ? '' : 's'} <span class="muted">(${h.cutoffs} starting day${h.cutoffs === 1 ? '' : 's'}${f ? `, ${f.cutoffs} new` : ''}${h.cutoffs < MIN_CUTOFFS ? ', too few to trust' : ''})</span></h3>
${scoreTable('Units sold', h.sales, CURRENT_SALE_WINDOW, f?.sales)}
${scoreTable('Price when sold', h.price, CURRENT_PRICE_METHOD, f?.price)}
<h4>Do trends continue?</h4><p class="muted">Multiplier on the trend that best fits what followed: 1 continues, 0 says nothing, below 0 reverses.</p>
<div class="scroll"><table><thead><tr><th>Trend</th><th>n</th><th>Multiplier</th><th>Direction right</th>${f ? '<th>Multiplier, new days</th>' : ''}</tr></thead><tbody>${trend}</tbody></table></div>
<h4>Recent move as risk</h4><p class="muted">Share of the spread in price errors explained by vol (used in risk today), by the size of the recent move, and by both.</p>
<div class="scroll"><table><thead><tr><th>Trend</th><th>n</th><th>Vol</th><th>Move</th><th>Both</th>${f ? '<th>Vol → both, new days</th>' : ''}</tr></thead><tbody>${risk}</tbody></table></div>
</section>`;
}

function historyTable(history: BacktestReport[], key: string): string {
  const rows = history
    .map((r) => {
      const h = mainHorizon(r.houses.find((x) => x.key === key));
      if (!h) return '';
      const s = contest(h.sales, CURRENT_SALE_WINDOW);
      const p = contest(h.price, CURRENT_PRICE_METHOD);
      const m = Math.max(...h.trend.map((t) => t.multiplier));
      const cell = (c: ReturnType<typeof contest>) => `${pct(goldOf(c.cur))}</td><td>${c.best ? `${esc(c.best.method)} ${pct(goldOf(c.best))}` : '–'}`;
      return `<tr><td><a href="backtest.json?date=${dateOf(r.generatedAt)}">${dateOf(r.generatedAt)}</a></td><td>${h.days} d × ${h.cutoffs}</td><td>${cell(s)}</td><td>${cell(p)}</td><td>${m.toFixed(2)}</td></tr>`;
    })
    .filter(Boolean)
    .join('');
  if (!rows) return '';
  return `<h3>Run history</h3><p class="muted">Gold-weighted error at the longest horizon with ${MIN_CUTOFFS}+ starting days. Each date links to that run's full report (JSON).</p>
<div class="scroll"><table><thead><tr><th>Run</th><th>Horizon</th><th>Sale rate today</th><th>Best other</th><th>Price today</th><th>Best other</th><th>Best trend multiplier</th></tr></thead><tbody>${rows}</tbody></table></div>`;
}

export function renderHtml(history: BacktestReport[]): string {
  const latest = history[0];
  const found = flags(history);
  const flagHtml = !latest
    ? '<p>No backtest has run yet. The collector runs one a week, after the nightly backup.</p>'
    : history.length < 2
      ? '<p class="muted">Findings need two runs to agree; check back after next week\'s.</p>'
      : found.length
        ? `<ul class="flags">${found.map((f) => `<li>${esc(f)}</li>`).join('')}</ul>`
        : comparable(history)
          ? '<p>Nothing beats today\'s settings two runs in a row.</p>'
          : `<p class="muted">The newest two runs share no horizon with ${MIN_CUTOFFS}+ starting days each, new ones in the newest; check back after next week's.</p>`;
  const houses = (latest?.houses ?? [])
    .map(
      (h) => `<h2>${esc(h.key)}</h2><p class="muted">${dateOf(h.from)} to ${dateOf(h.to)}, ${h.coveredDays.toFixed(1)} covered days, ${h.items} items with sales.</p>
${historyTable(history, h.key)}
${h.horizons.length ? h.horizons.map(horizonSection).join('') : '<p>Not enough history to score yet.</p>'}`,
    )
    .join('');
  return `<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
<title>Forecast backtest</title><style>
:root{--bg:#fbfbf9;--fg:#1d1d1b;--muted:#6b6b66;--line:#e2e1dc;--hl:#eef4ff;--best:#e6f4ea;color-scheme:light dark}
@media (prefers-color-scheme:dark){:root{--bg:#161615;--fg:#e9e8e3;--muted:#9a9993;--line:#2e2e2b;--hl:#1c2533;--best:#1b2b20}}
body{background:var(--bg);color:var(--fg);font:15px/1.5 system-ui,sans-serif;margin:0 auto;max-width:1100px;padding:16px}
h1{font-size:1.5rem;margin:.2em 0}h2{margin-top:2em;border-bottom:1px solid var(--line)}h3{margin-top:1.6em}h4{margin:1.2em 0 .3em}
.muted{color:var(--muted);font-size:.9em;font-weight:normal}.scroll{overflow-x:auto}
table{border-collapse:collapse;font-variant-numeric:tabular-nums;font-size:.9em}th,td{padding:3px 10px;border-bottom:1px solid var(--line);text-align:right;white-space:nowrap}
th:first-child,td:first-child{text-align:left}tr.current td{background:var(--hl)}tr.best td{background:var(--best)}
.flags li{margin:.4em 0}.key span{padding:1px 6px;margin-right:8px}
</style></head><body>
<h1>Forecast backtest</h1>
<p class="muted">${latest ? `Latest run ${dateOf(latest.generatedAt)}; ${history.length} run${history.length === 1 ? '' : 's'} kept.` : ''} Errors are factors off: typical is the median, bias the average lean (+ means forecasts ran high), gold-weighted counts items by the gold they trade.${latest?.previousAt ? ` New days: the same on only the starting days the ${dateOf(latest.previousAt)} run could not score yet.` : ''}
<span class="key"><span style="background:var(--hl)">today's setting</span><span style="background:var(--best)">lowest gold-weighted error</span></span></p>
<h2>Findings</h2>${flagHtml}
${houses}
</body></html>`;
}
