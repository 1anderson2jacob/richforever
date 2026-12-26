# CLAUDE.md

WoW Forever AH Planner. The design spec is [docs/spec.md](docs/spec.md); read the relevant section before changing behavior, and update it (marking **[impl]**) when implementation settles or changes a detail.

## Layout

- `packages/shared`: the data-file contract. `format.ts` (FORMAT_VERSION, ITEM_FIELDS), `schema.ts` (zod), `lua.ts` (chunked Lua writer), `vendor-items.ts`. Exports TypeScript source directly; no build step.
- `packages/collector`: Node 22 service. `collector.ts` orchestrates one poll; `blizzard/` (client, schemas, house mapping), `ingest/` (stream parse, normalize, aggregate, sale diff), `db/` (SQLite schema + queries), `metrics/derive.ts`, `metrics/backtest.ts` (+ `forecast.ts`, `backtest-report.ts` for verdicts, `backtest-page.ts` for the page), `static/` (recipes, recipe items, `client-tables.ts`: Forever's client tables from wago.tools, checked daily and reviewed against the API, and `recipe-sources.ts`: AKForeverRecipes from GitHub, read by `lua-literal.ts`, reviewed daily), `publish/build.ts`, `server.ts`, `probe.ts` (one-shot API check), `sources-cli.ts`.
- `packages/sync`: downloader for Windows (.exe via Node SEA, `scripts/sea.mjs`, Task Scheduler) and macOS (bundled CJS run by Node, launchd agent). `schedule.ts` holds the per-OS scheduling.
- `addon/ForeverAHPlanner`: Lua 5.1 addon, interface 16001. `Core/Compat.lua` holds every WoW API call; `Core/DataFile.lua` and `Planner/` (Market, Candidates, Plans, Live, Scan, Run, Sources) are pure Lua; `UI/` builds frames (and `UI/Scanner.lua` drives AH scans); `Core/Core.lua` wires game state to the planner and owns the slash commands. Load order is the `.toc`.
- `deploy/`: Dockerfile (build from repo root), compose + Caddy, `.env.example`, VM setup.

## Commands

pnpm 10 (`corepack enable`, or `npx pnpm@10`). Run from the repo root:

- `pnpm check`: typecheck, Vitest, Lua tests, luacheck (everything CI runs)
- `pnpm test` / `pnpm typecheck` / `pnpm test:lua` / `pnpm lint:lua`
- `pnpm gen:fixture`: regenerate `addon/ForeverAHPlanner/tests/fixtures/ForeverAHData.lua` after changing `packages/shared/fixtures/sample-data.ts` or the Lua writer (CI fails if stale)
- `pnpm --filter @fahp/collector probe`: hit the real API (needs `packages/collector/.env` with Blizzard credentials)
- `pnpm --filter @fahp/collector dev`: run the collector locally
- `pnpm --filter @fahp/collector backtest <copy of fahp.sqlite>`: score sale-rate and price-trend forecasts against the recorded history (run on a backup copy; the collector also runs it weekly and serves `/backtest`; `--previous <report.json>` also scores the starting days new since that run)
- `pnpm --filter @fahp/collector sources [--accept]`: review the newest AKForeverRecipes version against the accepted one; `--accept` takes it even if held back (on the VM: `docker compose exec collector node dist/sources-cli.js`)
- `pnpm --filter @fahp/collector snapshot:wago [build]`: refresh `wowf-recipes.json`, the client-table snapshot a new database starts from (default: the newest live build). The running collector keeps its own copy current, so this is only needed to move the starting point

## Conventions

- Data-file changes: bump `FORMAT_MINOR` for additive fields, `FORMAT_VERSION` (and `DataFile.SUPPORTED_MAJOR` in the addon) for anything an old addon would misread. Change schema, writer, fixture and addon in the same commit.
- Prices are copper per unit everywhere. Timestamps are unix seconds.
- The Blizzard Forever API is undocumented: validate every response with zod; on a mismatch halt publishing, never guess.
- Lua: 5.1 only (no `goto`, no `//`, no integer division, no empty statements). Addon files take `local ADDON_NAME, ns = ...`. No WoW API calls outside `Compat.lua`, except frame construction in `UI/` and `Core.lua`; keep planner code pure so `tests/run.lua` can run it. `tests/test_ui_smoke.lua` loads every `.toc` file against stubbed WoW globals: stub any new global there too. New WoW globals go in `.luacheckrc` `read_globals`.
- The data file must stay loadable by Lua 5.1: large maps go through `chunkedFill` in `lua.ts` (per-function constant limit).
- Never commit `.env`, synced data files, or SQLite files.
- Releases are tag-driven: `addon-v*`, `sync-v*`, `collector-v*`.
