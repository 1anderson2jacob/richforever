# Handoff: phase 2 in progress

Updated 2 Dec 2026, after milestone 2a. Read this first, then [CLAUDE.md](../CLAUDE.md) and the relevant parts of [spec.md](spec.md) ("Planning engine" and "Addon" have the 2a **[impl]** notes). It is a snapshot; the spec is the source of truth.

## Where things stand

- **Phase 1** (collector, data file, sync) is deployed: collector on a GCP e2-micro at `https://richforever-ah.duckdns.org` (`RULESETS=rp`, `PUBLISH_HOUSES=rp-alliance`), sync on the user's Mac via launchd every 15 min. Data started accumulating 2 Dec 2026 ~05:00 UTC.
- **2a (planner core + plan list)** is built and tested offline:
  - Collector: data-file minor 1 (`p10`, `p25`, `mvMed` item fields; recipes published, keyed by spell id, with skill thresholds and cooldowns from a committed wago.tools snapshot; weekly recipe refresh).
  - Addon: `Planner/Market.lua`, `Candidates.lua`, `Plans.lua` (flips, Alliance↔Blackwater arbitrage, AH-below-vendor; the four plans); `UI/PlanWindow.lua`; `/fahp plans [chat]`, `/fahp set`.
  - Against the real file of 2 Dec (16k items, minor 0), building all plans takes ~0.25 s in LuaJIT, and plans are thin (7 candidates) because sale data is hours old.
- **Verified in game 2 Dec 2026:** the plan window (`BasicFrameTemplateWithInset`, `UIPanelButtonTemplate`, `UIPanelScrollFrameTemplate`), tabs, item names via `C_Item`, layout with 14 steps. The first look at real plans led to the arbitrage guards (spec, "Planning engine"). Plans stay thin and noisy until a few days of sale data exist.

The user plays **Roleplay Alliance** on macOS. They commit and push themselves: give them a paste-ready `git add / commit / push` block and say whether the VM needs `git pull` or a rebuild.

## Next: 2b (AH step panel + live checks)

**Redesigned after in-game tests on 2 Dec 2026 (spec: "AH queries" under In-game client, and "Phase 2b design" under Addon):** addon code cannot start AH searches on Forever (they are sent and never answered, and jam the queue until a client restart), nor write the search box. So 2b is "guide, don't drive": the panel prints each step's item as a chat link, the user shift-clicks it and presses the window's Search, the panel reads the loaded listings and checks the step (each 2a step stores `price`, `minPrice`, `depends`), and the user buys and posts with the window's buttons while the panel follows events.

Still to verify in game while building 2b: reading `GetCommoditySearchResultInfo` after the user opens an item (field names), non-commodity results (`GetItemSearchResultInfo`), and the events for a finished purchase and a created auction. Test snippets must never call `SendSearchQuery` / `SendBrowseQuery` (that jams the user's AH until restart). Blackwater's deposit is still unmeasured: `/run print(C_AuctionHouse.CalculateCommodityDeposit(3575,2,10))` at a neutral AH (400 means the same rates as Alliance).

Later: **2c** detection + crafting (gold, bags, bank, mail per character; professions and recipes; Craft and Convert steps, using the published `recipes`), **2d** investments + scheduling.

**Open question for the user:** which professions their Roleplay Alliance characters have. It decides what to test crafting against in 2c.

## Verified platform facts worth knowing up front

All in the spec; the ones that bite:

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
