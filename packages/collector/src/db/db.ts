// SQLite storage. Raw JSON is never kept: only per-item hourly stats (30 days), daily rollups
// (forever), inferred sales, and the previous snapshot's listings for diffing. The history
// tables are keyed (house, time, item) since migration 4: read and write them by time range.

import Database from 'better-sqlite3';
import { mkdirSync } from 'node:fs';
import { dirname } from 'node:path';

export type DB = Database.Database;

export const MIGRATIONS: string[] = [
  // 1: initial schema
  `
  CREATE TABLE house (
    id INTEGER PRIMARY KEY,
    name TEXT NOT NULL,
    faction TEXT NOT NULL,
    area INTEGER NOT NULL,
    ruleset TEXT,
    key TEXT,
    updated_at INTEGER NOT NULL
  );

  CREATE TABLE snapshot (
    id INTEGER PRIMARY KEY,
    house_id INTEGER NOT NULL,
    feed TEXT NOT NULL,
    fetched_at INTEGER NOT NULL,
    last_modified INTEGER NOT NULL,
    auctions INTEGER NOT NULL,
    items INTEGER NOT NULL,
    invalid INTEGER NOT NULL DEFAULT 0,
    -- Seconds since the previous snapshot when sales were inferred from the diff, else 0.
    diffed_seconds INTEGER NOT NULL DEFAULT 0,
    UNIQUE (house_id, feed, last_modified)
  );
  CREATE INDEX snapshot_house_time ON snapshot (house_id, last_modified);

  -- Prices are copper per unit; NULL when no listing had a buyout.
  CREATE TABLE item_hour (
    house_id INTEGER NOT NULL,
    item_key TEXT NOT NULL,
    hour INTEGER NOT NULL,
    min_buyout INTEGER,
    p10 INTEGER,
    p25 INTEGER,
    median INTEGER,
    mv INTEGER,
    qty INTEGER NOT NULL,
    listings INTEGER NOT NULL,
    PRIMARY KEY (house_id, item_key, hour)
  ) WITHOUT ROWID;
  CREATE INDEX item_hour_hour ON item_hour (house_id, hour);

  CREATE TABLE sales_hour (
    house_id INTEGER NOT NULL,
    item_key TEXT NOT NULL,
    hour INTEGER NOT NULL,
    sold INTEGER NOT NULL,
    ambiguous INTEGER NOT NULL,
    events INTEGER NOT NULL,
    PRIMARY KEY (house_id, item_key, hour)
  ) WITHOUT ROWID;
  CREATE INDEX sales_hour_hour ON sales_hour (house_id, hour);

  CREATE TABLE item_day (
    house_id INTEGER NOT NULL,
    item_key TEXT NOT NULL,
    day INTEGER NOT NULL,
    min_buyout INTEGER,
    p10 INTEGER,
    p25 INTEGER,
    median INTEGER,
    mv INTEGER,
    qty INTEGER,
    listings INTEGER,
    samples INTEGER NOT NULL,
    sold INTEGER NOT NULL,
    ambiguous INTEGER NOT NULL,
    events INTEGER NOT NULL,
    PRIMARY KEY (house_id, item_key, day)
  ) WITHOUT ROWID;
  CREATE INDEX item_day_day ON item_day (house_id, day);

  CREATE TABLE listing_state (
    house_id INTEGER NOT NULL,
    feed TEXT NOT NULL,
    at INTEGER NOT NULL,
    data BLOB NOT NULL,
    PRIMARY KEY (house_id, feed)
  ) WITHOUT ROWID;

  CREATE TABLE static_item (
    item_id INTEGER PRIMARY KEY,
    name TEXT NOT NULL,
    quality TEXT,
    vendor_sell INTEGER NOT NULL,
    -- Per-unit purchase price from the API. Blizzard sets one on most items whether or not a
    -- vendor sells them, so it is only published for items in VENDOR_ITEMS.
    vendor_buy INTEGER NOT NULL,
    stackable INTEGER NOT NULL,
    unknown INTEGER NOT NULL DEFAULT 0,
    fetched_at INTEGER NOT NULL
  );

  CREATE TABLE meta (
    key TEXT PRIMARY KEY,
    value TEXT NOT NULL
  );
  `,
  // 2: profession recipes from the static API, replaced as a whole on each refresh
  `
  CREATE TABLE recipe (
    id INTEGER PRIMARY KEY, -- API recipe id = DB2 SkillLineAbility.ID
    profession_id INTEGER NOT NULL,
    name TEXT NOT NULL,
    item_id INTEGER NOT NULL, -- 0 when the recipe makes no item
    qty REAL NOT NULL, -- units per cast; mean of a min/max range
    reagents TEXT NOT NULL, -- JSON { "itemId": qty }
    fetched_at INTEGER NOT NULL
  );
  `,
  // 3: recipe items (item class 9): the spell each teaches and the skill it needs. Looked up
  // once per item (the search doesn't carry them); spell_id 0 marks items that teach no
  // profession recipe (Season of Discovery spell notes, books), so they aren't looked up again.
  `
  CREATE TABLE recipe_item (
    item_id INTEGER PRIMARY KEY,
    spell_id INTEGER NOT NULL,
    profession_id INTEGER NOT NULL,
    skill_level INTEGER NOT NULL,
    fetched_at INTEGER NOT NULL
  );
  `,
  // 4: time-major keys for the history tables (10 Dec 2026). Keyed (house, item, time), each
  // snapshot's ~22,000 rows landed on ~22,000 scattered pages, and the publish steps' time-range
  // reads touched pages all over the table; on the VM's standard disk (about 22 random reads a
  // second) a poll took 20-28 minutes, nearly all of it waiting on the disk. Keyed (house, time,
  // item), a snapshot appends to the end (239 pages in the same test) and time ranges are
  // contiguous. The old (house, time) indexes become the keys themselves. NOT INDEXED makes
  // SQLite read each old table in its own order and sort, rather than walk it by time.
  `
  CREATE TABLE item_hour_new (
    house_id INTEGER NOT NULL,
    item_key TEXT NOT NULL,
    hour INTEGER NOT NULL,
    min_buyout INTEGER,
    p10 INTEGER,
    p25 INTEGER,
    median INTEGER,
    mv INTEGER,
    qty INTEGER NOT NULL,
    listings INTEGER NOT NULL,
    PRIMARY KEY (house_id, hour, item_key)
  ) WITHOUT ROWID;
  INSERT INTO item_hour_new SELECT * FROM item_hour NOT INDEXED ORDER BY house_id, hour, item_key;
  DROP TABLE item_hour;
  ALTER TABLE item_hour_new RENAME TO item_hour;

  CREATE TABLE sales_hour_new (
    house_id INTEGER NOT NULL,
    item_key TEXT NOT NULL,
    hour INTEGER NOT NULL,
    sold INTEGER NOT NULL,
    ambiguous INTEGER NOT NULL,
    events INTEGER NOT NULL,
    PRIMARY KEY (house_id, hour, item_key)
  ) WITHOUT ROWID;
  INSERT INTO sales_hour_new SELECT * FROM sales_hour NOT INDEXED ORDER BY house_id, hour, item_key;
  DROP TABLE sales_hour;
  ALTER TABLE sales_hour_new RENAME TO sales_hour;

  CREATE TABLE item_day_new (
    house_id INTEGER NOT NULL,
    item_key TEXT NOT NULL,
    day INTEGER NOT NULL,
    min_buyout INTEGER,
    p10 INTEGER,
    p25 INTEGER,
    median INTEGER,
    mv INTEGER,
    qty INTEGER,
    listings INTEGER,
    samples INTEGER NOT NULL,
    sold INTEGER NOT NULL,
    ambiguous INTEGER NOT NULL,
    events INTEGER NOT NULL,
    PRIMARY KEY (house_id, day, item_key)
  ) WITHOUT ROWID;
  INSERT INTO item_day_new SELECT * FROM item_day NOT INDEXED ORDER BY house_id, day, item_key;
  DROP TABLE item_day;
  ALTER TABLE item_day_new RENAME TO item_day;
  `,
  // 5: recipe sources (where each recipe is learned) from AKForeverRecipes, the last version
  // that passed review, replaced as a whole when a new one does (static/recipe-sources.ts).
  `
  CREATE TABLE recipe_source (
    spell_id INTEGER PRIMARY KEY,
    skill_line INTEGER NOT NULL,
    data TEXT NOT NULL -- JSON RecipeSource (@fahp/shared)
  );
  `,
];

export function openDb(path: string): DB {
  if (path !== ':memory:') mkdirSync(dirname(path), { recursive: true });
  const db = new Database(path);
  db.pragma('journal_mode = WAL');
  db.pragma('synchronous = NORMAL');
  db.pragma('foreign_keys = ON');
  migrate(db);
  return db;
}

export function migrate(db: DB): void {
  const current = db.pragma('user_version', { simple: true }) as number;
  for (let v = current; v < MIGRATIONS.length; v++) {
    db.transaction(() => {
      db.exec(MIGRATIONS[v]!);
      db.pragma(`user_version = ${v + 1}`);
    })();
  }
}

export function getMeta(db: DB, key: string): string | null {
  const row = db.prepare('SELECT value FROM meta WHERE key = ?').get(key) as { value: string } | undefined;
  return row?.value ?? null;
}

export function setMeta(db: DB, key: string, value: string): void {
  db.prepare('INSERT INTO meta (key, value) VALUES (?, ?) ON CONFLICT (key) DO UPDATE SET value = excluded.value').run(key, value);
}
