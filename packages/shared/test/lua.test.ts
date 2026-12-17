import { describe, expect, it } from 'vitest';
import { sampleData } from '../fixtures/sample-data';
import { dataFileSchema } from '../src/schema';
import { luaKey, luaString, luaValue, writeDataFileLua } from '../src/lua';
import { ITEM_FIELDS } from '../src/format';
import type { DataFile } from '../src/schema';
import { LUA_BIN, runLua } from './lua-runtime';

describe('luaValue', () => {
  it('writes scalars', () => {
    expect(luaValue(true)).toBe('true');
    expect(luaValue(-4)).toBe('-4');
    expect(luaValue(0.62)).toBe('0.62');
    expect(luaValue(-0)).toBe('0');
    expect(luaValue(null)).toBe('nil');
  });

  it('rejects non-finite numbers and array holes', () => {
    expect(() => luaValue(Number.NaN)).toThrow();
    expect(() => luaValue(Infinity)).toThrow();
    expect(() => luaValue([1, null, 3])).toThrow(/hole/);
  });

  it('escapes strings', () => {
    expect(luaString('a"b\\c\n')).toBe('"a\\"b\\\\c\\n"');
    expect(luaString('\u0001' + '2')).toBe('"\\0012"');
  });

  it('uses bare keys only for safe identifiers', () => {
    expect(luaKey('mv')).toBe('mv');
    expect(luaKey('end')).toBe('["end"]');
    expect(luaKey('2589')).toBe('["2589"]');
    expect(luaKey('normal-alliance')).toBe('["normal-alliance"]');
  });

  it('drops nil fields from objects', () => {
    expect(luaValue({ a: 1, b: null, c: [1, 2] })).toBe('{a=1,c={1,2}}');
  });
});

describe('writeDataFileLua', () => {
  it('produces a file that passes its own schema first', () => {
    expect(() => dataFileSchema.parse(sampleData)).not.toThrow();
  });

  it.skipIf(!LUA_BIN)('loads in Lua 5.1 and round-trips values', () => {
    const src = writeDataFileLua(sampleData, { chunkSize: 2 });
    const out = runLua(
      src +
        `
local d = FAHP_Data
local h = d.houses["normal-alliance"]
print(d.version, d.region, #d.itemFields, d.itemFields[5])
print(h.id, h.faction, h.cut, h.items["2589"][1], h.items["2589"][5], h.items["19019:6654.1"][1])
print(h.hourly["2589"][1], d.static["2589"].vendorSell, tostring(d.static["2589"].stackable))
print(d.recipes["17187"][1], d.recipes["17187"][3]["12363"], d.recipes["17187"][7], #d.recipeFields, d.recipes["3931"][2])
print(d.recipes["17187"][10][1][2], #d.recipes["3931"][10])
local n = 0 for _ in pairs(h.items) do n = n + 1 end print(n)
print(d.recipeItems["12958"][1], d.recipeItems["12958"][2])
`,
    );
    expect(out.trim().split('\n')).toEqual([
      `1\tus\t${ITEM_FIELDS.length}\tsellThru`,
      '111\talliance\t0.05\t28\t0.62\t5000000',
      '19\t13\ttrue',
      '12360\t1\t169200\t10\t2.5',
      '13503\t0',
      '14',
      '17187\t275',
    ]);
  });

  it.skipIf(!LUA_BIN)('stays under the per-function constant limit for large files', () => {
    // 60k items with all-distinct numbers would overflow a single function's constant table.
    const items: DataFile['houses'][string]['items'] = {};
    for (let i = 1; i <= 60000; i++) items[String(i)] = [i * 7 + 1, i * 7 + 2, i * 7 + 3, i + 0.5, 0.5, i % 97, 0.1, 0.9, i * 7 + 4, i * 7 + 5, i * 7 + 6];
    const big: DataFile = {
      ...sampleData,
      houses: { 'pvp-horde': { ...sampleData.houses['normal-alliance']!, ruleset: 'pvp', faction: 'horde', items, hourly: {} } },
    };
    const out = runLua(writeDataFileLua(big) + `\nlocal n=0 for _ in pairs(FAHP_Data.houses["pvp-horde"].items) do n=n+1 end print(n)`);
    expect(out.trim()).toBe('60000');
  });
});
