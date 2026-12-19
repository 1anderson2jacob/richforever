// Forever's client tables (DB2), as wago.tools extracts them from each game build (product `wowf`):
// what the Blizzard API lacks about recipes. Per profession recipe (SkillLineAbility.ID, which
// equals the API recipe id): [spellId, skillLine, yellow, gray, cooldownSeconds, cooldownCategory,
// station, tools].
// - station: the workstation the cast needs (SpellCastingRequirements.RequiresSpellFocus, a
//   SpellFocusObject id: 1 Anvil, 3 Forge, 4 Cooking Fire, 2249 Tanning Rack, ...), 0 when none.
// - tools: the tools the cast needs in your bags (SpellTotems), each as the item ids that serve,
//   the tool itself first. Forever names most by category (RequiredTotemCategoryID: Runed Silver
//   Rod, Blacksmith Hammer, ...); an item serves when its TotemCategory (ItemSparse.TotemCategoryID)
//   has the same type and every bit of the required one's mask, as the game checks: a Runed Golden
//   Rod serves as a Runed Silver Rod, a Gnomish Army Knife as a hammer, pick or knife. A few name
//   an item (Totem). 17 Dec 2026: Enchant Bracer - Lesser Stamina was planned with no Runed Silver Rod.
// `recipeItems` (item id -> the recipe spell it teaches): the item's effect with TriggerType 6
// (learn spell), via ItemXItemEffect. The API names the taught spell for only about 1 in 9 recipe
// items (3 Dec 2026), though it gives every one's skill level.
// `noVendorValue`: items a vendor won't buy (ItemSparse.Flags_1 has ITEM_FLAG2_NO_VENDOR_VALUE,
// 0x1000; the tooltip says "No sell price"). Their SellPrice, and the API's sell_price, are still
// set: 13 Dec 2026, a plan bought Blinding Powder to vendor at 1s 25c.
//
// Kept current automatically (18 Dec 2026, after a snapshot pinned to 1.60.1.71139 had gone stale
// across four builds: 222 recipes' reagent counts had changed and 30 failed the recipe refresh):
// the collector checks wago daily for a newer live build, builds a candidate snapshot, and
// reviews it against the API's recipes before using it. Reagents still come from the API; the
// client's SpellReagents only serve the review, as a check that the build is the one the API
// (and so the game) runs. A candidate that fails is held back with its reasons and the current
// snapshot stays. wowf-recipes.json, written by `pnpm --filter @fahp/collector snapshot:wago`,
// is the starting snapshot for a new database.

import { z } from 'zod';
import { getMeta, setMeta, type DB } from '../db/db';
import type { Logger } from '../log';
import bundled from './wowf-recipes.json' with { type: 'json' };

export const WAGO = 'https://wago.tools';
export const SKILL_LINES = [129, 164, 165, 171, 182, 185, 186, 197, 202, 333, 356, 393]; // the 12 professions

/** recipe id -> [spellId, skillLine, yellow, gray, cooldownSeconds, cooldownCategory, station, tools] */
export type SnapshotRow = [number, number, number, number, number, number, number, number[][]];

export interface ClientSnapshot {
  build: string;
  source: string;
  recipes: Record<string, SnapshotRow>;
  recipeItems: Record<string, number>;
  noVendorValue: number[];
}

const snapshotSchema = z.object({
  build: z.string().regex(/^\d+\.\d+\.\d+\.\d+$/),
  source: z.string(),
  recipes: z.record(z.string(), z.tuple([z.number(), z.number(), z.number(), z.number(), z.number(), z.number(), z.number(), z.array(z.array(z.number()))])),
  recipeItems: z.record(z.string(), z.number()),
  noVendorValue: z.array(z.number()),
});

// ---------------------------------------------------------------------------------------------
// Downloading and building a snapshot

type Row = Record<string, string>;

/**
 * CSV parser (quoted fields with "" escapes) keeping only `columns`: ItemSparse is 5 MB with
 * about a hundred columns, and the collector needs three of them. Throws if a column is missing.
 */
export function parseCsv(text: string, columns: string[], name = 'table'): Row[] {
  const out: Row[] = [];
  let header: string[] | null = null;
  let pick: [string, number][] = [];
  let row: string[] = [];
  let field = '';
  let quoted = false;
  const endRow = () => {
    row.push(field);
    field = '';
    if (row.length > 1 || row[0] !== '') {
      if (!header) {
        header = row;
        const missing = columns.filter((c) => !header!.includes(c));
        if (missing.length) throw new Error(`${name}: missing columns ${missing.join(', ')}`);
        pick = columns.map((c) => [c, header!.indexOf(c)]);
      } else {
        const r: Row = {};
        for (const [c, i] of pick) r[c] = row[i] ?? '';
        out.push(r);
      }
    }
    row = [];
  };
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
      endRow();
    } else field += ch;
  }
  if (field !== '' || row.length) endRow();
  if (!header) throw new Error(`${name}: empty`);
  return out;
}

/** The tables and columns a snapshot (and its review) reads. */
export const TABLES = {
  SkillLineAbility: ['ID', 'SkillLine', 'Spell', 'TrivialSkillLineRankLow', 'TrivialSkillLineRankHigh'],
  ItemEffect: ['ID', 'TriggerType', 'SpellID'],
  ItemXItemEffect: ['ItemEffectID', 'ItemID'],
  SpellCategories: ['SpellID', 'Category', 'DifficultyID'],
  SpellCooldowns: ['SpellID', 'CategoryRecoveryTime', 'RecoveryTime', 'DifficultyID'],
  SpellCastingRequirements: ['SpellID', 'RequiresSpellFocus'],
  ItemSparse: ['ID', 'Flags_1', 'TotemCategoryID'],
  SpellTotems: ['SpellID', 'RequiredTotemCategoryID_0', 'RequiredTotemCategoryID_1', 'Totem_0', 'Totem_1'],
  TotemCategory: ['ID', 'TotemCategoryType', 'TotemCategoryMask'],
  SpellReagents: ['SpellID', ...[0, 1, 2, 3, 4, 5, 6, 7].flatMap((i) => [`Reagent_${i}`, `ReagentCount_${i}`])],
} as const;
export type Tables = { -readonly [K in keyof typeof TABLES]: Row[] };

const MAX_TABLE_BYTES = 32 * 1024 * 1024;

async function getText(fetchFn: typeof fetch, url: string): Promise<string> {
  const res = await fetchFn(url, { headers: { 'User-Agent': 'fahp-collector' } });
  if (!res.ok) throw new Error(`${url}: HTTP ${res.status}`);
  const text = await res.text();
  if (text.length > MAX_TABLE_BYTES) throw new Error(`${url}: over ${MAX_TABLE_BYTES} bytes`);
  return text;
}

export async function downloadTables(fetchFn: typeof fetch, build: string): Promise<Tables> {
  const out: Partial<Tables> = {};
  // One at a time: the collector shares a small VM, and none of this is urgent.
  for (const [name, columns] of Object.entries(TABLES) as [keyof Tables, readonly string[]][]) {
    const text = await getText(fetchFn, `${WAGO}/db2/${name}/csv?build=${encodeURIComponent(build)}`);
    out[name] = parseCsv(text, [...columns], name);
    if (!out[name].length) throw new Error(`${name}: no rows`);
  }
  return out as Tables;
}

const buildsSchema = (product: string) =>
  z.looseObject({
    [product]: z.array(z.looseObject({ version: z.string().regex(/^\d+\.\d+\.\d+\.\d+$/), is_bgdl: z.boolean() })).min(1),
  });

const buildNumber = (v: string) => Number(v.split('.')[3]);

/**
 * The newest live build of `product` on wago. Test realms are other products (1.60.2 was listed
 * under one on 18 Dec 2026, while `wowf` held only 1.60.1 builds); background downloads, staged
 * ahead of a patch, are skipped.
 */
export async function latestBuild(fetchFn: typeof fetch, product: string): Promise<string> {
  const text = await getText(fetchFn, `${WAGO}/api/builds`);
  const parsed = buildsSchema(product).safeParse(JSON.parse(text));
  if (!parsed.success) throw new Error(`wago builds: unexpected shape for ${product}: ${parsed.error.issues[0]?.message}`);
  const live = (parsed.data[product] as { version: string; is_bgdl: boolean }[]).filter((b) => !b.is_bgdl);
  if (!live.length) throw new Error(`wago builds: no live ${product} build`);
  return live.map((b) => b.version).sort((a, b) => buildNumber(b) - buildNumber(a))[0]!;
}

const int = (s: string | undefined) => Number.parseInt(s ?? '0', 10) || 0;

export function buildSnapshot(build: string, t: Tables): ClientSnapshot {
  const categoryOf = new Map<number, number>();
  for (const r of t.SpellCategories) if (int(r.DifficultyID) === 0) categoryOf.set(int(r.SpellID), int(r.Category));
  const cooldownOf = new Map<number, number>();
  for (const r of t.SpellCooldowns) {
    if (int(r.DifficultyID) !== 0) continue;
    const ms = Math.max(int(r.CategoryRecoveryTime), int(r.RecoveryTime));
    if (ms > 0) cooldownOf.set(int(r.SpellID), Math.round(ms / 1000));
  }
  const stationOf = new Map<number, number>();
  for (const r of t.SpellCastingRequirements) if (int(r.RequiresSpellFocus) > 0) stationOf.set(int(r.SpellID), int(r.RequiresSpellFocus));

  // Tools: each category's type and mask (unsigned), the items carrying a category, and what each
  // spell needs.
  const categoryInfo = new Map<number, { type: number; mask: number }>();
  for (const c of t.TotemCategory) categoryInfo.set(int(c.ID), { type: int(c.TotemCategoryType), mask: int(c.TotemCategoryMask) >>> 0 });
  const toolItems: { item: number; category: number }[] = [];
  for (const r of t.ItemSparse) if (int(r.TotemCategoryID) > 0) toolItems.push({ item: int(r.ID), category: int(r.TotemCategoryID) });
  const bits = (n: number) => n.toString(2).replace(/0/g, '').length;
  /** The items that serve as tool category `required`: the exact category first, then the fewest extra bits. */
  const serving = (required: number): number[] => {
    const want = categoryInfo.get(required);
    if (!want) throw new Error(`TotemCategory ${required} missing`);
    const list = toolItems.filter(({ category }) => {
      const has = categoryInfo.get(category);
      return has !== undefined && has.type === want.type && ((has.mask & want.mask) >>> 0) === want.mask;
    });
    const rank = (x: { item: number; category: number }) => (x.category === required ? -1 : bits(categoryInfo.get(x.category)!.mask));
    return list.sort((a, b) => rank(a) - rank(b) || a.item - b.item).map((x) => x.item);
  };
  const totemsOf = new Map<number, Row>();
  for (const r of t.SpellTotems) totemsOf.set(int(r.SpellID), r);
  /** What recipe spell `spell` needs (non-recipe spells name categories no item carries). */
  const toolsOf = (spell: number): number[][] => {
    const r = totemsOf.get(spell);
    const needs: number[][] = [];
    if (!r) return needs;
    for (const c of [int(r.RequiredTotemCategoryID_0), int(r.RequiredTotemCategoryID_1)]) {
      if (c > 0) {
        const items = serving(c);
        if (items.length === 0) throw new Error(`no item serves as TotemCategory ${c} (recipe spell ${spell})`);
        needs.push(items);
      }
    }
    for (const x of [int(r.Totem_0), int(r.Totem_1)]) if (x > 0) needs.push([x]);
    return needs;
  };

  const wanted = new Set(SKILL_LINES);
  const recipes: Record<string, SnapshotRow> = {};
  for (const r of [...t.SkillLineAbility].sort((a, b) => int(a.ID) - int(b.ID))) {
    const skillLine = int(r.SkillLine);
    if (!wanted.has(skillLine)) continue;
    const spell = int(r.Spell);
    const cooldown = cooldownOf.get(spell) ?? 0;
    recipes[String(int(r.ID))] = [
      spell,
      skillLine,
      int(r.TrivialSkillLineRankLow),
      int(r.TrivialSkillLineRankHigh),
      cooldown,
      cooldown > 0 ? (categoryOf.get(spell) ?? 0) : 0,
      stationOf.get(spell) ?? 0,
      toolsOf(spell),
    ];
  }

  const LEARN_SPELL = 6; // ItemEffect.TriggerType: using the item teaches SpellID
  const recipeSpells = new Set(Object.values(recipes).map((r) => r[0]));
  const learns = new Map<number, number>();
  for (const e of t.ItemEffect) {
    if (int(e.TriggerType) === LEARN_SPELL && recipeSpells.has(int(e.SpellID))) learns.set(int(e.ID), int(e.SpellID));
  }
  const recipeItems: Record<string, number> = {};
  for (const x of [...t.ItemXItemEffect].sort((a, b) => int(a.ItemID) - int(b.ItemID))) {
    const spell = learns.get(int(x.ItemEffectID));
    if (spell) recipeItems[String(int(x.ItemID))] = spell;
  }

  const NO_VENDOR_VALUE = 0x1000; // ItemSparse.Flags_1 (ITEM_FLAG2_NO_VENDOR_VALUE)
  const noVendorValue = t.ItemSparse
    .filter((r) => (int(r.Flags_1) & NO_VENDOR_VALUE) !== 0)
    .map((r) => int(r.ID))
    .sort((a, b) => a - b);

  return { build, source: 'wago.tools db2 (product wowf)', recipes, recipeItems, noVendorValue };
}

/** Spell id -> reagents with a count above 0 (the game hides a 0), summed per item. */
export function reagentsBySpell(rows: Row[]): Map<number, Record<string, number>> {
  const out = new Map<number, Record<string, number>>();
  for (const r of rows) {
    const m: Record<string, number> = {};
    for (let i = 0; i < 8; i++) {
      const item = int(r[`Reagent_${i}`]);
      const n = int(r[`ReagentCount_${i}`]);
      if (item > 0 && n > 0) m[String(item)] = (m[String(item)] ?? 0) + n;
    }
    out.set(int(r.SpellID), m);
  }
  return out;
}

// ---------------------------------------------------------------------------------------------
// Review

// Thresholds. 18 Dec 2026: the API's reagents matched build 1.60.1.71542 (live) on 2,493 of 2,494
// joined recipes and the stale 71139 on 2,272; every API recipe but "Smelt Copper (Test)" joined.
const MIN_REAGENT_MATCH = 0.99;
const MIN_KEPT_SHARE = 0.95;

export interface ApiRecipe {
  id: number;
  reagents: Record<string, number>;
}

export interface Review {
  ok: boolean;
  reasons: string[];
  /** API recipes the candidate has no row for. */
  missing: number;
  /** API recipes whose reagents the candidate's SpellReagents agree with, of those checked. */
  reagentsMatch: number;
  reagentsChecked: number;
}

const sameReagents = (a: Record<string, number>, b: Record<string, number>) => {
  const ka = Object.keys(a);
  return ka.length === Object.keys(b).length && ka.every((k) => a[k] === b[k]);
};

/**
 * Whether `next` (with its SpellReagents) is the build the API runs, and no less complete than
 * `current`: it must cover the API's recipes as well as `current` does (one test recipe never
 * joins), agree with the API's reagents on 99% of them, and keep 95% of `current`'s recipes and
 * recipe items.
 */
export function reviewSnapshot(next: ClientSnapshot, reagents: Map<number, Record<string, number>>, api: ApiRecipe[], current: ClientSnapshot): Review {
  const reasons: string[] = [];
  const missingIn = (s: ClientSnapshot) => api.filter((r) => !s.recipes[String(r.id)]).length;
  const missing = missingIn(next);
  const allowed = Math.max(1, missingIn(current));
  if (missing > allowed) reasons.push(`${missing} API recipes are missing from it (the current snapshot misses ${missingIn(current)})`);

  let reagentsMatch = 0;
  let reagentsChecked = 0;
  for (const r of api) {
    const row = next.recipes[String(r.id)];
    if (!row) continue;
    reagentsChecked++;
    if (sameReagents(r.reagents, reagents.get(row[0]) ?? {})) reagentsMatch++;
  }
  if (reagentsChecked === 0 || reagentsMatch < MIN_REAGENT_MATCH * reagentsChecked) {
    reasons.push(`its reagents agree with the API on ${reagentsMatch} of ${reagentsChecked} recipes (needs ${MIN_REAGENT_MATCH * 100}%)`);
  }

  const count = (o: object) => Object.keys(o).length;
  if (count(next.recipes) < MIN_KEPT_SHARE * count(current.recipes)) {
    reasons.push(`${count(next.recipes)} recipes, down from ${count(current.recipes)}`);
  }
  if (count(next.recipeItems) < MIN_KEPT_SHARE * count(current.recipeItems)) {
    reasons.push(`${count(next.recipeItems)} recipe items, down from ${count(current.recipeItems)}`);
  }
  return { ok: reasons.length === 0, reasons, missing, reagentsMatch, reagentsChecked };
}

/** What changed between two snapshots, for the log and the snapshot script. */
export function diffSnapshots(a: ClientSnapshot, b: ClientSnapshot) {
  const fields = ['spell', 'skillLine', 'yellow', 'gray', 'cooldown', 'cdCategory', 'station', 'tools'] as const;
  const changed: Record<string, number> = {};
  let added = 0;
  let removed = 0;
  for (const [id, row] of Object.entries(b.recipes)) {
    const old = a.recipes[id];
    if (!old) {
      added++;
      continue;
    }
    fields.forEach((f, i) => {
      if (JSON.stringify(old[i]) !== JSON.stringify(row[i])) changed[f] = (changed[f] ?? 0) + 1;
    });
  }
  for (const id of Object.keys(a.recipes)) if (!b.recipes[id]) removed++;
  let recipeItemsChanged = 0;
  for (const k of new Set([...Object.keys(a.recipeItems), ...Object.keys(b.recipeItems)])) {
    if (a.recipeItems[k] !== b.recipeItems[k]) recipeItemsChanged++;
  }
  const av = new Set(a.noVendorValue);
  const bv = new Set(b.noVendorValue);
  const noVendorValueChanged = [...bv].filter((x) => !av.has(x)).length + [...av].filter((x) => !bv.has(x)).length;
  return { from: a.build, to: b.build, recipesAdded: added, recipesRemoved: removed, recipeFieldsChanged: changed, recipeItemsChanged, noVendorValueChanged };
}

// ---------------------------------------------------------------------------------------------
// The snapshot in use

const BUNDLED = snapshotSchema.parse(bundled) as ClientSnapshot;
const cache = new WeakMap<DB, ClientSnapshot>();

/**
 * The snapshot in use: the newest of the one adopted into this database and the bundled file (a
 * collector release may ship a newer one).
 */
export function clientSnapshot(db: DB): ClientSnapshot {
  const hit = cache.get(db);
  if (hit) return hit;
  let s = BUNDLED;
  const raw = getMeta(db, 'client_snapshot');
  if (raw) {
    const stored = snapshotSchema.safeParse(JSON.parse(raw));
    if (stored.success && buildNumber(stored.data.build) > buildNumber(s.build)) s = stored.data as ClientSnapshot;
  }
  cache.set(db, s);
  return s;
}

const noVendorCache = new WeakMap<ClientSnapshot, ReadonlySet<number>>();
/** Items a vendor won't buy, per the snapshot in use. */
export function noVendorValue(db: DB): ReadonlySet<number> {
  const s = clientSnapshot(db);
  let set = noVendorCache.get(s);
  if (!set) noVendorCache.set(s, (set = new Set(s.noVendorValue)));
  return set;
}

export function adoptSnapshot(db: DB, s: ClientSnapshot, now: number): void {
  setMeta(db, 'client_snapshot', JSON.stringify(s));
  setMeta(db, 'client_snapshot_at', String(now));
  setMeta(db, 'client_snapshot_held', '');
  cache.set(db, s);
}

export interface ClientTablesStatus {
  build: string;
  /** A newer build held back by the review, with its reasons. */
  held: { build: string; reasons: string[] } | null;
}

export function clientTablesStatus(db: DB): ClientTablesStatus {
  const raw = getMeta(db, 'client_snapshot_held');
  return { build: clientSnapshot(db).build, held: raw ? (JSON.parse(raw) as ClientTablesStatus['held']) : null };
}

function apiRecipes(db: DB): ApiRecipe[] {
  const rows = db.prepare('SELECT id, reagents FROM recipe').all() as { id: number; reagents: string }[];
  return rows.map((r) => ({ id: r.id, reagents: JSON.parse(r.reagents) as Record<string, number> }));
}

export type RefreshResult = 'current' | 'adopted' | 'held' | 'waiting';

/**
 * Adopt the newest live build's tables if they pass the review. 'waiting' means there are no API
 * recipes to review against yet; 'held' means the review failed (the reasons are logged and kept
 * for the status). Download or shape failures throw, keeping the current snapshot.
 */
export async function refreshClientTables(db: DB, fetchFn: typeof fetch, product: string, now: number, log: Logger): Promise<RefreshResult> {
  const current = clientSnapshot(db);
  const build = await latestBuild(fetchFn, product);
  if (buildNumber(build) <= buildNumber(current.build)) return 'current';
  const api = apiRecipes(db);
  if (!api.length) return 'waiting';

  const tables = await downloadTables(fetchFn, build);
  const next = buildSnapshot(build, tables);
  const review = reviewSnapshot(next, reagentsBySpell(tables.SpellReagents), api, current);
  if (!review.ok) {
    setMeta(db, 'client_snapshot_held', JSON.stringify({ build, reasons: review.reasons }));
    log.warn('client tables held back', { current: current.build, build, reasons: review.reasons });
    return 'held';
  }
  adoptSnapshot(db, next, now);
  log.info('client tables updated', { ...diffSnapshots(current, next), reagentsMatch: `${review.reagentsMatch}/${review.reagentsChecked}` });
  return 'adopted';
}
