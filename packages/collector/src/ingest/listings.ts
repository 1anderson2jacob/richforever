// Normalizes raw auctions into compact listings with a per-unit price and an item key.

import { TIME_LEFT, commodityAuctionSchema, itemAuctionSchema, type TimeLeftName } from '../blizzard/schemas';

export type Feed = 'items' | 'commodities';
export const FEEDS: Feed[] = ['items', 'commodities'];

/** Index into TIME_LEFT: 0 SHORT (<30m), 1 MEDIUM (30m-2h), 2 LONG (2-12h), 3 VERY_LONG (12-48h). */
export type TimeLeft = 0 | 1 | 2 | 3;

/** Lower bound of remaining time, in seconds, for each time-left bucket. */
export const TIME_LEFT_MIN_SECONDS: Record<TimeLeft, number> = { 0: 0, 1: 30 * 60, 2: 2 * 3600, 3: 12 * 3600 };

export interface Listing {
  /** Auction id. */
  id: number;
  /** Item key: "id" or "id:variant" when bonus lists / pet species change the item. */
  key: string;
  qty: number;
  /** Copper per unit at buyout; 0 when the auction is bid-only. */
  unit: number;
  tl: TimeLeft;
}

export function timeLeftIndex(name: TimeLeftName): TimeLeft {
  return TIME_LEFT.indexOf(name) as TimeLeft;
}

export function itemKeyOf(item: { id: number; bonus_lists?: number[] | undefined; pet_species_id?: number | undefined }): string {
  if (item.pet_species_id) return `${item.id}:p${item.pet_species_id}`;
  if (item.bonus_lists?.length) return `${item.id}:${[...item.bonus_lists].sort((a, b) => a - b).join('.')}`;
  return String(item.id);
}

export interface Normalizer {
  /** Validate one raw auction and append it to `listings`; failures are counted in `invalid`. */
  add(raw: unknown): void;
  listings: Listing[];
  invalid: number;
  firstIssue: string | null;
  /** Union of keys seen on `item` objects, logged on first run to spot value-changing fields. */
  itemFields: Set<string>;
}

export function createNormalizer(feed: Feed): Normalizer {
  const n: Normalizer = {
    listings: [],
    invalid: 0,
    firstIssue: null,
    itemFields: new Set(),
    add(raw) {
      if (feed === 'commodities') {
        const r = commodityAuctionSchema.safeParse(raw);
        if (!r.success) return fail(r.error.issues[0]);
        const a = r.data;
        n.listings.push({ id: a.id, key: String(a.item.id), qty: a.quantity, unit: a.unit_price, tl: timeLeftIndex(a.time_left) });
        return;
      }
      const r = itemAuctionSchema.safeParse(raw);
      if (!r.success) return fail(r.error.issues[0]);
      const a = r.data;
      if (n.itemFields.size < 64) for (const k of Object.keys(a.item)) n.itemFields.add(k);
      // Items normally carry a total `buyout`; a few may come with `unit_price` like commodities.
      const unit = a.unit_price ?? (a.buyout ? Math.round(a.buyout / a.quantity) : 0);
      n.listings.push({ id: a.id, key: itemKeyOf(a.item), qty: a.quantity, unit, tl: timeLeftIndex(a.time_left) });
    },
  };
  function fail(issue: { path: PropertyKey[]; message: string } | undefined) {
    n.invalid++;
    if (!n.firstIssue && issue) n.firstIssue = `${issue.path.map(String).join('.')}: ${issue.message}`;
  }
  return n;
}
