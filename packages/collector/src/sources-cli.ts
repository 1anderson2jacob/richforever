// Recipe sources by hand: download the newest AKForeverRecipes version, review it against the
// accepted one the way the daily check does, and print the review. `--accept` stores it even when
// the review holds it back (after a look at why: e.g. upstream reorganised on purpose).
//   pnpm --filter @fahp/collector sources [--accept]                      (locally)
//   docker compose exec collector node dist/sources-cli.js [--accept]     (on the VM)
// It writes only with --accept; the running collector publishes the accepted version on its next
// poll.

import { loadDotEnv } from './config';
import { openDb } from './db/db';
import { acceptVersion, downloadVersion, latestCommit, loadSources, reviewVersion, sourcesStatus, SOURCES_REPO } from './static/recipe-sources';
import { publishedRecipes } from './static/recipes';

loadDotEnv();
const accept = process.argv.includes('--accept');
const repo = process.env.SOURCES_REPO || SOURCES_REPO;
const db = openDb(process.env.DB_PATH ?? './data/fahp.sqlite');
try {
  const status = sourcesStatus(db);
  console.log(`accepted: ${status.commit?.slice(0, 7) ?? 'none'}${status.held ? `; held back: ${status.held.commit.slice(0, 7)}` : ''}`);
  const commit = await latestCommit(globalThis.fetch, repo);
  console.log(`newest on ${repo}: ${commit.slice(0, 7)}`);
  const version = await downloadVersion(globalThis.fetch, commit, repo);
  const published = new Set(Object.keys(publishedRecipes(db)).map(Number));
  const review = reviewVersion(version, loadSources(db), published);
  console.log(JSON.stringify(review.summary));
  for (const n of review.notes) console.log(`note: ${n}`);
  for (const r of review.reasons) console.log(`HOLD: ${r}`);
  for (const i of version.invalid.slice(0, 20)) console.log(`invalid: ${i}`);
  console.log(review.ok ? 'review: passes' : 'review: held back');
  if (accept) {
    acceptVersion(db, version, Math.floor(Date.now() / 1000));
    console.log(`accepted ${commit.slice(0, 7)} (${version.entries.length} recipes); published on the next poll`);
  }
} finally {
  db.close();
}
