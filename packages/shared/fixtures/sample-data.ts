// A small but realistic data file used by TypeScript tests and (via gen:fixture) the Lua tests.
import { FORMAT_MINOR, FORMAT_VERSION, ITEM_FIELDS, RECIPE_FIELDS } from '../src/format';
import type { DataFile } from '../src/schema';

export const SAMPLE_GENERATED_AT = 1764470400; // 2025-11-30T02:40:00Z

export const sampleData: DataFile = {
  version: FORMAT_VERSION,
  minor: FORMAT_MINOR,
  generatedAt: SAMPLE_GENERATED_AT,
  region: 'us',
  historyDays: 9,
  itemFields: [...ITEM_FIELDS],
  recipeFields: [...RECIPE_FIELDS],
  houses: {
    'normal-alliance': {
      id: 111,
      ruleset: 'normal',
      faction: 'alliance',
      cut: 0.05,
      snapshotAt: SAMPLE_GENERATED_AT - 2400,
      items: {
        '2589': [28, 25, 532, 410, 0.62, -4, 0.11, 0.9, 26, 27, 28], // Linen Cloth
        '12360': [61000, 58500, 14, 3.1, 0.41, 7.5, 0.18, 0.6, 59000, 60000, 61000], // Arcanite Bar
        '12359': [2400, 2200, 380, 95, 0.7, 1.2, 0.09, 0.85, 2300, 2350, 2400], // Thorium Bar
        '12363': [9800, 9500, 40, 12, 0.55, -2, 0.14, 0.7, 9600, 9700, 9800], // Arcane Crystal
        '19019:6654.1': [5000000, 4900000, 1, 0.05, 0.2, 0, 0.3, 0.2, 4900000, 4900000, 5000000], // bonus-list variant key
        '4338': [1500, 600, 400, 120, 0.6, 0, 0.1, 0.8, 1300, 1450, 1500], // Mageweave Cloth: flip (cheap floor)
        '15226': [4000, 1500, 6, 0.5, 0.3, 0, 0.2, 0.4, 1500, 2500, 4000], // a green listed below vendor price
        '13926': [30000, 28000, 20, 1, 0.4, 0, 0.1, 0.6, 28500, 29000, 30000], // Golden Pearl: cheaper here than Blackwater
        '3857': [19999, 19999, 16, 250, 0.42, 0, 0, 0.5, 19999, 19999, 1100], // Coal: cheap supply sold out, troll listing left
        '3577': [1285, 1199, 369, 696, 0.29, 0, 0, 0.6, 1199, 1250, 1285], // Gold Bar: busy market
        '12958': [100000, 90000, 2, 0.2, 0.3, 0, 0.1, 0.3, 90000, 95000, 100000], // Recipe: Transmute Arcanite
        // Minor Healing Potion and its herbs: floors too close to market value to flip, so they
        // only show up in plans through crafting or holdings.
        '118': [300, 290, 200, 80, 0.6, 0, 0.1, 0.8, 292, 295, 300], // Minor Healing Potion
        '2447': [60, 56, 500, 150, 0.7, 0, 0.05, 0.9, 57, 58, 60], // Peacebloom
        '765': [40, 37, 600, 160, 0.7, 0, 0.05, 0.9, 38, 39, 40], // Silverleaf
      },
      hourly: {
        '2589': [19, 20, 18, 21],
        '12360': [20, 21],
      },
    },
    'normal-blackwater': {
      id: 114,
      ruleset: 'normal',
      faction: 'blackwater',
      cut: 0.15,
      snapshotAt: SAMPLE_GENERATED_AT - 2000,
      items: {
        '2589': [35, 33, 120, 60, 0.5, 2, 0.2, 0.7, 34, 35, 35],
        '12360': [72000, 70000, 6, 1.2, 0.35, 4, 0.22, 0.5, 70000, 71000, 72000],
        '13926': [60000, 55000, 8, 2, 0.5, 0, 0.1, 0.6, 56000, 58000, 60000],
        '3857': [950, 950, 8, 0, 0, 0, 0, 0, 950, 950, 950],
        '3577': [21000, 21000, 7, 47.8, 0.62, 0, 0, 0.5, 21000, 21000, 21000], // Gold Bar: implausible 17x gap
      },
      hourly: {},
    },
  },
  static: {
    '2589': { vendorSell: 13, vendorBuy: 0, stackable: true },
    '12360': { vendorSell: 0, vendorBuy: 0, stackable: true },
    '12359': { vendorSell: 250, vendorBuy: 0, stackable: true },
    '12363': { vendorSell: 0, vendorBuy: 0, stackable: true },
    '4338': { vendorSell: 250, vendorBuy: 0, stackable: true },
    '15226': { vendorSell: 3000, vendorBuy: 0, stackable: false },
    '13926': { vendorSell: 1500, vendorBuy: 0, stackable: true },
    '3857': { vendorSell: 125, vendorBuy: 0, stackable: true },
    '3577': { vendorSell: 600, vendorBuy: 0, stackable: true },
    '118': { vendorSell: 5, vendorBuy: 0, stackable: true },
    '2447': { vendorSell: 5, vendorBuy: 0, stackable: true },
    '765': { vendorSell: 5, vendorBuy: 0, stackable: true },
    '3371': { vendorSell: 1, vendorBuy: 4, stackable: true }, // Empty Vial: vendor-bought
    '12958': { vendorSell: 12500, vendorBuy: 0, stackable: false }, // Recipe: Transmute Arcanite
  },
  recipes: {
    // Transmute: Arcanite — 1 Thorium Bar + 1 Arcane Crystal -> 1 Arcanite Bar; Alchemy, 47 h
    // cooldown shared with the other transmutes (category 310); needs a Philosopher's Stone (or
    // an Alchemist's Stone) in your bags.
    '17187': [12360, 1, { '12359': 1, '12363': 1 }, 171, 275, 290, 169200, 310, 0, [[9149, 13503]]],
    // Minor Healing Potion: Peacebloom + Silverleaf + Empty Vial (a vendor item); Alchemy, no cooldown.
    '2330': [118, 1, { '2447': 1, '765': 1, '3371': 1 }, 171, 55, 95, 0, 0, 0, []],
    // Enchant Bracer - Minor Deflect: makes no item; needs a Runed Copper Rod or any better rod.
    '7428': [0, 0, { '10938': 1 }, 333, 80, 120, 0, 0, 0, [[6218, 6339, 11130, 11145, 16207]]],
    // Coarse Dynamite: the API gives 1-4 per cast; the file carries the mean.
    '3931': [4365, 2.5, { '4364': 3, '2589': 1 }, 202, 90, 105, 0, 0, 0, []],
  },
  recipeItems: {
    // Recipe: Transmute Arcanite (listed on the Alliance AH): teaches 17187, needs Alchemy 275.
    '12958': [17187, 275],
  },
  // Minor 4: where each recipe is learned (AKForeverRecipes, list prices before any discount).
  recipeSources: {
    // A vendor recipe: Alchemist Pestlezugg (Tanaris, both factions) sells it for 5g.
    '17187': { learn: 275, item: 12958, vendors: [{ npc: 'Alchemist Pestlezugg', zone: 'Tanaris', price: 50000 }] },
    // Any Alchemy trainer teaches it for 1s.
    '2330': { learn: 1, trainer: true, cost: 100 },
    // Only drops and a quest teach it: information only for plans; its source is Classic's.
    '7428': {
      learn: 80, item: 6342, classic: true, quests: [{ name: 'A Cleansing Draught', zone: 'Ashenvale', side: 'A', level: 22 }],
      drops: [{ npc: 'Defias Pillager', zone: 'Westfall', chance: 0.8 }], world: [15, 30],
    },
    // An Alliance-only vendor with limited stock and no known price.
    '3931': { learn: 90, item: 4410, vendors: [{ npc: 'Jubie Gadgetspring', zone: 'Azshara', side: 'A', limited: true }] },
  },
  credits: ['Recipe sources: AKForeverRecipes, https://github.com/ajkatz/AKForeverRecipes (commit 190b079).\nMIT License'],
};
