// Writes the sample data file as Lua for the addon's pure-Lua tests:
//   pnpm gen:fixture
import { mkdirSync, writeFileSync } from 'node:fs';
import { dirname, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { sampleData } from '../fixtures/sample-data';
import { dataFileSchema } from '../src/schema';
import { writeDataFileLua } from '../src/lua';

const here = dirname(fileURLToPath(import.meta.url));
const out = resolve(here, '../../../addon/ForeverAHPlanner/tests/fixtures/ForeverAHData.lua');

dataFileSchema.parse(sampleData);
mkdirSync(dirname(out), { recursive: true });
// Small chunk size so the fixture exercises the chunked layout.
writeFileSync(out, writeDataFileLua(sampleData, { chunkSize: 2 }));
console.log(`wrote ${out}`);
