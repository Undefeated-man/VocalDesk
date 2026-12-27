import { contextBridge, ipcRenderer, type IpcRendererEvent } from 'electron'

function subscribe<T>(channel: string, callback: (data: T) => void) {
  const handler = (_: IpcRendererEvent, value: T) => callback(value)
  ipcRenderer.on(channel, handler)
  return () => { ipcRenderer.removeListener(channel, handler) }
}
const api: Desk = {
  mac: process.platform === 'darwin',
  setTheme: mode => ipcRenderer.invoke('theme', mode),
  onDark: fn => subscribe('dark', fn),
  onCommand: fn => subscribe('command', fn),
  directories: () => ipcRenderer.invoke('directories'),
  chooseDirectory: (kind, reset) => ipcRenderer.invoke('directory', kind, reset),
  beginExport: (format, name) => ipcRenderer.invoke('export', format, name),
  writeOutput: (data, stem) => ipcRenderer.invoke('write', data, stem),
  endExport: success => ipcRenderer.invoke('end-export', success),
  dismissExport: () => ipcRenderer.invoke('dismiss-export'),
  openPath: filePath => ipcRenderer.invoke('open-path', filePath),
  showItemInFolder: filePath => ipcRenderer.invoke('show-item-in-folder', filePath),
  newProject: () => ipcRenderer.invoke('new-project'),
  beginSave: (name, manifest, copy) => ipcRenderer.invoke('save-project', name, manifest, copy),
  appendAudio: chunk => ipcRenderer.invoke('append-audio', chunk),
  openProject: () => ipcRenderer.invoke('open-project'),
  readAudio: () => ipcRenderer.invoke('read-audio'),
  finishProject: success => ipcRenderer.invoke('finish-project', success)
}
contextBridge.exposeInMainWorld('desk', api)
