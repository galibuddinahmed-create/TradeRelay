import { useEffect, useState } from 'react';
import type { riskyChangeNotes } from '../shared/settings';
import type { Account, AppState, Link, Role, SettingValues } from '../shared/types';
import { StatusBadge, TradeModeTag } from './AccountNode';
import { SettingsPanel } from './SettingsPanel';
import {
  accountPlace, agentName, displayName, eaName, formatMoney, formatPrice, formatSigned, isBuyType, isReceiver, isSender, plural, pnlClass, roleSummary, rolesInUse,
  tradeTypeName,
} from './view';

interface Props {
  state: AppState;
  account: Account;
  onClose: () => void;
  onSelectAccount: (key: string) => void;
  onDisconnect: (receiverKey: string) => void;
  onSetPaused: (key: string, paused: boolean) => void;
  onApply: (role: Role, values: SettingValues, notes: ReturnType<typeof riskyChangeNotes>) => Promise<boolean>;
  onInstall: (terminalIds: string[]) => void;
  onInstallCtraderBot: () => void;
  onOpenTerminal: (terminalId: string) => void;
}

type Tab = 'overview' | Role;

// A cTrader account only ever receives, through the cBot
function CtraderSetup({ onInstallCtraderBot }: Pick<Props, 'onInstallCtraderBot'>) {
  return (
    <div className="setup">
      <h3>Start the receiver in cTrader</h3>
      <ol>
        <li>
          <div>
            <strong>Install the TradeRelay Receiver cBot</strong>
            <p>cTrader opens it and adds it to its cBots. Skip this if it’s there already.</p>
          </div>
          <button className="button" onClick={onInstallCtraderBot}>Install</button>
        </li>
        <li>
          <div>
            <strong>Start it on a chart</strong>
            <p>In cTrader, add an instance of TradeRelay Receiver on any chart, allow it full access when cTrader asks, and start it. It picks up its settings from here by itself. Leave cTrader open while it copies.</p>
          </div>
        </li>
      </ol>
    </div>
  );
}

function SetupSteps({ account, role, onInstall, onOpenTerminal, onInstallCtraderBot }: { account: Account; role: Role } & Pick<Props, 'onInstall' | 'onOpenTerminal' | 'onInstallCtraderBot'>) {
  if (account.platform === 'ctrader') return <CtraderSetup onInstallCtraderBot={onInstallCtraderBot} />;
  const terminal = account.terminal;
  if (!terminal) {
    return (
      <div className="setup">
        <h3>Log in to this account</h3>
        <p>No terminal on this PC is logged in to #{account.login} on {account.server}. Log in to it in MetaTrader 5, and the app will find it.</p>
      </div>
    );
  }

  const needsInstall = terminal.eaInstall === 'none' || terminal.eaInstall === 'outdated';
  const steps = [
    {
      done: !needsInstall,
      title: needsInstall ? (terminal.eaInstall === 'none' ? 'Install the EAs in this terminal' : 'Update the EAs in this terminal') : 'EAs installed',
      detail: terminal.eaInstall === 'outdated' ? 'The EAs in this terminal are a different version from this app, and older ones can’t talk to it. An EA already on a chart restarts with the new version.' : undefined,
      action: needsInstall ? <button className="button" onClick={() => onInstall([terminal.id])}>{terminal.eaInstall === 'none' ? 'Install' : 'Update'}</button> : null,
    },
    {
      done: terminal.running,
      title: terminal.running ? `${terminal.name} is running` : `Open ${terminal.name}`,
      action: !terminal.running ? <button className="button" onClick={() => onOpenTerminal(terminal.id)}>Open</button> : null,
    },
    {
      done: false,
      title: `Attach ${eaName(role)}`,
      detail: `In the terminal, open Navigator → Expert Advisors → TradeRelay, drag ${eaName(role)} onto any chart${role === 'receiver' ? ', and make sure Algo Trading is on' : ''}. It picks up its settings from here by itself.`,
    },
  ];

  return (
    <div className="setup">
      <h3>Finish setting up the {role}</h3>
      <ol>
        {steps.map((step) => (
          <li key={step.title} className={step.done ? 'is-done' : ''}>
            <div>
              <strong>{step.title}</strong>
              {step.detail && <p>{step.detail}</p>}
            </div>
            {step.action}
          </li>
        ))}
      </ol>
    </div>
  );
}

function PeerList({ title, keys, state, onSelectAccount }: { title: string; keys: string[]; state: AppState; onSelectAccount: (key: string) => void }) {
  return (
    <div className="kv">
      <span>{title}</span>
      <span className="peers">
        {keys.map((key) => {
          const peer = state.accounts.find((account) => account.key === key);
          return <button key={key} className="peer" onClick={() => onSelectAccount(key)}>{peer ? `${displayName(peer)} #${peer.login}` : key}</button>;
        })}
      </span>
    </div>
  );
}

function Row({ label, children, className }: { label: string; children: React.ReactNode; className?: string }) {
  return <div className="kv"><span>{label}</span><span className={className}>{children}</span></div>;
}

function ReceiverOverview({ account, links, state, onDisconnect, onSetPaused, onSelectAccount }: { account: Account; links: Link[]; state: AppState } & Pick<Props, 'onDisconnect' | 'onSetPaused' | 'onSelectAccount'>) {
  const receiver = account.receiver;
  const status = receiver.online ? receiver.status : undefined;
  const senderLinks = links.filter((link) => link.receiverKey === account.key);
  const paused = receiver.values.IgnoreNewEntrySignals === 'true';
  const summary = roleSummary(account, 'receiver');

  return (
    <section className="card">
      <header className="card-head">
        <h3 className="role-title role-receiver">Receiver</h3>
        <StatusBadge level={summary.level}>{summary.badge}</StatusBadge>
      </header>
      <p className="card-detail">{summary.detail}</p>
      <div className="kvs">
        {senderLinks.length > 0 ? <PeerList title="Copies from" keys={senderLinks.map((link) => link.senderKey)} state={state} onSelectAccount={onSelectAccount} /> : <Row label="Copies from">{receiver.channels[0] ? `Channel ${receiver.channels[0]}, no sender found` : 'Nothing yet'}</Row>}
        {status && (
          <>
            <Row label="Open P/L" className={pnlClass(status.openPnl)}>{formatSigned(status.openPnl)} {status.currency}</Row>
            <Row label="Closed today" className={pnlClass(status.closedToday)}>{formatSigned(status.closedToday)} {status.currency}</Row>
            <Row label="Sender trades">{status.senderItems}, of which {status.copies} copied here</Row>
          </>
        )}
      </div>
      {status?.lastAction && <p className="last-action">{status.lastAction}</p>}
      {receiver.status?.halted && receiver.online && <p className="callout callout-error">The receiver has stopped and closed its trades. Re-attach the EA on its chart to restart it.</p>}

      {status && status.copyTrades.length > 0 && (
        <table className="trades">
          <thead><tr><th>Symbol</th><th>Side</th><th className="num">Lots</th><th className="num">P/L</th></tr></thead>
          <tbody>
            {status.copyTrades.map((trade) => (
              <tr key={trade.ticket}>
                <td>{trade.symbol}</td>
                <td className={isBuyType(trade.type) ? 'buy' : 'sell'}>{tradeTypeName(trade.type)}</td>
                <td className="num">{trade.volume}</td>
                <td className={`num ${pnlClass(trade.profit)}`}>{formatSigned(trade.profit)}</td>
              </tr>
            ))}
          </tbody>
        </table>
      )}

      {senderLinks.length > 0 && (
        <div className="card-actions">
          <button className={`button ${paused ? 'button-primary' : ''}`} onClick={() => onSetPaused(account.key, !paused)}>{paused ? 'Resume new trades' : 'Pause new trades'}</button>
          <button className="button button-quiet" onClick={() => onDisconnect(account.key)}>Disconnect</button>
        </div>
      )}
    </section>
  );
}

function SenderOverview({ account, links, state, onSelectAccount }: { account: Account; links: Link[]; state: AppState; onSelectAccount: (key: string) => void }) {
  const sender = account.sender;
  const status = sender.online ? sender.status : undefined;
  const receiverLinks = links.filter((link) => link.senderKey === account.key);
  const summary = roleSummary(account, 'sender');

  return (
    <section className="card">
      <header className="card-head">
        <h3 className="role-title role-sender">Sender</h3>
        <StatusBadge level={summary.level}>{summary.badge}</StatusBadge>
      </header>
      <p className="card-detail">{summary.detail}</p>
      <div className="kvs">
        {receiverLinks.length > 0 ? <PeerList title="Sends to" keys={receiverLinks.map((link) => link.receiverKey)} state={state} onSelectAccount={onSelectAccount} /> : <Row label="Sends to">No receivers yet</Row>}
        {sender.channels.length > 0 && <Row label="Channel">{sender.channels.join(', ')}</Row>}
        {status && <Row label="Publishing">{plural(status.published, 'trade')}</Row>}
        {status && status.heldWaiting + status.heldExisting > 0 && (
          <Row label="Held back">
            {[status.heldWaiting > 0 ? `${status.heldWaiting} waiting to be sent` : '', status.heldExisting > 0 ? `${status.heldExisting} open before the sender started` : ''].filter(Boolean).join(', ')}
          </Row>
        )}
      </div>
      {status?.warning && <p className="callout callout-warn">{status.warning}</p>}

      {sender.trades.length > 0 && (
        <table className="trades">
          <thead><tr><th>Symbol</th><th>Side</th><th className="num">Lots</th><th className="num">Entry</th></tr></thead>
          <tbody>
            {sender.trades.map((trade) => (
              <tr key={trade.id} className={trade.signalAge < 0 ? 'is-held' : ''} title={trade.signalAge < 0 ? "Held back: receivers won't open this" : undefined}>
                <td>{trade.symbol}</td>
                <td className={isBuyType(trade.type) ? 'buy' : 'sell'}>{tradeTypeName(trade.type)}</td>
                <td className="num">{trade.volume}</td>
                <td className="num">{formatPrice(trade.price)}</td>
              </tr>
            ))}
          </tbody>
        </table>
      )}
    </section>
  );
}

export function Inspector({ state, account, onClose, onSelectAccount, onDisconnect, onSetPaused, onApply, onInstall, onInstallCtraderBot, onOpenTerminal }: Props) {
  const { links } = state;
  const roles = rolesInUse(account, links);
  const [tab, setTab] = useState<Tab>('overview');
  const [nickname, setNickname] = useState(account.nickname);

  useEffect(() => {
    setTab('overview');
    setNickname(account.nickname);
  }, [account.key]);

  useEffect(() => {
    if (tab !== 'overview' && !roles.includes(tab)) setTab('overview');
  }, [roles.join(), tab]);

  const needsSetup = roles.filter((role) => !account[role].online);
  const terminal = account.terminal;
  const live = account.receiver.online ? account.receiver.status : account.sender.online ? account.sender.status : undefined;
  const ctraderOutdated = account.platform === 'ctrader' && !!live && state.bundledCtraderBot && !!state.bundledVersion && live.version !== state.bundledVersion;

  return (
    <aside className="inspector" aria-label={`${displayName(account)} details`}>
      <header className="inspector-head">
        <div className="inspector-title">
          <input
            className="nickname"
            value={nickname}
            placeholder={account.broker}
            aria-label="Name for this account"
            spellCheck={false}
            onChange={(event) => setNickname(event.target.value)}
            onBlur={() => { if (nickname !== account.nickname) void window.traderelay.setNickname(account.key, nickname); }}
            onKeyDown={(event) => { if (event.key === 'Enter') event.currentTarget.blur(); }}
          />
          <button className="icon-button" onClick={onClose} aria-label="Close">
            <svg viewBox="0 0 14 14" aria-hidden="true"><path d="M3 3l8 8M11 3l-8 8" stroke="currentColor" strokeWidth="1.6" strokeLinecap="round" /></svg>
          </button>
        </div>
        <div className="inspector-sub">
          <span>#{account.login}</span><span className="dot-sep" /><span>{accountPlace(account)}</span>
          <TradeModeTag mode={account.tradeMode} />
        </div>
      </header>

      <nav className="tabs" role="tablist">
        <button role="tab" aria-selected={tab === 'overview'} className={tab === 'overview' ? 'is-active' : ''} onClick={() => setTab('overview')}>Overview</button>
        {roles.includes('receiver') && <button role="tab" aria-selected={tab === 'receiver'} className={tab === 'receiver' ? 'is-active' : ''} onClick={() => setTab('receiver')}>Receiver settings</button>}
        {roles.includes('sender') && <button role="tab" aria-selected={tab === 'sender'} className={tab === 'sender' ? 'is-active' : ''} onClick={() => setTab('sender')}>Sender settings</button>}
      </nav>

      {tab === 'overview' ? (
        <div className="inspector-body">
          {needsSetup.map((role) => <SetupSteps key={role} account={account} role={role} onInstall={onInstall} onOpenTerminal={onOpenTerminal} onInstallCtraderBot={onInstallCtraderBot} />)}

          {roles.length === 0 && (
            <section className="card intro">
              <h3>Not connected</h3>
              {account.platform === 'ctrader'
                ? <p>Drag from an MT5 account’s <b className="role-sender">right dot</b> to this account’s <b className="role-receiver">left dot</b> to copy its trades here.</p>
                : <p>Drag from an account’s <b className="role-sender">right dot</b> to another’s <b className="role-receiver">left dot</b>. The first account’s trades are then copied to the second.</p>}
            </section>
          )}

          {isReceiver(account, links) && <ReceiverOverview account={account} links={links} state={state} onDisconnect={onDisconnect} onSetPaused={onSetPaused} onSelectAccount={onSelectAccount} />}
          {isSender(account, links) && <SenderOverview account={account} links={links} state={state} onSelectAccount={onSelectAccount} />}

          <section className="card">
            <header className="card-head"><h3>Account</h3></header>
            <div className="kvs">
              {live && <Row label="Balance">{formatMoney(live.balance)} {live.currency}</Row>}
              {live && <Row label="Equity">{formatMoney(live.equity)} {live.currency}</Row>}
              {live?.name && <Row label="Holder">{live.name}</Row>}
              {live && !live.hedging && <Row label="Margin mode" className="warn">Netting. Receivers need a hedging account</Row>}
              {account.platform === 'ctrader' && <Row label="Platform">cTrader{account.broker ? `, ${account.broker}` : ''}</Row>}
              {terminal && <Row label="Terminal">{terminal.name}{terminal.portable ? ' (portable)' : ''}</Row>}
              {live && <Row label={`${agentName(account)} version`} className={ctraderOutdated ? 'warn' : undefined}>{live.version}{ctraderOutdated ? `, this app has ${state.bundledVersion}` : ''}</Row>}
            </div>
            {terminal && (
              <div className="card-actions">
                {!terminal.running && <button className="button" onClick={() => onOpenTerminal(terminal.id)}>Open terminal</button>}
                {terminal.eaInstall === 'outdated' && needsSetup.length === 0 && <button className="button" onClick={() => onInstall([terminal.id])}>Update EAs</button>}
              </div>
            )}
            {ctraderOutdated && (
              <div className="card-actions">
                <button className="button" onClick={onInstallCtraderBot}>Update cBot</button>
              </div>
            )}
          </section>
        </div>
      ) : (
        <SettingsPanel account={account} role={tab} accounts={state.accounts} onApply={(values, notes) => onApply(tab, values, notes)} />
      )}
    </aside>
  );
}
