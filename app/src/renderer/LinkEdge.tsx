import { BaseEdge, EdgeLabelRenderer, getBezierPath, type Edge, type EdgeProps } from '@xyflow/react';
import { memo } from 'react';
import type { LinkState } from './view';

export interface LinkEdgeData extends Record<string, unknown> {
  state: LinkState;
  label: string;
  onDisconnect: () => void;
}

export type LinkFlowEdge = Edge<LinkEdgeData, 'link'>;

const STATE_WORDS: Record<LinkState, string> = {
  live: '',
  paused: 'Paused',
  waiting: 'Waiting',
  error: 'Blocked',
  offline: 'Not running',
};

function LinkEdgeInner({ id, sourceX, sourceY, targetX, targetY, sourcePosition, targetPosition, data, selected }: EdgeProps<LinkFlowEdge>) {
  const [path, labelX, labelY] = getBezierPath({ sourceX, sourceY, targetX, targetY, sourcePosition, targetPosition, curvature: 0.35 });
  const state = data?.state ?? 'offline';
  const gradient = `gradient-${id.replace(/[^A-Za-z0-9_-]/g, '_')}`;
  const words = STATE_WORDS[state];

  return (
    <>
      <defs>
        <linearGradient id={gradient} gradientUnits="userSpaceOnUse" x1={sourceX} y1={sourceY} x2={targetX} y2={targetY}>
          <stop offset="0%" stopColor="var(--sender)" />
          <stop offset="100%" stopColor="var(--receiver)" />
        </linearGradient>
      </defs>
      <BaseEdge id={id} path={path} interactionWidth={28} className={`link link-${state} ${selected ? 'link-selected' : ''}`} style={state === 'live' ? { stroke: `url(#${gradient})` } : undefined} />
      {state === 'live' && <path d={path} className="link-flow" fill="none" />}
      <EdgeLabelRenderer>
        <div className={`link-label link-label-${state} ${selected ? 'is-selected' : ''}`} style={{ transform: `translate(-50%, -50%) translate(${labelX}px, ${labelY}px)` }}>
          {words && <span className="link-label-state">{words}</span>}
          <span>{data?.label}</span>
          {selected && (
            <button className="link-disconnect" onClick={data?.onDisconnect}>
              Disconnect
            </button>
          )}
        </div>
      </EdgeLabelRenderer>
    </>
  );
}

export const LinkEdge = memo(LinkEdgeInner);
