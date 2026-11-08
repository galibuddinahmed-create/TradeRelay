// The state the app's main process shares with its window

export type Role = 'sender' | 'receiver';
export type Platform = 'mt5' | 'ctrader';
export type SettingType = 'string' | 'int' | 'long' | 'double' | 'bool' | 'color' | 'datetime' | 'enum';
export type SettingValues = Record<string, string>;

export interface SettingOption {
  value: string;
  label: string;
}

export interface Setting {
  name: string;
  type: SettingType;
  default: string;
  label: string;
  enumType?: string;
  options?: SettingOption[];
  platform?: Platform;      // only this platform has it, e.g. the cTrader receiver's email address
}

export interface SettingGroup {
  title: string;
  settings: Setting[];
}

export type Schema = Record<Role, { groups: SettingGroup[] }>;

// A trade copied on a receiver
export interface CopyTrade {
  ticket: string;
  senderId: string;
  symbol: string;
  type: number;
  volume: number;
  price: number;
  sl: number;
  tp: number;
  profit: number;
}

// A trade published by a sender. A signal age of -1 means receivers won't open it.
export interface SenderTrade {
  id: string;
  symbol: string;
  type: number;
  volume: number;
  price: number;
  sl: number;
  tp: number;
  signalAge: number;
}

// The .status file of an EA, or of the cTrader cBot
export interface EaStatus {
  role: Role;
  platform: Platform;
  version: string;
  time: number;
  running: boolean;
  followsApp: boolean;
  revision: number;
  configError: string;
  status: string;
  badge: string;
  level: number;
  login: string;
  server: string;
  company: string;
  name: string;
  tradeMode: 'demo' | 'contest' | 'real' | '';
  hedging: boolean;
  connected: boolean;
  algoAllowed: boolean;
  currency: string;
  balance: number;
  equity: number;
  dataPath: string;
  channel: string;
  // Sender
  published: number;
  heldWaiting: number;
  heldExisting: number;
  writeFailures: number;
  warning: string;
  // Receiver
  magic: string;
  senderLogin: string;
  senderTime: number;
  senderItems: number;
  copies: number;
  openPnl: number;
  closedToday: number;
  halted: boolean;
  lastAction: string;
  copyTrades: CopyTrade[];
}

export type SyncState =
  | 'none'      // the app has no settings for this role
  | 'waiting'   // written, but no EA is running to take them up
  | 'applying'  // written, and the running EA hasn't taken them up yet
  | 'applied'   // the running EA is using them
  | 'error'     // the running EA can't use them
  | 'inputs';   // the running EA is set to ignore the app

export interface RoleState {
  role: Role;
  online: boolean;          // the EA is attached and reporting
  stopped: boolean;         // the EA was removed from its chart
  status?: EaStatus;
  values: SettingValues;    // what the EA should use: the app's settings, else what it reports, else the defaults
  fromApp: boolean;         // values come from the app's settings file
  revision: number;
  linkedAt: number;
  sync: SyncState;
  channels: string[];
  trades: SenderTrade[];    // senders only
}

export type EaInstallState = 'none' | 'outdated' | 'current' | 'unknown';

export interface Terminal {
  id: string;               // data folder name, or the install folder for a portable terminal
  name: string;             // install folder name
  dataPath: string;
  installPath: string;
  mql5Path: string;
  portable: boolean;
  running: boolean;
  eaInstall: EaInstallState;
  login: string;
  server: string;
}

export interface Account {
  key: string;              // <login>_<server>, where a cTrader account's server is cTrader-<broker>
  platform: Platform;       // cTrader accounts only receive
  login: string;
  server: string;
  broker: string;           // company name, else from the terminal's name
  holder: string;
  nickname: string;
  tradeMode: 'demo' | 'contest' | 'real' | '';
  terminal?: Terminal;
  position?: { x: number; y: number };
  currency: string;
  balance?: number;
  equity?: number;
  sender: RoleState;
  receiver: RoleState;
}

export interface Link {
  senderKey: string;
  receiverKey: string;
  channel: string;
}

export interface AppState {
  accounts: Account[];
  links: Link[];
  bundledVersion: string;
  bundledCtraderBot: boolean;   // this app has the cTrader cBot to install
  sharedFolder: string;
  sharedFolderOk: boolean;
  sandbox: boolean;
  scanError: string;
}

export interface ConnectRequest {
  senderKey: string;
  receiverKey: string;
  copyOpenTrades: boolean;
}

export interface ActionResult {
  ok: boolean;
  error?: string;
}

export interface TradeRelayApi {
  getState(): Promise<AppState>;
  onState(listener: (state: AppState) => void): () => void;
  connect(request: ConnectRequest): Promise<ActionResult>;
  disconnect(receiverKey: string): Promise<ActionResult>;
  saveSettings(key: string, role: Role, values: SettingValues): Promise<ActionResult>;
  setPaused(keys: string[], paused: boolean): Promise<ActionResult>;
  setPosition(key: string, x: number, y: number): Promise<void>;
  clearPositions(): Promise<void>;
  setNickname(key: string, nickname: string): Promise<void>;
  installEAs(terminalIds: string[]): Promise<ActionResult>;
  installCtraderBot(): Promise<ActionResult>;
  openTerminal(terminalId: string): Promise<ActionResult>;
}

declare global {
  interface Window {
    traderelay: TradeRelayApi;
  }
}
