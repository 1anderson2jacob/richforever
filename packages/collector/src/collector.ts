// One collection cycle: refresh the house map (daily), conditionally download every feed of
// every polled house, store stats and inferred sales, then roll up, prune and publish.

import Database from 'better-sqlite3';
import { readdirSync, rmSync, mkdirSync } from 'node:fs';
import { join } from 'node:path';
import { DAY } from '@fahp/shared';
import { ShapeError, type BlizzardClient } from './blizzard/client';
import { mapHouses, type House } from './blizzard/houses';
import { houseIndexSchema, localizedText, rulesetIndexSchema, rulesetSchema } from './blizzard/schemas';
import type { Config } from './config';
import { getMeta, setMeta, type DB } from './db/db';
import {
  itemIdsMissingStatic,
  lastModifiedOf,
  loadHouses,
  loadListingState,
  pruneHourly,
  rollupDay,
  saveHouses,
  writeSnapshot,
} from './db/repo';
import { aggregate } from './ingest/aggregate';
import { FEEDS, createNormalizer, type Feed } from './ingest/listings';
import { diffListings, isSuspiciousShrink, nextState } from './ingest/sales';
import { streamAuctions } from './ingest/stream';
import type { Logger } from './log';
import { runBacktest } from './metrics/backtest';
import { dateOf, flags, loadReports, saveReport } from './metrics/backtest-report';
import { buildDataFile, selectPublishHouses, writeOutputs } from './publish/build';
import { clientTablesStatus, refreshClientTables, type ClientTablesStatus } from './static/client-tables';
import { ensureStaticItems } from './static/items';
import { refreshRecipeItems } from './static/recipe-items';
import { refreshSources, sourcesStatus, type SourcesStatus } from './static/recipe-sources';
import { publishedRecipes, refreshRecipes } from './static/recipes';

/** Share of auctions in a snapshot allowed to fail validation before the snapshot is rejected. */
const MAX_INVALID_SHARE = 0.01;
const HOUSE_REFRESH_SECONDS = DAY;
const STATIC_LOOKUPS_PER_RUN = 5000;
const FEED_CONCURRENCY = 3;
/** Recipes change only with game patches; refetch weekly, and retry a failed refresh daily. */
const RECIPE_REFRESH_SECONDS = 7 * DAY;
const RECIPE_RETRY_SECONDS = DAY;
/** Recipe sources (AKForeverRecipes) change often: checked daily, a failed check retried in 6 h. */
const SOURCES_CHECK_SECONDS = DAY;
const SOURCES_RETRY_SECONDS = 6 * 3600;
/** Client tables (wago.tools): Forever ships a build or two a week; checked daily, a failed check retried in 6 h. */
const CLIENT_TABLES_CHECK_SECONDS = DAY;
const CLIENT_TABLES_RETRY_SECONDS = 6 * 3600;

export type CollectorConfig = Pick<
  Config,
  | 'REGION'
  | 'RULESETS'
  | 'PUBLISH_HOUSES'
  | 'AREA_RULESETS'
  | 'HOUSE_MAP'
  | 'API_RULESET_ID'
  | 'HOURLY_RETENTION_DAYS'
  | 'SOLD_DISCOUNT'
  | 'OUTPUT_DIR'
  | 'BACKUP_DIR'
  | 'BACKUP_KEEP'
  | 'BACKTEST_DAYS'
  | 'SOURCES_REPO'
  | 'WAGO_PRODUCT'
>;

export interface Status {
  startedAt: number;
  lastPollAt: number | null;
  lastPollUpdatedFeeds: number;
  lastPublishAt: number | null;
  lastPublishBytes: number | null;
  /** Why publishing is halted (shape mismatch), or null. */
  halted: string | null;
  /** Latest error per "houseId/feed", cleared on success. */
  feedErrors: Record<string, string>;
  /** The recipe sources in use, and a newer version held back by the review (doesn't halt publishing). */
  recipeSources: SourcesStatus;
  /** The client-table build in use, and a newer one held back by the review (doesn't halt publishing). */
  clientTables: ClientTablesStatus;
}

export interface CollectorDeps {
  db: DB;
  client: BlizzardClient;
  config: CollectorConfig;
  log: Logger;
  /** Unix seconds. */
  now?: () => number;
  /** For the recipe sources' GitHub and the client tables' wago.tools downloads (tests pass a fake). */
  fetch?: typeof fetch;
}

async function pool<T>(items: T[], n: number, fn: (x: T) => Promise<void>): Promise<void> {
  let i = 0;
  await Promise.all(
    Array.from({ length: Math.min(n, items.length) }, async () => {
      while (i < items.length) await fn(items[i++]!);
    }),
  );
}

export class Collector {
  readonly status: Status;
  private houses: House[] = [];
  private housesAt = 0;
  private rulesetId: number | null = null;
  private loggedItemFields = false;
  private readonly now: () => number;

  constructor(private readonly deps: CollectorDeps) {
    this.now = deps.now ?? (() => Math.floor(Date.now() / 1000));
    this.status = {
      startedAt: this.now(),
      lastPollAt: null,
      lastPollUpdatedFeeds: 0,
      lastPublishAt: null,
      lastPublishBytes: null,
      halted: null,
      feedErrors: {},
      recipeSources: sourcesStatus(deps.db),
      clientTables: clientTablesStatus(deps.db),
    };
  }

  private get db() {
    return this.deps.db;
  }
  private get log() {
    return this.deps.log;
  }
  private get cfg() {
    return this.deps.config;
  }

  async refreshHouses(): Promise<House[]> {
    const c = this.deps.client;
    const ns = { namespace: c.dynamicNs, locale: 'en_US' };
    const { data: idx } = await c.getJson('/data/wow/ruleset/index', ns, rulesetIndexSchema);
    const ids = idx.rulesets.map((r) => r.id);
    // The index has ids only; names live on each ruleset's own endpoint.
    const names = await Promise.all(
      ids.map(async (id) => {
        try {
          return `${id}=${localizedText((await c.getJson(`/data/wow/ruleset/${id}`, ns, rulesetSchema)).data.name)}`;
        } catch {
          return `${id}=?`;
        }
      }),
    );
    this.log.info('rulesets', { rulesets: names });
    const rid = this.cfg.API_RULESET_ID ?? ids[0]!;
    if (!ids.includes(rid)) throw new ShapeError('/data/wow/ruleset/index', `API_RULESET_ID ${rid} not in index (${ids.join(', ')})`);

    // Trailing slash is required on this endpoint.
    const { data: hIdx } = await c.getJson(`/data/wow/ruleset/${rid}/auctions/`, ns, houseIndexSchema);
    const houses = mapHouses(
      hIdx.auctions.map((a) => ({ id: a.id, name: localizedText(a.name) })),
      { areaRulesets: this.cfg.AREA_RULESETS, overrides: this.cfg.HOUSE_MAP, log: this.log },
    );
    saveHouses(this.db, houses, this.now());
    this.houses = houses;
    this.housesAt = this.now();
    this.rulesetId = rid;
    setMeta(this.db, 'api_ruleset_id', String(rid));
    this.log.info('houses mapped', { rulesetId: rid, houses: houses.map((h) => `${h.id}=${h.key ?? `unmapped(${h.name})`}`) });
    return houses;
  }

  /** Houses to poll: mapped to a configured ruleset. */
  pollTargets(): House[] {
    const want = new Set<string>(this.cfg.RULESETS);
    return this.houses.filter((h) => h.ruleset && want.has(h.ruleset));
  }

  /** Download one feed if it changed. Returns true when a new snapshot was stored. */
  async pollFeed(house: House, feed: Feed): Promise<boolean> {
    const c = this.deps.client;
    const path = `/data/wow/ruleset/${this.rulesetId}/auctions/${house.id}${feed === 'commodities' ? '/commodities' : ''}`;
    const known = lastModifiedOf(this.db, house.id, feed);
    const res = await c.getStream(path, { namespace: c.dynamicNs }, known);
    if (res.status === 'not-modified') return false;

    const fetchedAt = this.now();
    const lastModified = res.lastModified ?? fetchedAt;
    const started = Date.now();
    const norm = createNormalizer(feed);
    const total = await streamAuctions(res.body, (raw) => norm.add(raw));
    const downloaded = Date.now();

    if (total > 0 && norm.invalid / total > MAX_INVALID_SHARE) {
      throw new ShapeError(path, `${norm.invalid}/${total} auctions failed validation; first: ${norm.firstIssue}`);
    }
    if (norm.invalid) this.log.warn('some auctions failed validation', { house: house.id, feed, invalid: norm.invalid, first: norm.firstIssue });
    if (feed === 'items' && !this.loggedItemFields && norm.itemFields.size) {
      // Helps verify which item fields change value (bonus lists, modifiers, suffixes) on Forever.
      this.log.info('item fields seen on auctions', { fields: [...norm.itemFields].sort() });
      this.loggedItemFields = true;
    }

    const prev = loadListingState(this.db, house.id, feed);
    if (prev && isSuspiciousShrink(prev.listings.length, norm.listings.length)) {
      this.log.warn('snapshot shrank sharply; skipping sale inference for it', {
        house: house.key, feed, before: prev.listings.length, after: norm.listings.length,
      });
    }
    const diffStarted = Date.now();
    const diff = diffListings(prev, norm.listings, lastModified);
    const stats = aggregate(norm.listings);
    writeSnapshot(this.db, {
      houseId: house.id,
      feed,
      fetchedAt,
      lastModified,
      auctions: total,
      invalid: norm.invalid,
      stats,
      diff,
      state: nextState(prev, norm.listings, lastModified),
    });
    if (!getMeta(this.db, 'first_snapshot_at')) setMeta(this.db, 'first_snapshot_at', String(lastModified));
    this.log.info('snapshot stored', {
      house: house.key, feed, auctions: total, items: stats.size,
      lastModified: new Date(lastModified * 1000).toISOString(),
      diffed: diff ? `${Math.round(diff.gapSeconds / 60)}m` : 'no',
      // Download and parse; reading the previous listings; diff, aggregate and write.
      ms: { download: downloaded - started, load: diffStarted - downloaded, write: Date.now() - diffStarted },
    });
    return true;
  }

  async pollOnce(): Promise<{ updated: number; published: boolean; steps: Record<string, number>; peakMB: Record<string, number> }> {
    const now = this.now();
    const shapeProblems: string[] = [];
    // Milliseconds per step, logged with "poll done" (the VM's disk makes some steps slow).
    const steps: Record<string, number> = {};
    // The process's peak memory (RSS, MB) after each step, also logged: the step where it rises
    // is the one that used it (11 Dec 2026: one poll ran out of heap and the log couldn't say
    // where). Most steps are synchronous, so a timer couldn't sample during them.
    const peakMB: Record<string, number> = {};
    const timed = async <T>(name: string, f: () => T | Promise<T>): Promise<T> => {
      const t = Date.now();
      try {
        return await f();
      } finally {
        steps[name] = (steps[name] ?? 0) + Date.now() - t;
        peakMB[name] = Math.round(process.resourceUsage().maxRSS / 1024);
      }
    };

    if (!this.houses.length || now - this.housesAt >= HOUSE_REFRESH_SECONDS) {
      try {
        await this.refreshHouses();
      } catch (e) {
        if (e instanceof ShapeError) shapeProblems.push(e.message);
        if (!this.houses.length) {
          // Fall back to the last known map so a flaky index call doesn't stop collection.
          this.houses = loadHouses(this.db);
          this.rulesetId = Number(getMeta(this.db, 'api_ruleset_id')) || null;
          if (!this.houses.length || this.rulesetId === null) {
            this.status.halted = shapeProblems[0] ?? null;
            throw e;
          }
        }
        this.log.error('house refresh failed; using previous map', { err: e as Error });
      }
    }

    let updated = 0;
    const tasks = this.pollTargets().flatMap((h) => FEEDS.map((f) => [h, f] as const));
    await timed('feeds', () => pool(tasks, FEED_CONCURRENCY, async ([h, f]) => {
      const id = `${h.id}/${f}`;
      try {
        if (await this.pollFeed(h, f)) updated++;
        delete this.status.feedErrors[id];
      } catch (e) {
        // Never let one house block the others.
        if (e instanceof ShapeError) shapeProblems.push(e.message);
        this.status.feedErrors[id] = (e as Error).message;
        this.log.error('feed failed', { house: h.key, feed: f, err: e as Error });
      }
    }));

    this.status.lastPollAt = now;
    this.status.lastPollUpdatedFeeds = updated;
    this.status.halted = shapeProblems.length ? shapeProblems.join(' | ') : null;

    let published = false;
    if (updated > 0 || this.status.lastPublishAt === null) {
      await timed('rollup', () => {
        rollupDay(this.db, now);
        rollupDay(this.db, now - DAY); // late snapshots for yesterday
      });
      await timed('prune', () => pruneHourly(this.db, now, this.cfg.HOURLY_RETENTION_DAYS));
      await timed('static', async () => {
        try {
          await ensureStaticItems(this.db, this.deps.client, itemIdsMissingStatic(this.db, now - 2 * DAY, STATIC_LOOKUPS_PER_RUN), now, this.log);
        } catch (e) {
          this.log.warn('static item lookup failed; will retry next run', { err: e as Error });
        }
      });
      await timed('recipes', async () => {
        await this.maybeRefreshRecipes(now);
        await this.maybeRefreshClientTables(now);
        await this.maybeRefreshRecipeItems(now);
        await this.maybeRefreshSources(now);
      });
      published = await timed('publish', () => this.publish(now));
    }
    await timed('backup', () => this.maybeBackup(now));
    await timed('backtest', () => this.maybeBacktest(now));
    return { updated, published, steps, peakMB };
  }

  publish(now = this.now()): boolean {
    if (this.status.halted) {
      this.log.error('publishing halted: API shape mismatch', { reason: this.status.halted });
      return false;
    }
    const houses = selectPublishHouses(this.houses, this.cfg.PUBLISH_HOUSES);
    if (!houses.length) {
      this.log.warn('no houses to publish; check PUBLISH_HOUSES and the house map');
      return false;
    }
    const data = buildDataFile(this.db, houses, { region: this.cfg.REGION, now, soldDiscount: this.cfg.SOLD_DISCOUNT });
    if (!Object.keys(data.houses).length) return false;
    const { lua } = writeOutputs(this.cfg.OUTPUT_DIR, data);
    this.status.lastPublishAt = now;
    this.status.lastPublishBytes = lua.bytes;
    this.log.info('published', {
      houses: Object.keys(data.houses),
      items: Object.values(data.houses).reduce((s, h) => s + Object.keys(h.items).length, 0),
      kb: Math.round(lua.bytes / 1024),
      historyDays: data.historyDays,
      recipes: Object.keys(data.recipes).length,
    });
    return true;
  }

  /**
   * Weekly recipe refresh (about 2,500 requests). A failure, including an unexpected shape,
   * keeps the stored recipes and retries in a day; it never halts price publishing.
   */
  async maybeRefreshRecipes(now: number): Promise<void> {
    const last = Number(getMeta(this.db, 'recipes_fetched_at') ?? 0);
    const tried = Number(getMeta(this.db, 'recipes_attempted_at') ?? 0);
    if (now - last < RECIPE_REFRESH_SECONDS || now - tried < RECIPE_RETRY_SECONDS) return;
    setMeta(this.db, 'recipes_attempted_at', String(now));
    try {
      await refreshRecipes(this.db, this.deps.client, now, this.log);
      setMeta(this.db, 'recipes_fetched_at', String(now));
    } catch (e) {
      this.log.error('recipe refresh failed; keeping the stored recipes, retrying in a day', { err: e as Error });
    }
  }

  /**
   * Weekly recipe-item refresh: a search of item class 9, then a lookup of each item not seen
   * before (about 1,900 the first time, a handful after). Same failure handling as recipes.
   */
  async maybeRefreshRecipeItems(now: number): Promise<void> {
    const last = Number(getMeta(this.db, 'recipe_items_fetched_at') ?? 0);
    const tried = Number(getMeta(this.db, 'recipe_items_attempted_at') ?? 0);
    if (now - last < RECIPE_REFRESH_SECONDS || now - tried < RECIPE_RETRY_SECONDS) return;
    setMeta(this.db, 'recipe_items_attempted_at', String(now));
    try {
      await refreshRecipeItems(this.db, this.deps.client, now, this.log);
      setMeta(this.db, 'recipe_items_fetched_at', String(now));
    } catch (e) {
      this.log.error('recipe item refresh failed; keeping the stored ones, retrying in a day', { err: e as Error });
    }
  }

  /**
   * Daily client-table check (static/client-tables.ts): a newer live game build on wago.tools is
   * downloaded and reviewed against the API's recipes, then adopted or held back. Held back on
   * reagents, the API's recipes may be the stale side (they refresh weekly), so they are refetched
   * on the next poll and the build reviewed again the next day. A failure keeps the snapshot in
   * use and retries in 6 h; nothing here halts price publishing.
   */
  async maybeRefreshClientTables(now: number): Promise<void> {
    if (!this.cfg.WAGO_PRODUCT) return;
    const last = Number(getMeta(this.db, 'client_tables_checked_at') ?? 0);
    const tried = Number(getMeta(this.db, 'client_tables_attempted_at') ?? 0);
    if (now - last < CLIENT_TABLES_CHECK_SECONDS || now - tried < CLIENT_TABLES_RETRY_SECONDS) return;
    setMeta(this.db, 'client_tables_attempted_at', String(now));
    try {
      const r = await refreshClientTables(this.db, this.deps.fetch ?? globalThis.fetch, this.cfg.WAGO_PRODUCT, now, this.log);
      if (r === 'held' && this.status.clientTables.held?.build !== clientTablesStatus(this.db).held?.build) {
        setMeta(this.db, 'recipes_fetched_at', '0'); // once per held build: maybe the API side is stale
      }
      if (r !== 'waiting') setMeta(this.db, 'client_tables_checked_at', String(now));
    } catch (e) {
      this.log.error('client table check failed; keeping the snapshot in use, retrying in 6 h', { err: e as Error });
    }
    this.status.clientTables = clientTablesStatus(this.db);
  }

  /**
   * Daily recipe-source check (static/recipe-sources.ts): a new upstream version is downloaded and
   * reviewed, then accepted or held back. A failure keeps what was accepted and retries in 6 h; it
   * never halts price publishing.
   */
  async maybeRefreshSources(now: number): Promise<void> {
    if (!this.cfg.SOURCES_REPO) return;
    const last = Number(getMeta(this.db, 'sources_checked_at') ?? 0);
    const tried = Number(getMeta(this.db, 'sources_attempted_at') ?? 0);
    if (now - last < SOURCES_CHECK_SECONDS || now - tried < SOURCES_RETRY_SECONDS) return;
    setMeta(this.db, 'sources_attempted_at', String(now));
    try {
      const published = new Set(Object.keys(publishedRecipes(this.db)).map(Number));
      await refreshSources(this.db, this.deps.fetch ?? globalThis.fetch, published, now, this.log, this.cfg.SOURCES_REPO);
    } catch (e) {
      this.log.error('recipe source check failed; keeping the accepted ones, retrying in 6 h', { err: e as Error });
    }
    this.status.recipeSources = sourcesStatus(this.db);
  }

  /**
   * Weekly forecast backtest (every BACKTEST_DAYS, 0 = off) over the newest backup, so it reads a
   * fixed copy and never holds the live database. Saves the report for /backtest and logs any
   * findings. It pauses now and then so the HTTP server keeps answering; a failure retries in a
   * day.
   */
  async maybeBacktest(now: number): Promise<void> {
    const every = this.cfg.BACKTEST_DAYS;
    if (!every) return;
    const last = Number(getMeta(this.db, 'backtest_at') ?? 0);
    const tried = Number(getMeta(this.db, 'backtest_attempted_at') ?? 0);
    if (now - last < every * DAY || now - tried < DAY) return;
    let files: string[];
    try {
      files = readdirSync(this.cfg.BACKUP_DIR).filter((f) => /^fahp-.*\.sqlite$/.test(f)).sort().reverse();
    } catch {
      files = [];
    }
    if (!files.length) return; // runs after the first backup
    setMeta(this.db, 'backtest_attempted_at', String(now));
    const started = Date.now();
    let copy: Database.Database | null = null;
    try {
      copy = new Database(join(this.cfg.BACKUP_DIR, files[0]!), { readonly: true, fileMustExist: true });
      // A rerun on the same day replaces that day's report, so it isn't the run before.
      const previous = loadReports(this.cfg.OUTPUT_DIR, 2).find((r) => dateOf(r.generatedAt) !== dateOf(now));
      const report = await runBacktest(copy, { previous }, now);
      saveReport(this.cfg.OUTPUT_DIR, report);
      setMeta(this.db, 'backtest_at', String(now));
      const found = flags(loadReports(this.cfg.OUTPUT_DIR, 2));
      this.log.info('backtest done', { from: files[0], houses: report.houses.length, ms: Date.now() - started, findings: found.length });
      for (const f of found) this.log.info('backtest finding', { finding: f });
    } catch (e) {
      this.log.error('backtest failed; retrying in a day', { err: e as Error });
    } finally {
      copy?.close();
    }
  }

  /** Nightly SQLite backup to BACKUP_DIR, keeping the newest BACKUP_KEEP files. */
  async maybeBackup(now: number): Promise<void> {
    const last = Number(getMeta(this.db, 'last_backup_at') ?? 0);
    if (now - last < DAY || this.db.memory) return;
    mkdirSync(this.cfg.BACKUP_DIR, { recursive: true });
    const name = `fahp-${new Date(now * 1000).toISOString().slice(0, 10)}.sqlite`;
    try {
      const path = join(this.cfg.BACKUP_DIR, name);
      await this.db.backup(path);
      // One self-contained file: the copy inherits WAL mode, under which even a read-only open
      // (the weekly backtest) leaves -wal/-shm files beside it.
      const copy = new Database(path);
      copy.pragma('journal_mode = DELETE');
      copy.close();
      setMeta(this.db, 'last_backup_at', String(now));
      const old = readdirSync(this.cfg.BACKUP_DIR).filter((f) => /^fahp-.*\.sqlite$/.test(f)).sort().reverse().slice(this.cfg.BACKUP_KEEP);
      for (const f of old) for (const ext of ['', '-wal', '-shm']) rmSync(join(this.cfg.BACKUP_DIR, f + ext), { force: true });
      this.log.info('backup written', { file: name, removed: old.length });
    } catch (e) {
      this.log.error('backup failed', { err: e as Error });
    }
  }
}
