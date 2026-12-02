// Sync settings, stored per user: %APPDATA%\ForeverAHPlanner\sync.json on Windows,
// ~/Library/Application Support/ForeverAHPlanner/sync.json on macOS.

import { mkdirSync, readFileSync, renameSync, writeFileSync } from 'node:fs';
import { homedir } from 'node:os';
import { dirname, join } from 'node:path';

export interface SyncConfig {
  /** e.g. https://ah.example.com */
  serverUrl: string;
  token: string;
  /** Full path of ForeverAHData.lua inside the addon's Data folder. */
  targetFile: string;
  /** ETag of the file last written, for If-None-Match. */
  etag?: string;
  lastSyncAt?: string;
}

export function configDir(): string {
  if (process.env.FAHP_SYNC_DIR) return process.env.FAHP_SYNC_DIR;
  if (process.platform === 'win32') return join(process.env.APPDATA ?? join(homedir(), 'AppData', 'Roaming'), 'ForeverAHPlanner');
  if (process.platform === 'darwin') return join(homedir(), 'Library', 'Application Support', 'ForeverAHPlanner');
  return join(process.env.XDG_CONFIG_HOME ?? join(homedir(), '.config'), 'fahp-sync');
}

export const configPath = () => join(configDir(), 'sync.json');

export function readConfig(path = configPath()): SyncConfig | null {
  try {
    const c = JSON.parse(readFileSync(path, 'utf8')) as SyncConfig;
    if (!c.serverUrl || !c.token || !c.targetFile) return null;
    return c;
  } catch {
    return null;
  }
}

export function writeConfig(c: SyncConfig, path = configPath()): void {
  mkdirSync(dirname(path), { recursive: true });
  const tmp = `${path}.tmp`;
  writeFileSync(tmp, JSON.stringify(c, null, 2));
  renameSync(tmp, path);
}
