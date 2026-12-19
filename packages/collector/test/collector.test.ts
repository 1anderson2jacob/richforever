import { mkdtempSync, readFileSync, readdirSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { afterEach, beforeEach, describe, expect, it } from 'vitest';
import { dataFileSchema, readItemRow, type ItemRow } from '@fahp/shared';
import { ApiError, BlizzardClient } from '../src/blizzard/client';
import { mapHouses } from '../src/blizzard/houses';
import { Collector, type CollectorConfig } from '../src/collector';
import { configSchema } from '../src/config';
import { openDb, type DB } from '../src/db/db';
import { silentLogger } from '../src/log';
import { LUA_FILE } from '../src/publish/build';
import { refreshRecipeItems } from '../src/static/recipe-items';
import { acceptVersion, readVersion } from '../src/static/recipe-sources';
import { FakeApi, HOUSE_INDEX, auction, itemAuction } from './fake-api';
import { fakeWago } from './fake-wago';
import { getMeta } from '../src/db/db';
import { LUA_BIN, runLua } from '../../shared/test/lua-runtime';

const T0 = Date.UTC(2026, 10, 20, 0, 0, 0) / 1000; // midnight UTC
const H = 3600;

function makeClient(api: FakeApi) {
  return new BlizzardClient({
    region: 'us', clientId: 'id', clientSecret: 'secret', fetch: api.fetch,
    sleep: async () => {}, apiBase: 'https://us.api.test', oauthUrl: 'https://oauth.test/token',
  });
}

describe('house mapping', () => {
  const areaRulesets = ['pvp', 'normal', 'hardcore', 'rp', 'rp-pvp'] as const;

  it('groups houses by faction and orders areas by id', () => {
    const hs = mapHouses(HOUSE_INDEX, { areaRulesets: [...areaRulesets], overrides: {} });
    const byId = Object.fromEntries(hs.map((h) => [h.id, h.key]));
    expect(byId[110]).toBe('pvp-alliance');
    expect(byId[111]).toBe('normal-alliance');
    expect(byId[119]).toBe('rp-alliance');
    expect(byId[114]).toBe('normal-horde');
    expect(byId[117]).toBe('normal-blackwater');
  });

  it('applies overrides and rejects duplicate keys', () => {
    const hs = mapHouses(HOUSE_INDEX, { areaRulesets: [...areaRulesets], overrides: { 110: 'hardcore-alliance', 112: 'pvp-alliance' } });
    expect(hs.find((h) => h.id === 110)!.key).toBe('hardcore-alliance');
    expect(() => mapHouses(HOUSE_INDEX, { areaRulesets: [...areaRulesets], overrides: { 110: 'normal-alliance' } })).toThrow(/both map/);
  });
});

describe('BlizzardClient', () => {
  it('retries 429/5xx with backoff and caches the token', async () => {
    const api = new FakeApi();
    api.failNext = { path: /ruleset\/index/, status: 503, times: 2 };
    const c = makeClient(api);
    const { rulesetIndexSchema } = await import('../src/blizzard/schemas');
    const r = await c.getJson('/data/wow/ruleset/index', {}, rulesetIndexSchema);
    expect(r.data.rulesets).toHaveLength(2);
    await c.getJson('/data/wow/ruleset/index', {}, rulesetIndexSchema);
    expect(api.calls.filter((p) => p === '/token')).toHaveLength(1);
  });

  it('gives up after maxAttempts and does not retry 404', async () => {
    const api = new FakeApi();
    api.failNext = { path: /ruleset\/index/, status: 500, times: 99 };
    const c = makeClient(api);
    await expect(c.request('/data/wow/ruleset/index', {})).rejects.toBeInstanceOf(ApiError);
    expect(api.calls.filter((p) => p.includes('ruleset/index'))).toHaveLength(5);
    await expect(c.request('/nope', {})).rejects.toMatchObject({ status: 404 });
  });

  it('treats an unchanged Last-Modified as not modified even if the server ignores If-Modified-Since', async () => {
    const api = new FakeApi();
    api.ignoreIfModifiedSince = true;
    api.setFeed(111, 'items', T0, []);
    const c = makeClient(api);
    const r = await c.getStream('/data/wow/ruleset/1/auctions/111', {}, T0);
    expect(r.status).toBe('not-modified');
  });
});

describe('Collector end to end', () => {
  let api: FakeApi;
  let db: DB;
  let dir: string;
  let now: number;
  let collector: Collector;
  let config: CollectorConfig;

  beforeEach(() => {
    api = new FakeApi();
    db = openDb(':memory:');
    dir = mkdtempSync(join(tmpdir(), 'fahp-'));
    now = T0;
    const env = configSchema.parse({
      BLIZZARD_CLIENT_ID: 'x', BLIZZARD_CLIENT_SECRET: 'y', SYNC_TOKEN: 'z'.repeat(32),
      RULESETS: 'normal', PUBLISH_HOUSES: 'normal-alliance', OUTPUT_DIR: join(dir, 'out'), BACKUP_DIR: join(dir, 'bk'),
      SOURCES_REPO: '', // the recipe-source test turns it on with a fake GitHub
      WAGO_PRODUCT: '', // the client-table tests turn it on with a fake wago
    });
    config = env;
    api.staticItems.set(2589, { id: 2589, name: 'Linen Cloth', sell_price: 13, purchase_price: 0, is_stackable: true });
    api.staticItems.set(3371, { id: 3371, name: 'Empty Vial', sell_price: 1, purchase_price: 20, is_stackable: true });
    api.staticItems.set(5530, { id: 5530, name: 'Blinding Powder', sell_price: 125, purchase_price: 500, is_stackable: true });
    api.classicEraItems.set(12640, { id: 12640, name: 'Lionheart Helm', sell_price: 21894, is_stackable: false });
    collector = new Collector({ db, client: makeClient(api), config, log: silentLogger, now: () => now });
  });

  afterEach(() => {
    db.close();
    rmSync(dir, { recursive: true, force: true });
  });

  /** Normal-alliance (111) commodity feed where `sold` units of Linen sell each hour. */
  function hour(h: number, linenLeft: number, extra: ReturnType<typeof auction>[] = []) {
    const at = T0 + h * H;
    api.setFeed(111, 'commodities', at, [
      auction(1, 2589, linenLeft, 25), auction(2, 2589, 200, 30), auction(3, 3371, 50, 18), auction(4, 5530, 20, 100), ...extra,
    ]);
    api.setFeed(111, 'items', at, [itemAuction(500, 12640, 5_000_000, 'VERY_LONG', [6654])]);
    // Other normal houses: tiny feeds so they are polled but not published.
    for (const id of [114, 117]) {
      api.setFeed(id, 'commodities', at, [auction(1000 + id, 2589, 10, id === 117 ? 40 : 28)]);
      api.setFeed(id, 'items', at, []);
    }
    now = at + 600; // poll 10 minutes after the snapshot
  }

  it('collects, infers sales, and publishes a valid data file', async () => {
    let r = { updated: 0, published: false };
    for (let h = 0; h < 30; h++) {
      hour(h, 500 - h * 10); // 10 Linen sell every hour
      r = await collector.pollOnce();
    }
    expect(r.updated).toBe(6); // 3 houses x 2 feeds
    expect(r.published).toBe(true);
    expect(collector.status.halted).toBeNull();

    // Only normal-ruleset houses are polled.
    expect(api.calls.some((p) => p.endsWith('/auctions/110'))).toBe(false);

    const out = join(dir, 'out');
    const json = dataFileSchema.parse(JSON.parse(readFileSync(join(out, 'data.json'), 'utf8')));
    expect(Object.keys(json.houses).sort()).toEqual(['normal-alliance', 'normal-blackwater']);
    const na = json.houses['normal-alliance']!;
    expect(na.cut).toBe(0.05);
    expect(json.houses['normal-blackwater']!.cut).toBe(0.15);

    const linen = readItemRow(na.items['2589'] as ItemRow);
    expect(linen.min).toBe(25);
    expect(linen.qty).toBe(500 - 29 * 10 + 200);
    // 29 diffed hours x 10 units = 290 sold over 29 covered hours -> 240/day, times 0.7 discount.
    expect(linen.soldPerDay).toBeCloseTo(240 * 0.7, 0);
    expect(linen.sellThru).toBeCloseTo(0.7, 2);
    expect(linen.conf).toBeGreaterThan(0);

    expect(na.items['12640:6654']).toBeDefined();
    expect(json.static['12640']).toEqual({ vendorSell: 21894, vendorBuy: 0, stackable: false }); // Classic Era fallback
    expect(json.static['2589']).toEqual({ vendorSell: 13, vendorBuy: 0, stackable: true });
    expect(json.static['3371']).toEqual({ vendorSell: 1, vendorBuy: 20, stackable: true }); // curated vendor item
    expect(json.static['5530']).toEqual({ vendorSell: 0, vendorBuy: 0, stackable: true }); // "No sell price" in game

    // Recipes are keyed by the client's spell id, with skill and cooldown data from the snapshot.
    expect(json.recipes['17187']).toEqual([12360, 1, { '12359': 1, '12363': 1 }, 171, 275, 290, 169200, 310, 0, [[9149, 13503]]]);
    expect(json.recipes['3931']).toEqual([4365, 2.5, { '4364': 3, '2589': 1 }, 202, 90, 105, 0, 0, 0, []]);
    expect(json.recipes['7428']).toEqual([0, 0, { '10938': 1 }, 333, 80, 120, 0, 0, 0, [[6218, 6339, 11130, 11145, 16207]]]);
    expect(Object.keys(json.recipes)).toHaveLength(3); // test profession and unmatched recipe left out
    expect(readItemRow(na.items['2589'] as ItemRow).p10).toBe(25);

    if (LUA_BIN) {
      const lua = readFileSync(join(out, LUA_FILE), 'utf8');
      const printed = runLua(lua + '\nprint(FAHP_Data.houses["normal-alliance"].items["2589"][2])');
      expect(printed.trim()).toBe('25');
    }
  });

  it('publishes the 3-day median market value next to a spiked latest one', async () => {
    for (let h = 0; h < 10; h++) {
      hour(h, 500);
      await collector.pollOnce();
    }
    // Cheap Linen sells out; only an overpriced stack is left in the latest snapshot.
    const at = T0 + 10 * H;
    api.setFeed(111, 'commodities', at, [auction(2, 2589, 200, 900)]);
    now = at + 600;
    await collector.pollOnce();
    const json = dataFileSchema.parse(JSON.parse(readFileSync(join(dir, 'out', 'data.json'), 'utf8')));
    const linen = readItemRow(json.houses['normal-alliance']!.items['2589'] as ItemRow);
    expect(linen.mv).toBe(900);
    expect(linen.mvMed).toBe(25);
  });

  it('refreshes recipes weekly and keeps them when a refresh fails', async () => {
    hour(0, 500);
    await collector.pollOnce();
    const recipeCalls = () => api.calls.filter((p) => p.startsWith('/data/wow/recipe/')).length;
    expect(recipeCalls()).toBe(4);
    hour(1, 490);
    await collector.pollOnce();
    expect(recipeCalls()).toBe(4); // not again within the week

    api.recipes.set(9840, { id: 9840, reagents: 'none' }); // shape change
    hour(24 * 7 + 1, 480);
    const r = await collector.pollOnce();
    expect(r.published).toBe(true); // prices still publish
    expect(collector.status.halted).toBeNull();
    const json = dataFileSchema.parse(JSON.parse(readFileSync(join(dir, 'out', 'data.json'), 'utf8')));
    expect(json.recipes['17187']).toBeDefined(); // previous set kept
    const calls = recipeCalls();
    hour(24 * 7 + 2, 470);
    await collector.pollOnce();
    expect(recipeCalls()).toBe(calls); // retried after a day, not every poll
  });

  it('publishes recipe items that teach a published recipe, looking each up once', async () => {
    hour(0, 500);
    await collector.pollOnce();
    const json = dataFileSchema.parse(JSON.parse(readFileSync(join(dir, 'out', 'data.json'), 'utf8')));
    expect(json.recipeItems).toEqual({ '12958': [17187, 275] }); // 13491's spell isn't published here
    const lookups = () => api.calls.filter((p) => /^\/data\/wow\/item\/\d+$/.test(p) && !p.endsWith('/12640')).length;
    expect(lookups()).toBe(2); // the spell note isn't a profession recipe: not looked up
    // A week later only new recipe items are looked up. Westfall Stew (728) teaches 2543.
    api.recipeItems.set(728, { id: 728, preview_item: { requirements: { skill: { profession: { id: 185 }, level: 75 } } } });
    hour(24 * 7 + 1, 480);
    await collector.pollOnce();
    expect(lookups()).toBe(3);
    expect(api.calls.filter((p) => p === '/data/wow/item/728')).toHaveLength(1);
  });

  it('takes the taught spell from the client tables when the API leaves it out', async () => {
    api.recipeItems.set(12958, { id: 12958, preview_item: { requirements: { skill: { profession: { id: 171 }, level: 275 } } } });
    hour(0, 500);
    await collector.pollOnce();
    const json = dataFileSchema.parse(JSON.parse(readFileSync(join(dir, 'out', 'data.json'), 'utf8')));
    expect(json.recipeItems).toEqual({ '12958': [17187, 275] });
  });

  it('publishes accepted recipe sources with their notice, and checks GitHub daily', async () => {
    const calls: string[] = [];
    const github = (async (url: string) => {
      calls.push(url);
      return new Response('rate limited', { status: 403 }); // a failed check keeps what was accepted
    }) as typeof fetch;
    collector = new Collector({ db, client: makeClient(api), config: { ...config, SOURCES_REPO: 'ajkatz/AKForeverRecipes' },
      log: silentLogger, now: () => now, fetch: github });
    acceptVersion(db, readVersion('c'.repeat(40), 'MIT License\n\nCopyright (c) 2026 Purrdee\n', {
      'Data/Alchemy.lua': 'local _, ns = ...\nns.Data.Register({ line = 171 }, function(R, I)\n'
        + 'R({ spell = 17187, name = "Arcanite Bar", learn = 275, recipe = { id = 12958, name = "Recipe: Transmute Arcanite" },'
        + ' vendors = { { npc = "Alchemist Pestlezugg", zone = "Tanaris", price = 50000 } } })\n'
        + 'R({ spell = 99999, name = "Not published", learn = 1, trainer = true })\nend)\n',
    }), now);
    hour(0, 500);
    await collector.pollOnce();
    expect(calls).toEqual(['https://api.github.com/repos/ajkatz/AKForeverRecipes/commits/HEAD']);
    const json = dataFileSchema.parse(JSON.parse(readFileSync(join(dir, 'out', 'data.json'), 'utf8')));
    expect(json.recipeSources).toEqual({
      '17187': { learn: 275, item: 12958, vendors: [{ npc: 'Alchemist Pestlezugg', zone: 'Tanaris', price: 50000 }] },
    });
    expect(json.credits?.[0]).toMatch(/^Recipe sources: AKForeverRecipes.*\nMIT License/);
    expect(collector.status.recipeSources).toMatchObject({ commit: 'c'.repeat(40), held: null });
    const lua = readFileSync(join(dir, 'out', LUA_FILE), 'utf8');
    expect(lua).toContain('-- MIT License');
    if (LUA_BIN) {
      expect(runLua(lua + '\nprint(FAHP_Data.recipeSources["17187"].vendors[1].price, FAHP_Data.credits[1]:sub(1, 15))').trim())
        .toBe('50000\tRecipe sources:');
    }
    hour(1, 490);
    await collector.pollOnce();
    expect(calls).toHaveLength(1); // retried after 6 h, not every poll
    hour(7, 480);
    await collector.pollOnce();
    expect(calls).toHaveLength(2);
  });

  it('splits a recipe-item search the API caps', async () => {
    api.searchCap = 2;
    const n = await refreshRecipeItems(db, makeClient(api), now, silentLogger, 2);
    expect(n).toBe(2);
    const ids = (db.prepare('SELECT item_id FROM recipe_item ORDER BY item_id').all() as { item_id: number }[]).map((r) => r.item_id);
    expect(ids).toEqual([12958, 13491]);
  });

  it('skips unchanged feeds and does not republish', async () => {
    hour(0, 500);
    await collector.pollOnce();
    now += 1200; // next poll, no new snapshot
    const r = await collector.pollOnce();
    expect(r).toMatchObject({ updated: 0, published: false });
    expect(r.steps.feeds).toBeGreaterThanOrEqual(0);
  });

  it('halts publishing when a snapshot does not match the expected shape', async () => {
    hour(0, 500);
    await collector.pollOnce();
    const at = T0 + H;
    api.setFeed(111, 'commodities', at, Array.from({ length: 10 }, (_, i) => ({ ...auction(i + 1, 2589, 1, 25), unit_price: 'free' as unknown as number })));
    now = at + 600;
    const r = await collector.pollOnce();
    expect(r.published).toBe(false);
    expect(collector.status.halted).toMatch(/failed validation/);
    expect(collector.status.feedErrors['111/commodities']).toBeDefined();
  });

  it('keeps polling other houses when one fails', async () => {
    hour(0, 500);
    api.failNext = { path: /auctions\/114$/, status: 500, times: 99 };
    const r = await collector.pollOnce();
    expect(r.updated).toBe(5);
    expect(collector.status.feedErrors['114/items']).toMatch(/500/);
  });

  describe('client tables', () => {
    const NEXT = '1.60.1.99999';
    const withWago = (wago: ReturnType<typeof fakeWago>) => {
      collector = new Collector({ db, client: makeClient(api), config: { ...config, WAGO_PRODUCT: 'wowf' }, log: silentLogger, now: () => now, fetch: wago.fetch });
    };
    const published = () => dataFileSchema.parse(JSON.parse(readFileSync(join(dir, 'out', 'data.json'), 'utf8')));
    const tableCalls = (calls: string[]) => calls.filter((u) => u.includes('/db2/')).length;

    it('adopts a newer live build that agrees with the API, and publishes from it', async () => {
      const wago = fakeWago({
        builds: [{ version: NEXT }],
        tweak: (s) => {
          s.recipes['9840']![3] = 300; // Arcanite turns gray at 300 now
          s.noVendorValue.push(2589); // and Linen Cloth no longer vendors
        },
      });
      withWago(wago);
      hour(0, 500);
      await collector.pollOnce();
      expect(collector.status.clientTables).toEqual({ build: NEXT, held: null });
      const json = published();
      expect(json.recipes['17187']!.slice(4, 6)).toEqual([275, 300]);
      expect(json.static['2589']!.vendorSell).toBe(0);
      expect(tableCalls(wago.calls)).toBe(10);

      hour(1, 490);
      await collector.pollOnce();
      expect(wago.calls).toHaveLength(11); // checked daily, not every poll
      hour(25, 480);
      await collector.pollOnce();
      expect(wago.calls).toHaveLength(12); // the build list only: nothing newer
    });

    it('holds back a build whose reagents disagree, refetches the API recipes, and keeps the snapshot in use', async () => {
      const wago = fakeWago({ builds: [{ version: NEXT }], reagents: { 17187: { 12359: 2, 12363: 1 }, 3931: { 4364: 3, 2589: 1 }, 7428: { 10938: 1 } } });
      withWago(wago);
      hour(0, 500);
      await collector.pollOnce();
      const { build } = collector.status.clientTables;
      expect(build).not.toBe(NEXT);
      expect(collector.status.clientTables.held).toEqual({ build: NEXT, reasons: [expect.stringMatching(/agree with the API on 2 of 3/)] });
      expect(published().recipes['17187']).toBeDefined(); // still published from the snapshot in use
      expect(getMeta(db, 'recipes_fetched_at')).toBe('0'); // the API side may be the stale one
    });

    it('keeps the snapshot in use when wago fails, and retries in 6 h', async () => {
      const calls: string[] = [];
      withWago({ calls, fetch: (async (u: string) => { calls.push(u); return new Response('down', { status: 503 }); }) as unknown as typeof fetch });
      hour(0, 500);
      const r = await collector.pollOnce();
      expect(r.published).toBe(true);
      expect(collector.status.halted).toBeNull();
      hour(1, 490);
      await collector.pollOnce();
      expect(calls).toHaveLength(1);
      hour(7, 480);
      await collector.pollOnce();
      expect(calls).toHaveLength(2);
    });
  });

  it('writes a nightly backup', async () => {
    const fileDb = openDb(join(dir, 'db.sqlite'));
    const c = new Collector({ db: fileDb, client: makeClient(api), config: (collector as unknown as { deps: { config: CollectorConfig } }).deps.config, log: silentLogger, now: () => now });
    hour(0, 500);
    await c.pollOnce();
    expect(readdirSync(join(dir, 'bk'))).toHaveLength(1);
    fileDb.close();
  });
});
