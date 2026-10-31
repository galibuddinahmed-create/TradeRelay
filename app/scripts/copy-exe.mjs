// Puts the built app at the top of the project folder as TradeRelay.exe, where it's easy to find
import { copyFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = join(dirname(fileURLToPath(import.meta.url)), '..');
const target = join(root, '..', 'TradeRelay.exe');

try {
  copyFileSync(join(root, 'release', 'TradeRelay.exe'), target);
  console.log(`Copied the app to ${target}`);
} catch (error) {
  console.error(error.code === 'EBUSY' || error.code === 'EPERM' ? `Close TradeRelay first, then run this again: ${target} is in use.` : error.message);
  process.exit(1);
}
