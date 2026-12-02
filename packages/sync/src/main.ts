// fahp-sync [run|setup|status|uninstall]
// `run` (the scheduled task) does one sync and exits; it logs to sync.log next to the config.

import { appendFileSync, mkdirSync, statSync, truncateSync } from 'node:fs';
import { join } from 'node:path';
import { configDir, configPath, readConfig, writeConfig } from './config';
import { unschedule } from './schedule';
import { setup } from './setup';
import { syncOnce } from './sync';

const LOG_MAX_BYTES = 1024 * 1024;

function log(msg: string): void {
  const line = `${new Date().toISOString()} ${msg}`;
  console.log(line);
  try {
    mkdirSync(configDir(), { recursive: true });
    const file = join(configDir(), 'sync.log');
    try {
      if (statSync(file).size > LOG_MAX_BYTES) truncateSync(file, 0);
    } catch {
      /* no log yet */
    }
    appendFileSync(file, line + '\n');
  } catch {
    /* logging must never fail a sync */
  }
}

async function run(): Promise<number> {
  const cfg = readConfig();
  if (!cfg) {
    log(`not configured (${configPath()} missing); run "fahp-sync setup"`);
    return 2;
  }
  try {
    const r = await syncOnce(cfg);
    cfg.lastSyncAt = new Date().toISOString();
    if (r.status === 'updated') {
      cfg.etag = r.etag ?? undefined;
      log(`updated ${cfg.targetFile} (${Math.round(r.bytes / 1024)} KB)`);
    } else {
      log('unchanged');
    }
    writeConfig(cfg);
    return 0;
  } catch (e) {
    log(`sync failed: ${(e as Error).message}`);
    return 1;
  }
}

function status(): number {
  const cfg = readConfig();
  if (!cfg) {
    console.log(`Not configured. Config would be at ${configPath()}`);
    return 2;
  }
  console.log(`Server:    ${cfg.serverUrl}\nTarget:    ${cfg.targetFile}\nLast sync: ${cfg.lastSyncAt ?? 'never'}\nConfig:    ${configPath()}`);
  return 0;
}

// No top-level await: the bundle is CommonJS (required by Node single-executable apps).
async function main(): Promise<number> {
  switch (process.argv[2] ?? 'run') {
    case 'run':
      return run();
    case 'setup':
      try {
        await setup();
        return 0;
      } catch (e) {
        console.error(`Setup failed: ${(e as Error).message}`);
        return 1;
      }
    case 'status':
      return status();
    case 'uninstall':
      unschedule();
      console.log(`Schedule removed. Settings remain in ${configDir()}; delete that folder to remove them.`);
      return 0;
    default:
      console.log('Usage: fahp-sync [run|setup|status|uninstall]');
      return 2;
  }
}

void main().then((code) => {
  process.exitCode = code;
});
