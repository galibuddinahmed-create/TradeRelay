import {
  Background, BackgroundVariant, ConnectionLineType, Controls, ReactFlow, applyNodeChanges, useReactFlow,
  type Connection, type NodeChange, type IsValidConnection,
} from '@xyflow/react';
import { useCallback, useEffect, useMemo, useRef, useState } from 'react';
import { connectionProblem } from '../shared/topology';
import type { AppState } from '../shared/types';
import { AccountNode, type AccountFlowNode } from './AccountNode';
import { LinkEdge, type LinkFlowEdge } from './LinkEdge';
import { autoLayout, linkLabel, linkState } from './view';

const nodeTypes = { account: AccountNode };
const edgeTypes = { link: LinkEdge };

interface Props {
  state: AppState;
  selectedKey: string | null;
  selectedLink: string | null;
  fitRequest: number;
  onSelectAccount: (key: string | null) => void;
  onSelectLink: (receiverKey: string | null) => void;
  onConnect: (senderKey: string, receiverKey: string) => void;
  onDisconnect: (receiverKey: string) => void;
  onProblem: (message: string) => void;
}

export function Canvas({ state, selectedKey, selectedLink, fitRequest, onSelectAccount, onSelectLink, onConnect, onDisconnect, onProblem }: Props) {
  const { fitView } = useReactFlow();
  const { accounts, links } = state;
  const [nodes, setNodes] = useState<AccountFlowNode[]>([]);
  const moved = useRef<Record<string, { x: number; y: number }>>({});

  // Keep what's being dragged where the pointer has it; everything else follows the state
  useEffect(() => {
    const layout = autoLayout(accounts, links);
    setNodes((current) => accounts.map((account) => {
      const existing = current.find((node) => node.id === account.key);
      const position = existing?.dragging ? existing.position : moved.current[account.key] ?? account.position ?? layout[account.key];
      return {
        id: account.key,
        type: 'account' as const,
        position,
        dragging: existing?.dragging,
        measured: existing?.measured,
        selected: selectedKey === account.key,
        data: { account, links },
      };
    }));
  }, [accounts, links, selectedKey]);

  const edges = useMemo<LinkFlowEdge[]>(() => links.flatMap((link) => {
    const receiver = accounts.find((account) => account.key === link.receiverKey);
    if (!receiver) return [];
    return [{
      id: `${link.senderKey}->${link.receiverKey}`,
      type: 'link' as const,
      source: link.senderKey,
      target: link.receiverKey,
      selected: selectedLink === link.receiverKey,
      data: { state: linkState(receiver), label: linkLabel(receiver), onDisconnect: () => onDisconnect(link.receiverKey) },
    }];
  }), [accounts, links, selectedLink, onDisconnect]);

  const onNodesChange = useCallback((changes: NodeChange<AccountFlowNode>[]) => {
    // Selection is the app's own, so that it survives the state arriving every second
    const relevant = changes.filter((change) => change.type !== 'select');
    setNodes((current) => applyNodeChanges(relevant, current));
  }, []);

  const isValidConnection = useCallback<IsValidConnection>((connection) => {
    return connectionProblem(connection.source, connection.target, links) === null;
  }, [links]);

  const handleConnect = useCallback((connection: Connection) => {
    const problem = connectionProblem(connection.source, connection.target, links);
    if (problem) onProblem(problem);
    else onConnect(connection.source, connection.target);
  }, [links, onConnect, onProblem]);

  // Fit the view when the app opens, and when the layout is tidied
  const fitted = useRef(false);
  useEffect(() => {
    if (nodes.length && !fitted.current) {
      fitted.current = true;
      requestAnimationFrame(() => void fitView({ padding: 0.18, maxZoom: 1 }));
    }
  }, [nodes.length, fitView]);
  useEffect(() => {
    if (fitRequest) {
      moved.current = {};
      setTimeout(() => void fitView({ padding: 0.18, maxZoom: 1, duration: 300 }), 60);
    }
  }, [fitRequest, fitView]);

  // A new connection rearranges the accounts, until they've been arranged by hand
  const arrangedByHand = accounts.some((account) => account.position) || Object.keys(moved.current).length > 0;
  useEffect(() => {
    if (fitted.current && !arrangedByHand) {
      const timer = setTimeout(() => void fitView({ padding: 0.18, maxZoom: 1, duration: 300 }), 60);
      return () => clearTimeout(timer);
    }
  }, [links.length, arrangedByHand, fitView]);

  return (
    <ReactFlow
      nodes={nodes}
      edges={edges}
      nodeTypes={nodeTypes}
      edgeTypes={edgeTypes}
      onNodesChange={onNodesChange}
      onConnect={handleConnect}
      isValidConnection={isValidConnection}
      onNodeClick={(_event, node) => { onSelectLink(null); onSelectAccount(node.id); }}
      onEdgeClick={(_event, edge) => { onSelectAccount(null); onSelectLink(edge.target); }}
      onPaneClick={() => { onSelectAccount(null); onSelectLink(null); }}
      onNodeDragStop={(_event, node) => {
        moved.current[node.id] = node.position;
        void window.traderelay.setPosition(node.id, node.position.x, node.position.y);
      }}
      connectionLineType={ConnectionLineType.Bezier}
      connectionLineStyle={{ stroke: 'var(--sender)', strokeWidth: 2 }}
      connectionRadius={36}
      minZoom={0.35}
      maxZoom={1.5}
      nodesConnectable
      elementsSelectable
      deleteKeyCode={null}
      selectionKeyCode={null}
      multiSelectionKeyCode={null}
      proOptions={{ hideAttribution: true }}
    >
      <Background variant={BackgroundVariant.Dots} gap={24} size={1.4} color="var(--grid)" />
      <Controls showInteractive={false} position="bottom-left" />
    </ReactFlow>
  );
}
