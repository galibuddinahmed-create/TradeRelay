import react from '@vitejs/plugin-react';
import { defineConfig, type Plugin } from 'vite';

// The built app loads only its own files. Not in dev, where Vite injects inline scripts.
function contentSecurityPolicy(): Plugin {
  const policy = "default-src 'self'; style-src 'self' 'unsafe-inline'; img-src 'self' data:; font-src 'self'";
  return {
    name: 'content-security-policy',
    apply: 'build',
    transformIndexHtml: (html) => html.replace('<title>', `<meta http-equiv="Content-Security-Policy" content="${policy}" />\n    <title>`),
  };
}

export default defineConfig({
  root: 'src/renderer',
  base: './',
  plugins: [react(), contentSecurityPolicy()],
  build: {
    outDir: '../../build/renderer',
    emptyOutDir: true,
  },
  server: { port: 5183, strictPort: true },
  test: {
    root: '.',
    include: ['tests/**/*.test.ts'],
  },
} as never);
