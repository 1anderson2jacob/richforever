# Handoff: start of phase 2

Updated 2 Dec 2026. Read this first, then [CLAUDE.md](../CLAUDE.md) and the relevant parts of [spec.md](spec.md). Delete or rewrite this file when phase 2 is under way; it is a snapshot, the spec is the source of truth.

## Where things stand

Phase 1 is built, deployed and verified end to end (all committed and pushed to `main`):

- **Collector** runs on a GCP free-tier e2-micro (us-west1) with Docker Compose + Caddy at `https://richforever-ah.duckdns.org` (`/healthz` is public; `/v1/addon-data.lua` and `/v1/data.json` need the bearer `SYNC_TOKEN`). Config: `RULESETS=rp`, `PUBLISH_HOUSES=rp-alliance`. Data started accumulating 2 Dec 2026 ~05:00 UTC; trends and sale rates need 3+ days.
- **Sync** runs on the user's Mac via launchd (`com.richforever.fahp-sync`, every 15 min, Node + `packages/sync/dist/fahp-sync.cjs`). Windows is not set up; the user doesn't play there yet (steps are in Claude's memory, `windows-sync-pending`).
- **Addon** is installed on the Mac at `/Applications/World of Warcraft/_forever_/Interface/AddOns/ForeverAHPlanner` (copied by hand; re-copy after addon changes). It checks the data file, detects the ruleset via `C_GameRules`, and has `/fahp status | plans | ruleset <name|auto> | reset`.
- `pnpm check` passes: 52 TypeScript tests, 10 Lua tests, luacheck clean.

The user plays **Roleplay Alliance** on macOS. They commit and push themselves: give them a paste-ready `git add / commit / push` block and say whether the VM needs `git pull` or a rebuild.

## Phase 2 plan (agreed with the user)

Each milestone should be usable in game when it ships.

| | Milestone | Scope |
| --- | --- | --- |
| **2a** (next) | Planner core + plan list | Pure-Lua engine under `addon/ForeverAHPlanner/` (no WoW calls; unit-tested with `tests/run.lua`). Cost model from spec "Planning engine": AH cut per house (`cut` in the data file), deposit, P(sold) from `sellThru`, q capped at 25% of `soldPerDay` × days, undercut-one-step pricing floored at 0.9 × mv, volatility risk. Candidates usable with today's data: flips (min well below mv, enough sell-through), AH-below-vendor (`static.vendorSell`), Alliance↔Blackwater arbitrage (both houses are in the file). Four plan types (spec table), greedy knapsack. Simple window via `/fahp plans`. Also in 2a: have the collector publish recipes (below) so they're in the file before 2c. |
| **2b** | AH step panel + live checks | Panel docked to the AH frame; live single-item query before each step; Buy/Post/Cancel buttons the user clicks (hardware event); replan on failed check. The Forever AH API (12.1.5 `C_AuctionHouse`) is undocumented: verify each call in game with the user, as was done for `C_GameRules`. |
| **2c** | Detection + crafting | Gold, bags, bank, mail per character; professions, skill, known recipes; Craft and Convert steps. |
| **2d** | Investments + scheduling | Profession leveling, learning recipes, cooldowns, Wait steps, full dependency-graph ordering, farming. |

**Open question for the user:** which professions their Roleplay Alliance characters have (asked, not yet answered). It decides what to test crafting against.

## Research done for phase 2 (details in spec "Profession data")

- Recipes, reagents and output quantities come from the Blizzard API (2,495 recipes). Recipe items give the taught spell id, required skill and reputation.
- Forever's client tables are on wago.tools as product `wowf`. They give API recipe id → spell id (`SkillLineAbility.ID` = recipe id), green/gray skill-up thresholds, and shared cooldown categories (Transmute: Arcanite and Legionite share category 310). Snapshot them into the repo with a pinned-build script; don't call wago.tools at runtime.
- Vendor / drop / quest sources and trainer costs exist nowhere in client or API data. The plan is for the addon to record trainer and merchant windows it sees.
- Data-file additions for recipes need a `FORMAT_MINOR` bump (additive). Keep the chunked Lua layout for large maps.

## Verified platform facts worth knowing up front

All in the spec; the ones that bite:

- WoW Lua 5.1 has a per-function constant limit; large maps must go through `chunkedFill` in `packages/shared/src/lua.ts`.
- On Forever `GetRealmName()` is empty. The ruleset comes from `C_GameRules.IsGameRuleActive(Enum.GameRule.PvPRuleset|RPRuleset|HardcoreRuleset)`. PvP and Roleplay are verified in game.
- In-game `/run` macros are capped at 255 characters; keep test snippets short. The user sends screenshots of chat output.
- Item keys: `id` or `id:bonus.lists` (bonus lists are random suffixes); modifier type 28 and `context` don't change value.
- About 1 in 8 AH items is missing from `static-forever-us`; the collector falls back to `static-classic1x-us`.

## Working environment notes

- pnpm: use `npx pnpm@10.34.9 …` (the user's corepack pnpm is broken). Run from the repo root.
- Lua tests run with LuaJIT locally (`sh scripts/lua-test.sh`); CI uses lua5.1.
- Probing the real API: `packages/collector/.env` holds the user's Blizzard credentials (gitignored; never print it). Put throwaway scripts in the session scratchpad as `.mts` files (top-level await) that import from `packages/collector/src`, and run them with `npx tsx` from `packages/collector`.
- A context-mode hook redirects `curl`/inline HTTP in Bash; use its execute tool for web requests.
- Docker isn't installed on the Mac, so the Dockerfile and compose changes can only be tested on the VM.
