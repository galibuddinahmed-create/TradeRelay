// The app's working part: reads the terminals and the files the EAs write, works out the
// state of every account, and writes the settings files the EAs read.
//
// It only ever writes to Common\Files\TradeRelay\app, never the channel files that
// receivers copy from. Installing the EAs and opening a terminal happen only on request.
//
// cTrader accounts have no terminal the app can find: they appear once the TradeRelay
// Receiver cBot runs in cTrader and writes its status beside the EAs'.

import { spawn } from 'node:child_process';
import { promises as fs } from 'node:fs';
import { dirname, join } from 'node:path';
import {
  ONLINE_SECONDS, accountKey, appFileName, defaultChannel, formatConfig, isValidChannel, parseAppFileName,
  parseChannels, parseConfig, parseSnapshotTrades, parseStatus, platformOfKey, type ConfigFile,
} from '../shared/protocol';
import { MANAGED_BY_CANVAS, defaultsOf, normaliseValues, validateAll } from '../shared/settings';
import { connectionProblem, deriveLinks } from '../shared/topology';
import type { Account, ActionResult, AppState, ConnectRequest, EaStatus, Platform, Role, RoleState, SettingValues, Terminal } from '../shared/types';
import { hashBundledEAs, scanTerminals } from './terminals';

export interface ServiceOptions {
  terminalRoot: string;          // MetaQuotes\Terminal
  storePath: string;             // the app's own settings: layout and nicknames
  bundledFolder: string;         // the EAs and the cTrader cBot this app ships with
  programFiles: string[];
  listRunningExes: () => Promise<string[]>;
  listRegisteredFolders: () => Promise<string[]>;
  openPath?: (path: string) => Promise<string>;   // opens a file with its program: "" if it did, else why not
  sandbox: boolean;
  now?: () => number;            // seconds, GMT
}

export const CTRADER_BOT_FILE = 'TradeRelay Receiver.algo';

// How long a cTrader account the app isn't managing stays on the canvas after its cBot last
// ran. There's no terminal to say whether the account is still in use.
const CTRADER_KEPT_SECONDS = 30 * 86400;

interface Store {
  positions: Record<string, { x: number; y: number }>;
  nicknames: Record<string, string>;
}

const SCAN_EVERY_MS = 15000;
const PROCESSES_EVERY_MS = 10000;

async function readText(path: string): Promise<string | null> {
  try {
    return await fs.readFile(path, 'utf8');
  } catch {
    return null;
  }
}

// Writes to a temporary file and moves it into place, so that an EA never sees it
// half-written. An EA reading the old file at that moment blocks the move, so try again.
async function writeAtomically(path: string, content: string): Promise<void> {
  await fs.mkdir(dirname(path), { recursive: true });
  const temp = `${path}.${process.pid}.tmp`;
  await fs.writeFile(temp, content, 'utf8');
  for (let attempt = 0; ; attempt++) {
    try {
      await fs.rename(temp, path);
      return;
    } catch (error) {
      if (attempt >= 20) {
        await fs.rm(temp, { force: true });
        throw error;
      }
      await new Promise((resolve) => setTimeout(resolve, 50));
    }
  }
}

function brokerFromTerminalName(name: string): string {
  return name.replace(/\s*(MetaTrader\s*5|MT5(\s*Terminal)?|Terminal)\s*/gi, ' ').trim() || name;
}

// From the server name, until an EA reports it. Many servers' names don't say.
function guessTradeMode(server: string): Account['tradeMode'] {
  if (/demo/i.test(server)) return 'demo';
  if (/real|live/i.test(server)) return 'real';
  return '';
}

export class Service {
  private store: Store = { positions: {}, nicknames: {} };
  private terminals: Terminal[] = [];
  private runningExes = new Set<string>();
  private registeredFolders: string[] = [];
  private bundledHashes: Record<string, string> | null = null;
  private bundledVersion = '';
  private bundledCtraderBot = false;
  private lastScan = 0;
  private lastProcesses = 0;
  private scanError = '';
  private state: AppState;

  constructor(private readonly options: ServiceOptions) {
    this.state = {
      accounts: [], links: [], bundledVersion: '', bundledCtraderBot: false, sharedFolder: this.appFolder, sharedFolderOk: false,
      sandbox: options.sandbox, scanError: '',
    };
  }

  private get now(): number {
    return this.options.now ? this.options.now() : Math.floor(Date.now() / 1000);
  }

  private get sharedFolder(): string {
    return join(this.options.terminalRoot, 'Common', 'Files', 'TradeRelay');
  }

  private get appFolder(): string {
    return join(this.sharedFolder, 'app');
  }

  async start(): Promise<void> {
    const saved = await readText(this.options.storePath);
    if (saved) {
      try {
        this.store = { ...this.store, ...JSON.parse(saved) };
      } catch {
        // Only the layout and nicknames: start again
      }
    }

    this.bundledHashes = await hashBundledEAs(this.options.bundledFolder);
    const common = await readText(join(this.options.bundledFolder, 'TradeRelayCommon.mqh'));
    this.bundledVersion = common?.match(/#define\s+TR_VERSION\s+"([^"]+)"/)?.[1] ?? '';
    this.bundledCtraderBot = await fs.stat(join(this.options.bundledFolder, CTRADER_BOT_FILE)).then((stat) => stat.isFile(), () => false);
    this.registeredFolders = await this.options.listRegisteredFolders();
    await this.refresh(true);
  }

  getState(): AppState {
    return this.state;
  }

  // Reads everything again. The terminals and processes change rarely, and take longer
  // to look at, so only every so often unless forced.
  async refresh(force = false): Promise<AppState> {
    const clock = Date.now();
    if (force || clock - this.lastProcesses >= PROCESSES_EVERY_MS) {
      this.lastProcesses = clock;
      const exes = await this.options.listRunningExes();
      this.runningExes = new Set(exes.map((exe) => dirname(exe).toLowerCase()));
    }
    if (force || clock - this.lastScan >= SCAN_EVERY_MS) {
      this.lastScan = clock;
      try {
        const running = [...this.runningExes];
        this.terminals = await scanTerminals(this.options.terminalRoot, [...this.registeredFolders, ...running], this.options.programFiles, this.bundledHashes);
        this.scanError = '';
      } catch (error) {
        this.scanError = String(error);
      }
    }
    for (const terminal of this.terminals) {
      terminal.running = this.runningExes.has(terminal.installPath.toLowerCase());
    }

    this.state = await this.buildState();
    return this.state;
  }

  private async buildState(): Promise<AppState> {
    let fileNames: string[] = [];
    let sharedFolderOk = true;
    try {
      fileNames = await fs.readdir(this.appFolder);
    } catch {
      sharedFolderOk = false;
    }

    const keys = new Set<string>();
    for (const fileName of fileNames) {
      const parsed = parseAppFileName(fileName);
      if (parsed) keys.add(parsed.key);
    }

    const statuses = new Map<string, EaStatus>();
    const configs = new Map<string, ConfigFile>();
    const inForce = new Map<string, ConfigFile>();
    await Promise.all(fileNames.map(async (fileName) => {
      const parsed = parseAppFileName(fileName);
      if (!parsed) return;
      const text = await readText(join(this.appFolder, fileName));
      if (text === null) return;
      const id = `${parsed.key}.${parsed.role}`;
      if (parsed.kind === 'status') {
        const status = parseStatus(text);
        if (status) statuses.set(id, status);
      } else if (parsed.kind === 'cfg') {
        const config = parseConfig(text);
        if (config) configs.set(id, config);
      } else {
        const config = parseConfig(text, 'TRSET');
        if (config) inForce.set(id, config);
      }
    }));

    const isOnline = (status?: EaStatus) => !!status && status.running && this.now - status.time <= ONLINE_SECONDS;

    // Which terminal each account is in: where its EA is running, else where the
    // terminal last logged in
    const terminalOfKey = new Map<string, Terminal>();
    const samePath = (a: string, b: string) => a.replace(/[\\/]+$/, '').toLowerCase() === b.replace(/[\\/]+$/, '').toLowerCase();
    const liveTerminals = new Set<string>();
    for (const [id, status] of statuses) {
      if (!isOnline(status)) continue;
      const terminal = this.terminals.find((t) => samePath(t.dataPath, status.dataPath));
      if (terminal) {
        terminalOfKey.set(id.replace(/\.(sender|receiver)$/, ''), terminal);
        liveTerminals.add(terminal.id);
        terminal.running = true;   // sooner than the next look at the running processes
      }
    }
    for (const terminal of this.terminals) {
      if (liveTerminals.has(terminal.id) || !terminal.login || !terminal.server) continue;
      const key = accountKey(terminal.login, terminal.server);
      if (!terminalOfKey.has(key)) terminalOfKey.set(key, terminal);
    }
    for (const key of terminalOfKey.keys()) keys.add(key);

    const accounts: Account[] = [];
    for (const key of keys) {
      const platform = platformOfKey(key);
      const sender = await this.buildRole(key, 'sender', platform, statuses, configs, inForce, isOnline);
      const receiver = await this.buildRole(key, 'receiver', platform, statuses, configs, inForce, isOnline);
      const terminal = terminalOfKey.get(key);

      // Files left over from an account no terminal is using, and which the app isn't managing.
      // A cTrader account has no terminal, so it stays a while after its cBot last ran.
      const recentCtrader = platform === 'ctrader' && !!receiver.status && this.now - receiver.status.time <= CTRADER_KEPT_SECONDS;
      if (!terminal && !recentCtrader && !sender.fromApp && !receiver.fromApp && !sender.online && !receiver.online) continue;

      const status = (sender.online ? sender.status : undefined) ?? (receiver.online ? receiver.status : undefined) ?? sender.status ?? receiver.status;
      const separator = key.indexOf('_');
      const login = status?.login || key.slice(0, separator);
      const server = status?.server || terminal?.server || key.slice(separator + 1);

      accounts.push({
        key,
        platform,
        login,
        server,
        broker: terminal ? brokerFromTerminalName(terminal.name) : status?.company || server.replace(/^cTrader-/, ''),
        holder: status?.name ?? '',
        nickname: this.store.nicknames[key] ?? '',
        tradeMode: status?.tradeMode || guessTradeMode(server),
        terminal,
        position: this.store.positions[key],
        currency: status?.currency ?? '',
        balance: status ? status.balance : undefined,
        equity: status ? status.equity : undefined,
        sender,
        receiver,
      });
    }
    accounts.sort((a, b) => a.broker.localeCompare(b.broker) || a.login.localeCompare(b.login));

    return {
      accounts,
      links: deriveLinks(accounts),
      bundledVersion: this.bundledVersion,
      bundledCtraderBot: this.bundledCtraderBot,
      sharedFolder: this.appFolder,
      sharedFolderOk,
      sandbox: this.options.sandbox,
      scanError: this.scanError,
    };
  }

  private async buildRole(
    key: string,
    role: Role,
    platform: Platform,
    statuses: Map<string, EaStatus>,
    configs: Map<string, ConfigFile>,
    inForce: Map<string, ConfigFile>,
    isOnline: (status?: EaStatus) => boolean,
  ): Promise<RoleState> {
    const id = `${key}.${role}`;
    const status = statuses.get(id);
    const online = isOnline(status);
    const ignoresApp = online && status?.followsApp === false;
    const config = ignoresApp ? undefined : configs.get(id);
    const reported = inForce.get(id);

    const values = normaliseValues(role, config?.values ?? reported?.values ?? defaultsOf(role, platform), platform);
    const known = !!config || online;
    const channels = !known ? [] : role === 'sender' ? parseChannels(values.Channel) : values.Channel ? [values.Channel] : [];

    let sync: RoleState['sync'] = 'none';
    if (ignoresApp) sync = 'inputs';
    else if (config && !online) sync = 'waiting';
    else if (config && status?.configError) sync = 'error';
    else if (config) sync = status?.revision === config.revision ? 'applied' : 'applying';

    let trades: RoleState['trades'] = [];
    if (role === 'sender' && online && channels[0]) {
      const snapshot = await readText(join(this.sharedFolder, `${channels[0]}.txt`));
      if (snapshot) trades = parseSnapshotTrades(snapshot);
    }

    return {
      role,
      online,
      stopped: !!status && !status.running,
      status,
      values,
      fromApp: !!config,
      revision: config?.revision ?? 0,
      linkedAt: config?.linkedAt ?? 0,
      sync,
      channels,
      trades,
    };
  }

  private account(key: string): Account | undefined {
    return this.state.accounts.find((account) => account.key === key);
  }

  private async writeConfig(key: string, role: Role, values: SettingValues, linkedAt: number): Promise<void> {
    const current = parseConfig((await readText(join(this.appFolder, appFileName(key, role, 'cfg')))) ?? '');
    const revision = (current?.revision ?? 0) + 1;
    await writeAtomically(join(this.appFolder, appFileName(key, role, 'cfg')), formatConfig({ revision, linkedAt, values }));
  }

  // The channel a sender should use: its own if no other sender has it, else a new one
  private senderChannel(sender: Account): string {
    const others = this.state.accounts.filter((account) => account.key !== sender.key).flatMap((account) => account.sender.channels);
    const own = sender.sender.channels.find((channel) => !others.includes(channel));
    if (own) return own;

    const base = defaultChannel(sender.login);
    if (!others.includes(base)) return base;
    return `${base.slice(0, 26)}-${sender.key.length}${sender.server.length}`;
  }

  async connect(request: ConnectRequest): Promise<ActionResult> {
    await this.refresh();
    const sender = this.account(request.senderKey);
    const receiver = this.account(request.receiverKey);
    if (!sender || !receiver) return { ok: false, error: "That account isn't available any more." };

    const problem = connectionProblem(request.senderKey, request.receiverKey, this.state.links);
    if (problem) return { ok: false, error: problem };

    if (sender.sender.sync === 'inputs' || receiver.receiver.sync === 'inputs') {
      return { ok: false, error: "That account's EA has UseAppSettings turned off, so the app can't change it." };
    }

    try {
      const channel = this.senderChannel(sender);
      if (!isValidChannel(channel)) return { ok: false, error: `The channel name ${channel} isn't valid.` };

      // The sender keeps the rest of the settings it has now, whether from the app or from its inputs
      if (!sender.sender.fromApp || !sender.sender.channels.includes(channel)) {
        const channels = sender.sender.channels.includes(channel) ? sender.sender.values.Channel : channel;
        await this.writeConfig(sender.key, 'sender', { ...sender.sender.values, Channel: channels }, 0);
      }

      const linkedAt = request.copyOpenTrades ? 0 : this.now;
      await this.writeConfig(receiver.key, 'receiver', { ...receiver.receiver.values, Channel: channel }, linkedAt);
      await this.refresh();
      return { ok: true };
    } catch (error) {
      return { ok: false, error: `Couldn't write the settings: ${String(error)}` };
    }
  }

  // The receiver goes idle. Its open copies stay open, and it takes them up again if it
  // is connected to the same sender. The sender keeps its channel, for the same reason.
  async disconnect(receiverKey: string): Promise<ActionResult> {
    await this.refresh();
    const receiver = this.account(receiverKey);
    if (!receiver) return { ok: false, error: "That account isn't available any more." };
    if (receiver.receiver.sync === 'inputs') {
      return { ok: false, error: "That account's EA has UseAppSettings turned off, so the app can't change it." };
    }

    try {
      await this.writeConfig(receiverKey, 'receiver', { ...receiver.receiver.values, Channel: '' }, 0);
      await this.refresh();
      return { ok: true };
    } catch (error) {
      return { ok: false, error: `Couldn't write the settings: ${String(error)}` };
    }
  }

  async saveSettings(key: string, role: Role, values: SettingValues): Promise<ActionResult> {
    await this.refresh();
    const account = this.account(key);
    if (!account) return { ok: false, error: "That account isn't available any more." };

    const state = account[role];
    if (state.sync === 'inputs') return { ok: false, error: "This EA has UseAppSettings turned off, so the app can't change it." };

    const merged = normaliseValues(role, { ...state.values, ...values }, account.platform);
    for (const name of MANAGED_BY_CANVAS) merged[name] = state.values[name];

    const errors = Object.entries(validateAll(role, merged, account.platform));
    if (errors.length) return { ok: false, error: `${errors[0][0]}: ${errors[0][1]}` };

    try {
      await this.writeConfig(key, role, merged, state.linkedAt);
      await this.refresh();
      return { ok: true };
    } catch (error) {
      return { ok: false, error: `Couldn't write the settings: ${String(error)}` };
    }
  }

  // Pausing stops new trades being copied. Existing copies are still managed, as with
  // IgnoreNewEntrySignals on the EA, and a trade opened while paused stays uncopied.
  async setPaused(keys: string[], paused: boolean): Promise<ActionResult> {
    await this.refresh();
    try {
      for (const key of keys) {
        const account = this.account(key);
        if (!account || account.receiver.sync === 'inputs') continue;
        await this.writeConfig(key, 'receiver', { ...account.receiver.values, IgnoreNewEntrySignals: paused ? 'true' : 'false' }, account.receiver.linkedAt);
      }
      await this.refresh();
      return { ok: true };
    } catch (error) {
      return { ok: false, error: `Couldn't write the settings: ${String(error)}` };
    }
  }

  private async saveStore(): Promise<void> {
    await writeAtomically(this.options.storePath, JSON.stringify(this.store, null, 2));
  }

  async setPosition(key: string, x: number, y: number): Promise<void> {
    this.store.positions[key] = { x: Math.round(x), y: Math.round(y) };
    await this.saveStore();
  }

  async clearPositions(): Promise<void> {
    this.store.positions = {};
    await this.saveStore();
    await this.refresh();
  }

  async setNickname(key: string, nickname: string): Promise<void> {
    const trimmed = nickname.trim().slice(0, 60);
    if (trimmed) this.store.nicknames[key] = trimmed;
    else delete this.store.nicknames[key];
    await this.saveStore();
    await this.refresh();
  }

  // As install.ps1: copies the EAs into MQL5\Experts\TradeRelay. An EA already on a chart
  // restarts with the new version.
  async installEAs(terminalIds: string[]): Promise<ActionResult> {
    const files = await fs.readdir(this.options.bundledFolder).catch(() => [] as string[]);
    const toCopy = files.filter((file) => /\.(ex5|mq5|mqh)$/i.test(file));
    if (!toCopy.some((file) => /\.ex5$/i.test(file))) {
      return { ok: false, error: 'This copy of the app has no compiled EAs. Run scripts\\build.ps1 first.' };
    }

    const failures: string[] = [];
    for (const id of terminalIds) {
      const terminal = this.terminals.find((t) => t.id === id);
      if (!terminal) continue;
      try {
        const target = join(terminal.mql5Path, 'Experts', 'TradeRelay');
        await fs.mkdir(target, { recursive: true });
        for (const file of toCopy) await fs.copyFile(join(this.options.bundledFolder, file), join(target, file));
      } catch (error) {
        failures.push(`${terminal.name}: ${String(error)}`);
      }
    }

    await this.refresh(true);
    return failures.length ? { ok: false, error: failures.join('\n') } : { ok: true };
  }

  // Opens the cBot's .algo file, which cTrader installs when it opens it
  async installCtraderBot(): Promise<ActionResult> {
    if (!this.bundledCtraderBot) return { ok: false, error: 'This copy of the app has no cTrader cBot. Run scripts\\build.ps1 first.' };
    if (this.options.sandbox || !this.options.openPath) return { ok: false, error: 'cTrader is simulated here, so there is nothing to install it in.' };

    const error = await this.options.openPath(join(this.options.bundledFolder, CTRADER_BOT_FILE));
    return error ? { ok: false, error: `Couldn't open the cBot: ${error}. Is cTrader installed?` } : { ok: true };
  }

  async openTerminal(terminalId: string): Promise<ActionResult> {
    const terminal = this.terminals.find((t) => t.id === terminalId);
    if (!terminal?.installPath) return { ok: false, error: "This terminal's install folder isn't known." };
    if (this.options.sandbox) return { ok: false, error: 'Terminals are simulated here, so there is nothing to open.' };

    try {
      const child = spawn(join(terminal.installPath, 'terminal64.exe'), terminal.portable ? ['/portable'] : [], { detached: true, stdio: 'ignore' });
      child.on('error', () => undefined);
      child.unref();
      return { ok: true };
    } catch (error) {
      return { ok: false, error: String(error) };
    }
  }
}
