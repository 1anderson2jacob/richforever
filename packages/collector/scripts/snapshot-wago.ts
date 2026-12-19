// Writes src/static/wowf-recipes.json, the client-table snapshot a new database starts from, from
// wago.tools (product `wowf`). The running collector keeps its own snapshot current (it checks wago
// daily and adopts a newer build once it passes a review against the API's recipes; see
// src/static/client-tables.ts), so this only refreshes the starting point:
//   pnpm --filter @fahp/collector snapshot:wago            the newest live build
//   pnpm --filter @fahp/collector snapshot:wago <build>    a given one, e.g. 1.60.1.71542

import { readFileSync, writeFileSync } from 'node:fs';
import { dirname, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { buildSnapshot, diffSnapshots, downloadTables, latestBuild, type ClientSnapshot } from '../src/static/client-tables';

const out = resolve(dirname(fileURLToPath(import.meta.url)), '../src/static/wowf-recipes.json');
const build = process.argv[2] ?? (await latestBuild(fetch, 'wowf'));
const before = JSON.parse(readFileSync(out, 'utf8')) as ClientSnapshot;
const snapshot = buildSnapshot(build, await downloadTables(fetch, build));
writeFileSync(out, JSON.stringify(snapshot, null, 0) + '\n');
console.log(
  `wrote build ${build}: ${Object.keys(snapshot.recipes).length} recipes, ${Object.keys(snapshot.recipeItems).length} recipe items and ${snapshot.noVendorValue.length} no-vendor-value items to ${out}`,
);
console.log('changes:', JSON.stringify(diffSnapshots(before, snapshot)));
