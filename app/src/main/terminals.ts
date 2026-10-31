// Finds the MT5 terminals on this PC, the same way as install.ps1, and reads which
// account each was last using. Nothing here changes anything.

import { execFile } from 'node:child_process';
import { createHash } from 'node:crypto';
import { promises as fs } from 'node:fs';
import { basename, join } from 'node:path';
import type { EaInstallState, Terminal } from '../shared/types';

const EA_SUBFOLDER = join('Experts', 'TradeRelay');
const EA_FILES = ['TradeRelay Sender.ex5', 'TradeRelay Receiver.ex5'];

async function exists(path: string): Promise<boolean> {
  try {
    await fs.access(path);
    return true;
  } catch {
    return false;
  }
}

// Terminals write these files in UTF-16
async function readTerminalText(path: string): Promise<string | null> {
  try {
    const bytes = await fs.readFile(path);
    const utf16 = bytes[0] === 0xff && bytes[1] === 0xfe;
    return utf16 ? bytes.toString('utf16le').replace(/^﻿/, '') : bytes.toString('utf8');
  } catch {
    return null;
  }
}

export function parseCommonIni(text: string): { login: string; server: string } {
  let section = '';
  let login = '';
  let server = '';
  for (const raw of text.split(/\r?\n/)) {
    const line = raw.trim();
    const header = line.match(/^\[(.+)\]$/);
    if (header) {
      section = header[1];
      continue;
    }
    if (section !== 'Common') continue;
    if (line.startsWith('Login=')) login = line.slice(6).trim();
    if (line.startsWith('Server=')) server = line.slice(7).trim();
  }
  return { login: /^[1-9]\d*$/.test(login) ? login : '', server };
}

async function hashFile(path: string): Promise<string | null> {
  try {
    return createHash('sha1').update(await fs.readFile(path)).digest('hex');
  } catch {
    return null;
  }
}

// Hashes of the EAs this app ships with, by file name
export async function hashBundledEAs(bundledFolder: string): Promise<Record<string, string> | null> {
  const hashes: Record<string, string> = {};
  for (const file of EA_FILES) {
    const hash = await hashFile(join(bundledFolder, file));
    if (!hash) return null;
    hashes[file] = hash;
  }
  return hashes;
}

async function eaInstallState(mql5Path: string, bundled: Record<string, string> | null): Promise<EaInstallState> {
  const folder = join(mql5Path, EA_SUBFOLDER);
  const hashes = await Promise.all(EA_FILES.map((file) => hashFile(join(folder, file))));
  if (hashes.every((hash) => hash === null)) return 'none';
  if (!bundled) return 'unknown';
  return EA_FILES.every((file, i) => hashes[i] === bundled[file]) ? 'current' : 'outdated';
}

async function readTerminal(id: string, dataPath: string, installPath: string, portable: boolean, bundled: Record<string, string> | null): Promise<Terminal> {
  const mql5Path = join(dataPath, 'MQL5');
  const ini = await readTerminalText(join(dataPath, 'config', 'common.ini'));
  const account = ini ? parseCommonIni(ini) : { login: '', server: '' };
  return {
    id,
    name: installPath ? basename(installPath) : id,
    dataPath,
    installPath,
    mql5Path,
    portable,
    running: false,
    eaInstall: await eaInstallState(mql5Path, bundled),
    login: account.login,
    server: account.server,
  };
}

// Install folders found other than through a data folder: those in Program Files, those
// the installer registered and those running now. A portable terminal keeps its data there.
export async function scanTerminals(root: string, extraInstallFolders: string[], programFiles: string[], bundled: Record<string, string> | null): Promise<Terminal[]> {
  const terminals: Terminal[] = [];
  const normalInstalls = new Set<string>();

  let entries: string[] = [];
  try {
    entries = await fs.readdir(root);
  } catch {
    // No terminals have run on this PC
  }

  for (const name of entries) {
    const dataPath = join(root, name);
    if (!(await exists(join(dataPath, 'MQL5')))) continue;
    const origin = await readTerminalText(join(dataPath, 'origin.txt'));
    const installPath = origin ? origin.split(/\r?\n/)[0].trim().replace(/\\+$/, '') : '';
    if (installPath) normalInstalls.add(installPath.toLowerCase());
    terminals.push(await readTerminal(name, dataPath, installPath, false, bundled));
  }

  const candidates = new Set(extraInstallFolders);
  for (const folder of programFiles) {
    let children: string[] = [];
    try {
      children = await fs.readdir(folder);
    } catch {
      continue;
    }
    for (const child of children) {
      if (await exists(join(folder, child, 'terminal64.exe'))) candidates.add(join(folder, child));
    }
  }

  for (const installPath of candidates) {
    if (normalInstalls.has(installPath.toLowerCase())) continue;
    const isPortable = (await exists(join(installPath, 'MQL5'))) && (await exists(join(installPath, 'logs')));
    if (isPortable) terminals.push(await readTerminal(installPath, installPath, installPath, true, bundled));
  }

  return terminals.sort((a, b) => a.name.localeCompare(b.name));
}

function powershell(command: string): Promise<string> {
  return new Promise((resolve) => {
    execFile('powershell.exe', ['-NoProfile', '-NonInteractive', '-Command', command], { windowsHide: true, timeout: 15000 }, (error, stdout) => {
      resolve(error ? '' : stdout);
    });
  });
}

function pathLines(text: string): string[] {
  return text.split(/\r?\n/).map((line) => line.trim()).filter(Boolean);
}

export async function listRunningTerminalExes(): Promise<string[]> {
  return pathLines(await powershell(`Get-CimInstance Win32_Process -Filter "name='terminal64.exe'" | ForEach-Object { $_.ExecutablePath }`));
}

// Install folders of the MT5 terminals in the registry's uninstall entries
export async function listRegisteredInstallFolders(): Promise<string[]> {
  const keys = [
    'HKLM:\\SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\Uninstall\\*',
    'HKLM:\\SOFTWARE\\WOW6432Node\\Microsoft\\Windows\\CurrentVersion\\Uninstall\\*',
    'HKCU:\\SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\Uninstall\\*',
  ].map((key) => `'${key}'`).join(',');
  const script = `foreach ($key in @(${keys})) { Get-ItemProperty $key -ErrorAction SilentlyContinue | ForEach-Object { $l = $_.InstallLocation; if ($l -and (Test-Path (Join-Path $l 'terminal64.exe'))) { $l.TrimEnd('\\') } } }`;
  return pathLines(await powershell(script));
}
