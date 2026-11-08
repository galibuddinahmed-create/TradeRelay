// The files the app and the EAs share. The EA's side is in TradeRelayCommon.mqh, and the
// cTrader cBot's in cTrader\Core.

import type { CopyTrade, EaStatus, Platform, Role, SenderTrade, SettingValues } from './types';

export const APP_PROTOCOL = 1;

// Longest gap between an EA's status updates before the app treats it as not running
export const ONLINE_SECONDS = 6;

// <login>_<server>, as in AppAccountKey() in the EAs
export function accountKey(login: string, server: string): string {
  return `${login}_${server.replace(/[^A-Za-z0-9_-]/g, '_')}`;
}

// The cTrader cBot names its account's server cTrader-<broker>, so the key says which platform it is
export function platformOfKey(key: string): Platform {
  return /^[^_]+_cTrader-/.test(key) ? 'ctrader' : 'mt5';
}

export function appFileName(key: string, role: Role, kind: 'cfg' | 'status' | 'settings'): string {
  return `${key}.${role}.${kind}`;
}

export function parseAppFileName(fileName: string): { key: string; role: Role; kind: string } | null {
  const match = fileName.match(/^(.+)\.(sender|receiver)\.(cfg|status|settings)$/);
  return match ? { key: match[1], role: match[2] as Role, kind: match[3] } : null;
}

export interface ConfigFile {
  revision: number;
  linkedAt: number;
  values: SettingValues;
}

export function formatConfig(config: ConfigFile): string {
  const lines = [`TRCFG|${APP_PROTOCOL}|${config.revision}`];
  for (const [name, value] of Object.entries(config.values)) {
    lines.push(`${name}=${value.replace(/[\r\n]+/g, ' ')}`);
  }
  if (config.linkedAt > 0) lines.push(`@LinkedAt=${config.linkedAt}`);
  lines.push(`END|${config.revision}`, '');
  return lines.join('\n');
}

// The .cfg and .settings files. Null if the file is incomplete.
export function parseConfig(text: string, header = 'TRCFG'): ConfigFile | null {
  const values: SettingValues = {};
  let headerRevision = -1;
  let endRevision = -2;
  let linkedAt = 0;

  for (const raw of text.split('\n')) {
    const line = raw.trimEnd();
    if (!line) continue;
    if (line.startsWith(`${header}|`)) {
      const fields = line.split('|');
      if (Number(fields[1]) === APP_PROTOCOL) headerRevision = Number(fields[2]);
      continue;
    }
    if (line.startsWith('END|')) {
      endRevision = Number(line.slice(4));
      continue;
    }
    const eq = line.indexOf('=');
    if (eq <= 0) continue;
    const name = line.slice(0, eq);
    const value = line.slice(eq + 1);
    if (name === '@LinkedAt') linkedAt = Number(value) || 0;
    else if (!name.startsWith('@')) values[name] = value;
  }

  if (headerRevision < 0 || headerRevision !== endRevision) return null;
  return { revision: headerRevision, linkedAt, values };
}

function parseCopyTrade(fields: string[]): CopyTrade {
  return {
    ticket: fields[0],
    senderId: fields[1],
    symbol: fields[2],
    type: Number(fields[3]),
    volume: Number(fields[4]),
    price: Number(fields[5]),
    sl: Number(fields[6]),
    tp: Number(fields[7]),
    profit: Number(fields[8]),
  };
}

// Null if the file is incomplete
export function parseStatus(text: string): EaStatus | null {
  const lines = text.split('\n').map((line) => line.trimEnd());
  if (!lines[0]?.startsWith('TRSTATUS|') || !lines.includes('END')) return null;

  const fields: Record<string, string> = {};
  const copyTrades: CopyTrade[] = [];
  for (const line of lines.slice(1)) {
    const eq = line.indexOf('=');
    if (eq <= 0) continue;
    const name = line.slice(0, eq);
    const value = line.slice(eq + 1);
    if (name === 'copy') copyTrades.push(parseCopyTrade(value.split('|')));
    else fields[name] = value;
  }

  const text_ = (name: string) => fields[name] ?? '';
  const number = (name: string) => Number(fields[name]) || 0;
  const flag = (name: string) => fields[name] === '1';
  const role = text_('role');
  if (role !== 'sender' && role !== 'receiver') return null;

  const tradeMode = text_('tradeMode');
  return {
    role,
    platform: text_('platform') === 'ctrader' ? 'ctrader' : 'mt5',
    version: text_('version'),
    time: number('time'),
    running: flag('running'),
    followsApp: flag('followsApp'),
    revision: number('rev'),
    configError: text_('configError'),
    status: text_('status'),
    badge: text_('badge'),
    level: number('level'),
    login: text_('login'),
    server: text_('server'),
    company: text_('company'),
    name: text_('name'),
    tradeMode: tradeMode === 'demo' || tradeMode === 'contest' || tradeMode === 'real' ? tradeMode : '',
    hedging: flag('hedging'),
    connected: flag('connected'),
    algoAllowed: flag('algoAllowed'),
    currency: text_('currency'),
    balance: number('balance'),
    equity: number('equity'),
    dataPath: text_('dataPath'),
    channel: text_('channel'),
    published: number('published'),
    heldWaiting: number('heldWaiting'),
    heldExisting: number('heldExisting'),
    writeFailures: number('writeFailures'),
    warning: text_('warning'),
    magic: text_('magic'),
    senderLogin: text_('senderLogin'),
    senderTime: number('senderTime'),
    senderItems: number('senderItems'),
    copies: number('copies'),
    openPnl: number('openPnl'),
    closedToday: number('closedToday'),
    halted: flag('halted'),
    lastAction: text_('lastAction'),
    copyTrades,
  };
}

// The trades in a sender's snapshot. Empty if the snapshot is incomplete.
export function parseSnapshotTrades(text: string): SenderTrade[] {
  const trades: SenderTrade[] = [];
  let headerSequence = '';
  let endSequence = '-';

  for (const raw of text.split('\n')) {
    const fields = raw.trimEnd().split('|');
    if (fields[0] === 'HDR' && fields.length >= 11) {
      headerSequence = fields[3];
    } else if (fields[0] === 'END' && fields.length >= 2) {
      endSequence = fields[1];
    } else if (fields[0] === 'ITEM' && fields.length >= 12) {
      trades.push({
        id: fields[1],
        symbol: fields[2],
        type: Number(fields[3]),
        volume: Number(fields[4]),
        price: Number(fields[6]),
        sl: Number(fields[7]),
        tp: Number(fields[8]),
        signalAge: Number(fields[9]),
      });
    }
  }
  return headerSequence === endSequence ? trades : [];
}

// Channels in a sender's setting, which may list several
export function parseChannels(channel: string): string[] {
  return channel.split(/[,;]/).map((part) => part.trim()).filter(Boolean);
}

export function isValidChannel(channel: string): boolean {
  return /^[A-Za-z0-9_-]{1,32}$/.test(channel);
}

// A channel name for a sender which doesn't have one
export function defaultChannel(login: string): string {
  return `acct-${login}`.slice(0, 32);
}
