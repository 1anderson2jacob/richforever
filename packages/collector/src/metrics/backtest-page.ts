// The /backtest page: what the weekly forecast backtest says, for a person. First a verdict per
// question and house, then a card per question with the reason, then every number (folded away).
// The judging is in backtest-report.ts; this file only words and draws it. No scripts, no assets.

import { parseHouseKey } from '@fahp/shared';
import {
  BUCKETS,
  type BacktestReport,
  CURRENT_PRICE_METHOD,
  CURRENT_SALE_WINDOW,
  type HorizonReport,
  type HouseReport,
  type MethodRow,
  type Score,
} from './backtest';
import { CLEAR_WIN, MIN_CUTOFFS, QUESTIONS, type Question, type Verdict, dateOf, daysText, pct, verdicts } from './backtest-report';

export interface PageOptions {
  /** Whether a house's data reaches the addon; the others are folded away. Default: every house. */
  published?: (key: string) => boolean;
}

const esc = (s: string) => s.replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' })[c]!);
const cap = (s: string) => s.charAt(0).toUpperCase() + s.slice(1);
const plural = (n: number, one: string) => `${n} ${one}${n === 1 ? '' : 's'}`;
const listText = (xs: string[]) => (xs.length > 1 ? `${xs.slice(0, -1).join(', ')} and ${xs[xs.length - 1]}` : (xs[0] ?? ''));

// ---------------------------------------------------------------------------------------------
// Names: methods and houses in words. The short codes stay beside them in the full tables, since
// the spec, the log and the JSON use those.

const SHRINK_WORDS: Record<string, string> = { 1: 'a little', 2: 'more', 4: 'a lot' };

export function methodName(code: string): string {
  let m: RegExpExecArray | null;
  if (code === CURRENT_PRICE_METHOD) return 'the lower of the latest price and the 3-day median';
  if (code === 'value = latest mv') return 'the latest price';
  if (code === 'value = 72h median') return 'the 3-day median price';
  if (code === 'value = mean of both') return 'halfway between the latest price and the 3-day median';
  if ((m = /^(.+) shrink (\d+)$/.exec(code))) return `${methodName(m[1]!)}, rare sellers lowered ${SHRINK_WORDS[m[2]!] ?? `(${m[2]})`}`;
  if ((m = /^flat (\d+)d$/.exec(code))) return `the plain average of the last ${m[1]} days`;
  if ((m = /^half-life (\d+)d$/.exec(code))) return `an average where recent days count more (half-life ${plural(Number(m[1]), 'day')})`;
  if ((m = /^(hourly|daily) (\d+)d(?: (raw|shrunk|policy))?$/.exec(code))) {
    const trend = `${m[2]}-day trend (${m[1]} prices)`;
    if (!m[3]) return trend;
    return `today's price moved along its ${trend}${m[3] === 'shrunk' ? ', toned down for noise' : m[3] === 'policy' ? ', toned down, rises halved' : ''}`;
  }
  return code;
}

const RULESET_NAMES: Record<string, string> = { rp: 'Roleplay', pvp: 'PvP', 'rp-pvp': 'Roleplay PvP', normal: 'Normal', hardcore: 'Hardcore' };

function houseName(key: string, withRuleset: boolean): string {
  const p = parseHouseKey(key);
  if (!p) return key;
  return withRuleset ? `${cap(p.faction)} (${RULESET_NAMES[p.ruleset] ?? p.ruleset})` : cap(p.faction);
}

// ---------------------------------------------------------------------------------------------
// Verdicts in words

const ASKED: Record<Question, { title: string; today: string }> = {
  window: { title: 'How should past sales be averaged?', today: methodName(CURRENT_SALE_WINDOW) },
  shrink: { title: "Should rare sellers' sale rates be lowered?", today: 'no, every item is taken at its own rate' },
  price: { title: 'Which price should plans expect?', today: methodName(CURRENT_PRICE_METHOD) },
  trend: { title: 'Do prices keep moving the way they were going?', today: 'plans assume not' },
  risk: { title: 'Is a recent price move a warning?', today: "no, risk only counts how much the item's price usually swings" },
};

const STATUS: Record<Verdict['status'], { icon: string; label: string }> = {
  change: { icon: '✓', label: 'Ready to change' },
  once: { icon: '◐', label: 'Promising' },
  keep: { icon: '–', label: 'Keep as is' },
};

const chip = (s: Verdict['status']) => `<span class="chip ${s}"><span aria-hidden="true">${STATUS[s].icon}</span> ${STATUS[s].label}</span>`;

/** "6–8%", or "6%" when they round to the same. */
function rangeText(xs: number[], unit: (x: number) => string = pct): string {
  const [lo, hi] = [unit(Math.min(...xs)), unit(Math.max(...xs))];
  return lo === hi ? lo : `${lo.replace(/%$/, '')}–${hi}`;
}

const points = (x: number) => (x * 100).toFixed(1);

/** Why a candidate that won this time is not a change yet. */
function notYet(v: Verdict): string {
  if (v.before === 'none') return 'There is no earlier run to back it up yet.';
  if (v.before === 'unscored') return 'This is the first run to test it; it has to win twice.';
  return `In the run before, it fell short at ${daysText(v.before)} ahead; it has to win twice.`;
}

/** How a candidate did where it isn't a clear win: "3% better at 1 day and level at 3 and 7 days". */
function betterWorse(v: Verdict): string {
  const said = new Map<string, number[]>();
  for (const s of v.spans) {
    const how = Math.round(Math.abs(s.edge) * 100) ? `${pct(Math.abs(s.edge))} ${s.edge > 0 ? 'better' : 'worse'}` : 'level';
    said.set(how, [...(said.get(how) ?? []), s.days]);
  }
  return listText([...said].map(([how, days]) => `${how} at ${daysText(days)}`));
}

/** "Next day", "Next 3 days". */
const next = (days: number) => (days === 1 ? 'next day' : `next ${days} days`);

function explain(v: Verdict, house: HouseReport): string {
  const out: string[] = [];
  const edges = v.spans.map((s) => s.edge);
  const onlyOldDays = v.status === 'keep' && v.spans.every((s) => s.win);
  // Reports from before the new starting days were scored apart (25 Dec 2026) can't show this.
  const untested = v.spans.some((s) => !s.fresh) ? ", though this run didn't test the new days alone" : '';
  const ending = v.status === 'change' ? `It won in the run before too${untested}.` : v.status === 'once' ? notYet(v) : '';
  const old = 'But not on the new days alone, so older days carried the win.';

  if (v.question === 'trend') {
    // Every trend measured, not only the closest: how often the direction held, per time span.
    const right = v.spans.map((s) => {
      const t = house.horizons.find((h) => h.days === s.days)!.trend.filter((x) => x.directionN);
      return t.length ? `${rangeText(t.map((x) => x.directionRight))} of the time over the ${next(s.days)}` : '';
    }).filter(Boolean);
    out.push(v.status === 'keep' ? 'No. Prices turn back about as often as they carry on, or more often, so plans should not count on a trend.' : `Yes, for the ${methodName(v.method)}.`);
    if (right.length) out.push(`After a clear move, the price kept its direction ${listText(right)}. A coin flip would be 50%.`);
    if (onlyOldDays) out.push(old);
    out.push(ending);
  } else if (v.question === 'risk') {
    const days = /(\d+)d/.exec(v.method)?.[1];
    if (v.status === 'keep' && !onlyOldDays) {
      out.push(`Not enough to matter: knowing the last ${days} days' move adds ${rangeText(edges, points)} points to how much of the price misses can be explained. It takes 2 at every time span.`);
    } else {
      out.push(`Yes: items whose price moved a lot in the last ${days} days are harder to price. Counting that explains more of the price misses, by ${rangeText(edges, points)} points, though most stay unexplained.`);
      if (onlyOldDays) out.push(old);
    }
    out.push(ending);
  } else {
    const name = v.question === 'shrink' ? `Lowering them ${SHRINK_WORDS[/\d+$/.exec(v.method)![0]] ?? ''}` : cap(methodName(v.method));
    if (v.status === 'keep' && !onlyOldDays) {
      out.push(`${edges.some((x) => x >= 0.005) ? `Nothing is clearly better at every time span (the bar is ${pct(1 - CLEAR_WIN)}).` : "Nothing beats today's."} The closest was ${esc(name.charAt(0).toLowerCase() + name.slice(1))}: ${betterWorse(v)}.`);
    } else {
      out.push(`<strong>${esc(name)}</strong> misses by ${rangeText(edges)} less than today's.`);
      if (onlyOldDays) out.push(old);
    }
    out.push(ending);
    if (v.question === 'shrink') {
      const k = Number(/\d+$/.exec(v.method)![0]);
      const lean = (h: HorizonReport, m: string) => h.sales.find((r) => r.method === m)?.scores.all.bias ?? 0;
      const last = house.horizons.find((h) => h.days === v.spans[v.spans.length - 1]!.days)!;
      const side = (x: number) => `${pct(Math.abs(x))} too ${x >= 0 ? 'high' : 'low'}`;
      out.push(`Item by item, today's rates run ${side(lean(last, CURRENT_SALE_WINDOW))} on average over ${daysText([last.days])}; lowered, ${side(lean(last, v.method))}. An item seen selling once in 14 days would count at ${pct(1 / (1 + k))} of its rate, one seen 20 times at ${pct(20 / (20 + k))}.`);
    }
  }
  return out.filter(Boolean).join(' ');
}

/** Today's figure against the candidate's, per time span. */
function bars(v: Verdict): string {
  if (v.question === 'trend') return '';
  const risk = v.question === 'risk';
  const max = Math.max(...v.spans.flatMap((s) => [s.today, s.other]));
  const bar = (cls: string, label: string, x: number) =>
    `<div class="bar" title="${esc(label)}: ${pct(x)}"><i class="${cls}" style="width:${((x / max) * 100).toFixed(1)}%"></i><b>${risk ? points(x) + '%' : pct(x)}</b></div>`;
  const [a, b] = risk ? ['Usual swings only', 'With the recent move'] : ["Today's way", v.status === 'keep' ? 'Closest alternative' : 'The alternative'];
  const edge = (x: number) => (risk ? `${x >= 0 ? '+' : '−'}${points(Math.abs(x))} points` : Math.round(Math.abs(x) * 100) ? `${pct(Math.abs(x))} ${x > 0 ? 'less' : 'more'}` : 'level');
  const rows = v.spans
    .map((s) => `<div class="span"><span class="when">${cap(next(s.days))}</span><div>${bar('now', a!, s.today)}${bar('alt', b!, s.other)}</div><span class="edge">${edge(s.edge)}${s.win ? ' <span class="ok" title="clear win">✓</span>' : ''}${s.fresh ? `<small>new days: ${edge(s.fresh.edge)}${s.fresh.win ? ' ✓' : ''}</small>` : ''}</span></div>`)
    .join('');
  return `<div class="chart"><div class="legend"><span><i class="now"></i>${a}</span><span><i class="alt"></i>${b}</span><span class="muted">${risk ? 'Share of the price misses explained: longer is better' : 'How far off, by gold: shorter is better'}</span></div>${rows}</div>`;
}

const card = (v: Verdict, house: HouseReport) => `<article><header><h3>${ASKED[v.question].title}</h3>${chip(v.status)}</header>
<p class="muted">Today: ${esc(ASKED[v.question].today)}.</p><p>${explain(v, house)}</p>${bars(v)}</article>`;

// ---------------------------------------------------------------------------------------------
// Every number, folded away

const signed = (x: number) => `${x >= 0 ? '+' : '−'}${Math.round(Math.abs(x) * 100)}%`;
const table = (head: string[], rows: string) => `<div class="scroll"><table><thead><tr>${head.map((h) => `<th>${h}</th>`).join('')}</tr></thead><tbody>${rows}</tbody></table></div>`;
const row = (cells: string[], cls = '') => `<tr${cls ? ` class="${cls}"` : ''}>${cells.map((c) => `<td>${c}</td>`).join('')}</tr>`;
const named = (code: string) => `<span class="name">${esc(cap(methodName(code)))} <code>${esc(code)}</code></span>`;

const BUCKET_NAMES: Record<string, string> = { '1-4': 'Rare sellers', '5-24': 'Some sales', '25+': 'Busy items' };

/** Best first; today's setting is highlighted. */
function scoreTable(rows: (MethodRow<Score> & { sellThru?: { mae: number } })[], current: string, fresh?: MethodRow<Score>[]): string {
  const st = rows.some((r) => r.sellThru);
  const head = ['Way of forecasting', 'Off by, by gold', ...(fresh ? ['New days only'] : []), 'Middle item', 'Average item', 'Leans', ...BUCKETS.slice(1).map((b) => BUCKET_NAMES[b]!), ...(st ? ['Share sold, off by'] : [])];
  const sorted = [...rows].sort((a, b) => a.scores.all.gold - b.scores.all.gold);
  return table(head, sorted.map((r) => {
    const a = r.scores.all;
    const f = fresh?.find((x) => x.method === r.method)?.scores.all;
    return row([
      named(r.method) + (r.method === current ? ' <em>today</em>' : ''),
      a.n ? pct(a.gold) : '–',
      ...(fresh ? [f?.n ? pct(f.gold) : '–'] : []),
      pct(a.typical), pct(a.mean), signed(a.bias),
      ...BUCKETS.slice(1).map((b) => (r.scores[b].n ? pct(r.scores[b].typical) : '–')),
      ...(st ? [r.sellThru ? `${(r.sellThru.mae * 100).toFixed(1)} points` : ''] : []),
    ], r.method === current ? 'current' : '');
  }).join(''));
}

function numbers(h: HorizonReport): string {
  const f = h.fresh;
  const trend = h.trend.map((t) => {
    const x = f?.trend.find((y) => y.estimator === t.estimator);
    return row([named(t.estimator), t.directionN ? pct(t.directionRight) : '–', t.multiplier.toFixed(2), ...(f ? [x?.n ? x.multiplier.toFixed(2) : '–'] : [])]);
  }).join('');
  const risk = h.risk.map((r) => {
    const x = f?.risk.find((y) => y.estimator === r.estimator);
    return row([named(r.estimator), pct(r.r2Vol), pct(r.r2Move), pct(r.r2Both), ...(f ? [x?.n ? `${pct(x.r2Vol)} → ${pct(x.r2Both)}` : '–'] : [])]);
  }).join('');
  return `<details><summary>${cap(next(h.days))} <span class="muted">tested from ${plural(h.cutoffs, 'starting day')}${f ? `, ${f.cutoffs} new` : ''}${h.cutoffs < MIN_CUTOFFS ? '; too few to trust' : ''}</span></summary>
<h4>Units sold</h4>${scoreTable(h.sales, CURRENT_SALE_WINDOW, f?.sales)}
<h4>Price</h4>${scoreTable(h.price, CURRENT_PRICE_METHOD, f?.price)}
<h4>Do prices keep moving the same way?</h4><p class="muted">Strength: 1 means a trend carries on in full, 0 that it says nothing, below 0 that prices turn back.</p>
${table(['Trend', 'Kept its direction', 'Strength', ...(f ? ['Strength, new days only'] : [])], trend)}
<h4>What explains the price misses?</h4>
${table(['Recent move', 'Usual swings', 'The move', 'Both', ...(f ? ['Swings → both, new days only'] : [])], risk)}</details>`;
}

function runsTable(history: BacktestReport[], key: string): string {
  const rows = history.map((r) => {
    const h = r.houses.find((x) => x.key === key);
    const longest = h?.horizons.filter((x) => x.cutoffs >= MIN_CUTOFFS).sort((a, b) => b.days - a.days)[0];
    if (!longest) return '';
    const cells = ([[longest.sales, CURRENT_SALE_WINDOW], [longest.price, CURRENT_PRICE_METHOD]] as const).flatMap(([all, current]) => {
      const now = all.find((x) => x.method === current);
      const best = [...all].filter((x) => x.method !== current).sort((a, b) => a.scores.all.gold - b.scores.all.gold)[0];
      return [now ? pct(now.scores.all.gold) : '–', best ? `${pct(best.scores.all.gold)} <code>${esc(best.method)}</code>` : '–'];
    });
    return row([`<a href="backtest.json?date=${dateOf(r.generatedAt)}">${dateOf(r.generatedAt)}</a>`, `${daysText([longest.days])}, ${plural(longest.cutoffs, 'start')}`, ...cells]);
  }).join('');
  if (!rows) return '';
  return `<details><summary>Earlier runs <span class="muted">how far off, by gold, at each run's longest time span</span></summary>
${table(['Run (full data)', 'Time span', 'Units sold: today', 'Best other', 'Price: today', 'Best other'], rows)}</details>`;
}

// ---------------------------------------------------------------------------------------------
// The page

const STYLE = `
:root{--bg:#f7f7f5;--card:#fff;--fg:#191919;--muted:#666;--line:#e3e2de;--now:#8b8b87;--alt:#257de0;--good:#e4f5e7;--goodfg:#006c10;--maybe:#fdf1d6;--maybefg:#7a5200;--keep:#ededea;--hl:#eef4ff;color-scheme:light dark}
@media (prefers-color-scheme:dark){:root{--bg:#121211;--card:#191919;--fg:#efefef;--muted:#9c9c9c;--line:#30302d;--now:#8a8a86;--alt:#338ced;--good:#17331c;--goodfg:#7fdc8e;--maybe:#3a2d0e;--maybefg:#f5c65b;--keep:#2b2b29;--hl:#1c2533}}
*{box-sizing:border-box}body{background:var(--bg);color:var(--fg);font:16px/1.55 system-ui,sans-serif;margin:0 auto;max-width:880px;padding:24px 16px 64px}
h1{font-size:1.7rem;line-height:1.2;margin:0 0 .3em}h2{font-size:1.3rem;margin:2.2em 0 .6em}h3{font-size:1.05rem;margin:0}h4{margin:1.4em 0 .3em}p{margin:.5em 0}
.muted{color:var(--muted);font-size:.9em;font-weight:normal}code{color:var(--muted);font-size:.82em}
.chip{display:inline-block;border-radius:99px;padding:1px 10px;font-size:.85em;font-weight:600;white-space:nowrap;background:var(--keep)}
.chip.change{background:var(--good);color:var(--goodfg)}.chip.once{background:var(--maybe);color:var(--maybefg)}
.scroll{overflow-x:auto}table{border-collapse:collapse;font-variant-numeric:tabular-nums;font-size:.88em}th,td{padding:5px 12px 5px 0;border-bottom:1px solid var(--line);text-align:right;white-space:nowrap}
th{color:var(--muted);font-weight:600}th:first-child,td:first-child{text-align:left}tr.current td{background:var(--hl)}em{font-style:normal;font-weight:600}
.name{display:inline-block;white-space:normal;min-width:190px;max-width:270px;line-height:1.35;vertical-align:middle}.name code{white-space:nowrap}
.summary{background:var(--card);border:1px solid var(--line);border-radius:10px;padding:6px 18px;margin:1em 0}.summary table{width:100%;font-size:.95em}.summary th,.summary td{text-align:left;white-space:normal;padding:9px 12px 9px 0}.summary tr:last-child td{border:0}
article{background:var(--card);border:1px solid var(--line);border-radius:10px;padding:16px 18px;margin:12px 0}article header{display:flex;flex-wrap:wrap;gap:6px 12px;justify-content:space-between;align-items:center}
.chart{margin-top:14px}.legend{display:flex;flex-wrap:wrap;gap:2px 16px;font-size:.85em;margin-bottom:8px}.legend i{display:inline-block;width:10px;height:10px;border-radius:2px;margin-right:6px}i.now{background:var(--now)}i.alt{background:var(--alt)}
.span{display:grid;grid-template-columns:92px 1fr 150px;gap:12px;align-items:center;padding:7px 0;border-top:1px solid var(--line);font-size:.9em}.bar{display:flex;align-items:center;gap:8px;height:18px;padding-right:52px}.bar i{height:12px;border-radius:0 4px 4px 0;flex:none}.bar b{font-weight:normal;font-variant-numeric:tabular-nums}.edge small{display:block;color:var(--muted)}.ok{color:var(--goodfg);font-weight:700}
details{border-top:1px solid var(--line);padding:9px 0}summary{cursor:pointer;font-weight:600}details details{margin-left:16px}dt{font-weight:600;margin-top:.8em}dd{margin:0}
@media (max-width:560px){.summary{padding:4px 12px}.summary table{font-size:.85em}.summary th,.summary td{padding-right:8px}.chip{padding:1px 7px}.span{grid-template-columns:1fr auto}.span>div{grid-column:1/-1;grid-row:2}.edge{text-align:right}}
`;

/** "Nothing is ready to change. Promising: averaging past sales (Alliance)." */
function headline(all: { name: string; verdicts: Verdict[] }[]): string {
  const say: Record<Question, string> = { window: 'how past sales are averaged', shrink: "lowering rare sellers' rates", price: 'which price plans expect', trend: 'price trends', risk: 'recent price moves as a warning' };
  const with_ = (s: Verdict['status']) =>
    QUESTIONS.flatMap((q) => {
      const houses = all.filter((h) => h.verdicts.some((v) => v.question === q && v.status === s)).map((h) => h.name);
      return houses.length ? [`${say[q]} (${listText(houses)})`] : [];
    });
  const [ready, maybe] = [with_('change'), with_('once')];
  return `${ready.length ? `<strong>Ready to change:</strong> ${esc(listText(ready))}.` : '<strong>Nothing is ready to change.</strong>'}${maybe.length ? ` <strong>Promising, needs another run:</strong> ${esc(listText(maybe))}.` : ''}`;
}

export function renderHtml(history: BacktestReport[], options: PageOptions = {}): string {
  const [latest, previous] = history;
  const rulesets = new Set((latest?.houses ?? []).map((h) => parseHouseKey(h.key)?.ruleset));
  const houses = (latest?.houses ?? []).map((report) => ({
    report,
    name: houseName(report.key, rulesets.size > 1),
    used: options.published?.(report.key) ?? true,
    verdicts: verdicts(report, previous?.houses.find((x) => x.key === report.key)),
  }));
  // With none of them published (a changed setting), fold nothing away.
  const main = houses.some((h) => h.used) ? houses.filter((h) => h.used) : houses;
  const rest = houses.filter((h) => !main.includes(h));

  const body = (h: (typeof houses)[number]) => `<p class="muted">${dateOf(h.report.from)} to ${dateOf(h.report.to)}: ${Math.round(h.report.coveredDays)} days of data, ${h.report.items.toLocaleString('en-US')} items that sold.</p>
${h.verdicts.length ? h.verdicts.map((v) => card(v, h.report)).join('') : '<p>Not enough history to judge yet.</p>'}
${h.report.horizons.length ? `<details><summary>Every number for ${esc(h.name)}</summary>${h.report.horizons.map(numbers).join('')}</details>` : ''}${runsTable(history, h.report.key)}`;

  const judged = main.filter((h) => h.verdicts.length);
  const summary = judged.length
    ? `<div class="summary scroll"><table><thead><tr><th>Question</th>${judged.map((h) => `<th>${esc(h.name)}</th>`).join('')}</tr></thead><tbody>${QUESTIONS.map((q) =>
        row([ASKED[q].title, ...judged.map((h) => { const v = h.verdicts.find((x) => x.question === q); return v ? chip(v.status) : '–'; })])).join('')}</tbody></table></div>`
    : '';

  return `<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
<title>Forecast backtest</title><style>${STYLE}</style></head><body>
<h1>How good are the planner's forecasts?</h1>
<p>Once a week, the collector goes back to each past day, forecasts what would sell and at what price using only what was known then, and checks that against what happened. It tries other ways of forecasting too, to see if one does better.</p>
${latest ? `<p class="muted">Latest run: ${dateOf(latest.generatedAt)}. ${plural(history.length, 'run')} kept. Nothing changes on its own.</p>` : '<p>No backtest has run yet. The collector runs one a week, after the nightly backup.</p>'}
${judged.length ? `<h2>The short version</h2><p>${headline(judged)}</p>${summary}` : ''}
${main.map((h) => `<section><h2>${esc(h.name)}</h2>${body(h)}</section>`).join('')}
${rest.length ? `<section><h2>Other houses</h2><p class="muted">Not in the data file, so nothing here affects your plans.</p>${rest.map((h) => `<details><summary>${esc(h.name)}</summary>${body(h)}</details>`).join('')}</section>` : ''}
${latest ? `<h2>How to read this</h2><dl>
<dt>Off by 40%</dt><dd>On average, what sold was 1.4 times the forecast, or the forecast 1.4 times what sold: for 100 forecast, about 140 or 71. Prices work the same way.</dd>
<dt>By gold</dt><dd>Items count by the gold they trade, so missing on a busy, valuable item weighs more than on a rare one. The verdicts use this figure.</dd>
<dt>Ready to change</dt><dd>The alternative was off by at least ${Math.round((1 - CLEAR_WIN) * 100)}% less than today's way at every time span, two runs in a row. (For trends and warnings, the bar is on their own figures.)</dd>
<dt>Promising</dt><dd>It cleared that bar in this run, but not yet twice.</dd>
<dt>New days</dt><dd>Each run tests all the history again, so most of its days were in the run before too. New days are the starting days that run could not test yet. A win has to hold on those alone.</dd>
<dt>In the full tables</dt><dd>“Leans” is the average direction: + means forecasts ran high. Rare sellers were seen selling 1–4 times in 14 days, some sales 5–24, busy items 25 or more.</dd></dl>` : ''}
</body></html>`;
}
