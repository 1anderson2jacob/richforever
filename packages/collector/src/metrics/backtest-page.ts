// The /backtest page: what the weekly forecast backtest says, for a person. It opens on one screen
// of decisions: the questions grouped by what to do about them, each opening in place with the houses
// side by side. Tabs hold the rest: every number (one table at a time), earlier runs, how to read it.
// The judging is in backtest-report.ts; this file only words and draws it. One file, no scripts: tabs
// are #links and the table picker is radio buttons, both in CSS (a browser without :has shows it all).

import { RULESETS, type Ruleset, parseHouseKey } from '@fahp/shared';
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
  /**
   * The ruleset asked for (`?ruleset=`; null or an unknown one: the default) with a picker for the
   * others. Left out, there is no picker and every house shows: a saved file has no server to ask.
   */
  ruleset?: string | null;
}

const esc = (s: string) => s.replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' })[c]!);
const cap = (s: string) => s.charAt(0).toUpperCase() + s.slice(1);
const dateText = (t: number) => new Date(t * 1000).toLocaleDateString('en-GB', { day: 'numeric', month: 'short', year: 'numeric', timeZone: 'UTC' });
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
  if ((m = /^half-life (\d+)d$/.exec(code))) return `counting recent days more (half-life ${plural(Number(m[1]), 'day')})`;
  if ((m = /^(hourly|daily) (\d+)d(?: (raw|shrunk|policy))?$/.exec(code))) {
    const trend = `${m[2]}-day trend (${m[1]} prices)`;
    if (!m[3]) return trend;
    return `today's price moved along its ${trend}${m[3] === 'shrunk' ? ', toned down for noise' : m[3] === 'policy' ? ', toned down, rises halved' : ''}`;
  }
  return code;
}

/** In picker order. */
const RULESET_NAMES: Record<Ruleset, string> = { normal: 'Normal', pvp: 'PvP', rp: 'Roleplay', 'rp-pvp': 'Roleplay PvP', hardcore: 'Hardcore' };
const rulesetOf = (key: string) => parseHouseKey(key)?.ruleset;

function houseName(key: string, withRuleset: boolean): string {
  const p = parseHouseKey(key);
  if (!p) return key;
  return withRuleset ? `${cap(p.faction)} (${RULESET_NAMES[p.ruleset]})` : cap(p.faction);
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

const STATUS: Record<Verdict['status'], { icon: string; label: string; means: string }> = {
  change: { icon: '✓', label: 'Ready to change', means: 'won two runs in a row, in at least one house' },
  once: { icon: '◐', label: 'Promising', means: 'won this run in at least one house, needs one more' },
  keep: { icon: '–', label: 'Keep as is', means: 'nothing clearly better' },
};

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

/** The overview's one line per question, from its strongest verdict. */
function gist(v: Verdict): string {
  if (v.question === 'trend') return v.status === 'keep' ? 'No: they turn back about as often, or more often.' : `Yes, for the ${methodName(v.method)}.`;
  const edges = v.spans.map((s) => s.edge);
  if (v.status === 'keep') return v.question === 'risk' ? 'Not enough to matter.' : 'Nothing is clearly better than today.';
  if (v.question === 'risk') return 'Yes: after a big move, the price is harder to predict.';
  const what = v.question === 'shrink' ? `Lowering them ${shrinkWord(v.method)}` : cap(methodName(v.method));
  return `${what}: misses ${rangeText(edges)} smaller.`;
}

const shrinkOf = (method: string) => Number(/\d+$/.exec(method)?.[0]);
const shrinkWord = (method: string) => SHRINK_WORDS[shrinkOf(method)] ?? '';

/** A verdict in one or two sentences: what won or came closest, and what stands in the way. */
function explain(v: Verdict): string {
  const edges = v.spans.map((s) => s.edge);
  // Won over the whole history, but not on the new starting days alone.
  const onlyOldDays = v.status === 'keep' && v.spans.every((s) => s.win);
  // Reports from before the new starting days were scored apart (25 Dec 2026) can't show this.
  const untested = v.spans.some((s) => !s.fresh) ? ", though this run didn't test the new days alone" : '';
  const ending = v.status === 'change' ? `It won in the run before too${untested}.` : v.status === 'once' ? notYet(v) : onlyOldDays ? 'But not on the new days alone, so older days carried the win.' : '';
  const say = (s: string) => [s, ending].filter(Boolean).join(' ');

  if (v.question === 'trend') return say(v.status === 'keep' && !onlyOldDays ? 'Plans should not count on a trend.' : `<strong>The ${esc(methodName(v.method))}</strong> carries on.`);
  if (v.question === 'risk') {
    const days = /(\d+)d/.exec(v.method)?.[1];
    if (v.status === 'keep' && !onlyOldDays) return `The last ${days} days' move explains only ${rangeText(edges, points)} points more of the price misses. It takes 2 at every time span.`;
    return say(`<strong>The last ${days} days' move</strong> explains ${rangeText(edges, points)} points more of the price misses. Most stay unexplained.`);
  }
  const name = v.question === 'shrink' ? `lowering them ${shrinkWord(v.method)}` : methodName(v.method);
  if (v.status === 'keep' && !onlyOldDays) {
    return `${edges.some((x) => x >= 0.005) ? `Nothing is ${pct(1 - CLEAR_WIN)} better at every time span.` : "Nothing beats today's."} Closest: ${esc(name)}, ${betterWorse(v)}.`;
  }
  return say(`<strong>${esc(cap(name))}</strong> misses by ${rangeText(edges)} less.`);
}

/** What lowering rare sellers does to an item, and to how high forecasts run. */
function shrinkNote(v: Verdict, house: HouseReport): string {
  const k = shrinkOf(v.method);
  const last = house.horizons.find((h) => h.days === v.spans[v.spans.length - 1]!.days)!;
  const lean = (m: string) => {
    const x = last.sales.find((r) => r.method === m)?.scores.all.bias ?? 0;
    return `${pct(Math.abs(x))} too ${x >= 0 ? 'high' : 'low'}`;
  };
  return `Forecasts for ${daysText([last.days])} run ${lean(CURRENT_SALE_WINDOW)} on average; lowered, ${lean(v.method)}. An item seen selling once in 14 days would count at ${pct(1 / (1 + k))} of its rate, one seen 20 times at ${pct(20 / (20 + k))}.`;
}

/** A house's figures per time span: today's against the candidate's as bars, or for trends how often they held. */
function figures(v: Verdict, house: HouseReport): string {
  const line = (days: number, right: string, below = '') => `<div class="span"><div class="when"><span>${cap(next(days))}</span><span>${right}</span></div>${below}</div>`;
  if (v.question === 'trend') {
    // Every trend measured, not only the closest.
    return v.spans.map((s) => {
      const t = house.horizons.find((h) => h.days === s.days)!.trend.filter((x) => x.directionN);
      return line(s.days, t.length ? `${rangeText(t.map((x) => x.directionRight))} carried on` : '–');
    }).join('');
  }
  const risk = v.question === 'risk';
  const max = Math.max(...v.spans.flatMap((s) => [s.today, s.other]));
  const bar = (cls: string, x: number) => `<div class="bar"><i class="${cls}" style="width:${((x / max) * 100).toFixed(1)}%"></i><b>${risk ? points(x) + '%' : pct(x)}</b></div>`;
  const edge = (x: number) => (risk ? `${x >= 0 ? '+' : '−'}${points(Math.abs(x))} points` : Math.round(Math.abs(x) * 100) ? `${pct(Math.abs(x))} ${x > 0 ? 'less' : 'more'}` : 'level');
  const tick = (win: boolean) => (win ? ' <span class="ok" title="clear win">✓</span>' : '');
  return v.spans
    .map((s) => line(s.days, `${edge(s.edge)}${tick(s.win)}${s.fresh ? `<small>new days: ${edge(s.fresh.edge)}${tick(s.fresh.win)}</small>` : ''}`, bar('now', s.today) + bar('alt', s.other)))
    .join('');
}

const LEGENDS: Record<Question, string> = {
  window: 'How far off, by gold. Shorter is better.',
  shrink: 'How far off, by gold. Shorter is better.',
  price: 'How far off, by gold. Shorter is better.',
  trend: 'How often a clear move carried on, over every trend tried. A coin flip would be 50%.',
  risk: 'Share of the price misses explained. Longer is better.',
};

function legend(q: Question): string {
  const [a, b] = q === 'risk' ? ['Usual swings only', 'With the recent move'] : ["Today's way", 'Best alternative'];
  return `<p class="legend">${q === 'trend' ? '' : `<span><i class="now"></i>${a}</span><span><i class="alt"></i>${b}</span>`}<span class="muted">${LEGENDS[q]}</span></p>`;
}

interface Judged {
  name: string;
  report: HouseReport;
  verdicts: Verdict[];
}

const STATUSES = ['change', 'once', 'keep'] as const;

/** One question, closed to a line: what was asked, the answer, each house's verdict. Open: the houses side by side. */
function decision(q: Question, houses: Judged[]): string {
  const own = houses.flatMap((h) => h.verdicts.filter((v) => v.question === q).map((v) => ({ h, v })));
  const lead = strongest(own.map((x) => x.v));
  // Whose answer the line gives, when the houses differ.
  const whose = own.filter((x) => x.v.status === lead.status).map((x) => x.h.name);
  const where = whose.length < own.length ? ` (${listText(whose)})` : '';
  return `<details class="q" id="${q}"><summary><span class="ask"><b>${ASKED[q].title}</b><span>${esc(gist(lead).replace(/\.$/, `${where}.`))}</span></span><span class="chips">${own.map(({ h, v }) => `<span class="chip ${v.status}">${esc(h.name)} <span aria-hidden="true">${STATUS[v.status].icon}</span><span class="sr">${STATUS[v.status].label}</span></span>`).join('')}</span></summary>
<div class="open"><p class="muted">Today: ${esc(ASKED[q].today)}.</p>${legend(q)}<div class="houses">${own.map(({ h, v }) => `<div><h3>${esc(h.name)} <span class="chip ${v.status}">${STATUS[v.status].label}</span></h3><p>${explain(v)}</p>${figures(v, h.report)}${q === 'shrink' ? `<p class="muted">${shrinkNote(v, h.report)}</p>` : ''}</div>`).join('')}</div></div></details>`;
}

const strongest = (vs: Verdict[]) => [...vs].sort((a, b) => STATUSES.indexOf(a.status) - STATUSES.indexOf(b.status))[0]!;

/** The questions grouped by their strongest verdict, so what needs deciding comes first. */
function decisions(houses: Judged[]): string {
  const asked = QUESTIONS.filter((q) => houses.some((h) => h.verdicts.some((v) => v.question === q)));
  return STATUSES.map((s) => {
    const qs = asked.filter((q) => strongest(houses.flatMap((h) => h.verdicts.filter((v) => v.question === q))).status === s);
    const none = s === 'change' ? '<p class="muted none">Nothing this time.</p>' : '';
    return qs.length || none ? `<h2>${STATUS[s].icon} ${STATUS[s].label} <span class="muted">${STATUS[s].means}</span></h2>${qs.length ? qs.map((q) => decision(q, houses)).join('') : none}` : '';
  }).join('');
}

// ---------------------------------------------------------------------------------------------
// Every number, one table at a time

const signed = (x: number) => `${x >= 0 ? '+' : '−'}${Math.round(Math.abs(x) * 100)}%`;
const table = (head: string[], rows: string) => `<div class="scroll"><table><thead><tr>${head.map((h) => `<th>${h}</th>`).join('')}</tr></thead><tbody>${rows}</tbody></table></div>`;
const row = (cells: string[], cls = '') => `<tr${cls ? ` class="${cls}"` : ''}>${cells.map((c) => `<td>${c}</td>`).join('')}</tr>`;
const named = (code: string) => `<span class="name">${esc(cap(methodName(code)))} <code>${esc(code)}</code></span>`;

const BUCKET_NAMES: Record<string, string> = { '1-4': 'Rare sellers', '5-24': 'Some sales', '25+': 'Busy items' };

/** Best first; today's setting is highlighted. */
function scoreTable(rows: (MethodRow<Score> & { sellThru?: { mae: number } })[], current: string, fresh?: MethodRow<Score>[]): string {
  const st = rows.some((r) => r.sellThru);
  const head = ['Way of forecasting', 'Off by, by gold', ...(fresh ? ['New days only'] : []), 'Middle item', 'Average item', 'Leans', ...BUCKETS.slice(1).map((b) => BUCKET_NAMES[b]!), ...(st ? ['Share sold'] : [])];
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
      ...(st ? [r.sellThru ? `${(r.sellThru.mae * 100).toFixed(1)} pts` : ''] : []),
    ], r.method === current ? 'current' : '');
  }).join(''));
}

const SUBJECTS = ['Units sold', 'Price', 'Trends', 'Price moves'] as const;

function numbers(subject: (typeof SUBJECTS)[number], h: HorizonReport): string {
  const f = h.fresh;
  if (subject === 'Units sold') return scoreTable(h.sales, CURRENT_SALE_WINDOW, f?.sales);
  if (subject === 'Price') return scoreTable(h.price, CURRENT_PRICE_METHOD, f?.price);
  if (subject === 'Trends') {
    const rows = h.trend.map((t) => {
      const x = f?.trend.find((y) => y.estimator === t.estimator);
      return row([named(t.estimator), t.directionN ? pct(t.directionRight) : '–', t.multiplier.toFixed(2), ...(f ? [x?.n ? x.multiplier.toFixed(2) : '–'] : [])]);
    }).join('');
    return `<p class="muted">Strength: 1 means a trend carries on in full, 0 that it says nothing, below 0 that prices turn back.</p>${table(['Trend', 'Carried on', 'Strength', ...(f ? ['Strength, new days only'] : [])], rows)}`;
  }
  const rows = h.risk.map((r) => {
    const x = f?.risk.find((y) => y.estimator === r.estimator);
    return row([named(r.estimator), pct(r.r2Vol), pct(r.r2Move), pct(r.r2Both), ...(f ? [x?.n ? `${pct(x.r2Vol)} → ${pct(x.r2Both)}` : '–'] : [])]);
  }).join('');
  return `<p class="muted">Share of the price misses explained by how much the price usually swings, by its recent move, and by both.</p>${table(['Recent move', 'Usual swings', 'The move', 'Both', ...(f ? ['Swings → both, new days only'] : [])], rows)}`;
}

/** Three pickers (house, subject, time span) over every table; CSS shows the one picked. */
function allNumbers(houses: Judged[]): string {
  const scored = houses.filter((h) => h.report.horizons.length);
  if (!scored.length) return '<p>Not enough history to score yet.</p>';
  const spans = [...new Set(scored.flatMap((h) => h.report.horizons.map((x) => x.days)))].sort((a, b) => a - b);
  // Opens on the longest time span: the one a plan's sales mostly fall in, and the findings quote.
  const picker = (name: string, label: string, options: string[], on: number) =>
    `<fieldset><legend>${label}</legend>${options.map((o, i) => `<label><input type="radio" name="${name}" id="${name}${i}"${i === on ? ' checked' : ''}><span>${esc(o)}</span></label>`).join('')}</fieldset>`;
  const shown: string[] = [];
  const tables = scored.flatMap((h, a) => SUBJECTS.flatMap((s, b) => spans.map((days, c) => {
    const at = `t${a}-${b}-${c}`;
    shown.push(`#numbers:has(#house${a}:checked):has(#subject${b}:checked):has(#span${c}:checked) .${at}`);
    const x = h.report.horizons.find((y) => y.days === days);
    const about = x ? `Tested from ${plural(x.cutoffs, 'starting day')}${x.fresh ? `, ${x.fresh.cutoffs} new` : ''}${x.cutoffs < MIN_CUTOFFS ? '; too few to trust' : ''}.` : '';
    return `<div class="pick ${at}"><h2>${esc(h.name)}: ${s.toLowerCase()}, ${next(days)}</h2>${x ? `<p class="muted">${about}${b < 2 ? ' Best first.' : ''}</p>${numbers(s, x)}` : '<p>Not enough history for this time span yet.</p>'}</div>`;
  })));
  return `<style>@supports selector(:has(a)){.pick{display:none}${shown.join(',')}{display:block}}</style>
<div class="pickers">${picker('house', 'House', scored.map((h) => h.name), 0)}${picker('subject', 'Subject', [...SUBJECTS], 0)}${picker('span', 'Time span', spans.map((d) => cap(next(d))), spans.length - 1)}</div>${tables.join('')}`;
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
    return row([`<a href="backtest.json?date=${dateOf(r.generatedAt)}">${dateText(r.generatedAt)}</a>`, `${cap(next(longest.days))}, ${plural(longest.cutoffs, 'start')}`, ...cells]);
  }).join('');
  return rows ? table(['Run', 'Time span', 'Units sold: today', 'Best other', 'Price: today', 'Best other'], rows) : '<p>No run with enough history yet.</p>';
}

// ---------------------------------------------------------------------------------------------
// The page

const TABS = [['verdicts', 'Decisions'], ['numbers', 'All numbers'], ['runs', 'Earlier runs'], ['help', 'How to read this']] as const;

/** Shows, of elements that each belong to a tab, the open tab's (`of` gives a tab's selector). */
const forOpenTab = (of: (id: string) => string) => [...TABS.map(([id]) => `body:has(#${id}:target) ${of(id)}`), `body:not(:has(.view:target)) ${of('verdicts')}`].join(',');

const STYLE = `
:root{--bg:#f7f7f5;--card:#fff;--fg:#191919;--muted:#666;--line:#e3e2de;--now:#8b8b87;--alt:#257de0;--good:#e4f5e7;--goodfg:#006c10;--maybe:#fdf1d6;--maybefg:#7a5200;--keep:#ededea;--hl:#eef4ff;color-scheme:light dark}
@media (prefers-color-scheme:dark){:root{--bg:#121211;--card:#191919;--fg:#efefef;--muted:#9c9c9c;--line:#30302d;--now:#8a8a86;--alt:#338ced;--good:#17331c;--goodfg:#7fdc8e;--maybe:#3a2d0e;--maybefg:#f5c65b;--keep:#2b2b29;--hl:#1c2533}}
*{box-sizing:border-box}body{background:var(--bg);color:var(--fg);font:16px/1.5 system-ui,sans-serif;margin:0 auto;max-width:1000px;padding:20px 16px 64px}
h1{font-size:1.5rem;margin:0}h2{font-size:1.05rem;margin:1.8em 0 .5em}h3{font-size:1rem;margin:0}p{margin:.5em 0}
.muted{color:var(--muted);font-size:.9em;font-weight:normal}code{color:var(--muted);font-size:.82em}.sr{position:absolute;width:1px;height:1px;overflow:hidden;clip-path:inset(50%)}
nav{position:sticky;top:0;z-index:1;background:var(--bg);display:flex;gap:4px;overflow-x:auto;border-bottom:1px solid var(--line);margin-top:12px}nav a{color:var(--muted);text-decoration:none;padding:9px 12px;white-space:nowrap;border-bottom:2px solid transparent}nav a:hover{color:var(--fg)}
.view{scroll-margin-top:200px}
@supports selector(:has(a)){.view{display:none}.view:target,body:not(:has(.view:target)) #verdicts{display:block}
${forOpenTab((id) => `nav a[href="#${id}"]`)}{color:var(--fg);font-weight:600;border-color:var(--alt)}
.rulesets{display:none}${forOpenTab((id) => `.for-${id}`)}{display:flex}}
.rulesets{flex-wrap:wrap;align-items:center;gap:4px;margin-top:12px}.rulesets .muted{margin-right:6px}.rulesets a{color:var(--fg);text-decoration:none;padding:4px 10px;border:1px solid var(--line);border-radius:7px;background:var(--card);font-size:.92em}.rulesets a:hover{border-color:var(--muted)}.rulesets a[aria-current]{border-color:var(--alt);box-shadow:inset 0 0 0 1px var(--alt);font-weight:600}.rulesets a.empty{color:var(--muted);background:none;font-weight:normal}
.chip{display:inline-block;border-radius:99px;padding:1px 10px;font-size:.82rem;font-weight:600;white-space:nowrap;background:var(--keep)}.chip.change{background:var(--good);color:var(--goodfg)}.chip.once{background:var(--maybe);color:var(--maybefg)}
.q{background:var(--card);border:1px solid var(--line);border-radius:10px;margin:8px 0}.q summary{display:flex;gap:12px;align-items:center;padding:12px 16px;cursor:pointer;list-style:none}.q summary::-webkit-details-marker{display:none}
.q summary::before{content:"";flex:none;width:7px;height:7px;border:solid var(--muted);border-width:0 2px 2px 0;transform:rotate(-45deg)}.q[open] summary::before{transform:rotate(45deg)}
.ask{flex:1}.ask b,.ask span{display:block}.ask span{color:var(--muted);font-size:.92em}.chips{display:flex;gap:6px;flex-wrap:wrap}.none{margin:0 0 0 2px}
.open{border-top:1px solid var(--line);padding:10px 16px 16px}.houses{display:grid;grid-template-columns:repeat(auto-fit,minmax(280px,1fr));gap:20px 36px;margin-top:14px}.houses h3{display:flex;gap:8px;align-items:center}
.legend{display:flex;flex-wrap:wrap;gap:2px 16px;font-size:.88em}.legend i{display:inline-block;width:10px;height:10px;border-radius:2px;margin-right:6px}i.now{background:var(--now)}i.alt{background:var(--alt)}
.span{border-top:1px solid var(--line);padding:7px 0;font-size:.9em}.when{display:flex;justify-content:space-between}.when>:last-child{text-align:right}.when small{display:block;color:var(--muted)}.bar{display:flex;align-items:center;gap:8px;height:17px;padding-right:52px}.bar i{height:11px;border-radius:0 4px 4px 0;flex:none}.bar b{font-weight:normal;font-variant-numeric:tabular-nums}.ok{color:var(--goodfg);font-weight:700}
.scroll{overflow-x:auto}table{border-collapse:collapse;font-variant-numeric:tabular-nums;font-size:.88em}th,td{padding:5px 12px 5px 0;border-bottom:1px solid var(--line);text-align:right;white-space:nowrap}th{color:var(--muted);font-weight:600}th:first-child,td:first-child{text-align:left}tr.current td{background:var(--hl)}em{font-style:normal;font-weight:600}
.name{display:inline-block;white-space:normal;min-width:190px;max-width:270px;line-height:1.35;vertical-align:middle}.name code{white-space:nowrap}
.pickers{display:flex;flex-wrap:wrap;gap:10px 24px;margin-top:18px}fieldset{border:0;padding:0;margin:0;display:flex;flex-wrap:wrap;gap:4px}legend{color:var(--muted);font-size:.85em;padding:0 0 4px}label input{position:absolute;opacity:0}label span{display:block;padding:4px 10px;border:1px solid var(--line);border-radius:7px;background:var(--card);cursor:pointer;font-size:.92em}label input:checked+span{border-color:var(--alt);box-shadow:inset 0 0 0 1px var(--alt);font-weight:600}label input:focus-visible+span{outline:2px solid var(--alt);outline-offset:2px}
.others{margin-top:2em}.others summary{cursor:pointer;color:var(--muted)}.others li{margin:.35em 0}dt{font-weight:600;margin-top:.9em}dd{margin:0}
@media (max-width:560px){.q summary{flex-wrap:wrap}.chips{width:100%;padding-left:19px}.ask{flex:1 1 80%}}
`;

/**
 * The ruleset picker: links, so a choice has its own address. One copy per tab, of which CSS shows
 * the open tab's, so that switching ruleset stays on the tab. Hardcore has no auction house yet, so
 * it only shows once a run has it.
 */
function rulesetPicker(chosen: Ruleset, scored: Set<Ruleset | undefined>): string {
  const offered = (Object.keys(RULESET_NAMES) as Ruleset[]).filter((r) => r !== 'hardcore' || scored.has(r));
  return TABS.map(([id]) => `<div class="rulesets for-${id}" role="group" aria-label="Ruleset"><span class="muted">Ruleset</span>${offered.map((r) =>
    `<a href="?ruleset=${r}#${id}"${r === chosen ? ' aria-current="true"' : ''}${scored.has(r) ? '' : ' class="empty"'}>${RULESET_NAMES[r]}${scored.has(r) ? '' : ' <small>no data yet</small>'}</a>`).join('')}</div>`).join('');
}

const HELP = `<p>Once a week, the collector goes back to each past day, forecasts what would sell and at what price using only what was known then, and checks that against what happened. It tries other ways of forecasting too, to see if one does better. Nothing changes on its own.</p><dl>
<dt>Off by 40%</dt><dd>On average, what sold was 1.4 times the forecast, or the forecast 1.4 times what sold: for 100 forecast, about 140 or 71. Prices work the same way.</dd>
<dt>By gold</dt><dd>Items count by the gold they trade, so missing on a busy, valuable item weighs more than on a rare one. The verdicts use this figure.</dd>
<dt>Ready to change</dt><dd>The alternative was off by at least ${Math.round((1 - CLEAR_WIN) * 100)}% less than today's way at every time span, two runs in a row. (Trends and price moves have a bar of their own.)</dd>
<dt>Promising</dt><dd>It cleared that bar in this run, but not yet twice.</dd>
<dt>New days</dt><dd>Each run tests all the history again, so most of its days were in the run before too. New days are the starting days that run could not test yet. A win has to hold on those alone.</dd>
<dt>In the tables</dt><dd>“Leans” is the average direction: + means forecasts ran high. Rare sellers were seen selling 1–4 times in 14 days, some sales 5–24, busy items 25 or more. Share sold is how far off, in points, the share of listings that sell rather than expire was. The short codes are the names the log and the JSON use.</dd></dl>`;

export function renderHtml(history: BacktestReport[], options: PageOptions = {}): string {
  const [latest, previous] = history;
  const scored = new Set((latest?.houses ?? []).map((h) => rulesetOf(h.key)));
  // The default: the ruleset whose data reaches the addon, else the first with any.
  const planned = latest?.houses.find((h) => options.published?.(h.key)) ?? latest?.houses[0];
  const asked = RULESETS.find((r) => r === options.ruleset) ?? (planned && rulesetOf(planned.key));
  const chosen = options.ruleset === undefined ? undefined : asked;
  const houses = (latest?.houses ?? []).filter((h) => !chosen || rulesetOf(h.key) === chosen).map((report) => ({
    report,
    name: houseName(report.key, !chosen && scored.size > 1),
    used: options.published?.(report.key) ?? true,
    verdicts: verdicts(report, previous?.houses.find((x) => x.key === report.key)),
  }));
  // With none of them published (a changed setting), set none apart.
  const main = houses.some((h) => h.used) ? houses.filter((h) => h.used) : houses;
  const rest = houses.filter((h) => !main.includes(h));
  const judged = main.filter((h) => h.verdicts.length);
  const others = rest.filter((h) => h.verdicts.length);
  const ordered = [...main, ...rest];

  const head = (body: string) => `<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
<title>Forecast backtest</title><style>${STYLE}</style></head><body><h1>Forecast backtest</h1>${body}</body></html>`;
  if (!latest) return head('<p>No backtest has run yet. The collector runs one a week, after the nightly backup.</p>');

  const intro = (over: string) => `<p class="muted">Would another way of forecasting do better? Run of ${dateText(latest.generatedAt)}${over}.</p>${chosen ? rulesetPicker(chosen, scored) : ''}`;
  if (chosen && !houses.length) {
    return head(`${intro('')}<h2>No backtest for ${RULESET_NAMES[chosen]} yet</h2>
<p>The collector has to gather its auction houses first: add <code>${chosen}</code> to <code>RULESETS</code> in <code>deploy/.env</code>. Its first results come with a weekly run once there are a few days of history, and a change needs two runs to agree.</p>`);
  }

  const days = Math.max(0, ...houses.map((h) => Math.round(h.report.coveredDays)));
  const unused = options.published && houses.length && !houses.some((h) => h.used) ? "<p class=\"muted\">None of these houses are in the data file, so nothing here affects your plans.</p>" : '';
  const views: Record<(typeof TABS)[number][0], string> = {
    verdicts: `${unused}${judged.length ? decisions(judged) : '<p>Not enough history to judge yet.</p>'}${others.map((h) => `<details class="others"><summary>${esc(h.name)}: not in the data file, so it doesn't affect your plans</summary><ul>${h.verdicts.map((v) => `<li>${ASKED[v.question].title} <span class="chip ${v.status}">${STATUS[v.status].label}</span></li>`).join('')}</ul></details>`).join('')}`,
    numbers: allNumbers(ordered),
    runs: `<p class="muted">How far off, by gold, at each run's longest time span. A run's date opens its full data (JSON).</p>${ordered.map((h) => `<h2>${esc(h.name)}</h2>${runsTable(history, h.report.key)}`).join('')}`,
    help: HELP,
  };
  return head(`${intro(`, over ${plural(days, 'day')} of data`)}
<nav>${TABS.map(([id, label]) => `<a href="#${id}">${label}</a>`).join('')}</nav>
${TABS.map(([id]) => `<section class="view" id="${id}">${views[id]}</section>`).join('\n')}`);
}
