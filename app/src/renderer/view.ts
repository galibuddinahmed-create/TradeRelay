// How the state of an account is put into words and colours

import { lotSizingSummary } from '../shared/settings';
import type { Account, EaStatus, Link, Role } from '../shared/types';

export type Level = 'ok' | 'warn' | 'error' | 'idle';

export function levelOfStatus(status: EaStatus): Level {
  if (status.level === 0) return 'ok';
  if (status.level === 1) return 'warn';
  if (status.level === 2) return 'error';
  return 'idle';
}

export function isSender(account: Account, links: Link[]): boolean {
  return account.sender.online || links.some((link) => link.senderKey === account.key);
}

export function isReceiver(account: Account, links: Link[]): boolean {
  return account.receiver.online || links.some((link) => link.receiverKey === account.key);
}

export function rolesInUse(account: Account, links: Link[]): Role[] {
  const roles: Role[] = [];
  if (isSender(account, links)) roles.push('sender');
  if (isReceiver(account, links)) roles.push('receiver');
  return roles;
}

export function eaName(role: Role): string {
  return role === 'sender' ? 'TradeRelay Sender' : 'TradeRelay Receiver';
}

// What runs the account's role: an EA in MT5, or a cBot in cTrader
export function agentName(account: Account): string {
  return account.platform === 'ctrader' ? 'cBot' : 'EA';
}

// The second line under an account's name
export function accountPlace(account: Account): string {
  return account.platform === 'ctrader' ? 'cTrader' : account.server;
}

export function displayName(account: Account): string {
  return account.nickname || account.broker;
}

export interface RoleSummary {
  level: Level;
  badge: string;
  detail: string;
}

// What this role is doing, or what stops it from running
export function roleSummary(account: Account, role: Role): RoleSummary {
  const state = account[role];
  if (state.online && state.status) {
    if (state.sync === 'error') return { level: 'error', badge: 'Blocked', detail: state.status.status };
    if (role === 'receiver' && state.values.IgnoreNewEntrySignals === 'true' && state.status.level === 0) {
      return { level: 'warn', badge: 'Paused', detail: 'New trades are paused. Existing copies are still managed.' };
    }
    return { level: levelOfStatus(state.status), badge: state.status.badge, detail: state.status.status };
  }

  if (account.platform === 'ctrader') return { level: 'warn', badge: 'cBot not running', detail: "TradeRelay Receiver isn't running in cTrader for this account." };
  if (!account.terminal) return { level: 'error', badge: 'No terminal', detail: "No terminal on this PC is logged in to this account." };
  if (!account.terminal.running) return { level: 'warn', badge: 'Terminal closed', detail: `${account.terminal.name} isn't running.` };
  return { level: 'warn', badge: 'EA not attached', detail: `${eaName(role)} isn't on a chart in ${account.terminal.name}.` };
}

// The worst first, for the single badge on an account
const LEVEL_ORDER: Level[] = ['error', 'warn', 'ok', 'idle'];

export function accountSummary(account: Account, links: Link[]): RoleSummary | null {
  const summaries = rolesInUse(account, links).map((role) => roleSummary(account, role));
  if (!summaries.length) return null;
  return [...summaries].sort((a, b) => LEVEL_ORDER.indexOf(a.level) - LEVEL_ORDER.indexOf(b.level))[0];
}

export type LinkState = 'live' | 'paused' | 'waiting' | 'error' | 'offline';

export function linkState(receiver: Account): LinkState {
  const state = receiver.receiver;
  if (!state.online || !state.status) return 'offline';
  if (state.sync === 'error' || state.status.level === 2) return 'error';
  if (state.status.level === 1) return 'waiting';
  if (state.values.IgnoreNewEntrySignals === 'true') return 'paused';
  return state.status.level === 0 ? 'live' : 'waiting';
}

export function linkLabel(receiver: Account): string {
  return lotSizingSummary(receiver.receiver.values);
}

// How many trades a sender has that a receiver connecting now could copy
export function copyableTrades(sender: Account): number {
  return sender.sender.trades.filter((trade) => trade.signalAge >= 0).length;
}

export function formatMoney(value: number, digits = 2): string {
  return value.toLocaleString('en-US', { minimumFractionDigits: digits, maximumFractionDigits: digits });
}

export function formatSigned(value: number): string {
  return (value > 0 ? '+' : '') + formatMoney(value);
}

export function pnlClass(value: number): string {
  if (value > 0.005) return 'pos';
  if (value < -0.005) return 'neg';
  return '';
}

export function tradeTypeName(type: number): string {
  return ['Buy', 'Sell', 'Buy limit', 'Sell limit', 'Buy stop', 'Sell stop'][type] ?? 'Order';
}

export function isBuyType(type: number): boolean {
  return type === 0 || type === 2 || type === 4;
}

export function formatPrice(price: number): string {
  if (price <= 0) return '–';
  return String(Number(price.toFixed(5)));
}

export function plural(count: number, one: string, many = `${one}s`): string {
  return `${count} ${count === 1 ? one : many}`;
}

// Where each account sits when it hasn't been moved by hand: senders on the left, what
// they feed to their right, and anything unconnected in a grid underneath.
const COLUMN_WIDTH = 440;
const ROW_HEIGHT = 196;

export function autoLayout(accounts: Account[], links: Link[]): Record<string, { x: number; y: number }> {
  const connected = accounts.filter((account) => links.some((link) => link.senderKey === account.key || link.receiverKey === account.key));
  const positions: Record<string, { x: number; y: number }> = {};

  const depth = new Map<string, number>();
  const depthOf = (key: string, trail: string[] = []): number => {
    if (depth.has(key)) return depth.get(key)!;
    if (trail.includes(key)) return 0;
    const incoming = links.filter((link) => link.receiverKey === key);
    const value = incoming.length ? 1 + Math.max(...incoming.map((link) => depthOf(link.senderKey, [...trail, key]))) : 0;
    depth.set(key, value);
    return value;
  };

  const columns = new Map<number, Account[]>();
  for (const account of connected) {
    const column = depthOf(account.key);
    columns.set(column, [...(columns.get(column) ?? []), account]);
  }

  // Stack each column around the middle, so that a sender sits level with its receivers
  const tallest = Math.max(0, ...[...columns.values()].map((items) => items.length));
  for (const [column, items] of columns) {
    const offset = ((tallest - items.length) * ROW_HEIGHT) / 2;
    items.forEach((account, row) => {
      positions[account.key] = { x: column * COLUMN_WIDTH, y: offset + row * ROW_HEIGHT };
    });
  }

  const unconnected = accounts.filter((account) => !connected.includes(account));
  const perRow = connected.length ? Math.max(3, columns.size) : 2;
  const top = tallest * ROW_HEIGHT + (tallest ? 40 : 0);
  unconnected.forEach((account, index) => {
    positions[account.key] = { x: (index % perRow) * COLUMN_WIDTH, y: top + Math.floor(index / perRow) * ROW_HEIGHT };
  });
  return positions;
}
