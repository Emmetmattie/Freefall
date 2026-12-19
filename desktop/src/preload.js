'use strict';
const { contextBridge, ipcRenderer } = require('electron');
contextBridge.exposeInMainWorld('freefall', {
  ask: (what, ...a) => ipcRenderer.invoke('ask', what, ...a),
  tell: (what, ...a) => ipcRenderer.send('tell', what, ...a),
  on: (what, f) => ipcRenderer.on(what, (_, ...a) => f(...a)),
});
