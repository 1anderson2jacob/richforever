// Bundles the sync into one CommonJS file, the input Node's single-executable apps require.
import { build } from 'esbuild';

await build({
  entryPoints: ['src/main.ts'],
  outfile: 'dist/fahp-sync.cjs',
  bundle: true,
  platform: 'node',
  target: 'node22',
  format: 'cjs',
  logLevel: 'info',
});
