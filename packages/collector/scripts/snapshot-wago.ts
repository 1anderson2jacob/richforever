// Snapshots the Forever client tables (DB2) the collector needs for recipes into
// src/static/wowf-recipes.json, from wago.tools (product `wowf`), pinned to one build so the
// collector never depends on wago.tools at runtime. Re-run after a game patch with a new BUILD:
//   pnpm --filter @fahp/collector snapshot:wago
//
// Per profession recipe (SkillLineAbility.ID, which equals the Blizzard API recipe id):
//   [spellId, skillLine, yellow, gray, cooldownSeconds, cooldownCategory, station]
// station: the workstation the cast needs (SpellCastingRequirements.RequiresSpellFocus, a
// SpellFocusObject id: 1 Anvil, 3 Forge, 4 Cooking Fire, 2249 Tanning Rack, ...), 0 when none.
// Per recipe item (`recipeItems`, item id -> the recipe spell it teaches): the item's effect with
// TriggerType 6 (learn spell), via ItemXItemEffect. The Blizzard API names the taught spell for
// only about 1 in 9 recipe items (3 Dec 2026), though it gives every one's skill level.
// `noVendorValue`: items a vendor won't buy (ItemSparse.Flags_1 has ITEM_FLAG2_NO_VENDOR_VALUE,
// 0x1000; the tooltip says "No sell price"). Their SellPrice, and Blizzard's API sell_price, are
// still set: 13 Dec 2026, a plan bought Blinding Powder to vendor at 1s 25c; enchanting dusts,
// essences and shards are the same.

import { writeFileSync } from 'node:fs';
import { dirname, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const BUILD = '1.60.1.71139'; // Forever, 25 Nov 2026
const SKILL_LINES = [129, 164, 165, 171, 182, 185, 186, 197, 202, 333, 356, 393]; // the 12 professions

const out = resolve(dirname(fileURLToPath(import.meta.url)), '../src/static/wowf-recipes.json');

/** Minimal CSV parser (quoted fields with "" escapes), returning rows as name -> value. */
function parseCsv(text: string): Record<string, string>[] {
  const rows: string[][] = [];
  let row: string[] = [];
  let field = '';
  let quoted = false;
  for (let i = 0; i < text.length; i++) {
    const ch = text[i]!;
    if (quoted) {
      if (ch === '"' && text[i + 1] === '"') {
        field += '"';
        i++;
      } else if (ch === '"') quoted = false;
      else field += ch;
    } else if (ch === '"') quoted = true;
    else if (ch === ',') {
      row.push(field);
      field = '';
    } else if (ch === '\n' || ch === '\r') {
      if (ch === '\r' && text[i + 1] === '\n') i++;
      row.push(field);
      if (row.length > 1 || row[0] !== '') rows.push(row);
      row = [];
      field = '';
    } else field += ch;
  }
  if (field !== '' || row.length) rows.push([...row, field]);
  const [header, ...body] = rows;
  if (!header) return [];
  return body.map((r) => Object.fromEntries(header.map((h, i) => [h, r[i] ?? ''])));
}

async function table(name: string, columns: string[]): Promise<Record<string, string>[]> {
  const res = await fetch(`https://wago.tools/db2/${name}/csv?build=${BUILD}`);
  if (!res.ok) throw new Error(`${name}: HTTP ${res.status}`);
  const rows = parseCsv(await res.text());
  const missing = columns.filter((c) => !(c in (rows[0] ?? {})));
  if (missing.length) throw new Error(`${name}: missing columns ${missing.join(', ')}`);
  return rows;
}

const int = (s: string | undefined) => Number.parseInt(s ?? '0', 10) || 0;

const abilities = await table('SkillLineAbility', ['ID', 'SkillLine', 'Spell', 'TrivialSkillLineRankLow', 'TrivialSkillLineRankHigh']);
const itemEffects = await table('ItemEffect', ['ID', 'TriggerType', 'SpellID']);
const itemXEffects = await table('ItemXItemEffect', ['ItemEffectID', 'ItemID']);
const categories = await table('SpellCategories', ['SpellID', 'Category', 'DifficultyID']);
const cooldowns = await table('SpellCooldowns', ['SpellID', 'CategoryRecoveryTime', 'RecoveryTime', 'DifficultyID']);
const requirements = await table('SpellCastingRequirements', ['SpellID', 'RequiresSpellFocus']);
const itemSparse = await table('ItemSparse', ['ID', 'Flags_1']);

const categoryOf = new Map<number, number>();
for (const r of categories) if (int(r.DifficultyID) === 0) categoryOf.set(int(r.SpellID), int(r.Category));
const cooldownOf = new Map<number, number>();
for (const r of cooldowns) {
  if (int(r.DifficultyID) !== 0) continue;
  const ms = Math.max(int(r.CategoryRecoveryTime), int(r.RecoveryTime));
  if (ms > 0) cooldownOf.set(int(r.SpellID), Math.round(ms / 1000));
}

const stationOf = new Map<number, number>();
for (const r of requirements) if (int(r.RequiresSpellFocus) > 0) stationOf.set(int(r.SpellID), int(r.RequiresSpellFocus));

const wanted = new Set(SKILL_LINES);
const recipes: Record<string, [number, number, number, number, number, number, number]> = {};
for (const r of abilities.sort((a, b) => int(a.ID) - int(b.ID))) {
  const skillLine = int(r.SkillLine);
  if (!wanted.has(skillLine)) continue;
  const spell = int(r.Spell);
  const cooldown = cooldownOf.get(spell) ?? 0;
  recipes[r.ID!] = [
    spell,
    skillLine,
    int(r.TrivialSkillLineRankLow),
    int(r.TrivialSkillLineRankHigh),
    cooldown,
    cooldown > 0 ? (categoryOf.get(spell) ?? 0) : 0,
    stationOf.get(spell) ?? 0,
  ];
}

const LEARN_SPELL = 6; // ItemEffect.TriggerType: using the item teaches SpellID
const recipeSpells = new Set(Object.values(recipes).map((r) => r[0]));
const learns = new Map<number, number>();
for (const e of itemEffects) {
  if (int(e.TriggerType) === LEARN_SPELL && recipeSpells.has(int(e.SpellID))) learns.set(int(e.ID), int(e.SpellID));
}
const recipeItems: Record<string, number> = {};
for (const x of itemXEffects.sort((a, b) => int(a.ItemID) - int(b.ItemID))) {
  const spell = learns.get(int(x.ItemEffectID));
  if (spell) recipeItems[x.ItemID!] = spell;
}

const NO_VENDOR_VALUE = 0x1000; // ItemSparse.Flags_1 (ITEM_FLAG2_NO_VENDOR_VALUE)
const noVendorValue = itemSparse
  .filter((r) => (int(r.Flags_1) & NO_VENDOR_VALUE) !== 0)
  .map((r) => int(r.ID))
  .sort((a, b) => a - b);

writeFileSync(
  out,
  JSON.stringify({ build: BUILD, source: 'wago.tools db2 (product wowf)', recipes, recipeItems, noVendorValue }, null, 0) + '\n',
);
console.log(
  `wrote ${Object.keys(recipes).length} recipes, ${Object.keys(recipeItems).length} recipe items and ${noVendorValue.length} no-vendor-value items to ${out}`,
);
