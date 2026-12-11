// Bundles the collector into dist/main.js. better-sqlite3 stays external (native addon) and is
// installed next to the bundle in the Docker image.
import { build } from 'esbuild';

await build({
  entryPoints: ['src/main.ts', 'src/probe.ts', 'src/sources-cli.ts'],
  outdir: 'dist',
  bundle: true,
  platform: 'node',
  target: 'node22',
  format: 'esm',
  sourcemap: true,
  external: ['better-sqlite3'],
  // Lets bundled CommonJS dependencies (stream-json) call require() inside an ESM bundle.
  banner: { js: "import { createRequire as __cr } from 'node:module'; const require = __cr(import.meta.url);" },
  logLevel: 'info',
});
