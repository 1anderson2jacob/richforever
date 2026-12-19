// A fake wago.tools serving a build list and client tables (CSV) generated from a snapshot, so a
// review against the fake API's recipes (fake-api.ts) can pass or fail on purpose.

import bundled from '../src/static/wowf-recipes.json' with { type: 'json' };
import type { ClientSnapshot } from '../src/static/client-tables';

/** The fake API's recipes and their reagents, as the client's SpellReagents should list them. */
export const API_REAGENTS: Record<number, Record<number, number>> = {
  17187: { 12359: 1, 12363: 1, 11082: 0 }, // Transmute: Arcanite (9840); the essence at 0, as the game lists it
  3931: { 4364: 3, 2589: 1 }, // Coarse Dynamite (2427)
  7428: { 10938: 1 }, // Enchant Bracer - Minor Deflect (4293)
};

export interface FakeWagoOptions {
  builds: { version: string; is_bgdl?: boolean }[];
  /** Change the snapshot served for a build. */
  tweak?: (s: ClientSnapshot) => void;
  reagents?: Record<number, Record<number, number>>;
}

const csv = (header: string[], rows: (string | number)[][]) => [header.join(','), ...rows.map((r) => r.join(','))].join('\n') + '\n';

export function fakeWago(opts: FakeWagoOptions) {
  const calls: string[] = [];
  const fetchFn = (async (input: string | URL) => {
    const url = String(input);
    calls.push(url);
    if (url === 'https://wago.tools/api/builds') {
      return Response.json({ wow: [], wowf: opts.builds.map((b) => ({ product: 'wowf', version: b.version, is_bgdl: b.is_bgdl ?? false })) });
    }
    const m = /^https:\/\/wago\.tools\/db2\/(\w+)\/csv\?build=([\d.]+)$/.exec(url);
    if (!m) return new Response('not found', { status: 404 });
    const s = structuredClone(bundled) as unknown as ClientSnapshot;
    opts.tweak?.(s);
    const recipes = Object.entries(s.recipes);
    const reagents = opts.reagents ?? API_REAGENTS;
    const body: Record<string, () => string> = {
      SkillLineAbility: () => csv(['ID', 'SkillLine', 'Spell', 'TrivialSkillLineRankLow', 'TrivialSkillLineRankHigh', 'Unused'],
        recipes.map(([id, r]) => [id, r[1], r[0], r[2], r[3], '"x, ""quoted"""'])),
      ItemEffect: () => csv(['ID', 'TriggerType', 'SpellID'], Object.entries(s.recipeItems).map(([item, spell]) => [item, 6, spell])),
      ItemXItemEffect: () => csv(['ItemEffectID', 'ItemID'], Object.keys(s.recipeItems).map((item) => [item, item])),
      SpellCategories: () => csv(['SpellID', 'Category', 'DifficultyID'], recipes.filter(([, r]) => r[5]).map(([, r]) => [r[0], r[5], 0])),
      SpellCooldowns: () => csv(['SpellID', 'CategoryRecoveryTime', 'RecoveryTime', 'DifficultyID'],
        recipes.filter(([, r]) => r[4]).map(([, r]) => [r[0], r[4] * 1000, 0, 0])),
      SpellCastingRequirements: () => csv(['SpellID', 'RequiresSpellFocus'], recipes.filter(([, r]) => r[6]).map(([, r]) => [r[0], r[6]])),
      ItemSparse: () => csv(['ID', 'Flags_1', 'TotemCategoryID'], s.noVendorValue.map((id) => [id, 0x1000, 0])),
      SpellTotems: () => csv(['SpellID', 'RequiredTotemCategoryID_0', 'RequiredTotemCategoryID_1', 'Totem_0', 'Totem_1'], [[1, 0, 0, 0, 0]]), // a spell needing nothing: an empty table is refused
      TotemCategory: () => csv(['ID', 'TotemCategoryType', 'TotemCategoryMask'], [[1, 1, 1]]),
      SpellReagents: () => csv(['ID', 'SpellID', ...[0, 1, 2, 3, 4, 5, 6, 7].flatMap((i) => [`Reagent_${i}`, `ReagentCount_${i}`])],
        Object.entries(reagents).map(([spell, items], i) => {
          const cells: (string | number)[] = [i + 1, spell];
          const list = Object.entries(items);
          for (let k = 0; k < 8; k++) cells.push(list[k]?.[0] ?? 0, list[k]?.[1] ?? 0);
          return cells;
        })),
    };
    const make = body[m[1]!];
    return make ? new Response(make()) : new Response('not found', { status: 404 });
  }) as typeof fetch;
  return { fetch: fetchFn, calls };
}
