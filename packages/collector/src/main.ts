// Collector entry point: poll every POLL_MINUTES, serve the published files, back up nightly.

import { BlizzardClient } from './blizzard/client';
import { Collector } from './collector';
import { loadConfig, loadDotEnv } from './config';
import { openDb } from './db/db';
import { createLogger } from './log';
import { isPublished } from './publish/build';
import { createAppServer } from './server';

loadDotEnv();
const config = loadConfig();
const log = createLogger(config.LOG_LEVEL);
// Opening applies pending schema migrations; on the VM's slow disk one can take a long while
// (migration 4 rebuilds the history tables), so say so before and after.
log.info('opening database (a pending migration can take a while)', { path: config.DB_PATH });
const opened = Date.now();
const db = openDb(config.DB_PATH);
log.info('database ready', { ms: Date.now() - opened });
const client = new BlizzardClient({
  region: config.REGION,
  clientId: config.BLIZZARD_CLIENT_ID,
  clientSecret: config.BLIZZARD_CLIENT_SECRET,
  log,
});
const collector = new Collector({ db, client, config, log });

const server = createAppServer({
  outputDir: config.OUTPUT_DIR,
  syncToken: config.SYNC_TOKEN,
  status: () => collector.status,
  log,
  // Snapshots are hourly; three missed hours means something is wrong.
  staleAfterSeconds: 3 * 3600,
  published: (key) => isPublished(key, config.PUBLISH_HOUSES),
});
server.listen(config.PORT, config.HOST, () => log.info('listening', { host: config.HOST, port: config.PORT }));

let timer: NodeJS.Timeout | null = null;
let stopping = false;

async function loop(): Promise<void> {
  const started = Date.now();
  try {
    const r = await collector.pollOnce();
    log.info('poll done', { ...r, ms: Date.now() - started });
  } catch (e) {
    log.error('poll failed', { err: e as Error });
  }
  if (!stopping) timer = setTimeout(loop, config.POLL_MINUTES * 60_000);
}

function shutdown(signal: string) {
  if (stopping) return;
  stopping = true;
  log.info('shutting down', { signal });
  if (timer) clearTimeout(timer);
  server.close(() => {
    db.close();
    process.exit(0);
  });
  setTimeout(() => process.exit(1), 10_000).unref();
}
process.on('SIGTERM', () => shutdown('SIGTERM'));
process.on('SIGINT', () => shutdown('SIGINT'));

void loop();
