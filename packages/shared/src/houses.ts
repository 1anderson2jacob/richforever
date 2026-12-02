// House identity shared by every part. A "house key" such as "normal-alliance" is what the
// addon and config use; Blizzard's numeric house ids stay inside the collector.

export const FACTIONS = ['alliance', 'horde', 'blackwater'] as const;
export type Faction = (typeof FACTIONS)[number];

export const RULESETS = ['pvp', 'normal', 'hardcore', 'rp', 'rp-pvp'] as const;
export type Ruleset = (typeof RULESETS)[number];

export type HouseKey = `${Ruleset}-${Faction}`;

export function houseKey(ruleset: Ruleset, faction: Faction): HouseKey {
  return `${ruleset}-${faction}`;
}

const HOUSE_KEY_RE = new RegExp(`^(${RULESETS.join('|')})-(${FACTIONS.join('|')})$`);

export function parseHouseKey(key: string): { ruleset: Ruleset; faction: Faction } | null {
  const m = HOUSE_KEY_RE.exec(key);
  if (!m) return null;
  return { ruleset: m[1] as Ruleset, faction: m[2] as Faction };
}

export function isHouseKey(key: string): key is HouseKey {
  return parseHouseKey(key) !== null;
}

/** Faction from a house's display name, e.g. "Alliance Auction House". Neutral = Blackwater. */
export function factionFromName(name: string): Faction {
  if (/alliance/i.test(name)) return 'alliance';
  if (/horde/i.test(name)) return 'horde';
  return 'blackwater';
}

/**
 * AH cut on a sale. Community-reported, not yet confirmed in game (open question in docs/spec.md).
 * The collector writes the value per house into the data file so the addon never hard-codes it.
 */
export const DEFAULT_AH_CUT: Record<Faction, number> = {
  alliance: 0.05,
  horde: 0.05,
  blackwater: 0.15,
};
