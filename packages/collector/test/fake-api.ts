// In-process fake of the Blizzard endpoints the collector uses, shaped like the community-
// reported Forever responses. Tests mutate `snapshots` and `lastModified` between polls.

export interface FakeAuction {
  id: number;
  item: { id: number; bonus_lists?: number[] };
  quantity: number;
  buyout?: number;
  unit_price?: number;
  time_left: 'SHORT' | 'MEDIUM' | 'LONG' | 'VERY_LONG';
}

export const HOUSE_INDEX = [
  // 5 x Alliance / Horde / Blackwater, ids as reported by community tools for Alliance.
  ...[110, 111, 112, 119, 123].map((id) => ({ id, name: 'Alliance Auction House' })),
  ...[113, 114, 115, 120, 124].map((id) => ({ id, name: 'Horde Auction House' })),
  ...[116, 117, 118, 121, 125].map((id) => ({ id, name: 'Blackwater Auction House' })),
];

export class FakeApi {
  calls: string[] = [];
  /** `${houseId}/items` or `${houseId}/commodities` -> auctions */
  snapshots = new Map<string, FakeAuction[]>();
  /** Same keys -> unix seconds */
  lastModified = new Map<string, number>();
  failNext: { path: RegExp; status: number; times: number } | null = null;
  ignoreIfModifiedSince = false;
  staticItems = new Map<number, { id: number; name: string; sell_price: number; purchase_price: number; is_stackable: boolean }>();
  /** Items only the Classic Era namespace knows (about 1 in 8 AH items on Forever). */
  classicEraItems = new Map<number, { id: number; name: string; sell_price: number; is_stackable: boolean }>();

  setFeed(houseId: number, feed: 'items' | 'commodities', at: number, auctions: FakeAuction[]) {
    this.snapshots.set(`${houseId}/${feed}`, auctions);
    this.lastModified.set(`${houseId}/${feed}`, at);
  }

  fetch: typeof fetch = async (input, init) => {
    const url = new URL(input instanceof Request ? input.url : String(input));
    this.calls.push(url.pathname);
    const json = (body: unknown, headers: Record<string, string> = {}) =>
      new Response(JSON.stringify(body), { status: 200, headers: { 'content-type': 'application/json', ...headers } });

    if (this.failNext && this.failNext.path.test(url.pathname) && this.failNext.times > 0) {
      this.failNext.times--;
      return new Response('fail', { status: this.failNext.status });
    }
    if (url.hostname === 'oauth.test') return json({ access_token: 'tok', expires_in: 86399 });

    const headers = new Headers(init?.headers);
    if (headers.get('authorization') !== 'Bearer tok') return new Response('unauthorized', { status: 401 });

    const p = url.pathname;
    if (p === '/data/wow/ruleset/index') return json({ rulesets: [{ id: 1, name: 'PvP' }, { id: 2, name: 'Normal' }] });
    if (p === '/data/wow/ruleset/1') return json({ id: 1, name: 'PvP', status: { type: 'UP' } });
    if (p === '/data/wow/ruleset/2') return json({ id: 2, name: 'Normal', status: { type: 'UP' } });
    if (p === '/data/wow/ruleset/1/auctions/') return json({ auctions: HOUSE_INDEX });

    const m = /^\/data\/wow\/ruleset\/1\/auctions\/(\d+)(\/commodities)?$/.exec(p);
    if (m) {
      const key = `${m[1]}/${m[2] ? 'commodities' : 'items'}`;
      const at = this.lastModified.get(key) ?? 1_700_000_000;
      const ims = headers.get('if-modified-since');
      if (!this.ignoreIfModifiedSince && ims && Math.floor(Date.parse(ims) / 1000) >= at) return new Response(null, { status: 304 });
      const snap = this.snapshots.get(key);
      // Real empty houses (Hardcore) omit the auctions key entirely.
      return json(snap ? { auctions: snap } : { id: Number(m[1]), name: 'House' }, { 'last-modified': new Date(at * 1000).toUTCString() });
    }

    if (p === '/data/wow/search/item') {
      const [lo, hi] = JSON.parse(url.searchParams.get('id')!) as [number, number];
      const results = [...this.staticItems.values()].filter((i) => i.id >= lo && i.id <= hi).map((data) => ({ data }));
      return json({ page: 1, pageCount: 1, results });
    }
    const item = /^\/data\/wow\/item\/(\d+)$/.exec(p);
    if (item) {
      const found = url.searchParams.get('namespace') === 'static-classic1x-us' && this.classicEraItems.get(Number(item[1]));
      return found ? json(found) : new Response('not found', { status: 404 });
    }

    const r = this.recipeResponse(p);
    if (r !== undefined) return r === null ? new Response('not found', { status: 404 }) : json(r);

    return new Response('not found', { status: 404 });
  };

  /** Recipe responses by id, shaped like the real ones (verified 2 Dec 2026). */
  recipes = new Map<number, unknown>([
    // Transmute: Arcanite (spell 17187 in the client-table snapshot)
    [9840, { id: 9840, name: 'Transmute: Arcanite', crafted_item: { id: 12360, name: 'Arcanite Bar' }, crafted_quantity: { value: 1 },
      reagents: [{ reagent: { id: 12359, name: 'Thorium Bar' }, quantity: 1 }, { reagent: { id: 12363, name: 'Arcane Crystal' }, quantity: 1 }] }],
    // Coarse Dynamite: a min/max quantity
    [2427, { id: 2427, name: 'Coarse Dynamite', crafted_item: { id: 4365 }, crafted_quantity: { minimum: 1, maximum: 4 },
      reagents: [{ reagent: { id: 4364 }, quantity: 3 }, { reagent: { id: 2589 }, quantity: 1 }] }],
    // Enchant Bracer - Minor Deflect: no crafted item
    [4293, { id: 4293, name: 'Enchant Bracer - Minor Deflect', crafted_quantity: { value: 1 }, reagents: [{ reagent: { id: 10938 }, quantity: 1 }] }],
    // Smelt Copper (Test): not in the client tables, so never published
    [53851, { id: 53851, name: 'Smelt Copper (Test)', crafted_item: { id: 2840 }, crafted_quantity: { value: 1 }, reagents: [{ reagent: { id: 2770 }, quantity: 1 }] }],
  ]);

  private recipeResponse(p: string): unknown | null | undefined {
    const professions: Record<number, { name: string; tier: number; recipes: number[] }> = {
      171: { name: 'Alchemy', tier: 2937, recipes: [9840] },
      202: { name: 'Engineering', tier: 2941, recipes: [2427] },
      333: { name: 'Enchanting', tier: 2940, recipes: [4293] },
      186: { name: 'Mining', tier: 2946, recipes: [53851] },
      2933: { name: 'Test Profession [DNT]', tier: 2934, recipes: [999999] },
    };
    if (p === '/data/wow/profession/index') return { professions: Object.entries(professions).map(([id, v]) => ({ id: Number(id), name: v.name })) };
    let m = /^\/data\/wow\/profession\/(\d+)$/.exec(p);
    if (m) {
      const v = professions[Number(m[1])];
      return v ? { id: Number(m[1]), name: v.name, skill_tiers: [{ id: v.tier, name: v.name }] } : null;
    }
    m = /^\/data\/wow\/profession\/(\d+)\/skill-tier\/(\d+)$/.exec(p);
    if (m) {
      const v = professions[Number(m[1])];
      return v ? { id: v.tier, categories: [{ name: 'All', recipes: v.recipes.map((id) => ({ id, name: `Recipe ${id}` })) }] } : null;
    }
    m = /^\/data\/wow\/recipe\/(\d+)$/.exec(p);
    if (m) return this.recipes.get(Number(m[1])) ?? null;
    return undefined;
  }
}

export const auction = (id: number, itemId: number, qty: number, unit: number, tl: FakeAuction['time_left'] = 'VERY_LONG'): FakeAuction => ({
  id,
  item: { id: itemId },
  quantity: qty,
  unit_price: unit,
  time_left: tl,
});

export const itemAuction = (id: number, itemId: number, buyout: number, tl: FakeAuction['time_left'] = 'VERY_LONG', bonus?: number[]): FakeAuction => ({
  id,
  item: bonus ? { id: itemId, bonus_lists: bonus } : { id: itemId },
  quantity: 1,
  buyout,
  time_left: tl,
});
