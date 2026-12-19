import { describe, expect, it } from 'vitest';
import {
  buildSnapshot,
  diffSnapshots,
  latestBuild,
  parseCsv,
  reagentsBySpell,
  reviewSnapshot,
  type ApiRecipe,
  type ClientSnapshot,
  type Tables,
} from '../src/static/client-tables';
import bundled from '../src/static/wowf-recipes.json' with { type: 'json' };
import { API_REAGENTS, fakeWago } from './fake-wago';

const BUNDLED = bundled as unknown as ClientSnapshot;

describe('parseCsv', () => {
  it('keeps only the asked columns and reads quoted fields', () => {
    const rows = parseCsv('ID,Name,Flags_1\r\n1,"Linen, ""fine""",4096\r\n2,Silk,0', ['ID', 'Flags_1']);
    expect(rows).toEqual([{ ID: '1', Flags_1: '4096' }, { ID: '2', Flags_1: '0' }]);
  });

  it('throws when a column is missing (the table changed shape)', () => {
    expect(() => parseCsv('ID,Other\n1,2\n', ['ID', 'Flags_1'], 'ItemSparse')).toThrow(/ItemSparse: missing columns Flags_1/);
  });
});

describe('latestBuild', () => {
  it('takes the newest live build, skipping background downloads', async () => {
    const wago = fakeWago({ builds: [{ version: '1.60.1.71542' }, { version: '1.60.1.71600', is_bgdl: true }, { version: '1.60.1.71427' }] });
    expect(await latestBuild(wago.fetch, 'wowf')).toBe('1.60.1.71542');
  });

  it('throws on an unexpected shape', async () => {
    const bad = (async () => Response.json({ wowf: [{ version: 'latest' }] })) as unknown as typeof fetch;
    await expect(latestBuild(bad, 'wowf')).rejects.toThrow(/unexpected shape/);
  });
});

describe('buildSnapshot', () => {
  const t = (rows: Partial<Tables>): Tables => ({
    SkillLineAbility: [], ItemEffect: [], ItemXItemEffect: [], SpellCategories: [], SpellCooldowns: [], SpellCastingRequirements: [],
    ItemSparse: [], SpellTotems: [], TotemCategory: [], SpellReagents: [], ...rows,
  });

  it('joins recipes with cooldowns, stations, tools, recipe items and no-vendor items', () => {
    const s = buildSnapshot('1.60.1.1', t({
      SkillLineAbility: [
        { ID: '9840', SkillLine: '171', Spell: '17187', TrivialSkillLineRankLow: '275', TrivialSkillLineRankHigh: '290' },
        { ID: '5', SkillLine: '999', Spell: '1', TrivialSkillLineRankLow: '0', TrivialSkillLineRankHigh: '0' }, // not a profession
      ],
      SpellCategories: [{ SpellID: '17187', Category: '310', DifficultyID: '0' }],
      SpellCooldowns: [{ SpellID: '17187', CategoryRecoveryTime: '169200000', RecoveryTime: '0', DifficultyID: '0' }],
      SpellCastingRequirements: [{ SpellID: '17187', RequiresSpellFocus: '0' }],
      // Philosopher's Stone category 21; a better stone (mask 3) serves too.
      TotemCategory: [{ ID: '21', TotemCategoryType: '2', TotemCategoryMask: '1' }, { ID: '22', TotemCategoryType: '2', TotemCategoryMask: '3' }],
      ItemSparse: [
        { ID: '9149', Flags_1: '0', TotemCategoryID: '21' },
        { ID: '13503', Flags_1: '0', TotemCategoryID: '22' },
        { ID: '5530', Flags_1: '4096', TotemCategoryID: '0' },
      ],
      SpellTotems: [{ SpellID: '17187', RequiredTotemCategoryID_0: '21', RequiredTotemCategoryID_1: '0', Totem_0: '0', Totem_1: '0' }],
      ItemEffect: [{ ID: '50', TriggerType: '6', SpellID: '17187' }, { ID: '51', TriggerType: '0', SpellID: '17187' }],
      ItemXItemEffect: [{ ItemEffectID: '50', ItemID: '12958' }, { ItemEffectID: '51', ItemID: '1' }],
    }));
    expect(s.recipes).toEqual({ '9840': [17187, 171, 275, 290, 169200, 310, 0, [[9149, 13503]]] });
    expect(s.recipeItems).toEqual({ '12958': 17187 });
    expect(s.noVendorValue).toEqual([5530]);
  });

  it('drops reagents listed at 0, as the game does', () => {
    const m = reagentsBySpell([{ SpellID: '1257407', Reagent_0: '4305', ReagentCount_0: '6', Reagent_1: '11082', ReagentCount_1: '0' }]);
    expect(m.get(1257407)).toEqual({ '4305': 6 });
  });
});

describe('reviewSnapshot', () => {
  const api: ApiRecipe[] = [
    { id: 9840, reagents: { '12359': 1, '12363': 1 } },
    { id: 2427, reagents: { '4364': 3, '2589': 1 } },
    { id: 4293, reagents: { '10938': 1 } },
    { id: 53851, reagents: { '2770': 1 } }, // Smelt Copper (Test): never in the client tables
  ];
  const reagents = new Map(Object.entries(API_REAGENTS).map(([spell, r]) => [Number(spell), Object.fromEntries(Object.entries(r).filter(([, n]) => n > 0).map(([k, n]) => [k, n]))]));

  it('passes a build whose reagents agree with the API', () => {
    expect(reviewSnapshot(BUNDLED, reagents, api, BUNDLED)).toMatchObject({ ok: true, missing: 1, reagentsMatch: 3, reagentsChecked: 3 });
  });

  it('holds back a build whose reagents disagree (not the build the API runs)', () => {
    const stale = new Map(reagents).set(17187, { '12359': 2, '12363': 1 });
    const r = reviewSnapshot(BUNDLED, stale, api, BUNDLED);
    expect(r.ok).toBe(false);
    expect(r.reasons[0]).toMatch(/agree with the API on 2 of 3/);
  });

  it('holds back a build missing recipes or recipe items', () => {
    const next = structuredClone(BUNDLED);
    delete next.recipes['2427'];
    next.recipeItems = {};
    const r = reviewSnapshot(next, reagents, api, BUNDLED);
    expect(r.reasons).toEqual([
      '2 API recipes are missing from it (the current snapshot misses 1)',
      expect.stringMatching(/recipe items, down from/),
    ]);
  });

  it('reports what changed', () => {
    const next = structuredClone(BUNDLED);
    next.build = '1.60.1.99999';
    next.recipes['9840']![3] = 300;
    next.noVendorValue = next.noVendorValue.slice(1);
    expect(diffSnapshots(BUNDLED, next)).toMatchObject({ to: '1.60.1.99999', recipeFieldsChanged: { gray: 1 }, noVendorValueChanged: 1, recipesAdded: 0 });
  });
});
