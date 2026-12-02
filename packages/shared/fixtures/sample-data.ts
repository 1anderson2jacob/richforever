// A small but realistic data file used by TypeScript tests and (via gen:fixture) the Lua tests.
import { FORMAT_MINOR, FORMAT_VERSION, ITEM_FIELDS } from '../src/format';
import type { DataFile } from '../src/schema';

export const SAMPLE_GENERATED_AT = 1764470400; // 2025-11-30T02:40:00Z

export const sampleData: DataFile = {
  version: FORMAT_VERSION,
  minor: FORMAT_MINOR,
  generatedAt: SAMPLE_GENERATED_AT,
  region: 'us',
  historyDays: 9,
  itemFields: [...ITEM_FIELDS],
  houses: {
    'normal-alliance': {
      id: 111,
      ruleset: 'normal',
      faction: 'alliance',
      cut: 0.05,
      snapshotAt: SAMPLE_GENERATED_AT - 2400,
      items: {
        '2589': [28, 25, 532, 410, 0.62, -4, 0.11, 0.9], // Linen Cloth
        '12360': [61000, 58500, 14, 3.1, 0.41, 7.5, 0.18, 0.6], // Arcanite Bar
        '12359': [2400, 2200, 380, 95, 0.7, 1.2, 0.09, 0.85], // Thorium Bar
        '12363': [9800, 9500, 40, 12, 0.55, -2, 0.14, 0.7], // Arcane Crystal
        '19019:6654.1': [5000000, 4900000, 1, 0.05, 0.2, 0, 0.3, 0.2], // bonus-list variant key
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
        '2589': [35, 33, 120, 60, 0.5, 2, 0.2, 0.7],
        '12360': [72000, 70000, 6, 1.2, 0.35, 4, 0.22, 0.5],
      },
      hourly: {},
    },
  },
  static: {
    '2589': { vendorSell: 13, vendorBuy: 0, stackable: true },
    '12360': { vendorSell: 0, vendorBuy: 0, stackable: true },
    '12359': { vendorSell: 250, vendorBuy: 0, stackable: true },
    '12363': { vendorSell: 0, vendorBuy: 0, stackable: true },
  },
  recipes: {
    // Transmute: Arcanite — 1 Thorium Bar + 1 Arcane Crystal -> 1 Arcanite Bar
    '17187': [12360, 1, { '12359': 1, '12363': 1 }],
  },
};
