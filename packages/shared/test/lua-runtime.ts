// Finds a Lua 5.1-compatible interpreter for tests that execute generated Lua.
import { execFileSync, spawnSync } from 'node:child_process';

const CANDIDATES = ['lua5.1', 'luajit', 'lua51'];

export const LUA_BIN: string | null = (() => {
  for (const bin of [process.env.LUA_BIN, ...CANDIDATES]) {
    if (!bin) continue;
    const r = spawnSync(bin, ['-v'], { encoding: 'utf8' });
    if (r.status === 0) return bin;
  }
  return null;
})();

/** Run a Lua script given on stdin; returns stdout. Throws on a non-zero exit. */
export function runLua(source: string): string {
  if (!LUA_BIN) throw new Error('no Lua 5.1 interpreter found');
  return execFileSync(LUA_BIN, ['-'], { input: source, encoding: 'utf8', maxBuffer: 64 * 1024 * 1024 });
}
