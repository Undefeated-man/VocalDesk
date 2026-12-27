// @vitest-environment jsdom
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { act } from 'react'
import { createRoot, type Root } from 'react-dom/client'
import { encodeWav, exportStems, fusionMix } from '../audio/OfflineMixdown'
import { exportCover, videoFormat, type Cover } from '../audio/VideoCoverExporter'
import { ExportProgressCard } from '../components/ExportProgressCard'
import { useStudio, type Studio } from '../useStudio'

vi.mock('../audio/OfflineMixdown', async original => ({
  ...await original<typeof import('../audio/OfflineMixdown')>(),
  fusionMix: vi.fn(), encodeWav: vi.fn(), exportStems: vi.fn()
}))
vi.mock('../audio/VideoCoverExporter', () => ({ exportCover: vi.fn(), videoFormat: vi.fn() }))

const file = {
  path: 'D:\\作品\\大梦归.试听.wav', fileName: '大梦归.试听.wav', folderPath: 'D:\\作品', isDirectory: false
}
const bridge = {
  onCommand: () => () => {}, setTheme: async () => false, onDark: () => () => {},
  beginExport: vi.fn<Desk['beginExport']>(), writeOutput: vi.fn<Desk['writeOutput']>(),
  endExport: vi.fn<Desk['endExport']>(), openPath: vi.fn<Desk['openPath']>(),
  showItemInFolder: vi.fn<Desk['showItemInFolder']>(), dismissExport: vi.fn<Desk['dismissExport']>()
}
let root: Root, studio: Studio
function Harness() {
  studio = useStudio()
  return studio.exportProgress &&
    <ExportProgressCard progress={studio.exportProgress} dismiss={studio.dismissExportProgress}/>
}
const el = (selector: string) => document.querySelector<HTMLElement>(selector)!
const click = async (selector: string) => act(async () => el(selector).click())
const cancel = async () => act(async () => {
  // Escape fires a cancel event on the topmost native dialog.
  el('dialog').dispatchEvent(new Event('cancel', { cancelable: true }))
})

beforeEach(async () => {
  vi.stubGlobal('IS_REACT_ACT_ENVIRONMENT', true)
  vi.stubGlobal('desk', bridge)
  vi.stubGlobal('matchMedia', () => ({ matches: false }))
  vi.stubGlobal('localStorage', { getItem: () => null, setItem: () => {} })
  if (!HTMLDialogElement.prototype.showModal) {
    HTMLDialogElement.prototype.showModal = function () { this.open = true }
    HTMLDialogElement.prototype.close = function () { this.open = false }
  }
  bridge.beginExport.mockResolvedValue(file)
  bridge.writeOutput.mockResolvedValue(undefined)
  bridge.endExport.mockResolvedValue(1_250_000)
  bridge.dismissExport.mockResolvedValue(undefined)
  vi.mocked(encodeWav).mockReturnValue(new ArrayBuffer(8))
  document.body.innerHTML = '<button id="prior"></button><div id="root"></div>'
  el('#prior').focus()
  root = createRoot(el('#root'))
  await act(async () => root.render(<Harness/>))
})
afterEach(async () => {
  await act(async () => root.unmount())
  vi.useRealTimers()
  vi.resetAllMocks()
  vi.unstubAllGlobals()
})

it('keeps the same dialog through rendering, disk write, completion and both output actions', async () => {
  vi.useFakeTimers()
  let finishMix!: (mix: AudioBuffer) => void, finishWrite!: () => void
  vi.mocked(fusionMix).mockImplementation((_p, _assets, update) => {
    update(0.65)
    return new Promise(resolve => { finishMix = resolve })
  })
  bridge.writeOutput.mockImplementation(() => new Promise(resolve => { finishWrite = resolve }))
  await act(async () => studio.deliver('mix'))
  const dialog = el('dialog')
  expect(el('h2 span').textContent).toBe('大梦归.试听')
  expect(el('h2 span:last-child').textContent).toBe('.wav')
  expect(el('.exportPercent').textContent).toBe('64%')
  expect(el('[role=progressbar]').getAttribute('aria-valuenow')).toBe('64')
  expect(dialog.textContent).toContain('正在渲染混音')
  expect(dialog.querySelector('button')).toBeNull()
  await cancel()
  expect(bridge.dismissExport).not.toHaveBeenCalled()
  await act(async () => { vi.advanceTimersByTime(5000) })
  expect(el('.exportTiming').textContent).toBe('已用00:05预计剩余00:03')
  expect(el('.exportPercent').textContent).toBe('64%')
  await act(async () => finishMix({} as AudioBuffer))
  expect(dialog.textContent).toContain('正在写入 WAV')
  expect(dialog.querySelector('button')).toBeNull()
  expect(bridge.endExport).not.toHaveBeenCalled()
  await act(async () => finishWrite())
  expect(bridge.endExport).toHaveBeenCalledWith(true)
  expect(el('dialog.completed')).toBe(dialog)
  expect(el('[role=progressbar]').getAttribute('aria-valuenow')).toBe('100')
  expect(el('.exportTrack > div').style.width).toBe('100%')
  expect(dialog.textContent).toContain('已保存到 D:\\作品')
  expect(el('.exportActions .primary').textContent).toBe('打开')
  expect(document.activeElement).toBe(el('.exportActions .primary'))
  expect(el('.exportActions button').textContent).toBe('在文件夹中显示')
  await act(async () => { vi.advanceTimersByTime(30000); studio.command('settings') })
  expect(studio.sheet).toBeUndefined()
  expect(el('.exportTiming').textContent).toBe('用时00:05·1.3 MB')
  await click('.exportActions .primary')
  await click('.exportActions button')
  expect(bridge.openPath).toHaveBeenCalledWith(file.path)
  expect(bridge.showItemInFolder).toHaveBeenCalledWith(file.path)
  await click('[aria-label="关闭"]')
  expect(bridge.dismissExport).toHaveBeenCalledOnce()
  expect(el('dialog')).toBeNull()
  expect(studio.exportProgress).toBeUndefined()
  expect(document.activeElement).toBe(el('#prior'))
})

it('keeps a dotted stems directory intact and dismisses the completed card on Escape', async () => {
  const path = '/tmp/分轨.v2'
  bridge.beginExport.mockResolvedValue({ path, fileName: '分轨.v2', folderPath: path, isDirectory: true })
  bridge.endExport.mockResolvedValue(null)
  vi.mocked(exportStems).mockImplementation(async (_p, _assets, update, write) => {
    update(0.5, '第 1 / 2 轨 · 伴奏')
    await write('01-伴奏', new ArrayBuffer(8))
    update(1)
  })
  await act(async () => studio.deliver('stems'))
  expect(el('h2 span').textContent).toBe('分轨.v2')
  expect(el('.exportActions .primary').textContent).toBe('打开文件夹')
  bridge.openPath.mockRejectedValueOnce(new Error('unavailable'))
  await click('.exportActions .primary')
  expect(el('[role=status]').textContent).toContain('无法打开')
  await click('.exportActions button')
  expect(bridge.openPath).toHaveBeenCalledWith(path)
  expect(bridge.showItemInFolder).toHaveBeenCalledWith(path)
  await cancel()
  expect(bridge.dismissExport).toHaveBeenCalledOnce()
  expect(el('dialog')).toBeNull()
})

it.each(['mp4', 'webm'] as const)('completes a %s export after closing the cover editor', async extension => {
  const fileName = '大梦归.' + extension
  bridge.beginExport.mockResolvedValue({ ...file, fileName, path: file.folderPath + '\\' + fileName })
  vi.mocked(videoFormat).mockReturnValue({ extension, mimeType: 'video/' + extension })
  vi.mocked(exportCover).mockResolvedValue(new ArrayBuffer(8))
  await act(async () => studio.setSheet('video'))
  await act(async () => studio.deliver('video', {} as Cover))
  expect(studio.sheet).toBeUndefined()
  expect(el('h2 span:last-child').textContent).toBe('.' + extension)
  expect(studio.exportProgress?.phase).toBe('completed')
})

it('clears the card on cancellation or a failed disk write and releases the task lock', async () => {
  bridge.beginExport.mockResolvedValueOnce(null)
  await act(async () => studio.deliver('mix'))
  expect(el('dialog')).toBeNull()
  expect(bridge.endExport).not.toHaveBeenCalled()
  vi.mocked(fusionMix).mockResolvedValue({} as AudioBuffer)
  bridge.writeOutput.mockRejectedValueOnce(new Error('磁盘已满'))
  await act(async () => studio.deliver('mix'))
  expect(bridge.endExport).toHaveBeenCalledWith(false)
  expect(studio.message).toBe('磁盘已满')
  expect(studio.exportProgress).toBeUndefined()
  expect(studio.busy).toBe(false)
  await act(async () => studio.deliver('mix'))
  expect(studio.exportProgress?.phase).toBe('completed')
})
