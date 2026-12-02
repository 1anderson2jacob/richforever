import { execFileSync } from 'node:child_process';
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { describe, expect, it } from 'vitest';
import { INTERVAL_SECONDS, LAUNCH_AGENT_LABEL, launchAgentPlist, selfCommand } from '../src/schedule';

describe('selfCommand', () => {
  it('runs a single-executable app directly', () => {
    expect(selfCommand('C:\\fahp-sync.exe', 'C:\\fahp-sync.exe', true)).toEqual(['C:\\fahp-sync.exe']);
  });

  it('runs node with the bundled script otherwise', () => {
    expect(selfCommand('/usr/local/bin/node', 'packages/sync/dist/fahp-sync.cjs', false)).toEqual([
      '/usr/local/bin/node',
      resolve('packages/sync/dist/fahp-sync.cjs'),
    ]);
  });

  it('refuses to schedule a TypeScript entry point', () => {
    expect(() => selfCommand('/usr/local/bin/node', 'src/main.ts', false)).toThrow(/build/);
  });
});

describe('launchd plist', () => {
  const plist = launchAgentPlist(['/opt/node & co/bin/node', '/Users/me/fahp-sync.cjs'], '/Users/me/Library/Application Support/x/err.log');

  it('runs the sync every 15 minutes and at login, with XML escaping', () => {
    expect(plist).toContain(`<string>${LAUNCH_AGENT_LABEL}</string>`);
    expect(plist).toContain(`<integer>${INTERVAL_SECONDS}</integer>`);
    expect(plist).toContain('<string>/opt/node &amp; co/bin/node</string>');
    expect(plist).toMatch(/fahp-sync\.cjs<\/string>\n\s+<string>run<\/string>/);
    expect(plist).toContain('<key>RunAtLoad</key>\n  <true/>');
  });

  it.skipIf(process.platform !== 'darwin')('is a valid property list', () => {
    const dir = mkdtempSync(join(tmpdir(), 'fahp-plist-'));
    try {
      const file = join(dir, 'agent.plist');
      writeFileSync(file, plist);
      expect(execFileSync('plutil', ['-lint', file], { encoding: 'utf8' })).toMatch(/OK/);
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }
  });
});
