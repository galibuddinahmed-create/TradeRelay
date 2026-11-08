// What the app knows about the settings beyond the EAs' inputs: how to check a value,
// which ones matter for the current lot sizing method, and which are risky to change
// while trades are open.

import schemaJson from './schema.generated.json';
import type { Platform, Role, Schema, Setting, SettingGroup, SettingValues } from './types';

export const schema = schemaJson as Schema;

// The groups a role has on a platform: the cTrader receiver has every setting the MT5
// receiver has, and a few of its own that the MT5 EAs wouldn't recognise
export function groupsOf(role: Role, platform: Platform = 'mt5'): SettingGroup[] {
  return schema[role].groups
    .map((group) => ({ ...group, settings: group.settings.filter((setting) => !setting.platform || setting.platform === platform) }))
    .filter((group) => group.settings.length > 0);
}

export function settingsOf(role: Role, platform: Platform = 'mt5'): Setting[] {
  return groupsOf(role, platform).flatMap((group) => group.settings);
}

export function defaultsOf(role: Role, platform: Platform = 'mt5'): SettingValues {
  return Object.fromEntries(settingsOf(role, platform).map((setting) => [setting.name, setting.default]));
}

export function findSetting(role: Role, name: string): Setting | undefined {
  return schema[role].groups.flatMap((group) => group.settings).find((setting) => setting.name === name);
}

// Settings the app sets itself from the canvas, not from the settings panel
export const MANAGED_BY_CANVAS = new Set(['Channel']);

// Settings that belong to one account, so aren't copied from another
export const NOT_COPIED_BETWEEN_ACCOUNTS = new Set(['Channel', 'MagicNumber', 'UserDescription', 'IgnoreExitSignalsForTicketIds']);

// Numbers that can be negative
const CAN_BE_NEGATIVE = new Set(['AddPipsToSL', 'AddPipsToTP', 'EntryOffsetPips', 'StopTradingAtDrawdownPercent']);

// "XAUUSD=0.1,GER40=1"
const NUMBER_LIST = new Set(['SymbolMultipliers', 'CustomPipSizes', 'CustomLotMultipliers']);

function isTimePoint(token: string): boolean {
  const match = token.trim().match(/^(\d{1,2})(?::(\d{1,2}))?$/);
  if (!match) return false;
  return Number(match[1]) <= 24 && (match[2] === undefined || Number(match[2]) <= 59);
}

// As ParseTradingTimes in the receiver: 7:15-11,14,22-2
function isValidTradingTimes(value: string): boolean {
  return value.split(/[,;]/).every((part) => {
    const entry = part.trim();
    if (!entry) return true;
    const range = entry.split('-');
    return range.length <= 2 && range.every(isTimePoint);
  });
}

function isValidKeyValues(value: string, numbers: boolean): boolean {
  return value.split(/[,;]/).every((part) => {
    const entry = part.trim();
    if (!entry) return true;
    const pair = entry.split('=');
    if (pair.length !== 2 || !pair[0].trim() || !pair[1].trim()) return false;
    return !numbers || Number.isFinite(Number(pair[1]));
  });
}

// As ParseMagicNumbers in the sender: 0,1234,100-799 or !0 or file:magics.txt
function isValidMagicNumbers(value: string): boolean {
  const spec = value.trim().replace(/^!\s*/, '');
  if (spec.startsWith('file:')) return spec.length > 5;
  return spec.split(/[,;\s]+/).every((entry) => !entry || /^\d+(-\d+)?$/.test(entry));
}

// Why a value can't be used, or null if it can
export function validateSetting(setting: Setting, value: string): string | null {
  const name = setting.name;
  switch (setting.type) {
    case 'int':
    case 'long':
      if (!/^-?\d+$/.test(value.trim())) return 'Enter a whole number';
      if (!CAN_BE_NEGATIVE.has(name) && Number(value) < 0) return "This can't be negative";
      return null;
    case 'double':
      if (value.trim() === '' || !Number.isFinite(Number(value))) return 'Enter a number';
      if (!CAN_BE_NEGATIVE.has(name) && Number(value) < 0) return "This can't be negative";
      return null;
    case 'bool':
      return value === 'true' || value === 'false' ? null : 'Choose on or off';
    case 'enum':
      return setting.options?.some((option) => option.value === value) ? null : 'Choose one of the options';
    case 'color':
      return /^\d{1,3},\d{1,3},\d{1,3}$/.test(value) ? null : 'Enter a colour as red,green,blue';
    case 'datetime':
      return /^\d+$/.test(value) ? null : 'Choose a date';
    case 'string':
      if (/[\r\n]/.test(value)) return 'This must fit on one line';
      if (name.endsWith('TradingTimes') && !isValidTradingTimes(value)) return 'Use times like 7:15-11,14,22-2';
      if (NUMBER_LIST.has(name) && !isValidKeyValues(value, true)) return 'Use pairs like XAUUSD=0.1,GER40=1';
      if (name === 'CustomSymbolMappings' && !isValidKeyValues(value, false)) return 'Use pairs like EURUSDC=EURUSD,US30C=US30.cash';
      if (name === 'IncludeMagicNumbers' && !isValidMagicNumbers(value)) return 'Use numbers and ranges like 0,1234,100-799, or file:name.txt';
      return null;
  }
}

export function validateAll(role: Role, values: SettingValues, platform: Platform = 'mt5'): Record<string, string> {
  const errors: Record<string, string> = {};
  for (const setting of settingsOf(role, platform)) {
    if (MANAGED_BY_CANVAS.has(setting.name)) continue;
    const error = validateSetting(setting, values[setting.name] ?? setting.default);
    if (error) errors[setting.name] = error;
  }
  return errors;
}

// Numbers compare by value, so 0.10000000 from the EA equals 0.1 from the app
export function sameValue(setting: Setting, a: string, b: string): boolean {
  if (setting.type === 'double' || setting.type === 'int' || setting.type === 'long') return Number(a) === Number(b);
  return a === b;
}

// The tidy form of what the EA reports, e.g. 0.1 rather than 0.10000000. Only the settings
// the platform has, so an MT5 EA is never sent one it doesn't know.
export function normaliseValues(role: Role, values: SettingValues, platform: Platform = 'mt5'): SettingValues {
  const result = defaultsOf(role, platform);
  for (const setting of settingsOf(role, platform)) {
    const value = values[setting.name];
    if (value === undefined) continue;
    result[setting.name] = setting.type === 'double' && Number.isFinite(Number(value)) ? String(Number(value)) : value;
  }
  return result;
}

// Which lot size values go with each sizing method (the [tag] on each input's description)
const LOT_METHOD_SETTINGS: Record<string, string[]> = {
  '0': ['FixedLotSize'],
  '1': ['LotSizeMultiplier'],
  '2': ['RiskFactor', 'CalculateRiskFactorFromBalance'],
  '3': ['EquityPerLot'],
  '4': ['BalancePerLot'],
  '5': ['CashRiskFixed'],
  '6': ['CashRiskPercent'],
  '7': ['CashRiskPercent'],
  '8': ['NotionalDepositVolume'],
};
const LOT_METHOD_ALL = new Set(Object.values(LOT_METHOD_SETTINGS).flat());

export function isSettingShown(role: Role, name: string, values: SettingValues): boolean {
  if (role !== 'receiver' || !LOT_METHOD_ALL.has(name)) return true;
  return LOT_METHOD_SETTINGS[values.LotSizing]?.includes(name) ?? true;
}

// The EA's description, as words for a panel with a switch and only the relevant values:
// without the [method] tag, and with on and off for true and false
export function settingLabel(setting: Setting): string {
  if (setting.name === 'LotSizing') return 'Sizing method';
  return setting.label
    .replace(/^\[[^\]]+\]\s*/, '')
    .replace(/\btrue =/g, 'on =')
    .replace(/\bfalse =/g, 'off =');
}

function formatNumber(value: string): string {
  const number = Number(value);
  return Number.isFinite(number) ? number.toLocaleString('en-US', { maximumFractionDigits: 2 }) : value;
}

// The lot sizing in a few words, for the line between two accounts
export function lotSizingSummary(values: SettingValues): string {
  switch (values.LotSizing) {
    case '0': return `${formatNumber(values.FixedLotSize)} lots`;
    case '2': return `Account ratio × ${formatNumber(values.RiskFactor)}`;
    case '3': return `1 lot per ${formatNumber(values.EquityPerLot)} equity`;
    case '4': return `1 lot per ${formatNumber(values.BalancePerLot)} balance`;
    case '5': return `${formatNumber(values.CashRiskFixed)} risk`;
    case '6': return `${formatNumber(values.CashRiskPercent)}% of equity`;
    case '7': return `${formatNumber(values.CashRiskPercent)}% of balance`;
    case '8': return `${formatNumber(values.NotionalDepositVolume)} notional`;
    default:  return `Lots × ${formatNumber(values.LotSizeMultiplier)}`;
  }
}

// What changing a setting does to trades already open. Shown before applying the change
// when the account has any.
const RISKY_CHANGES: Record<Role, Record<string, string>> = {
  receiver: {
    InvertTrades: 'Open copies no longer match the direction expected, so they will be closed.',
    MagicNumber: 'Open copies keep the old magic number, so this receiver will stop managing them.',
    StopTradingBelowEquity: 'If equity is already below the new level, the receiver stops and closes all its copies at once.',
    StopTradingAtDrawdownPercent: 'If drawdown is already past the new level, the receiver stops and closes all its copies at once.',
    BalanceDateForDrawdown: 'Drawdown is measured again from the new date, which can stop the receiver and close its copies at once.',
    CalculateProfitFromOwnOrdersOnly: 'Drawdown is measured again, which can stop the receiver and close its copies at once.',
  },
  sender: {
    IncludeSymbols: 'Trades that no longer match stop being sent, so receivers will close their copies.',
    IncludeMagicNumbers: 'Trades that no longer match stop being sent, so receivers will close their copies.',
    IncludeOrderComments: 'Trades that no longer match stop being sent, so receivers will close their copies.',
    IncludePendingOrders: 'If pending orders stop being sent, receivers will delete their copies of them.',
    HideSLandTP: 'Receivers following the sender will change the s/l and t/p on their open copies.',
    AddPipsToSL: 'Receivers following the sender will move the s/l on their open copies.',
    AddPipsToTP: 'Receivers following the sender will move the t/p on their open copies.',
  },
};

export function riskyChangeNotes(role: Role, changed: string[]): { name: string; label: string; note: string }[] {
  return changed.flatMap((name) => {
    const note = RISKY_CHANGES[role][name];
    const setting = findSetting(role, name);
    return note && setting ? [{ name, label: settingLabel(setting), note }] : [];
  });
}
