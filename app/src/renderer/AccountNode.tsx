import { Handle, Position, type Node, type NodeProps } from '@xyflow/react';
import { memo } from 'react';
import type { Account, Link } from '../shared/types';
import { accountPlace, accountSummary, displayName, formatMoney, formatSigned, isReceiver, isSender, plural, pnlClass } from './view';

export interface AccountNodeData extends Record<string, unknown> {
  account: Account;
  links: Link[];
}

export type AccountFlowNode = Node<AccountNodeData, 'account'>;

export function TradeModeTag({ mode }: { mode: Account['tradeMode'] }) {
  if (mode === 'real') return <span className="tag tag-live">Live</span>;
  if (mode === 'demo') return <span className="tag">Demo</span>;
  if (mode === 'contest') return <span className="tag">Contest</span>;
  return null;
}

export function StatusBadge({ level, children }: { level: string; children: React.ReactNode }) {
  return (
    <span className={`badge badge-${level}`}>
      <i />
      {children}
    </span>
  );
}

function Metric({ label, value, className = '' }: { label: string; value: React.ReactNode; className?: string }) {
  return (
    <div className="metric">
      <span className="metric-label">{label}</span>
      <span className={`metric-value ${className}`}>{value}</span>
    </div>
  );
}

function AccountNodeInner({ data, selected }: NodeProps<AccountFlowNode>) {
  const { account, links } = data;
  const sends = isSender(account, links);
  const receives = isReceiver(account, links);
  const summary = accountSummary(account, links);
  const receiverStatus = account.receiver.online ? account.receiver.status : undefined;
  const senderStatus = account.sender.online ? account.sender.status : undefined;
  const receiverCount = links.filter((link) => link.senderKey === account.key).length;
  const live = receiverStatus ?? senderStatus;

  const roleName = sends && receives ? 'Receiver and sender' : sends ? 'Sender' : receives ? 'Receiver' : 'Not connected';

  return (
    <div className={`node ${sends ? 'is-sender' : ''} ${receives ? 'is-receiver' : ''} ${selected ? 'is-selected' : ''}`} data-account={account.key}>
      <Handle type="target" position={Position.Left} className={`port port-in ${receives ? 'port-used' : ''}`} title="Receives trades: drag a sender's right dot here" />
      {account.platform !== 'ctrader' && (
        <Handle type="source" position={Position.Right} className={`port port-out ${sends ? 'port-used' : ''}`} title="Sends trades: drag from here to a receiver's left dot" />
      )}

      <div className="node-head">
        <div className="node-title-row">
          <span className="node-title" title={displayName(account)}>{displayName(account)}</span>
          {account.platform === 'ctrader' && <span className="tag tag-ctrader">cTrader</span>}
          <TradeModeTag mode={account.tradeMode} />
        </div>
        <div className="node-sub">#{account.login}<span className="dot-sep" />{accountPlace(account)}</div>
      </div>

      <div className="node-state">
        <span className={`node-role ${sends ? 'role-sender' : ''} ${receives ? 'role-receiver' : ''}`}>{roleName}</span>
        {summary && <StatusBadge level={summary.level}>{summary.badge}</StatusBadge>}
      </div>

      {live ? (
        <div className="node-metrics">
          <Metric label="Equity" value={<>{formatMoney(live.equity)} <small>{live.currency}</small></>} />
          {receiverStatus ? (
            <>
              <Metric label="Open P/L" value={formatSigned(receiverStatus.openPnl)} className={pnlClass(receiverStatus.openPnl)} />
              <Metric label="Copies" value={receiverStatus.copies} />
              <Metric label="Today" value={formatSigned(receiverStatus.closedToday)} className={pnlClass(receiverStatus.closedToday)} />
            </>
          ) : senderStatus ? (
            <>
              <Metric label="Publishing" value={plural(senderStatus.published, 'trade')} />
              <Metric label="Receivers" value={receiverCount} />
            </>
          ) : null}
        </div>
      ) : (
        <div className="node-note">
          {summary ? summary.detail : account.terminal ? `${account.terminal.name}${account.terminal.running ? ' · running' : ' · closed'}` : 'Connect it to another account to begin.'}
        </div>
      )}
    </div>
  );
}

export const AccountNode = memo(AccountNodeInner);
