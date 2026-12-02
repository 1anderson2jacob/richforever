// One-shot API probe for the open questions in docs/spec.md: lists rulesets and houses, the
// guessed house -> ruleset/faction map, and the shape of one item and one commodity snapshot.
// Stores nothing.   pnpm --filter @fahp/collector probe

import { BlizzardClient } from './blizzard/client';
import { mapHouses } from './blizzard/houses';
import { houseIndexSchema, localizedText, rulesetIndexSchema, rulesetSchema } from './blizzard/schemas';
import { loadDotEnv } from './config';
import { createNormalizer, type Feed } from './ingest/listings';
import { streamAuctions } from './ingest/stream';
import { createLogger } from './log';
import { RULESETS, type Ruleset } from '@fahp/shared';

loadDotEnv();
const id = process.env.BLIZZARD_CLIENT_ID;
const secret = process.env.BLIZZARD_CLIENT_SECRET;
if (!id || !secret) {
  console.error('Set BLIZZARD_CLIENT_ID and BLIZZARD_CLIENT_SECRET (in .env or the environment).');
  process.exit(1);
}
const region = (process.env.REGION ?? 'us') as 'us';
const log = createLogger('warn');
const c = new BlizzardClient({ region, clientId: id, clientSecret: secret, log });
const ns = { namespace: c.dynamicNs, locale: 'en_US' };

const { data: idx } = await c.getJson('/data/wow/ruleset/index', ns, rulesetIndexSchema);
console.log('\nRulesets:');
for (const r of idx.rulesets) {
  // The index has ids only; names are on each ruleset's endpoint.
  const { data } = await c.getJson(`/data/wow/ruleset/${r.id}`, ns, rulesetSchema);
  console.log(`  ${r.id}\t${localizedText(data.name)}`);
}

const rid = idx.rulesets[0]!.id;
const { data: hIdx, lastModified } = await c.getJson(`/data/wow/ruleset/${rid}/auctions/`, ns, houseIndexSchema);
console.log(`\nHouses (ruleset ${rid}, Last-Modified ${lastModified ? new Date(lastModified * 1000).toISOString() : 'none'}):`);
const areaRulesets = (process.env.AREA_RULESETS ?? RULESETS.join(',')).split(',') as Ruleset[];
const houses = mapHouses(hIdx.auctions.map((a) => ({ id: a.id, name: localizedText(a.name) })), { areaRulesets, overrides: {} });
for (const h of houses) console.log(`  ${h.id}\tarea ${h.area}\t${h.key ?? '-'}\t${h.name}`);

// Shape of one house's item and commodity snapshots.
const house = houses[0]!;
for (const feed of ['items', 'commodities'] as Feed[]) {
  const path = `/data/wow/ruleset/${rid}/auctions/${house.id}${feed === 'commodities' ? '/commodities' : ''}`;
  const res = await c.getStream(path, { namespace: c.dynamicNs }, null);
  if (res.status !== 'ok') continue;
  const norm = createNormalizer(feed);
  let sample: unknown = null;
  const n = await streamAuctions(res.body, (raw) => {
    sample ??= raw;
    norm.add(raw);
  });
  console.log(`\n${feed} for house ${house.id}: ${n} auctions, ${norm.invalid} invalid, Last-Modified ${res.lastModified ? new Date(res.lastModified * 1000).toISOString() : 'none'}`);
  if (norm.firstIssue) console.log(`  first validation issue: ${norm.firstIssue}`);
  if (norm.itemFields.size) console.log(`  item fields: ${[...norm.itemFields].sort().join(', ')}`);
  console.log(`  sample: ${JSON.stringify(sample)}`);
}
console.log('\nCompare the guessed keys above with in-game prices, then set AREA_RULESETS or HOUSE_MAP if needed.');
