# Handoff: phase 2 in progress

Updated 21 Dec 2026: **the step panel is an accordion that looks like the quest tracker** (the look not yet checked in game); see "Step panel accordion" below for the checklist.

Updated 10 Dec 2026: **collector work, not planner work.** A forecast backtest now runs weekly on the VM (`/backtest`), and polls went from 20-28 minutes to under a minute (history tables keyed by time); see "Collector: forecast backtest and poll speed" below. Neither changes the planner or the data file. The planner's next step is still Part C (below).

Updated 9 Dec 2026: **location-aware planning Part B is built and checked in game** (items 1-5 and 7; item 6, a vendor in another city, waits for one to come up), plus fixes from that testing (below). Part A is done too. **Next: Part C, the Guide me button**; two design questions are open for the user (see "Next"). Then "open to changing professions". The settings tab is built and checked in game; the VM publishes data minor 3 (rebuilt 7 Dec 2026). Earlier: phase 2 through **2d part 2's leveling is built and checked in game**. Done: 2a, 2b, 2s, per-item risk, 2c, 2d part 1 (scheduling, recurring cooldowns, learning cap; in use, no checklist report), and 2d part 2's AH recipes (data minor 2, deployed), trainer recording and leveling (with the Leveling tab). **Profession ranks in leveling (the last piece of 2d) are built and checked in game** (checklist items 1-3 and 6; 4 and 5 wait for Triage and a trainer offering a next rank). **Next: a settings tab** (a new milestone, where "open to changing professions" / new professions will go). Farming is deferred. Read this first, then [CLAUDE.md](../CLAUDE.md) and the relevant parts of [spec.md](spec.md) ("Planning engine" and "Addon" have the **[impl]** notes for 2a, 2b, 2s, 2c and 2d part 1; "Investments" has 2d part 2's: AH recipes, trainer recording, leveling). It is a snapshot; the spec is the source of truth.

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

## 2c (detection + crafting): done 3 Dec 2026

Split by the user into two parts, both committed (`a410bca`, `b81f4d2`). Spec: "Phase 2c part 1 [impl]" and "Phase 2c part 2 [impl]" under Addon.

- **Part 1, detection** (verified in game): `Planner/Holdings.lua` (pure), `Core/Detect.lua` (events), Compat readers. Gold, bags, bank tabs, warband bank, mailbox, professions, known recipes (from the profession window; recipe ids are spell ids, confirmed: all 41 of the user's Alchemy recipes match the data file), cooldowns (window + own casts). `/fahp status`, `/fahp held [name]`, `/fahp recipes`. API shapes came from the client's own source (`Gethe/wow-ui-source`, branch `forever`; Forever's UI has `Camelot/` variants). To fetch more of it, a Node script with `fetch` against `raw.githubusercontent.com/Gethe/wow-ui-source/forever/<path>` works (no `gh` CLI installed).
- **Part 2, crafting and planning from holdings** (in use in game, fixed from the user's reports): held sales (trade goods and consumables only, the user's rule) and crafts from known recipes in `Candidates.lua`, a shared held pool and reagent offsets in `Plans.lua`, Get (collect) / Buy from vendor / Craft steps, Replan from holdings with the followed plan's units reserved.
- **Fixes after first use (3 Dec 2026):** reagent and vendor buys show their craft's risk; "Collect" became "Get" (cut off in the action column); casting a recipe counts toward its Craft step even while that step waits for buys, and Menu > Do step now works on waiting steps; a reagent buy finished short shrinks the crafts using it in plan order; the Get tooltip lists one item per line (a tooltip's first line doesn't wrap); the step panel's message area scrolls, and its item lists (Get, Craft reagents, Take with you) are rows like the plan window's, with the list title fixed above the scroll area.
- **Confirmed in game by the user (3 Dec 2026):** casts counted by the out-of-order fix, short reagent buys shrinking crafts, the panel's scrolling and rows.
- **The user's main character, Furry** (Roleplay Alliance), from their saved variables 3 Dec 2026: Alchemy 280/300 (41 recipes), Herbalism 225/300, First Aid 225/225 (14), Cooking 140/225 (14), Fishing 131/225. Saved variables are readable at `/Applications/World of Warcraft/_forever_/WTF/Account/<account>/SavedVariables/ForeverAHPlanner.lua` (written at `/reload` or logout); loading it plus the data file into the pure planner with LuaJIT reproduces the user's plans offline (that's how the transmute question below was answered).

## 2d part 1 (scheduling + recurring cooldowns + learning cap): built 3 Dec 2026

The user split 2d and chose this part first, and chose "cap while learning" for the bulk-buy question. Spec: "Phase 2d part 1 [impl]" under Addon. 108 Lua tests pass, including a smoke test of cast, wait, reminder and second cast. On the real file and Furry's saved variables (1 day of history), the quickest plan's profit drops from 36g to 24g under the learning cap; Iron to Gold appears as 14 casts over the quickest plan's 7-day window, sold to a vendor; Arcanite (31 h left on its cooldown then) wasn't picked.

**In-game checklist** (copy the addon over, `/reload`):

1. `/fahp plans`: a plan with a transmute shows "Craft 2 x Arcanite Bar" (or more Gold Bars) with "47 h cd", or "in 31 h" in yellow when its cooldown is running; the row tooltip says "Cast once each time its 47 h cooldown ends".
2. Follow it. A ready cooldown cast is the first step (before the trip to the AH, if its reagents are in your bags). The panel says "Cast it now, then again each time it's ready (every 47 h)".
3. Cast it: "Crafted 1 of 2", the plan moves on, and the bar's post opens (only the bar made). Done on that post before the second cast keeps it open.
4. With everything else done: chat "Nothing to do until Transmute: Arcanite is ready in ...", and the panel shows the craft with that line. Browsing it with < > shows "cooldown ready in ...".
5. For a 1 h cooldown (Iron to Gold): after the hour, chat "Ready: Transmute: Iron to Gold is off cooldown. Step N: ..." and the panel switches to it. After a logout past the cooldown, the same line appears at login.
6. Plans are smaller while data is learning (a third of the usual share today, two thirds once the file says 2 days of history).

Open questions for the user: the play model behind short cooldowns (one session a day of the session setting; `/fahp set session` raises it); whether reminders should also cover known cooldowns outside the followed plan.

## 2d part 2, first piece (recipes from the AH): built 3 Dec 2026, deployed and checked in game 4 Dec 2026

Deployed 4 Dec 2026: the VM's first recipe-item refresh ran, and the synced file (minor 2) carries 1,809 recipe items. The user checked the Investments tab in game ("Looks good!"); the Learn step finishing on learning a recipe hasn't been reported yet.

The user split investments into four pieces and chose AH recipes first (then trainer recording, leveling, new professions), with "a tab plus in plans". Spec: "[impl] 2d part 2, recipes from the AH" under Investments, and data file "Minor 2". 114 Lua tests, 38 collector tests.

- **Data:** data file minor 2 adds `recipeItems` (recipe item → { spell, skill level }). The API names the taught spell for only 211 of 1,972 recipe items, so the wago snapshot (`snapshot:wago`, now also writing `recipeItems` from `ItemXItemEffect` + `ItemEffect` TriggerType 6) supplies it; the API supplies the skill level. The collector looks up each new recipe item once (`recipe_item` table, migration 3).
- **Deploy (done 4 Dec 2026):** on the VM, `cd ~/richforever && git pull && cd deploy && docker compose build collector && docker compose up -d` (the repo is at `~/richforever`; running from elsewhere fails with "not a git repository"). Its first recipe-item refresh runs on the next poll after the deploy (about 1,840 item lookups, 35 s); the data file then carries `recipeItems`. Until then the Investments tab is empty ("No recipe for your professions is on your AH ...").
- **Addon:** an Investments tab (fifth tab; input "Pays back in", `/fahp set payback`, default 14 days), Learn steps, and the Most gold plan may buy and learn a recipe that pays back within its window.

**In-game checklist** (after the VM is updated and a sync has brought a minor-2 file; `/fahp status` doesn't show the minor, so check the tab):

1. Open each profession window once (Alchemy, Cooking, First Aid), then `/fahp plans` → Investments. Offline on 3 Dec data it would list Recipe: Elixir of Minor Agility (about 25s, pays back in about a day while learning).
2. Hover the Buy row: "Teaches Elixir of Minor Agility (skill 50). Crafting with it nets about ... a day after risk; pays for itself in N days."
3. Follow, buy it, collect it, right-click it: chat "Step 3 done: learned Elixir of Minor Agility." and the tab no longer offers it; the Most / Quickest plans may now craft it.
4. Check the Investments tab's five figures fit (COST, PER DAY, RISK, PAYS BACK, YOUR TIME) and the five tabs fit across the window (114 px each).

## 2d part 2, second piece (trainer recording): built and checked in game 4 Dec 2026

Checked by the user 4 Dec 2026: Alchemy (6 recipes) and Cooking (7) trainers recorded; only services not yet learned were listed (the window's default filters), with costs 45c to 36s. The Investments tab was empty, correctly: none of the 13 trainer recipes leads to a craft that pays, and the best AH recipe paid back in 25 days (limit 14). A Train step hasn't been followed in game yet (nothing qualified).

Spec: "[impl] 2d part 2, trainer recording". Addon only (no collector change, no data-file change). 117 Lua tests.

**In-game checklist** (`/fahp debug` on first):

1. Visit your Alchemy trainer. Chat: "Recorded the Alchemy trainer: N recipes with their cost and skill (M not matched)." Debug lists each service not matched (by name) or left out because two recipes share its name. Report how many weren't matched, and whether chat asked you to tick 'Unavailable' (then tick it, close and reopen: N should grow).
2. Same at your Cooking and First Aid trainers.
3. `/fahp status`: "Trainers recorded: Alchemy N recipes (0m ago), ...".
4. `/fahp plans` → Investments: trainer recipes that pay back appear first as "Train <recipe>" rows (price = the trainer's cost, "N d back").
5. Follow, go to the trainer, train it: chat "Step 1 done: trained <recipe>."

Watch for: a trainer service whose name differs from the recipe's spell name (it shows in the debug list), and `IsTradeskillTrainer` being false at a profession trainer (nothing recorded, debug "not a profession trainer").

## 2d part 2, third piece (leveling): built 4 Dec 2026, checked in game 6 Dec 2026

Checked 6 Dec 2026: the Leveling tab and Level steps work (after three fixes the user asked for: professions grouped can / can't level, "from a vendor" on vendor buy rows, the SKILL figure in a wide column; and a profession click that was ignored when its path stopped short). `/fahp skillups` matched the linear formula from 30% up; the 20-29% bucket was polluted by crafts at First Aid's maximum (now not logged; the user may run `/fahp skillups reset`).

The user asked to look up skill-up chances online rather than test them first; findings and the model are in the spec ("[impl] 2d part 2, leveling"). The user has no Working Overtime talent. Addon only. 121 Lua tests.

**In-game checklist** (open each profession window once first):

1. `/fahp level cooking`: chat shows the path to 225 (about 245 casts on 4 Dec data, two recipes learned on the way). `/fahp level first aid 300`: "First Aid stops at 225 until you train the next rank".
2. `/fahp plans` → Investments: the Alchemy bundle (level 280→290, then learn a recipe; about 5 days' payback on 4 Dec data), with Level and Learn rows; the Level row's tooltip lists each stretch.
3. Follow it (or `/fahp level alchemy 290 follow` for leveling alone). At the Level step the panel shows SKILL, the recipe to craft now and its chance; each skill point moves the bar; at the target chat says "Step N done: Alchemy is at 290."
4. After some crafting, `/fahp skillups`: predicted vs observed skill-up rates per tenth. Report these; they tell us whether the formula holds on Forever.
5. **Leveling tab** (added 6 Dec 2026 at the user's request): `/fahp plans` → Leveling. Rows per profession on top (click one to plan it); "Level to" box; COST / UP FRONT / CASTS / SKILL / YOUR TIME; Follow. Check the six tabs fit (95 px each; "Most by deadline" is now "Deadline").

## 2d part 2, last piece (profession ranks): built 6 Dec 2026, checked in game 6 Dec 2026 (items 1-3, 6)

Spec: "[impl] 2d part 2, profession ranks" (research, rules, planning, step). Addon only (no collector or data-file change). 126 Lua tests. Leveling and Investments now plan past a profession's maximum: a **Rank** step (Train / Read / Quest) where the path reaches the old maximum. Rules live in `Planner/Ranks.lua` (crafting professions train every rank, Artisan at a named trainer; Cooking and First Aid: Expert from a book, Artisan from a quest). **Training costs are in no source**: a trainer's is recorded when you see it (a service named after the profession, or the "step" one), else counted as nothing and said so. Character level gates ranks (`UnitLevel`).

**In-game checklist** (copy the addon over, `/reload`, open each profession window once). **Items 1, 2, 3 and 6 checked by the user 6 Dec 2026; 4 and 5 not yet** (they need doing Triage, and a trainer that offers a next rank):

1. `/fahp plans` → Leveling: First Aid's row reads "to 300: about N casts, costs X; Artisan at 225 (quest)" (it was "at its maximum"). Click it: after the AH trip and vendor reagents comes "Quest Triage for Artisan First Aid (Doctor Gustaf VanHowzen, Theramore Isle (Dustwallow Marsh); level 35; up to 300)", then Level / Learn steps. Hover it: the note and "Raises your First Aid maximum from 225 to 300."
2. `/fahp level cooking 300`: chat lists "at 225: Artisan Cooking from the quest Clamlette Surprise (Dirge Quikcleave, Gadgetzan inn (Tanaris)), about 2g", and the Leveling tab's steps buy 12 Giant Egg, 10 Zesty Clam Meat, 20 Alterac Swiss on the AH trip.
3. Follow it (`/fahp level first aid 300 follow`): the panel shows "Quest Artisan First Aid" with COST / MAXIMUM "225 to 300" / LEVEL 35. For Cooking's quest, the items appear as rows with how many you hold.
4. After doing Triage and training Artisan First Aid at the doctor: chat "Step N done: Artisan First Aid can now reach 300." (it watches the skill list's maximum). **Report**: whether the doctor charged for Artisan (and how much); if he's a trainer window, whether chat said "and the rank Artisan for ..." (with `/fahp debug`, whether the service was matched; it records only when some recipe there also matches).
5. Any profession trainer that lists a next rank (an alt, or a new profession): chat "Recorded the X trainer: ..., and the rank Journeyman for 5s". Report the cost and the rank's name / subtext as shown (the step index may be nil on Forever; the addon also takes a service named after the profession).
6. Investments may now show a Cooking bundle through Artisan (on 6 Dec data: to 250, then a recipe, 13 days' payback).

Open: whether Triage really allows level 35 (one guide says the quest is level 45); costs of Journeyman / Expert / Artisan training on Forever.

## Max risk in place of the Low risk and Gold / hour plans: built 6 Dec 2026, verified in game 7 Dec 2026

The user's request after 2d: remove the Low risk and Gold / hour tabs, and give Quickest and Deadline each a **Max risk** dropdown. Decided with the user: the cap is per step (no step above the level), default High (plans as before), and the low-risk plan's capital cap moves to the settings tab (`settings.maxCapitalCopper` is kept but unused; `/fahp set capital` is gone). Spec: "Max risk [impl]" under Planning engine. 126 Lua tests. On the real data, Medium cut Quickest's risk from 31g to 2g at half the after-risk profit. **Fixed after the user's first try:** Low dropped every low-risk row and left only vendor sales, because it also applied the old low-risk plan's steady-seller filter, which the risk column doesn't show; Low now means the column's level only (Quickest at low: 6 low-risk AH sales plus vendor sales, 9g 41s).

**In-game checklist** (copy the addon over, `/reload`):

1. `/fahp plans`: four tabs (Quickest, Deadline, Investments, Leveling), wider than before, filling the row.
2. On Deadline and Quickest, the header line shows a **Max risk: high** button left of the Window / Profit goal box (on Investments and Leveling it's hidden). Check it doesn't overlap the plan's name, also while following a plan ("following: 0 of 8 done").
3. Click it: a menu of low / medium / high with a line each, the current one's radio button filled. Pick medium: the button reads "Max risk: medium" (yellow), the plan rebuilds, and every row's risk column is medium, low or none. The other plan keeps its own setting.
4. Pick low: rows marked low stay, alongside vendor sales (none); nothing medium or high. The main risk line says "... at low risk or lower" when the goal is missed.
5. `/fahp set risk quickest high` and `/fahp set` (lists the risk line last).

## Scan takes over the step panel: built 6 Dec 2026, verified in game 7 Dec 2026 (both windows)

The user's request: a scan takes the step panel over until it ends, then the step from before comes back. Spec: "Scan takes over the step panel [impl]". 127 Lua tests.

**In-game checklist** (copy the addon over, `/reload`; scans are one per 15 minutes):

1. Follow a plan, open the Alliance AH, browse to another step with >, then Menu > Scan the AH: the panel shows the spyglass, "Scanning the Alliance AH", AUCTIONS / READ / LOADING and a blue bar that fills while reading; the title ends "- scanning"; Done, Skip, < > are greyed.
2. When chat says "Scanned the Alliance AH: ...", the panel shows the step you'd browsed to again.
3. Close the panel (its X), wait out the 15 minutes, `/fahp scan`: the panel opens for the scan and closes when it's done.
4. Closing the auction window mid-scan: "Scan stopped", and the step comes back.

## Replan without freezing: built 6 Dec 2026, verified in game 7 Dec 2026 (no freeze)

Replan held the game about 0.5 s. The user wanted it faster and non-blocking (chunked), if the code stays simple and plans don't change. Done: the item shortlist is kept while the market data is the same and `Market.View` lost its per-call closure (Replan's build about half as long, plans identical), and plans now build a slice per frame (a coroutine, `Market.Pause` in 10 loops, 8 ms a frame) behind Blizzard's spinner. Spec: "Replan speed" and "Building over frames". 130 Lua tests.

**In-game checklist** (copy the addon over, `/reload`, `/fahp debug` on):

1. `/fahp plans` → Replan: the rows dim, a spinner turns with "Planning...", Follow and Replan grey out; the game keeps moving (try turning the camera while it plans). The plans then appear. Chat: "plans rebuilt in N ms over F frames, window drawn in M ms". Report N, F and M.
2. If the spinner doesn't show (no `SpinnerTemplate` on the client), "Planning..." text should still show.
3. Follow a plan, Menu > Replan: the step panel dims its step and shows a spinner with "Planning..." (the same word as the plan window), Done / Skip / < > grey out, the entry is greyed; then "Plan updated" and the new step.
4. Change the Profit goal or Max risk: same spinner, then the new plan.

## Leveling tab: steps scroll on their own: built 6 Dec 2026, verified in game 7 Dec 2026

The user's request: on the Leveling tab only the steps scroll; the profession rows and "The way there" heading stay put above them. Check: `/fahp plans` → Leveling, scroll the steps (mouse wheel and the scroll bar): the professions stay; clicking a profession still plans it; other tabs scroll as before; the "Planning..." dimming covers the professions too.

## Cooldown casts, held + crafted sales, thin-margin risk: built 7 Dec 2026, cast steps and their order verified in game 7 Dec 2026

From the user's screenshot (Quickest: "Craft 3 x Arcanite Bar", "Post 3 x Arcanite Bar" high risk with "steady prices and regular sales", and the bar in their bags ignored). Spec: "Step per cast" (Recurring cooldowns), "Thin margins" (Per-item risk), the Selection exception. 131 Lua tests. On the 7 Dec data the transmute costs about 33g in reagents for about 6g profit (risk 38% of it), so "high" is right; only the reason was missing.

**In-game checklist** (copy the addon over, `/reload`, Replan; the transmute must be ready and worth it, as it was on the user's scan):

1. A plan with the transmute: "Craft 1 x Arcanite Bar  cast 1 of N" with the other crafts, its "Post 1 x Arcanite Bar" with the other sales; the later casts ("cast 2 of N", "in 47 h") at the very end of the plan, each followed by its post (moved there 7 Dec 2026 at the user's request). Hover the post: "Risk: high, ...: steady prices and regular sales, but a thin margin: the risk is N% of a ... profit."
2. With an Arcanite Bar in your bags: a separate "Post 1 x Arcanite Bar" for it, early in the plan (no craft needed).
3. Follow it, cast the transmute: "Crafted 1 of 1", the plan moves on; the next cast step says when it's ready, and chat reminds you after 47 h.

## Sale model: relists on the post's length, unsold units kept: built 7 Dec 2026, looks right in game (the user, 7 Dec 2026)

The user's question: why an Arcanite transmute showed about 6g profit (2g 83s a cast) when the market gives ~12g. Two assumptions cost ~7g a cast: relists ran on a 24 h clock, at most 3 (P(sold) capped at 73% for Arcanite despite ~108 sales a day), and an unsold unit counted at its vendor price (5s). The user chose both fixes. Now: relists on the post's own length, up to a week of 8 h posts; an unsold unit is kept at another window's chance x its value after the cut, less price risk. A transmute is now 9g 81s a cast on the 7 Dec data. Every plan changes (flips buy a little more, e.g. the fixture's Mageweave 20 -> 23 units at up to 10s 14c). Spec: "P(sold)" under Planning engine. 132 Lua tests.

Check in game: Replan; profits are higher across the board; watch for plans now full of slow Blackwater items (they should still read high risk, and Max risk can drop them).

Arcanite's cooldown confirmed 47 h in game by the user (7 Dec 2026), as the client tables say.

## Settings tab: built and checked in game 7 Dec 2026 (the user: "this all works")

Spec: "Settings tab [impl]" under Addon, and data file "Minor 3". 141 Lua tests, Vitest green. The user added five settings to the handoff's list and answered: minimum profit is **per step after risk, default 5s** (replaces `MIN_PROFIT`); the workstation switch leaves out **any** workstation but Anvil / Forge / Cooking Fire; Forever has **no warband bank or mailbox** today (grouped with bank / bags anyway); "open to changing professions" is the **next** piece, not this one.

- **Data minor 3**: recipe field `station` (SpellFocusObject id) from `SpellCastingRequirements` in the wago snapshot (re-run at the same build; nothing else changed). **Needs the VM rebuilt** (`cd ~/richforever && git pull && cd deploy && docker compose build collector && docker compose up -d`); until a minor-3 file syncs, "Craft at workstations" off changes nothing (no station data).
- **Addon**: the fifth tab, Settings: Play session, Most gold to tie up, Minimum profit per step; Travel to a Blackwater AH, Blackwater round trip; Craft at workstations, Use items in your bank, Use items in your bags. `/fahp set capital|minprofit <n>` and `/fahp set blackwater|stations|bank|bags on|off`.

The gear tab is the game damage meter's settings button, placed from the user's screenshot (looks right in game). Only item 8 (workstations) still needs a minor-3 file; if the VM hasn't been rebuilt, remind the user.

**In-game checklist** (copy the addon over, `/reload`):

1. `/fahp plans`: the four plan tabs and, at the right end, the damage meter's gear button, centred on the tab row; it lights on hover, darkens when pressed, shows its "open" look while Settings is selected; hovering says Settings.
2. Click the gear: three headings, eight rows, each label / box or check box / gray note on one line, nothing overlapping; Follow and Replan are gone, Reload data and the footer stay. Notes that wrap to two lines should still fit their row (report if not).
3. Defaults: 60 min, 0 g, 5 s, all four boxes ticked, 8 min.
4. Untick Travel to a Blackwater AH: the round-trip row dims. Back on Deadline / Quickest: no "Go to a Blackwater AH" step, no Blackwater sales. Tick it again.
5. Most gold to tie up 20, Enter: Quickest and Deadline CAPITAL at most 20g; a Quickest that misses its goal says "the 20g you'll tie up (settings)".
6. Minimum profit 50 s: plans shrink to steps worth 50s+ after risk; set it back to 5.
7. Untick Use items in your bags (and / or bank): Get steps and held sales for those items go; held reagents stop offsetting crafts.
8. After the VM is rebuilt and a sync brings a minor-3 file: untick Craft at workstations; Alchemy's Fermenter recipes (and any Tanning Rack / Spinning Wheel ones) leave Quickest, Deadline, Investments and Leveling.
9. Hover a box: its tooltip. `/fahp set` lists the new lines.

## Location-aware planning, Part A: built and checked in game 7 Dec 2026 (the user: "this all works")

Spec: "Location-aware planning [impl]" under Planning engine. 151 Lua tests (new `tests/test_travel.lua`), `pnpm check` green. On the real 7 Dec data file a build takes ~0.02 s in LuaJIT with travel times (about double without; Deadline now plans up to six route shapes).

Decided with the user 7 Dec 2026: all three parts, in order A, B, C; record places automatically; Booty Bay, Gadgetzan and Everlook have banks; camp workstations are placed anywhere (the limit is knowing the workstation recipe and its placement cooldown: a later refinement of the workstation switch, not a travel matter). The user corrected the first proposal: **don't assume plans start at your faction's AH**; Blackwater first when it's quicker. Hence route shapes, with Deadline planned on each.

- `Planner/Travel.lua` (pure): route shapes, `Assign` / `Fits`, `Route` (quickest places per stop, legs from `env.travel` or the round trip), `Trim`, `Cheapest`, `Record`, `AuctionPlaces`.
- `Plans.lua`: `pick` takes `limits.route` (its minutes from the start, only fitting actions); Quickest goes the cheapest way afterwards; Deadline tries each shape. `layoutSteps` lays steps out stop by stop (`plan.route`).
- `Run.Replan`: carried posts go after the new plan's first trip to their house.
- `Compat`: `PlayerPosition`, `TravelAvailable`, `TravelSeconds`; `Detect.RecordPlace` on AUCTION_HOUSE_SHOW and BANKFRAME_OPENED; Core's `travelTable` (yields per estimate), `ns.TravelStatus` (in `/fahp status`), the one-time notice; Settings tab "Travel times" row.
- Fixed after the first in-game look: the "install Shortest Path Forever" notice showed with it installed (it publishes its API from its own PLAYER_LOGIN handling, after ours); the check now runs 5 s after login. The user's `notices.spf` was already set by then, so it won't show again for them either way.
- Questions from that session, answered: a Quickest buy of a one-off Blackwater listing (Tusker Sword, item 2976, 1 at 3s, no sales seen) that was gone in game: a scan sets unseen items to 0 listed, but a followed plan needs Replan to drop it (the cause wasn't confirmed from saved variables). Quickest with few steps: it stops at the goal or when gold runs out, and the user's Use items in your bags / bank were off.
- No built-in AH coordinates: each AH counts once you've opened it. Recorded so far: Stormwind City (Alliance), Stranglethorn Vale (Booty Bay, Blackwater; the map name is the zone's). Once the user has opened all six, consider baking their recorded positions (`/dump ForeverAHPlannerDB.places` or the SavedVariables file) into a seed table.

**In-game checklist** (copy the addon over, `/reload`; Shortest Path Forever enabled):

1. Open your faction's auctioneer: chat "Recorded the Alliance AH in Stormwind City, for travel times." (once; not again on reopening). Same at a Blackwater auctioneer.
2. `/fahp status`: last line "Travel times: Shortest Path Forever 1.54.2. AHs recorded: ...".
3. Settings tab: the Travel times row says Shortest Path Forever with its version; nothing overlaps; the round-trip note fits.
4. In Stormwind, `/fahp plans`, Replan: Deadline's trip steps read "Go to the Alliance AH in Stormwind City" (with "under a minute away" / "about N min") and "Go to the Blackwater AH in ..." with real minutes; hover a trip row: "by Shortest Path Forever from where you stood ...". YOUR TIME includes the trips.
5. Fly or hearth to near a Blackwater AH, Replan: plans may now start there (Blackwater first, or Blackwater only), and the minutes change.
6. Follow a plan that starts at Blackwater: opening the auctioneer there finishes step 1; the panel's figure says TRAVEL.
7. Disable Shortest Path Forever, `/reload`: one chat line with the CurseForge link (once ever), the Settings row says Not installed with the link in a box (click, Ctrl+C), plans show "round trip planned at 8 min" as before. Re-enable it.
8. In combat or on a taxi, Replan: plans still build (they fall back to the round trip for legs it can't time).

## Location-aware planning, Part B: built 7 Dec 2026, checked in game 8-9 Dec 2026 (items 1-5, 7; item 6 untested)

Spec: "Part B [impl]" in "Location-aware planning". 157 Lua tests, `pnpm check` green. On the real data file with made-up places (a vials vendor and Alchemy trainer in Ironforge, a bank in Stormwind) all four plans build in ~0.15 s in LuaJIT; Deadline and Leveling go to the Ironforge vendor and back.

- `Travel.Record` takes an `extra` (npc, items, skillLine); `Travel.Needs`, `Minutes`, `Near`, `PlaceSteps` (inserts trip steps and remaps `depends`). Core's `estimate` (cached between places 10 min, from where you stand per build) is `env.travel.estimate`; `env.places` is the saved places; the cache key counts places of each kind.
- `Compat.MerchantItems`, `NpcName`, `PlayerPosition().sub`; `Detect` records merchants (MERCHANT_SHOW) and trainers (after a trainer read). StepPanel finishes a detour trip on MERCHANT_SHOW / TRAINER_SHOW / BANKFRAME_OPENED.
- Collect steps: briefly moved after the first trip, then put back first at the user's request (screenshot, 7 Dec 2026: "go to the AH, then get the items from the bank" is backwards); the bank named is the one on the way to the first AH (`onTheWay` in Travel.lua), with a trip to it when it isn't near you.
- Not done from the earlier idea "try every order of the places": steps keep the layout's order and detours go where a step needs them.
- The user's answers (7 Dec 2026): a far vendor being the only known seller of a common reagent is fine if plans still find it best by their criteria; **Deadline must count the trips while choosing**: done (`Travel.Detours`, charged in `pick`; spec). 158 Lua tests.
- Fixed during the in-game check: a bank / vendor / trainer trip's panel said "Done when you open an auctioneer"; and opening the bank finished the trip without redrawing the panel (it looked unfinished until a bag update). Both covered by the smoke test.
- Item 7 (the user): the Investments Train row didn't name the trainer (the plan window draws its own row). Now a trainer always gets a "Go to <trainer>" trip like the bank (one for several Train steps there), and the row says "from <trainer>". Items 3 and 4 verified in game.
- Then (the user): Spider Sausage's Train step had no place (the Cooking trainer was read on 4 Dec, before positions were recorded) and sat under the Alchemy trainer's. A trainer not recorded now gets an untimed "Go to your Cooking trainer" trip; three older tests updated for it.
- 8 Dec 2026 (the user): with "Use items in your bags" off, Quickest still posted from the bags. Replan carried over every unfinished sale of the followed plan, held ones too; now only sales of what it bought or crafted (`Run.Carries`, also the reserve). Settings only change new plans: the followed plan's tab shows its steps until Replan.
- 8 Dec 2026 (the user): Quickest planned to buy Bottled Screams to vendor at 2g 50s; they vendor for 50s. Blizzard's API is wrong for some Forever items (also Lich's Index Finger). The planner now prefers the game client's vendor price (spec, "Vendor prices from the game client").
- Checklist item 1 first failed because the vendor's goods window wasn't opened (talking to it isn't enough). Merchant recording since also skips secret values and re-reads on MERCHANT_UPDATE.

**In-game checklist** (copy the addon over, `/reload` is enough this time; Shortest Path Forever enabled):

1. Open a vendor's goods ("I want to browse your goods"; e.g. the trade supplies vendor near your AH): no chat line; then `/dump #ForeverAHPlannerDB.places.merchant` is 1 or more.
2. Open your Alchemy trainer: still "Recorded the Alchemy trainer ..." as before; `/dump ForeverAHPlannerDB.places.trainer[1].npc` shows the trainer.
3. Reopen the Booty Bay auctioneer: plans now say "Blackwater AH in Booty Bay" (was Stranglethorn Vale).
4. Replan a plan with vials (Deadline with crafts): with the vendor near the AH, the row reads "Buy 60 x Empty Vial from <vendor>" and no trip is added; its tooltip says "Sold by <vendor> in <city> (seen there)".
5. A plan that collects from the bank (bank recorded): step 1 "Go to the bank in <city>" (the bank on the way to the first AH; finishes when you open it), step 2 "Get N items from your bank in <city>", step 3 the trip to the AH, timed from the bank.
6. If a reagent's only recorded seller is in another city: "Go to <vendor> in <city> (about N min)" before it, "Go back to the Alliance AH ..." before the next post; following it, opening the vendor finishes the trip.
7. A Train step (Investments or Leveling) with the trainer recorded: "Go to <trainer> in <city>" before it (finishes when you talk to the trainer), the Train row says "from <trainer>".

## Fixes and changes from Part B's in-game testing (8-9 Dec 2026, all committed)

- **Collect first, with a trip to the bank**: Collect steps stay before the first AH trip, at the bank on the way to that AH, always behind a "Go to the bank in <city>" trip (finishes on opening the bank).
- **Trainers always get a trip** ("Go to <trainer> in <city>"; one for several Train steps there); a trainer not recorded yet gets an untimed "Go to your <profession> trainer (not recorded yet ...)". The Train row says "from <trainer>" / "at your <profession> trainer". Trip panels say what finishes them (bank, vendor's goods, trainer, auctioneer); the panel redraws on arrival.
- **Deadline counts vendor/trainer trips while choosing** (`Travel.Detours`); a far vendor is only used when the craft still pays within the session.
- **Replan carries over only sales of what the plan bought or crafted** (`Run.Carries`, also the reserve): with "Use items in your bags" off, Replan had kept posts from the bags.
- **Vendor prices from the game client**: Blizzard's API gives some Forever-only items a wrong vendor price (Bottled Screams 273131, Lich's Index Finger 273125: 2g 50s / 10g there, 50s in game); the planner prefers `C_Item.GetItemInfo`'s sell price (spec, "Vendor prices from the game client").
- **Risk wording**: recipe steps say "Risk of the crafting it pays for", reagent buys "Risk of the craft it's for".
- Secret values: Forever returns some unit values as secrets (`issecretvalue`); `Compat.Plain` drops them (merchant NPC names).

## Collector: forecast backtest and poll speed (9-10 Dec 2026, deployed)

- **Why:** the user wants `trendPct` used in planning. Agreed instead: measure first, and change how prices or sale rates are forecast only when the backtest shows a win (the user's choice: tune each part separately with measured impact). Decided: when a price trend ships, rising trends count at half strength.
- **Backtest** (spec, "Forecast backtest"): `pnpm --filter @fahp/collector backtest <copy of fahp.sqlite>` replays history and scores sale-rate windows (flat 14/7/3 days, half-lives 1-8 days), price values and trends, whether trends continue, and whether a recent move adds to `vol` as risk. The collector runs it weekly after the nightly backup and serves `https://richforever-ah.duckdns.org/backtest` (public; `/backtest.json` is the newest report). Findings need two runs to agree and are only prompts: nothing changes on its own. First run 10 Dec; the next about 17 Dec.
- **First results (7 days of data):** trends *reverse* in all three houses (multipliers -0.21 to -0.56, direction right 41-45%), and every trend made price forecasts worse, so no trend ships yet. Sale windows are within 1-3 points of each other (short half-lives slightly ahead, not yet a clear win). A recent move adds only 1-3 points beyond `vol`. The planner's value (`min(mv, mvMed)`) runs 15-16% low on Alliance and Horde but **25-32% low on Blackwater**: the clearest candidate for a price change if it holds. One day ahead, the latest `mv` alone is the most accurate; three days ahead, today's value is as good.
- **Revisit:** about 16 Dec (14 days of history, the first real sale-window verdict) and about 1 Jan (30 days). Check `/backtest` before touching trend or sale-rate code.
- **Poll speed:** every poll with new data took 20-28 minutes on the VM: the free standard disk does ~22 random reads/s, and the history tables were keyed by item, so each snapshot touched ~22,000 scattered pages (`vmstat`: ~50% I/O wait, CPU idle). Migration 4 keys `item_hour` / `sales_hour` by (house, hour, item) and `item_day` by (house, day, item): 617 pages per snapshot and publish instead of 29,553. On the VM the migration took 5.4 min; polls now take 36-45 s (feeds ~10 s, rollups 6-8 s, publish 20-27 s). `poll done` logs ms per step. **Query these tables by time range with the house**; per-item reads must scan a house in key order (the backtest batches items).
- Also: backups are single files (`journal_mode = DELETE`); the 3 MB data-file warning is gone (size doesn't matter to the user).

## Step panel accordion: built 21 Dec 2026, quest tracker look 22 Dec 2026, to check in game

The user's request: see the next steps at a glance, in something that can stay open all the time. The first version (a window) worked in game but was "too big, blocky, and opaque"; it now copies the quest tracker. Spec: "Step panel as an accordion [impl]". 203 Lua tests. Checklist:

1. `/reload`: does it sit well beside the quest tracker (header art, text size, width)? Is it readable over bright ground (snow, Tanaris)? If not, Settings > Step panel > Background.
2. The header: click opens Plans, dragging moves it (and doesn't open Plans), the filter button is the menu, the minus folds it. Clicks between the lines reach the world; bags and other windows open over it.
3. Done and Skip as plain words: easy to find and hit? Double-click Done: only one step finishes.
4. Click a row: it opens in place, the current step stays open; its header closes it; Do now makes it current. Right-click, Shift-click and hover a row.
5. At the AH, open the current step's listings, then a later buy's: both keep their live lines.
6. It grows downward from its header, docked and undocked, after dragging and after `/reload`.
7. A Get list over 8 items: the mouse wheel moves through it.
8. At the bank it sits right of the window, clear of the page tabs; the four Settings > Step panel check boxes (snap to AH, bank; hide in combat, instances).
9. A Get step's Items and a gold plan's Risk: underlined, their tooltips on hover. The next step glows gold for a second when one finishes.
10. Settings > Next steps shown: 0, 5, 10. Menu > Undo step N, Replan (spinner), Scan the AH, Hide the steps (then `/fahp step`).

## Next: location-aware planning Part C, then open to changing professions, then phase 3

- **Part C, Guide me** (proposed 7-8 Dec 2026, not built): an entry in the step panel's Menu sends the plan's remaining trip steps that have a recorded place (map, x, y: AHs via `placeId`, bank / vendor / trainer places; add coordinates to trip steps) to SPF's `API.NavigateRoute(owner, stops, options)` (up to 64 stops; also `API.Navigate`, `API.CurrentStop`, `API.Cancel`, `API.ObserveStops`; refused in combat, so resend after PLAYER_REGEN_ENABLED). The arrow moves on as a trip step finishes (resend or `SkipLeg`), Replan resends, Stop / plan finished cancels; greyed out without SPF. Trips without a place (an unrecorded trainer or Blackwater AH) are left out and the panel says so. Read SPF's `Core/API.lua` (NavigateRoute and the stop fields: map, x, y, title, kind) before building.
- **Open questions for the user** (ask first): (1) turn guiding on only from the Menu, or automatically on Follow? (suggested: Menu only, the arrow takes over the screen); (2) a setting that stays on across plans, or one-off per plan? (suggested: stays on until switched off).

Background from the design (7 Dec 2026):

The user's words: "optimize, with your location in proximity taken into account". Chosen **before** "open to changing professions" (it improves every plan; new professions only touch Investments). Not designed in detail yet; start by proposing the design to the user.

- **Travel times come from Shortest Path Forever** (SPF), an optional dependency the user installed 7 Dec 2026 and is happy to run alongside ([CurseForge](https://www.curseforge.com/wow/addons/shortest-path-forever), [GitHub](https://github.com/cjber/shortest-path-forever); Forever-only, ~4.1M downloads, v1.54.2, interface 16001, GPL-3.0-or-later). Installed copy: `/Applications/World of Warcraft/_forever_/Interface/AddOns/ShortestPathForever/` (readable; its `Core/API.lua` and `docs/` are the reference). Checked there: the global `ShortestPathForever.API` (`version = 2, minor = 16`); `API.Estimate(fromMap, fromX, fromY, toMap, toX, toY)` returns travel **seconds**, or nil plus a reason (`"combat"`, `"loading"` (retry), `"invalid"`, `"unreachable"`; with `"player"` as the origin also `"unavailable"` (instance, on a taxi) / `"floor"`); `Estimate("player", nil, nil, map, x, y)` estimates from where you stand; `EstimateDetail` adds legs `{ mode, to, seconds, wait }`; results cached 5 s. Coordinates are uiMapIDs with 0-1 fractions. It walks terrain, flies (Forever's taxi tables, InFlight times), boats, zeppelins, tram, portals, hearthstone. Call it only through `Compat` (declare `## OptionalDeps: ShortestPathForever`, check the API exists and its `version` is 1 or 2); **don't copy its code or data** (GPL).
- **It has no API for where things are**: we supply our own destinations: auctioneers (a small fixed table: Stormwind, Ironforge, Darnassus, Booty Bay, Gadgetzan, Everlook; uiMapID + x, y, to collect, e.g. from the player's position at an auctioneer, `C_Map.GetBestMapForUnit` / `C_Map.GetPlayerMapPosition`), and vendors / trainers recorded when visited (like trainer recipes now).
- **Without SPF**: plans as today (start at your faction AH, the Settings tab's round trip). The user wants the addon to **point people to download and install SPF**: e.g. a line on the Settings tab ("Travel times: Shortest Path Forever installed" / "not installed: get it on CurseForge" with the URL, chat can't open links, so show it copyable) and a one-time chat notice.
- Ideas raised 7 Dec 2026: the AH nearest you, the nearest Blackwater AH and real travel minutes are Part A (built); ordering vendor, trainer and quest steps by travel is Part B.
- Other candidates looked at: FarstriderLib (Forever build, but returns a path, not a time), Forever Navigation (no API, 239 downloads).

## Then: open to changing professions, then phase 3

Decided with the user 6 Dec 2026:

- **Settings tab: the milestone after 2d.** The plan window gets a settings tab; the "open to changing professions" setting and new-profession suggestions (Investments) move there. Don't build new professions before it. Also on it: a "most gold to tie up" cap for Quickest and Deadline (the removed low-risk plan's capital cap; the user chose this 6 Dec 2026), the session length (`/fahp set session`: cooldown casts, and since 7 Dec 2026 Deadline's play time today; the user wants it editable there) and Blackwater travel time.
- **Farming: deferred** (no seed farming rates; the user isn't sure how it should work).

Findings to carry forward:

- **Skill-up formula confirmed** (6 Dec 2026): `/fahp skillups` matched the linear formula from 30% up (spec, "leveling"). The 20-29% bucket was polluted by crafts at First Aid's maximum (now excluded); suggest `/fahp skillups reset` if the user hasn't.
- **Transmutes**: Iron to Gold now repeats (14 casts over a 7-day window); the quickest plan rarely takes it since its gold arrives over days (gold-in-hand timing).
- **Investments on 4-6 Dec data**: the Alchemy bundle (level 280 to 290, then a 32g 49s recipe, about 5 days' payback) was the only entry under the 14-day limit; profit-per-day estimates swing a lot while sale history is short (Elixir of Minor Agility went from 23s to 97c a day between two files).
- **Quickest plan design** (suggested to the user 3 Dec, not decided): rank by profit inside each selling window and leave speed to the window search, instead of profit per day (which needed the 8 h floor). Compare on real data before switching.
- Held reagents for an unfinished craft still in the mail aren't seen by Replan until the mailbox is opened.
- `packages/shared` Vitest failed once without output during `pnpm check` and passed on rerun (likely the large-file constant-limit test's timing). Watch for it.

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
- **Collector deploys:** there are no `collector-v*` tags; the VM builds from its clone: `cd ~/richforever && git pull && cd deploy && docker compose up -d --build collector` (about 80 s to build). Run `docker compose` commands from `~/richforever/deploy`. The user works on the VM in the browser SSH window.
- **A copy of the real database:** on the VM, `docker compose cp collector:/data/backups/fahp-<date>.sqlite ~/fahp-backup.sqlite` (list with `docker compose exec collector ls -l /data/backups`), then the SSH window's Download file. The user's last copy is `~/Downloads/fahp-backup.sqlite` (7 days, from before migration 4). `/healthz` and `/backtest.json` are public, so they can be read from here.
- **The VM's disk is the bottleneck** (about 22 random reads/s): anything that reads or writes scattered pages costs minutes there even when it takes seconds on the Mac. Time-major keys and sequential scans are fine.
