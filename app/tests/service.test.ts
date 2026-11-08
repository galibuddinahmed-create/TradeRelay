// The app's working part, against a temporary folder laid out like the terminals' folders

import { mkdirSync, mkdtempSync, readFileSync, existsSync, readdirSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { afterEach, beforeEach, describe, expect, it } from 'vitest';
import { Service } from '../src/main/service';
import { parseCommonIni } from '../src/main/terminals';
import { parseConfig } from '../src/shared/protocol';
import { defaultsOf } from '../src/shared/settings';
import type { Role } from '../src/shared/types';

let root: string;
let shared: string;
let appFolder: string;
let service: Service;
let bundled: string;
let running: string[];
const now = 1800000000;

function utf16(text: string): Buffer {
  return Buffer.concat([Buffer.from([0xff, 0xfe]), Buffer.from(text, 'utf16le')]);
}

function addTerminal(id: string, name: string, login: string, server: string): void {
  const dataPath = join(root, id);
  mkdirSync(join(dataPath, 'MQL5'), { recursive: true });
  mkdirSync(join(dataPath, 'config'), { recursive: true });
  writeFileSync(join(dataPath, 'origin.txt'), utf16(`C:\\Program Files\\${name}\r\n`));
  writeFileSync(join(dataPath, 'config', 'common.ini'), utf16(`[Common]\r\nLogin=${login}\r\nServer=${server}\r\n[Charts]\r\nLogin=999\r\n`));
}

function writeStatus(key: string, role: Role, fields: Record<string, string>): void {
  const merged = { role, version: '2.20', time: String(now), running: '1', followsApp: '1', rev: '0', status: 'Live', badge: 'Live', level: '0', ...fields };
  const lines = ['TRSTATUS|1', ...Object.entries(merged).map(([k, v]) => `${k}=${v}`), 'END', ''];
  writeFileSync(join(appFolder, `${key}.${role}.status`), lines.join('\n'));
}

function writeSettings(key: string, role: Role, values: Record<string, string>): void {
  const lines = ['TRSET|1|0', ...Object.entries({ ...defaultsOf(role), ...values }).map(([k, v]) => `${k}=${v}`), 'END|0', ''];
  writeFileSync(join(appFolder, `${key}.${role}.settings`), lines.join('\n'));
}

function readCfg(key: string, role: Role) {
  return parseConfig(readFileSync(join(appFolder, `${key}.${role}.cfg`), 'utf8'));
}

const A = '111_Alpha-Demo';
const B = '222_Beta-Real';
const C = '333_Gamma-Demo';

beforeEach(async () => {
  root = mkdtempSync(join(tmpdir(), 'traderelay-test-'));
  shared = join(root, 'Common', 'Files', 'TradeRelay');
  appFolder = join(shared, 'app');
  mkdirSync(appFolder, { recursive: true });

  bundled = join(root, 'bundled');
  mkdirSync(bundled);
  writeFileSync(join(bundled, 'TradeRelay Sender.ex5'), 'sender-binary');
  writeFileSync(join(bundled, 'TradeRelay Receiver.ex5'), 'receiver-binary');
  writeFileSync(join(bundled, 'TradeRelayCommon.mqh'), '#define TR_VERSION            "2.20"\n');

  addTerminal('AAA', 'Alpha MT5 Terminal', '111', 'Alpha-Demo');
  addTerminal('BBB', 'Beta MetaTrader 5', '222', 'Beta-Real');
  addTerminal('CCC', 'Gamma MT5 Terminal', '333', 'Gamma-Demo');
  mkdirSync(join(root, 'NOT_MT5'));   // an MT4 terminal, or similar: has no MQL5 folder

  running = [];
  service = new Service({
    terminalRoot: root,
    storePath: join(root, 'layout.json'),
    bundledFolder: bundled,
    programFiles: [],
    listRunningExes: async () => running,
    listRegisteredFolders: async () => [],
    sandbox: true,
    now: () => now,
  });
  await service.start();
});

afterEach(() => {
  rmSync(root, { recursive: true, force: true });
});

const account = (key: string) => service.getState().accounts.find((a) => a.key === key)!;

describe('finding terminals', () => {
  it('finds MT5 terminals and their accounts, without any EA running', () => {
    expect(service.getState().accounts.map((a) => a.key).sort()).toEqual([A, B, C]);
    expect(account(A).terminal?.name).toBe('Alpha MT5 Terminal');
    expect(account(A).broker).toBe('Alpha');
    expect(account(B).broker).toBe('Beta');
  });

  it('guesses the account type from the server name, and leaves the rest unknown until an EA says', async () => {
    expect(account(A).tradeMode).toBe('demo');
    expect(account(B).tradeMode).toBe('real');
    addTerminal('CCC', 'Gamma MT5 Terminal', '333', 'Gamma-Server4');
    await service.refresh(true);
    const unknown = account('333_Gamma-Server4');
    expect(unknown.tradeMode).toBe('');

    writeStatus('333_Gamma-Server4', 'receiver', { login: '333', server: 'Gamma-Server4', tradeMode: 'demo' });
    await service.refresh();
    expect(account('333_Gamma-Server4').tradeMode).toBe('demo');
  });

  it('only reads the [Common] section of common.ini', () => {
    expect(parseCommonIni('[Charts]\nLogin=9\n[Common]\nLogin=123\nServer=X-Demo\n')).toEqual({ login: '123', server: 'X-Demo' });
    expect(parseCommonIni('[Common]\nLogin=0\nServer=\n').login).toBe('');
  });

  it('sees which terminals are running', async () => {
    running = ['C:\\Program Files\\Beta MetaTrader 5\\terminal64.exe'];
    await service.refresh(true);
    expect(account(B).terminal?.running).toBe(true);
    expect(account(A).terminal?.running).toBe(false);
  });

  it('notes whether the EAs are installed, and whether they are this version', async () => {
    expect(account(A).terminal?.eaInstall).toBe('none');
    const folder = join(root, 'AAA', 'MQL5', 'Experts', 'TradeRelay');
    mkdirSync(folder, { recursive: true });
    writeFileSync(join(folder, 'TradeRelay Sender.ex5'), 'old');
    writeFileSync(join(folder, 'TradeRelay Receiver.ex5'), 'old');
    await service.refresh(true);
    expect(account(A).terminal?.eaInstall).toBe('outdated');
  });
});

describe('connecting', () => {
  it('writes settings for both accounts on one channel', async () => {
    const result = await service.connect({ senderKey: A, receiverKey: B, copyOpenTrades: false });
    expect(result).toEqual({ ok: true });
    const sender = readCfg(A, 'sender')!;
    const receiver = readCfg(B, 'receiver')!;
    expect(sender.values.Channel).toBe('acct-111');
    expect(receiver.values.Channel).toBe('acct-111');
    expect(service.getState().links).toEqual([{ senderKey: A, receiverKey: B, channel: 'acct-111' }]);
  });

  it('only writes to the app folder, never a channel file that receivers would read', async () => {
    writeFileSync(join(shared, 'main.txt'), 'untouched');
    await service.connect({ senderKey: A, receiverKey: B, copyOpenTrades: false });
    expect(readFileSync(join(shared, 'main.txt'), 'utf8')).toBe('untouched');
    expect(readdirSync(shared).sort()).toEqual(['app', 'main.txt']);
  });

  it('records that only new trades should be copied, unless asked for the open ones too', async () => {
    await service.connect({ senderKey: A, receiverKey: B, copyOpenTrades: false });
    expect(readCfg(B, 'receiver')?.linkedAt).toBe(now);
    await service.connect({ senderKey: A, receiverKey: C, copyOpenTrades: true });
    expect(readCfg(C, 'receiver')?.linkedAt).toBe(0);
  });

  it('feeds several receivers from one channel', async () => {
    await service.connect({ senderKey: A, receiverKey: B, copyOpenTrades: false });
    await service.connect({ senderKey: A, receiverKey: C, copyOpenTrades: false });
    expect(readCfg(B, 'receiver')?.values.Channel).toBe(readCfg(C, 'receiver')?.values.Channel);
    expect(service.getState().links).toHaveLength(2);
  });

  it('allows a chain, with the middle account a receiver and a sender', async () => {
    await service.connect({ senderKey: A, receiverKey: B, copyOpenTrades: false });
    await service.connect({ senderKey: B, receiverKey: C, copyOpenTrades: false });
    expect(readCfg(B, 'sender')?.values.Channel).toBe('acct-222');
    expect(readCfg(B, 'receiver')?.values.Channel).toBe('acct-111');
    expect(service.getState().links).toHaveLength(2);
  });

  it('refuses a loop and leaves the settings alone', async () => {
    await service.connect({ senderKey: A, receiverKey: B, copyOpenTrades: false });
    await service.connect({ senderKey: B, receiverKey: C, copyOpenTrades: false });
    const result = await service.connect({ senderKey: C, receiverKey: A, copyOpenTrades: false });
    expect(result.ok).toBe(false);
    expect(existsSync(join(appFolder, `${A}.receiver.cfg`))).toBe(false);
    expect(existsSync(join(appFolder, `${C}.sender.cfg`))).toBe(false);
  });

  it('moves a receiver to another sender, with one sender at a time', async () => {
    await service.connect({ senderKey: A, receiverKey: B, copyOpenTrades: false });
    await service.connect({ senderKey: C, receiverKey: B, copyOpenTrades: false });
    expect(service.getState().links).toEqual([{ senderKey: C, receiverKey: B, channel: 'acct-333' }]);
  });

  it('carries over what an EA is already doing from its chart inputs', async () => {
    writeStatus(A, 'sender', { login: '111', server: 'Alpha-Demo', channel: 'main' });
    writeSettings(A, 'sender', { Channel: 'main', RequireStopLoss: 'false' });
    writeStatus(B, 'receiver', { login: '222', server: 'Beta-Real', channel: 'main' });
    writeSettings(B, 'receiver', { Channel: 'main', LotSizing: '6', CashRiskPercent: '1.00000000' });
    await service.refresh();

    // A manual setup already shows as a connection
    expect(service.getState().links).toEqual([{ senderKey: A, receiverKey: B, channel: 'main' }]);
    expect(account(B).receiver.fromApp).toBe(false);
    expect(account(B).receiver.values.CashRiskPercent).toBe('1');

    // Editing it moves it to the app, keeping the rest as it was, including the channel
    // that its open copies' magic number comes from
    await service.saveSettings(B, 'receiver', { MaxLots: '2' });
    const saved = readCfg(B, 'receiver')!.values;
    expect(saved).toMatchObject({ Channel: 'main', LotSizing: '6', CashRiskPercent: '1', MaxLots: '2' });
    expect(service.getState().links).toHaveLength(1);
  });

  it('keeps a sender on its channel when it gets another receiver', async () => {
    writeStatus(A, 'sender', { login: '111', server: 'Alpha-Demo', channel: 'main' });
    writeSettings(A, 'sender', { Channel: 'main' });
    await service.refresh();
    await service.connect({ senderKey: A, receiverKey: C, copyOpenTrades: false });
    expect(readCfg(A, 'sender')?.values.Channel).toBe('main');
    expect(readCfg(C, 'receiver')?.values.Channel).toBe('main');
  });

  it('gives a sender its own channel if another sender is using the same one', async () => {
    writeStatus(A, 'sender', { login: '111', server: 'Alpha-Demo', channel: 'main' });
    writeSettings(A, 'sender', { Channel: 'main' });
    writeStatus(B, 'sender', { login: '222', server: 'Beta-Real', channel: 'main' });
    writeSettings(B, 'sender', { Channel: 'main' });
    await service.refresh();
    await service.connect({ senderKey: B, receiverKey: C, copyOpenTrades: false });
    expect(readCfg(B, 'sender')?.values.Channel).toBe('acct-222');
    expect(readCfg(C, 'receiver')?.values.Channel).toBe('acct-222');
  });

  it("won't change an EA that has UseAppSettings off", async () => {
    writeStatus(B, 'receiver', { login: '222', server: 'Beta-Real', followsApp: '0', channel: 'main' });
    await service.refresh();
    expect((await service.connect({ senderKey: A, receiverKey: B, copyOpenTrades: false })).ok).toBe(false);
    expect((await service.saveSettings(B, 'receiver', { MaxLots: '2' })).ok).toBe(false);
    expect(existsSync(join(appFolder, `${B}.receiver.cfg`))).toBe(false);
  });
});

describe('disconnecting', () => {
  it('blanks the receiver\u2019s channel and leaves the sender as it is', async () => {
    await service.connect({ senderKey: A, receiverKey: B, copyOpenTrades: false });
    const senderBefore = readCfg(A, 'sender');
    expect((await service.disconnect(B)).ok).toBe(true);
    expect(readCfg(B, 'receiver')?.values.Channel).toBe('');
    expect(readCfg(A, 'sender')).toEqual(senderBefore);
    expect(service.getState().links).toEqual([]);
  });

  it('reconnecting uses the same channel, so the old copies are taken back up', async () => {
    await service.connect({ senderKey: A, receiverKey: B, copyOpenTrades: false });
    const channel = readCfg(B, 'receiver')?.values.Channel;
    await service.disconnect(B);
    await service.connect({ senderKey: A, receiverKey: B, copyOpenTrades: false });
    expect(readCfg(B, 'receiver')?.values.Channel).toBe(channel);
  });
});

describe('settings', () => {
  it('raises the revision each time, which is how the EA notices', async () => {
    await service.saveSettings(A, 'sender', { WaitForSeconds: '5' });
    await service.saveSettings(A, 'sender', { WaitForSeconds: '6' });
    expect(readCfg(A, 'sender')).toMatchObject({ revision: 2 });
  });

  it('refuses a bad value and leaves the file alone', async () => {
    await service.saveSettings(B, 'receiver', { MaxLots: '2' });
    const result = await service.saveSettings(B, 'receiver', { MaxLots: 'lots' });
    expect(result.ok).toBe(false);
    expect(readCfg(B, 'receiver')?.values.MaxLots).toBe('2');
  });

  it('never lets the panel change the channel', async () => {
    await service.connect({ senderKey: A, receiverKey: B, copyOpenTrades: false });
    await service.saveSettings(B, 'receiver', { Channel: 'elsewhere', MaxLots: '2' });
    expect(readCfg(B, 'receiver')?.values.Channel).toBe('acct-111');
  });

  it('keeps the "only new trades" time when settings change', async () => {
    await service.connect({ senderKey: A, receiverKey: B, copyOpenTrades: false });
    await service.saveSettings(B, 'receiver', { MaxLots: '2' });
    expect(readCfg(B, 'receiver')?.linkedAt).toBe(now);
  });

  it('tracks whether the running EA has taken up the settings', async () => {
    await service.saveSettings(B, 'receiver', { MaxLots: '2' });
    expect(account(B).receiver.sync).toBe('waiting');

    writeStatus(B, 'receiver', { rev: '0', login: '222', server: 'Beta-Real' });
    await service.refresh();
    expect(account(B).receiver.sync).toBe('applying');

    writeStatus(B, 'receiver', { rev: '1', login: '222', server: 'Beta-Real' });
    await service.refresh();
    expect(account(B).receiver.sync).toBe('applied');

    writeStatus(B, 'receiver', { rev: '0', configError: 'unknown setting', login: '222', server: 'Beta-Real' });
    await service.refresh();
    expect(account(B).receiver.sync).toBe('error');
  });

  it('pauses by turning off new entries, leaving other settings be', async () => {
    await service.connect({ senderKey: A, receiverKey: B, copyOpenTrades: false });
    await service.setPaused([B], true);
    expect(readCfg(B, 'receiver')?.values).toMatchObject({ IgnoreNewEntrySignals: 'true', Channel: 'acct-111' });
    await service.setPaused([B], false);
    expect(readCfg(B, 'receiver')?.values.IgnoreNewEntrySignals).toBe('false');
    expect(readCfg(B, 'receiver')?.linkedAt).toBe(now);
  });
});

describe('EAs going offline', () => {
  it('treats an EA with an old status as not running', async () => {
    writeStatus(B, 'receiver', { time: String(now - 60), login: '222', server: 'Beta-Real' });
    await service.refresh();
    expect(account(B).receiver.online).toBe(false);
  });

  it('notes an EA that said it was removed', async () => {
    writeStatus(B, 'receiver', { running: '0', login: '222', server: 'Beta-Real' });
    await service.refresh();
    expect(account(B).receiver).toMatchObject({ online: false, stopped: true });
  });

  it('shows a managed account even if no terminal is logged in to it', async () => {
    await service.connect({ senderKey: A, receiverKey: B, copyOpenTrades: false });
    addTerminal('BBB', 'Beta MetaTrader 5', '999', 'Beta-Real');
    await service.refresh(true);
    expect(account(B).terminal).toBeUndefined();
    expect(service.getState().links).toHaveLength(1);
    expect(account('999_Beta-Real').terminal?.id).toBe('BBB');
  });

  it('hides an account with only old files, which nothing manages', async () => {
    writeStatus('555_Old-Demo', 'receiver', { time: String(now - 9999), login: '555', server: 'Old-Demo' });
    await service.refresh();
    expect(account('555_Old-Demo')).toBeUndefined();
  });
});

describe('installing the EAs', () => {
  it('copies them into the terminal, and it then shows as current', async () => {
    const result = await service.installEAs(['AAA']);
    expect(result).toEqual({ ok: true });
    expect(readFileSync(join(root, 'AAA', 'MQL5', 'Experts', 'TradeRelay', 'TradeRelay Sender.ex5'), 'utf8')).toBe('sender-binary');
    expect(account(A).terminal?.eaInstall).toBe('current');
    expect(account(B).terminal?.eaInstall).toBe('none');
  });
});

describe('cTrader accounts', () => {
  const T = '5001_cTrader-IC_Markets';
  const ctraderStatus = (fields: Record<string, string> = {}) => writeStatus(T, 'receiver', {
    platform: 'ctrader', version: '2.20', login: '5001', server: 'cTrader-IC Markets', company: 'IC Markets', tradeMode: 'demo', hedging: '1', channel: 'main', ...fields,
  });

  it('appear once the cBot runs, with no terminal, as receivers only', async () => {
    ctraderStatus();
    await service.refresh();
    const ctrader = account(T);
    expect(ctrader.platform).toBe('ctrader');
    expect(ctrader.broker).toBe('IC Markets');
    expect(ctrader.terminal).toBeUndefined();
    expect(ctrader.receiver.values).toHaveProperty('AlertEmailAddress', '');
    expect(account(A).platform).toBe('mt5');
    expect(account(A).receiver.values).not.toHaveProperty('AlertEmailAddress');
  });

  it('get the cTrader settings when connected, which an MT5 receiver never does', async () => {
    ctraderStatus();
    await service.refresh();
    expect(await service.connect({ senderKey: A, receiverKey: T, copyOpenTrades: false })).toEqual({ ok: true });
    expect(readCfg(T, 'receiver')?.values).toMatchObject({ Channel: readCfg(A, 'sender')?.values.Channel, AlertEmailAddress: '' });

    expect(await service.connect({ senderKey: A, receiverKey: B, copyOpenTrades: false })).toEqual({ ok: true });
    expect(readCfg(B, 'receiver')?.values).not.toHaveProperty('AlertEmailAddress');

    expect(await service.saveSettings(T, 'receiver', { AlertEmailAddress: 'me@example.com' })).toEqual({ ok: true });
    expect(readCfg(T, 'receiver')?.values.AlertEmailAddress).toBe('me@example.com');
  });

  it("can't send", async () => {
    ctraderStatus();
    await service.refresh();
    expect((await service.connect({ senderKey: T, receiverKey: A, copyOpenTrades: false })).error).toMatch(/only receive/);
  });

  it('stay a while after the cBot stops, then go unless the app manages them', async () => {
    ctraderStatus({ running: '0', time: String(now - 86400) });
    await service.refresh();
    expect(account(T)).toBeDefined();

    ctraderStatus({ running: '0', time: String(now - 40 * 86400) });
    await service.refresh();
    expect(account(T)).toBeUndefined();
  });

  it('have their cBot installed by opening it, which cTrader does', async () => {
    expect((await service.installCtraderBot()).error).toMatch(/no cTrader cBot/);

    writeFileSync(join(bundled, 'TradeRelay Receiver.algo'), 'algo');
    const opened: string[] = [];
    const real = new Service({
      terminalRoot: root, storePath: join(root, 'layout.json'), bundledFolder: bundled, programFiles: [],
      listRunningExes: async () => [], listRegisteredFolders: async () => [], sandbox: false, now: () => now,
      openPath: async (path) => { opened.push(path); return ''; },
    });
    await real.start();
    expect(real.getState().bundledCtraderBot).toBe(true);
    expect(await real.installCtraderBot()).toEqual({ ok: true });
    expect(opened).toEqual([join(bundled, 'TradeRelay Receiver.algo')]);
  });
});
describe('layout', () => {
  it('remembers positions and names', async () => {
    await service.setPosition(A, 10.4, 20.6);
    await service.setNickname(A, '  Main account ');
    expect(account(A).position).toEqual({ x: 10, y: 21 });
    expect(account(A).nickname).toBe('Main account');
    expect(JSON.parse(readFileSync(join(root, 'layout.json'), 'utf8')).nicknames[A]).toBe('Main account');
  });
});
