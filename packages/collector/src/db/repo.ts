// Queries and writes over the schema in db.ts.

import { DAY, dayStart, hourStart } from '@fahp/shared';
import type { House } from '../blizzard/houses';
import type { ItemStats } from '../ingest/aggregate';
import type { Feed } from '../ingest/listings';
import { decodeState, encodeState, type ListingState, type SalesDiff } from '../ingest/sales';
import type { DB } from './db';

export function saveHouses(db: DB, houses: House[], now: number): void {
  const up = db.prepare(`
    INSERT INTO house (id, name, faction, area, ruleset, key, updated_at)
    VALUES (@id, @name, @faction, @area, @ruleset, @key, @now)
    ON CONFLICT (id) DO UPDATE SET name = excluded.name, faction = excluded.faction, area = excluded.area,
      ruleset = excluded.ruleset, key = excluded.key, updated_at = excluded.updated_at`);
  db.transaction(() => {
    // Houses that dropped out of the index keep their rows but lose their key.
    db.prepare('UPDATE house SET key = NULL').run();
    for (const h of houses) up.run({ ...h, now });
  })();
}

export function loadHouses(db: DB): House[] {
  return db.prepare('SELECT id, name, faction, area, ruleset, key FROM house ORDER BY id').all() as House[];
}

export function lastModifiedOf(db: DB, houseId: number, feed: Feed): number | null {
  const r = db.prepare('SELECT MAX(last_modified) AS lm FROM snapshot WHERE house_id = ? AND feed = ?').get(houseId, feed) as { lm: number | null };
  return r.lm;
}

export function loadListingState(db: DB, houseId: number, feed: Feed): ListingState | null {
  const r = db.prepare('SELECT data FROM listing_state WHERE house_id = ? AND feed = ?').get(houseId, feed) as { data: Buffer } | undefined;
  return r ? decodeState(r.data) : null;
}

export interface SnapshotWrite {
  houseId: number;
  feed: Feed;
  fetchedAt: number;
  lastModified: number;
  auctions: number;
  invalid: number;
  stats: Map<string, ItemStats>;
  diff: SalesDiff | null;
  state: ListingState;
}

/** Store one snapshot's results atomically. */
export function writeSnapshot(db: DB, w: SnapshotWrite): void {
  const hour = hourStart(w.lastModified);
  const insHour = db.prepare(`
    INSERT OR REPLACE INTO item_hour (house_id, item_key, hour, min_buyout, p10, p25, median, mv, qty, listings)
    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`);
  const addSales = db.prepare(`
    INSERT INTO sales_hour (house_id, item_key, hour, sold, ambiguous, events) VALUES (?, ?, ?, ?, ?, ?)
    ON CONFLICT (house_id, item_key, hour) DO UPDATE SET
      sold = sold + excluded.sold, ambiguous = ambiguous + excluded.ambiguous, events = events + excluded.events`);

  db.transaction(() => {
    db.prepare(`
      INSERT INTO snapshot (house_id, feed, fetched_at, last_modified, auctions, items, invalid, diffed_seconds)
      VALUES (?, ?, ?, ?, ?, ?, ?, ?)`).run(
      w.houseId, w.feed, w.fetchedAt, w.lastModified, w.auctions, w.stats.size, w.invalid, w.diff?.gapSeconds ?? 0,
    );
    for (const s of w.stats.values()) {
      insHour.run(w.houseId, s.key, hour, s.minBuyout, s.p10, s.p25, s.median, s.mv, s.qty, s.listings);
    }
    if (w.diff) {
      // Attribute the interval's sales to the hour containing its midpoint.
      const salesHour = hourStart(w.lastModified - w.diff.gapSeconds / 2);
      for (const [key, s] of w.diff.byKey) addSales.run(w.houseId, key, salesHour, s.sold, s.ambiguous, s.events);
    }
    db.prepare(`
      INSERT INTO listing_state (house_id, feed, at, data) VALUES (?, ?, ?, ?)
      ON CONFLICT (house_id, feed) DO UPDATE SET at = excluded.at, data = excluded.data`).run(w.houseId, w.feed, w.state.at, encodeState(w.state));
  })();
}

/**
 * Recompute the daily rollup for the UTC day containing `t` from hourly rows. The house list in
 * each WHERE lets SQLite seek straight to the day in the (house, hour, item) keys.
 */
export function rollupDay(db: DB, t: number): void {
  const day = dayStart(t);
  const end = day + DAY;
  db.prepare(`
    INSERT OR REPLACE INTO item_day
      (house_id, item_key, day, min_buyout, p10, p25, median, mv, qty, listings, samples, sold, ambiguous, events)
    SELECT k.house_id, k.item_key, @day,
      p.min_buyout, p.p10, p.p25, p.median, p.mv, p.qty, p.listings, COALESCE(p.samples, 0),
      COALESCE(s.sold, 0), COALESCE(s.ambiguous, 0), COALESCE(s.events, 0)
    FROM (
      SELECT house_id, item_key FROM item_hour WHERE house_id IN (SELECT id FROM house) AND hour >= @day AND hour < @end
      UNION
      SELECT house_id, item_key FROM sales_hour WHERE house_id IN (SELECT id FROM house) AND hour >= @day AND hour < @end
    ) k
    LEFT JOIN (
      SELECT house_id, item_key,
        MIN(min_buyout) AS min_buyout,
        CAST(ROUND(AVG(p10)) AS INTEGER) AS p10,
        CAST(ROUND(AVG(p25)) AS INTEGER) AS p25,
        CAST(ROUND(AVG(median)) AS INTEGER) AS median,
        CAST(ROUND(AVG(mv)) AS INTEGER) AS mv,
        CAST(ROUND(AVG(qty)) AS INTEGER) AS qty,
        CAST(ROUND(AVG(listings)) AS INTEGER) AS listings,
        COUNT(*) AS samples
      FROM item_hour WHERE house_id IN (SELECT id FROM house) AND hour >= @day AND hour < @end GROUP BY house_id, item_key
    ) p ON p.house_id = k.house_id AND p.item_key = k.item_key
    LEFT JOIN (
      SELECT house_id, item_key, SUM(sold) AS sold, SUM(ambiguous) AS ambiguous, SUM(events) AS events
      FROM sales_hour WHERE house_id IN (SELECT id FROM house) AND hour >= @day AND hour < @end GROUP BY house_id, item_key
    ) s ON s.house_id = k.house_id AND s.item_key = k.item_key`).run({ day, end });
}

/**
 * Drop hourly rows older than the retention window (daily rollups are kept forever). Per house,
 * so the (house, hour, item) keys find the old rows directly: without the house, SQLite walked
 * a whole index every publish (4.5 s on a fast SSD for 7 days of 3 houses, far longer on the
 * VM's disk).
 */
export function pruneHourly(db: DB, now: number, retentionDays: number): void {
  const cutoff = hourStart(now) - retentionDays * DAY;
  const items = db.prepare('DELETE FROM item_hour WHERE house_id = ? AND hour < ?');
  const sales = db.prepare('DELETE FROM sales_hour WHERE house_id = ? AND hour < ?');
  for (const { id } of db.prepare('SELECT id FROM house').all() as { id: number }[]) {
    items.run(id, cutoff);
    sales.run(id, cutoff);
  }
}

/** Item ids seen in recent hourly rows that have no static data yet. */
export function itemIdsMissingStatic(db: DB, since: number, limit: number): number[] {
  const rows = db.prepare(`
    SELECT DISTINCT CAST(item_key AS INTEGER) AS id FROM item_hour
    WHERE house_id IN (SELECT id FROM house) AND hour >= ? AND CAST(item_key AS INTEGER) NOT IN (SELECT item_id FROM static_item)
    LIMIT ?`).all(since, limit) as { id: number }[];
  return rows.map((r) => r.id);
}
