// Data-file format version. Bump MAJOR when an older addon would misread the file (it then shows
// "update the addon"); bump MINOR for additive changes old addons can ignore.
export const FORMAT_VERSION = 1;
export const FORMAT_MINOR = 0;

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
 */
export const ITEM_FIELDS = ['mv', 'min', 'qty', 'soldPerDay', 'sellThru', 'trendPct', 'vol', 'conf'] as const;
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
