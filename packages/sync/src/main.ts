// fahp-sync [run|now|setup|status|uninstall]
// `run` (the scheduled task) does one sync and exits; it logs to sync.log next to the config.
// `now` does the same and says how old the data is; `now --show` (the Sync AH Data launcher)
// also shows that in an alert on macOS, or keeps the console open a moment on Windows.

import { appendFileSync, mkdirSync, statSync, truncateSync } from 'node:fs';
import { join } from 'node:path';
import { configDir, configPath, readConfig, writeConfig } from './config';
import { LAUNCHER_NAME, nowMessage, removeLauncher, showResult, type RunResult } from './launcher';
import { unschedule } from './schedule';
import { setup } from './setup';
import { dataGeneratedAt, syncOnce } from './sync';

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

async function run(): Promise<RunResult> {
  const cfg = readConfig();
  if (!cfg) {
    const error = `not configured (${configPath()} missing); run "fahp-sync setup"`;
    log(error);
    return { code: 2, status: 'failed', error };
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
    return { code: 0, status: r.status };
  } catch (e) {
    const error = (e as Error).message;
    log(`sync failed: ${error}`);
    return { code: 1, status: 'failed', error };
  }
}

async function now(show: boolean): Promise<number> {
  const r = await run();
  const cfg = readConfig();
  const { title, message } = nowMessage(r, cfg ? dataGeneratedAt(cfg.targetFile) : null);
  console.log(`${title}: ${message}`);
  if (show) {
    showResult(title, message);
    // A Windows shortcut opens a console that closes on exit: leave time to read it.
    if (process.platform === 'win32') await new Promise((res) => setTimeout(res, 8000));
  }
  return r.code;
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
      return (await run()).code;
    case 'now':
      return now(process.argv.includes('--show'));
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
      removeLauncher();
      console.log(`Schedule and ${LAUNCHER_NAME} removed. Settings remain in ${configDir()}; delete that folder to remove them.`);
      return 0;
    default:
      console.log('Usage: fahp-sync [run|now|setup|status|uninstall]');
      return 2;
  }
}

void main().then((code) => {
  process.exitCode = code;
});
