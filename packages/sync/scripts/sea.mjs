// Turns dist/fahp-sync.cjs into dist/fahp-sync.exe with Node's single-executable applications.
// Run on Windows (CI uses windows-latest): it copies the running node.exe and injects the blob.
// https://nodejs.org/api/single-executable-applications.html
import { execFileSync } from 'node:child_process';
import { copyFileSync, writeFileSync } from 'node:fs';
import { createRequire } from 'node:module';

if (process.platform !== 'win32') {
  console.error('sea.mjs builds a Windows .exe and must run on Windows (see .github/workflows/release-sync.yml).');
  process.exit(1);
}

writeFileSync(
  'dist/sea-config.json',
  JSON.stringify({ main: 'dist/fahp-sync.cjs', output: 'dist/sea-prep.blob', disableExperimentalSEAWarning: true }),
);
execFileSync(process.execPath, ['--experimental-sea-config', 'dist/sea-config.json'], { stdio: 'inherit' });
copyFileSync(process.execPath, 'dist/fahp-sync.exe');

const require = createRequire(import.meta.url);
const postject = require.resolve('postject/dist/cli.js');
execFileSync(
  process.execPath,
  [postject, 'dist/fahp-sync.exe', 'NODE_SEA_BLOB', 'dist/sea-prep.blob', '--sentinel-fuse', 'NODE_SEA_FUSE_fce680ab2cc467b6e072b8b5df1996b2'],
  { stdio: 'inherit' },
);
console.log('built dist/fahp-sync.exe');
