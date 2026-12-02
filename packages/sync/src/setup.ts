// `fahp-sync setup`: find the WoW Forever folder, ask for the server URL and token, save the
// config, test one sync, and register the Task Scheduler tasks.

import { execFileSync } from 'node:child_process';
import { existsSync, readdirSync } from 'node:fs';
import { join } from 'node:path';
import { createInterface } from 'node:readline/promises';
import { readConfig, writeConfig, type SyncConfig } from './config';
import { syncOnce } from './sync';

export const ADDON_DIR = 'ForeverAHPlanner';
export const DATA_FILE = 'ForeverAHData.lua';
export const TASK_NAME = 'ForeverAHPlanner Sync';

/**
 * Candidate WoW Forever client folders. The flavor folder is assumed to be "_forever_" (open
 * question in docs/spec.md), so any "_*forever*_" folder next to "_retail_" is accepted.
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
  const roots = ['C:\\Program Files (x86)\\World of Warcraft', 'C:\\Program Files\\World of Warcraft'];
  for (const drive of 'CDEFG') {
    roots.push(`${drive}:\\World of Warcraft`, `${drive}:\\Games\\World of Warcraft`, `${drive}:\\Battle.net\\World of Warcraft`);
  }
  return roots;
}

export function targetFileFor(flavorFolder: string): string {
  return join(flavorFolder, 'Interface', 'AddOns', ADDON_DIR, 'Data', DATA_FILE);
}

function registerTasks(exePath: string): void {
  // conhost --headless keeps a console window from flashing every 15 minutes (Windows 10 1809+).
  const action = `conhost.exe --headless "${exePath}" run`;
  execFileSync('schtasks', ['/Create', '/F', '/TN', TASK_NAME, '/SC', 'MINUTE', '/MO', '15', '/TR', action], { stdio: 'inherit' });
  try {
    execFileSync('schtasks', ['/Create', '/F', '/TN', `${TASK_NAME} (logon)`, '/SC', 'ONLOGON', '/TR', action], { stdio: 'inherit' });
  } catch {
    console.log('Could not add the at-logon task (it needs an administrator prompt). The 15-minute task still keeps data fresh.');
  }
}

export async function setup(): Promise<void> {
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

    if (process.platform === 'win32') {
      registerTasks(process.execPath);
      console.log(`\nScheduled "${TASK_NAME}" every 15 minutes. Done.`);
    } else {
      console.log('\nNot on Windows: skipping Task Scheduler. Run "fahp-sync run" from cron instead.');
    }
  } finally {
    rl.close();
  }
}
