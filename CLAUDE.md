# CLAUDE.md

WoW Forever AH Planner. The design spec is [docs/spec.md](docs/spec.md); read the relevant section before changing behavior, and update it (marking **[impl]**) when implementation settles or changes a detail.

## Layout

- `packages/shared`: the data-file contract. `format.ts` (FORMAT_VERSION, ITEM_FIELDS), `schema.ts` (zod), `lua.ts` (chunked Lua writer), `vendor-items.ts`. Exports TypeScript source directly; no build step.
- `packages/collector`: Node 22 service. `collector.ts` orchestrates one poll; `blizzard/` (client, schemas, house mapping), `ingest/` (stream parse, normalize, aggregate, sale diff), `db/` (SQLite schema + queries), `metrics/derive.ts`, `publish/build.ts`, `server.ts`, `probe.ts` (one-shot API check).
- `packages/sync`: downloader for Windows (.exe via Node SEA, `scripts/sea.mjs`, Task Scheduler) and macOS (bundled CJS run by Node, launchd agent). `schedule.ts` holds the per-OS scheduling.
- `addon/ForeverAHPlanner`: Lua 5.1 addon, interface 16001. `Core/Compat.lua` holds every WoW API call; `Core/DataFile.lua` and future planner modules are pure Lua.
- `deploy/`: Dockerfile (build from repo root), compose + Caddy, `.env.example`, VM setup.

## Commands

pnpm 10 (`corepack enable`, or `npx pnpm@10`). Run from the repo root:

- `pnpm check`: typecheck, Vitest, Lua tests, luacheck (everything CI runs)
- `pnpm test` / `pnpm typecheck` / `pnpm test:lua` / `pnpm lint:lua`
- `pnpm gen:fixture`: regenerate `addon/ForeverAHPlanner/tests/fixtures/ForeverAHData.lua` after changing `packages/shared/fixtures/sample-data.ts` or the Lua writer (CI fails if stale)
- `pnpm --filter @fahp/collector probe`: hit the real API (needs `packages/collector/.env` with Blizzard credentials)
- `pnpm --filter @fahp/collector dev`: run the collector locally

## Conventions

- Data-file changes: bump `FORMAT_MINOR` for additive fields, `FORMAT_VERSION` (and `DataFile.SUPPORTED_MAJOR` in the addon) for anything an old addon would misread. Change schema, writer, fixture and addon in the same commit.
- Prices are copper per unit everywhere. Timestamps are unix seconds.
- The Blizzard Forever API is undocumented: validate every response with zod; on a mismatch halt publishing, never guess.
- Lua: 5.1 only (no `goto`, no `//`, no integer division, no empty statements). Addon files take `local ADDON_NAME, ns = ...`. No WoW API calls outside `Compat.lua`; keep planner code pure so `tests/run.lua` can run it. New WoW globals go in `.luacheckrc` `read_globals`.
- The data file must stay loadable by Lua 5.1: large maps go through `chunkedFill` in `lua.ts` (per-function constant limit).
- Never commit `.env`, synced data files, or SQLite files.
- Releases are tag-driven: `addon-v*`, `sync-v*`, `collector-v*`.
