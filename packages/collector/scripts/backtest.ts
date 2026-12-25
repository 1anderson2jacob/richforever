// Forecast backtest over a copy of the collector's database (never the live one: it only reads,
// but a long read holds the WAL open). See src/metrics/backtest.ts and docs/spec.md. The
// collector also runs it weekly and serves the result at /backtest.
//   pnpm --filter @fahp/collector backtest <fahp.sqlite> [--house rp-alliance] [--json report.json] [--html report.html]
// --previous <report.json> (a /backtest.json?date= download) also scores the starting days new since that run.

import Database from 'better-sqlite3';
import { readFileSync, writeFileSync } from 'node:fs';
import { resolve } from 'node:path';
import { type BacktestReport, BUCKETS, type MethodRow, type Score, runBacktest } from '../src/metrics/backtest';
import { renderHtml } from '../src/metrics/backtest-report';

const houses: string[] = [];
let json: string | undefined;
let html: string | undefined;
let previousPath: string | undefined;
let path: string | undefined;
const args = process.argv.slice(2);
for (let i = 0; i < args.length; i++) {
  const a = args[i]!;
  if (a === '--house') houses.push(args[++i] ?? '');
  else if (a === '--json') json = args[++i];
  else if (a === '--html') html = args[++i];
  else if (a === '--previous') previousPath = args[++i];
  else path = a;
}
if (!path) {
  console.error('usage: backtest <fahp.sqlite> [--house <key>]... [--json <out.json>] [--html <out.html>] [--previous <report.json>]');
  process.exit(1);
}

const db = new Database(resolve(path), { readonly: true, fileMustExist: true });
const previous = previousPath ? (JSON.parse(readFileSync(resolve(previousPath), 'utf8')) as BacktestReport) : undefined;
const started = performance.now();
const report = await runBacktest(db, { houses, previous });
const seconds = (performance.now() - started) / 1000;

const pct = (x: number) => `${x >= 0 ? '' : '-'}${Math.round(Math.abs(x) * 100)}%`;
const signed = (x: number) => `${x >= 0 ? '+' : '-'}${Math.round(Math.abs(x) * 100)}%`;
const day = (t: number) => new Date(t * 1000).toISOString().slice(0, 16).replace('T', ' ');

function print(head: string[], body: string[][]): void {
  const widths = head.map((h, i) => Math.max(h.length, ...body.map((r) => r[i]!.length)));
  const line = (cells: string[]) => '  ' + cells.map((c, i) => (i === 0 ? c.padEnd(widths[i]!) : c.padStart(widths[i]!))).join('  ');
  console.log(line(head));
  for (const r of body) console.log(line(r));
}

function table(title: string, rows: (MethodRow<Score> & { extra?: string })[], extraTitle?: string, fresh?: MethodRow<Score>[]): void {
  console.log(`\n  ${title}`);
  const head = ['method', 'n', 'typical', 'mean', 'bias', 'gold', ...BUCKETS.slice(1).map((b) => `${b} ev`)];
  if (extraTitle) head.push(extraTitle);
  if (fresh) head.push('gold, new days');
  print(
    head,
    rows.map((r) => {
      const a = r.scores.all;
      const cells = [r.method, String(a.n), pct(a.typical), pct(a.mean), signed(a.bias), pct(a.gold)];
      for (const b of BUCKETS.slice(1)) cells.push(r.scores[b].n ? pct(r.scores[b].typical) : '-');
      if (extraTitle) cells.push(r.extra ?? '');
      if (fresh) {
        const f = fresh.find((x) => x.method === r.method)?.scores.all;
        cells.push(f?.n ? pct(f.gold) : '-');
      }
      return cells;
    }),
  );
}

console.log(`Backtest of ${path} (${seconds.toFixed(1)} s)`);
console.log('Errors are factors off: typical = median, mean = mean of |log error|, bias = average lean (+ forecast too high),');
console.log('gold = mean weighted by gold traded; the "ev" columns are the typical error for items with that many sale events in the 14 days before.');
if (!report.houses.length) console.log('\nNo house has sale coverage in this database.');
for (const h of report.houses) {
  console.log(`\n${h.key}: ${day(h.from)} to ${day(h.to)} UTC, ${h.coveredDays.toFixed(1)} covered days, ${h.items} items with sales`);
  if (!h.horizons.length) console.log('  not enough history to score yet');
  for (const hz of h.horizons) {
    console.log(`\n== next ${hz.days} day${hz.days === 1 ? '' : 's'} (${hz.cutoffs} starting day${hz.cutoffs === 1 ? '' : 's'}${hz.fresh ? `, ${hz.fresh.cutoffs} new` : ''})`);
    table('Units sold', hz.sales.map((r) => ({ ...r, extra: (r.sellThru.mae * 100).toFixed(1) + ' pts' })), 'sell-thru err', hz.fresh?.sales);
    table('Price (value when sold)', hz.price, undefined, hz.fresh?.price);
    console.log('\n  Do trends continue? (multiplier: 1 continues, 0 says nothing, below 0 reverses)');
    print(['trend', 'n', 'multiplier', 'direction right'], hz.trend.map((t) => [t.estimator, String(t.n), t.multiplier.toFixed(2), t.directionN ? pct(t.directionRight) : '-']));
    console.log('\n  Recent move as risk (share of the spread in |price error| explained)');
    print(['trend', 'n', 'vol', 'move', 'both'], hz.risk.map((r) => [r.estimator, String(r.n), pct(r.r2Vol), pct(r.r2Move), pct(r.r2Both)]));
  }
}

if (json) {
  writeFileSync(resolve(json), JSON.stringify(report, null, 1));
  console.log(`\nwrote ${json}`);
}
if (html) {
  writeFileSync(resolve(html), renderHtml(previous ? [report, previous] : [report]));
  console.log(`wrote ${html}`);
}
