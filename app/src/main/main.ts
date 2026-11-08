import { BrowserWindow, Menu, app, ipcMain, shell } from 'electron';
import { promises as fs } from 'node:fs';
import { join } from 'node:path';
import type { ConnectRequest, Role, SettingValues } from '../shared/types';
import { Service } from './service';
import { listRegisteredInstallFolders, listRunningTerminalExes } from './terminals';

// TRADERELAY_SANDBOX points the app at a simulated set of terminals (tools/simulate-terminals.mjs)
// instead of the real ones, with its own layout file.
const sandboxRoot = process.env.TRADERELAY_SANDBOX;
const sandbox = !!sandboxRoot;
if (sandboxRoot) app.setPath('userData', join(sandboxRoot, 'app-data'));

const terminalRoot = sandboxRoot ?? join(app.getPath('appData'), 'MetaQuotes', 'Terminal');
const bundledFolder = app.isPackaged ? join(process.resourcesPath, 'TradeRelay') : join(app.getAppPath(), '..', 'EAs');

// In the sandbox, the simulator lists its "running" terminals in a file
async function listSandboxExes(): Promise<string[]> {
  const text = await fs.readFile(join(terminalRoot, 'running.txt'), 'utf8').catch(() => '');
  return text.split(/\r?\n/).filter(Boolean);
}

const service = new Service({
  terminalRoot,
  storePath: join(app.getPath('userData'), 'layout.json'),
  bundledFolder,
  programFiles: sandbox ? [] : [process.env.ProgramFiles, process.env['ProgramFiles(x86)']].filter((folder): folder is string => !!folder),
  listRunningExes: sandbox ? listSandboxExes : listRunningTerminalExes,
  listRegisteredFolders: sandbox ? async () => [] : listRegisteredInstallFolders,
  openPath: (path) => shell.openPath(path),
  sandbox,
});

let window: BrowserWindow | null = null;

function createWindow(): void {
  window = new BrowserWindow({
    width: 1360,
    height: 860,
    minWidth: 1000,
    minHeight: 640,
    backgroundColor: '#12151c',
    title: 'TradeRelay',
    icon: join(__dirname, '..', '..', 'resources', 'icon.png'),
    titleBarStyle: 'hidden',
    titleBarOverlay: { color: '#12151c', symbolColor: '#aeb6c2', height: 48 },
    show: false,
    webPreferences: {
      preload: join(__dirname, 'preload.js'),
      contextIsolation: true,
      nodeIntegration: false,
      sandbox: true,
    },
  });

  window.once('ready-to-show', () => window?.show());
  window.on('closed', () => {
    window = null;
  });

  // The window only ever shows the app itself
  window.webContents.setWindowOpenHandler(({ url }) => {
    if (url.startsWith('https://')) void shell.openExternal(url);
    return { action: 'deny' };
  });
  window.webContents.on('will-navigate', (event) => event.preventDefault());

  if (process.env.TRADERELAY_DEV_URL) void window.loadURL(process.env.TRADERELAY_DEV_URL);
  else void window.loadFile(join(__dirname, '..', 'renderer', 'index.html'));
}

function registerHandlers(): void {
  // After a change, the window hears about it straight away rather than at the next poll,
  // so that it never shows the old values once the change has been made
  const change = <A extends unknown[], R>(action: (...args: A) => Promise<R>) => async (_event: unknown, ...args: A): Promise<R> => {
    const result = await action(...args);
    window?.webContents.send('state', service.getState());
    return result;
  };

  ipcMain.handle('getState', () => service.getState());
  ipcMain.handle('connect', change((request: ConnectRequest) => service.connect(request)));
  ipcMain.handle('disconnect', change((receiverKey: string) => service.disconnect(receiverKey)));
  ipcMain.handle('saveSettings', change((key: string, role: Role, values: SettingValues) => service.saveSettings(key, role, values)));
  ipcMain.handle('setPaused', change((keys: string[], paused: boolean) => service.setPaused(keys, paused)));
  ipcMain.handle('setPosition', (_event, key: string, x: number, y: number) => service.setPosition(key, x, y));
  ipcMain.handle('clearPositions', change(() => service.clearPositions()));
  ipcMain.handle('setNickname', change((key: string, nickname: string) => service.setNickname(key, nickname)));
  ipcMain.handle('installEAs', change((terminalIds: string[]) => service.installEAs(terminalIds)));
  ipcMain.handle('installCtraderBot', () => service.installCtraderBot());
  ipcMain.handle('openTerminal', (_event, terminalId: string) => service.openTerminal(terminalId));
}

async function pollForever(): Promise<void> {
  try {
    const state = await service.refresh();
    window?.webContents.send('state', state);
  } catch (error) {
    console.error(error);
  }
  setTimeout(() => void pollForever(), 1000);
}

if (!app.requestSingleInstanceLock()) {
  app.quit();
} else {
  app.on('second-instance', () => {
    if (window?.isMinimized()) window.restore();
    window?.focus();
  });

  app.whenReady().then(async () => {
    Menu.setApplicationMenu(null);
    registerHandlers();
    await service.start();
    createWindow();
    void pollForever();
  });

  app.on('window-all-closed', () => app.quit());
}
