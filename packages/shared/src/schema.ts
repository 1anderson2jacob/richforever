import { z } from 'zod';
import { FORMAT_VERSION, ITEM_FIELDS } from './format';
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

/** spellId -> [outputItemId, outputQty, { [reagentItemId]: qty }] */
export const recipeSchema = z.tuple([
  z.number().int().positive(),
  z.number().positive(),
  z.record(z.string().regex(/^\d+$/), z.number().int().positive()),
]);

export const dataFileSchema = z.object({
  version: z.literal(FORMAT_VERSION),
  minor: z.number().int().nonnegative(),
  generatedAt: unixSeconds,
  region: z.enum(['us', 'eu', 'kr', 'tw']),
  /** Whole days of history behind the numbers; the addon shows "learning" below LEARNING_DAYS. */
  historyDays: z.number().int().nonnegative(),
  itemFields: z
    .array(z.string())
    .refine((a) => a.length === ITEM_FIELDS.length && a.every((f, i) => f === ITEM_FIELDS[i]), {
      message: `itemFields must be ${ITEM_FIELDS.join(',')}`,
    }),
  // Plain boolean refine: a type-guard refine makes zod infer an exhaustive record of every key.
  houses: z.record(z.string().refine((k): boolean => isHouseKey(k), 'invalid house key'), houseDataSchema),
  static: z.record(z.string().regex(/^\d+$/), staticItemSchema),
  recipes: z.record(z.string().regex(/^\d+$/), recipeSchema),
});

export type HouseData = z.infer<typeof houseDataSchema>;
export type StaticItem = z.infer<typeof staticItemSchema>;
export type Recipe = z.infer<typeof recipeSchema>;
export type DataFile = z.infer<typeof dataFileSchema>;
