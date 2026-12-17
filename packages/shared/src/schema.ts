import { z } from 'zod';
import { FORMAT_VERSION, ITEM_FIELDS, RECIPE_FIELDS } from './format';
import { FACTIONS, RULESETS, isHouseKey } from './houses';

const copper = z.number().int().nonnegative();
const unixSeconds = z.number().int().positive();

/** Item key: item id, optionally followed by ":" and value-changing modifiers, e.g. "2589" or "19019:6654.1". */
export const itemKeySchema = z.string().regex(/^\d+(:[\w.]+)?$/);

export const itemRowSchema = z.tuple([
  copper, // mv
  copper, // min
  z.number().int().nonnegative(), // qty
  z.number().nonnegative(), // soldPerDay
  z.number().min(0).max(1), // sellThru
  z.number(), // trendPct
  z.number().nonnegative(), // vol
  z.number().min(0).max(1), // conf
  copper, // p10
  copper, // p25
  copper, // mvMed
]);

export const houseDataSchema = z.object({
  id: z.number().int().positive(),
  ruleset: z.enum(RULESETS),
  faction: z.enum(FACTIONS),
  /** AH cut on sale, 0..1. */
  cut: z.number().min(0).max(1),
  snapshotAt: unixSeconds,
  items: z.record(itemKeySchema, itemRowSchema),
  /** Best UTC hours (0-23) to sell, best first, only for items with enough sales observed. */
  hourly: z.record(itemKeySchema, z.array(z.number().int().min(0).max(23)).max(24)),
});

export const staticItemSchema = z.object({
  vendorSell: copper,
  /** Per-unit vendor buy price; 0 when no vendor sells it or it is unknown. */
  vendorBuy: copper,
  stackable: z.boolean(),
});

const skill = z.number().int().nonnegative();

/** spellId -> RECIPE_FIELDS: [item, qty, reagents, skillLine, yellow, gray, cooldown, cdCategory, station, tools] */
export const recipeSchema = z.tuple([
  z.number().int().nonnegative(), // item (0 = makes no item)
  z.number().nonnegative(), // qty
  z.record(z.string().regex(/^\d+$/), z.number().int().positive()), // reagents
  z.number().int().positive(), // skillLine
  skill, // yellow
  skill, // gray
  z.number().int().nonnegative(), // cooldown seconds
  z.number().int().nonnegative(), // cdCategory
  z.number().int().nonnegative(), // station (minor 3; 0 = none)
  z.array(z.array(z.number().int().positive()).min(1)), // tools (minor 5): per tool, the items serving as it
]);

const side = z.enum(['A', 'H']);
const posInt = z.number().int().positive();

/** An NPC that teaches or sells a recipe: name and zone (no ids or positions upstream). */
const npcSchema = z.object({
  npc: z.string().min(1),
  zone: z.string().optional(),
  /** Alliance or Horde only; absent = both. */
  side: side.optional(),
  /** A reputation faction the NPC belongs to (e.g. "Emerald Circle"). */
  faction: z.string().optional(),
});

/**
 * Minor 4: where a recipe is learned, keyed by spell id like `recipes`. From AKForeverRecipes
 * (MIT), reviewed by the collector before use; see `credits`. Copper prices are list prices,
 * before any reputation discount.
 */
export const recipeSourceSchema = z.object({
  /** Skill the recipe is learned at. */
  learn: skill,
  /** Any trainer of the profession teaches it. */
  trainer: z.literal(true).optional(),
  /** `trainer` is a guess: Forever added the recipe and no trainer's list read has it. */
  unsure: z.literal(true).optional(),
  /** What a trainer asks for it (list price). */
  cost: copper.optional(),
  /** Not every trainer teaches it: only these NPCs do. */
  teachers: z.array(npcSchema).optional(),
  /** Vendors selling its recipe item; price absent when not known; limited = limited stock. */
  vendors: z.array(npcSchema.extend({ price: copper.optional(), limited: z.literal(true).optional() })).optional(),
  /** Its price in Merchant's Favor (Forever's recipe vendors' currency). */
  favor: posInt.optional(),
  /** How many trainers of the profession sell its recipe item. */
  trainersSell: posInt.optional(),
  /** Quests that reward it (information only for plans). */
  quests: z.array(z.object({ name: z.string().min(1), zone: z.string().optional(), side: side.optional(), level: z.number().int().optional() })).optional(),
  /** A quest teaches it; which one isn't known. */
  byQuest: z.literal(true).optional(),
  /** Creatures (or objects, or fishing) that drop its recipe item; chance in percent (information only). */
  drops: z.array(z.object({
    npc: z.string().min(1),
    zone: z.string().optional(),
    chance: z.number().nonnegative().optional(),
    object: z.literal(true).optional(),
    fished: z.literal(true).optional(),
  })).optional(),
  /** A world drop from creatures of these levels. */
  world: z.tuple([z.number().int(), z.number().int()]).optional(),
  /** The recipe item that teaches it. */
  item: posInt.optional(),
  /** The recipe item binds on pickup. */
  bop: z.literal(true).optional(),
  /** Reputation the recipe item needs to be bought or used: [faction id, faction name, standing (the item
   *  table's count: 0 Hated .. 3 Neutral, 4 Friendly, 5 Honored, 6 Revered, 7 Exalted)]. */
  rep: z.tuple([posInt, z.string(), z.number().int()]).optional(),
  /** Comes with the profession's skill by itself. */
  auto: z.literal(true).optional(),
  /** Its source is Classic's, not yet confirmed for Forever. */
  classic: z.literal(true).optional(),
  /** Forever added the recipe. */
  new: z.literal(true).optional(),
  /** The specialization it needs ("Gnomish", "Dragonscale", "Armorsmith", ...). */
  spec: z.string().optional(),
});

const headerRow = (fields: readonly string[], name: string) =>
  z.array(z.string()).refine((a) => a.length === fields.length && a.every((f, i) => f === fields[i]), {
    message: `${name} must be ${fields.join(',')}`,
  });

export const dataFileSchema = z.object({
  version: z.literal(FORMAT_VERSION),
  minor: z.number().int().nonnegative(),
  generatedAt: unixSeconds,
  region: z.enum(['us', 'eu', 'kr', 'tw']),
  /** Whole days of history behind the numbers; the addon shows "learning" below LEARNING_DAYS. */
  historyDays: z.number().int().nonnegative(),
  itemFields: headerRow(ITEM_FIELDS, 'itemFields'),
  recipeFields: headerRow(RECIPE_FIELDS, 'recipeFields'),
  // Plain boolean refine: a type-guard refine makes zod infer an exhaustive record of every key.
  houses: z.record(z.string().refine((k): boolean => isHouseKey(k), 'invalid house key'), houseDataSchema),
  static: z.record(z.string().regex(/^\d+$/), staticItemSchema),
  recipes: z.record(z.string().regex(/^\d+$/), recipeSchema),
  /**
   * Minor 2: recipe items that teach a published recipe, item id -> [spellId, skill level
   * needed to learn it]. Absent in older files.
   */
  recipeItems: z.record(z.string().regex(/^\d+$/), z.tuple([z.number().int().positive(), skill])).optional(),
  /** Minor 4: where each recipe is learned, spell id -> source. Absent in older files. */
  recipeSources: z.record(z.string().regex(/^\d+$/), recipeSourceSchema).optional(),
  /** Minor 4: notices for data from other projects (their licenses ask for them). */
  credits: z.array(z.string()).optional(),
});

export type HouseData = z.infer<typeof houseDataSchema>;
export type StaticItem = z.infer<typeof staticItemSchema>;
export type Recipe = z.infer<typeof recipeSchema>;
export type RecipeSource = z.infer<typeof recipeSourceSchema>;
export type DataFile = z.infer<typeof dataFileSchema>;
