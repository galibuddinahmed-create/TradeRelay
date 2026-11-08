// A set of pretend MT5 terminals, and a pretend cTrader account running the receiver cBot,
// for trying and testing the app without real ones. They speak the same file protocol as
// the EAs and the cBot, in a folder of their own, and place no trades.
//
//   node tools/simulate-terminals.mjs <empty folder> [--attach-after=3] [--static]
//   TRADERELAY_SANDBOX=<that folder> npm run dev
//
// Each pretend EA "attaches" that many seconds after the app gives its account settings,
// as if you had dragged it onto a chart. --static keeps the sender's trades as they are.

import { existsSync, mkdirSync, readFileSync, readdirSync, renameSync, writeFileSync } from 'node:fs';
import { join, resolve } from 'node:path';

const args = process.argv.slice(2);
const rootArg = args.find((arg) => !arg.startsWith('--'));
const attachAfter = Number(args.find((arg) => arg.startsWith('--attach-after='))?.split('=')[1] ?? 3);
const staticTrades = args.includes('--static');

if (!rootArg) {
  console.error('Usage: simulate-terminals.mjs <empty folder> [--attach-after=3] [--static]');
  process.exit(1);
}

// The real terminals read the channel files in their folder, so never run there
const root = resolve(rootArg);
const realRoot = process.env.APPDATA ? resolve(process.env.APPDATA, 'MetaQuotes', 'Terminal') : '';
const marker = join(root, '.traderelay-sandbox');
if (root.toLowerCase().startsWith(realRoot.toLowerCase()) && realRoot) {
  console.error("Refusing to run in the real terminals' folder.");
  process.exit(1);
}
if (existsSync(root) && readdirSync(root).length > 0 && !existsSync(marker)) {
  console.error('That folder has other files in it. Give an empty folder.');
  process.exit(1);
}
mkdirSync(root, { recursive: true });
writeFileSync(marker, 'A simulated set of MT5 terminals for TradeRelay.\n');

const shared = join(root, 'Common', 'Files', 'TradeRelay');
const appFolder = join(shared, 'app');
mkdirSync(appFolder, { recursive: true });

const schema = JSON.parse(readFileSync(new URL('../src/shared/schema.generated.json', import.meta.url), 'utf8'));
const defaultsOf = (role, platform = 'mt5') => Object.fromEntries(schema[role].groups.flatMap((group) => group.settings)
  .filter((s) => !s.platform || s.platform === platform).map((s) => [s.name, s.default]));
const version = readFileSync(new URL('../../EAs/TradeRelayCommon.mqh', import.meta.url), 'utf8').match(/#define\s+TR_VERSION\s+"([^"]+)"/)?.[1] ?? '';

// Made-up accounts. One already runs a sender and a receiver from its chart's inputs, as
// after upgrading; the others are waiting for the app. The cTrader account has no terminal:
// its cBot is already running, on a channel no sender uses yet.
const ACCOUNTS = [
  { platform: 'ctrader', login: '5203311', server: 'cTrader-IC Markets', company: 'IC Markets', holder: 'Simulated Trader', mode: 'demo', currency: 'USD', balance: 30000, attached: ['receiver'], inputChannel: 'ctrader-demo' },
  { id: 'A1F00D0000000000000000000000000A', folder: 'Fusion Markets MetaTrader 5', login: '510201', server: 'FusionMarkets-Demo', company: 'Fusion Markets Pty Ltd', holder: 'Simulated Trader', mode: 'demo', currency: 'USD', balance: 25000, attached: ['sender'], running: true },
  { id: 'B2F00D0000000000000000000000000B', folder: 'FTMO Global Markets MT5 Terminal', login: '531004412', server: 'FTMO-Server4', company: 'FTMO Global Markets Ltd', holder: 'Simulated Trader', mode: 'real', currency: 'USD', balance: 100000, attached: ['receiver'], running: true },
  { id: 'C3F00D0000000000000000000000000C', folder: 'LiteFinance MT5 Terminal', login: '41002233', server: 'LiteFinance-MT5-Demo', company: 'LiteFinance Global LLC', holder: 'Simulated Trader', mode: 'demo', currency: 'USD', balance: 10000, attached: [], running: false },
  { id: 'D4F00D0000000000000000000000000D', folder: 'Ultima Markets MT5 Terminal', login: '880123', server: 'UltimaMarkets-Demo', company: 'Ultima Markets Ltd', holder: 'Simulated Trader', mode: 'demo', currency: 'EUR', balance: 50000, attached: [], running: true },
  { id: 'E5F00D0000000000000000000000000E', folder: 'City Traders Imperium MT5 Terminal', login: '7100456', server: 'CityTradersImperium-Real', company: 'City Traders Imperium', holder: 'Simulated Trader', mode: 'real', currency: 'USD', balance: 200000, attached: [], running: true, algoOff: true },
];

function utf16(text) {
  return Buffer.concat([Buffer.from([0xff, 0xfe]), Buffer.from(text, 'utf16le')]);
}

// As in the EAs: if a reader has the file open, the move fails and the next pass tries again
function writeAtomic(path, content) {
  const temp = `${path}.sim.tmp`;
  writeFileSync(temp, content);
  try {
    renameSync(temp, path);
  } catch (error) {
    if (!['EPERM', 'EBUSY', 'EACCES'].includes(error.code)) throw error;
  }
}

function readText(path) {
  try {
    return readFileSync(path, 'utf8');
  } catch {
    return null;
  }
}

const installRoot = join(root, 'Program Files');
for (const account of ACCOUNTS) {
  account.platform ??= 'mt5';
  account.key = `${account.login}_${account.server.replace(/[^A-Za-z0-9_-]/g, '_')}`;
  account.equityDrift = 0;
  account.ea = {};
  account.closedToday = 0;
  if (account.platform === 'ctrader') {
    account.dataPath = '';
    continue;
  }

  const dataPath = join(root, account.id);
  account.dataPath = dataPath;
  account.installPath = join(installRoot, account.folder);
  mkdirSync(join(dataPath, 'MQL5', 'Experts'), { recursive: true });
  mkdirSync(join(dataPath, 'config'), { recursive: true });
  mkdirSync(account.installPath, { recursive: true });
  writeFileSync(join(dataPath, 'origin.txt'), utf16(`${account.installPath}\r\n`));
  writeFileSync(join(dataPath, 'config', 'common.ini'), utf16(`[Common]\r\nLogin=${account.login}\r\nServer=${account.server}\r\nProxyEnable=0\r\n[Charts]\r\nMaxBars=100000\r\n`));
}

function writeRunning() {
  const lines = ACCOUNTS.filter((account) => account.running && account.installPath).map((account) => join(account.installPath, 'terminal64.exe'));
  writeAtomic(join(root, 'running.txt'), lines.join('\n') + '\n');
}

function parseConfig(text) {
  const values = {};
  let head = -1;
  let tail = -2;
  let linkedAt = 0;
  for (const raw of text.split('\n')) {
    const line = raw.trimEnd();
    if (!line) continue;
    if (line.startsWith('TRCFG|')) head = Number(line.split('|')[2]);
    else if (line.startsWith('END|')) tail = Number(line.slice(4));
    else {
      const eq = line.indexOf('=');
      if (eq <= 0) continue;
      const name = line.slice(0, eq);
      if (name === '@LinkedAt') linkedAt = Number(line.slice(eq + 1));
      else values[name] = line.slice(eq + 1);
    }
  }
  return head >= 0 && head === tail ? { revision: head, values, linkedAt } : null;
}

const nowGmt = () => Math.floor(Date.now() / 1000);
const paths = (account, role, kind) => join(appFolder, `${account.key}.${role}.${kind}`);

function attachEa(account, role) {
  const channel = role === 'sender' ? `sim-${account.login}` : 'main';
  account.ea[role] = {
    values: { ...defaultsOf(role, account.platform), Channel: account.inputChannel ?? 'main' },
    text: null,
    revision: 0,
    linkedAt: 0,
    error: '',
    idleReason: '',
    wroteSettings: false,
    trades: [],
    copies: {},
    done: new Set(),
    published: 0,
    lastAction: '',
    channelHint: channel,
    sequence: 0,
  };
}

// As CheckAppSettings in the EAs
function checkSettings(account, role) {
  const ea = account.ea[role];
  const text = readText(paths(account, role, 'cfg'));
  if (text === null || text === ea.text) return;
  ea.text = text;

  const config = parseConfig(text);
  ea.error = '';
  ea.idleReason = '';
  if (!config) {
    ea.error = 'the settings file is damaged or from a different version';
    ea.idleReason = `The app's settings can't be used: ${ea.error}`;
  } else {
    const known = defaultsOf(role, account.platform);
    const unknown = Object.keys(config.values).find((name) => !(name in known));
    if (unknown) {
      ea.error = `the setting ${unknown} isn't recognised or its value is out of range; update the EAs from the app`;
      ea.idleReason = `The app's settings can't be used: ${ea.error}`;
    } else {
      ea.values = { ...known, ...config.values };
      ea.revision = config.revision;
      ea.linkedAt = config.linkedAt;
      ea.wroteSettings = false;
      if (!ea.values.Channel) ea.idleReason = role === 'sender' ? 'No receivers connected in the TradeRelay app' : 'Not connected to a sender in the TradeRelay app';
    }
  }
  console.log(`${account.folder ?? account.server} ${role}: revision ${ea.revision}, channel "${ea.values.Channel}"${ea.error ? `, error: ${ea.error}` : ''}`);
}

function writeSettingsInForce(account, role) {
  const ea = account.ea[role];
  if (ea.wroteSettings) return;
  const lines = [`TRSET|1|${ea.revision}`];
  // Numbers come back with 8 decimals, as from the EAs' DoubleToString, and text as it is
  const isNumber = (name, value) => (name.endsWith('Lots') || /Multiplier$|Pips$/.test(name)) && value !== '' && Number.isFinite(Number(value));
  for (const [name, value] of Object.entries(ea.values)) lines.push(`${name}=${isNumber(name, value) ? Number(value).toFixed(8) : value}`);
  lines.push(`END|${ea.revision}`, '');
  writeAtomic(paths(account, role, 'settings'), lines.join('\n'));
  ea.wroteSettings = true;
}

function statusLines(account, role, ea, status, badge, level) {
  const equity = account.balance + account.equityDrift;
  return [
    'TRSTATUS|1',
    `role=${role}`,
    ...(account.platform === 'ctrader' ? ['platform=ctrader'] : []),
    `version=${version}`,
    `time=${nowGmt()}`,
    'running=1',
    'followsApp=1',
    `rev=${ea.revision}`,
    `configError=${ea.error}`,
    `status=${status}`,
    `badge=${badge}`,
    `level=${level}`,
    `login=${account.login}`,
    `server=${account.server}`,
    `company=${account.company}`,
    `name=${account.holder}`,
    `tradeMode=${account.mode}`,
    'hedging=1',
    'connected=1',
    `algoAllowed=${account.algoOff ? 0 : 1}`,
    `currency=${account.currency}`,
    `balance=${account.balance.toFixed(2)}`,
    `equity=${equity.toFixed(2)}`,
    `dataPath=${account.dataPath}`,
  ];
}

const SYMBOLS = [['EURUSD', 1.0842], ['XAUUSD', 2384.15], ['GBPUSD', 1.2711], ['US30', 39120.5], ['USDJPY', 151.42]];
let nextId = 88000100;

function openSenderTrade(ea) {
  const [symbol, price] = SYMBOLS[Math.floor(Math.random() * SYMBOLS.length)];
  const type = Math.random() < 0.5 ? 0 : 1;
  const distance = price * 0.002;
  ea.trades.push({
    id: String(nextId++), symbol, type, volume: [0.1, 0.25, 0.5, 1][Math.floor(Math.random() * 4)], price,
    sl: type === 0 ? price - distance : price + distance, tp: type === 0 ? price + 2 * distance : price - 2 * distance, offeredAt: nowGmt(),
  });
}

function runSender(account) {
  const ea = account.ea.sender;
  checkSettings(account, 'sender');
  writeSettingsInForce(account, 'sender');

  if (ea.trades.length === 0) {
    openSenderTrade(ea);
    openSenderTrade(ea);
  } else if (!staticTrades) {
    if (Math.random() < 0.015 && ea.trades.length < 5) openSenderTrade(ea);
    if (Math.random() < 0.01 && ea.trades.length > 1) ea.trades.shift();
  }

  let status = 'Connected; receivers can copy';
  let badge = 'Live';
  let level = 0;
  if (ea.idleReason) {
    status = ea.idleReason;
    badge = 'Idle';
    level = 3;
    ea.published = 0;
  } else {
    ea.published = ea.trades.length;
    const time = nowGmt();
    for (const channel of ea.values.Channel.split(/[,;]/).map((c) => c.trim()).filter(Boolean)) {
      const sequence = ++ea.sequence;
      const lines = [`HDR|2|${channel}|${sequence}|${time}|1|${account.login}|${account.balance.toFixed(2)}|${account.balance.toFixed(2)}|${account.currency}|0`];
      for (const trade of ea.trades) {
        lines.push(`ITEM|${trade.id}|${trade.symbol}|${trade.type}|${trade.volume.toFixed(8)}|${trade.volume.toFixed(8)}|${trade.price.toFixed(8)}|${trade.sl.toFixed(8)}|${trade.tp.toFixed(8)}|${time - trade.offeredAt}|0|c:`);
      }
      lines.push(`END|${sequence}`, '');
      writeAtomic(join(shared, `${channel}.txt`), lines.join('\n'));
    }
  }

  const lines = statusLines(account, 'sender', ea, status, badge, level);
  lines.push(`channel=${ea.values.Channel}`, `published=${ea.published}`, 'heldWaiting=0', 'heldExisting=0', 'writeFailures=0', 'warning=', 'END', '');
  writeAtomic(paths(account, 'sender', 'status'), lines.join('\n'));
}

function readSnapshot(channel) {
  const text = readText(join(shared, `${channel}.txt`));
  if (!text) return null;
  const items = [];
  let header = null;
  let end = null;
  for (const raw of text.split('\n')) {
    const f = raw.trimEnd().split('|');
    if (f[0] === 'HDR') header = { sequence: f[3], time: Number(f[4]), ready: f[5] === '1', login: f[6], equity: Number(f[8]) };
    else if (f[0] === 'END') end = f[1];
    else if (f[0] === 'ITEM') items.push({ id: f[1], symbol: f[2], type: Number(f[3]), volume: Number(f[4]), price: Number(f[6]), sl: Number(f[7]), tp: Number(f[8]), age: Number(f[9]) });
  }
  return header && header.sequence === end ? { ...header, items } : null;
}

function copyLots(values, sender, item, account) {
  switch (values.LotSizing) {
    case '0': return Number(values.FixedLotSize);
    case '2': return item.volume * (account.balance / (sender.equity || 1)) * Number(values.RiskFactor);
    case '6':
    case '7': return Math.max(0.01, (account.balance * Number(values.CashRiskPercent)) / 100 / 1000);
    default:  return item.volume * Number(values.LotSizeMultiplier);
  }
}

function runReceiver(account) {
  const ea = account.ea.receiver;
  checkSettings(account, 'receiver');
  writeSettingsInForce(account, 'receiver');

  // Copies belong to a channel, like the magic number of the real thing. Those of another
  // channel stay open and are left alone.
  const channel = ea.values.Channel;
  const copies = channel ? (ea.copies[channel] ??= {}) : (ea.copies[ea.lastChannel] ?? {});
  if (channel) ea.lastChannel = channel;

  let status;
  let badge;
  let level;
  let snapshot = null;
  if (ea.idleReason) {
    [status, badge, level] = [ea.idleReason, 'Idle', 3];
  } else if (account.algoOff) {
    [status, badge, level] = ['Paused: Algo Trading is turned off in the terminal', 'Paused', 1];
  } else {
    snapshot = readSnapshot(channel);
    if (!snapshot) [status, badge, level] = [`Waiting for a sender on channel "${channel}"`, 'Waiting', 1];
    else if (nowGmt() - snapshot.time > Number(ea.values.MaxHeartbeatAgeSeconds)) [status, badge, level] = ["Paused: the sender hasn't updated for a while", 'Paused', 1];
    else if (!snapshot.ready) [status, badge, level] = ['Paused: the sender is disconnected, starting up or stopped', 'Paused', 1];
    else [status, badge, level] = [`Copying trades from #${snapshot.login}`, 'Copying', 0];
  }

  if (level === 0) {
    const ids = new Set(snapshot.items.map((item) => item.id));
    for (const id of Object.keys(copies)) {
      if (!ids.has(id)) {
        account.closedToday += copies[id].profit;
        ea.lastAction = `${new Date().toTimeString().slice(0, 8)}  Closing position #${copies[id].ticket} because the sender's trade has closed`;
        delete copies[id];
      }
    }
    for (const item of snapshot.items) {
      const key = `${channel}:${item.id}`;
      if (copies[item.id] || ea.done.has(key)) continue;
      ea.done.add(key);
      if (ea.linkedAt > 0 && snapshot.time - item.age < ea.linkedAt) {
        ea.lastAction = `${new Date().toTimeString().slice(0, 8)}  Not copying sender trade ${item.id}: it was open before this receiver was connected in the app`;
        continue;
      }
      if (ea.values.IgnoreNewEntrySignals === 'true') {
        ea.lastAction = `${new Date().toTimeString().slice(0, 8)}  Ignoring new sender trade ${item.id} (IgnoreNewEntrySignals)`;
        continue;
      }
      const volume = Math.round(copyLots(ea.values, snapshot, item, account) * 100) / 100;
      copies[item.id] = { ticket: String(nextId++ + 4000000), senderId: item.id, symbol: item.symbol, type: item.type, volume, price: item.price, sl: item.sl, tp: item.tp, profit: 0 };
      ea.lastAction = `${new Date().toTimeString().slice(0, 8)}  Copied sender trade ${item.id}: ${volume} lots ${item.symbol}`;
    }
  }

  let open = 0;
  for (const copy of Object.values(copies)) {
    copy.profit += (Math.random() - 0.47) * 8 * copy.volume;
    open += copy.profit;
  }
  account.equityDrift = open;

  const lines = statusLines(account, 'receiver', ea, status, badge, level);
  lines.push(
    `channel=${channel}`, 'magic=100000001', `senderLogin=${snapshot?.login ?? 0}`, `senderTime=${snapshot?.time ?? 0}`, `senderItems=${snapshot?.items.length ?? 0}`,
    `copies=${Object.keys(copies).length}`, `openPnl=${open.toFixed(2)}`, `closedToday=${account.closedToday.toFixed(2)}`, 'halted=0', `lastAction=${ea.lastAction}`,
  );
  for (const c of Object.values(copies)) {
    lines.push(`copy=${c.ticket}|${c.senderId}|${c.symbol}|${c.type}|${c.volume.toFixed(2)}|${c.price.toFixed(8)}|${c.sl.toFixed(8)}|${c.tp.toFixed(8)}|${c.profit.toFixed(2)}`);
  }
  lines.push('END', '');
  writeAtomic(paths(account, 'receiver', 'status'), lines.join('\n'));
}

const pendingAttach = new Map();

function tick() {
  let runningChanged = false;
  for (const account of ACCOUNTS) {
    for (const role of ['sender', 'receiver']) {
      if (account.ea[role]) continue;
      if (account.platform === 'ctrader' && role === 'sender') continue;
      if (account.attached.includes(role)) {
        attachEa(account, role);
        continue;
      }
      if (readText(paths(account, role, 'cfg')) === null) continue;

      // The app has given this account a role: "attach" the EA shortly
      const id = `${account.key}.${role}`;
      if (!pendingAttach.has(id)) pendingAttach.set(id, Date.now() + attachAfter * 1000);
      if (Date.now() >= pendingAttach.get(id)) {
        attachEa(account, role);
        if (!account.running && account.installPath) {
          account.running = true;
          runningChanged = true;
        }
      }
    }
    if (account.ea.sender) runSender(account);
    if (account.ea.receiver) runReceiver(account);
  }
  if (runningChanged) writeRunning();
}

writeRunning();
setInterval(tick, 1000);
tick();
console.log(`Simulating ${ACCOUNTS.filter((account) => account.installPath).length} terminals and a cTrader account in ${root}`);
