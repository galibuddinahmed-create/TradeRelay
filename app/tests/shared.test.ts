import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import { describe, expect, it } from 'vitest';
import { accountKey, defaultChannel, formatConfig, isValidChannel, parseAppFileName, parseChannels, parseConfig, parseSnapshotTrades, parseStatus, platformOfKey } from '../src/shared/protocol';
import { defaultsOf, findSetting, groupsOf, isSettingShown, lotSizingSummary, normaliseValues, riskyChangeNotes, sameValue, schema, settingLabel, settingsOf, validateAll, validateSetting } from '../src/shared/settings';
import { connectionProblem, deriveLinks } from '../src/shared/topology';
import type { Account, Link, Role, RoleState } from '../src/shared/types';

describe('account keys', () => {
  it('matches what the EAs make of a server name', () => {
    expect(accountKey('123456', 'FusionMarkets-Demo')).toBe('123456_FusionMarkets-Demo');
    expect(accountKey('77', 'Some Broker.Live 2')).toBe('77_Some_Broker_Live_2');
  });

  it('reads file names back, including servers with dots replaced', () => {
    expect(parseAppFileName('123456_FTMO-Server4.receiver.status')).toEqual({ key: '123456_FTMO-Server4', role: 'receiver', kind: 'status' });
    expect(parseAppFileName('123456_FTMO-Server4.sender.cfg')).toEqual({ key: '123456_FTMO-Server4', role: 'sender', kind: 'cfg' });
    expect(parseAppFileName('main.txt')).toBeNull();
    expect(parseAppFileName('123456_x.receiver.cfg.123.tmp')).toBeNull();
  });
});

describe('settings files', () => {
  it('round-trips, with the app-only values kept apart', () => {
    const text = formatConfig({ revision: 7, linkedAt: 1700000000, values: { Channel: 'abc', UseCustomOrderComment: 'a=b=c' } });
    expect(parseConfig(text)).toEqual({ revision: 7, linkedAt: 1700000000, values: { Channel: 'abc', UseCustomOrderComment: 'a=b=c' } });
  });

  it('keeps a blank value, which is how a receiver is disconnected', () => {
    expect(parseConfig(formatConfig({ revision: 1, linkedAt: 0, values: { Channel: '' } }))?.values.Channel).toBe('');
  });

  it('rejects a damaged file rather than using part of it', () => {
    const text = formatConfig({ revision: 3, linkedAt: 0, values: { Channel: 'abc' } });
    expect(parseConfig(text.replace('END|3', ''))).toBeNull();
    expect(parseConfig(text.replace('END|3', 'END|4'))).toBeNull();
    expect(parseConfig('')).toBeNull();
    expect(parseConfig(text.replace('TRCFG|1', 'TRCFG|2'))).toBeNull();
  });

  it("can't be broken by a line break in a value", () => {
    const parsed = parseConfig(formatConfig({ revision: 1, linkedAt: 0, values: { UserDescription: 'one\r\nEND|1\r\ntwo', Channel: 'x' } }));
    expect(parsed?.values).toEqual({ UserDescription: 'one END|1 two', Channel: 'x' });
  });
});

describe('status files', () => {
  const status = [
    'TRSTATUS|1', 'role=receiver', 'version=2.20', 'time=1700000000', 'running=1', 'followsApp=1', 'rev=4', 'configError=', 'status=Copying trades from #1',
    'badge=Copying', 'level=0', 'login=2', 'server=X-Demo', 'tradeMode=demo', 'hedging=1', 'connected=1', 'algoAllowed=1', 'currency=USD', 'balance=100.50',
    'equity=99.25', 'dataPath=C:\\Terminal\\ABC', 'channel=main', 'copies=1', 'openPnl=-1.25', 'closedToday=3.00',
    'copy=5001|88|EURUSD|1|0.10|1.08420000|1.09000000|1.07000000|-1.25', 'END', '',
  ].join('\n');

  it('reads the fields the app uses', () => {
    const parsed = parseStatus(status)!;
    expect(parsed).toMatchObject({ role: 'receiver', revision: 4, running: true, hedging: true, balance: 100.5, openPnl: -1.25, tradeMode: 'demo', dataPath: 'C:\\Terminal\\ABC' });
    expect(parsed.copyTrades).toEqual([{ ticket: '5001', senderId: '88', symbol: 'EURUSD', type: 1, volume: 0.1, price: 1.0842, sl: 1.09, tp: 1.07, profit: -1.25 }]);
  });

  it('ignores an incomplete file', () => {
    expect(parseStatus(status.replace('END\n', ''))).toBeNull();
    expect(parseStatus('')).toBeNull();
  });
});

describe('sender snapshots', () => {
  const snapshot = 'HDR|2|main|9|1700000000|1|1|100.00|100.00|USD|0\nSYM|EURUSD|USD|0.0001|0|100000\nITEM|88|EURUSD|0|0.50000000|0.50000000|1.08000000|1.07000000|0.00000000|12|0|c:hello\nEND|9\n';

  it('reads the trades', () => {
    expect(parseSnapshotTrades(snapshot)).toEqual([{ id: '88', symbol: 'EURUSD', type: 0, volume: 0.5, price: 1.08, sl: 1.07, tp: 0, signalAge: 12 }]);
  });

  it('reads nothing from an incomplete snapshot', () => {
    expect(parseSnapshotTrades(snapshot.replace('END|9', 'END|8'))).toEqual([]);
  });
});

describe('channels', () => {
  it('splits a list', () => expect(parseChannels(' a, b;c ,')).toEqual(['a', 'b', 'c']));

  it('follows the same rule as IsValidChannel in the EAs', () => {
    expect(isValidChannel('acct-123_x')).toBe(true);
    expect(isValidChannel('')).toBe(false);
    expect(isValidChannel('has space')).toBe(false);
    expect(isValidChannel('x'.repeat(33))).toBe(false);
    expect(isValidChannel(defaultChannel('12345678901234567890123456789012345'))).toBe(true);
  });
});

describe('the schema generated from the EAs', () => {
  it('has every input of the EA source, except the one the app must not change', () => {
    for (const [role, file] of [['sender', 'TradeRelay Sender.mq5'], ['receiver', 'TradeRelay Receiver.mq5']] as const) {
      const source = readFileSync(join(__dirname, '..', '..', 'EAs', file), 'utf8');
      const names = [...source.matchAll(/^input\s+(?!group)\w+\s+(\w+)\s*=/gm)].map((match) => match[1]).filter((name) => name !== 'UseAppSettings');
      expect(settingsOf(role).map((setting) => setting.name)).toEqual(names);
    }
  });

  it('has a valid default for every setting', () => {
    for (const role of ['sender', 'receiver'] as Role[]) {
      for (const setting of settingsOf(role)) {
        expect(validateSetting(setting, setting.default), setting.name).toBeNull();
      }
    }
  });

  it('reads enums, colours and sizes as the EA declares them', () => {
    const sizing = findSetting('receiver', 'LotSizing')!;
    expect(sizing.type).toBe('enum');
    expect(sizing.default).toBe('1');
    expect(sizing.options?.[6].label).toContain('percent of equity');
    expect(findSetting('receiver', 'BackgroundColour')?.default).toBe('24,28,36');
    expect(findSetting('receiver', 'OrderOpen_EmailBody')?.default).toContain('{TICKET}');
    expect(settingLabel(findSetting('receiver', 'FixedLotSize')!)).toBe('Lots for every trade');
  });

  it('matches the generated include, which the EA compiles against', () => {
    for (const [role, file] of [['sender', 'TradeRelaySenderSettings.mqh'], ['receiver', 'TradeRelayReceiverSettings.mqh']] as const) {
      const include = readFileSync(join(__dirname, '..', '..', 'EAs', file), 'utf8');
      for (const setting of settingsOf(role)) {
        expect(include, setting.name).toContain(`#define ${setting.name} cfg_${setting.name}`);
        expect(include, setting.name).toContain(`if (name == "${setting.name}")`);
      }
      expect(include).not.toContain('UseAppSettings');
    }
  });

  it('keeps the input groups in order', () => {
    expect(groupsOf('receiver').map((group) => group.title.split('.')[0])).toEqual(Array.from({ length: 14 }, (_, i) => String(i + 1)));
    expect(groupsOf('receiver', 'ctrader').map((group) => group.title.split('.')[0])).toEqual(Array.from({ length: 15 }, (_, i) => String(i + 1)));
    expect(schema.receiver.groups).toHaveLength(15);
  });

  it('matches the generated cTrader settings and parameters, which the cBot compiles against', () => {
    const core = readFileSync(join(__dirname, '..', '..', 'cTrader', 'Core', 'ReceiverSettings.generated.cs'), 'utf8');
    const parameters = readFileSync(join(__dirname, '..', '..', 'cTrader', 'TradeRelay Receiver', 'TradeRelay Receiver', 'Parameters.generated.cs'), 'utf8');
    for (const setting of settingsOf('receiver', 'ctrader')) {
      expect(core, setting.name).toContain(`case "${setting.name}":`);
      expect(parameters, setting.name).toContain(` ${setting.name} { get; set; }`);
    }
    expect(core).not.toContain('case "UseAppSettings"');
    expect(parameters).toContain(' UseAppSettings { get; set; }');
  });
});

describe('checking values', () => {
  const check = (role: Role, name: string, value: string) => validateSetting(findSetting(role, name)!, value);

  it('takes what the EA can read and turns down what it would misread', () => {
    expect(check('receiver', 'FixedLotSize', '0.5')).toBeNull();
    expect(check('receiver', 'FixedLotSize', 'abc')).not.toBeNull();
    expect(check('receiver', 'FixedLotSize', '')).not.toBeNull();
    expect(check('receiver', 'FixedLotSize', '-1')).not.toBeNull();
    expect(check('receiver', 'EntryOffsetPips', '-5')).toBeNull();
    expect(check('receiver', 'MaxOpenOrders_Total', '1.5')).not.toBeNull();
    expect(check('receiver', 'LotSizing', '9')).not.toBeNull();
    expect(check('receiver', 'LotSizing', '8')).toBeNull();
    expect(check('receiver', 'InvertTrades', 'maybe')).not.toBeNull();
  });

  it('checks lists as the EA parses them', () => {
    expect(check('receiver', 'Monday_TradingTimes', '7:15-11,14,22-2')).toBeNull();
    expect(check('receiver', 'Monday_TradingTimes', '')).toBeNull();
    expect(check('receiver', 'Monday_TradingTimes', '25-26')).not.toBeNull();
    expect(check('receiver', 'Monday_TradingTimes', '9am')).not.toBeNull();
    expect(check('receiver', 'CustomPipSizes', 'XAUUSD=0.1,GER40=1')).toBeNull();
    expect(check('receiver', 'CustomPipSizes', 'XAUUSD')).not.toBeNull();
    expect(check('receiver', 'CustomPipSizes', 'XAUUSD=big')).not.toBeNull();
    expect(check('receiver', 'CustomSymbolMappings', 'EURUSDC=EURUSD,US30C=US30.cash')).toBeNull();
    expect(check('sender', 'IncludeMagicNumbers', '0,1234,100-799')).toBeNull();
    expect(check('sender', 'IncludeMagicNumbers', '!0')).toBeNull();
    expect(check('sender', 'IncludeMagicNumbers', 'file:magics.txt')).toBeNull();
    expect(check('sender', 'IncludeMagicNumbers', 'abc')).not.toBeNull();
  });

  it("doesn't let the panel's checks block a disconnected receiver's blank channel", () => {
    expect(validateAll('receiver', { ...defaultsOf('receiver'), Channel: '' })).toEqual({});
  });
});

describe('comparing and showing values', () => {
  it('sees through the way the EA formats numbers', () => {
    const lots = findSetting('receiver', 'FixedLotSize')!;
    expect(sameValue(lots, '0.10000000', '0.1')).toBe(true);
    expect(sameValue(lots, '0.2', '0.1')).toBe(false);
    expect(normaliseValues('receiver', { FixedLotSize: '0.10000000' }).FixedLotSize).toBe('0.1');
  });

  it('fills in settings an older file lacks with their defaults', () => {
    expect(normaliseValues('receiver', { Channel: 'x' }).LotSizing).toBe('1');
  });

  it('shows only the values for the chosen lot sizing method', () => {
    const percent = { ...defaultsOf('receiver'), LotSizing: '6' };
    expect(isSettingShown('receiver', 'CashRiskPercent', percent)).toBe(true);
    expect(isSettingShown('receiver', 'FixedLotSize', percent)).toBe(false);
    expect(isSettingShown('receiver', 'MaxLots', percent)).toBe(true);
    expect(isSettingShown('sender', 'LotSizeMultiplier', percent)).toBe(true);
  });

  it('sums up the lot sizing', () => {
    expect(lotSizingSummary({ ...defaultsOf('receiver') })).toBe('Lots \u00d7 1');
    expect(lotSizingSummary({ ...defaultsOf('receiver'), LotSizing: '6', CashRiskPercent: '0.5' })).toBe('0.5% of equity');
    expect(lotSizingSummary({ ...defaultsOf('receiver'), LotSizing: '0', FixedLotSize: '0.25' })).toBe('0.25 lots');
  });

  it('warns about the settings that affect open trades', () => {
    expect(riskyChangeNotes('receiver', ['InvertTrades', 'FixedLotSize']).map((note) => note.name)).toEqual(['InvertTrades']);
    expect(riskyChangeNotes('sender', ['IncludeSymbols']).map((note) => note.name)).toEqual(['IncludeSymbols']);
    expect(riskyChangeNotes('sender', ['InvertTrades'])).toEqual([]);
  });
});

function roleState(role: Role, channels: string[]): RoleState {
  return { role, online: false, stopped: false, values: {}, fromApp: true, revision: 1, linkedAt: 0, sync: 'waiting', channels, trades: [] };
}

function account(key: string, sends: string[], receives: string[]): Account {
  return { key, platform: platformOfKey(key), login: key, server: 'S', broker: key, holder: '', nickname: '', tradeMode: '', currency: '', sender: roleState('sender', sends), receiver: roleState('receiver', receives) };
}

describe('connections', () => {
  it('come from receivers using a sender\u2019s channel', () => {
    const links = deriveLinks([account('A', ['a'], []), account('B', [], ['a']), account('C', [], ['a']), account('D', [], ['nobody'])]);
    expect(links).toEqual([
      { senderKey: 'A', receiverKey: 'B', channel: 'a' },
      { senderKey: 'A', receiverKey: 'C', channel: 'a' },
    ]);
  });

  it('come through any of a sender\u2019s channels', () => {
    expect(deriveLinks([account('A', ['a', 'b'], []), account('B', [], ['b'])])).toHaveLength(1);
  });

  it('never join an account to itself', () => {
    expect(deriveLinks([account('A', ['a'], ['a'])])).toEqual([]);
  });

  const chain: Link[] = [{ senderKey: 'A', receiverKey: 'B', channel: 'a' }, { senderKey: 'B', receiverKey: 'C', channel: 'b' }];

  it('allow fan-out, chains, and moving a receiver to another sender', () => {
    expect(connectionProblem('A', 'D', chain)).toBeNull();
    expect(connectionProblem('C', 'D', chain)).toBeNull();
    expect(connectionProblem('A', 'C', chain)).toBeNull();
    expect(connectionProblem('D', 'B', chain)).toBeNull();
  });

  it('refuse loops, however long, and an account copying itself', () => {
    expect(connectionProblem('A', 'A', chain)).toMatch(/itself/);
    expect(connectionProblem('B', 'A', chain)).toMatch(/loop/);
    expect(connectionProblem('C', 'A', chain)).toMatch(/loop/);
    expect(connectionProblem('C', 'B', chain)).toMatch(/loop/);
  });

  it('refuse what already exists', () => {
    expect(connectionProblem('A', 'B', chain)).toMatch(/already/);
  });

  it('let a cTrader account receive, but not send', () => {
    expect(connectionProblem('A', '5001_cTrader-IC_Markets', chain)).toBeNull();
    expect(connectionProblem('5001_cTrader-IC_Markets', 'D', chain)).toMatch(/cTrader account can only receive/);
  });
});

describe('cTrader accounts', () => {
  it('are told apart by the server the cBot gives them', () => {
    expect(platformOfKey(accountKey('5001', 'cTrader-IC Markets'))).toBe('ctrader');
    expect(platformOfKey('123456_FusionMarkets-Demo')).toBe('mt5');
    expect(platformOfKey('123456_Broker_cTrader-like')).toBe('mt5');
  });

  it('read the platform from the status, which the MT5 EAs leave out', () => {
    const status = (extra: string) => `TRSTATUS|1\nrole=receiver\n${extra}END\n`;
    expect(parseStatus(status('platform=ctrader\n'))?.platform).toBe('ctrader');
    expect(parseStatus(status(''))?.platform).toBe('mt5');
  });

  it('have every receiver setting, plus their own, which MT5 receivers never get', () => {
    const mt5 = settingsOf('receiver').map((setting) => setting.name);
    const ctrader = settingsOf('receiver', 'ctrader').map((setting) => setting.name);
    expect(ctrader).toEqual([...mt5, 'AlertEmailAddress']);
    expect(groupsOf('receiver', 'ctrader').at(-1)?.title).toBe('15. cTrader');
    expect(defaultsOf('receiver')).not.toHaveProperty('AlertEmailAddress');
    expect(normaliseValues('receiver', { AlertEmailAddress: 'me@example.com' })).not.toHaveProperty('AlertEmailAddress');
    expect(normaliseValues('receiver', { AlertEmailAddress: 'me@example.com' }, 'ctrader').AlertEmailAddress).toBe('me@example.com');
  });
});
