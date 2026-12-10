import { Readable } from 'node:stream';
import { describe, expect, it } from 'vitest';
import { aggregate, marketValue, weightedQuantile } from '../src/ingest/aggregate';
import { createNormalizer, itemKeyOf, type Listing } from '../src/ingest/listings';
import { decodeState, diffListings, encodeState, minRemainingAt, nextState, type ListingState } from '../src/ingest/sales';
import { streamAuctions } from '../src/ingest/stream';

const L = (id: number, key: string, qty: number, unit: number, tl: Listing['tl'] = 3): Listing => ({ id, key, qty, unit, tl });

describe('item keys', () => {
  it('keys plain items by id and variants by sorted bonus lists or pet species', () => {
    expect(itemKeyOf({ id: 2589 })).toBe('2589');
    expect(itemKeyOf({ id: 19019, bonus_lists: [6654, 1] })).toBe('19019:1.6654');
    expect(itemKeyOf({ id: 82800, pet_species_id: 39 })).toBe('82800:p39');
  });
});

describe('normalizer', () => {
  it('converts item buyouts to per-unit prices and counts invalid entries', () => {
    const n = createNormalizer('items');
    n.add({ id: 1, item: { id: 5 }, quantity: 4, buyout: 400, time_left: 'LONG' });
    n.add({ id: 2, item: { id: 5 }, quantity: 1, bid: 50, time_left: 'SHORT' }); // bid-only
    n.add({ id: 3, item: { id: 5 }, quantity: 1, time_left: 'FOREVER' }); // invalid
    expect(n.listings).toEqual([L(1, '5', 4, 100, 2), L(2, '5', 1, 0, 0)]);
    expect(n.invalid).toBe(1);
    expect(n.firstIssue).toMatch(/time_left/);
  });
});

describe('price statistics', () => {
  it('computes quantity-weighted quantiles', () => {
    const pts = [{ unit: 10, qty: 1 }, { unit: 20, qty: 8 }, { unit: 30, qty: 1 }];
    expect(weightedQuantile(pts, 0.1)).toBe(10);
    expect(weightedQuantile(pts, 0.5)).toBe(20);
    expect(weightedQuantile(pts, 1)).toBe(30);
    expect(weightedQuantile([], 0.5)).toBeNull();
  });

  it('market value ignores a price wall above the cheapest 15%', () => {
    // 20 units at ~100, then a wall at 500: market value stays near 100.
    const pts = [
      { unit: 95, qty: 5 }, { unit: 100, qty: 10 }, { unit: 105, qty: 5 },
      { unit: 500, qty: 80 },
    ];
    expect(marketValue(pts)).toBe(100);
  });

  it('market value is not dragged down by one troll listing', () => {
    const pts = [{ unit: 1, qty: 1 }, ...Array.from({ length: 20 }, (_, i) => ({ unit: 100 + i, qty: 5 }))];
    expect(marketValue(pts)).toBeGreaterThanOrEqual(100);
  });

  it('aggregates per item key', () => {
    const s = aggregate([L(1, '5', 10, 30), L(2, '5', 10, 20), L(3, '5', 1, 0), L(4, '6', 1, 7)]);
    expect(s.get('5')).toMatchObject({ minBuyout: 20, qty: 20, listings: 3, median: 20 });
    expect(s.get('6')).toMatchObject({ minBuyout: 7, mv: 7, qty: 1, listings: 1 });
  });
});

describe('sale inference', () => {
  const T0 = 1_700_000_000;
  const H = 3600;

  it('counts long auctions that vanished as sold and short ones as ambiguous', () => {
    const prev = nextState(null, [L(1, 'a', 5, 10, 3), L(2, 'a', 3, 10, 2), L(3, 'a', 7, 10, 1), L(4, 'b', 2, 10, 0)], T0);
    const d = diffListings(prev, [], T0 + H)!;
    expect(d.byKey.get('a')).toEqual({ sold: 8, ambiguous: 7, events: 2 }); // VERY_LONG + LONG sold, MEDIUM ambiguous
    expect(d.byKey.get('b')).toEqual({ sold: 0, ambiguous: 2, events: 0 });
  });

  it('counts a shrinking stack as a partial sale', () => {
    const prev = nextState(null, [L(1, 'ore', 20, 10, 3)], T0);
    const d = diffListings(prev, [L(1, 'ore', 15, 10, 3)], T0 + H)!;
    expect(d.byKey.get('ore')).toEqual({ sold: 5, ambiguous: 0, events: 1 });
  });

  it('ignores unchanged auctions', () => {
    const prev = nextState(null, [L(1, 'a', 1, 10, 3)], T0);
    expect(diffListings(prev, [L(1, 'a', 1, 10, 3)], T0 + H)!.byKey.size).toBe(0);
  });

  it('refuses to diff across a long gap or out of order', () => {
    const prev = nextState(null, [L(1, 'a', 1, 10, 3)], T0);
    expect(diffListings(prev, [], T0 + 4 * H)).toBeNull();
    expect(diffListings(prev, [], T0)).toBeNull();
    expect(diffListings(null, [], T0)).toBeNull();
  });

  it('uses survival to prove time left beyond the current bucket', () => {
    // First seen VERY_LONG (>= 12h); 9h later it shows MEDIUM. Survival proves >= 3h left,
    // so vanishing within the next hour is a sale even though MEDIUM alone would be ambiguous.
    let s: ListingState = nextState(null, [L(1, 'a', 1, 10, 3)], T0);
    s = nextState(s, [L(1, 'a', 1, 10, 3)], T0 + 3 * H);
    s = nextState(s, [L(1, 'a', 1, 10, 3)], T0 + 6 * H);
    s = nextState(s, [L(1, 'a', 1, 10, 1)], T0 + 9 * H);
    expect(minRemainingAt(s.listings[0]!, s.at)).toBe(3 * H);
    expect(diffListings(s, [], T0 + 10 * H)!.byKey.get('a')).toEqual({ sold: 1, ambiguous: 0, events: 1 });
  });

  it('simulates a day: steady sales of a commodity are recovered', () => {
    // 24 hourly snapshots; each hour 3 units are bought from the cheapest stack and one new
    // VERY_LONG auction is posted. Some SHORT auctions expire and must not count.
    let state: ListingState | null = null;
    let listings: Listing[] = [L(1, 'x', 100, 50, 3), L(2, 'x', 5, 60, 0)];
    let sold = 0;
    let ambiguous = 0;
    let nextId = 10;
    for (let h = 1; h <= 24; h++) {
      const at = T0 + h * H;
      listings = listings
        .filter((l) => l.tl !== 0) // SHORT ones expire
        .map((l) => (l.id === 1 ? { ...l, qty: l.qty - 3 } : l));
      listings.push(L(nextId++, 'x', 1, 70, 3));
      if (h === 5) listings.push(L(99, 'x', 4, 80, 0)); // a SHORT auction that expires next hour
      const d = diffListings(state, listings, at);
      if (d) {
        sold += d.byKey.get('x')?.sold ?? 0;
        ambiguous += d.byKey.get('x')?.ambiguous ?? 0;
      }
      state = nextState(state, listings, at);
    }
    expect(sold).toBe(3 * 23); // first hour has no previous snapshot
    expect(ambiguous).toBe(4);
  });

  it('does not diff a snapshot that lost most of its auctions (likely a bad response)', () => {
    const many = Array.from({ length: 1000 }, (_, i) => L(i + 1, 'a', 1, 10, 3));
    const prev = nextState(null, many, T0);
    expect(diffListings(prev, many.slice(0, 400), T0 + H)).toBeNull();
    expect(diffListings(prev, [], T0 + H)).toBeNull();
    expect(diffListings(prev, many.slice(0, 600), T0 + H)!.byKey.get('a')!.sold).toBe(400); // a real busy hour
    // Small houses can legitimately empty out.
    const few = nextState(null, many.slice(0, 20), T0);
    expect(diffListings(few, [], T0 + H)!.byKey.get('a')!.sold).toBe(20);
  });

  it('round-trips the compact listing state', () => {
    const s = nextState(null, [L(9, 'a', 2, 10, 3), L(3, 'b:1.2', 1, 0, 0)], T0);
    const back = decodeState(encodeState(s));
    expect(back.at).toBe(T0);
    expect(back.listings.sort((a, b) => a.id - b.id)).toEqual(s.listings.sort((a, b) => a.id - b.id));
  });
});

describe('streaming parser', () => {
  it('streams the auctions array without parsing the whole document', async () => {
    const doc = JSON.stringify({ _links: { self: { href: 'x' } }, connected_realm: null, auctions: [{ id: 1 }, { id: 2 }, { id: 3 }], extra: true });
    // Feed it in small chunks to exercise incremental parsing.
    const chunks = doc.match(/.{1,7}/g)!.map((c) => Buffer.from(c));
    const seen: unknown[] = [];
    const n = await streamAuctions(Readable.from(chunks), (a) => seen.push(a));
    expect(n).toBe(3);
    expect(seen).toEqual([{ id: 1 }, { id: 2 }, { id: 3 }]);
  });

  it('accepts a web ReadableStream (fetch body)', async () => {
    const body = new Response(JSON.stringify({ auctions: [{ id: 7 }] })).body!;
    const seen: unknown[] = [];
    await streamAuctions(body, (a) => seen.push(a));
    expect(seen).toEqual([{ id: 7 }]);
  });

  it('treats a response without an auctions key as an empty house', async () => {
    const body = new Response(JSON.stringify({ _links: {}, id: 112, name: 'Alliance Auction House' })).body!;
    expect(await streamAuctions(body, () => {})).toBe(0);
  });

  it('propagates errors thrown by the consumer', async () => {
    const body = new Response(JSON.stringify({ auctions: [{ id: 7 }] })).body!;
    await expect(streamAuctions(body, () => { throw new Error('boom'); })).rejects.toThrow('boom');
  });
});

describe('hourly retention', () => {
  it('prunes old hourly rows of every house and keeps newer ones', async () => {
    const { openDb } = await import('../src/db/db');
    const { pruneHourly } = await import('../src/db/repo');
    const db = openDb(':memory:');
    const day = 86400;
    const now = 100 * day;
    for (const id of [1, 2]) {
      db.prepare("INSERT INTO house (id, name, faction, area, key, updated_at) VALUES (?, 'H', 'alliance', 1, ?, 0)").run(id, `h${id}`);
      for (const hour of [now - 31 * day, now - 29 * day]) {
        db.prepare("INSERT INTO item_hour (house_id, item_key, hour, qty, listings) VALUES (?, '5', ?, 1, 1)").run(id, hour);
        db.prepare("INSERT INTO sales_hour (house_id, item_key, hour, sold, ambiguous, events) VALUES (?, '5', ?, 1, 0, 1)").run(id, hour);
      }
    }
    pruneHourly(db, now, 30);
    for (const t of ['item_hour', 'sales_hour']) {
      expect(db.prepare(`SELECT house_id, hour FROM ${t} ORDER BY house_id`).all()).toEqual([
        { house_id: 1, hour: now - 29 * day },
        { house_id: 2, hour: now - 29 * day },
      ]);
    }
  });
});

describe('migration 4 (time-major history keys)', () => {
  it('keeps every row and reorders the keys', async () => {
    const Database = (await import('better-sqlite3')).default;
    const { MIGRATIONS, migrate } = await import('../src/db/db');
    const db = new Database(':memory:');
    for (const m of MIGRATIONS.slice(0, 3)) db.exec(m);
    db.pragma('user_version = 3');
    for (const [key, hour] of [['9', 7200], ['5', 3600], ['5', 7200], ['9', 3600]] as const) {
      db.prepare('INSERT INTO item_hour (house_id, item_key, hour, mv, qty, listings) VALUES (1, ?, ?, ?, 1, 1)').run(key, hour, hour + Number(key));
      db.prepare('INSERT INTO sales_hour (house_id, item_key, hour, sold, ambiguous, events) VALUES (1, ?, ?, 2, 1, 1)').run(key, hour);
      db.prepare('INSERT INTO item_day (house_id, item_key, day, samples, sold, ambiguous, events) VALUES (1, ?, ?, 1, 2, 1, 1)').run(key, hour);
    }
    migrate(db);
    expect(db.pragma('user_version', { simple: true })).toBe(MIGRATIONS.length);
    // A plain scan follows the key: hour first, then item.
    expect(db.prepare('SELECT item_key, hour, mv FROM item_hour').all()).toEqual([
      { item_key: '5', hour: 3600, mv: 3605 },
      { item_key: '9', hour: 3600, mv: 3609 },
      { item_key: '5', hour: 7200, mv: 7205 },
      { item_key: '9', hour: 7200, mv: 7209 },
    ]);
    expect(db.prepare('SELECT item_key, hour FROM sales_hour').all().map((r: any) => `${r.hour}:${r.item_key}`)).toEqual(['3600:5', '3600:9', '7200:5', '7200:9']);
    expect(db.prepare('SELECT item_key, day FROM item_day').all().map((r: any) => `${r.day}:${r.item_key}`)).toEqual(['3600:5', '3600:9', '7200:5', '7200:9']);
    // Upserts still find the existing row through the reordered key.
    db.prepare(`INSERT INTO sales_hour (house_id, item_key, hour, sold, ambiguous, events) VALUES (1, '5', 3600, 3, 0, 1)
      ON CONFLICT (house_id, item_key, hour) DO UPDATE SET sold = sold + excluded.sold`).run();
    expect(db.prepare("SELECT sold FROM sales_hour WHERE item_key = '5' AND hour = 3600").get()).toEqual({ sold: 5 });
  });
});
