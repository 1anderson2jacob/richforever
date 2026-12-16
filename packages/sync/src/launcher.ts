// A clickable "Sync AH Data" that runs `fahp-sync now --show`, for when the data is stale at
// game start (the 15-minute schedule doesn't run while the computer sleeps and catches up only
// some minutes after wake). macOS: a tiny app in ~/Applications (Spotlight, Launchpad, Dock).
// Windows: Start menu and desktop shortcuts.

import { execFileSync } from 'node:child_process';
import { chmodSync, mkdirSync, rmSync, writeFileSync } from 'node:fs';
import { homedir } from 'node:os';
import { join } from 'node:path';

export const LAUNCHER_NAME = 'Sync AH Data';
export const LAUNCHER_ARGS = ['now', '--show'];
const APP_ID = 'com.richforever.fahp-sync.launcher';

const shQuote = (s: string) => `'${s.replace(/'/g, `'\\''`)}'`;
const xml = (s: string) => s.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;');

/** The app's executable: a shell script that runs the sync (no binary, so nothing to sign). */
export function macLauncherScript(command: string[]): string {
  return `#!/bin/sh\nexec ${[...command, ...LAUNCHER_ARGS].map(shQuote).join(' ')}\n`;
}

export function macLauncherPlist(): string {
  // LSUIElement: no Dock icon or menu bar while it runs; it only shows its result alert.
  return `<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key>
  <string>sync</string>
  <key>CFBundleIdentifier</key>
  <string>${APP_ID}</string>
  <key>CFBundleName</key>
  <string>${xml(LAUNCHER_NAME)}</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>1.0</string>
  <key>LSUIElement</key>
  <true/>
</dict>
</plist>
`;
}

const macAppPath = () => join(homedir(), 'Applications', `${LAUNCHER_NAME}.app`);

function installMac(command: string[]): string {
  const app = macAppPath();
  rmSync(app, { recursive: true, force: true });
  mkdirSync(join(app, 'Contents', 'MacOS'), { recursive: true });
  writeFileSync(join(app, 'Contents', 'Info.plist'), macLauncherPlist());
  const exe = join(app, 'Contents', 'MacOS', 'sync');
  writeFileSync(exe, macLauncherScript(command));
  chmodSync(exe, 0o755);
  return app;
}

const psQuote = (s: string) => `'${s.replace(/'/g, "''")}'`;
const winQuote = (a: string) => (/[\s"]/.test(a) ? `"${a.replace(/"/g, '\\"')}"` : a);

/** PowerShell that writes the Start menu and desktop shortcuts (the desktop may be in OneDrive). */
export function windowsShortcutScript(command: string[]): string {
  const [target, ...rest] = command;
  const args = [...rest, ...LAUNCHER_ARGS].map(winQuote).join(' ');
  return [
    '$ws = New-Object -ComObject WScript.Shell',
    `foreach ($dir in @([Environment]::GetFolderPath('Programs'), [Environment]::GetFolderPath('Desktop'))) {`,
    `  $s = $ws.CreateShortcut((Join-Path $dir ${psQuote(`${LAUNCHER_NAME}.lnk`)}))`,
    `  $s.TargetPath = ${psQuote(target!)}`,
    `  $s.Arguments = ${psQuote(args)}`,
    `  $s.Description = 'Download the newest Forever AH Planner data now'`,
    '  $s.Save()',
    '}',
  ].join('\n');
}

function powershell(script: string): void {
  execFileSync('powershell.exe', ['-NoProfile', '-NonInteractive', '-Command', script], { stdio: 'ignore' });
}

function installWindows(command: string[]): string {
  powershell(windowsShortcutScript(command));
  return 'the Start menu and desktop';
}

/** Create the launcher. Returns where it is, or null when this OS has none. */
export function installLauncher(command: string[]): string | null {
  if (process.platform === 'darwin') return installMac(command);
  if (process.platform === 'win32') return installWindows(command);
  return null;
}

export function removeLauncher(): void {
  if (process.platform === 'darwin') {
    rmSync(macAppPath(), { recursive: true, force: true });
  } else if (process.platform === 'win32') {
    const name = psQuote(`${LAUNCHER_NAME}.lnk`);
    try {
      powershell(
        `foreach ($dir in @([Environment]::GetFolderPath('Programs'), [Environment]::GetFolderPath('Desktop'))) { Remove-Item -ErrorAction SilentlyContinue (Join-Path $dir ${name}) }`,
      );
    } catch {
      /* nothing to remove */
    }
  }
}

/** Show the result of a launcher sync: an alert that closes itself on macOS. */
export function showResult(title: string, message: string): void {
  if (process.platform !== 'darwin') return;
  try {
    // Text goes in as arguments, so nothing needs AppleScript escaping.
    execFileSync(
      'osascript',
      ['-e', 'on run argv', '-e', 'display alert (item 1 of argv) message (item 2 of argv) giving up after 15', '-e', 'end run', title, message],
      { stdio: 'ignore' },
    );
  } catch {
    /* the console output and sync.log still have it */
  }
}

export type RunResult = { code: number; status: 'updated' | 'unchanged' | 'failed'; error?: string };

export function formatAge(ms: number): string {
  const min = Math.max(0, Math.round(ms / 60_000));
  if (min < 60) return `${min} min`;
  const h = Math.floor(min / 60);
  return min % 60 ? `${h} h ${min % 60} min` : `${h} h`;
}

/** The message `now` gives: what happened and how old the data in the AddOns folder is. */
export function nowMessage(r: RunResult, generatedAt: Date | null, now = new Date()): { title: string; message: string } {
  const age = generatedAt
    ? `from ${generatedAt.toLocaleTimeString([], { hour: 'numeric', minute: '2-digit' })} (${formatAge(now.getTime() - generatedAt.getTime())} old)`
    : null;
  if (r.status === 'failed') {
    return { title: 'Sync failed', message: `${r.error ?? 'Unknown error'}.${age ? ` The data you have is ${age}.` : ''}` };
  }
  if (r.status === 'updated') {
    return { title: 'AH data updated', message: `New data${age ? ` ${age}` : ''}. In game, click Reload data (or type /reload).` };
  }
  return { title: 'AH data already current', message: `You have the server's newest data${age ? `, ${age}` : ''}. Nothing to reload.` };
}
