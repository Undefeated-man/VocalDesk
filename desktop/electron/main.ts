import { app, BrowserWindow, dialog, ipcMain, Menu, nativeTheme, shell, type MenuItemConstructorOptions } from 'electron'
import { join, dirname, basename, isAbsolute } from 'node:path'
import { lstat, readFile, writeFile, rename, rm } from 'node:fs/promises'
import { pathToFileURL } from 'node:url'
import { randomUUID } from 'node:crypto'
import { ProjectReader, ProjectWriter } from './projects'

const mac = process.platform === 'darwin'
const dev = !app.isPackaged && process.argv.includes('--dev')
const renderer = dev ? 'http://127.0.0.1:5173/' : pathToFileURL(join(__dirname, '../dist/index.html')).href
const suffix = '.vocaldesk-project.json'
const folders = { project: '', export: '' }
let studio: BrowserWindow
let projectPath = ''
let active: ProjectReader | ProjectWriter | undefined
let output: { path: string; format: OutputFormat; writtenBytes: number } | undefined
let completedOutput: typeof output
let dialogOpen = false

function clean(name: string) {
  const safe = basename(name).replace(/[<>:"/\\|?*\u0000-\u001f]/g, '-').slice(0, 130).trim().replace(/[. ]+$/, '')
  return (!safe || /^(con|prn|aux|nul|com\d|lpt\d)(\.|$)/i.test(safe)) ? 'VocalDesk' : safe
}
async function panel<T>(fn: () => Promise<T>) {
  if (dialogOpen) throw new Error('已有文件面板打开')
  dialogOpen = true
  try { return await fn() }
  finally { dialogOpen = false }
}
function handle<A extends unknown[]>(name: string, fn: (...args: A) => unknown) {
  ipcMain.handle(name, (event, ...args) => {
    if (event.sender !== studio.webContents || event.senderFrame !== studio.webContents.mainFrame ||
        event.senderFrame.url !== renderer) throw new Error('无效的窗口')
    return fn(...args as A)
  })
}
async function pickSave(name: string, ext: string, kind: Folder) {
  const filename = clean(name) + '.' + ext
  const selected = await panel(() => dialog.showSaveDialog(studio, {
    defaultPath: folders[kind] ? join(folders[kind], filename) : filename,
    filters: [{ name: kind === 'project' ? 'VocalDesk 工程' : ext.toUpperCase(), extensions: [ext] }]
  }))
  if (selected.canceled || !selected.filePath) return ''
  if (!selected.filePath.toLowerCase().endsWith('.' + ext)) throw new Error('文件名须以 .' + ext + ' 结尾')
  return selected.filePath
}
async function pickDirectory(path: string) {
  const result = await panel(() => dialog.showOpenDialog(studio, {
    properties: ['openDirectory', 'createDirectory'], defaultPath: path || undefined
  }))
  return result.canceled ? '' : result.filePaths[0]
}

// Never turn renderer-provided strings into a general-purpose shell launcher.
async function checkedExportPath(filePath: string) {
  const target = completedOutput
  if (!target || filePath !== target.path || !isAbsolute(filePath)) throw new Error('无效的导出路径')
  const info = await lstat(filePath)
  if (target !== completedOutput || !(target.format === 'stems' ? info.isDirectory() : info.isFile())) {
    throw new Error('导出位置已变更')
  }
  return target.path
}

function setupFiles(config: string) {
  handle('directories', () => folders)
  handle('directory', async (kind: Folder, reset: boolean) => {
    if (kind !== 'project' && kind !== 'export') throw new Error('目录类型错误')
    folders[kind] = reset ? '' : (await pickDirectory(folders[kind])) || folders[kind]
    await writeFile(config, JSON.stringify(folders))
    return folders[kind]
  })
  handle('new-project', () => { projectPath = '' })
  handle('save-project', async (name: string, manifest: string, copy: boolean) => {
    if (active) throw new Error('正在处理工程')
    const path = (!copy && projectPath) || await pickSave(name, suffix.slice(1), 'project')
    if (!path) return false
    active = new ProjectWriter(path)
    try { await active.begin(manifest) }
    catch (e) { await active.finish(false); active = undefined; throw e }
    return true
  })
  handle('append-audio', (chunk: AudioChunk) => {
    if (!(active instanceof ProjectWriter)) throw new Error('工程未打开')
    return active.append(chunk)
  })
  handle('open-project', async () => {
    if (active) throw new Error('正在处理工程')
    const r = await panel(() => dialog.showOpenDialog(studio, {
      properties: ['openFile'], defaultPath: folders.project || undefined,
      filters: [{ name: 'VocalDesk 工程', extensions: ['json'] }]
    }))
    if (r.canceled) return null
    const path = r.filePaths[0]
    if (!path.toLowerCase().endsWith(suffix)) throw new Error('请选择 ' + suffix + ' 工程文件')
    active = new ProjectReader(path)
    try { return await active.begin() }
    catch (e) { await active.finish(false); active = undefined; throw e }
  })
  handle('read-audio', () => {
    if (!(active instanceof ProjectReader)) throw new Error('工程未打开')
    return active.read()
  })
  handle('finish-project', async (success: boolean) => {
    if (!active) return
    const file = active
    active = undefined
    await file.finish(success)
    if (success) projectPath = file.path
  })
  handle('export', async (format: OutputFormat, name: string) => {
    if (output || !['stems', 'wav', 'webm', 'mp4'].includes(format)) throw new Error('无法开始导出')
    completedOutput = undefined
    const isDirectory = format === 'stems'
    const path = isDirectory ? await pickDirectory(folders.export) : await pickSave(name, format, 'export')
    if (!path) return null
    output = { path, format, writtenBytes: 0 }
    return {
      path, fileName: basename(path) || path, folderPath: isDirectory ? path : dirname(path), isDirectory
    } satisfies ExportDestination
  })
  handle('write', async (data: ArrayBuffer, stem?: string) => {
    if (!output || !(data instanceof ArrayBuffer) || !data.byteLength) throw new Error('没有可写入的音频或视频')
    const target = output
    const { path, format } = target
    if (format === 'stems') {
      const name = clean(stem ?? '')
      for (let i = 1; ; i++) {
        const dest = join(path, name + (i > 1 ? ' (' + i + ')' : '') + '.wav')
        try { await writeFile(dest, new Uint8Array(data), { flag: 'wx' }); break }
        catch (e) { if ((e as NodeJS.ErrnoException).code !== 'EEXIST') throw e }
      }
    } else {
      const temp = join(dirname(path), randomUUID() + '.tmp')
      try {
        await writeFile(temp, new Uint8Array(data), { flag: 'wx' })
        await rename(temp, path)
      } finally { await rm(temp, { force: true }) }
    }
    target.writtenBytes += data.byteLength
  })
  handle('end-export', (success: boolean) => {
    const target = output
    output = undefined
    if (success !== true) return null
    if (!target?.writtenBytes) throw new Error('未写入导出文件')
    completedOutput = target
    return target.format === 'stems' ? null : target.writtenBytes
  })
  handle('dismiss-export', () => { completedOutput = undefined })
  handle('open-path', async (filePath: string) => {
    const error = await shell.openPath(await checkedExportPath(filePath))
    if (error) throw new Error(error)
  })
  handle('show-item-in-folder', async (filePath: string) => {
    shell.showItemInFolder(await checkedExportPath(filePath))
  })
}

function menu() {
  const item = (label: string, cmd: Command, accelerator?: string): MenuItemConstructorOptions =>
    ({ label, accelerator, click: () => studio.webContents.send('command', cmd) })
  const template: MenuItemConstructorOptions[] = [
    { label: '工程', submenu: [
      item('新建工程', 'new', 'CmdOrCtrl+N'), item('打开工程…', 'open', 'CmdOrCtrl+O'),
      item('保存工程', 'save', 'CmdOrCtrl+S'), item('另存为…', 'saveAs', 'CmdOrCtrl+Shift+S'),
      { type: 'separator' }, item('导入音频…', 'import', 'CmdOrCtrl+I'), { role: 'close', label: '关闭' }
    ] },
    { label: '编辑', submenu: [
      { role: 'cut', label: '剪切' }, { role: 'copy', label: '复制' },
      { role: 'paste', label: '粘贴' }, { role: 'selectAll', label: '全选' }
    ] },
    { label: '导出', submenu: [
      item('融合混音', 'mix', 'CmdOrCtrl+E'), item('全部分轨文件', 'stems', 'CmdOrCtrl+Shift+E'),
      item('字幕封面视频', 'video', 'CmdOrCtrl+Alt+E')
    ] },
    { label: '设置', submenu: [item('偏好设置…', 'settings', 'CmdOrCtrl+,')] }
  ]
  if (mac) template.unshift({ role: 'appMenu' })
  Menu.setApplicationMenu(Menu.buildFromTemplate(template))
}

app.whenReady().then(async () => {
  const config = join(app.getPath('userData'), 'directories.json')
  try {
    const saved = JSON.parse(await readFile(config, 'utf8'))
    for (const kind of ['project', 'export'] as const) if (typeof saved[kind] === 'string') folders[kind] = saved[kind]
  } catch { /* First launch uses native dialog defaults. */ }
  studio = new BrowserWindow({
    width: 1280, height: 780, minWidth: 1110, minHeight: 650,
    show: false, title: 'VocalDesk', autoHideMenuBar: !mac,
    titleBarStyle: mac ? 'hidden' : 'default',
    backgroundColor: nativeTheme.shouldUseDarkColors ? '#141923' : '#F4F5F7',
    icon: join(__dirname, '../build/icon.png'),
    webPreferences: {
      contextIsolation: true, nodeIntegration: false, sandbox: true,
      preload: join(__dirname, 'preload.js'), backgroundThrottling: false
    }
  })
  const web = studio.webContents
  web.setWindowOpenHandler(() => ({ action: 'deny' }))
  web.on('will-navigate', event => event.preventDefault())
  web.session.setPermissionCheckHandler((contents, permission, _origin, details) =>
    contents === web && web.getURL() === renderer && permission === 'media' && details.mediaType === 'audio')
  web.session.setPermissionRequestHandler((contents, permission, respond, details) =>
    respond(contents === web && web.getURL() === renderer && permission === 'media' &&
      'mediaTypes' in details && details.mediaTypes?.length === 1 && details.mediaTypes[0] === 'audio'))
  handle('theme', (source: Theme) => {
    if (['system', 'light', 'dark'].includes(source)) nativeTheme.themeSource = source
    return nativeTheme.shouldUseDarkColors
  })
  nativeTheme.on('updated', () => { if (!web.isDestroyed()) web.send('dark', nativeTheme.shouldUseDarkColors) })
  setupFiles(config)
  menu()
  studio.once('ready-to-show', () => studio.show())
  web.on('will-prevent-unload', () => {
    if (dialogOpen) return
    void panel(() => dialog.showMessageBox(studio, {
      type: 'question', message: '关闭后将丢失未保存的修改，或中断当前操作。',
      buttons: ['继续编辑', '放弃并关闭'], cancelId: 0, defaultId: 0
    })).then(async r => {
      if (r.response === 1) {
        await active?.finish(false)
        studio.destroy()
      }
    })
  })
  await studio.loadURL(renderer)
})
app.on('window-all-closed', () => app.quit())
