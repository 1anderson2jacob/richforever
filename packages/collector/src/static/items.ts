// Static item data (vendor prices, stackable) from static-forever-{region}, cached in SQLite.
// Uses the item search endpoint with id ranges (up to 1000 items per call), falling back to
// single-item lookups (Forever, then Classic Era) for ids the search doesn't return.

import type { BlizzardClient } from '../blizzard/client';
import { ApiError } from '../blizzard/client';
import { itemSearchSchema, localizedText, staticItemSchema, type StaticItemApi } from '../blizzard/schemas';
import type { DB } from '../db/db';
import type { Logger } from '../log';
import snapshot from './wowf-recipes.json' with { type: 'json' };

/**
 * Items a vendor won't buy ("No sell price" in game), from Forever's client tables (ItemSparse's
 * ITEM_FLAG2_NO_VENDOR_VALUE; see scripts/snapshot-wago.ts). Blizzard's API still gives them a
 * sell_price (Blinding Powder 1s 25c, enchanting dusts and shards 1c), so the published vendor
 * price is 0 for these.
 */
export const NO_VENDOR_VALUE: ReadonlySet<number> = new Set(snapshot.noVendorValue);

const RANGE = 1000;
const MAX_DIRECT_LOOKUPS = 500;
const DIRECT_CONCURRENCY = 5;

function upsert(db: DB, d: StaticItemApi, now: number) {
  db.prepare(`
    INSERT INTO static_item (item_id, name, quality, vendor_sell, vendor_buy, stackable, unknown, fetched_at)
    VALUES (?, ?, ?, ?, ?, ?, 0, ?)
    ON CONFLICT (item_id) DO UPDATE SET name = excluded.name, quality = excluded.quality, vendor_sell = excluded.vendor_sell,
      vendor_buy = excluded.vendor_buy, stackable = excluded.stackable, unknown = 0, fetched_at = excluded.fetched_at`).run(
    d.id,
    localizedText(d.name) || `Item #${d.id}`,
    d.quality?.type ?? null,
    d.sell_price ?? 0,
    Math.round((d.purchase_price ?? 0) / (d.purchase_quantity ?? 1)),
    d.is_stackable ? 1 : 0,
    now,
  );
}

export async function ensureStaticItems(db: DB, client: BlizzardClient, ids: number[], now: number, log: Logger): Promise<void> {
  if (!ids.length) return;
  const wanted = new Set(ids);
  const ranges = [...new Set(ids.map((id) => Math.floor(id / RANGE)))];
  log.info('static items: looking up', { items: ids.length, ranges: ranges.length });

  for (const r of ranges) {
    const range = `[${r * RANGE},${r * RANGE + RANGE - 1}]`;
    for (let page = 1; ; page++) {
      const { data } = await client.getJson(
        '/data/wow/search/item',
        { namespace: client.staticNs, locale: 'en_US', id: range, orderby: 'id', _pageSize: RANGE, _page: page },
        itemSearchSchema,
      );
      db.transaction(() => {
        for (const res of data.results) {
          upsert(db, res.data, now);
          wanted.delete(res.data.id);
        }
      })();
      if (page >= (data.pageCount ?? 1)) break;
    }
  }

  // About 1 in 8 AH items (mostly old-world greens and blues) is missing from Forever's static
  // tables. Classic Era's tables have them and agree with Forever where both have an item
  // (checked 1 Dec 2026); Classic and retail namespaces give different vendor prices.
  const namespaces = [client.staticNs, `static-classic1x-${client.region}`];
  const direct = [...wanted].slice(0, MAX_DIRECT_LOOKUPS);
  let fallback = 0;
  let missing = 0;
  let next = 0;
  await Promise.all(
    Array.from({ length: DIRECT_CONCURRENCY }, async () => {
      while (next < direct.length) {
        const id = direct[next++]!;
        let found = false;
        for (const namespace of namespaces) {
          try {
            const { data } = await client.getJson(`/data/wow/item/${id}`, { namespace, locale: 'en_US' }, staticItemSchema);
            upsert(db, data, now);
            if (namespace !== client.staticNs) fallback++;
            found = true;
            break;
          } catch (e) {
            if (!(e instanceof ApiError && e.status === 404)) throw e;
          }
        }
        if (!found) {
          missing++;
          db.prepare(`
            INSERT OR IGNORE INTO static_item (item_id, name, quality, vendor_sell, vendor_buy, stackable, unknown, fetched_at)
            VALUES (?, ?, NULL, 0, 0, 0, 1, ?)`).run(id, `Item #${id}`, now);
        }
      }
    }),
  );
  log.info('static items: direct lookups', { looked: direct.length, fromClassicEra: fallback, notFound: missing, remaining: wanted.size - direct.length });
}
