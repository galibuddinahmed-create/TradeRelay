// Draws the app's icon, the same picture as the logo in its top bar, into resources/icon.ico
// and resources/icon.png. Run it only if the picture changes: npm run icon

const { app, BrowserWindow, nativeImage } = require('electron');
const { mkdirSync, writeFileSync } = require('node:fs');
const { join } = require('node:path');

const resources = join(__dirname, '..', 'resources');
const SIZES = [16, 24, 32, 48, 64, 128, 256];

const svg = `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 256 256" width="256" height="256">
  <defs><linearGradient id="line" x1="60" y1="128" x2="196" y2="128" gradientUnits="userSpaceOnUse">
    <stop offset="0" stop-color="#4895ef"/><stop offset="1" stop-color="#20c997"/></linearGradient></defs>
  <rect x="8" y="8" width="240" height="240" rx="52" fill="#181c24"/>
  <path d="M72 128c44 0 44-56 112-56M72 128c44 0 44 56 112 56" fill="none" stroke="url(#line)" stroke-width="16" stroke-linecap="round"/>
  <circle cx="64" cy="128" r="28" fill="#4895ef"/>
  <circle cx="192" cy="72" r="24" fill="#20c997"/>
  <circle cx="192" cy="184" r="24" fill="#20c997"/>
</svg>`;

// An .ico file can hold PNGs directly
function buildIco(images) {
  const header = Buffer.alloc(6);
  header.writeUInt16LE(1, 2);
  header.writeUInt16LE(images.length, 4);

  let offset = 6 + 16 * images.length;
  const entries = images.map(({ size, png }) => {
    const entry = Buffer.alloc(16);
    entry.writeUInt8(size === 256 ? 0 : size, 0);
    entry.writeUInt8(size === 256 ? 0 : size, 1);
    entry.writeUInt16LE(1, 4);
    entry.writeUInt16LE(32, 6);
    entry.writeUInt32LE(png.length, 8);
    entry.writeUInt32LE(offset, 12);
    offset += png.length;
    return entry;
  });
  return Buffer.concat([header, ...entries, ...images.map((image) => image.png)]);
}

setTimeout(() => {
  console.error('Gave up waiting for the icon to draw');
  app.exit(1);
}, 20000);

app.disableHardwareAcceleration();
app.whenReady().then(() => {
  const window = new BrowserWindow({ width: 256, height: 256, show: false, frame: false, transparent: true, webPreferences: { offscreen: true } });

  // The first frames are blank, so wait for the page and ask for another
  let loaded = false;
  window.webContents.on('did-finish-load', () => {
    setTimeout(() => {
      loaded = true;
      window.webContents.invalidate();
    }, 400);
  });

  window.webContents.on('paint', (_event, _dirty, image) => {
    const size = image.getSize();
    if (!loaded || size.width < 256) return;

    const png = image.toPNG();
    const images = SIZES.map((target) => ({
      size: target,
      png: nativeImage.createFromBuffer(png).resize({ width: target, height: target, quality: 'best' }).toPNG(),
    }));
    mkdirSync(resources, { recursive: true });
    writeFileSync(join(resources, 'icon.png'), images[images.length - 1].png);
    writeFileSync(join(resources, 'icon.ico'), buildIco(images));
    console.log(`Wrote ${join(resources, 'icon.ico')}`);
    app.exit(0);
  });
  window.loadURL(`data:text/html,<!doctype html><html><body style="margin:0;background:transparent;overflow:hidden">${encodeURIComponent(svg)}</body></html>`);
});
