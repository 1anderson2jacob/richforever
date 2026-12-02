// Maps Blizzard's numeric auction house ids to house keys ("normal-alliance").
//
// Every Forever ruleset lists the same 15 houses: 5 sets of Alliance / Horde / Blackwater. The
// n-th house of each faction (ordered by id) belong together ("area" n). Which ruleset each area
// is has only been reported by community tools, so the default order is configurable
// (AREA_RULESETS) and any single id can be pinned with HOUSE_MAP. Verify against in-game prices.

import { factionFromName, houseKey, parseHouseKey, type Faction, type HouseKey, type Ruleset } from '@fahp/shared';
import type { Logger } from '../log';

export interface HouseIndexEntry {
  id: number;
  name: string;
}

export interface House {
  id: number;
  name: string;
  faction: Faction;
  /** 1-based position of this house among its faction's houses ordered by id. */
  area: number;
  ruleset: Ruleset | null;
  key: HouseKey | null;
}

export interface MapHousesOptions {
  areaRulesets: Ruleset[];
  overrides: Record<number, HouseKey>;
  log?: Logger;
}

export function mapHouses(entries: HouseIndexEntry[], opts: MapHousesOptions): House[] {
  const byFaction = new Map<Faction, HouseIndexEntry[]>();
  for (const e of [...entries].sort((a, b) => a.id - b.id)) {
    const f = factionFromName(e.name);
    const list = byFaction.get(f) ?? [];
    list.push(e);
    byFaction.set(f, list);
  }

  const counts = [...byFaction.values()].map((l) => l.length);
  if (new Set(counts).size > 1 || byFaction.size !== 3) {
    opts.log?.warn('house index is not evenly split across Alliance/Horde/Blackwater; check HOUSE_MAP', {
      counts: Object.fromEntries([...byFaction].map(([f, l]) => [f, l.length])),
    });
  }

  const houses: House[] = [];
  for (const [faction, list] of byFaction) {
    list.forEach((e, i) => {
      const area = i + 1;
      const override = opts.overrides[e.id];
      let ruleset: Ruleset | null = opts.areaRulesets[i] ?? null;
      let f = faction;
      if (override) {
        const parsed = parseHouseKey(override)!;
        ruleset = parsed.ruleset;
        f = parsed.faction;
      }
      houses.push({ id: e.id, name: e.name, faction: f, area, ruleset, key: ruleset ? houseKey(ruleset, f) : null });
    });
  }

  // Two houses with one key would mix their data; refuse rather than guess.
  const seen = new Map<HouseKey, number>();
  for (const h of houses) {
    if (!h.key) continue;
    const other = seen.get(h.key);
    if (other !== undefined) throw new Error(`houses ${other} and ${h.id} both map to "${h.key}"; fix HOUSE_MAP or AREA_RULESETS`);
    seen.set(h.key, h.id);
  }
  return houses.sort((a, b) => a.id - b.id);
}
