// Snapshots the Forever client tables (DB2) the collector needs for recipes into
// src/static/wowf-recipes.json, from wago.tools (product `wowf`), pinned to one build so the
// collector never depends on wago.tools at runtime. Re-run after a game patch with a new BUILD:
//   pnpm --filter @fahp/collector snapshot:wago
//
// Per profession recipe (SkillLineAbility.ID, which equals the Blizzard API recipe id):
//   [spellId, skillLine, yellow, gray, cooldownSeconds, cooldownCategory]

import { writeFileSync } from 'node:fs';
import { dirname, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const BUILD = '1.60.1.71139'; // Forever, 25 Nov 2026
const SKILL_LINES = [129, 164, 165, 171, 182, 185, 186, 197, 202, 333, 356, 393]; // the 12 professions

const out = resolve(dirname(fileURLToPath(import.meta.url)), '../src/static/wowf-recipes.json');

/** Minimal CSV parser (quoted fields with "" escapes), returning rows as name -> value. */
function parseCsv(text: string): Record<string, string>[] {
  const rows: string[][] = [];
  let row: string[] = [];
  let field = '';
  let quoted = false;
  for (let i = 0; i < text.length; i++) {
    const ch = text[i]!;
    if (quoted) {
      if (ch === '"' && text[i + 1] === '"') {
        field += '"';
        i++;
      } else if (ch === '"') quoted = false;
      else field += ch;
    } else if (ch === '"') quoted = true;
    else if (ch === ',') {
      row.push(field);
      field = '';
    } else if (ch === '\n' || ch === '\r') {
      if (ch === '\r' && text[i + 1] === '\n') i++;
      row.push(field);
      if (row.length > 1 || row[0] !== '') rows.push(row);
      row = [];
      field = '';
    } else field += ch;
  }
  if (field !== '' || row.length) rows.push([...row, field]);
  const [header, ...body] = rows;
  if (!header) return [];
  return body.map((r) => Object.fromEntries(header.map((h, i) => [h, r[i] ?? ''])));
}

async function table(name: string, columns: string[]): Promise<Record<string, string>[]> {
  const res = await fetch(`https://wago.tools/db2/${name}/csv?build=${BUILD}`);
  if (!res.ok) throw new Error(`${name}: HTTP ${res.status}`);
  const rows = parseCsv(await res.text());
  const missing = columns.filter((c) => !(c in (rows[0] ?? {})));
  if (missing.length) throw new Error(`${name}: missing columns ${missing.join(', ')}`);
  return rows;
}

const int = (s: string | undefined) => Number.parseInt(s ?? '0', 10) || 0;

const abilities = await table('SkillLineAbility', ['ID', 'SkillLine', 'Spell', 'TrivialSkillLineRankLow', 'TrivialSkillLineRankHigh']);
const categories = await table('SpellCategories', ['SpellID', 'Category', 'DifficultyID']);
const cooldowns = await table('SpellCooldowns', ['SpellID', 'CategoryRecoveryTime', 'RecoveryTime', 'DifficultyID']);

const categoryOf = new Map<number, number>();
for (const r of categories) if (int(r.DifficultyID) === 0) categoryOf.set(int(r.SpellID), int(r.Category));
const cooldownOf = new Map<number, number>();
for (const r of cooldowns) {
  if (int(r.DifficultyID) !== 0) continue;
  const ms = Math.max(int(r.CategoryRecoveryTime), int(r.RecoveryTime));
  if (ms > 0) cooldownOf.set(int(r.SpellID), Math.round(ms / 1000));
}

const wanted = new Set(SKILL_LINES);
const recipes: Record<string, [number, number, number, number, number, number]> = {};
for (const r of abilities.sort((a, b) => int(a.ID) - int(b.ID))) {
  const skillLine = int(r.SkillLine);
  if (!wanted.has(skillLine)) continue;
  const spell = int(r.Spell);
  const cooldown = cooldownOf.get(spell) ?? 0;
  recipes[r.ID!] = [
    spell,
    skillLine,
    int(r.TrivialSkillLineRankLow),
    int(r.TrivialSkillLineRankHigh),
    cooldown,
    cooldown > 0 ? (categoryOf.get(spell) ?? 0) : 0,
  ];
}

writeFileSync(out, JSON.stringify({ build: BUILD, source: 'wago.tools db2 (product wowf)', recipes }, null, 0) + '\n');
console.log(`wrote ${Object.keys(recipes).length} recipes to ${out}`);
