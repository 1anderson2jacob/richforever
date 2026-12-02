// Runs `fahp-sync run` every 15 minutes and at logon: Task Scheduler on Windows, a launchd
// agent on macOS.

import { execFileSync } from 'node:child_process';
import { existsSync, mkdirSync, rmSync, writeFileSync } from 'node:fs';
import { homedir } from 'node:os';
import { dirname, join, resolve } from 'node:path';
import { isSea } from 'node:sea';
import { configDir } from './config';

export const TASK_NAME = 'ForeverAHPlanner Sync';
export const LAUNCH_AGENT_LABEL = 'com.richforever.fahp-sync';
export const INTERVAL_SECONDS = 15 * 60;

/**
 * The command that runs this program: the executable alone when it is a single-executable app,
 * otherwise node plus the bundled script. A TypeScript entry (tsx) can't be scheduled.
 */
export function selfCommand(execPath: string, script: string | undefined, sea: boolean): string[] {
  if (sea) return [execPath];
  if (!script) throw new Error('cannot tell which script is running');
  if (/\.[cm]?ts$/.test(script)) {
    throw new Error('setup must run from the built sync: pnpm --filter @fahp/sync build, then node packages/sync/dist/fahp-sync.cjs setup');
  }
  return [execPath, resolve(script)];
}

export function currentCommand(): string[] {
  return selfCommand(process.execPath, process.argv[1], isSea());
}

const xml = (s: string) => s.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;');

export function launchAgentPlist(command: string[], errorLog: string): string {
  const args = [...command, 'run'].map((a) => `    <string>${xml(a)}</string>`).join('\n');
  return `<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>${LAUNCH_AGENT_LABEL}</string>
  <key>ProgramArguments</key>
  <array>
${args}
  </array>
  <key>StartInterval</key>
  <integer>${INTERVAL_SECONDS}</integer>
  <key>RunAtLoad</key>
  <true/>
  <key>StandardErrorPath</key>
  <string>${xml(errorLog)}</string>
</dict>
</plist>
`;
}

const launchAgentPath = () => join(homedir(), 'Library', 'LaunchAgents', `${LAUNCH_AGENT_LABEL}.plist`);
const guiDomain = () => `gui/${process.getuid!()}`;

function scheduleMac(command: string[]): string {
  const plist = launchAgentPath();
  mkdirSync(dirname(plist), { recursive: true });
  writeFileSync(plist, launchAgentPlist(command, join(configDir(), 'launchd-error.log')));
  // Replace a previously loaded agent; bootout fails harmlessly when none is loaded.
  try {
    execFileSync('launchctl', ['bootout', guiDomain(), plist], { stdio: 'ignore' });
  } catch {
    /* not loaded */
  }
  execFileSync('launchctl', ['bootstrap', guiDomain(), plist], { stdio: 'inherit' });
  return `launchd agent ${LAUNCH_AGENT_LABEL} (every 15 minutes and at login)`;
}

function quoteWin(a: string): string {
  return /[\s"]/.test(a) ? `"${a.replace(/"/g, '\\"')}"` : a;
}

function scheduleWindows(command: string[]): string {
  // conhost --headless keeps a console window from flashing every 15 minutes (Windows 10 1809+).
  const action = ['conhost.exe', '--headless', ...command, 'run'].map(quoteWin).join(' ');
  execFileSync('schtasks', ['/Create', '/F', '/TN', TASK_NAME, '/SC', 'MINUTE', '/MO', '15', '/TR', action], { stdio: 'inherit' });
  try {
    execFileSync('schtasks', ['/Create', '/F', '/TN', `${TASK_NAME} (logon)`, '/SC', 'ONLOGON', '/TR', action], { stdio: 'inherit' });
  } catch {
    console.log('Could not add the at-logon task (it needs an administrator prompt). The 15-minute task still keeps data fresh.');
  }
  return `Task Scheduler task "${TASK_NAME}" (every 15 minutes)`;
}

/** Register the schedule for this platform. Returns a description, or null when unsupported. */
export function schedule(command = currentCommand()): string | null {
  if (process.platform === 'win32') return scheduleWindows(command);
  if (process.platform === 'darwin') return scheduleMac(command);
  return null;
}

export function unschedule(): void {
  if (process.platform === 'win32') {
    for (const name of [TASK_NAME, `${TASK_NAME} (logon)`]) {
      try {
        execFileSync('schtasks', ['/Delete', '/F', '/TN', name], { stdio: 'ignore' });
      } catch {
        /* not registered */
      }
    }
  } else if (process.platform === 'darwin') {
    const plist = launchAgentPath();
    if (existsSync(plist)) {
      try {
        execFileSync('launchctl', ['bootout', guiDomain(), plist], { stdio: 'ignore' });
      } catch {
        /* not loaded */
      }
      rmSync(plist);
    }
  }
}
