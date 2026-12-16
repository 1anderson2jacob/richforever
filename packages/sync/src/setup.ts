// `fahp-sync setup`: find the WoW Forever folder, ask for the server URL and token, save the
// config, test one sync, schedule it (Task Scheduler on Windows, launchd on macOS), and add the
// Sync AH Data launcher for syncing by hand.

import { existsSync, readdirSync } from 'node:fs';
import { homedir } from 'node:os';
import { join } from 'node:path';
import { createInterface } from 'node:readline/promises';
import { readConfig, writeConfig, type SyncConfig } from './config';
import { installLauncher, LAUNCHER_NAME } from './launcher';
import { currentCommand, schedule } from './schedule';
import { syncOnce } from './sync';

export const ADDON_DIR = 'ForeverAHPlanner';
export const DATA_FILE = 'ForeverAHData.lua';

/**
 * Candidate WoW Forever client folders. The flavor folder is "_forever_" (seen on macOS); any
 * "_*forever*_" folder under a WoW root is accepted in case Windows differs.
 */
export function findForeverFolders(roots = defaultRoots()): string[] {
  const found: string[] = [];
  for (const root of roots) {
    let entries: string[];
    try {
      entries = readdirSync(root);
    } catch {
      continue;
    }
    for (const e of entries) if (/^_.*forever.*_$/i.test(e)) found.push(join(root, e));
  }
  return [...new Set(found)];
}

function defaultRoots(): string[] {
  if (process.platform === 'darwin') {
    return ['/Applications/World of Warcraft', join(homedir(), 'Applications', 'World of Warcraft'), '/Applications/Games/World of Warcraft'];
  }
  const roots = ['C:\\Program Files (x86)\\World of Warcraft', 'C:\\Program Files\\World of Warcraft'];
  for (const drive of 'CDEFG') {
    roots.push(`${drive}:\\World of Warcraft`, `${drive}:\\Games\\World of Warcraft`, `${drive}:\\Battle.net\\World of Warcraft`);
  }
  return roots;
}

export function targetFileFor(flavorFolder: string): string {
  return join(flavorFolder, 'Interface', 'AddOns', ADDON_DIR, 'Data', DATA_FILE);
}

export async function setup(): Promise<void> {
  // Fail before asking anything if this copy can't be scheduled (e.g. running under tsx).
  const command = currentCommand();
  const rl = createInterface({ input: process.stdin, output: process.stdout });
  const prev = readConfig();
  try {
    console.log('Forever AH Planner sync setup\n');

    const folders = findForeverFolders();
    let flavor: string;
    if (folders.length === 1) {
      flavor = folders[0]!;
      const ok = (await rl.question(`Found WoW Forever at ${flavor}. Use it? [Y/n] `)).trim().toLowerCase();
      if (ok === 'n') flavor = (await rl.question('Path to the WoW Forever folder (the one containing Interface): ')).trim();
    } else {
      if (folders.length > 1) folders.forEach((f, i) => console.log(`  ${i + 1}. ${f}`));
      const a = (await rl.question(folders.length > 1 ? 'Pick a number, or paste a path: ' : 'WoW Forever folder not found. Paste its path (the folder containing Interface): ')).trim();
      flavor = folders[Number(a) - 1] ?? a.replace(/^"|"$/g, '');
    }
    const target = targetFileFor(flavor);
    if (!existsSync(join(flavor, 'Interface', 'AddOns', ADDON_DIR))) {
      console.log(`\nNote: the addon is not installed yet (no ${join('Interface', 'AddOns', ADDON_DIR)}). Install it, then data will appear on next login.`);
    }

    const serverUrl = (await rl.question(`Server URL${prev ? ` [${prev.serverUrl}]` : ''}: `)).trim() || prev?.serverUrl || '';
    const token = (await rl.question(`Sync token${prev ? ' [keep current]' : ''}: `)).trim() || prev?.token || '';
    if (!/^https?:\/\//.test(serverUrl) || !token) throw new Error('A server URL (https://...) and a token are required.');

    const cfg: SyncConfig = { serverUrl, token, targetFile: target };
    const r = await syncOnce(cfg);
    if (r.status === 'updated') cfg.etag = r.etag ?? undefined;
    cfg.lastSyncAt = new Date().toISOString();
    writeConfig(cfg);
    console.log(`\nTest sync OK (${r.status === 'updated' ? `${Math.round(r.bytes / 1024)} KB written` : 'already current'}).`);

    const scheduled = schedule(command);
    console.log(scheduled ? `\nScheduled: ${scheduled}.` : '\nNo scheduler for this OS: run "fahp-sync run" from cron instead.');
    try {
      const where = installLauncher(command);
      if (where) console.log(`To sync right away (say, the computer just woke up): open "${LAUNCHER_NAME}", in ${where}.`);
    } catch (e) {
      console.log(`Could not create the ${LAUNCHER_NAME} launcher (${(e as Error).message}); "fahp-sync now" does the same.`);
    }
    console.log('Done.');
  } finally {
    rl.close();
  }
}
