// Recipe items (item class 9) from the Blizzard static API: the spell each teaches and the skill
// level it needs, so plans can suggest buying a recipe on the AH and learning it (2d part 2).
// The item search finds them (about 1,970 on Forever, 3 Dec 2026, some of them Season of
// Discovery spell notes) but carries neither field: each new item that teaches a profession
// recipe is looked up once on /data/wow/item/{id} (for the skill level) and kept in SQLite.

import type { BlizzardClient } from '../blizzard/client';
import { ApiError } from '../blizzard/client';
import { itemSearchSchema, recipeItemApiSchema } from '../blizzard/schemas';
import type { DB } from '../db/db';
import type { Logger } from '../log';
import snapshot from './wowf-recipes.json' with { type: 'json' };

/** Recipe item id -> the recipe spell it teaches, from the client tables (snapshot-wago.ts). */
const SNAPSHOT_ITEMS = (snapshot as unknown as { recipeItems: Record<string, number> }).recipeItems;

const RECIPE_CLASS = 9;
/** The search returns at most this many results per query; a full range is split in two. */
const SEARCH_CAP = 1000;
const MAX_ID = 999_999;
const CONCURRENCY = 5;

/** Every recipe item id, searching id ranges and halving any range the search caps. */
async function recipeItemIds(client: BlizzardClient, cap: number): Promise<number[]> {
  const ns = { namespace: client.staticNs, locale: 'en_US' };
  const ids: number[] = [];
  const ranges: [number, number][] = [[0, MAX_ID]];
  while (ranges.length) {
    const [lo, hi] = ranges.pop()!;
    const { data } = await client.getJson(
      '/data/wow/search/item',
      { ...ns, 'item_class.id': RECIPE_CLASS, id: `[${lo},${hi}]`, orderby: 'id', _pageSize: SEARCH_CAP, _page: 1 },
      itemSearchSchema,
    );
    const capped = data.results.length >= cap || (data.pageCount ?? 1) > 1;
    if (capped && hi > lo) {
      const mid = Math.floor((lo + hi) / 2);
      ranges.push([lo, mid], [mid + 1, hi]);
      continue;
    }
    for (const r of data.results) ids.push(r.data.id);
  }
  return [...new Set(ids)].sort((a, b) => a - b);
}

/**
 * Find recipe items not yet stored and look each up for the skill it needs. Only items the
 * client-table snapshot says teach a profession recipe are looked up (about 1,900 the first
 * time, Season of Discovery spell notes and books left out; a handful after). A failure
 * (including a ShapeError) throws; what was stored before survives, and items already looked up
 * in this run are kept. Returns how many items were looked up.
 */
export async function refreshRecipeItems(
  db: DB, client: BlizzardClient, now: number, log: Logger, searchCap = SEARCH_CAP,
): Promise<number> {
  const ns = { namespace: client.staticNs, locale: 'en_US' };
  const all = await recipeItemIds(client, searchCap);
  const known = new Set((db.prepare('SELECT item_id FROM recipe_item').all() as { item_id: number }[]).map((r) => r.item_id));
  const todo = all.filter((id) => !known.has(id) && SNAPSHOT_ITEMS[String(id)]);
  const ins = db.prepare(
    'INSERT OR REPLACE INTO recipe_item (item_id, spell_id, profession_id, skill_level, fetched_at) VALUES (?, ?, ?, ?, ?)',
  );
  let next = 0;
  let withSkill = 0;
  await Promise.all(
    Array.from({ length: CONCURRENCY }, async () => {
      while (next < todo.length) {
        const id = todo[next++]!;
        let spell = 0;
        let profession = 0;
        let level = 0;
        try {
          const { data } = await client.getJson(`/data/wow/item/${id}`, ns, recipeItemApiSchema);
          const skill = data.preview_item?.requirements?.skill;
          spell = data.preview_item?.spells?.[0]?.spell.id ?? 0;
          if (skill) {
            profession = skill.profession.id;
            level = skill.level;
            withSkill++;
          }
        } catch (e) {
          if (!(e instanceof ApiError && e.status === 404)) throw e;
        }
        ins.run(id, spell, profession, level, now);
      }
    }),
  );
  log.info('recipe items refreshed', { recipeItems: all.length, lookedUp: todo.length, withSkill });
  return todo.length;
}

/**
 * The data file's `recipeItems`: recipe item id -> [spellId, skill level], for items that need a
 * profession skill and teach a published recipe (`recipes`, keyed by spell id). The taught spell
 * is the API's when it names one, else the client tables' (the API names it for only about 1 in
 * 9). Several items may teach one spell.
 */
export function publishedRecipeItems(db: DB, recipes: Record<string, unknown>): Record<string, [number, number]> {
  const rows = db.prepare('SELECT item_id, spell_id, skill_level FROM recipe_item WHERE profession_id > 0 ORDER BY item_id').all() as {
    item_id: number; spell_id: number; skill_level: number;
  }[];
  const out: Record<string, [number, number]> = {};
  for (const r of rows) {
    const spell = r.spell_id || SNAPSHOT_ITEMS[String(r.item_id)] || 0;
    if (spell && recipes[String(spell)]) out[String(r.item_id)] = [spell, r.skill_level];
  }
  return out;
}
