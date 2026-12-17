// Data-file format version. Bump MAJOR when an older addon would misread the file (it then shows
// "update the addon"); bump MINOR for additive changes old addons can ignore.
export const FORMAT_VERSION = 1;
export const FORMAT_MINOR = 5;
// Minor history: 1 = item fields p10/p25/mvMed, recipe fields after reagents, `recipeFields` header.
// 2 = `recipeItems` (recipe item id -> [spellId, skill level]).
// 3 = recipe field `station` (the workstation a recipe needs).
// 4 = `recipeSources` (where each recipe is learned, from AKForeverRecipes) and `credits`.
// 5 = recipe field `tools` (the tools a recipe needs in your bags: Runed Silver Rod, Blacksmith Hammer, ...).

/**
 * Positions of the per-item array in `houses[key].items[itemKey]`. Arrays instead of named
 * fields roughly halve the file. The file carries this list as `itemFields` so the addon reads
 * positions by name and a reorder can never be silently misread.
 *
 * - mv          market value, copper per unit
 * - min         lowest buyout in the latest snapshot, copper per unit
 * - qty         units listed in the latest snapshot
 * - soldPerDay  estimated units sold per day (14-day average, already discounted)
 * - sellThru    share of auctions leaving the AH that sold, 0..1
 * - trendPct    3-day vs 14-day market value change, percent
 * - vol         coefficient of variation of daily market value over 14 days
 * - conf        confidence in soldPerDay/sellThru, 0..1
 * - p10, p25    quantity-weighted 10th/25th percentile buyout in the latest snapshot, copper per
 *               unit (minor 1): with `min` they describe how much is listed cheaply
 * - mvMed       median of the hourly market value over the last 3 days (minor 1); the planner
 *               prices sales at the lower of mv and mvMed, so a sold-out market whose only
 *               listing is overpriced can't fake a high price
 */
export const ITEM_FIELDS = ['mv', 'min', 'qty', 'soldPerDay', 'sellThru', 'trendPct', 'vol', 'conf', 'p10', 'p25', 'mvMed'] as const;
export type ItemField = (typeof ITEM_FIELDS)[number];

export type ItemRow = [
  mv: number,
  min: number,
  qty: number,
  soldPerDay: number,
  sellThru: number,
  trendPct: number,
  vol: number,
  conf: number,
  p10: number,
  p25: number,
  mvMed: number,
];

export function itemRow(fields: Record<ItemField, number>): ItemRow {
  return ITEM_FIELDS.map((f) => fields[f]) as ItemRow;
}

export function readItemRow(row: ItemRow): Record<ItemField, number> {
  const out = {} as Record<ItemField, number>;
  ITEM_FIELDS.forEach((f, i) => {
    out[f] = row[i] as number;
  });
  return out;
}

/** Days of history before trend and sale-rate numbers are trusted (addon shows "learning"). */
export const LEARNING_DAYS = 3;

/**
 * Positions of `recipes[spellId]`, carried in the file as `recipeFields`. The first three are the
 * minor-0 layout; the rest were appended in minor 1.
 *
 * - item       crafted item id; 0 when the recipe makes no item (most enchants)
 * - qty        units crafted per cast; the mean when the API gives a min/max range
 * - reagents   { [itemId]: quantity }
 * - skillLine  profession skill line id (171 Alchemy, 164 Blacksmithing, ...)
 * - yellow     skill at which the recipe turns yellow (DB2 TrivialSkillLineRankLow)
 * - gray       skill at which it turns gray (TrivialSkillLineRankHigh); green is the midpoint
 * - cooldown   seconds, 0 when none
 * - cdCategory shared cooldown category, 0 when none (310 = alchemy transmutes)
 * - station    workstation the cast needs (minor 3): a SpellFocusObject id (1 Anvil, 3 Forge,
 *              4 Cooking Fire, 2249 Tanning Rack, ...), 0 when none
 * - tools      tools the cast needs in your bags (minor 5), one list per tool: the item ids that
 *              serve as it, the tool itself first (a Runed Golden Rod serves as a Runed Silver
 *              Rod); empty when none
 */
export const RECIPE_FIELDS = ['item', 'qty', 'reagents', 'skillLine', 'yellow', 'gray', 'cooldown', 'cdCategory', 'station', 'tools'] as const;
