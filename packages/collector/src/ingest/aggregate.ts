// Per-item price statistics for one snapshot.

import type { Listing } from './listings';

export interface ItemStats {
  key: string;
  /** Lowest per-unit buyout; null when nothing has a buyout. */
  minBuyout: number | null;
  p10: number | null;
  p25: number | null;
  median: number | null;
  /** Weighted median of the cheapest 15-30% of supply (see marketValue). */
  mv: number | null;
  /** Units with a buyout. */
  qty: number;
  /** All listings, including bid-only. */
  listings: number;
}

interface PricePoint {
  unit: number;
  qty: number;
}

/** Quantity-weighted quantile over points sorted by unit price. */
export function weightedQuantile(sorted: PricePoint[], q: number): number | null {
  if (!sorted.length) return null;
  const total = sorted.reduce((s, p) => s + p.qty, 0);
  const target = q * total;
  let cum = 0;
  for (const p of sorted) {
    cum += p.qty;
    if (cum >= target) return p.unit;
  }
  return sorted[sorted.length - 1]!.unit;
}

/**
 * Market value: always take the cheapest 15% of supply, keep extending toward 30% while the
 * next price is no more than 20% above the previous one (stops at a price wall), then take the
 * quantity-weighted median of that set. Cheap enough to be "what it really sells for", robust
 * to a single troll listing at either end.
 */
export function marketValue(sorted: PricePoint[]): number | null {
  if (!sorted.length) return null;
  const total = sorted.reduce((s, p) => s + p.qty, 0);
  const taken: PricePoint[] = [];
  let cum = 0;
  for (const p of sorted) {
    if (taken.length) {
      const prev = taken[taken.length - 1]!;
      if (cum >= 0.3 * total) break;
      if (cum >= 0.15 * total && p.unit > prev.unit * 1.2) break;
    }
    taken.push(p);
    cum += p.qty;
  }
  return weightedQuantile(taken, 0.5);
}

export function aggregate(listings: Listing[]): Map<string, ItemStats> {
  const groups = new Map<string, Listing[]>();
  for (const l of listings) {
    let g = groups.get(l.key);
    if (!g) groups.set(l.key, (g = []));
    g.push(l);
  }
  const out = new Map<string, ItemStats>();
  for (const [key, g] of groups) {
    const priced = g.filter((l) => l.unit > 0).map((l) => ({ unit: l.unit, qty: l.qty }));
    priced.sort((a, b) => a.unit - b.unit);
    out.set(key, {
      key,
      minBuyout: priced[0]?.unit ?? null,
      p10: weightedQuantile(priced, 0.1),
      p25: weightedQuantile(priced, 0.25),
      median: weightedQuantile(priced, 0.5),
      mv: marketValue(priced),
      qty: priced.reduce((s, p) => s + p.qty, 0),
      listings: g.length,
    });
  }
  return out;
}
