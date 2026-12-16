# RichForever

WoW: Forever auction house planner. A collector on a free Linux VM records every house hourly from Blizzard's API, a small sync (Windows or macOS) copies the resulting data file into your AddOns folder, and an in-game addon turns it into ranked gold-making plans with step-by-step guidance.

Design: [docs/spec.md](docs/spec.md). Status: phase 1 (collector, data file, sync) is built and deployed; phase 2a (planner engine and plan list) is built; the AH step panel with live checks comes next.

| Part | Where | What it does |
| --- | --- | --- |
| Collector | `packages/collector` | Polls the API, keeps history in SQLite, infers sales, serves the data file |
| Sync | `packages/sync` | Every 15 minutes: `fahp-sync.exe` via Task Scheduler (Windows), or Node via launchd (macOS) |
| Addon | `addon/ForeverAHPlanner` | Loads the data at login; `/fahp plans` shows the four plans, `/fahp set` their inputs, `/fahp status` the data |
| Shared | `packages/shared` | Data-file schema and Lua writer |

## Develop

Needs Node 22, pnpm 10 (`corepack enable`), and Lua 5.1 or LuaJIT plus luacheck for the addon tests.

```sh
pnpm install
pnpm check        # typecheck + tests + Lua tests + luacheck
```

Check the real API (needs a client from https://develop.battle.net/):

```sh
cp deploy/.env.example packages/collector/.env   # fill in BLIZZARD_CLIENT_ID / SECRET and SYNC_TOKEN
pnpm --filter @fahp/collector probe
```

## Deploy

See "Hosting and setup" in [docs/spec.md](docs/spec.md#hosting-and-setup). In short: run `deploy/setup-vm.sh` on a GCP e2-micro, fill `deploy/.env`, then `docker compose up -d` in `deploy/`. On each machine you play on: `fahp-sync setup` on Windows, or on macOS:

```sh
pnpm --filter @fahp/sync build
node packages/sync/dist/fahp-sync.cjs setup
```

Setup also adds a **Sync AH Data** launcher (an app in `~/Applications` on macOS; Start menu and desktop shortcuts on Windows) that syncs right away, for when the computer just woke and the data is hours old. Then click Reload data in game.

Releases are tag-driven: `collector-v1.0.0` (Docker image to GHCR), `sync-v1.0.0` (.exe), `addon-v1.0.0` (addon zip).
