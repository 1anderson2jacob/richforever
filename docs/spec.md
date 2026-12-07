# WoW Forever AH Planner — Design Spec

Nov 29, 2026 · Jacob · updated Nov 30, 2026 with decisions made while building phase 1, and Dec 2, 2026 for phase 2a (marked **[impl]**)

## Overview

The planner turns hourly WoW: Forever auction house data into ranked money-making plans, each with click-by-click steps that re-check live prices before you act. It has three parts: a TypeScript collector on a free Linux VM, a tiny Windows sync, and an in-game Lua addon.

**Plan types offered** (every plan shows its strengths, expected profit, capital needed, time needed and risk):

| Plan | Optimizes for | User input |
| --- | --- | --- |
| Quickest X gold | Least real time to reach a gold target | Target, e.g. 100g |
| Most gold by X time | Highest expected profit within a time window | Window, e.g. 3 days |
| Low risk / low capital | Profit with small buy-ins and fast-selling items | Max capital at risk |
| Best gold per hour | Profit per hour of your active play time | Session length |

**What plans may recommend, in any mix:** AH flipping, crafting for profit, farming / gathering, and cross-faction arbitrage through the neutral house.

**Decisions so far**

- Data comes from Blizzard's official Battle.net API, collected 24/7 on a server so the history has no gaps.
- Language: TypeScript (Node) for the collector and sync; Lua for the addon (the only option in-game).
- Region: US by default, configurable.
- Dashboard and price alerts: later phase.
- Delivery: plain files; you run version control and continue in Claude Code.

## Platform facts

Forever uses the retail-style auction house on the 12.1.5 API, with rulesets instead of realms; Blizzard's web API is undocumented for Forever, so the collector must probe and verify shapes at startup. Facts as reported by community sources, checked 29 Nov 2026:

**Blizzard Game Data API**

- Namespaces: `static-forever-{region}`, `dynamic-forever-{region}`, `profile-forever-{region}`; regions us, eu, kr, tw. ([wowdb](http://wowdb.dev/forever-api))
- `/data/wow/ruleset/index` lists rulesets; reported ids 1 PvP, 2 Normal, 3 RP, 4 Hardcore, 15 RP-PvP. ([Blizzard forums](https://us.forums.blizzard.com/en/blizzard/t/wow-forever-auction-api-what-do-the-5-sets-of-auction-house/60822)) **Verified 1 Dec 2026:** the index holds ids only (1, 2, 3, 15); names come from `/data/wow/ruleset/{id}` ("PvP", "Normal", "Roleplay", "Roleplay PvP"). Hardcore (4) returns 404.
- `/data/wow/ruleset/{id}/auctions/` (trailing slash required) returns the house index `{ auctions: [{ id, name }] }`; auctions went live 6 Nov 2026. ([Blizzard forums](https://us.forums.blizzard.com/en/blizzard/t/wow-forever-api-what-works-so-far-plus-a-ts-client/60334))
- `/data/wow/ruleset/{id}/auctions/{house}` returns item auctions; `/data/wow/ruleset/{id}/auctions/{house}/commodities` returns `{ id, item, quantity, unit_price, time_left }`. Both are per house and refreshed about hourly. ([wowdb](http://wowdb.dev/forever-api); per-house commodities path confirmed in goldsmith's source) **[impl]**
- Every ruleset lists the same 15 house ids: 5 sets of Alliance / Horde / Blackwater. One open-source tool maps Alliance ids 110 PvP, 111 Normal, 112 Hardcore, 119 RP, 123 RP-PvP. ([goldsmith](https://github.com/tommyb86/goldsmith)) **Verify this mapping before trusting it.**
- **Verified 1 Dec 2026:** the ids are 110–121 and 123–125. The area-3 houses (112, 115, 118) return no `auctions` key at all, consistent with Hardcore having no live ruleset. Listing counts fit the guessed map (PvP and Normal houses ~130–160k item auctions; RP/RP-PvP ~25–35k; Blackwater 1–17k). The API cannot confirm the map: a snapshot's `ruleset` link just echoes the ruleset id in the request URL. The data is identical whichever ruleset id the URL uses.
- Item feeds: no paging and no cap (one house returned exactly 131,072 = 2^17 auctions, but others return 137–162k). Item refs carry `id`, `context`, `bonus_lists` (one id each), `modifiers` (only type 28). **Verified 1 Dec 2026** by price spread within an item: bonus lists are random suffixes (up to 38 variants per item, variant medians differ ~4× at p50), so they are part of the item key; modifier 28 (34 values shared across hundreds of items) and `context` do not change value and are ignored. **[impl]**
- House names carry the faction ("Alliance…", "Horde…", anything else is Blackwater). The n-th house of each faction, ordered by id, belong to the same ruleset ("area" n). **[impl]**
- Static item data: `/data/wow/search/item?id=[a,b]&_pageSize=1000` returns up to 1000 items per call with `sell_price`, `purchase_price`, `purchase_quantity`, `is_stackable`. There is no stack size, and a purchase price is set on most items whether or not a vendor sells them. **[impl]**
- About 1 in 8 AH items (mostly old-world greens and blues) is missing from `static-forever-us` (search and direct lookup both 404). `static-classic1x-us` (Classic Era) has them and matches Forever where both have an item; `static-classic-us` and retail give different vendor prices. The collector falls back to Classic Era. **Verified 1 Dec 2026.**
- Existing open-source TypeScript client with Forever support: blizzard\_api (Deno, Node, Bun). ([Blizzard forums](https://us.forums.blizzard.com/en/blizzard/t/wow-forever-api-what-works-so-far-plus-a-ts-client/60334)) Not used: the collector needs only five endpoints and a streaming body, so it has its own ~150-line client. **[impl]**

**Profession data (verified 2 Dec 2026)** **[impl]**

- Blizzard API (`static-forever-us`): `/data/wow/profession/index` → 12 professions (+ a "Test Profession [DNT]" to ignore); each has one skill tier (`/data/wow/profession/{id}/skill-tier/{tier}`, listed as 1–75) with categories of recipes; 2,495 recipes total. `/data/wow/recipe/{id}` gives `crafted_item`, `reagents [{reagent:{id}, quantity}]`, `crafted_quantity`; no cooldown, source or skill-up data. Forever changed recipes from classic (e.g. Runed Copper Rod needs Mote of Magic, item 247786), so never assume classic data.
- Recipe items (item class "Recipe") have `preview_item.spells[].spell.id` (the taught spell, e.g. 17187), `preview_item.requirements.skill.level` (e.g. Alchemy 275) and optional `requirements.reputation`. A recipe with a recipe item is item-taught; without one, trainer-taught. **[impl] Checked 3 Dec 2026:** the item search with `item_class.id=9` finds 1,972 recipe items (results stop at 1,000 per query, so id ranges are split), many of them Season of Discovery spell notes. Item search results carry neither field; the item's own endpoint gives the skill level for all of them, but the taught spell for only about 1 in 9 (211). The client tables have it for every one: `ItemXItemEffect` (ItemID, ItemEffectID) joined to `ItemEffect` rows with `TriggerType` 6 (learn spell), whose `SpellID` is the recipe spell (Recipe: Elixir of the Mongoose 13491 teaches 17571). The wago snapshot carries that map (`recipeItems`, 2,044 items).
- Client game tables (DB2) for Forever are on wago.tools as product `wowf` (build 1.60.1.71139, 25 Nov 2026), CSV at `https://wago.tools/db2/<Table>/csv?build=<build>`. `SkillLineAbility.ID` equals the API recipe id; it gives `Spell` (in-game spell id), `SkillLine`, `TrivialSkillLineRankLow/High` (green/gray thresholds), `AcquireMethod` (0 normal 2503, 1 auto-learned 33, 3 other 15). `SpellCategories.Category` + `SpellCooldowns.CategoryRecoveryTime` give shared cooldowns: category 310 "Transmute - Alchemy" = Arcanite (47 h), Legionite (spell 1317279), the elemental transmutes and Refined Scale of Onyxia; Mooncloth has its own 95 h; Iron to Gold and Mithril to Truesilver their own 1 h. **[impl]** `pnpm --filter @fahp/collector snapshot:wago` (pinned build in `scripts/snapshot-wago.ts`) writes `src/static/wowf-recipes.json`: per recipe id, `[spell, skillLine, yellow, gray, cooldown s, cooldown category]` for the 12 professions (2,667 rows, 85 KB). 2,494 of 2,495 API recipes join; the miss is "Smelt Copper (Test)". `TrivialSkillLineRankLow` is where a recipe turns yellow and `High` where it turns gray (Elixir of Minor Strength 55 / 95, Arcanite 275 / 290); green is the midpoint, the classic rule (verify in game). `MinSkillLineRank` is 1 everywhere, so the orange (learn) level is not in the tables. Two spells are taught by identical recipes in two professions (Synthetic Gordok Ogre Suit: Tailoring and Leatherworking; Obsidian Reaver twice in Blacksmithing).
- **[impl]** Recipe API shapes, all 2,495 surveyed: 183 have no `crafted_item` (180 enchants, 3 engineering), 9 explosives give `crafted_quantity: { minimum, maximum }` (the file carries the mean), every reagent quantity is an integer.
- Not available anywhere in client/API data: vendor inventories, drop sources, trainer costs. Plan: the addon records trainer and merchant windows it sees; unseen sources stay "item-taught, source unknown".

**In-game client**

- Interface version 16001; Mainline auction UI on the 12.1.5 API set.
- AH purchases arrive by mail, not in your bags (user, 2 Dec 2026). The post window offers 8 / 24 / 48 h (default 8 h). ([wowforeveraddons](https://wowforeveraddons.com/addons/auctionator))
- Removed globals include `GetItemInfo`, `GetItemQualityColor`, `GetDetailedItemLevelInfo`, `GetItemIcon`, `GetMouseFocus`, `MouseIsOver`, `InterfaceOptionsFrame_OpenToCategory`. Use the `C_Item` namespace and the modern Settings API. ([Auctioneer-Forever](https://github.com/NoobyGains/Auctioneer-Forever))
- Full in-game scans are heavily throttled. ([mmonster](https://mmonster.co/wow-forever/guides/addons/professions-and-gold))
- **AH queries, verified in game 2 Dec 2026 [impl]:** `C_AuctionHouse` has `SendSearchQuery`, `MakeItemKey`, `GetCommoditySearchResultInfo`, `GetNumCommoditySearchResults`, `GetCommoditySearchResultsQuantity`, `HasFullCommoditySearchResults`, `StartCommoditiesPurchase`, `PostCommodity`, `CalculateCommodityDeposit` (nil away from the AH), `PlaceBid`, `PostItem`. All queries go through one throttled message queue (events `AUCTION_HOUSE_THROTTLED_MESSAGE_QUEUED / SENT / RESPONSE_RECEIVED / DROPPED`, `AUCTION_HOUSE_THROTTLED_SYSTEM_READY`). The default UI's search box sends a browse query (`AUCTION_HOUSE_BROWSE_RESULTS_UPDATED`; `GetBrowseResults()` rows carry `itemKey`, `totalQuantity`, `minPrice`). Clicking a commodity row calls `SendSearchQuery(itemKey, {}, false)` (no sorts, separateOwnerItems false), answered by `COMMODITY_SEARCH_RESULTS_RECEIVED` then `COMMODITY_SEARCH_RESULTS_UPDATED(itemID)`. **`SendSearchQuery(..., true)` is sent but never answered, and the unanswered message blocks the whole queue, the default UI included, until the client restarts** (`/reload` and closing the AH do not clear it). The same happened with `SendSearchQuery(itemKey, {}, false)` (the window's exact arguments, captured with a hook) and with `SendBrowseQuery`, both sent from addon code: `SENT`, never answered. **Conclusion (superseded 3 Dec 2026, see the next item): on Forever, AH queries started from addon (tainted) code are not answered;** only the AH window's own, untainted calls are. Consistent with the client's API documentation (build 71139, [Gethe/wow-ui-source](https://github.com/Gethe/wow-ui-source) branch `forever`): the query, purchase and post functions are `SecretArguments = "AllowedWhenUntainted"`, and `StartCommoditiesPurchase`, `PostCommodity`, `PlaceBid` also `HasRestrictions`. Auctioneer-Forever likewise never starts a query: it reads results of searches the user makes in the window, plus `RequestMoreBrowseResults` (unflagged). Reading results (`GetBrowseResults`, `GetCommoditySearchResultInfo`, events) works from addon code. Writing the search box from addon code (`AuctionHouseFrame.SearchBar.SearchBox:SetText`) taints it: the window's own Search then hangs too. **What works:** an item link printed to chat by the addon, shift-clicked by the user with the AH open and no chat input active. Blizzard's `ChatFrameUtil.InsertLink` puts the item name in the search box (`AuctionHouseFrame:SetSearchText`, Buy tab only), and the window's Search button is answered (verified 2 Dec 2026, Copper Bar, fresh client). So the addon must copy the UI's arguments exactly, send one query at a time, and time out with a clear message. `MakeItemKey(3575)` equals the browse result's key (item level 30, suffix 0).
- **AH queries from addon code do work, verified in game 3 Dec 2026** (correcting the item above), with Auctionator 356 (interface 16001), whose queries are all addon code: its summary full scan (`SendBrowseQuery` with an empty search string, then `RequestMoreBrowseResults` until `HasFullBrowseResults()`) finished with 10,908 items; its replicate full scan (`C_AuctionHouse.ReplicateItems()`, then `REPLICATE_ITEM_LIST_UPDATE`, `GetNumReplicateItems`, and per index `GetReplicateItemInfo` / `GetReplicateItemLink` / `GetReplicateItemTimeLeft`) finished with 10,876; and its Selling tab's item search (`SendSearchQuery(itemKey, sorts, true)`, the call that hung on 2 Dec) loaded listings. Its saved data also shows scans of 13k–17k items on 28–30 Nov. Replicate returns every auction (count, buyout, owner, item id, link), the same depth as the API snapshot. What Auctionator does that the 2 Dec tests did not: it sends one query at a time, only while `C_AuctionHouse.IsThrottledMessageSystemReady()` is true (otherwise it waits for `AUCTION_HOUSE_THROTTLED_SYSTEM_READY`); it searches an item only once `C_AuctionHouse.GetItemKeyInfo(itemKey)` returns data, because "SendSellSearchQuery and SendSearchQuery will often ignore any search requests" for keys not yet in the client's cache; and it re-searches when results come back empty or partial with quantity 0. The likely cause of the 2 Dec failures: the first query was sent for an uncached key and hung, and every later test ran on that blocked queue. `SecretArguments = "AllowedWhenUntainted"` concerns secret values passed as arguments, not who may call: `GetCommoditySearchResultInfo` carries it too and works from addon code. Auctionator allows one replicate scan per 15 min and skips rows whose item no longer exists (`C_Item.DoesItemExistByID`), loading item data first for rows with `hasAllInfo` false. Not yet tested: the same calls from this addon's own code.
- WoW runs Lua 5.1: one function may hold at most 2^18 constants, so a multi-megabyte data table written as one constructor fails to load ("constant table overflow"). See Data file. **[impl]**

**Hard addon limits (by design, not workarounds)**

- No network access. New data files load only on login or `/reload`; between them, a scan at the AH refreshes that house's listings (Phase 2s). **[impl]** The plan window's **Reload data** button reloads the UI to load the newest file the sync wrote (3 Dec 2026; the user asked for a sync button, which an addon can't do). A data file can be up to ~11 h old at login after the computer slept (verified 3 Dec 2026: launchd ran the first 15-minute sync about 6 minutes after wake, and the game was started in between); the user chose to reload by hand rather than add a run-at-game-start trigger.
- AH queries work only while the AH window is open.
- Buying, posting and cancelling require a hardware event (your click or keypress). The addon guides; it never automates.

## Architecture

```
 Blizzard Game Data API
          │  OAuth client credentials, hourly snapshots (If-Modified-Since every 20 min)
          ▼
 ┌──────────────────────────┐      HTTPS, Bearer SYNC_TOKEN, ETag       ┌────────────────────┐
 │ Collector (VM, Docker)   │ ───────────────────────────────────────▶ │ Windows sync (.exe)│
 │ SQLite history, metrics, │   /v1/addon-data.lua  (/v1/data.json      │ Task Scheduler,    │
 │ publishes data file      │    for the future dashboard)              │ atomic file write  │
 └──────────────────────────┘                                           └─────────┬──────────┘
                                                                                  │ ForeverAHData.lua
                                                                                  ▼
                                                                       ┌────────────────────┐
                                                                       │ Addon (in game)    │
                                                                       │ loads at login,    │
                                                                       │ plans + live checks│
                                                                       └────────────────────┘
```

Only the collector talks to Blizzard and holds the API key; the sync and addon just consume its file.

| Part | Stack |
| --- | --- |
| Collector | Node 22 LTS, TypeScript, `better-sqlite3`, `stream-json`, `zod`, built-in `fetch`, esbuild bundle, Docker Compose + Caddy |
| Windows sync | TypeScript bundled with esbuild, compiled to one `.exe` (Node single-executable app), Task Scheduler |
| Addon | Lua 5.1, interface 16001, no external libraries required |
| Tests | Vitest for TypeScript; plain Lua 5.1 runner for the planner (LuaJIT works locally) |

TypeScript over Python: neither has a real edge for this workload (I/O-bound polling, light math). TypeScript lets the future dashboard share types with the collector.

## Repository layout

One monorepo holds every part, because the collector and addon share the data-file contract and should change together in one commit.

```
richforever/
├── packages/
│   ├── shared/       # data-file schema (zod), format version, Lua writer, vendor items, fixtures
│   ├── collector/    # TypeScript, runs on the VM
│   └── sync/         # TypeScript → Windows .exe
├── addon/
│   └── ForeverAHPlanner/   # the folder that ships to AddOns
│       └── tests/          # pure-Lua tests + generated fixture
├── deploy/           # collector.Dockerfile, docker-compose.yml, Caddyfile, .env.example, setup-vm.sh
├── docs/spec.md      # this design spec
├── scripts/          # lua-test.sh
├── CLAUDE.md         # conventions + pointers for Claude Code
└── .github/workflows/
    ├── ci.yml               # typecheck + Vitest + Lua tests + luacheck on every push
    ├── release-addon.yml    # tag addon-v*     → zip of the addon folder
    ├── release-sync.yml     # tag sync-v*      → .exe on GitHub Releases
    └── deploy-collector.yml # tag collector-v* → Docker image to GHCR
```

- pnpm workspaces link the TypeScript packages; `collector` and `sync` import from `shared`. `shared` exports its TypeScript source directly; esbuild bundles it into the collector and sync, so there is no separate build step. **[impl]**
- Tag prefixes let each part version and release independently.
- Addon releases contain only the addon folder, without `tests/` and without a data file (so an addon update never overwrites synced data). Publishing to CurseForge or Wago later needs no restructure.
- The data-file format version lives in `shared`; the addon refuses a newer major version and shows "update the addon" instead of misreading data.
- If the addon is ever published and needs its own issues, split it out with `git subtree split` and keep developing here.

## Collector

The collector polls every US Forever house hourly, keeps compact per-item history in SQLite, infers sale rates by diffing snapshots, and publishes one data file per run.

**Polling**

1. Get an OAuth token (client credentials) from `oauth.battle.net`; cache it until expiry; refresh once on a 401.
2. Read the ruleset index and the house index. Map houses to keys (below). Cache the map; re-read daily; on failure keep the last map stored in SQLite.
3. Every 20 minutes, request each house's item and commodity feeds with `If-Modified-Since`. A 304, or a `Last-Modified` no newer than the stored one, skips the download, so each new hourly snapshot is caught within 20 minutes.
4. Stream-parse the JSON (`stream-json`): responses can exceed 10 MB, and the free VM has 1 GB RAM.
5. Retry with backoff on 429 / 5xx / network errors (honoring `Retry-After`, 5 attempts). Log and skip a feed on repeated failure; never block the others (3 feeds in flight).

**House mapping [impl]**

Houses are grouped by faction and ordered by id; area n of each faction gets the n-th ruleset of `AREA_RULESETS` (default `pvp,normal,hardcore,rp,rp-pvp`, matching goldsmith's Alliance ids). `HOUSE_MAP` pins any id to a key. Two houses mapping to one key is an error. `pnpm --filter @fahp/collector probe` prints the index and the guessed map for verification. Auction URLs use one ruleset id (`API_RULESET_ID`, default the first in the index), since every ruleset lists the same houses.

**Storage (SQLite via `better-sqlite3`, WAL)**

- `house`: id, name, faction, area, ruleset, key.
- `snapshot`: house, feed (`items`/`commodities`), fetched\_at, last\_modified, auction count, item count, invalid count, diffed\_seconds (interval covered by sale inference, 0 if none).
- `item_hour`: house, item key, hour, min buyout, p10/p25/median, market value, quantity, listing count. Prices are copper per unit, NULL when nothing had a buyout. Item key = item id, or `id:bonus.lists` (sorted) / `id:p<species>` where those change the item.
- `sales_hour`: house, item key, hour, sold, ambiguous, events.
- `item_day`: daily rollup of both, kept forever. Hourly rows kept 30 days.
- `listing_state`: the previous snapshot's auctions per house and feed (id, item key, quantity, time left, first seen), gzip, used only for diffing; overwritten each run.
- `static_item`: name, quality, vendor sell, purchase price, stackable.
- `recipe` **[impl]**: API recipe id, profession, name, crafted item (0 if none), quantity, reagents (JSON). Refetched weekly in full (about 2,500 requests, under a minute) and replaced in one transaction; a failed or mis-shaped refresh keeps the stored set, logs, and retries a day later without halting price publishing.
- Raw JSON is never kept, so disk stays small (estimate under 2 GB/year; confirm after week one).
- Nightly `db.backup()` to `BACKUP_DIR`, keeping 7. Copying backups off the VM is still to do (see roadmap).

**Sale-rate inference**

An auction that disappears between snapshots while it provably still had time left cannot have expired, so it counts as probably sold. A stack whose quantity shrank was partly bought. **[impl]** details:

- "Provably had time left" takes the larger of two lower bounds: the time-left bucket at the previous snapshot (SHORT 0, MEDIUM 30 min, LONG 2 h, VERY\_LONG 12 h) and survival (bucket at first sight minus time elapsed since). With hourly snapshots, LONG and VERY\_LONG vanishings count; MEDIUM ones count when survival proves enough time.
- Other vanishings are "ambiguous" (mostly expiries) and form the sell-through denominator.
- Gaps over 3 hours are not diffed.
- A snapshot with under half the previous auctions (when the previous had 500+) is stored but not diffed: it is far likelier a partial or empty API response than a market event, and diffing it would count every vanished long auction as sold.
- Published per item (14-day window): `soldPerDay` = sold / covered days × `SOLD_DISCOUNT`; `sellThru` = discount × sold / (sold + ambiguous); `conf` = min(1, covered hours / 168) × (1 − e^(−events/10)).

Cancellations and undercut-relists inflate sales, so treat them as an upper bound and discount by a tunable factor (start at 0.7).

**Derived metrics per item per house**

- Market value: take the cheapest 15% of supply, extend toward 30% while the next price is within 20% of the previous, then take the quantity-weighted median. **[impl]**
- `mvMed`: median of the hourly market value over the last 72 hours. **[impl]** Added after the first real data showed sold-out markets: Coal on Roleplay Alliance had 254 sales a day but only a 2g listing left in the latest snapshot, so `mv` was 2g. The planner prices sales at the lower of the two.
- Order-book depth: `p10` and `p25` of the latest snapshot (quantity-weighted), so the planner can size buys. **[impl]**
- Trend: mean market value of the last 3 days vs the 14-day mean, percent (needs 4+ days).
- Volatility: coefficient of variation of daily market value over 14 days (needs 3+ days).
- Daily volume and sell-through, with confidence (above).
- Time-of-day pattern: best UTC hours to sell, by sales per covered hour over 30 days, for items with 20+ sale events. Weekday pattern: later.
- Cross-house spread: same item in Alliance, Horde and Blackwater (the addon computes it from the houses in the file).
- Static data: vendor sell price, vendor buy price (only for items in `shared/src/vendor-items.ts`), stackable, from `static-forever-us`, cached. Stack size comes from the client in game (`C_Item.GetItemMaxStackSizeByID`). **[impl]**

**Shape checks**

Every response is validated with zod. More than 1% of auctions in a snapshot failing validation rejects that snapshot (nothing is written) and halts publishing for the run; `/healthz` reports it. The item fields seen on auctions are logged once at startup to spot value-changing fields.

**Config (`.env`)**

`BLIZZARD_CLIENT_ID`, `BLIZZARD_CLIENT_SECRET`, `REGION=us`, `RULESETS=all`, `PUBLISH_HOUSES`, `AREA_RULESETS`, `HOUSE_MAP`, `API_RULESET_ID`, `POLL_MINUTES=20`, `HOURLY_RETENTION_DAYS=30`, `SOLD_DISCOUNT=0.7`, `DB_PATH`, `OUTPUT_DIR`, `BACKUP_DIR`, `BACKUP_KEEP=7`, `SYNC_TOKEN` (≥ 24 chars), `PORT=8080`, `LOG_LEVEL`. See `deploy/.env.example`.

## Data file

Each run the collector writes `ForeverAHData.lua`, a plain Lua file the addon loads at login. It holds only the houses in `PUBLISH_HOUSES` plus the Blackwater house of each of their rulesets, and only items with a market in the last 14 days, to keep it small (target under 3 MB; ~60k item rows is about 3.3 MB).

Logical content (the JSON form at `/v1/data.json` is exactly this):

```lua
FAHP_Data = {
  version = 1,                   -- major; the addon refuses a newer one
  minor = 0,                     -- additive changes
  generatedAt = 1764470400,      -- unix seconds
  region = "us",
  historyDays = 9,               -- "learning" badge below 3
  itemFields = { "mv", "min", "qty", "soldPerDay", "sellThru", "trendPct", "vol", "conf", "p10", "p25", "mvMed" },
  recipeFields = { "item", "qty", "reagents", "skillLine", "yellow", "gray", "cooldown", "cdCategory" },
  houses = {
    ["normal-alliance"] = {
      id = 111, ruleset = "normal", faction = "alliance", cut = 0.05,
      snapshotAt = 1764468000,
      items = {
        -- [itemKey] = { mv, min, qty, sold/day, sellThru, trend%, vol, conf, p10, p25, mvMed }
        ["2589"] = { 28, 25, 532, 410, 0.62, -4, 0.11, 0.9, 26, 27, 28 },
      },
      hourly = { ["2589"] = { 19, 20, 18, 21 } },  -- best UTC hours to sell, best first
    },
  },
  static = { ["2589"] = { vendorSell = 13, vendorBuy = 0, stackable = true } },
  recipes = { -- spellId = { item, qty, { [reagentItem] = qty }, skillLine, yellow, gray, cooldown, cdCategory }
    ["17187"] = { 12360, 1, { ["12359"] = 1, ["12363"] = 1 }, 171, 275, 290, 169200, 310 },
  },
  recipeItems = { -- minor 2: recipe item = { spellId it teaches, skill level to learn it }
    ["12958"] = { 17187, 275 },
  },
}
```

- **[impl] Physical layout:** the file first assigns the header with empty `houses`/`static`/`recipes`, then fills each large map in chunks of 2000 entries, each chunk inside its own function (`do local t = … local function fill() t["2589"]={…} … end fill() end`). That keeps every function far below Lua 5.1's constant limit (and LuaJIT's 2^16, used in tests). A test proves an unchunked 60k-item file fails and the chunked one loads.
- Arrays instead of named fields per item cut size roughly in half; `itemFields` is the header row, and the addon reads positions by name from it.
- All prices in copper per unit, matching Blizzard. `cut` is per house (5% faction, confirmed by the user 3 Dec 2026; 15% Blackwater, community-reported, to confirm).
- `recipes` **[impl]** (minor 1): every profession recipe from the API, keyed by the spell id the client uses, joined with the DB2 snapshot (see Profession data). Published whether or not its items trade, since crafting plans need soulbound outputs and vendor reagents too. About 2,490 recipes, 170 KB.
- **Minor 1 [impl]:** item fields `p10`, `p25`, `mvMed` appended; recipe fields after `reagents` appended; `recipeFields` header. All additive: an addon from minor 0 reads fields by name and ignores the rest.
- **Minor 2 [impl]** (3 Dec 2026): `recipeItems`, recipe item id → `{ spellId, skill level }`, for items that need a profession skill and teach a published recipe (about 1,810). The collector searches item class 9 weekly (with the recipe refresh, its own retry), looks up each new item that the client-table snapshot says teaches a profession recipe (`recipe_item` table; about 1,840 lookups the first time, 35 s), and takes the taught spell from the API when it names one, else from the snapshot. Its prices are the AH listings already in `houses`. Optional in the schema: older files have none.
- The schema lives in `packages/shared/src/schema.ts`; the collector validates its own output before writing.

## Sync (Windows and macOS)

The sync is a small Node script, run every 15 minutes and at logon. It holds no logic. **[impl]** On Windows it ships as a single `.exe` (Node single-executable app) scheduled by Task Scheduler. On macOS it runs the bundled script with Node (`node packages/sync/dist/fahp-sync.cjs`) from a launchd agent (`~/Library/LaunchAgents/com.richforever.fahp-sync.plist`). Both machines sync independently from the same server.

1. `GET https://<server>/v1/addon-data.lua` with header `Authorization: Bearer <SYNC_TOKEN>` and `If-None-Match` (ETag).
2. On 200, check the body looks like a data file (`FAHP_Data = {` line, ends in a newline), write it to a temp file in the same folder, then atomically rename over `<WoW>/_forever_/Interface/AddOns/ForeverAHPlanner/Data/ForeverAHData.lua` (retrying briefly if Windows has it locked). macOS: `/Applications/World of Warcraft/_forever_` (verified 2 Dec 2026).
3. Never write while WoW is mid-load: the rename is atomic, so a half-written file is impossible.
4. A `setup` command finds the WoW folder (any `_*forever*_` folder under common install roots), asks for server URL + token, runs a test sync, and registers the schedule. **[impl]** Windows: the task runs `conhost.exe --headless fahp-sync.exe run` so no console window flashes; the at-logon task needs an admin prompt and is optional. macOS: a launchd agent with `StartInterval` 900 and `RunAtLoad`. `fahp-sync uninstall` removes the schedule.
5. Config and `sync.log` live in `%APPDATA%\ForeverAHPlanner\` (Windows) or `~/Library/Application Support/ForeverAHPlanner/` (macOS). `fahp-sync status` prints them.

The server serves the file over HTTPS (Caddy with automatic Let's Encrypt, or a free Cloudflare Tunnel if you'd rather not open ports). The collector compares the token in constant time and serves `304` when the ETag matches.

## Addon

The addon (`ForeverAHPlanner`, interface 16001) detects everything it can about your account, builds the four plans, and walks you through one step at a time, re-checking live prices before each buy or post.

**Phase 1 [impl]:** loads and checks the data file (version, age, learning), resolves the character's faction house + Blackwater, `/fahp status`, `/fahp ruleset <name|auto>`, `/fahp reset`.

**Phase 2b design (decided 2 Dec 2026, from the AH findings above): guide, don't drive.** The addon cannot start AH queries, buy or post. The step panel shows the current step and prints its item as a chat link; you shift-click it and press the window's Search; when the window loads listings the panel reads them and checks the step's assumption (max buy price and quantity, or post price floor), replanning if it fails; you buy and post with the window's own buttons, and the panel follows purchase and auction events to advance. The Buy / Post / Cancel buttons in the step-types table become instructions, not buttons. **Revisit (3 Dec 2026):** the premise that the addon cannot start AH queries was wrong (see "AH queries from addon code do work"). The step panel now opens the step's item in the window on a click (Phase 2s, "Show in the AH"). Buying, posting and cancelling still need your click.

**Phase 2b [impl]** (built 2 Dec 2026; awaiting the in-game check): the plan window's **Follow** button starts following the selected plan (on that plan's tab it then reads **Stop**, and the summary shows how many steps are done; following another plan replaces it) (`Planner/Run.lua`, saved per character as `chars[key].run`, so `/reload` keeps your place). Steps run in plan order (a step is ready when the steps it depends on are done), which batches all buys at an AH before its posts. That is deliberate, against "start clocks first": **AH purchases arrive by mail on Forever** (user, 2 Dec 2026), so posting each item right after buying it would cost a mailbox trip per item. Buy everything, empty the mailbox once, then post. **The panel follows what you do** (user's suggestion, 2 Dec 2026; narrowed 3 Dec 2026): picking an item on the Sell tab (the window's display mode is `CommoditiesSell` / `ItemSell`) that has a ready post step at this house makes that step current (`Run.Focus`), and buying an item that has a ready buy step here makes that step current and counts the purchase; plan order resumes when it's done. So you can post what you've already collected while other buys remain, or buy in any order. **Looking doesn't move you** (3 Dec 2026, the user: opening a later step's item from the panel's link and selecting it switched steps): listings loaded on the Buy tab for another ready step's item leave the current step alone; that step gets its live check (shown when you browse to it, above "You're on step N"), and the panel notes "X is for step N: buy it and the panel moves there." An item never has a buy and a post ready at once (the post waits for its buy). An item whose next step can't be done here says where it belongs instead ("Goldthorn is for step 14: post it at the Blackwater AH", "… sell it to a vendor", "… after step 3"; added 2 Dec 2026 when Goldthorn opened on the Alliance Sell tab showed nothing). A travel step lists what to take: posts waiting at the destination whose items are bought. The step panel (`UI/StepPanel.lua`) opens docked to the right of the auction window on `AUCTION_HOUSE_SHOW` (without a plan it says to press Follow; added after the first in-game test, where that step wasn't obvious), beside a vendor for a vendor step, or anywhere with `/fahp step`; it has Link (print the step again), Done, Skip and Stop. Each step is printed to chat once per session and again on every AH open, with its item link and the hint "shift-click, press Search, click the item".
- **Which house:** from the auctioneer: `UnitFactionGroup("npc")` equal to yours means your faction house, anything else (goblins return nil) Blackwater. A step at the other house shows "this step is at X; you're at Y" and is not checked. A travel step finishes when you open an auctioneer on the right side.
- **Live check** (`Planner/Live.lua`, pure): on `COMMODITY_SEARCH_RESULTS_UPDATED(itemID)` / `ITEM_SEARCH_RESULTS_UPDATED(itemKey)` for the current step's item, read the loaded rows (`GetCommoditySearchResultInfo`: `unitPrice`, `quantity`, `numOwnerItems`, verified in game 2 Dec 2026; `GetItemSearchResultInfo`: `buyoutAmount / quantity`, `containsOwnerItem`, `itemLink`), your own units left out. Item rows are matched to the step's key by the bonus ids in their link (verified 2 Dec 2026: Scalping Tomahawk of the Monkey links carry bonus 12721, the same id the API's `bonus_lists` gives; `ItemKey.itemSuffix`, 14455 here, is a different numbering and is ignored); when none match, all rows are used and the panel says variants were mixed. **Buy:** units at or below the step's max price and the exact cost of the cheapest ones (what the window's buy dialog will show); fewer than planned lowers the step's target, but only on the first look, before anything is bought: after a purchase the window reloads the listings, sometimes before the purchase is counted and sometimes part-way, and retargeting on that ended a step early in game (2 Dec 2026). Later looks only report ("nothing more at or below X. Press Done when finished"). None at all shows "cheapest is X, above your max" and suggests Skip. A step that finishes by itself prints "Step N done: bought n". **Post:** lowest other listing − 1c, within [0.9 × value, value] (the planner's rule); fails when undercutting would go below the step's break-even (`minPrice`), and then suggests holding (Skip keeps the items) or posting at break-even. Shows the real 24 h deposit from `CalculateCommodityDeposit(itemID, 2, qty)`.
- **Progress:** a buy counts purchase signals for the step's item, or units gained in bags if that is more. `COMMODITY_PURCHASED` did not fire for a purchase on Forever (2 Dec 2026), so the addon listens to what the AH window itself uses (**verified 2 Dec 2026:** both `COMMODITY_PURCHASE_SUCCEEDED` and the won notification fire on a commodity purchase, and so does `AUCTION_HOUSE_PURCHASE_COMPLETED`, with an auction id not in the read listings, so it is ignored; the window's reload after a purchase first reports 0 rows, partial): `COMMODITY_PURCHASE_SUCCEEDED` (no payload; item and quantity read from `AuctionHouseFrame.BuyDialog.itemID / .quantity`, set by the dialog's `SetItemID`), `AUCTION_HOUSE_SHOW_COMMODITY_WON_NOTIFICATION(name, quantity)` (the "You won an auction" message; matched by item name), `AUCTION_HOUSE_PURCHASE_COMPLETED(auctionID)` (non-commodities; quantity from the listings read), plus `COMMODITY_PURCHASED` and `ITEM_PURCHASED`. Each signal keeps its own count and the largest counts, so one purchase reported twice isn't double-counted. Events are registered one by one under `pcall`; `/fahp debug` lists any the client rejects. A post counts units lost from bags (`C_Item.GetItemCount`, re-read on `BAG_UPDATE_DELAYED`) while the AH is open, a vendor sale units lost while a merchant is open. A post step with fewer units in your bags than it needs says to collect your purchases from the mailbox. Reaching the target finishes the step. A buy that ends short caps the steps that sell its items; skipping a buy skips them. Done on a buy with nothing tracked trusts you (full quantity).
- **Replan** on the followed plan's tab rebuilds the plans and switches the run to the new plan (`Run.Replan`, user's request 2 Dec 2026): a buy you started counts as bought; post and vendor steps for items already bought carry over (faction-house ones and vendor sales first, Blackwater posts after the new plan's trip, adding a trip if it has none); finished steps are dropped. **No automatic replans** (decided with the user 2 Dec 2026: replacing the steps you are working through is confusing, and plans swing between replans while sale data is thin). Instead the panel suggests one, in yellow on its last line ("Replan suggested: … Menu > Replan."), for the first that applies (`Run.ReplanReason`): a newer data file than the plan was built from, a skipped buy (its gold is unused), or over 20% and at least 1g more gold than at the start (sales, gold made elsewhere; less gold is expected). Runs remember `dataAt` and `goldAt` when made. A finished plan says "Menu > Replan for a new one". **Skipped buys stay out of new plans** (2 Dec 2026: Silver Ore skipped as over its max came straight back on Replan, because the data file still showed the gone listings): Skip on a buy records `chars[key].skipped["key@house"]` = now; plans leave that buy out (`env.skip`) until a data file generated after the skip loads, then the entry is dropped. A failed live check still changes only that step and its dependents; a full replan around everything in your bags needs bag detection (2c).
- **Speed** (opening the plan window froze the game for seconds, 2 Dec 2026): plans scanned all ~20,000 items once per selling window (up to six). `Candidates.Shortlist` now runs the window-independent checks once (about a dozen survive) and each window evaluates only those: 1.03 s → 0.10 s for all four plans on the real file (LuaJIT with the JIT off, closer to the game's Lua 5.1), identical candidates. `ns.BuildPlans` also reuses the last plans while the data file, house, gold and settings are unchanged; Replan always rebuilds.
- **Watchdog:** if the AH sends a throttled message (`AUCTION_HOUSE_THROTTLED_MESSAGE_SENT`) and no `..._RESPONSE_RECEIVED` follows within 20 s, the addon says once per AH visit that searches may be jammed and a client restart clears it.
- `/fahp debug` prints the detected AH side and each results event (row count, all loaded or not), for checking these in game.
- Plan steps now also store `value` (the sink's market value, post steps) and `avgBuy` (buy steps).

**Phase 2s [impl]: AH scan** (built and verified in game 3 Dec 2026). `/fahp scan`, or **Scan the AH** in the step panel's Menu, with an auction window open, runs a full scan of that house the way Auctionator's replicate scan does (see "AH queries from addon code do work"): wait until `IsThrottledMessageSystemReady()` (else for `AUCTION_HOUSE_THROTTLED_SYSTEM_READY`), call `ReplicateItems()`, and on `REPLICATE_ITEM_LIST_UPDATE` read every auction (`GetReplicateItemInfo` / `GetReplicateItemLink`, index from 0) 500 per frame. Auctions whose item data the client lacks (`hasAllInfo` false, no link) are asked for (`C_Item.RequestLoadItemDataByID`, once per item) and re-read every 0.5 s for up to 15 s; those still missing, and items that don't exist (`C_Item.DoesItemExistByID`), are left out and counted. Each auction is keyed like the collector (`id`, `id:bonus.lists` from the link, `id:p<species>` from a `battlepet:` link) and priced at buyout / quantity rounded (0 = bid-only). `Planner/Scan.lua` (pure) computes per item exactly what the collector publishes from a snapshot: min, quantity, `p10`, `p25`, market value (the same algorithms, ported). The result is saved per house key in `ForeverAHPlannerDB.scans` (`{ at, auctions, items, data }`; `data` is one string, a line `key=min,qty,p10,p25,mv` per item, so the saved variables add one constant per house however big the scan; about 300 KB for the Alliance house). **How plans use it:** while a house's scan is newer than the data file's `snapshotAt` for that house, the planner sees that house with the scan's listings laid over the file (`Scan.Overlay`): every item keeps its sale figures from the file (sold per day, sell-through, trend, volatility, confidence, `mvMed`); min, qty, `p10`, `p25` come from the scan, 0 for an item the scan didn't see (sold out); market value from the scan when it saw a buyout. Items only the scan saw are added without sale history. Scans not newer than the file are dropped at login. The plan window's footer says "AH scanned 5m ago" (the footer is now one line on its own row above the buttons, across the window: beside the buttons it was cut off, and a second line wasn't drawn, 3 Dec 2026); `/fahp status` lists the scans in use. A scan counts as new market data: the step panel suggests a replan, and skipped buys at that house come back (as with a newer data file). The AH allows one full scan per 15 minutes (`ForeverAHPlannerDB.scanAt`, set when the request is sent, answered or not; Auctionator's scans count too, which the addon can't see): a scan sooner says when the next is allowed; no answer in 90 s says so and blames a recent scan by another addon. Closing the window stops the scan. The panel shows progress as its last line ("Scanning Alliance AH: 40%"), and the 2b search watchdog stays quiet while a scan runs. Not built: scanning automatically.

**Show in the AH [impl]** (2s, built and verified in game 3 Dec 2026, the user's request): clicking the step panel's item icon, or Menu > **Show in the AH**, opens the shown step's item in the auction window as if you'd clicked it in the search results: `AuctionHouseFrame:SelectBrowseResult({ itemKey = C_AuctionHouse.MakeItemKey(id), minPrice })` (Blizzard_AuctionHouseFrame.lua, Forever branch: switches to the commodity or item Buy view and sends the search), so the live check runs on the listings it loads. It waits for `C_AuctionHouse.GetItemKeyInfo` (nil until the client has it; `ITEM_KEY_ITEM_INFO_RECEIVED` then shows it). Items with variants (keys with bonus lists) can't be opened exactly from the item id, so their name goes in the Buy tab's search box (`AuctionHouseFrame:SetSearchText`, after switching to the Buy view) and `SearchBar:StartSearch()` runs; you pick the row. If the window refuses, it says to shift-click the link and press Search, as before. Away from the AH, a click says to open one. The icon's tooltip says what a click does; the chat hint now points at the icon. **Item links (3 Dec 2026, the user's request):** the item name in the panel's headline is the item's link; clicking it (no Shift needed) puts the link where a shift-click on an item in your bags would, through the client's own handler `ChatFrameUtil.InsertLink` (Forever's `ChatFrameUtilOverrides.lua`: the chat box you're typing in, the macro editor, the professions search, the AH search box); with no box to take it, chat opens with the link (`ChatFrameUtil.OpenChat`). The panel frame has hyperlinks enabled (`OnHyperlinkClick`, `OnHyperlinkEnter` shows the item's tooltip). In the plan window, Shift-click on a step row does the same (a plain click still opens the step in the panel). To verify: buying from listings opened this way works (no "blocked" error), since the addon, not your click, opened them.

**Phase 2c part 1 [impl]: detection** (built 3 Dec 2026; checked in game the same day, the user: "all works as far as I can tell"). 2c is split in two (the user's choice): detection first, checked in game, then crafting and replanning from holdings. `Core/Detect.lua` reads the game through `Compat` and saves per character (`chars[key]`); `Planner/Holdings.lua` (pure) tallies and merges. What is read, and when:
- **Gold** at login and on `PLAYER_MONEY` (`gold`, `goldAt`), so other characters' gold is known (`/fahp status` lists it).
- **Bags** (backpack, four bags, reagent bag: container ids 0–5) at login and on `BAG_UPDATE_DELAYED`, with `C_Container.GetContainerItemInfo` (`itemID`, `stackCount`, `isBound`, `hyperlink`). Items are keyed like the collector (bonus lists from the link, `id:p<species>` for caged pets) and stored as `{ [key] = { n, b, c } }`: units, soulbound units, item class (`C_Item.GetItemInfoInstant`, no cache needed).
- **Bank** only while it is open (`BANKFRAME_OPENED`, then bag and `PLAYERBANKSLOTS_CHANGED` updates): Forever's bank has tabs, container ids `Enum.BagIndex.CharacterBankTab_1..9` (6–14; `Blizzard_UIPanels_Game/Camelot/BankFrame.lua`). The warband (account) bank's tabs (`AccountBankTab_1..9`) are saved account-wide when it has any (`ForeverAHPlannerDB.warband`). The last reading stays, with its time.
- **Mailbox** only while open (`MAIL_INBOX_UPDATE` after `MAIL_SHOW`): attachments of every shown mail (`GetInboxHeaderInfo`, `GetInboxItem`, `GetInboxItemLink`; up to 16 each) and the gold in mail; COD mail is left out. The inbox shows at most 50 mails; the reading keeps `shown` and `total`. AH purchases waiting in the mail count, since they arrive there.
- **Professions** at login and on `SKILL_LINES_CHANGED`: `GetProfessions()` + `GetProfessionInfo(i)` (name, rank, max, skill line); a missing profession's slot is nil, so all five slots are walked.
- **Known recipes** when a profession window opens (`TRADE_SKILL_SHOW` / `_LIST_UPDATE` / `_DATA_SOURCE_CHANGED`, read 0.5 s after they settle): `C_TradeSkillUI.GetBaseProfessionInfo()` for the profession, `GetAllRecipeIDs()` (else `GetFilteredRecipeIDs()`), and `GetRecipeInfo(id).learned`. Recipe ids are spell ids (`GetRecipeInfo` takes `recipeSpellID`), the data file's recipe keys; to verify in game. Linked, guild and NPC windows are not read. Saved per skill line (`recipes["171"] = { name, at, ids, rank, max, inFile }`); a later reading replaces it; `NEW_RECIPE_LEARNED` adds one. Gathering professions have no recipes (none in the data file), so the status line asks you to open only crafting ones.
- **Cooldowns** of known recipes that have one in the data file (the transmutes): read from `C_TradeSkillUI.GetRecipeCooldown(spellId)` with the window open (`cooldowns[spellId] = readyAt`), and restarted on your own `UNIT_SPELLCAST_SUCCEEDED` of such a recipe for every known recipe in its cooldown category (310 for the transmutes).
- **What plans may sell as is** (decided with the user 3 Dec 2026): unbound trade goods and consumables only (item classes 0 Consumable, 3 Gem, 5 Reagent, 7 Trade Goods); never gear, recipes, containers, quest items or soulbound units. Held items of any class can still be crafting reagents (part 2).
- **Shown in** `/fahp status` (held summary per place with ages, the sellable part valued at your AH, professions, recipes read or "open its window once", cooldowns, other characters' gold), `/fahp held [name]` (trade goods and consumables you hold, most valuable first, with where they are), and `/fahp recipes` (each profession's known recipes in the data file, how many aren't, cooldowns). `/fahp debug` prints each bank, mailbox and profession-window reading.
- Used by plans since part 2 (below).

**Phase 2c part 2 [impl]: crafting and planning from holdings** (built 3 Dec 2026; in use in game the same day, with the fixes noted below; the user confirmed those fixes in game 3 Dec 2026: casts counted while a Craft step waits, a short reagent buy shrinking its crafts, the panel's scrolling item rows). `Core.lua` gives the planner `held` (Holdings.Merge: bags, bank, mailbox, warband bank), `known` recipes, `readyAt` and `now` (when running cooldowns end; until 2d, `ready = false` left those recipes out) and `reserve` (units the followed plan already sells: its unblocked post and vendor steps, so a rebuilt plan doesn't sell them twice). The plan cache is rebuilt on any new reading (`Detect.version`).
- **Held sales** (`Candidates.EvaluateHeld`, kind `held`, src `held`): sellable held units (trade goods and consumables) posted at your AH or Blackwater, priced like a flip's sale; cost 0, so the profit is the gold brought in; capital is the deposit. Break-even (`minPrice`) is the vendor price after the cut. A vendor sale of a held item is offered only when no auction house nets more per unit after risk (first try sold held Mageweave to a vendor at 2s 50c against 13s 50c on the AH).
- **Crafts** (`Candidates.EvaluateCraft`, kind `craft`, src `craft`): a known recipe with an output item, sold at your AH, Blackwater or a vendor. Reagents come from held units first, then a vendor (`static.vendorBuy`, the shared vendor-items list, e.g. vials), then the cheap end of your faction AH (the depth curve, above units earlier picks already bought). Casts are added while one more pays: its output's net after risk must beat the gold its reagents cost plus the **opportunity value** of held reagents (value after the cut: what selling them would bring), so crafting never wastes what you hold. Capped by the output's sell cap and 200 casts; a recipe with a cooldown casts once and only when ready, and one cast per cooldown category per plan. Profit = revenue − lost deposits − gold spent (held reagents cost no gold); an action must clear 5s after risk and after the opportunity value. Each AH reagent gets a max buy price: its planned marginal price stretched by the craft's margin over 5s (90% of it, shared by cost), at most twice the marginal price. Break-even for the post covers bought and held reagents, and the vendor price.
- **Packing** (`Plans` pick): held sales and crafts are evaluated again against what earlier picks left (held units, AH units bought). Held items a craft could use are sold as they are only after the crafts (crafts take them only when that beats selling). A flip or arbitrage of an item you hold to sell is left out (sell yours instead), and so is a flip of an item a craft buys as a reagent.
- **Steps**: **Collect** from your bank, then from your mailbox (held units the plan uses beyond what's in your bags; bags first, then mail, then bank), before the trip to the AH; then the AH's buys, with one merged buy per reagent at the strictest max price (`reagent = true`); posts and vendor sales of flips and held items; **Buy from vendor** (`vendorbuy`) per vendor reagent; **Craft** per recipe (`spellId`, casts as `qty`, `perCraft`, `makes`, `cooldown`, `reagents`), depending on its reagent buys, vendor buys and collect steps; then the crafted items' posts. Blackwater as before.
- **Tracking**: a craft counts your casts of its recipe (`UNIT_SPELLCAST_SUCCEEDED`, unit "player", the recipe's spell id), or units made in bags ÷ per cast if more; casting another craft step's recipe makes it current, **even while it still waits for its reagent buys** (first in-game try, 3 Dec 2026: the user bought 5 of 13 Leaded Vials, pressed Done, and crafted 5 Troll's Blood elixirs; the craft step waited for other buys, so the casts weren't counted and Menu > Do step now was greyed out). Menu > **Do step N now** now works on a waiting step too (chat says what it was waiting for), and a focused step stays current until finished (`Run.Current`). A reagent buy (AH or vendor) finished short shrinks the crafts using it, in plan order: each gets up to the units it was to buy and casts what its reagents then cover; a craft left with none is skipped with its posts (craft steps' `reagents` carry `bought`, the units planned from the AH or a vendor). A vendor buy counts units gained while a merchant is open. Collect counts each item's units gained in bags (bank and mail items move to bags). Finishing a craft short caps its posts (casts × per cast); a step with nothing counted and Done pressed counts as fully done.
- **Panel and plan window**: Craft is turquoise, Collect tan (its action word is "Get": "Collect" was cut off in the plan window's action column, 3 Dec 2026),  Buy from vendor blue like Buy. The panel shows casts, units made and cooldown; reagents in bags for the casts left ("In bags: 45/60 Peacebloom", yellow when short, plus "collect your purchases from the mailbox"); **Item lists as rows** (the user's request, 3 Dec 2026): a step's item list (Get: what's still to take, with how many are in bags; Craft: reagents for the casts left, "45/60" yellow when short; a trip: "Take with you") is drawn as rows like the plan window's, above the message lines: a title that stays put (the scroll area starts under it), then one scrolling row per item with a faint stripe on every other row, a highlight and the item's tooltip on hover, and Shift-click to link it (`StepPanel.View().list`). Get (Collect) lists everything still to take. The panel's message lines scroll (a `UIPanelScrollFrameTemplate` scroll frame, its bar hidden while everything fits, back at the top for each new step; the user's request, 3 Dec 2026), since a long list doesn't fit the panel's eight or so lines. Its plan-window tooltip is a short title and one item per line, up to 25 (3 Dec 2026: the whole list as the tooltip's first line, which doesn't wrap, ran off the screen). A reagent buy (and a vendor buy) shows its craft's risk, the riskiest when several crafts share it (first in-game look, 3 Dec 2026: reagent rows had no risk level). Plan rows: "Get 20 items from your bank", "Craft 60 x Minor Healing Potion", "47 h cd" for cooldown crafts, "Buy 37 x Hot Spices from a vendor" with "vendor" in the last column (6 Dec 2026: Buy from vendor rows looked like AH buys, under the trip to the AH, until hovered); the row tooltip lists the reagents. New plan strengths: "Uses N items you already hold", "N crafts from your recipes".
- **Replan from holdings**: Replan rebuilds from current holdings; carried-over posts of bought items go right after the trip to your AH (behind any Collect) and their units are reserved. Not handled: reagents bought for an unfinished craft that are still in the mail (the mailbox reading is from your last visit): open the mailbox before replanning. Convert steps are not built (no Enchanting or Lockpicking on the user's characters; smelting is a recipe, so a Craft). Multi-character plans stay out.
- **Transmutes, first in-game look (3 Dec 2026)**: none planned, correctly: Arcanite was on cooldown (32 h left); Mithril to Truesilver loses money (Mithril Bar 14s 24c against Truesilver's 20s value); Iron to Gold nets about 5s after risk on Alliance (Gold Bar's sell-through is 41%), at the 5s minimum, so bigger actions crowd it out of a plan's 20. A 1 h cooldown recipe could be cast every hour, but plans count one cast per recipe: recurring cooldowns are 2d (now built: "Phase 2d part 1").
- Against the real file (3 Dec 2026), all 196 Alchemy recipes known plus herbs held: all four plans in 0.044 s (LuaJIT, JIT off), against 0.032 s without.

**Phase 2d part 1 [impl]: scheduling, recurring cooldowns, learning cap** (built 3 Dec 2026; the user chose this part of 2d first; not yet checked in game). 2d is split like 2c: this part uses only data already in hand. Investments (leveling, learning recipes) and farming come later.

- **Recurring cooldowns** (`Candidates.CooldownCasts`): a recipe with a cooldown is cast as often as it comes ready within the plan's window, not once. A cooldown of a day or more (Arcanite, 47 h) is cast each time it's ready (the addon reminds you), as long as the cast leaves 6 h to sell what it makes: in 3 days, that's now and at 47 h. A shorter one (Iron to Gold, 1 h) is cast while you play. The planner assumes one session a day, as long as the session setting (`/fahp set session`, default 60 min; the same setting as the per-hour plan's session), with a cast at its start and one each time the cooldown ends within it: 2 a day, 6 in 3 days. That model of how you play is a guess, open to tuning. A recipe on cooldown is no longer left out: its first cast waits for it (`readyAt`), as long as that still leaves 6 h in the window. What later casts make is priced over the window left at the middle cast (fewer relists). Its gold counts as in hand only after the last cast's output sells (`goldDays`, Planning engine). Until 3 Dec 2026, 14 Gold Bars cast over 7 days counted as sold within 6 h, so the quickest plan rated them as fast money; now it rarely takes a long run of casts. Each cast counts its own setup minute. Reagents for every cast are bought in the plan's one AH visit. One action per cooldown category still holds.
- **Steps**: a Craft step for a cooldown recipe carries `cooldown`, `readyAt` (the first cast waits until then) and `recurring` (more than one cast). After each counted cast, the step waits out the cooldown (`Run.Cast`: `readyAt` = now + cooldown) and the plan moves on. The character's cooldowns are copied onto the run's cooldown crafts, only ever later (`Run.SyncCooldowns`). Detect reads them from the profession window and your own casts, so another recipe cast in the same category counts too. The post (or vendor sale) of a recurring craft's output opens as each cast makes units: it is ready while units made exceed units posted (`Run.Sellable`). Done on it between casts counts what's made so far and keeps it open. Skip on a recurring craft after a cast finishes it with what was made (its post stays, capped). Replan between casts also finishes the recurring craft with what it made, carries the post of those units, and plans the next cast from the cooldown. Wait / checkpoint is built as a time condition on a step (`readyAt`), not a separate row; price and units-sold checkpoints are not built.
- **Order (the scheduler, `Run.Current(run, now)`)**: the layout already batches by place (Plans, "Steps"). On top of it: (1) **start clocks first**: a ready cooldown cast comes before any other ready step, and at your faction AH held items are posted before anything is bought, so their sell clock starts (bought items still wait for the mailbox, so their posts stay after all buys); (2) a focused step comes first unless it is waiting for its cooldown. Not built, on purpose: critical-path ordering (at one AH every buy happens in the same visit, so their order changes nothing) and "unlock gold early" (plans never count on sale proceeds to fund buys: capital fits your gold from the start).
- **Waiting and reminders** (`UI/StepPanel.lua`): when nothing is ready but a cooldown craft waits, chat says "Nothing to do until Transmute: Arcanite is ready in 1d 22h (step 5). Chat will remind you." The panel then shows that craft, with "Transmute: Arcanite is ready in ..."; Done and Skip act on it. A timer (`Compat.After`) fires when the cooldown ends: chat says "Ready: Transmute: Arcanite is off cooldown. Step 5: Craft ...", and the craft becomes the step. Timers don't survive a logout; at login, a cooldown that ended while you were away is announced in chat. Browsing shows "cooldown ready in 14h 5m". The plan window's row shows "in 14 h" in yellow instead of "47 h cd". The step text says "one cast each time it's ready, every 47 h" and "first cast in ..." / "next cast in ...". Reminders cover only the followed plan's cooldowns.
- **Learning cap** (decided with the user 3 Dec 2026, after plans bought 180-200 reagents on one day of data): while history is under `LEARNING_DAYS` (3), the sell cap's 25% market share is scaled by days / 3, but never below a third (`Market.LearningScale`: a third on days 0-1, two thirds on day 2, all from day 3). It applies to every AH sale (flips, arbitrage, held sales, crafts). Vendor sales are certain, so they have no cap. On the real file of 3 Dec (1 day of history), the quickest plan dropped from 36g to 24g profit. Crafts sold to a vendor, and Forever items that sell by the hundreds a day, still plan up to 200 casts.


**Phase 2a [impl]:** the planner engine (`Planner/Market.lua`, `Candidates.lua`, `Plans.lua`, pure Lua) and a plan window (`UI/PlanWindow.lua`). `/fahp plans` toggles the window: one tab per plan, a summary (profit, risk, capital, play time, time to sell, strengths, main risk) and the ordered steps; "Replan" rebuilds from current gold. `/fahp plans chat` prints the plans to chat, and is also the fallback if the window fails to build on this client. `/fahp set target|window|capital|session|travel <n>` sets the plans' inputs (gold, days, gold, minutes, minutes); new settings are merged into older saved variables. Planning uses only the current character's gold; bags, alts and crafting arrive in 2c. A smoke test runs Core and the UI offline against stubbed WoW globals.

**Ruleset detection [impl]:** `GetRealmName()` is empty on Forever (realm id 0). The ruleset comes from game rules: `C_GameRules.IsGameRuleActive(Enum.GameRule.X)` for `HardcoreRuleset` (10), `RPRuleset` (214), `PvPRuleset` (213). Hardcore → hardcore; RP + PvP → rp-pvp; RP → rp; PvP → pvp; none → normal. Verified 2 Dec 2026 in game for PvP (PvP true, RP and Hardcore false) and Roleplay (`/fahp status` resolved rp-alliance by detection); RP-PvP, Normal and Hardcore are inferred. `C_GameRules.GetCurrentGameModeRecordID()` also differs (PvP 14, Roleplay 16; six modes listed: 8, 14, 15, 16, 18, 4) but is unlabeled, so it is not used. `/fahp ruleset <name>` overrides detection per character; `auto` clears it. Each character's detected ruleset and faction are saved at login for multi-character plans.

**Auto-detected, saved account-wide (`SavedVariables`)** (all but active auctions built in 2c part 1, below)

- Ruleset, faction and region of the current character, mapped to a house key.
- Gold on hand; gold on each alt, updated each time that alt logs in.
- Professions and skill levels (`C_TradeSkillUI` / profession APIs), plus known recipes, per character.
- Bag, bank and mailbox contents per character, so plans use what you already own.
- Active auctions you have posted (refreshed when the AH opens).

**Asked once, editable in settings**

- Alts not yet logged in since install: professions and gold, entered manually until they log in.
- Open to changing professions? (no / yes on alts / yes on any character).
- Default time budget and max capital at risk.

**Screens**

- Plan picker: the four plans as cards with expected profit, capital, time, risk and a one-line strength. **[impl]** (2 Dec 2026, with the user): a plan window with a tab per plan; under the plan's name a row of five figures (profit, risk with its level colored in the label, capital, your time, gold in (was "sells in" until 3 Dec 2026); the amounts get wider columns), the strengths on one line and the main risk on the next; then the steps as one row each (number, colored action, quantity and item, price, then "max" / post hours / "each"), grouped by where you'll be: trip steps ("Go to the Alliance AH", "Go to a Blackwater AH") span their row. Hovering a row shows the item's tooltip plus the step's details (average and maximum price, break-even, duration, trip time). On the followed plan's tab the rows are the followed steps: finished ones dimmed with a check, skipped ones faded, an arrow on the current one; clicking a row opens the step panel on that step. On other tabs a click says to follow the plan.
- Plan view: a "Do next" step on top, then Ready now (in recommended order) and Waiting on (each wait's condition and estimate), with a running gold total.
- Step panel: a standing window (open from login until closed with its X; `/fahp step` or Follow reopens it, and closed is remembered), docked to the right of the AH window while that is open, elsewhere where you dragged it (position saved). Layout (facelift 2 Dec 2026, matching the plan window; `StepPanel.View()` builds it as data): a thin gold bar for the whole plan under the title; the item's icon (its tooltip on hover; a map for trips) beside the step in large type with its colored action ("Buy 28 x Superior Healing Potion") and a gray line for where and how far ("Alliance AH | 6 of 36 steps done", or the browsed step's state); up to three figures (buy: max price, planned average, listed under the max once searched; post: post at, live once searched, not below, duration; vendor: price each, total; trip: round trip); a progress bar in the action's color ("Bought 2 of 28"); then message lines (where to go, the live check, the mailbox hint, notes, the replan suggestion). One button row: < > browse the plan's steps (each shows done / skipped / ready / waiting for step N); Done / Skip act on the step shown; Menu (Blizzard's `MenuUtil` context menu, 11.0+, present on Forever) holds Back to the current step, Do this step now (a browsed ready step), Show in the AH and Scan the AH (2s; while an auction window is open), Link item to chat, Replan (same as the plan window's Replan on the followed plan), Reload data, and Stop following, each greyed out when it doesn't apply. You buy and post with the AH window's own buttons (see Phase 2b). **[impl]** decided with the user 2 Dec 2026.
- Icons (3 Dec 2026): the plan window has a small **Steps** text button in its title bar's left corner that opens or closes the step panel (the step panel has **Plans**; both `Style.TitleButton`); a minimap button (`UI/MinimapButton.lua`, the addon's coin icon on the minimap's edge) opens the plan window on the followed plan, drags around the edge (angle saved), and `/fahp minimap` hides or shows it. **Reload data** is in the plan window's footer and the step menu; when the plan window is open it opens again on the same tab after the reload (`ui.reopenPlans`, read at login; reopened on `LOADING_SCREEN_DISABLED`, with a 5 s timer as a fallback: opened during `PLAYER_LOGIN` it did not stay open in game, most likely closed with the other Escape-closable windows as the loading screen ended).
- Coin icons are drawn 2 px lower than the text's top (`|T...:0:0:2:-2|t`); at 0 they sat too high (3 Dec 2026).
- The panel's live-check messages are two short lines each ("Live: 60 listed at or below 2s 48c." then "Buy 46: total 1g 14s 8c (2s 48c each)."): when one long line wrapped, WoW broke it before a coin icon, leaving the icon at the start of the next line, away from its number (3 Dec 2026).
- Every step is written one way (`UI/Style.lua`) in the plan window, the panel and chat, with its action word in its own color: Buy sky blue, Post orange, Sell (vendor) violet, Go (travel) mint green. Amounts are colored per coin ("1g" gold, "24s" silver, "4c" copper), with Blizzard's coin icons (`Interface\MoneyFrame\UI-GoldIcon` etc.) in place of the letters by default (3 Dec 2026, on trial; `/fahp coins` switches to letters, saved as `ui.coinLetters`); gray subtext and the planner's strength lines keep plain amounts. Exact amounts leave out zero coins ("1g", "9s", "1g 5c").
- Each plan's input sits beside its name in the plan window (Enter or leaving the box applies a typed value, so Replan and Follow use it; Escape cancels. Clicking a button takes the box's focus before the click runs, so applying only in Replan's handler did not work in game): Quickest's profit goal (g), Most by deadline's window (days), Low risk's capital cap (g, 0 = a quarter of your gold; the cap in use is shown), Gold / hour's session (min). Enter applies it (same validation as `/fahp set`, `ns.SetSetting`) and rebuilds the plans. Estimates are written without "~" (WoW's font draws it at the top of the line).
- The panel's title is the plan and the step shown ("Quickest gold - Step 4 of 36"). A small **Plans** text button in its title bar's left corner (an icon until 3 Dec 2026; the user preferred text) opens the plan window on the followed plan's tab (switching tabs if the window is open on another; moved out of the menu 3 Dec 2026).
- Slash commands: `/fahp`, `/fahp plans [chat]`, `/fahp held [name]`, `/fahp recipes`, `/fahp scan`, `/fahp step`, `/fahp stop`, `/fahp set`, `/fahp minimap`, `/fahp coins`, `/fahp status` (data age, house), `/fahp ruleset`, `/fahp debug`, `/fahp reset`.

**Step types**

| Step | Where | Stored assumption |
| --- | --- | --- |
| Buy item ≤ price, qty | AH | max unit price, expected resale |
| Post item at price | AH | min acceptable price, deposit |
| Cancel and repost | AH | undercut threshold |
| Buy from vendor | Merchant | vendor price, resale or use value (**[impl]** 2c: vendor reagents) |
| Craft recipe × n | Profession window | reagent cost, output value (**[impl]** 2c) |
| Convert item | Bags (disenchant, open, smelt) | input value vs expected output value |
| Level profession A → B | Profession window | total leveling cost, payoff it unlocks (**[impl]** 2d part 2: Level steps following your real skill) |
| Learn recipe / train | Trainer, vendor, or bags | recipe cost (**[impl]** 2d part 2: AH recipes, a Buy step then a Learn step) |
| Recurring cooldown | Profession window, on timer | profit per use, cooldown length (**[impl]** 2d part 1: a Craft step with `recurring`, cast each time it's ready) |
| Farm item at zone | World | expected units/hour, value |
| Move items | Bank, mailbox, guild bank | bag space available (**[impl]** 2c: Collect from bank / mailbox; no bag-space check yet) |
| Vendor item | Merchant | vendor price beats AH net |
| Wait / checkpoint | Anywhere | condition: time, price, or units sold; timeout (**[impl]** 2d part 1: time only, as a step's `readyAt`) |

- **Level profession** is a parent step whose children are Craft steps. The planner picks the cheapest path from live reagent prices, recipe color and skill-up odds, minus resale of what the crafts produce. It reads your real skill after each craft, so lucky or unlucky skill-ups only change how many crafts remain.
- **Learn recipe** follows a Buy step when the recipe comes from the AH; trainer and vendor recipes are bought and learned in one step.
- **Recurring cooldown** (e.g. Transmute: Arcanite every 2 days) is tracked per character. The addon reminds you when it is ready and folds in buying its reagents.
- **Buy from vendor** covers vendor reagents and limited-stock vendor recipes bought to resell on the AH.
- **Convert** compares, say, disenchanting a green and selling the dust against posting the green. It requires the right profession or class ability (Enchanting, Lockpicking) on the assigned character.
- **Move items** covers bank deposit/withdraw, mail to or from alts, and guild bank. The planner tracks bag space so stockpiling plans stay feasible.
- **Wait / checkpoint** blocks only the steps that depend on it (see Plan structure). On timeout the planner reprices or drops that branch.

**Fields on every step:** character, location, estimated minutes, expected gold change, and the ids of the steps it depends on. When the next step belongs to another character, the addon tells you to switch.

**Re-validation (how plans keep up with the market)**

1. Before an AH step, you search that one item in the AH window (the addon can't search on Forever) and the addon reads the listings.
2. If the live price still satisfies the stored assumption, the panel says what to buy or post and at what price.
3. If not, the step is marked stale and the planner re-runs from current holdings and gold, keeping finished steps. **[impl]** 2b adjusts only the failed step and its dependents; since 2c, Replan plans from what you hold (bags, bank, mailbox).
4. Plans also re-run on login, `/reload` (new data file), and every AH open.
5. If the data file is older than 6 hours, plans show a warning and lean on live checks.

## Planning engine

The engine values every candidate action by expected profit after all costs, adjusted for how likely and how fast it sells, then packs actions into each plan under your gold and time limits. It runs in the addon (pure Lua, no WoW API calls, so it is unit-testable outside the game); the server pre-computes heavy inputs.

**Costs counted on every action**

- AH cut on sale, per house (faction vs Blackwater may differ).
- Deposit on posting, lost if the item doesn't sell; multiplied by expected relists.
- Reagent cost: the cheaper of buying now or the opportunity value of mats you already hold.
- Vendor-bought reagents at vendor price.
- Time: your minutes for buying, posting, crafting, travel and farming.
- Capital lock-up: gold tied up until the sale.
- Price risk: volatility times days held.

**Core formula**

```latex
E[\text{profit}] = q \cdot \big( p_{\text{sell}} \cdot (1 - c) \cdot P(\text{sold}) \big) - q \cdot p_{\text{buy}} - d \cdot E[\text{posts}] - \text{risk}
```

Here q = quantity you can sell before the market saturates (capped by daily volume × days), c = AH cut, d = deposit, and P(sold) comes from sell-through. Selling price assumes you undercut the current lowest by one step and never posts below market value × 0.9.

**As implemented in phase 2a [impl]** (`Planner/Market.lua`, `Candidates.lua`; constants at the top of each file):

- Every candidate is "buy on house A, sell to B": a **flip** (A = B), **arbitrage** (faction house ↔ Blackwater, both ways) or **vendor** (B is a vendor). 2c adds **held** sales and **crafts** (Addon, "Phase 2c part 2"); farms join in 2d.
- **Market value** for selling is `value = min(mv, mvMed)`. Sale price = lowest listing − 1c, clamped to [0.9 × value, value]. For a flip the "lowest" is the next listing after our buy.
- **Buy side:** the cheap end of the order book is a piecewise-linear curve through (0, min), (10% of qty, p10), (25% of qty, p25); nothing beyond p25 is assumed buyable. Buy cost is the area under it. Old files without p10/p25 get one unit at min.
- **Quantity** q = min(units at or below the max buy price, sell cap). Sell cap = ⌊0.25 × soldPerDay × days⌋, or 1 when at least one sale is expected in the window; while sale data is learning, the 0.25 is scaled down (a third on day 1, two thirds on day 2; see "Phase 2d part 1").
- **P(sold)** relists each 24 h post up to 3 times within the window: P = 1 − (1 − sellThru)^n. Each failed post loses the deposit. Units still unsold at the end keep their vendor value (not zero, as the core formula assumes).
- **Deposit** = 5% / 20% / 60% of vendor sell price per 8 / 24 / 48 h post. Measured on the Alliance AH 2 Dec 2026 with `C_AuctionHouse.CalculateCommodityDeposit` (Iron Bar, vendor 2s): 10c / 40c / 120c for duration indices 1 / 2 / 3; the post window offers 8 / 24 / 48 h (user, 2 Dec 2026; first recorded here as 12 h by mistake). The call returns nil away from the AH. Blackwater not yet measured; assumed the same.
- **Post duration** (decided with the user, 2 Dec 2026): 8 h is the cheapest per hour listed (0.6% of vendor price per hour, against 0.8% for 24 h and 1.25% for 48 h). A post is 8 h when its units are expected to sell within 6 h (`Market.SHORT_POST_MAX_DAYS`, three quarters of the auction for margin), else 24 h; 48 h is never used. Sale chance and relists stay on the 24 h clock, so an 8 h post only lowers the deposit at risk (the sale model is per listing, with no per-hour sell-through to model shorter auctions properly). Relisting slow sellers every 8 h would be cheaper still but needs you online every 8 h; not done. Each post step carries `hours`; the plan window and panel show it, and the panel's deposit asks the game for that duration. On the 2 Dec data about 40% of posts got 8 h.
- **Risk** per unit = 0.5 × vol × √(days held) × price + 0.2 × (1 − conf) × price × P. Days held = q / (0.5 × soldPerDay), between 6 h and the window. Low confidence counts as risk rather than being cut off (cut-off only below conf 0.05), so plans appear while data is learning, with that flagged.
- **Per-item risk [impl]** (3 Dec 2026, the user's request): every buy, post and vendor step carries its action's risk (`Plans.ActionRisk`, copied into followed runs): the risk in copper, a level by the same rule as the plan's (risk ÷ the action's profit: under 10% low, under 25% medium, else high; vendor sales "none"), and reasons: prices vary 15%+ from day to day (vol), few sales seen (conf < 0.3), a thin Blackwater market (under 3 sales a day), slow to sell (2+ days); else "steady prices and regular sales". **Under 3 days of history the level is "learning" (gray)**: volatility needs 3 days, and confidence grows with coverage (full at 7 days), so until then the risk is about 20% of the sale value for every item alike and says only that data is thin. Shown as a colored word in the plan window's rows (a column between item and price), as "Risk: medium, 1g 20s: few sales seen." in the row tooltip, and as the same line in the step panel. Accuracy: a ranking signal between items, not a calibrated chance of loss; it doesn't model undercutting or listings bought before you arrive, and sale rates count cancellations. Calibrating against real sales is roadmap item 3.
- **Max buy price** = (net per unit − risk per unit) / 1.10 (a 10% margin; vendor 2%). An action must clear 5s of profit after risk.
- **Gold in hand** (3 Dec 2026, the user: AH sale gold reaches the mailbox an hour after the sale): each action has `goldDays`, the days until its gold is in hand: the last unit made (`madeDays`; for a cooldown craft, its last cast, `Candidates.CastAt`), plus the time to sell (`days`), plus an hour of mail for an AH sale (`Candidates.MAIL_DAYS`); a vendor pays at once. The plan's figure is **GOLD IN** (was SELLS IN), the latest `goldDays`; the "fast" strength reads "All gold in within about N h". Risk keeps `days` (price swings matter only until the sale), and so does the "slow sellers" main risk.
- **Arbitrage guards** (added after the first in-game look, 2 Dec 2026): never buy above the source house's own value; and when the source market is busier (more sold per day and more listed), reject a destination value over 3× the source's. Real data showed Gold Bar at 12s on Alliance (700 sold a day) against "2g 10s" on Blackwater (7 listed), and a 99c → 60s crate; a lasting gap that size against a liquid market means the destination's price or sales are not real. A cheap one-off listing on thin Blackwater resold on busy Alliance is still allowed.
- **Time:** 1 min per buy, 0.5 min per expected post, 0.5 min per vendor sale, plus one Blackwater round trip per plan that needs one. The trip defaults to 8 min (Stormwind to Booty Bay and back, per the user) and is a setting (`/fahp set travel`), since it depends on where you are and which neutral AH (Booty Bay, Gadgetzan, Everlook) is closest. Later: estimate it from the character's zone.
- **Selection:** greedy on each plan's score, at most 20 actions, one action per (item, source house) and per (item, sink house). An action that doesn't fit the remaining gold is shrunk to what does. Quickest gold's target is profit to make, not a balance to reach (decided with the user; the window and `/fahp set` say so). It tries windows of 1, 2, 3, 5 and 7 days and keeps the first that reaches the target (profit after risk, a stand-in for P(reach) ≥ 0.8), scoring profit per day until the gold is in hand (`goldDays`, below). That time counts as at least 8 h (`Plans.QUICKEST_MIN_DAYS`, the shortest auction the planner posts; the user, 3 Dec 2026): counted as 0, a vendor sale's score dwarfed a far bigger AH sale of the same item (3 Dec 2026, the user: Gold Bars from Iron to Gold went to a vendor for 33s instead of the AH for 71s after risk). An AH sale that takes over a day can still lose to an instant vendor sale, by design. Most gold scores profit per gold spent. Low risk keeps vendor sales and items with sell-through ≥ 0.5, vol ≤ 0.15 and conf ≥ 0.3, counts risk double, and caps capital at `/fahp set capital` (default a quarter of your gold). Gold per hour scores profit per active minute within the session.
- **Steps** (2a, a fixed order rather than the full graph): step 1 is "Go to the Alliance AH" when the plan starts there (a trip step, `start = true`; added 2 Dec 2026 in place of a heading in the plan window; it finishes when you open an auctioneer there, at once if you Follow or Replan at that AH); then at your faction AH buy everything, post what sells there, vendor; go to Blackwater, post what you brought, buy, post, vendor; come back and post what you bought there. Each step stores its assumption for 2b's live check: max buy price, post price with a floor below which the sale loses money, vendor price.
- **Strengths and main risk** are picked from computed facts (time to sell, play time, gold per hour, vendor share, buy-in, return, spread). The main risk is the first that applies: learning data, stale data, volatility, low confidence, Blackwater trip, slow sellers, else "cheap listings may be gone".
- **Profit and risk on screen** (3 Dec 2026, after "profit 25g but can't make 20g" confused the user): the PROFIT figure is expected profit before risk; the goal and the "per hour played" strength use profit after risk, and now say so ("13g 91s after risk, short of your 20g goal", "18g per hour played, after risk").
- Known gap: inferred sales count cancellations, so thin markets (Blackwater especially) can show sale rates their prices don't support. Live checks (2b) and the learning period soften this; tuning against your own sales is roadmap item 3.

**Candidate generators**

- Flips: items whose current min is well below market value, with sell-through high enough to clear q within the plan window.
- Crafts: known recipes (or learnable ones if you're open to changing professions) where output value beats reagent cost.
- Farms: gatherable items for your professions, valued at units/hour × net price; units/hour comes from a seed table, refined by your own logged farming sessions.
- Cross-faction: price gaps between Alliance/Horde and Blackwater larger than both cuts plus travel time.
- Vendor: items selling on the AH below vendor price.

**Investments** spend gold now to unlock income later: leveling a profession to a recipe or cooldown, learning a recipe, or (if you're open to it) picking up a new profession. Each is scored as:

- Upfront cost = recipes + leveling reagents − resale of items crafted while leveling.
- Payoff = profit per use × uses within the plan's window, with the price trend applied (a falling Arcanite price counts against it).
- Shown as a payback period, e.g. "pays for itself in 9 days".

Any plan may suggest selling items you already hold to fund an investment.

**How each plan chooses**

| Plan | Objective | Constraint |
| --- | --- | --- |
| Quickest X gold | Minimize expected hours to reach X | Gold on hand, P(reach X) ≥ 0.8 |
| Most gold by X time | Maximize expected profit by deadline | Time window, capital |
| Low risk / low capital | Maximize profit with low variance | Capital cap, sell-through ≥ 0.5, low volatility |
| Best gold per hour | Maximize profit / active minute | Session length |

Selection is a greedy knapsack on each plan's score, then scheduled as a dependency graph (below). Each plan card lists its top three strengths and its main risk.

Investments fit plans by horizon: Most gold by X time takes one when X is longer than its payback period; Quickest X gold rarely does, since the payoff arrives too late. Whether the planner may suggest a new profession, or only leveling existing ones, follows your "open to changing professions" setting.

**[impl] 2d part 2, recipes from the AH** (built 3 Dec 2026; the user chose this piece of investments first, and "a tab plus in plans"; deployed and the tab checked in game 4 Dec 2026). `Candidates.Learnable`: recipe items (`recipeItems`) teaching a recipe of a profession whose known recipes were read (otherwise "not known" isn't certain), at a skill the character has (the later of the profession window's and the skill list's rank, `Holdings.ProfessionRanks`), not known, listed on your faction AH (cheapest item per recipe; a skipped buy stays out). `Candidates.EvaluateLearn` values it as the craft it unlocks (`EvaluateCraft` at its best sink), with the recipe's lowest listing as the cost: profit per day = the craft's profit after risk and the value of held reagents, over the window, ÷ days; payback = price ÷ profit per day.
- **Investments tab** (`Plans.Investments`, kind `invest`): every learnable recipe valued over 7 days (`Plans.INVEST_DAYS`), kept when it pays back within `/fahp set payback` days (default 14; the tab's input "Pays back in"), quickest payback first, at most 10, within your gold. Steps: go to your AH, buy each recipe (max price: what still pays back in time, at most twice the lowest listing), then **Learn** each (a new step type: gold, "Learn Transmute: Arcanite from [Recipe: ...]"; take it from the mailbox and right-click it). Crafting with them is left to the other plans, which use what you know. Figures: COST, PER DAY (after risk), RISK, PAYS BACK, YOUR TIME. Strengths: "Pays for itself in about N days", "Then about X a day after risk", "N recipes for your professions". Empty: "Open each profession window once ..." when none was read, else "No recipe for your professions is on your AH and pays back within N days".
- **In the Most gold plan**: a learnable recipe whose craft, over the plan's window, earns back the recipe's price plus 5s, is a candidate like a craft (profit and capital include the recipe; its max price shares the slack, at most twice the lowest listing). Its steps: buy the recipe with the other buys, Learn it, then the craft (which depends on the Learn step) and its post. The other plans don't buy recipes.
- **Learn steps finish** on `NEW_RECIPE_LEARNED` for their spell ("Step 3 done: learned Transmute: Arcanite."), or silently when the recipe is already known. Recipe buy rows show their payback ("9 d back") and a tooltip line "Teaches Transmute: Arcanite (skill 275). Crafting with it nets about 1g 20s a day after risk; pays for itself in 9 days." The step panel shows the same for the buy, and SKILL / PER DAY / PAYS BACK for the Learn step.
- **On the real data (3 Dec 2026, Furry: Alchemy 280, Cooking 140, First Aid 225, Herbalism 225, Fishing 131):** 67 recipes are listed on the Alliance AH that Furry could learn now; 6 lead to a craft that pays; one pays back within 14 days (Recipe: Elixir of Minor Agility, 25s, about 23s a day while learning). All five plans in 0.16 s (LuaJIT).
- Not built yet: vendor-sold recipes, new professions (leveling: below).

**[impl] 2d part 2, trainer recording** (built 4 Dec 2026; recording checked in game the same day: Alchemy and Cooking trainers, 13 recipes, all matched; a Train step not yet followed, as none paid back in time). Trainer costs and learn levels are in no data, so the addon records what it sees.
- **Client API** (Forever's UI source, `Blizzard_TrainerUI`, 4 Dec 2026): `C_Trainer` has only `GetTrainerType` and the categorize setting; the services are the classic globals `GetNumTrainerServices`, `GetTrainerServiceInfo(i)` (name, type "available" / "unavailable" / "used", icon, level, subtext, category), `GetTrainerServiceCost(i)` (copper, isProfession), `GetTrainerServiceSkillReq(i)` (skill name, level, met), `GetTrainerServiceStepIndex()` (the profession's next rank, shown apart), `GetTrainerServiceTypeFilter`, `IsTradeskillTrainer`; events `TRAINER_SHOW`, `TRAINER_CLOSED`, `TRAINER_UPDATE`, `TRAINER_SERVICE_INFO_NAME_UPDATE`. **No spell id**: services are matched to recipes by name (`C_Spell.GetSpellName` of each recipe spell in the data file, `Holdings.RecipeNameIndex`).
- **Recording** (`Detect.ReadTrainer`, 0.5 s after `TRAINER_SHOW` or a name update, only at a profession trainer): `Compat.TrainerServices` reads the list as the window's filters show it (the addon doesn't change them); `Holdings.SaveTrainer` picks the profession most matched recipes belong to and saves, account-wide, `ForeverAHPlannerDB.trainers[skillLine] = { name, at, recipes = { [spellId] = { cost, level } }, rank = { name, cost, level } }`, adding to earlier visits. **Shared names**: 65 names in the data file belong to two recipes of one profession (classic and Season of Discovery or Forever versions, e.g. Golden Scale Coif 3503 / 439126); a service marked known takes the one you know, else the one whose yellow skill is at or just above the service's required skill, else it is left out as unclear. Chat, once per visit: "Recorded the Alchemy trainer: 52 recipes with their cost and skill (3 not matched)." plus, when the window's Unavailable filter is off, "Tick 'Unavailable' in the trainer's filter to record the recipes you can't learn yet too." `/fahp debug` lists every unmatched or unclear name. `/fahp status`: "Trainers recorded: Alchemy 52 recipes (2h ago)" or "none yet". Costs are as the trainer showed them (reputation discounts included).
- **Planning**: `Candidates.Learnable` adds trainer recipes (`env.trainers`, the cheapest per spell over all trainers) for professions whose known recipes were read, at a skill you have, not known; the cheaper source wins when the AH has the recipe too. A trainer recipe is one **Train** step ("Train Minor Healing Potion at your Alchemy trainer for 1s"; gold; done on `NEW_RECIPE_LEARNED` or when already known), costing half a minute (the walk isn't counted). The Investments plan lists Train steps first, then the AH trip for recipe items; in the Most gold plan the craft waits for its Train step. Panel: "Talk to your Alchemy trainer and train it.", COST / PER DAY / PAYS BACK.
- To check in game: that names match (the debug list of unmatched names), that the Unavailable filter is on by default, and that `IsTradeskillTrainer` is true at profession trainers.

**[impl] 2d part 2, leveling** (built 4 Dec 2026; checked in game 6 Dec 2026, "everything else works"; the user has no Working Overtime talent).
- **Skill-up chance** (`Leveling.Chance`): orange (below the recipe's yellow level) always gives a point, gray (at or above its gray level) never; in between it falls in a straight line, (gray − skill) ÷ (gray − yellow): 100% at yellow, 50% where it turns green, 0% at gray. Not official: researched 4 Dec 2026, the Warcraft Wiki says only orange and gray are certain ("exact chances for a skillup are not known") and that yellow gives a point "about 60% of the time"; the linear formula is the community's (classic guides, skill-up addons). Forever's profession talent "Working Overtime" (+4% a rank, additive or multiplying unclear) is not modeled. Recipes without thresholds in the data (yellow and gray 0) and recipes with a cooldown are never used to level. **Calibration**: each craft of a recipe with thresholds is logged with its predicted chance and whether the skill rose before your next craft in that profession (`ForeverAHPlannerDB.skillups`, tenths of predicted chance); `/fahp skillups` prints predicted against observed per tenth (`/fahp skillups reset` clears it). Crafts at the profession's maximum aren't logged: no craft can raise it there. **First result (6 Dec 2026, the user's crafting):** from 30% up every bucket matched the formula within the noise of 8-25 crafts each (32/32%, 42/38%, 53/50%, 63/62%, 74/80%, 84/73%, 94/100%, 100/100% formula/observed), so the linear formula stands. The 20-29% bucket (264 crafts, 3%) was Heavy Silk Bandages made at First Aid 225/225, its maximum, logged before that exclusion; 0-9% (199 crafts, none) is gray recipes, as expected.
- **Path** (`Leveling.Path`): for each point from your skill to the target, the recipe with the lowest expected cost per point: net cost of a cast ÷ its chance. Net cost = reagents (a vendor's price when one sells them, else the AH value) − what it makes (its vendor price, or half its AH value after the cut if more: leveling makes far more than the market takes at full price); a cast that makes money counts as 1c, so chance still matters. Options: recipes you know, plus those a recorded trainer or the AH (recipe items) teaches, usable from their learn level; one is learned only when it saves more than it costs (unused ones dropped at once, then each used one checked by re-planning without it). Consecutive points with the same recipe are one segment, its casts the sum of 1 ÷ chance, rounded up. Also: reagents to buy (units, unit price, vendor or AH), gold paid out first (`spend`), minutes. No path when no recipe gives a point at some skill (the skill is reported). Capped at the profession's current maximum (the rank trained); the next rank (recorded at the trainer) isn't planned yet.
- **Investments** (`Leveling.Unlocks`): for each profession whose recipes were read and that is below its maximum, recipes above your skill (up to your maximum) from a recorded trainer or the AH, each valued like an AH recipe (a week of crafting with it); the one whose leveling (net cost, at least 0) plus price pays back soonest is the profession's bundle, kept when within the payback limit, its up-front gold (reagents, recipes) counted against yours. Steps: the AH trip buying recipes and leveling reagents (max price: value + 25%), vendor reagents, then **Level** steps split wherever a recipe is learned on the way (Learn or Train between them), then the recipe unlocked. The Most gold plan doesn't take leveling bundles (they rarely pay back within its window).
- **Level step** (turquoise, "Level Alchemy from 280 to 290 (about 12 casts, starting with ...)"): follows your real skill from the skill list (`SKILL_LINES_CHANGED`, read after Detect), so lucky or unlucky skill-ups only change the casts left; done at the target ("Step 6 done: Alchemy is at 290."). The panel: SKILL "283 / 290", the recipe to craft now and its chance, a progress bar in points, and the path as rows (each stretch, recipe, expected casts).
- **Leveling tab** (the plan window's sixth tab, the user's request 6 Dec 2026; `Plans.Leveling`, kind `level`): one row per crafting profession on top ("Alchemy 280 / 300: to 300: about 28 casts, costs 4g 88s"; gray with the reason when it can't level: its window not read, at its maximum, or no recipe gives a point at some skill), the one planned marked with the arrow; clicking any other plans it to its maximum (fixed 6 Dec 2026: a profession whose path couldn't reach its maximum ignored the click). A path that stops short is planned as far as a recipe gives points, and says where ("to 95 (no recipe you know or have seen gives a point past 95)"); one with no path at all shows why in place of the steps. While you follow a leveling plan, the tab shows its followed steps (Stop, Replan of it) only when its profession is the one picked; picking another shows that one's plan, and Follow switches to it. Then "The way there": the path's steps as on other tabs (AH buys, vendor reagents, Level steps with Learn / Train between). The input beside the title is "Level to" (`/fahp set levelto`, `settings.levelTarget`, 0 = the maximum; it shows the skill planned to). Figures: COST (or MAKES), UP FRONT, SKILL "280 to 300", CASTS, YOUR TIME (SKILL moved to a wide column 6 Dec 2026: in a narrow one "140 to 225" was cut off). Professions that can level are listed first; those that can't follow under a "Can't level now" heading (the user's request, 6 Dec 2026). Follow and Replan as on the other tabs (Replan rebuilds from your current skill). Tabs are 95 px wide to fit six; "Most by deadline" became **Deadline**.
- **`/fahp level <profession> [skill] [follow]`**: the cheapest path to the skill (default and at most your maximum: "Alchemy stops at 150 until you train the next rank"), as chat lines (total casts, net cost, up-front reagents, each stretch, recipes learned on the way); it then opens the Leveling tab on that profession and skill, or with `follow` follows it.
- **On the real data (4 Dec 2026)**: Alchemy 280→290 then a 32g 49s recipe nets about 7g 43s a day after risk, paying back in about 5 days (35g 42s up front), the Investments tab's one entry; Cooking 140→225 takes about 245 casts and comes out about 83s ahead (two recipes learned on the way); paths take under 0.01 s each in LuaJIT.

**Plan structure: a scheduled dependency graph**

A plan is a graph of steps, not a list: each step names the steps it depends on, and a Wait step gates only its dependents. The planner then orders the ready steps so you always get one recommended "Do next":

1. **Start clocks first.** Steps that start something running in the background go before everything else: posting auctions (starts the sell clock), using a cooldown (starts its timer), long crafts.
2. **Critical path next.** Among the rest, steps on the longest chain to the plan's goal come first, because delaying them delays the whole plan; steps with slack fill gaps.
3. **Unlock gold early.** In capital-limited plans, steps that free up gold (collecting sales, vendoring) rank above steps that spend it.
4. **Batch by location and character.** Ties go to steps at the same place on the same character, to cut travel and relogs.

Example: at the AH, post flasks, then buy Thorium and Arcane Crystal; transmute Arcanite; farm while the flasks sell; restock when the checkpoint clears. The order is recomputed whenever a wait resolves, a live check fails, or you go off-plan.

## Hosting and setup

Run the collector on a Google Cloud free-tier e2-micro in a US region; Oracle Cloud Always Free is the fallback. Both need a card at signup and stay free within limits.

| Option | Free allowance | Notes |
| --- | --- | --- |
| [Google Cloud e2-micro](https://cloud.google.com/free/docs/compute-getting-started) | 1 e2-micro per month in eligible US regions, external IP free | 1 GB RAM: stream-parse; recommended |
| [Oracle Cloud Always Free](https://docs.oracle.com/iaas/Content/FreeTier/resourceref.htm) | 2 AMD VMs (1/8 OCPU, 1 GB) or Arm A1 | Reported quiet cuts to A1 limits in 2026 ([InfoQ](https://infoq.com/news/2026/07/oracle-cloud-free-tier-limits/)) |

**Setup steps**

1. Create a client at [develop.battle.net](https://develop.battle.net/) and note the client ID and secret.
2. Locally: put them in `packages/collector/.env` and run `pnpm --filter @fahp/collector probe` to check the house map.
3. Create the e2-micro VM (Debian or Ubuntu); run `deploy/setup-vm.sh` (swap, Docker, unattended upgrades, clone).
4. Fill `deploy/.env` from `deploy/.env.example`; `docker compose up -d` (collector + Caddy). Generate `SYNC_TOKEN` with `openssl rand -hex 32`.
5. Point a domain at the VM for Caddy's HTTPS. **[impl]** A free DuckDNS subdomain works with the existing Caddyfile (allow HTTP/HTTPS on the VM). A Cloudflare quick tunnel was rejected: its random URL changes on every restart; a stable tunnel needs a domain on Cloudflare.
6. On each machine you play on, run `fahp-sync setup` (Windows: the `.exe`; macOS: `pnpm --filter @fahp/sync build && node packages/sync/dist/fahp-sync.cjs setup`), paste the URL and token.
7. Install the addon folder; log in; `/fahp status` should show the data age.
8. Let it collect for 3–7 days before trusting trend and sale-rate numbers; the addon shows a "learning" badge until then.

## Risks, open questions, roadmap

The largest risk is that Blizzard's Forever API is undocumented and may change shape; the collector validates every response and halts publishing rather than writing bad data.

**Risks**

- API shape or house mapping changes: schema checks with `zod`, house map re-read daily, run halts publishing on mismatch.
- Sale-rate overestimates from cancels and relists: discount factor, tuned against your own sales history from the addon.
- Plans move the market: q is capped at a share of daily volume (start at 25%).
- Free VM terminated or reclaimed: nightly SQLite backup; off-VM copy still to do.
- Client API changes in a patch: every WoW call sits behind one compatibility module (`Core/Compat.lua`).

**Open questions**

- [ ] Exact AH cut and deposit rules for faction houses vs Blackwater in Forever (using 5% / 15% cut). Deposit on the Alliance AH: 5% / 20% / 60% of vendor price for 8 / 24 / 48 h (measured 2 Dec 2026); Blackwater still to measure. 2b reads the real deposit before each post anyway.
- [x] Travel time to the Blackwater AH: about 8 min round trip from Stormwind to Booty Bay (user); a setting, since it varies by location. Estimating it from the character's zone is a later refinement.
- [x] Do all neutral AHs share one house? Yes: Booty Bay, Gadgetzan and Everlook all use the ruleset's one Blackwater house (confirmed by the user, 2 Dec 2026).
- [x] Confirm the house id → ruleset/faction mapping against in-game prices. Confirmed for Roleplay Alliance (119: Iron Bar 3s 65c in game = API, 1 Dec 2026); the rest match by listing volume. Recheck before publishing another ruleset.
- [x] Does the auction data depend on the ruleset id in the URL? No: identical auctions via ruleset 1 and 2.
- [x] Which item fields change value on Forever? Bonus lists (random suffixes) do; modifier type 28 and `context` don't.
- [ ] Will Hardcore get a ruleset and auctions? Its houses are polled (empty) and will fill in on their own if it does.
- [x] Does any client API report the character's ruleset? Yes: `C_GameRules` game rules (see Addon). PvP and Roleplay confirmed in game; RP-PvP and Normal still inferred.
- [ ] Forever install folder name on Windows. It is `_forever_` on macOS; setup accepts any `_*forever*_`.
- [x] Source for Forever recipe and reagent data: the API (recipes, reagents) plus DB2 tables via wago.tools (spell ids, skill-up ranges, cooldowns). See Profession data.
- [ ] Recipe sources (vendor / drop / quest): not in any data; learn from trainer and merchant windows in game. **[impl]** Recipe items' prices come from the AH and trainer recipes are recorded at trainers (2d part 2); vendor-sold recipes and drops are still unknown.
- [ ] Seed farming rates (units/hour per zone).

**Testing**

- Collector: unit tests for ingest, sale inference (including a simulated day), market value, house mapping, client retries; an end-to-end test against a fake Blizzard API with an in-memory DB; server auth/ETag tests.
- Shared: generated Lua is executed by a real Lua 5.1/LuaJIT interpreter, including the constant-limit case.
- Planner/addon: pure-Lua tests run with a stock Lua 5.1 interpreter against a sample data file generated from `shared` (`pnpm gen:fixture`; CI fails if it is stale).
- Addon UI: manual in-game checklist; the user reports results.

**Roadmap**

1. Collector + data file + sync (data starts accumulating). **Built and deployed 2 Dec 2026.**
2. Addon detection + planner + step UI: 2a planner core + plan list (**built**), 2b AH step panel + live checks (**built and verified in game 3 Dec 2026**), 2s AH scan (scan, Show in the AH, item links **built and verified in game 3 Dec 2026**), per-item risk (built 3 Dec 2026; shows after a Replan for plans followed before it), 2c detection + crafting (**done 3 Dec 2026**: detection and crafting verified in game), 2d investments + scheduling (part 1: scheduling, recurring cooldowns and the learning cap, **built 3 Dec 2026**; part 2: recipes from the AH, **built 3 Dec 2026**; trainer recipes, leveling, new professions and farming next).
3. Tuning with real sales: discount factors, farming rates.
4. Later: web dashboard and price alerts (push or Discord webhook); off-VM backups.

Out of scope for now: characters on more than one WoW account (save data is per account).
