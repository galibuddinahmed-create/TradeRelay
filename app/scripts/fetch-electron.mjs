// Puts the Electron binary in place after npm install. Electron's own install step doesn't
// always run: npm 11 holds back dependencies' install scripts, and its unzip helper needs
// the Visual C++ runtime. This does the same job with what Windows already has, and checks
// the download against the checksums that come with the electron package.

import { spawnSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { existsSync, mkdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = join(dirname(fileURLToPath(import.meta.url)), '..');
const electronFolder = join(root, 'node_modules', 'electron');
const dist = join(electronFolder, 'dist');

if (existsSync(join(dist, 'electron.exe')) && existsSync(join(electronFolder, 'path.txt'))) process.exit(0);

const { version } = JSON.parse(readFileSync(join(electronFolder, 'package.json'), 'utf8'));
const checksums = JSON.parse(readFileSync(join(electronFolder, 'checksums.json'), 'utf8'));
const fileName = `electron-v${version}-win32-x64.zip`;
const expected = checksums[fileName];
if (!expected) throw new Error(`No checksum for ${fileName} in the electron package`);

const url = `https://github.com/electron/electron/releases/download/v${version}/${fileName}`;
console.log(`Downloading ${url}`);
const response = await fetch(url);
if (!response.ok) throw new Error(`Download failed: ${response.status} ${response.statusText}`);
const bytes = Buffer.from(await response.arrayBuffer());

const actual = createHash('sha256').update(bytes).digest('hex');
if (actual !== expected) throw new Error(`Checksum mismatch for ${fileName}: expected ${expected}, got ${actual}`);

const zip = join(tmpdir(), `${fileName}.${process.pid}`);
writeFileSync(zip, bytes);
try {
  rmSync(dist, { recursive: true, force: true });
  mkdirSync(dist, { recursive: true });
  const script = `Add-Type -AssemblyName System.IO.Compression.FileSystem; [IO.Compression.ZipFile]::ExtractToDirectory($env:TR_ZIP, $env:TR_DEST)`;
  const result = spawnSync('powershell.exe', ['-NoProfile', '-NonInteractive', '-Command', script], {
    stdio: 'inherit',
    env: { ...process.env, TR_ZIP: zip, TR_DEST: dist },
  });
  if (result.status !== 0) throw new Error('Extracting Electron failed');
} finally {
  rmSync(zip, { force: true });
}

writeFileSync(join(electronFolder, 'path.txt'), 'electron.exe');
console.log(`Electron ${version} is ready`);
