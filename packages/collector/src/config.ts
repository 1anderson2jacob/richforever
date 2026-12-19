import { readFileSync } from 'node:fs';
import { z } from 'zod';
import { RULESETS, isHouseKey, type HouseKey, type Ruleset } from '@fahp/shared';

const csv = (s: string) => s.split(',').map((x) => x.trim()).filter(Boolean);

const rulesetList = z
  .string()
  .default('all')
  .transform((s, ctx): Ruleset[] => {
    if (s.trim().toLowerCase() === 'all') return [...RULESETS];
    const out = csv(s.toLowerCase());
    for (const r of out) {
      if (!(RULESETS as readonly string[]).includes(r)) ctx.addIssue({ code: 'custom', message: `unknown ruleset "${r}" (expected ${RULESETS.join(', ')})` });
    }
    return out as Ruleset[];
  });

const houseKeyList = z
  .string()
  .default('')
  .transform((s, ctx): HouseKey[] => {
    const out = csv(s.toLowerCase());
    for (const k of out) if (!isHouseKey(k)) ctx.addIssue({ code: 'custom', message: `invalid house key "${k}" (e.g. normal-alliance)` });
    return out as HouseKey[];
  });

/** JSON object of Blizzard house id -> house key, overriding the area-based guess. */
const houseMap = z
  .string()
  .default('{}')
  .transform((s, ctx): Record<number, HouseKey> => {
    let raw: unknown;
    try {
      raw = JSON.parse(s);
    } catch {
      ctx.addIssue({ code: 'custom', message: 'HOUSE_MAP must be JSON, e.g. {"110":"pvp-alliance"}' });
      return {};
    }
    const out: Record<number, HouseKey> = {};
    for (const [id, key] of Object.entries(raw as Record<string, unknown>)) {
      if (!/^\d+$/.test(id) || typeof key !== 'string' || !isHouseKey(key)) {
        ctx.addIssue({ code: 'custom', message: `HOUSE_MAP entry ${id}: ${String(key)} is invalid` });
        continue;
      }
      out[Number(id)] = key;
    }
    return out;
  });

export const configSchema = z.object({
  BLIZZARD_CLIENT_ID: z.string().min(1),
  BLIZZARD_CLIENT_SECRET: z.string().min(1),
  REGION: z.enum(['us', 'eu', 'kr', 'tw']).default('us'),
  /** Rulesets whose houses are polled and stored. */
  RULESETS: rulesetList,
  /** Houses written to the addon file. Blackwater of each listed ruleset is added automatically. Empty = all polled. */
  PUBLISH_HOUSES: houseKeyList,
  /** Order of rulesets by "area" (n-th Alliance/Horde/Blackwater house by id). Unverified; see docs/spec.md. */
  AREA_RULESETS: z.string().default('pvp,normal,hardcore,rp,rp-pvp').transform((s) => csv(s.toLowerCase()) as Ruleset[]),
  HOUSE_MAP: houseMap,
  /** Ruleset id used to build auction URLs (every ruleset lists the same houses). Empty = first in index. */
  API_RULESET_ID: z.coerce.number().int().positive().optional(),
  POLL_MINUTES: z.coerce.number().int().min(5).max(120).default(20),
  HOURLY_RETENTION_DAYS: z.coerce.number().int().min(2).max(365).default(30),
  /** Inferred sales are an upper bound (cancels, relists); multiply by this. */
  SOLD_DISCOUNT: z.coerce.number().min(0).max(1).default(0.7),
  DB_PATH: z.string().default('./data/fahp.sqlite'),
  OUTPUT_DIR: z.string().default('./data/out'),
  BACKUP_DIR: z.string().default('./data/backups'),
  BACKUP_KEEP: z.coerce.number().int().min(1).default(7),
  /** Days between forecast backtests over the newest backup (served at /backtest); 0 turns them off. */
  BACKTEST_DAYS: z.coerce.number().int().min(0).default(7),
  /** GitHub repository the recipe sources come from, checked daily ("" = off). */
  SOURCES_REPO: z.string().regex(/^([\w.-]+\/[\w.-]+)?$/).default('ajkatz/AKForeverRecipes'),
  /** wago.tools product whose client tables are kept current, checked daily ("" = off: the bundled snapshot only). */
  WAGO_PRODUCT: z.string().regex(/^[a-z0-9_]*$/).default('wowf'),
  SYNC_TOKEN: z.string().min(24, 'SYNC_TOKEN must be at least 24 characters (try: openssl rand -hex 32)'),
  PORT: z.coerce.number().int().default(8080),
  HOST: z.string().default('0.0.0.0'),
  LOG_LEVEL: z.enum(['debug', 'info', 'warn', 'error']).default('info'),
});

export type Config = z.infer<typeof configSchema>;

/** Minimal .env reader so local runs need no extra dependency; real env vars win. */
export function loadDotEnv(file = '.env'): void {
  let text: string;
  try {
    text = readFileSync(file, 'utf8');
  } catch {
    return;
  }
  for (const line of text.split(/\r?\n/)) {
    const m = /^\s*([A-Z0-9_]+)\s*=\s*(.*?)\s*$/.exec(line);
    if (!m || m[1]! in process.env) continue;
    process.env[m[1]!] = m[2]!.replace(/^(["'])(.*)\1$/, '$2');
  }
}

export function loadConfig(env: NodeJS.ProcessEnv = process.env): Config {
  const r = configSchema.safeParse(env);
  if (!r.success) {
    const lines = r.error.issues.map((i) => `  ${i.path.join('.') || '(root)'}: ${i.message}`);
    throw new Error(`Invalid configuration:\n${lines.join('\n')}`);
  }
  return r.data;
}
