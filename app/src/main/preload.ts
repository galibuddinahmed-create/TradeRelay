import { contextBridge, ipcRenderer } from 'electron';
import type { AppState, TradeRelayApi } from '../shared/types';

const api: TradeRelayApi = {
  getState: () => ipcRenderer.invoke('getState'),
  onState: (listener) => {
    const handler = (_event: unknown, state: AppState) => listener(state);
    ipcRenderer.on('state', handler);
    return () => ipcRenderer.removeListener('state', handler);
  },
  connect: (request) => ipcRenderer.invoke('connect', request),
  disconnect: (receiverKey) => ipcRenderer.invoke('disconnect', receiverKey),
  saveSettings: (key, role, values) => ipcRenderer.invoke('saveSettings', key, role, values),
  setPaused: (keys, paused) => ipcRenderer.invoke('setPaused', keys, paused),
  setPosition: (key, x, y) => ipcRenderer.invoke('setPosition', key, x, y),
  clearPositions: () => ipcRenderer.invoke('clearPositions'),
  setNickname: (key, nickname) => ipcRenderer.invoke('setNickname', key, nickname),
  installEAs: (terminalIds) => ipcRenderer.invoke('installEAs', terminalIds),
  installCtraderBot: () => ipcRenderer.invoke('installCtraderBot'),
  openTerminal: (terminalId) => ipcRenderer.invoke('openTerminal', terminalId),
};

contextBridge.exposeInMainWorld('traderelay', api);
