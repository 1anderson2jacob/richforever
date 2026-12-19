// Expected response shapes. Forever's API is undocumented, so these are deliberately loose
// (extra fields pass through) but strict on the fields we use. A mismatch halts publishing.
import { z } from 'zod';

/** Names come back as a plain string with `locale=` set, or as a { en_US: ... } map without it. */
export const localized = z.union([z.string(), z.record(z.string(), z.string().nullable())]);

export function localizedText(v: z.infer<typeof localized> | undefined): string {
  if (v === undefined) return '';
  if (typeof v === 'string') return v;
  return v.en_US ?? v.en_GB ?? Object.values(v).find((x): x is string => !!x) ?? '';
}

export const rulesetIndexSchema = z.looseObject({
  rulesets: z.array(z.looseObject({ id: z.number().int(), name: localized.optional() })).min(1),
});

/** `/data/wow/ruleset/{id}`: { id, name, auctions: { href }, status } */
export const rulesetSchema = z.looseObject({ id: z.number().int(), name: localized.optional() });

/**
 * Every ruleset lists all 15 houses. Hardcore's three (area 3) currently come back without an
 * `auctions` key at all, which the stream parser treats as an empty house.
 */
export const houseIndexSchema = z.looseObject({
  auctions: z.array(z.looseObject({ id: z.number().int(), name: localized.optional() })).min(1),
});

export const TIME_LEFT = ['SHORT', 'MEDIUM', 'LONG', 'VERY_LONG'] as const;
export type TimeLeftName = (typeof TIME_LEFT)[number];

const itemRef = z.looseObject({
  id: z.number().int().positive(),
  bonus_lists: z.array(z.number().int()).optional(),
  modifiers: z.array(z.looseObject({ type: z.number().int(), value: z.number().int() })).optional(),
  pet_species_id: z.number().int().optional(),
});

/** One entry of `/auctions/{house}`. Non-commodity items: price is per auction (`buyout`). */
export const itemAuctionSchema = z.looseObject({
  id: z.number().int(),
  item: itemRef,
  buyout: z.number().int().nonnegative().optional(),
  bid: z.number().int().nonnegative().optional(),
  unit_price: z.number().int().nonnegative().optional(),
  quantity: z.number().int().positive(),
  time_left: z.enum(TIME_LEFT),
});
export type ItemAuction = z.infer<typeof itemAuctionSchema>;

/** One entry of `/auctions/{house}/commodities`: { id, item, quantity, unit_price, time_left }. */
export const commodityAuctionSchema = z.looseObject({
  id: z.number().int(),
  item: z.looseObject({ id: z.number().int().positive() }),
  quantity: z.number().int().positive(),
  unit_price: z.number().int().nonnegative(),
  time_left: z.enum(TIME_LEFT),
});
export type CommodityAuction = z.infer<typeof commodityAuctionSchema>;

const quality = z.looseObject({ type: z.string() }).optional();

export const staticItemSchema = z.looseObject({
  id: z.number().int().positive(),
  name: localized.optional(),
  quality,
  sell_price: z.number().int().nonnegative().optional(),
  purchase_price: z.number().int().nonnegative().optional(),
  purchase_quantity: z.number().int().positive().optional(),
  is_stackable: z.boolean().optional(),
});
export type StaticItemApi = z.infer<typeof staticItemSchema>;

export const itemSearchSchema = z.looseObject({
  page: z.number().int().optional(),
  pageCount: z.number().int().optional(),
  results: z.array(z.looseObject({ data: staticItemSchema })).default([]),
});

// Professions and recipes (static namespace). Verified 2 Dec 2026: 12 professions plus a
// "Test Profession [DNT]", one skill tier each, 2,495 recipes.

const ref = z.looseObject({ id: z.number().int().positive(), name: localized.optional() });

export const professionIndexSchema = z.looseObject({ professions: z.array(ref).min(1) });

export const professionSchema = z.looseObject({
  id: z.number().int().positive(),
  name: localized.optional(),
  skill_tiers: z.array(ref).default([]),
});

export const skillTierSchema = z.looseObject({
  id: z.number().int().positive(),
  categories: z.array(z.looseObject({ recipes: z.array(ref).default([]) })).default([]),
});

/** `crafted_quantity` is { value } for most recipes and { minimum, maximum } for explosives. */
const craftedQuantity = z.union([
  z.looseObject({ value: z.number().positive() }),
  z.looseObject({ minimum: z.number().positive(), maximum: z.number().positive() }),
]);

export const recipeApiSchema = z.looseObject({
  id: z.number().int().positive(),
  name: localized.optional(),
  /** Absent for recipes that make no item (most enchants). */
  crafted_item: ref.optional(),
  crafted_quantity: craftedQuantity.optional(),
  /**
   * A quantity of 0 is a slot the game doesn't ask for: 30 Forever Tailoring recipes (Silky Gown
   * 55462, the Nether cuffs and shoulders, ...) list an enchanting essence at 0 in the API and the
   * client tables alike, and the game shows no such reagent (18 Dec 2026). toStored drops them.
   */
  reagents: z.array(z.looseObject({ reagent: ref, quantity: z.number().int().nonnegative() })).default([]),
});
export type RecipeApi = z.infer<typeof recipeApiSchema>;

/**
 * One recipe item (`/data/wow/item/{id}`, item class 9): the spell it teaches and the skill it
 * needs. Both are optional: books and Season of Discovery spell notes have neither.
 */
export const recipeItemApiSchema = z.looseObject({
  id: z.number().int().positive(),
  preview_item: z
    .looseObject({
      spells: z.array(z.looseObject({ spell: z.looseObject({ id: z.number().int().positive() }) })).optional(),
      requirements: z
        .looseObject({
          skill: z
            .looseObject({ profession: z.looseObject({ id: z.number().int().positive() }), level: z.number().int().nonnegative() })
            .optional(),
        })
        .optional(),
    })
    .optional(),
});
export type RecipeItemApi = z.infer<typeof recipeItemApiSchema>;
