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
- Recipe items (item class "Recipe") have `preview_item.spells[].spell.id` (the taught spell, e.g. 17187), `preview_item.requirements.skill.level` (e.g. Alchemy 275) and optional `requirements.reputation`. A recipe with a recipe item is item-taught; without one, trainer-taught.
- Client game tables (DB2) for Forever are on wago.tools as product `wowf` (build 1.60.1.71139, 25 Nov 2026), CSV at `https://wago.tools/db2/<Table>/csv?build=<build>`. `SkillLineAbility.ID` equals the API recipe id; it gives `Spell` (in-game spell id), `SkillLine`, `TrivialSkillLineRankLow/High` (green/gray thresholds), `AcquireMethod` (0 normal 2503, 1 auto-learned 33, 3 other 15). `SpellCategories.Category` + `SpellCooldowns.CategoryRecoveryTime` give shared cooldowns: category 310 "Transmute - Alchemy" = Arcanite (47 h), Legionite (spell 1317279), the elemental transmutes and Refined Scale of Onyxia; Mooncloth has its own 95 h; Iron to Gold and Mithril to Truesilver their own 1 h. **[impl]** `pnpm --filter @fahp/collector snapshot:wago` (pinned build in `scripts/snapshot-wago.ts`) writes `src/static/wowf-recipes.json`: per recipe id, `[spell, skillLine, yellow, gray, cooldown s, cooldown category]` for the 12 professions (2,667 rows, 85 KB). 2,494 of 2,495 API recipes join; the miss is "Smelt Copper (Test)". `TrivialSkillLineRankLow` is where a recipe turns yellow and `High` where it turns gray (Elixir of Minor Strength 55 / 95, Arcanite 275 / 290); green is the midpoint, the classic rule (verify in game). `MinSkillLineRank` is 1 everywhere, so the orange (learn) level is not in the tables. Two spells are taught by identical recipes in two professions (Synthetic Gordok Ogre Suit: Tailoring and Leatherworking; Obsidian Reaver twice in Blacksmithing).
- **[impl]** Recipe API shapes, all 2,495 surveyed: 183 have no `crafted_item` (180 enchants, 3 engineering), 9 explosives give `crafted_quantity: { minimum, maximum }` (the file carries the mean), every reagent quantity is an integer.
- Not available anywhere in client/API data: vendor inventories, drop sources, trainer costs. Plan: the addon records trainer and merchant windows it sees; unseen sources stay "item-taught, source unknown".

**In-game client**

- Interface version 16001; Mainline auction UI on the 12.1.5 API set. ([wowforeveraddons](https://wowforeveraddons.com/addons/auctionator))
- Removed globals include `GetItemInfo`, `GetItemQualityColor`, `GetDetailedItemLevelInfo`, `GetItemIcon`, `GetMouseFocus`, `MouseIsOver`, `InterfaceOptionsFrame_OpenToCategory`. Use the `C_Item` namespace and the modern Settings API. ([Auctioneer-Forever](https://github.com/NoobyGains/Auctioneer-Forever))
- Full in-game scans are heavily throttled. ([mmonster](https://mmonster.co/wow-forever/guides/addons/professions-and-gold))
- **AH queries, verified in game 2 Dec 2026 [impl]:** `C_AuctionHouse` has `SendSearchQuery`, `MakeItemKey`, `GetCommoditySearchResultInfo`, `GetNumCommoditySearchResults`, `GetCommoditySearchResultsQuantity`, `HasFullCommoditySearchResults`, `StartCommoditiesPurchase`, `PostCommodity`, `CalculateCommodityDeposit` (nil away from the AH), `PlaceBid`, `PostItem`. All queries go through one throttled message queue (events `AUCTION_HOUSE_THROTTLED_MESSAGE_QUEUED / SENT / RESPONSE_RECEIVED / DROPPED`, `AUCTION_HOUSE_THROTTLED_SYSTEM_READY`). The default UI's search box sends a browse query (`AUCTION_HOUSE_BROWSE_RESULTS_UPDATED`; `GetBrowseResults()` rows carry `itemKey`, `totalQuantity`, `minPrice`). Clicking a commodity row calls `SendSearchQuery(itemKey, {}, false)` (no sorts, separateOwnerItems false), answered by `COMMODITY_SEARCH_RESULTS_RECEIVED` then `COMMODITY_SEARCH_RESULTS_UPDATED(itemID)`. **`SendSearchQuery(..., true)` is sent but never answered, and the unanswered message blocks the whole queue, the default UI included, until the client restarts** (`/reload` and closing the AH do not clear it). The same happened with `SendSearchQuery(itemKey, {}, false)` (the window's exact arguments, captured with a hook) and with `SendBrowseQuery`, both sent from addon code: `SENT`, never answered. **Conclusion: on Forever, AH queries started from addon (tainted) code are not answered;** only the AH window's own, untainted calls are. Consistent with the client's API documentation (build 71139, [Gethe/wow-ui-source](https://github.com/Gethe/wow-ui-source) branch `forever`): the query, purchase and post functions are `SecretArguments = "AllowedWhenUntainted"`, and `StartCommoditiesPurchase`, `PostCommodity`, `PlaceBid` also `HasRestrictions`. Auctioneer-Forever likewise never starts a query: it reads results of searches the user makes in the window, plus `RequestMoreBrowseResults` (unflagged). Reading results (`GetBrowseResults`, `GetCommoditySearchResultInfo`, events) works from addon code. Writing the search box from addon code (`AuctionHouseFrame.SearchBar.SearchBox:SetText`) taints it: the window's own Search then hangs too. **What works:** an item link printed to chat by the addon, shift-clicked by the user with the AH open and no chat input active. Blizzard's `ChatFrameUtil.InsertLink` puts the item name in the search box (`AuctionHouseFrame:SetSearchText`, Buy tab only), and the window's Search button is answered (verified 2 Dec 2026, Copper Bar, fresh client). So the addon must copy the UI's arguments exactly, send one query at a time, and time out with a clear message. `MakeItemKey(3575)` equals the browse result's key (item level 30, suffix 0).
- WoW runs Lua 5.1: one function may hold at most 2^18 constants, so a multi-megabyte data table written as one constructor fails to load ("constant table overflow"). See Data file. **[impl]**

**Hard addon limits (by design, not workarounds)**

- No network access. New data files load only on login or `/reload`.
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
}
```

- **[impl] Physical layout:** the file first assigns the header with empty `houses`/`static`/`recipes`, then fills each large map in chunks of 2000 entries, each chunk inside its own function (`do local t = … local function fill() t["2589"]={…} … end fill() end`). That keeps every function far below Lua 5.1's constant limit (and LuaJIT's 2^16, used in tests). A test proves an unchunked 60k-item file fails and the chunked one loads.
- Arrays instead of named fields per item cut size roughly in half; `itemFields` is the header row, and the addon reads positions by name from it.
- All prices in copper per unit, matching Blizzard. `cut` is per house (community-reported 5% faction / 15% Blackwater, to confirm).
- `recipes` **[impl]** (minor 1): every profession recipe from the API, keyed by the spell id the client uses, joined with the DB2 snapshot (see Profession data). Published whether or not its items trade, since crafting plans need soulbound outputs and vendor reagents too. About 2,490 recipes, 170 KB.
- **Minor 1 [impl]:** item fields `p10`, `p25`, `mvMed` appended; recipe fields after `reagents` appended; `recipeFields` header. All additive: an addon from minor 0 reads fields by name and ignores the rest.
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

**Phase 2b design (decided 2 Dec 2026, from the AH findings above): guide, don't drive.** The addon cannot start AH queries, buy or post. The step panel shows the current step and prints its item as a chat link; you shift-click it and press the window's Search; when the window loads listings the panel reads them and checks the step's assumption (max buy price and quantity, or post price floor), replanning if it fails; you buy and post with the window's own buttons, and the panel follows purchase and auction events to advance. The Buy / Post / Cancel buttons in the step-types table become instructions, not buttons.

**Phase 2a [impl]:** the planner engine (`Planner/Market.lua`, `Candidates.lua`, `Plans.lua`, pure Lua) and a plan window (`UI/PlanWindow.lua`). `/fahp plans` toggles the window: one tab per plan, a summary (profit, risk, capital, play time, time to sell, strengths, main risk) and the ordered steps; "Replan" rebuilds from current gold. `/fahp plans chat` prints the plans to chat, and is also the fallback if the window fails to build on this client. `/fahp set target|window|capital|session|travel <n>` sets the plans' inputs (gold, days, gold, minutes, minutes); new settings are merged into older saved variables. Planning uses only the current character's gold; bags, alts and crafting arrive in 2c. A smoke test runs Core and the UI offline against stubbed WoW globals.

**Ruleset detection [impl]:** `GetRealmName()` is empty on Forever (realm id 0). The ruleset comes from game rules: `C_GameRules.IsGameRuleActive(Enum.GameRule.X)` for `HardcoreRuleset` (10), `RPRuleset` (214), `PvPRuleset` (213). Hardcore → hardcore; RP + PvP → rp-pvp; RP → rp; PvP → pvp; none → normal. Verified 2 Dec 2026 in game for PvP (PvP true, RP and Hardcore false) and Roleplay (`/fahp status` resolved rp-alliance by detection); RP-PvP, Normal and Hardcore are inferred. `C_GameRules.GetCurrentGameModeRecordID()` also differs (PvP 14, Roleplay 16; six modes listed: 8, 14, 15, 16, 18, 4) but is unlabeled, so it is not used. `/fahp ruleset <name>` overrides detection per character; `auto` clears it. Each character's detected ruleset and faction are saved at login for multi-character plans.

**Auto-detected, saved account-wide (`SavedVariables`)**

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

- Plan picker: the four plans as cards with expected profit, capital, time, risk and a one-line strength.
- Plan view: a "Do next" step on top, then Ready now (in recommended order) and Waiting on (each wait's condition and estimate), with a running gold total.
- Step panel docked to the AH frame: item, target price, quantity, and one button (Buy / Post / Cancel / Craft) that you click.
- Slash commands: `/fahp`, `/fahp plans [chat]`, `/fahp set`, `/fahp status` (data age, house), `/fahp ruleset`, `/fahp reset`.

**Step types**

| Step | Where | Stored assumption |
| --- | --- | --- |
| Buy item ≤ price, qty | AH | max unit price, expected resale |
| Post item at price | AH | min acceptable price, deposit |
| Cancel and repost | AH | undercut threshold |
| Buy from vendor | Merchant | vendor price, resale or use value |
| Craft recipe × n | Profession window | reagent cost, output value |
| Convert item | Bags (disenchant, open, smelt) | input value vs expected output value |
| Level profession A → B | Profession window | total leveling cost, payoff it unlocks |
| Learn recipe / train | Trainer, vendor, or bags | recipe cost |
| Recurring cooldown | Profession window, on timer | profit per use, cooldown length |
| Farm item at zone | World | expected units/hour, value |
| Move items | Bank, mailbox, guild bank | bag space available |
| Vendor item | Merchant | vendor price beats AH net |
| Wait / checkpoint | Anywhere | condition: time, price, or units sold; timeout |

- **Level profession** is a parent step whose children are Craft steps. The planner picks the cheapest path from live reagent prices, recipe color and skill-up odds, minus resale of what the crafts produce. It reads your real skill after each craft, so lucky or unlucky skill-ups only change how many crafts remain.
- **Learn recipe** follows a Buy step when the recipe comes from the AH; trainer and vendor recipes are bought and learned in one step.
- **Recurring cooldown** (e.g. Transmute: Arcanite every 2 days) is tracked per character. The addon reminds you when it is ready and folds in buying its reagents.
- **Buy from vendor** covers vendor reagents and limited-stock vendor recipes bought to resell on the AH.
- **Convert** compares, say, disenchanting a green and selling the dust against posting the green. It requires the right profession or class ability (Enchanting, Lockpicking) on the assigned character.
- **Move items** covers bank deposit/withdraw, mail to or from alts, and guild bank. The planner tracks bag space so stockpiling plans stay feasible.
- **Wait / checkpoint** blocks only the steps that depend on it (see Plan structure). On timeout the planner reprices or drops that branch.

**Fields on every step:** character, location, estimated minutes, expected gold change, and the ids of the steps it depends on. When the next step belongs to another character, the addon tells you to switch.

**Re-validation (how plans keep up with the market)**

1. Before an AH step, the addon queries that one item live (cheap, not throttled like full scans).
2. If the live price still satisfies the stored assumption, the button arms.
3. If not, the step is marked stale and the planner re-runs from current holdings and gold, keeping finished steps.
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

- Every candidate is "buy on house A, sell to B": a **flip** (A = B), **arbitrage** (faction house ↔ Blackwater, both ways) or **vendor** (B is a vendor). Crafts and farms join in 2c/2d.
- **Market value** for selling is `value = min(mv, mvMed)`. Sale price = lowest listing − 1c, clamped to [0.9 × value, value]. For a flip the "lowest" is the next listing after our buy.
- **Buy side:** the cheap end of the order book is a piecewise-linear curve through (0, min), (10% of qty, p10), (25% of qty, p25); nothing beyond p25 is assumed buyable. Buy cost is the area under it. Old files without p10/p25 get one unit at min.
- **Quantity** q = min(units at or below the max buy price, sell cap). Sell cap = ⌊0.25 × soldPerDay × days⌋, or 1 when at least one sale is expected in the window.
- **P(sold)** relists each 24 h post up to 3 times within the window: P = 1 − (1 − sellThru)^n. Each failed post loses the deposit. Units still unsold at the end keep their vendor value (not zero, as the core formula assumes).
- **Deposit** = 20% of vendor sell price per 24 h post. Measured on the Alliance AH 2 Dec 2026 with `C_AuctionHouse.CalculateCommodityDeposit` (Iron Bar, vendor 2s): 10c / 40c / 120c for 12 / 24 / 48 h, i.e. 5% / 20% / 60%. The call returns nil away from the AH. Blackwater not yet measured; assumed the same.
- **Risk** per unit = 0.5 × vol × √(days held) × price + 0.2 × (1 − conf) × price × P. Days held = q / (0.5 × soldPerDay), between 6 h and the window. Low confidence counts as risk rather than being cut off (cut-off only below conf 0.05), so plans appear while data is learning, with that flagged.
- **Max buy price** = (net per unit − risk per unit) / 1.10 (a 10% margin; vendor 2%). An action must clear 5s of profit after risk.
- **Arbitrage guards** (added after the first in-game look, 2 Dec 2026): never buy above the source house's own value; and when the source market is busier (more sold per day and more listed), reject a destination value over 3× the source's. Real data showed Gold Bar at 12s on Alliance (700 sold a day) against "2g 10s" on Blackwater (7 listed), and a 99c → 60s crate; a lasting gap that size against a liquid market means the destination's price or sales are not real. A cheap one-off listing on thin Blackwater resold on busy Alliance is still allowed.
- **Time:** 1 min per buy, 0.5 min per expected post, 0.5 min per vendor sale, plus one Blackwater round trip per plan that needs one. The trip defaults to 8 min (Stormwind to Booty Bay and back, per the user) and is a setting (`/fahp set travel`), since it depends on where you are and which neutral AH (Booty Bay, Gadgetzan, Everlook) is closest. Later: estimate it from the character's zone.
- **Selection:** greedy on each plan's score, at most 20 actions, one action per (item, source house) and per (item, sink house). An action that doesn't fit the remaining gold is shrunk to what does. Quickest gold's target is profit to make, not a balance to reach (decided with the user; the window and `/fahp set` say so). It tries windows of 1, 2, 3, 5 and 7 days and keeps the first that reaches the target (profit after risk, a stand-in for P(reach) ≥ 0.8), scoring profit per day until sold. Most gold scores profit per gold spent. Low risk keeps vendor sales and items with sell-through ≥ 0.5, vol ≤ 0.15 and conf ≥ 0.3, counts risk double, and caps capital at `/fahp set capital` (default a quarter of your gold). Gold per hour scores profit per active minute within the session.
- **Steps** (2a, a fixed order rather than the full graph): at your faction AH buy everything, post what sells there, vendor; go to Blackwater, post what you brought, buy, post, vendor; come back and post what you bought there. Each step stores its assumption for 2b's live check: max buy price, post price with a floor below which the sale loses money, vendor price.
- **Strengths and main risk** are picked from computed facts (time to sell, play time, gold per hour, vendor share, buy-in, return, spread). The main risk is the first that applies: learning data, stale data, volatility, low confidence, Blackwater trip, slow sellers, else "cheap listings may be gone".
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

- [ ] Exact AH cut and deposit rules for faction houses vs Blackwater in Forever (using 5% / 15% cut). Deposit on the Alliance AH: 5% / 20% / 60% of vendor price for 12 / 24 / 48 h (measured 2 Dec 2026); Blackwater still to measure. 2b reads the real deposit before each post anyway.
- [x] Travel time to the Blackwater AH: about 8 min round trip from Stormwind to Booty Bay (user); a setting, since it varies by location. Estimating it from the character's zone is a later refinement.
- [x] Do all neutral AHs share one house? Yes: Booty Bay, Gadgetzan and Everlook all use the ruleset's one Blackwater house (confirmed by the user, 2 Dec 2026).
- [x] Confirm the house id → ruleset/faction mapping against in-game prices. Confirmed for Roleplay Alliance (119: Iron Bar 3s 65c in game = API, 1 Dec 2026); the rest match by listing volume. Recheck before publishing another ruleset.
- [x] Does the auction data depend on the ruleset id in the URL? No: identical auctions via ruleset 1 and 2.
- [x] Which item fields change value on Forever? Bonus lists (random suffixes) do; modifier type 28 and `context` don't.
- [ ] Will Hardcore get a ruleset and auctions? Its houses are polled (empty) and will fill in on their own if it does.
- [x] Does any client API report the character's ruleset? Yes: `C_GameRules` game rules (see Addon). PvP and Roleplay confirmed in game; RP-PvP and Normal still inferred.
- [ ] Forever install folder name on Windows. It is `_forever_` on macOS; setup accepts any `_*forever*_`.
- [x] Source for Forever recipe and reagent data: the API (recipes, reagents) plus DB2 tables via wago.tools (spell ids, skill-up ranges, cooldowns). See Profession data.
- [ ] Recipe sources (vendor / drop / quest): not in any data; learn from trainer and merchant windows in game.
- [ ] Seed farming rates (units/hour per zone).

**Testing**

- Collector: unit tests for ingest, sale inference (including a simulated day), market value, house mapping, client retries; an end-to-end test against a fake Blizzard API with an in-memory DB; server auth/ETag tests.
- Shared: generated Lua is executed by a real Lua 5.1/LuaJIT interpreter, including the constant-limit case.
- Planner/addon: pure-Lua tests run with a stock Lua 5.1 interpreter against a sample data file generated from `shared` (`pnpm gen:fixture`; CI fails if it is stale).
- Addon UI: manual in-game checklist; the user reports results.

**Roadmap**

1. Collector + data file + sync (data starts accumulating). **Built and deployed 2 Dec 2026.**
2. Addon detection + planner + step UI: 2a planner core + plan list (**built**), 2b AH step panel + live checks, 2c detection + crafting, 2d investments + scheduling.
3. Tuning with real sales: discount factors, farming rates.
4. Later: web dashboard and price alerts (push or Discord webhook); off-VM backups.

Out of scope for now: characters on more than one WoW account (save data is per account).
