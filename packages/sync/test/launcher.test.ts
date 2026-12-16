import { execFileSync } from 'node:child_process';
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { describe, expect, it } from 'vitest';
import { formatAge, macLauncherPlist, macLauncherScript, nowMessage, windowsShortcutScript } from '../src/launcher';
import { dataGeneratedAt } from '../src/sync';

describe('Sync AH Data launcher', () => {
  it('macOS: the app script runs the sync now, shell-quoted', () => {
    expect(macLauncherScript(['/opt/homebrew/bin/node', "/Users/me/it's/fahp-sync.cjs"])).toBe(
      `#!/bin/sh\nexec '/opt/homebrew/bin/node' '/Users/me/it'\\''s/fahp-sync.cjs' 'now' '--show'\n`,
    );
  });

  it.skipIf(process.platform !== 'darwin')('macOS: the app script and Info.plist are valid', () => {
    const dir = mkdtempSync(join(tmpdir(), 'fahp-launcher-'));
    try {
      const plist = join(dir, 'Info.plist');
      writeFileSync(plist, macLauncherPlist());
      expect(execFileSync('plutil', ['-lint', plist], { encoding: 'utf8' })).toMatch(/OK/);
      const sh = join(dir, 'sync');
      writeFileSync(sh, macLauncherScript(['/bin/echo', "a 'b'"]));
      expect(execFileSync('/bin/sh', [sh], { encoding: 'utf8' })).toBe("a 'b' now --show\n");
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }
  });

  it('Windows: shortcuts target the exe with "now --show", PowerShell-quoted', () => {
    const ps = windowsShortcutScript(["C:\\Users\\O'Neil\\fahp-sync.exe"]);
    expect(ps).toContain("$s.TargetPath = 'C:\\Users\\O''Neil\\fahp-sync.exe'");
    expect(ps).toContain("$s.Arguments = 'now --show'");
    expect(ps).toContain("GetFolderPath('Programs')");
    expect(ps).toContain("GetFolderPath('Desktop')");
  });

  it('Windows: node plus script puts the script in the arguments', () => {
    expect(windowsShortcutScript(['C:\\node\\node.exe', 'C:\\My Sync\\fahp-sync.cjs'])).toContain(
      `$s.Arguments = '"C:\\My Sync\\fahp-sync.cjs" now --show'`,
    );
  });
});

describe('now message', () => {
  const now = new Date('2026-12-16T00:30:00Z');
  const gen = new Date('2026-12-15T18:36:00Z');

  it('formats ages', () => {
    expect(formatAge(12 * 60_000)).toBe('12 min');
    expect(formatAge(5 * 3600_000 + 54 * 60_000)).toBe('5 h 54 min');
    expect(formatAge(2 * 3600_000)).toBe('2 h');
  });

  it('says to reload after an update, and not when unchanged', () => {
    expect(nowMessage({ code: 0, status: 'updated' }, gen, now).message).toMatch(/5 h 54 min old\)\. In game, click Reload data/);
    const same = nowMessage({ code: 0, status: 'unchanged' }, gen, now);
    expect(same.title).toBe('AH data already current');
    expect(same.message).toMatch(/Nothing to reload/);
  });

  it('reports a failure with the age of the data on disk', () => {
    const m = nowMessage({ code: 1, status: 'failed', error: 'server returned HTTP 500' }, gen, now);
    expect(m.title).toBe('Sync failed');
    expect(m.message).toMatch(/^server returned HTTP 500\. The data you have is from .* \(5 h 54 min old\)\.$/);
  });

  it('copes without a data file', () => {
    expect(nowMessage({ code: 0, status: 'updated' }, null, now).message).toBe('New data. In game, click Reload data (or type /reload).');
  });
});

describe('dataGeneratedAt', () => {
  it('reads the Generated header line', () => {
    const dir = mkdtempSync(join(tmpdir(), 'fahp-gen-'));
    try {
      const f = join(dir, 'ForeverAHData.lua');
      writeFileSync(f, '-- ForeverAHData.lua: generated\n-- Generated 2026-12-15T18:36:02.000Z\nFAHP_Data = {}\n');
      expect(dataGeneratedAt(f)?.toISOString()).toBe('2026-12-15T18:36:02.000Z');
      writeFileSync(f, 'FAHP_Data = {}\n');
      expect(dataGeneratedAt(f)).toBeNull();
      expect(dataGeneratedAt(join(dir, 'missing.lua'))).toBeNull();
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }
  });
});
