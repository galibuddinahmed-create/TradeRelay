import { useEffect, useRef, useState } from 'react';
import { lotSizingSummary, type riskyChangeNotes } from '../shared/settings';
import type { Account, Link } from '../shared/types';
import { agentName, copyableTrades, displayName, plural } from './view';

function Dialog({ title, children, actions, onCancel }: { title: string; children: React.ReactNode; actions: React.ReactNode; onCancel: () => void }) {
  const ref = useRef<HTMLDialogElement>(null);

  useEffect(() => {
    const dialog = ref.current;
    dialog?.showModal();
    return () => dialog?.close();
  }, []);

  return (
    <dialog ref={ref} className="dialog" onCancel={(event) => { event.preventDefault(); onCancel(); }}>
      <h2>{title}</h2>
      <div className="dialog-body">{children}</div>
      <div className="dialog-actions">{actions}</div>
    </dialog>
  );
}

function AccountChip({ account, role }: { account: Account; role: 'sender' | 'receiver' }) {
  return (
    <div className={`chip chip-${role}`}>
      <strong>{displayName(account)}</strong>
      <span>#{account.login}</span>
    </div>
  );
}

interface ConnectProps {
  sender: Account;
  receiver: Account;
  accounts: Account[];
  links: Link[];
  onConfirm: (copyOpenTrades: boolean) => void;
  onCancel: () => void;
}

export function ConnectDialog({ sender, receiver, accounts, links, onConfirm, onCancel }: ConnectProps) {
  const [copyOpen, setCopyOpen] = useState(false);
  const openTrades = copyableTrades(sender);
  const currentLink = links.find((link) => link.receiverKey === receiver.key);
  const currentSender = currentLink && accounts.find((account) => account.key === currentLink.senderKey);
  const openCopies = receiver.receiver.online ? receiver.receiver.status?.copies ?? 0 : 0;
  const fixedMagic = Number(receiver.receiver.values.MagicNumber) > 0;
  const currentChannel = receiver.receiver.channels[0];
  const changesChannel = !!currentChannel && !sender.sender.channels.includes(currentChannel);

  return (
    <Dialog
      title="Copy trades between these accounts?"
      onCancel={onCancel}
      actions={(
        <>
          <button className="button" onClick={onCancel}>Cancel</button>
          <button className="button button-primary" onClick={() => onConfirm(copyOpen)}>Connect</button>
        </>
      )}
    >
      <div className="chips">
        <AccountChip account={sender} role="sender" />
        <svg className="chips-arrow" viewBox="0 0 40 12" aria-hidden="true"><path d="M1 6h36m-5-4 5 4-5 4" fill="none" stroke="currentColor" strokeWidth="1.5" strokeLinecap="round" strokeLinejoin="round" /></svg>
        <AccountChip account={receiver} role="receiver" />
      </div>

      {receiver.tradeMode === 'real' && (
        <p className="callout callout-warn"><strong>{displayName(receiver)} is a live account.</strong> Connecting places real orders on it.</p>
      )}
      {receiver.tradeMode === '' && (
        <p className="callout callout-warn"><strong>This may be a live account.</strong> The app can’t tell until the {agentName(receiver)} is running on {displayName(receiver)}. If it is, connecting places real orders on it.</p>
      )}

      {currentSender && (
        <p className="callout callout-warn">
          This replaces {displayName(currentSender)} as its sender.
          {openCopies > 0 && ` The ${plural(openCopies, 'open copy', 'open copies')} from that sender stay open at their own s/l and t/p, but nothing will manage them.`}
        </p>
      )}

      {!currentSender && changesChannel && openCopies > 0 && (
        <p className="callout callout-warn">
          It has {plural(openCopies, 'open copy', 'open copies')} from channel {currentChannel}. They stay open at their own s/l and t/p, but nothing will manage them.
        </p>
      )}

      {changesChannel && fixedMagic && (
        <p className="callout callout-warn">
          This receiver has a fixed MagicNumber, so it can’t tell the old copies from the new. It will pause and ask you to re-attach it, and re-attaching closes those copies.
        </p>
      )}

      <dl className="facts">
        <div><dt>Lot size</dt><dd>{lotSizingSummary(receiver.receiver.values)}</dd></div>
        <div><dt>Open trades</dt>
          <dd>
            {openTrades > 0 ? (
              <div className="choices">
                <label><input type="radio" name="open-trades" checked={!copyOpen} onChange={() => setCopyOpen(false)} /> Only copy trades opened from now on</label>
                <label><input type="radio" name="open-trades" checked={copyOpen} onChange={() => setCopyOpen(true)} /> Also copy the {plural(openTrades, 'trade')} open now, subject to the slippage settings</label>
              </div>
            ) : 'Only trades opened from now on are copied'}
          </dd>
        </div>
      </dl>
    </Dialog>
  );
}

export function DisconnectDialog({ sender, receiver, onConfirm, onCancel }: { sender?: Account; receiver: Account; onConfirm: () => void; onCancel: () => void }) {
  const openCopies = receiver.receiver.online ? receiver.receiver.status?.copies ?? 0 : 0;
  return (
    <Dialog
      title="Stop copying?"
      onCancel={onCancel}
      actions={(
        <>
          <button className="button" onClick={onCancel}>Cancel</button>
          <button className="button button-danger" onClick={onConfirm}>Disconnect</button>
        </>
      )}
    >
      <p>{displayName(receiver)} stops copying{sender ? ` from ${displayName(sender)}` : ''}.</p>
      {openCopies > 0 && (
        <p className="callout callout-warn">
          Its {plural(openCopies, 'open copy', 'open copies')} stay open at their own s/l and t/p. Nothing will manage them, including trailing stops and account protection. Connecting the same sender again takes them back up.
        </p>
      )}
    </Dialog>
  );
}

export function RiskyChangeDialog({ notes, openTrades, onConfirm, onCancel }: { notes: ReturnType<typeof riskyChangeNotes>; openTrades: number; onConfirm: () => void; onCancel: () => void }) {
  return (
    <Dialog
      title="This change affects open trades"
      onCancel={onCancel}
      actions={(
        <>
          <button className="button" onClick={onCancel}>Keep editing</button>
          <button className="button button-primary" onClick={onConfirm}>Apply anyway</button>
        </>
      )}
    >
      <p>There {openTrades === 1 ? 'is 1 trade' : `are ${openTrades} trades`} open, and the change applies as soon as the EA takes it up.</p>
      <ul className="risk-list">
        {notes.map((note) => <li key={note.name}><strong>{note.label}</strong><span>{note.note}</span></li>)}
      </ul>
    </Dialog>
  );
}

export function CtraderDialog({ onInstall, onCancel }: { onInstall: () => void; onCancel: () => void }) {
  return (
    <Dialog
      title="Copy trades to a cTrader account"
      onCancel={onCancel}
      actions={(
        <>
          <button className="button" onClick={onCancel}>Close</button>
          <button className="button button-primary" onClick={onInstall}>Install the cBot</button>
        </>
      )}
    >
      <p>A cTrader account receives trades through the TradeRelay Receiver cBot, which runs in cTrader on this PC. It has the same settings as the MT5 receiver.</p>
      <ol className="steps">
        <li><strong>Install the cBot.</strong> cTrader opens it and adds it to its cBots.</li>
        <li><strong>Start it on a chart</strong> in the cTrader account you want to copy to, and allow it full access when cTrader asks. It needs that to read the senders’ files.</li>
        <li><strong>Connect it here.</strong> The account appears on the canvas within a few seconds. Drag an MT5 account’s right dot onto it.</li>
      </ol>
      <p className="callout callout-warn">cTrader has to stay open while it copies, as MT5 does. Try it on a demo account first.</p>
    </Dialog>
  );
}

export function InstallDialog({ names, onConfirm, onCancel }: { names: string[]; onConfirm: () => void; onCancel: () => void }) {
  return (
    <Dialog
      title="Install or update the EAs?"
      onCancel={onCancel}
      actions={(
        <>
          <button className="button" onClick={onCancel}>Cancel</button>
          <button className="button button-primary" onClick={onConfirm}>Install</button>
        </>
      )}
    >
      <p>Copies TradeRelay Sender and Receiver into {names.join(', ')}.</p>
      <p className="callout callout-warn">An EA already on a chart there restarts with the new version. Update the sender and its receivers together.</p>
    </Dialog>
  );
}
