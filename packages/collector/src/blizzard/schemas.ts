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
