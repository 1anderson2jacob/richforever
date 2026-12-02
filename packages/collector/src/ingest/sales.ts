// Sale-rate inference by diffing consecutive snapshots of one feed.
//
// An auction that disappears while it provably still had time left cannot have expired, so it
// was bought (or cancelled; that is why the published number is discounted). A stack whose
// quantity shrank was partly bought. Auctions that vanish when they might have expired are
// counted as "ambiguous": mostly expiries, they feed the sell-through denominator.
//
// "Provably had time left" uses two lower bounds and takes the larger:
//   1. the time-left bucket at the previous snapshot (LONG means >= 2h left), and
//   2. survival: the bucket when we first saw the auction, minus time elapsed since then.

import { gunzipSync, gzipSync } from 'node:zlib';
import { TIME_LEFT_MIN_SECONDS, type Listing, type TimeLeft } from './listings';

export interface TrackedListing {
  id: number;
  key: string;
  qty: number;
  tl: TimeLeft;
  /** Unix seconds of the snapshot where this auction first appeared. */
  firstSeen: number;
  /** Time-left bucket at first sight. */
  firstTl: TimeLeft;
}

export interface ListingState {
  /** Snapshot time (Last-Modified) of these listings. */
  at: number;
  listings: TrackedListing[];
}

export interface KeySales {
  sold: number;
  ambiguous: number;
  /** Distinct disappearance / shrink events counted as sales. */
  events: number;
}

export interface SalesDiff {
  gapSeconds: number;
  byKey: Map<string, KeySales>;
}

/** Longer gaps can't tell sales from expiry well enough to be worth counting. */
export const MAX_DIFF_GAP_SECONDS = 3 * 3600;

export function minRemainingAt(prev: TrackedListing, prevAt: number): number {
  const bucket = TIME_LEFT_MIN_SECONDS[prev.tl];
  const survival = TIME_LEFT_MIN_SECONDS[prev.firstTl] - (prevAt - prev.firstSeen);
  return Math.max(bucket, survival);
}

/**
 * A house losing most of its auctions in one hour is far likelier to be a partial or empty API
 * response than a market event (a missing `auctions` key parses as an empty house). Diffing it
 * would count every vanished LONG auction as sold, so such snapshots are not diffed.
 */
export function isSuspiciousShrink(prevCount: number, curCount: number): boolean {
  return prevCount >= 500 && curCount < prevCount * 0.5;
}

export function diffListings(prev: ListingState | null, cur: Listing[], curAt: number, maxGap = MAX_DIFF_GAP_SECONDS): SalesDiff | null {
  if (!prev) return null;
  const gap = curAt - prev.at;
  if (gap <= 0 || gap > maxGap) return null;
  if (isSuspiciousShrink(prev.listings.length, cur.length)) return null;

  const now = new Map<number, Listing>();
  for (const l of cur) now.set(l.id, l);

  const byKey = new Map<string, KeySales>();
  const bump = (key: string, f: (s: KeySales) => void) => {
    let s = byKey.get(key);
    if (!s) byKey.set(key, (s = { sold: 0, ambiguous: 0, events: 0 }));
    f(s);
  };

  for (const p of prev.listings) {
    const c = now.get(p.id);
    if (c === undefined) {
      if (minRemainingAt(p, prev.at) > gap) bump(p.key, (s) => { s.sold += p.qty; s.events++; });
      else bump(p.key, (s) => { s.ambiguous += p.qty; });
    } else if (c.qty < p.qty) {
      bump(p.key, (s) => { s.sold += p.qty - c.qty; s.events++; });
    }
  }
  return { gapSeconds: gap, byKey };
}

/** Carry first-seen info forward from the previous state into the new one. */
export function nextState(prev: ListingState | null, cur: Listing[], curAt: number): ListingState {
  const before = new Map<number, TrackedListing>();
  // A gap too long to diff also breaks survival tracking: start fresh.
  if (prev && curAt - prev.at <= MAX_DIFF_GAP_SECONDS) for (const p of prev.listings) before.set(p.id, p);
  return {
    at: curAt,
    listings: cur.map((l) => {
      const p = before.get(l.id);
      return { id: l.id, key: l.key, qty: l.qty, tl: l.tl, firstSeen: p?.firstSeen ?? curAt, firstTl: p?.firstTl ?? l.tl };
    }),
  };
}

// Compact storage: keys deduplicated, ids delta-encoded, gzip. ~100k listings -> a few hundred KB.
export function encodeState(s: ListingState): Buffer {
  const keys: string[] = [];
  const keyIdx = new Map<string, number>();
  const sorted = [...s.listings].sort((a, b) => a.id - b.id);
  const rows: number[] = [];
  let lastId = 0;
  for (const l of sorted) {
    let k = keyIdx.get(l.key);
    if (k === undefined) {
      k = keys.length;
      keys.push(l.key);
      keyIdx.set(l.key, k);
    }
    rows.push(l.id - lastId, k, l.qty, l.tl, s.at - l.firstSeen, l.firstTl);
    lastId = l.id;
  }
  return gzipSync(JSON.stringify({ v: 1, at: s.at, keys, rows }));
}

export function decodeState(buf: Buffer): ListingState {
  const j = JSON.parse(gunzipSync(buf).toString('utf8')) as { v: number; at: number; keys: string[]; rows: number[] };
  if (j.v !== 1) throw new Error(`unknown listing state version ${j.v}`);
  const listings: TrackedListing[] = [];
  let id = 0;
  for (let i = 0; i < j.rows.length; i += 6) {
    id += j.rows[i]!;
    listings.push({
      id,
      key: j.keys[j.rows[i + 1]!]!,
      qty: j.rows[i + 2]!,
      tl: j.rows[i + 3]! as TimeLeft,
      firstSeen: j.at - j.rows[i + 4]!,
      firstTl: j.rows[i + 5]! as TimeLeft,
    });
  }
  return { at: j.at, listings };
}
