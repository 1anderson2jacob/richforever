// Builds the data file from the database and writes it (Lua for the addon, JSON for the future
// dashboard) atomically.

import { createHash } from 'node:crypto';
import { mkdirSync, renameSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import {
  DAY,
  DEFAULT_AH_CUT,
  FORMAT_MINOR,
  FORMAT_VERSION,
  ITEM_FIELDS,
  RECIPE_FIELDS,
  VENDOR_ITEMS,
  dataFileSchema,
  houseKey,
  parseHouseKey,
  writeDataFileLua,
  type DataFile,
  type HouseKey,
  type StaticItem,
} from '@fahp/shared';
import type { House } from '../blizzard/houses';
import type { Region } from '../blizzard/client';
import type { DB } from '../db/db';
import { deriveHouse } from '../metrics/derive';
import { noVendorValue } from '../static/client-tables';
import { publishedRecipeItems } from '../static/recipe-items';
import { publishedRecipeSources, sourcesCredit } from '../static/recipe-sources';
import { publishedRecipes } from '../static/recipes';

export const LUA_FILE = 'ForeverAHData.lua';
export const JSON_FILE = 'data.json';

/** The configured houses plus the Blackwater house of each of their rulesets. Empty = all mapped. */
export function selectPublishHouses(all: House[], wanted: HouseKey[]): House[] {
  const mapped = all.filter((h) => h.key);
  if (!wanted.length) return mapped;
  // Only houses the map has bring their Blackwater house along.
  const found = wanted.filter((w) => mapped.some((h) => h.key === w));
  return found.length ? mapped.filter((h) => isPublished(h.key!, found)) : [];
}

/** Whether a house key is one of the configured houses, or the Blackwater house of one's ruleset. */
export function isPublished(key: string, wanted: HouseKey[]): boolean {
  if (!wanted.length) return true;
  return wanted.some((w) => w === key || houseKey(parseHouseKey(w)!.ruleset, 'blackwater') === key);
}

export interface BuildOptions {
  region: Region;
  now: number;
  soldDiscount: number;
}

export function buildDataFile(db: DB, houses: House[], opts: BuildOptions): DataFile {
  const first = db.prepare('SELECT MIN(last_modified) AS t FROM snapshot').get() as { t: number | null };
  const historyDays = first.t ? Math.max(0, Math.floor((opts.now - first.t) / DAY)) : 0;

  const out: DataFile = {
    version: FORMAT_VERSION,
    minor: FORMAT_MINOR,
    generatedAt: opts.now,
    region: opts.region,
    historyDays,
    itemFields: [...ITEM_FIELDS],
    recipeFields: [...RECIPE_FIELDS],
    houses: {},
    static: {},
    // All profession recipes, whether or not their items trade: crafting plans need reagents
    // and outputs that may be soulbound.
    recipes: publishedRecipes(db),
    recipeItems: {},
  };
  // Recipe items that teach a published recipe (minor 2): what a character could buy and learn.
  out.recipeItems = publishedRecipeItems(db, out.recipes);
  // Where each published recipe is learned (minor 4), from AKForeverRecipes, with its notice.
  const sources = publishedRecipeSources(db, new Set(Object.keys(out.recipes).map(Number)));
  if (Object.keys(sources).length) {
    out.recipeSources = sources;
    const credit = sourcesCredit(db);
    if (credit) out.credits = [credit];
  }

  const itemIds = new Set<number>();
  for (const h of houses) {
    if (!h.key || !h.ruleset) continue;
    const m = deriveHouse(db, h.id, { now: opts.now, soldDiscount: opts.soldDiscount });
    if (!m) continue;
    out.houses[h.key] = {
      id: h.id,
      ruleset: h.ruleset,
      faction: h.faction,
      cut: DEFAULT_AH_CUT[h.faction],
      snapshotAt: m.snapshotAt,
      items: m.items,
      hourly: m.hourly,
    };
    for (const k of Object.keys(m.items)) itemIds.add(Number.parseInt(k, 10));
  }

  // Items a vendor won't buy ("No sell price" in game) per the client tables: Blizzard's API still
  // gives them a sell_price (Blinding Powder 1s 25c, enchanting dusts and shards 1c).
  const noVendor = noVendorValue(db);
  const rows = db.prepare('SELECT item_id, vendor_sell, vendor_buy, stackable FROM static_item WHERE unknown = 0').all() as {
    item_id: number; vendor_sell: number; vendor_buy: number; stackable: number;
  }[];
  for (const r of rows.sort((a, b) => a.item_id - b.item_id)) {
    if (!itemIds.has(r.item_id)) continue;
    const s: StaticItem = {
      vendorSell: noVendor.has(r.item_id) ? 0 : r.vendor_sell,
      vendorBuy: VENDOR_ITEMS.has(r.item_id) ? r.vendor_buy : 0,
      stackable: r.stackable === 1,
    };
    out.static[String(r.item_id)] = s;
  }

  // Validate our own output: a bug here must never reach the addon.
  return dataFileSchema.parse(out);
}

export interface WrittenFile {
  path: string;
  bytes: number;
  etag: string;
}

function writeAtomic(path: string, content: string): WrittenFile {
  const tmp = `${path}.tmp-${process.pid}`;
  writeFileSync(tmp, content);
  renameSync(tmp, path);
  const etag = `"${createHash('sha256').update(content).digest('hex').slice(0, 32)}"`;
  return { path, bytes: Buffer.byteLength(content), etag };
}

export function writeOutputs(dir: string, data: DataFile): { lua: WrittenFile; json: WrittenFile } {
  mkdirSync(dir, { recursive: true });
  return {
    lua: writeAtomic(join(dir, LUA_FILE), writeDataFileLua(data)),
    json: writeAtomic(join(dir, JSON_FILE), JSON.stringify(data)),
  };
}
