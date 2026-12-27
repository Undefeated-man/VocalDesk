import { mkdtemp, readFile, rm } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { expect, it, vi } from 'vitest'

it('only opens or reveals the most recent committed output from the studio frame', async () => {
  const folder = await mkdtemp(join(tmpdir(), 'VocalDesk-export-'))
  const file = join(folder, '另存名称.wav')
  const handlers = new Map<string, (...args: unknown[]) => unknown>()
  const web = {
    mainFrame: { url: '' }, on() {}, setWindowOpenHandler() {},
    session: { setPermissionCheckHandler() {}, setPermissionRequestHandler() {} }
  }
  const sender = { sender: web, senderFrame: web.mainFrame }
  const shell = { openPath: vi.fn(async () => ''), showItemInFolder: vi.fn() }
  let ready!: () => void, desk!: Desk
  const startup = new Promise<void>(resolve => { ready = resolve })
  vi.doMock('electron', () => ({
    app: { isPackaged: true, whenReady: async () => {}, getPath: () => folder, on() {} },
    BrowserWindow: class {
      webContents = web
      once() {}
      loadURL(url: string) { web.mainFrame.url = url; ready() }
    },
    Menu: { buildFromTemplate() {}, setApplicationMenu() {} }, nativeTheme: { on() {} },
    dialog: {
      showSaveDialog: async () => ({ filePath: file }),
      showOpenDialog: async () => ({ filePaths: [folder] })
    },
    ipcMain: { handle: handlers.set.bind(handlers) },
    ipcRenderer: { invoke: async (name: string, ...args: unknown[]) => handlers.get(name)!(sender, ...args) },
    contextBridge: { exposeInMainWorld: (_name: string, api: Desk) => { desk = api } },
    shell
  }))
  try {
    await import('../../electron/main')
    await startup
    await import('../../electron/preload')
    expect(await desk.beginExport('wav', '原名')).toEqual({
      path: file, fileName: '另存名称.wav', folderPath: folder, isDirectory: false
    })
    await expect(desk.openPath(file)).rejects.toThrow()
    await desk.writeOutput(new Uint8Array([1, 2, 3]).buffer)
    await expect(desk.showItemInFolder(file)).rejects.toThrow()
    expect(await desk.endExport(true)).toBe(3)
    await expect(desk.openPath(folder)).rejects.toThrow()
    await expect(desk.showItemInFolder('file://' + file)).rejects.toThrow()
    expect(() => handlers.get('open-path')!({ ...sender, senderFrame: { ...web.mainFrame } }, file)).toThrow()
    expect(shell.openPath).not.toHaveBeenCalled()
    expect(shell.showItemInFolder).not.toHaveBeenCalled()
    await desk.openPath(file)
    await desk.showItemInFolder(file)
    expect(shell.openPath).toHaveBeenCalledWith(file)
    expect(shell.showItemInFolder).toHaveBeenCalledWith(file)
    shell.openPath.mockResolvedValueOnce('无法打开')
    await expect(desk.openPath(file)).rejects.toThrow('无法打开')

    expect(await desk.beginExport('stems', '分轨')).toMatchObject({ path: folder, isDirectory: true })
    await expect(desk.openPath(file)).rejects.toThrow()
    await desk.writeOutput(new Uint8Array([1]).buffer, '01-人声')
    await desk.endExport(false)
    await expect(desk.openPath(folder)).rejects.toThrow()
    await desk.beginExport('stems', '分轨')
    await desk.writeOutput(new Uint8Array([2]).buffer, '02-伴奏')
    expect(await desk.endExport(true)).toBeNull()
    expect(await readFile(join(folder, '02-伴奏.wav'))).toEqual(Buffer.from([2]))
    await desk.openPath(folder)
    await desk.showItemInFolder(folder)
    expect(shell.openPath).toHaveBeenLastCalledWith(folder)
    expect(shell.showItemInFolder).toHaveBeenLastCalledWith(folder)
    await desk.dismissExport()
    await expect(desk.openPath(folder)).rejects.toThrow()
    await expect(desk.showItemInFolder(folder)).rejects.toThrow()
  } finally {
    vi.doUnmock('electron')
    await rm(folder, { recursive: true, force: true })
  }
})
