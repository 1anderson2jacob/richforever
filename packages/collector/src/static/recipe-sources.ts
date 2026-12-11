// Recipe sources: where each profession recipe is learned (trainer and its cost, vendors and
// their prices, quests, drops), from AKForeverRecipes (github.com/ajkatz/AKForeverRecipes, MIT),
// whose data comes from foreverchanges.pro, Wowhead's Forever pages and the QuestieDB Forever
// database. No game API or client table has these.
//
// Checked daily: the repository's newest commit is downloaded (its Data/<Profession>.lua files,
// read by a strict parser, never run) and reviewed before use. A version that fails the review
// is held back, with its reasons, and the last accepted one stays published; `pnpm --filter
// @fahp/collector sources` prints the review of the newest version and `--accept` takes it
// anyway after a look.

import { z } from 'zod';
import type { RecipeSource } from '@fahp/shared';
import { getMeta, setMeta, type DB } from '../db/db';
import type { Logger } from '../log';
import { parseAkDataFile, type LuaLiteral } from './lua-literal';

export const SOURCES_REPO = 'ajkatz/AKForeverRecipes';
const API = 'https://api.github.com';
const RAW = 'https://raw.githubusercontent.com';
/** Data files that aren't a profession's recipes. */
const NOT_RECIPES = new Set(['Data/Training.lua', 'Data/Cooldowns.lua']);
const MAX_FILE_BYTES = 8 * 1024 * 1024;

// Review thresholds. The first version accepted (11 Dec 2026, commit 190b079) had 2,178 recipes
// in nine professions, 2,129 with a source, all of them published recipes.
const MIN_RECIPES = 1000;
const MIN_JOINED_SHARE = 0.8;
const MIN_KEPT_SHARE = 0.95;
const MIN_KEPT_PER_PROFESSION = 0.9;
const MAX_COST_SWINGS_SHARE = 0.05;
const MAX_COST_SWINGS_MIN = 5;

const int = z.number().int();
const posInt = int.positive();
const copper = int.nonnegative();
const side = z.enum(['A', 'H']);
const npc = z.object({
  npc: z.string().min(1),
  zone: z.string().optional(),
  side: side.optional(),
  faction: z.string().optional(),
  title: z.string().optional(),
});

/** One R({...}) record as AKForeverRecipes writes it (Data.lua describes the fields). */
const akRecipeSchema = z.object({
  spell: posInt,
  name: z.string().min(1),
  learn: copper,
  trainer: z.boolean().optional(),
  unsure: z.boolean().optional(),
  cost: copper.optional(),
  teachers: z.array(npc).optional(),
  taught: npc.optional(),
  vendors: z.array(npc.extend({ price: copper.optional(), limited: z.boolean().optional() })).optional(),
  favor: posInt.optional(),
  trainersSell: posInt.optional(),
  quests: z.array(z.object({ name: z.string().min(1), zone: z.string().optional(), side: side.optional(), level: int.optional() })).optional(),
  byQuest: z.boolean().optional(),
  drops: z.array(z.object({
    npc: z.string().min(1),
    zone: z.string().optional(),
    chance: z.number().nonnegative().optional(),
    min: int.optional(),
    max: int.optional(),
    object: z.boolean().optional(),
    fished: z.boolean().optional(),
  })).optional(),
  world: z.tuple([int, int]).optional(),
  recipe: z.object({
    id: posInt,
    name: z.string(),
    bop: z.boolean().optional(),
    rep: z.tuple([posInt, z.string(), int]).optional(),
  }).optional(),
  auto: z.boolean().optional(),
  classic: z.boolean().optional(),
  new: z.boolean().optional(),
  spec: z.string().optional(),
});
type AkRecipe = z.infer<typeof akRecipeSchema>;

/** Fields upstream has that we don't publish (what it makes, its colours, its reagents: we have them). */
const IGNORED_FIELDS = new Set(['item', 'icon', 'kind', 'stats', 'desc', 'yellow', 'green', 'grey', 'level', 'reagents',
  'makes', 'station', 'via', 'made', 'capitals']);
const KNOWN_FIELDS = new Set([...Object.keys(akRecipeSchema.shape), ...IGNORED_FIELDS]);

/** A source as the data file carries it (@fahp/shared recipeSourceSchema). */
export function toSource(r: AkRecipe): RecipeSource {
  const s: RecipeSource = { learn: r.learn };
  if (r.trainer) s.trainer = true;
  if (r.unsure) s.unsure = true;
  if (r.cost !== undefined) s.cost = r.cost;
  const teachers = [...(r.teachers ?? []), ...(r.taught ? [r.taught] : [])];
  if (teachers.length) s.teachers = teachers.map(({ npc, zone, side, faction }) => ({ npc, zone, side, faction }));
  if (r.vendors?.length) {
    s.vendors = r.vendors.map(({ npc, zone, side, faction, price, limited }) => ({
      npc, zone, side, faction, price, limited: limited ? true : undefined,
    }));
  }
  if (r.favor) s.favor = r.favor;
  if (r.trainersSell) s.trainersSell = r.trainersSell;
  if (r.quests?.length) s.quests = r.quests;
  if (r.byQuest) s.byQuest = true;
  if (r.drops?.length) {
    s.drops = r.drops.map(({ npc, zone, chance, object, fished }) => ({
      npc, zone, chance, object: object ? true : undefined, fished: fished ? true : undefined,
    }));
  }
  if (r.world) s.world = r.world;
  if (r.recipe) {
    s.item = r.recipe.id;
    if (r.recipe.bop) s.bop = true;
    if (r.recipe.rep) s.rep = r.recipe.rep;
  }
  if (r.auto) s.auto = true;
  if (r.classic) s.classic = true;
  if (r.new) s.new = true;
  if (r.spec) s.spec = r.spec;
  // Drop the undefined fields zod and the maps above leave, so stored JSON stays small.
  return JSON.parse(JSON.stringify(s)) as RecipeSource;
}

function hasSource(s: RecipeSource): boolean {
  return Boolean(s.trainer || s.teachers || s.vendors || s.favor || s.trainersSell || s.quests || s.byQuest || s.drops
    || s.world || s.auto);
}

export interface SourceEntry {
  spell: number;
  skillLine: number;
  source: RecipeSource;
}

/** A downloaded version, parsed and validated. */
export interface SourcesVersion {
  commit: string;
  license: string;
  entries: SourceEntry[];
  /** Records that failed validation ("file: spell or index: problem"). */
  invalid: string[];
  /** Fields upstream added that we don't know (not a failure: worth a look). */
  unknownFields: string[];
  duplicates: number[];
}

/** Parse and validate one version's data files ({ path: source text }). */
export function readVersion(commit: string, license: string, files: Record<string, string>): SourcesVersion {
  const entries: SourceEntry[] = [];
  const invalid: string[] = [];
  const unknown = new Set<string>();
  const seen = new Set<number>();
  const duplicates: number[] = [];
  for (const [path, text] of Object.entries(files)) {
    let parsed;
    try {
      parsed = parseAkDataFile(text);
    } catch (e) {
      invalid.push(`${path}: ${(e as Error).message}`);
      continue;
    }
    const line = parsed.meta.line;
    if (typeof line !== 'number' || !Number.isInteger(line) || line <= 0) {
      invalid.push(`${path}: no skill line`);
      continue;
    }
    parsed.recipes.forEach((raw: { [k: string]: LuaLiteral }, i) => {
      for (const k of Object.keys(raw)) if (!KNOWN_FIELDS.has(k)) unknown.add(k);
      const r = akRecipeSchema.safeParse(raw);
      if (!r.success) {
        invalid.push(`${path}: ${typeof raw.spell === 'number' ? `spell ${raw.spell}` : `record ${i + 1}`}: ${r.error.issues[0]?.path.join('.')} ${r.error.issues[0]?.message}`);
        return;
      }
      if (seen.has(r.data.spell)) {
        duplicates.push(r.data.spell);
        return;
      }
      seen.add(r.data.spell);
      entries.push({ spell: r.data.spell, skillLine: line, source: toSource(r.data) });
    });
  }
  return { commit, license, entries, invalid, unknownFields: [...unknown].sort(), duplicates };
}

export interface Review {
  ok: boolean;
  /** Why it is held back; empty when ok. */
  reasons: string[];
  /** What changed against the accepted version, for the log. */
  notes: string[];
  summary: { recipes: number; withSource: number; joined: number; byLine: Record<string, number> };
}

function summarize(entries: SourceEntry[], published: Set<number>) {
  const byLine: Record<string, number> = {};
  let withSource = 0;
  let joined = 0;
  for (const e of entries) {
    byLine[e.skillLine] = (byLine[e.skillLine] ?? 0) + 1;
    if (hasSource(e.source)) withSource++;
    if (published.has(e.spell)) joined++;
  }
  return { recipes: entries.length, withSource, joined, byLine };
}

/**
 * Review a version against the accepted one (`previous`, empty the first time) and the published
 * recipes' spell ids (`published`, empty when recipes haven't been fetched yet: that check is
 * skipped). Any reason holds the version back.
 */
export function reviewVersion(next: SourcesVersion, previous: SourceEntry[], published: Set<number>): Review {
  const reasons: string[] = [];
  const notes: string[] = [];
  const summary = summarize(next.entries, published);
  if (!/^MIT License/.test(next.license.trim())) reasons.push('the license is no longer MIT');
  if (next.invalid.length) reasons.push(`${next.invalid.length} records or files failed validation, first: ${next.invalid[0]}`);
  if (summary.recipes < MIN_RECIPES) reasons.push(`only ${summary.recipes} recipes (at least ${MIN_RECIPES} expected)`);
  if (published.size && summary.joined < summary.recipes * MIN_JOINED_SHARE) {
    reasons.push(`only ${summary.joined} of ${summary.recipes} recipes match a published recipe's spell id`);
  }
  if (next.unknownFields.length) notes.push(`new fields, not published: ${next.unknownFields.join(', ')}`);
  if (next.duplicates.length) notes.push(`${next.duplicates.length} recipes listed twice, first kept (${next.duplicates.slice(0, 5).join(', ')})`);
  if (previous.length) {
    const before = summarize(previous, published);
    if (summary.recipes < before.recipes * MIN_KEPT_SHARE) reasons.push(`recipes fell from ${before.recipes} to ${summary.recipes}`);
    if (summary.withSource < before.withSource * MIN_KEPT_SHARE) {
      reasons.push(`recipes with a source fell from ${before.withSource} to ${summary.withSource}`);
    }
    for (const [line, n] of Object.entries(before.byLine)) {
      const now = summary.byLine[line] ?? 0;
      if (now < n * MIN_KEPT_PER_PROFESSION) reasons.push(`skill line ${line}: recipes fell from ${n} to ${now}`);
    }
    const prevCost = new Map(previous.filter((e) => e.source.cost).map((e) => [e.spell, e.source.cost!]));
    let compared = 0;
    const swings: string[] = [];
    for (const e of next.entries) {
      const was = prevCost.get(e.spell);
      if (!was || !e.source.cost) continue;
      compared++;
      const ratio = e.source.cost / was;
      if (ratio > 2 || ratio < 0.5) swings.push(`${e.spell} ${was} -> ${e.source.cost}`);
    }
    if (swings.length > Math.max(MAX_COST_SWINGS_MIN, compared * MAX_COST_SWINGS_SHARE)) {
      reasons.push(`${swings.length} of ${compared} trainer costs more than halved or doubled, e.g. ${swings.slice(0, 3).join(', ')}`);
    } else if (swings.length) {
      notes.push(`trainer costs that halved or doubled: ${swings.join(', ')}`);
    }
    const delta = summary.recipes - before.recipes;
    if (delta) notes.push(`${delta > 0 ? '+' : ''}${delta} recipes`);
  }
  return { ok: reasons.length === 0, reasons, notes, summary };
}

// --- Download ---------------------------------------------------------------------------------

const treeSchema = z.object({
  truncated: z.boolean(),
  tree: z.array(z.object({ path: z.string(), type: z.string(), size: z.number().optional() })),
});

const HEADERS = { 'User-Agent': 'fahp-collector', Accept: 'application/vnd.github+json' };

async function getJson<S extends z.ZodType>(fetchFn: typeof fetch, url: string, schema: S): Promise<z.infer<S>> {
  const res = await fetchFn(url, { headers: HEADERS });
  if (!res.ok) throw new Error(`${url}: HTTP ${res.status}`);
  const parsed = schema.safeParse(await res.json());
  if (!parsed.success) throw new Error(`${url}: unexpected shape: ${parsed.error.issues[0]?.message}`);
  return parsed.data;
}

async function getText(fetchFn: typeof fetch, url: string): Promise<string> {
  const res = await fetchFn(url, { headers: { 'User-Agent': HEADERS['User-Agent'] } });
  if (!res.ok) throw new Error(`${url}: HTTP ${res.status}`);
  const text = await res.text();
  if (text.length > MAX_FILE_BYTES) throw new Error(`${url}: larger than ${MAX_FILE_BYTES} bytes`);
  return text;
}

/** The repository's newest commit id (asked for alone, not the whole commit and its diff). */
export async function latestCommit(fetchFn: typeof fetch, repo = SOURCES_REPO): Promise<string> {
  const url = `${API}/repos/${repo}/commits/HEAD`;
  const res = await fetchFn(url, { headers: { ...HEADERS, Accept: 'application/vnd.github.sha' } });
  if (!res.ok) throw new Error(`${url}: HTTP ${res.status}`);
  const sha = (await res.text()).trim();
  if (!/^[0-9a-f]{40}$/.test(sha)) throw new Error(`${url}: not a commit id`);
  return sha;
}

/** Download and read one commit's data files and license. */
export async function downloadVersion(fetchFn: typeof fetch, commit: string, repo = SOURCES_REPO): Promise<SourcesVersion> {
  const tree = await getJson(fetchFn, `${API}/repos/${repo}/git/trees/${commit}?recursive=1`, treeSchema);
  if (tree.truncated) throw new Error('repository tree truncated');
  const paths = tree.tree
    .filter((t) => t.type === 'blob' && /^Data\/[A-Za-z]+\.lua$/.test(t.path) && !NOT_RECIPES.has(t.path))
    .map((t) => t.path)
    .sort();
  if (!paths.length) throw new Error('no Data/<Profession>.lua files');
  const license = await getText(fetchFn, `${RAW}/${repo}/${commit}/LICENSE`);
  const files: Record<string, string> = {};
  for (const p of paths) files[p] = await getText(fetchFn, `${RAW}/${repo}/${commit}/${p}`);
  return readVersion(commit, license, files);
}

// --- Storage ----------------------------------------------------------------------------------

export function loadSources(db: DB): SourceEntry[] {
  const rows = db.prepare('SELECT spell_id, skill_line, data FROM recipe_source ORDER BY spell_id').all() as {
    spell_id: number; skill_line: number; data: string;
  }[];
  return rows.map((r) => ({ spell: r.spell_id, skillLine: r.skill_line, source: JSON.parse(r.data) as RecipeSource }));
}

/** Replace the accepted sources with `v` (only valid records are stored). */
export function acceptVersion(db: DB, v: SourcesVersion, now: number): void {
  const ins = db.prepare('INSERT INTO recipe_source (spell_id, skill_line, data) VALUES (?, ?, ?)');
  db.transaction(() => {
    db.prepare('DELETE FROM recipe_source').run();
    for (const e of v.entries) ins.run(e.spell, e.skillLine, JSON.stringify(e.source));
    setMeta(db, 'sources_commit', v.commit);
    setMeta(db, 'sources_accepted_at', String(now));
    setMeta(db, 'sources_license', v.license);
    db.prepare("DELETE FROM meta WHERE key = 'sources_held'").run();
  })();
}

export interface SourcesStatus {
  /** The accepted version's commit, or null before the first. */
  commit: string | null;
  acceptedAt: number | null;
  checkedAt: number | null;
  /** The newest version when it failed review: its commit, when, and why. */
  held: { commit: string; at: number; reasons: string[] } | null;
}

export function sourcesStatus(db: DB): SourcesStatus {
  const num = (k: string) => (getMeta(db, k) ? Number(getMeta(db, k)) : null);
  const held = getMeta(db, 'sources_held');
  return {
    commit: getMeta(db, 'sources_commit'),
    acceptedAt: num('sources_accepted_at'),
    checkedAt: num('sources_checked_at'),
    held: held ? (JSON.parse(held) as SourcesStatus['held']) : null,
  };
}

/**
 * The daily check: if the repository has a commit not yet accepted or held, download it, review
 * it, and accept it or hold it back. Network and shape failures throw (the caller retries).
 */
export async function refreshSources(db: DB, fetchFn: typeof fetch, published: Set<number>, now: number, log: Logger,
  repo = SOURCES_REPO): Promise<void> {
  const commit = await latestCommit(fetchFn, repo);
  setMeta(db, 'sources_checked_at', String(now));
  const held = sourcesStatus(db).held;
  if (commit === getMeta(db, 'sources_commit') || commit === held?.commit) return;
  const version = await downloadVersion(fetchFn, commit, repo);
  const review = reviewVersion(version, loadSources(db), published);
  const fields = { commit: commit.slice(0, 7), ...review.summary, notes: review.notes };
  if (!review.ok) {
    setMeta(db, 'sources_held', JSON.stringify({ commit, at: now, reasons: review.reasons }));
    log.error('recipe sources held back: the new version failed review; the accepted one stays published', { ...fields, reasons: review.reasons });
    return;
  }
  acceptVersion(db, version, now);
  log.info('recipe sources updated', fields);
}

/** The data file's `recipeSources`: accepted sources of published recipes. */
export function publishedRecipeSources(db: DB, published: Set<number>): Record<string, RecipeSource> {
  const out: Record<string, RecipeSource> = {};
  for (const e of loadSources(db)) if (published.has(e.spell)) out[String(e.spell)] = e.source;
  return out;
}

/** The data file's `credits` line for the sources (the MIT license asks for its notice). */
export function sourcesCredit(db: DB): string | null {
  const commit = getMeta(db, 'sources_commit');
  const license = getMeta(db, 'sources_license');
  if (!commit || !license) return null;
  return `Recipe sources: AKForeverRecipes, https://github.com/${SOURCES_REPO} (commit ${commit.slice(0, 7)}).\n${license.trim()}`;
}
