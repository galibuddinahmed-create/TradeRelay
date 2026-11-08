// Puts the app's installer at the top of the project folder, where it's easy to find
import { copyFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = join(dirname(fileURLToPath(import.meta.url)), '..');
const target = join(root, '..', 'TradeRelay-Setup.exe');

try {
  copyFileSync(join(root, 'release', 'TradeRelay-Setup.exe'), target);
  console.log(`Copied the installer to ${target}`);
} catch (error) {
  console.error(error.code === 'EBUSY' || error.code === 'EPERM' ? `${target} is in use. Close it, then run this again.` : error.message);
  process.exit(1);
}
