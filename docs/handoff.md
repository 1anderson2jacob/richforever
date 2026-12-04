# Handoff: phase 2 in progress

Updated 3 Dec 2026: 2b and 2s done and verified in game, per-item risk added; **2c part 1 (detection) verified in game; 2c part 2 (crafting, planning from holdings) built, awaiting the in-game check**. Read this first, then [CLAUDE.md](../CLAUDE.md) and the relevant parts of [spec.md](spec.md) ("Planning engine" and "Addon" have the **[impl]** notes for 2a, 2b and 2s). It is a snapshot; the spec is the source of truth.

## Where things stand

- **Phase 1** (collector, data file, sync) is deployed: collector on a GCP e2-micro at `https://richforever-ah.duckdns.org` (`RULESETS=rp`, `PUBLISH_HOUSES=rp-alliance`), sync on the user's Mac via launchd every 15 min. Data started accumulating 2 Dec 2026 ~05:00 UTC.
- **2a (planner core + plan list)** is built and tested offline:
  - Collector: data-file minor 1 (`p10`, `p25`, `mvMed` item fields; recipes published, keyed by spell id, with skill thresholds and cooldowns from a committed wago.tools snapshot; weekly recipe refresh).
  - Addon: `Planner/Market.lua`, `Candidates.lua`, `Plans.lua` (flips, Alliance↔Blackwater arbitrage, AH-below-vendor; the four plans); `UI/PlanWindow.lua`; `/fahp plans [chat]`, `/fahp set`.
  - Against the real file of 2 Dec (16k items, minor 0), building all plans takes ~0.25 s in LuaJIT, and plans are thin (7 candidates) because sale data is hours old.
- **Verified in game 2 Dec 2026:** the plan window (`BasicFrameTemplateWithInset`, `UIPanelButtonTemplate`, `UIPanelScrollFrameTemplate`), tabs, item names via `C_Item`, layout with 14 steps. The first look at real plans led to the arbitrage guards (spec, "Planning engine"). Plans stay thin and noisy until a few days of sale data exist.

The user plays **Roleplay Alliance** on macOS. They commit and push themselves: give them a paste-ready `git add / commit / push` block and say whether the VM needs `git pull` or a rebuild.

## 2b (AH step panel + live checks): built 2 Dec 2026, verified in game 3 Dec 2026

"Guide, don't drive" (spec: "AH queries", and "Phase 2b [impl]" under Addon). Built and tested offline (47 Lua tests, including a smoke test that walks a plan through a simulated AH visit and fails if addon code ever calls `SendSearchQuery` / `SendBrowseQuery`):

- `Planner/Live.lua` (pure): buy and post checks against loaded listings; item keys from links.
- `Planner/Run.lua` (pure): the followed plan, saved per character; progress, retarget, skip cascades.
- `UI/StepPanel.lua`: panel docked to `AuctionHouseFrame`; events; bag-count tracking; search watchdog.
- Plan window **Follow** button; `/fahp step`, `/fahp stop`, `/fahp debug`.

**In-game checklist** (verified 3 Dec 2026: the scan worked; the footer then ran into the buttons, so scans moved to a second footer line; the user reports with screenshots; `/fahp debug` on first):

1. `/fahp plans` → Follow. Chat shows "Following …" and step 1 with an item link.
2. **Verified 2 Dec 2026** (panel docks; side `own`). Open the Alliance AH: the panel docks to the right of the window; debug prints `auction house side: own`. At a Blackwater auctioneer it must print `neutral` (goblins: `UnitFactionGroup("npc")` assumed nil).
3. **Verified 2 Dec 2026** with Heavy Leather Ball (a commodity on Forever: listed by price with seller counts) and Copper Bar (commodity rows read: `unitPrice`, `quantity`, `numOwnerItems` present). Shift-click the link, Search, click the item: debug prints `results for <id>: N rows`; the panel's "Live:" line appears with sensible numbers (commodity: `unitPrice`, `quantity`, `numOwnerItems`).
   Also verified 2 Dec 2026: the panel without a plan ("press Follow") and the plan window's Follow / Stop toggle.
4. **Verified 2 Dec 2026:** Scalping Tomahawk of the Monkey: the link `item:4561::::::::44:1484:::1:12721::::::` carries bonus id 12721 in the API's numbering, the addon keys it `4561:12721`, and that key is in the data file (3 listed, 3 rows loaded). The browse `itemKey.itemSuffix` (14455) is a different id space and is not used.
5. First try 2 Dec 2026 (1 Heavy Leather Ball, then Done): purchases arrive by **mail** on Forever, so bag-count buy tracking saw nothing. Buys now count `COMMODITY_PURCHASED` / `ITEM_PURCHASED` (debug prints each); plan order stays buys-then-posts per AH (one mailbox trip). Second try (2 Superior Healing Potions): no `COMMODITY_PURCHASED`; "Bought" moved only at the mailbox (bag fallback). Now also listening to `COMMODITY_PURCHASE_SUCCEEDED` (reads the buy dialog), the "won" notification and `AUCTION_HOUSE_PURCHASE_COMPLETED`. Third try: `COMMODITY_PURCHASE_SUCCEEDED` and `COMMODITY_WON` both fire (buy tracking verified for commodities), but the step ended early: the live check retargeted on the listings the window reloads after a purchase. Fixed (retarget only before the first purchase). **Verified 2 Dec 2026** (2 of 28 Superior Healing Potions): "Bought 2 of 28" at once, step stays open, live total matches the listings. The reload after a purchase showed `0 rows, partial` before the full list (the cause of the early skip). `AUCTION_HOUSE_PURCHASE_COMPLETED` also fires for commodities, with an auction id the addon hasn't read; it is ignored, no double count. Buy some: "Bought n of m" rises at each purchase (before the mail is collected); the step finishes at the target.
6. **Verified 2 Dec 2026** (Superior Healing Potions). Post: "Posted n of m" rises while the AH is open; the deposit line matches the window's. Durations are 8 / 24 / 48 h (user); post steps now say which (8 h for fast sellers), so also check the panel's "Deposit … for 8 h" matches the window with 8 Hours selected.
6b. Out of order (added 2 Dec 2026): with buy steps left, pick an already-collected item on the Sell tab: its post step should take over the panel (needs the Sell tab's listing load to fire `COMMODITY_SEARCH_RESULTS_UPDATED`; `/fahp debug` shows `results for <id>`), then plan order resumes. First try (Goldthorn, whose post is at Blackwater): nothing happened, correctly, but silently; now the panel says where the item's step is. To check: that note appears, and the trip step's "Take with you" list.
7. Done / Skip / Stop / Link behave; `/reload` keeps the place.
8. The watchdog stays quiet during normal searching (a false warning means `..._RESPONSE_RECEIVED` doesn't follow every `..._SENT`).

Still open: Blackwater's deposit, `/run print(C_AuctionHouse.CalculateCommodityDeposit(3575,2,10))` at a neutral AH (400 means the same rates as Alliance); the post panel's deposit line also shows it.

**After the checklist (2–3 Dec 2026), UI work with the user** (all in the spec under Addon, "Screens", and Planning engine): a standing step panel with icon, headline, figures, progress bars, browsing, a Menu, and a Plans text button (the plan window has a Steps one); a plan window of figures and step rows (tooltips, done/current marks, click to open a step), per-plan target boxes, Reload data; action and coin colors, coin icons on trial (`/fahp coins` switches to letters), hover descriptions on buttons (`UI/Style.lua`); a minimap button; "Go to the Alliance AH" as step 1; purchases tracked by `COMMODITY_PURCHASE_SUCCEEDED` / the won notification (they arrive by mail); the panel follows the item you open; Replan keeps what you hold; skipped buys stay out until newer data; replan suggestions; 8 h posts for fast sellers; a 10x faster planner (shortlist). The user verifies each change in game after `rsync -a --exclude Data --exclude tests addon/ForeverAHPlanner/ "/Applications/World of Warcraft/_forever_/Interface/AddOns/ForeverAHPlanner/"` and `/reload`.

**All of the above verified in game 3 Dec 2026** (checklist steps 7 and 8, the minimap button, the step-1 trip, Reload data reopening the plan window, coin icons). 2b is done.

Known limits worth remembering: data loads only at login or `/reload`; after the Mac sleeps, the first sync lands a few minutes after wake (the user declined a run-at-game-start trigger). Plans are thin and risk is "high" while sale history is short.

## 2s (AH scan): scan built and verified in game 3 Dec 2026

3 Dec 2026: Auctionator showed that AH queries from addon code **do** work on Forever (spec: "AH queries from addon code do work"), overturning the 2 Dec conclusion behind "guide, don't drive". The user ran Auctionator's summary scan (10,908 items), its replicate scan (10,876) and its Selling-tab item search, all answered. The user chose to do 2s before 2c.

Built (spec: "Phase 2s [impl]"): `Planner/Scan.lua` (pure: the collector's min / p10 / p25 / market value ported, one-string encoding, overlay on the file's house), `UI/Scanner.lua` (the replicate flow copied from Auctionator's `Source_ModernAH/FullScan/Mixins/Frame.lua` in the user's install), Compat calls, `/fahp scan`, Menu > Scan the AH, footer and `/fahp status` lines, replan suggestion and skip expiry on a scan. 81 Lua tests, including a simulated scan. Against the real file: aggregate + overlay + all plans under 0.1 s (LuaJIT, JIT off), about 300 KB saved per house.

**In-game checklist** (verified 3 Dec 2026: the scan worked; the footer then ran into the buttons, so scans moved to a second footer line; `/fahp debug` on first; Auctionator's scan shares the 15-minute limit, so don't run both within 15 minutes):

1. Copy the addon over and `/reload`. At the Alliance AH: `/fahp scan`. Chat: "Scanning the Alliance AH...", debug "scan answered: N auctions", the panel's last line counts up, then "Scanned the Alliance AH: N auctions of M items". M should be close to Auctionator's 10,876.
2. `/fahp plans`: footer ends "AH scanned 0m ago"; `/fahp status` lists the scan. Plans may differ from before (fresh listings).
3. `/fahp scan` again: "next in 14:xx".
4. `/reload`: the footer still says scanned (saved); a data file that arrives later and is newer replaces it at login.
5. Optional: close the AH mid-scan ("Scan stopped"); Menu > Scan the AH greyed out away from the AH.
6. Later, at Blackwater: a scan there is saved as the Blackwater house ("Blackwater scanned" in the footer).

Watch for: the no-answer message after 90 s (would mean the call is ignored from this addon's code, unlike Auctionator's), a long freeze while reading, many "unreadable" auctions.

**Show in the AH** (built and verified in game 3 Dec 2026, with item links and the step-switching change; spec "Show in the AH [impl]"): clicking the step panel's item icon (or Menu > Show in the AH) opens the item's listings via `AuctionHouseFrame:SelectBrowseResult`; items with variants get a name search. Checklist:

1. Follow a plan, open the Alliance AH, browse to a buy step, click the icon: the window shows that item's listings and the panel's "Live:" line appears (debug: "show item N: shown").
2. **Buy one unit** from listings opened this way with the window's Buy Now: it must go through with no "Interface action failed because of an AddOn" error. This is the open risk: the addon, not your click, set the window's item.
3. On the Sell tab, click the icon: it switches to Buy and shows the listings.
4. A random-suffix item (if a plan has one): the name is searched, you click the row.
5. Item links (user's request): open the chat box (Enter), click the item name in the panel's headline: its link goes into the chat box. With the AH open and no chat box, it goes into the AH search box. With neither, chat opens with the link. Shift-click a plan window row: same.

Possibly next: an automatic scan on AH open when the last is over 15 minutes old (ask the user).

## Per-item risk: built 3 Dec 2026

The user asked for each item's risk in both windows, gray "learning" until 3 days of history (spec: "Per-item risk [impl]"). On the real file (1.6 days) every step reads "learning"; forced to 9 days, today's data gives medium/high with "few sales seen". Check: plan window rows show a gray "learning" column; a row's tooltip and the step panel say "Risk: learning, 2g: 1 of 3 days of history, ...". After 5 Dec the levels should turn colored. A plan followed before this change has no risk on its steps (the user hit this): Replan fixes it; followed runs keep the risk from when they were made.

## 2c (detection + crafting): part 1 verified, part 2 built 3 Dec 2026

The user chose (3 Dec 2026) to split 2c: **part 1 detection**, checked in game, then **part 2 crafting and replanning from holdings**. Also decided: plans may sell held items as they are only if they are unbound **trade goods and consumables** (item classes 0, 3, 5, 7), never gear, recipes, quest items or soulbound; any held item can still feed crafts.

**The user's Roleplay Alliance character has Herbalism and Alchemy** (3 Dec 2026). Build and test 2c against those: herbs gathered or bought, Alchemy recipes known (potions, elixirs, flasks) and the Alchemy transmute cooldowns already in the recipe data (Arcanite 47 h, the elemental transmutes, Iron to Gold and Mithril to Truesilver). Herbalism makes Farm steps for herbs relevant (2d; needs the seed farming rates still open in the spec).

**Part 1, built** (spec: "Phase 2c part 1 [impl]"): `Planner/Holdings.lua` (pure: tally, merge, sellable filter, recipes, cooldowns), `Core/Detect.lua` (events → readings saved per character), Compat readers (`ContainerSlots`, `BagIds`, `BankIds`, `InboxContents`, `Professions`, `ProfessionWindow`, `RecipeCooldown`, `SpellName`, `ItemClass`, `Listen`), `/fahp status` lines, `/fahp held [name]`, `/fahp recipes`. 94 Lua tests (new: `tests/test_holdings.lua`, and a smoke test walking bags, bank, mail, professions, the Alchemy window, a transmute cast, a linked window). API shapes came from the client's own source (`Gethe/wow-ui-source`, branch `forever`: Forever's UI has `Camelot/` variants; bank tabs, retail Professions frame, `GetProfessions` returning first aid in the archaeology slot).

**Part 1 verified in game 3 Dec 2026** (the user: "all works as far as I can tell"; the individual readings, e.g. Alchemy's skill line id 171, weren't reported back). Its checklist, for reference:

1. `/fahp status`: a "Held:" line with your bags (count and kinds), "bank not seen yet", "mailbox not seen yet"; "Trade goods and consumables: N kinds, worth about X at your AH"; "Professions: Alchemy a/b, Herbalism c/d"; "Alchemy recipes: open its window once"; no Herbalism recipes line. `/fahp debug` lists any events the client rejected: report them.
2. `/fahp held`: your herbs and potions with counts and "(bags n)"; gear isn't listed, only counted in the gray last line. Check a random-suffix green isn't listed and a soulbound item isn't either.
3. Open the bank: debug "bank read: N slots, M kinds" (N should be your bank's slot count; 0 / "no bank tabs readable" means the tab ids are wrong). `/fahp status` then shows "bank n (k kinds), 0m ago"; `/fahp held` shows "(bags a, bank b)" for items in both.
4. Open the mailbox with something in it (an AH purchase): debug "mailbox read: x of y mails, ..."; status shows the items and any gold in mail.
5. Open Alchemy: debug "profession window Alchemy (ID), skill a/b: n known of m listed, k in the data file, c cooldowns read". **The id should be 171** and k should equal n (or say which aren't: `/fahp recipes` counts them). n = the recipes you know. If n is 0, `learned` or the recipe list call differs on Forever.
6. `/fahp recipes`: "Alchemy (skill a/b, n known, ...): Elixir of ..., Minor Healing Potion, ...". If you know a transmute: "Cooldowns: Transmute: X ready / in 1d 2h" matching the game's tooltip.
7. If you can cast a transmute (or Iron to Gold): debug "cooldown started: ..." and `/fahp recipes` shows the full cooldown for it and the other transmutes of its category.
8. Learn a new recipe (optional): debug "learned recipe ...".
9. Log in another character: `/fahp status` on it lists the first one's gold under "Gold on your other characters".

**Part 2, built 3 Dec 2026** (spec: "Phase 2c part 2 [impl]"): held sales and crafts in `Candidates.lua` (`EvaluateHeld`, `EvaluateCraft`, `FromHoldings`), packing with a shared held pool and reagent offsets in `Plans.lua`, Collect / Buy from vendor / Craft steps, their tracking in `UI/StepPanel.lua` (casts via `UNIT_SPELLCAST_SUCCEEDED`), plan window rows, `Core.lua` feeding `held`, `known`, `ready`, `reserve`. The fixture gained Minor Healing Potion (2330: Peacebloom, Silverleaf, Empty Vial from a vendor). 103 Lua tests, including `tests/test_crafting.lua` and a smoke test walking collect → AH → vials → 60 casts → posts. Decisions made along the way (from first tries on the fixture): herbs held go into potions before being sold raw; no vendor sale of a held item the AH pays more for; no buying more of an item you hold to sell.

**In-game checklist for part 2** (`/fahp debug` on; copy the addon over, `/reload`; open the bank, the mailbox and Alchemy once first, so holdings and recipes are current):

1. `/fahp plans`: plans now include your held herbs and potions and Alchemy crafts where they pay. Look for "Collect N items from your bank" first when the plan uses banked items, "Craft N x <potion>" rows (turquoise), "Buy N x Crystal Vial ... each" (from a vendor), "47 h cd" on a transmute. Strengths may say "Uses N items you already hold" / "N crafts from your recipes". Report anything that looks wrong: selling herbs you'd rather craft, crafts that look unprofitable, steps out of order.
2. Hover a Craft row: its reagents. Hover a post of a crafted item: the break-even ("not below") should cover the reagents.
3. Follow a plan with a craft. Collect step (if any): take the items out of the bank; the step finishes when they're in your bags.
4. Buy the reagents at the AH as before (they arrive by mail), collect them from the mailbox.
5. Buy from vendor step: open a vendor that sells the vial, buy them; it finishes at the planned count.
6. Craft step: the panel shows CASTS / MAKES / COOLDOWN and "In bags: a/b <reagent>" (yellow when short). Craft in the Alchemy window: debug "craft cast n for step k"; "Crafted n of m" rises; it finishes at m. Crafting all at once with the window's "Create All" should count each cast.
7. Post the crafted items: their post step comes next.
8. Transmute (if you know one and it's ready): one cast; afterwards `/fahp recipes` shows its cooldown and Replan leaves it out.
9. Replan mid-plan: posts of items you bought or crafted carry over (after the trip step), and the new plan doesn't sell those units twice.

Watch for: a "Craft" step whose spell id doesn't match the window's (casts not counted: then recipe ids aren't spell ids on Forever), vendor reagents not sold by any vendor near you (the vendor-items list in `packages/shared/src/vendor-items.ts` is a guess per item), plans too eager to craft on thin sale data ("learning" risk applies).

Next after part 2: **2d** investments (leveling, learning recipes) + scheduling (cooldown reminders, waits), and Farm steps for herbs (needs seed farming rates).

## Verified platform facts worth knowing up front

All in the spec; the ones that bite:

- AH queries from addon code work on Forever (3 Dec 2026; the 2 Dec "not answered" finding was wrong): `ReplicateItems`, `SendBrowseQuery`, `SendSearchQuery`, `AuctionHouseFrame:SelectBrowseResult`. Send one at a time when `IsThrottledMessageSystemReady()`, and search an item only once `GetItemKeyInfo` returns data. Auctionator (installed in the user's AddOns) is a working reference.
- WoW Lua 5.1 has a per-function constant limit; large maps must go through `chunkedFill` in `packages/shared/src/lua.ts`.
- On Forever `GetRealmName()` is empty. The ruleset comes from `C_GameRules.IsGameRuleActive(Enum.GameRule.PvPRuleset|RPRuleset|HardcoreRuleset)`.
- In-game `/run` macros are capped at 255 characters; keep test snippets short. The user sends screenshots of chat output.
- Item keys: `id` or `id:bonus.lists` (bonus lists are random suffixes).
- The latest snapshot's `mv` can be a troll price when cheap supply sells out; price sales against `min(mv, mvMed)` (the planner's `value`).
- Inferred sale rates count cancellations; thin Blackwater markets can look busier than they are.

## Working environment notes

- pnpm: use `npx pnpm@10.34.9 …` (the user's corepack pnpm is broken). Run from the repo root.
- Lua tests run with LuaJIT locally (`sh scripts/lua-test.sh`); CI uses lua5.1.
- Probing the real API: `packages/collector/.env` holds the user's Blizzard credentials (gitignored; never print it). Put throwaway scripts in the session scratchpad as `.mts` files that import from `packages/collector/src` by absolute path (bare `zod` imports don't resolve from the scratchpad), and run them with `npx tsx` from `packages/collector`.
- The real synced data file is at `/Applications/World of Warcraft/_forever_/Interface/AddOns/ForeverAHPlanner/Data/ForeverAHData.lua`; running the planner against it with LuaJIT is a quick sanity check.
- A context-mode hook redirects `curl`/inline HTTP in Bash; a Node script file using `fetch` works.
- Docker isn't installed on the Mac, so the Dockerfile and compose changes can only be tested on the VM.
