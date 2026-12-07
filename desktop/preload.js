'use strict';
const { contextBridge, ipcRenderer } = require('electron');

contextBridge.exposeInMainWorld('pb', {
  state: () => ipcRenderer.invoke('state:get'),
  setSettings: (patch) => ipcRenderer.invoke('settings:set', patch),
  ping: () => ipcRenderer.invoke('api:ping'),
  events: (all) => ipcRenderer.invoke('events:list', all),
  selectEvent: (id) => ipcRenderer.invoke('event:select', id),
  syncEvent: () => ipcRenderer.invoke('event:sync'),
  setBusy: (b) => ipcRenderer.send('booth:busy', b),
  saveSession: (s) => ipcRenderer.invoke('session:save', s),
  setPrints: (token, count) => ipcRenderer.invoke('session:prints', { token, count }),
  deleteSession: (token, takenAt) => ipcRenderer.invoke('session:delete', { token, takenAt }),
  print: (job) => ipcRenderer.invoke('print', job),
  discoverPrinters: () => ipcRenderer.invoke('printers:discover'),
  systemPrinters: () => ipcRenderer.invoke('printers:system'),
  calibratePrinter: (url) => ipcRenderer.invoke('printers:calibrate', url),
  cameraTest: () => ipcRenderer.invoke('camera:test'),
  startLive: () => ipcRenderer.invoke('camera:startLive'),
  stopLive: () => ipcRenderer.invoke('camera:stopLive'),
  capture: (token, n) => ipcRenderer.invoke('camera:capture', token, n),
  log: (tag, text) => ipcRenderer.invoke('log:add', tag, text),
  getLog: () => ipcRenderer.invoke('log:get'),
  uploadLog: () => ipcRenderer.invoke('log:upload'),
  cleanup: () => ipcRenderer.invoke('cleanup:run'),
  newToken: () => ipcRenderer.invoke('token:new'),
  quit: () => ipcRenderer.invoke('app:quit'),
  shareStatus: () => ipcRenderer.invoke('share:status'),
  removeCode: () => ipcRenderer.invoke('code:remove'),
  setDemoOwn: (d) => ipcRenderer.invoke('demo:own', d),
  diag: (d) => ipcRenderer.send('diag:state', d),
  chooseSound: (slot) => ipcRenderer.invoke('sound:choose', slot),
  chooseBluetooth: (id) => ipcRenderer.invoke('bt:choose', id),
  on: (ch, fn) => {
    const ok = ['event:changed', 'uploads:status', 'bt:devices', 'print:late-error'];
    if (ok.includes(ch)) ipcRenderer.on(ch, (e, d) => fn(d));
  }
});
