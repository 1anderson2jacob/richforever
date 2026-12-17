// Profession recipes: reagents and output from the Blizzard static API (stored in SQLite and
// refreshed weekly), joined at publish time with a committed snapshot of Forever's client tables
// (wowf-recipes.json, see scripts/snapshot-wago.ts) for spell ids, skill thresholds, cooldowns and
// workstations.

import { RECIPE_FIELDS, type Recipe } from '@fahp/shared';
import type { BlizzardClient } from '../blizzard/client';
import {
  localizedText,
  professionIndexSchema,
  professionSchema,
  recipeApiSchema,
  skillTierSchema,
  type RecipeApi,
} from '../blizzard/schemas';
import type { DB } from '../db/db';
import type { Logger } from '../log';
import snapshot from './wowf-recipes.json' with { type: 'json' };

const CONCURRENCY = 8;

/** recipe id -> [spellId, skillLine, yellow, gray, cooldownSeconds, cooldownCategory, station, tools] */
type SnapshotRow = [number, number, number, number, number, number, number, number[][]];
const SNAPSHOT = snapshot.recipes as unknown as Record<string, SnapshotRow>;
export const SNAPSHOT_BUILD = snapshot.build;

interface StoredRecipe {
  id: number;
  professionId: number;
  name: string;
  itemId: number;
  qty: number;
  reagents: Record<string, number>;
}

function toStored(professionId: number, r: RecipeApi): StoredRecipe {
  const cq = r.crafted_quantity;
  let qty = 0;
  if (r.crafted_item && cq) qty = typeof cq.value === 'number' ? cq.value : (Number(cq.minimum) + Number(cq.maximum)) / 2;
  const reagents: Record<string, number> = {};
  for (const g of r.reagents) reagents[String(g.reagent.id)] = (reagents[String(g.reagent.id)] ?? 0) + g.quantity;
  return { id: r.id, professionId, name: localizedText(r.name), itemId: r.crafted_item?.id ?? 0, qty, reagents };
}

/**
 * Fetch every profession recipe and replace the stored set in one transaction. Any failure
 * (including a ShapeError) throws before anything is written, so the previous set survives.
 */
export async function refreshRecipes(db: DB, client: BlizzardClient, now: number, log: Logger): Promise<number> {
  const ns = { namespace: client.staticNs, locale: 'en_US' };
  const { data: idx } = await client.getJson('/data/wow/profession/index', ns, professionIndexSchema);

  const work: [number, number][] = [];
  for (const p of idx.professions) {
    if (/\[DNT\]/.test(localizedText(p.name))) continue; // "Test Profession [DNT]"
    const { data: prof } = await client.getJson(`/data/wow/profession/${p.id}`, ns, professionSchema);
    for (const tier of prof.skill_tiers) {
      const { data: st } = await client.getJson(`/data/wow/profession/${p.id}/skill-tier/${tier.id}`, ns, skillTierSchema);
      for (const cat of st.categories) for (const r of cat.recipes) work.push([p.id, r.id]);
    }
  }

  const out: StoredRecipe[] = [];
  let next = 0;
  await Promise.all(
    Array.from({ length: CONCURRENCY }, async () => {
      while (next < work.length) {
        const [professionId, id] = work[next++]!;
        const { data } = await client.getJson(`/data/wow/recipe/${id}`, ns, recipeApiSchema);
        out.push(toStored(professionId, data));
      }
    }),
  );

  const ins = db.prepare('INSERT OR REPLACE INTO recipe (id, profession_id, name, item_id, qty, reagents, fetched_at) VALUES (?, ?, ?, ?, ?, ?, ?)');
  db.transaction(() => {
    db.prepare('DELETE FROM recipe').run();
    for (const r of out) ins.run(r.id, r.professionId, r.name, r.itemId, r.qty, JSON.stringify(r.reagents), now);
  })();
  const unmatched = out.filter((r) => !SNAPSHOT[String(r.id)]).map((r) => `${r.id} ${r.name}`);
  log.info('recipes refreshed', { recipes: out.length, snapshotBuild: SNAPSHOT_BUILD });
  // Expected: 1 ("Smelt Copper (Test)"). More means the game changed; re-run snapshot:wago.
  if (unmatched.length > 1) log.warn('recipes missing from the client-table snapshot; they are not published', { unmatched: unmatched.slice(0, 20), count: unmatched.length });
  return out.length;
}

/**
 * The data file's `recipes` map, keyed by the spell id the game client uses (RECIPE_FIELDS).
 * Recipes missing from the client-table snapshot are left out: without a spell id the addon
 * can't match them to what a character knows. A new game build needs a new snapshot.
 * Two spells are taught by two identical recipes in different professions (Synthetic Gordok
 * Ogre Suit: Tailoring and Leatherworking); the lower recipe id wins.
 */
export function publishedRecipes(db: DB): Record<string, Recipe> {
  const rows = db.prepare('SELECT id, item_id, qty, reagents FROM recipe ORDER BY id').all() as {
    id: number; item_id: number; qty: number; reagents: string;
  }[];
  const recipes: Record<string, Recipe> = {};
  for (const r of rows) {
    const s = SNAPSHOT[String(r.id)];
    if (!s) continue;
    const [spell, skillLine, yellow, gray, cooldown, cdCategory, station, tools] = s;
    if (recipes[String(spell)]) continue;
    const row: Recipe = [r.item_id, r.qty, JSON.parse(r.reagents) as Record<string, number>, skillLine, yellow, gray, cooldown, cdCategory, station, tools];
    if (row.length !== RECIPE_FIELDS.length) throw new Error('recipe row does not match RECIPE_FIELDS');
    recipes[String(spell)] = row;
  }
  return recipes;
}
