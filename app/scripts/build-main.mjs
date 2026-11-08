// Bundles the Electron main process and preload script
import { build, context } from 'esbuild';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = join(dirname(fileURLToPath(import.meta.url)), '..');

const options = {
  entryPoints: [join(root, 'src/main/main.ts'), join(root, 'src/main/preload.ts')],
  outdir: join(root, 'build/main'),
  bundle: true,
  platform: 'node',
  format: 'cjs',
  target: 'node20',
  external: ['electron'],
  sourcemap: true,
  logLevel: 'warning',
};

export async function buildMain() {
  await build(options);
}

export async function watchMain() {
  const ctx = await context(options);
  await ctx.watch();
}

if (process.argv[1] === fileURLToPath(import.meta.url)) await buildMain();
