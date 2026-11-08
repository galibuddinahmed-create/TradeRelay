import { ReactFlowProvider } from '@xyflow/react';
import { useCallback, useEffect, useMemo, useState } from 'react';
import type { riskyChangeNotes } from '../shared/settings';
import type { Account, AppState, Role, SettingValues } from '../shared/types';
import { Canvas } from './Canvas';
import { Inspector } from './Inspector';
import { ConnectDialog, CtraderDialog, DisconnectDialog, InstallDialog, RiskyChangeDialog } from './dialogs';
import { accountSummary, isReceiver, isSender, plural } from './view';

type DialogState =
  | { kind: 'connect'; senderKey: string; receiverKey: string }
  | { kind: 'disconnect'; receiverKey: string }
  | { kind: 'risky'; key: string; role: Role; values: SettingValues; notes: ReturnType<typeof riskyChangeNotes>; openTrades: number; done: (saved: boolean) => void }
  | { kind: 'install'; terminalIds: string[] }
  | { kind: 'ctrader' }
  | null;

function Logo() {
  return (
    <svg className="logo" viewBox="0 0 24 24" aria-hidden="true">
      <path d="M6.5 12c4 0 4-6 11-6M6.5 12c4 0 4 6 11 6" fill="none" stroke="url(#logo-line)" strokeWidth="1.8" strokeLinecap="round" />
      <circle cx="5" cy="12" r="3" fill="var(--sender)" />
      <circle cx="19" cy="6" r="2.5" fill="var(--receiver)" />
      <circle cx="19" cy="18" r="2.5" fill="var(--receiver)" />
      <defs>
        <linearGradient id="logo-line" x1="5" y1="12" x2="19" y2="12" gradientUnits="userSpaceOnUse">
          <stop offset="0" stopColor="var(--sender)" />
          <stop offset="1" stopColor="var(--receiver)" />
        </linearGradient>
      </defs>
    </svg>
  );
}

function Summary({ state }: { state: AppState }) {
  const { accounts, links } = state;
  const senders = accounts.filter((account) => isSender(account, links)).length;
  const receivers = accounts.filter((account) => isReceiver(account, links)).length;
  const attention = accounts.filter((account) => {
    const summary = accountSummary(account, links);
    return summary && (summary.level === 'warn' || summary.level === 'error');
  }).length;

  return (
    <div className="summary">
      <span>{plural(accounts.length, 'account')}</span>
      {senders > 0 && <span className="summary-sender">{plural(senders, 'sender')}</span>}
      {receivers > 0 && <span className="summary-receiver">{plural(receivers, 'receiver')}</span>}
      {attention > 0 && <span className="summary-attention">{attention} need{attention === 1 ? 's' : ''} attention</span>}
    </div>
  );
}

export function App() {
  const [state, setState] = useState<AppState | null>(null);
  const [selectedKey, setSelectedKey] = useState<string | null>(null);
  const [selectedLink, setSelectedLink] = useState<string | null>(null);
  const [dialog, setDialog] = useState<DialogState>(null);
  const [toast, setToast] = useState<{ text: string; error: boolean } | null>(null);
  const [fitRequest, setFitRequest] = useState(0);

  useEffect(() => {
    void window.traderelay.getState().then(setState);
    return window.traderelay.onState(setState);
  }, []);

  useEffect(() => {
    if (!toast) return;
    const timer = setTimeout(() => setToast(null), toast.error ? 8000 : 3500);
    return () => clearTimeout(timer);
  }, [toast]);

  const showError = useCallback((text: string) => setToast({ text, error: true }), []);
  const report = useCallback((result: { ok: boolean; error?: string }, success: string) => {
    setToast(result.ok ? { text: success, error: false } : { text: result.error ?? 'That didn’t work.', error: true });
  }, []);

  const account = useCallback((key: string | null | undefined): Account | undefined => state?.accounts.find((a) => a.key === key), [state]);
  const selected = account(selectedKey);

  const onConnect = useCallback((senderKey: string, receiverKey: string) => setDialog({ kind: 'connect', senderKey, receiverKey }), []);
  const onDisconnect = useCallback((receiverKey: string) => setDialog({ kind: 'disconnect', receiverKey }), []);
  const onSelectLink = useCallback((receiverKey: string | null) => setSelectedLink(receiverKey), []);
  const onSelectAccount = useCallback((key: string | null) => setSelectedKey(key), []);

  const receiversInUse = useMemo(() => (state ? state.accounts.filter((a) => state.links.some((link) => link.receiverKey === a.key)) : []), [state]);
  const allPaused = receiversInUse.length > 0 && receiversInUse.every((a) => a.receiver.values.IgnoreNewEntrySignals === 'true');
  const terminalsToUpdate = useMemo(() => {
    const ids = new Set<string>();
    for (const a of state?.accounts ?? []) {
      if (a.terminal && (a.terminal.eaInstall === 'none' || a.terminal.eaInstall === 'outdated')) ids.add(a.terminal.id);
    }
    return [...ids];
  }, [state]);

  if (!state) return <div className="loading" />;

  const saveSettings = async (key: string, role: Role, values: SettingValues) => {
    const result = await window.traderelay.saveSettings(key, role, values);
    report(result, 'Settings saved');
    return result.ok;
  };

  const installCtraderBot = async () => report(await window.traderelay.installCtraderBot(), 'Opening the cBot in cTrader');

  const closeDialog = () => setDialog(null);
  const dialogLinkSender = dialog?.kind === 'disconnect' ? account(state.links.find((link) => link.receiverKey === dialog.receiverKey)?.senderKey) : undefined;

  return (
    <div className="app">
      <header className="topbar">
        <div className="brand"><Logo /><span>TradeRelay</span></div>
        {state.sandbox && <span className="sandbox-tag">Simulated terminals</span>}
        <Summary state={state} />
        <div className="topbar-actions">
          {terminalsToUpdate.length > 0 && (
            <button className="button button-small" onClick={() => setDialog({ kind: 'install', terminalIds: terminalsToUpdate })}>
              {state.accounts.some((a) => a.terminal?.eaInstall === 'none') ? 'Install' : 'Update'} EAs in {plural(terminalsToUpdate.length, 'terminal')}
            </button>
          )}
          {state.bundledCtraderBot && <button className="button button-small" onClick={() => setDialog({ kind: 'ctrader' })}>Add cTrader account</button>}
          <button className="button button-small" onClick={() => { void window.traderelay.clearPositions(); setFitRequest((n) => n + 1); }}>Tidy layout</button>
          {receiversInUse.length > 0 && (
            <button
              className={`button button-small ${allPaused ? 'button-primary' : ''}`}
              title={allPaused ? 'Copy new trades again. Trades opened while paused stay uncopied.' : 'Stop copying new trades on every receiver. Existing copies are still managed.'}
              onClick={async () => report(await window.traderelay.setPaused(receiversInUse.map((a) => a.key), !allPaused), allPaused ? 'Copying resumed' : 'New trades paused on every receiver')}
            >
              {allPaused ? 'Resume all' : 'Pause all'}
            </button>
          )}
        </div>
      </header>

      <main className="workspace">
        <div className="canvas">
          <ReactFlowProvider>
            <Canvas
              state={state}
              selectedKey={selectedKey}
              selectedLink={selectedLink}
              fitRequest={fitRequest}
              onSelectAccount={onSelectAccount}
              onSelectLink={onSelectLink}
              onConnect={onConnect}
              onDisconnect={onDisconnect}
              onProblem={showError}
            />
          </ReactFlowProvider>

          {state.accounts.length === 0 && (
            <div className="canvas-empty">
              <h2>No MetaTrader 5 terminals found</h2>
              <p>Start each terminal once and log in, so that it sets up its data folder. It will show up here.</p>
            </div>
          )}
          {state.accounts.length > 1 && state.links.length === 0 && (
            <div className="canvas-hint">
              Drag from a <b className="role-sender">right dot</b> to a <b className="role-receiver">left dot</b> to copy trades from one account to another
            </div>
          )}
          {toast && <div className={`toast ${toast.error ? 'toast-error' : ''}`} role="status">{toast.text}</div>}
        </div>

        {selected && (
          <Inspector
            state={state}
            account={selected}
            onClose={() => setSelectedKey(null)}
            onSelectAccount={setSelectedKey}
            onDisconnect={onDisconnect}
            onSetPaused={async (key, paused) => report(await window.traderelay.setPaused([key], paused), paused ? 'New trades paused' : 'Copying resumed')}
            onApply={(role, values, notes) => {
              const openTrades = role === 'receiver' ? selected.receiver.status?.copies ?? 0 : selected.sender.trades.length;
              const online = selected[role].online;
              if (notes.length > 0 && online && openTrades > 0) {
                return new Promise<boolean>((done) => setDialog({ kind: 'risky', key: selected.key, role, values, notes, openTrades, done }));
              }
              return saveSettings(selected.key, role, values);
            }}
            onInstall={(terminalIds) => setDialog({ kind: 'install', terminalIds })}
            onInstallCtraderBot={() => void installCtraderBot()}
            onOpenTerminal={async (terminalId) => report(await window.traderelay.openTerminal(terminalId), 'Opening the terminal')}
          />
        )}
      </main>

      {dialog?.kind === 'connect' && account(dialog.senderKey) && account(dialog.receiverKey) && (
        <ConnectDialog
          sender={account(dialog.senderKey)!}
          receiver={account(dialog.receiverKey)!}
          accounts={state.accounts}
          links={state.links}
          onCancel={closeDialog}
          onConfirm={async (copyOpenTrades) => {
            const { senderKey, receiverKey } = dialog;
            closeDialog();
            report(await window.traderelay.connect({ senderKey, receiverKey, copyOpenTrades }), 'Connected');
            setSelectedKey(receiverKey);
          }}
        />
      )}
      {dialog?.kind === 'disconnect' && account(dialog.receiverKey) && (
        <DisconnectDialog
          sender={dialogLinkSender}
          receiver={account(dialog.receiverKey)!}
          onCancel={closeDialog}
          onConfirm={async () => {
            const { receiverKey } = dialog;
            closeDialog();
            setSelectedLink(null);
            report(await window.traderelay.disconnect(receiverKey), 'Disconnected');
          }}
        />
      )}
      {dialog?.kind === 'risky' && (
        <RiskyChangeDialog
          notes={dialog.notes}
          openTrades={dialog.openTrades}
          onCancel={() => {
            dialog.done(false);
            closeDialog();
          }}
          onConfirm={async () => {
            const { key, role, values, done } = dialog;
            closeDialog();
            done(await saveSettings(key, role, values));
          }}
        />
      )}
      {dialog?.kind === 'ctrader' && (
        <CtraderDialog
          onCancel={closeDialog}
          onInstall={() => {
            closeDialog();
            void installCtraderBot();
          }}
        />
      )}
      {dialog?.kind === 'install' && (
        <InstallDialog
          names={dialog.terminalIds.map((id) => state.accounts.find((a) => a.terminal?.id === id)?.terminal?.name ?? id)}
          onCancel={closeDialog}
          onConfirm={async () => {
            const { terminalIds } = dialog;
            closeDialog();
            report(await window.traderelay.installEAs(terminalIds), 'EAs installed');
          }}
        />
      )}
    </div>
  );
}
