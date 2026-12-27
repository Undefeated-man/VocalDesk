// @vitest-environment jsdom
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { act } from 'react'
import { createRoot, type Root } from 'react-dom/client'
import { CoverEditor } from '../components/CoverEditor'
import { RATE, createClip, createProject } from '../audio/TimelineModel'
import { fusionMix } from '../audio/OfflineMixdown'
import { drawCover, exportCover } from '../audio/VideoCoverExporter'
import { SubtitleTimelineBuilder } from '../audio/LyricsModel'
import { useStudio, type Studio } from '../useStudio'

vi.mock('../audio/OfflineMixdown', async importOriginal => ({
  ...await importOriginal<typeof import('../audio/OfflineMixdown')>(), fusionMix: vi.fn()
}))
vi.mock('../audio/VideoCoverExporter', async importOriginal => ({
  ...await importOriginal<typeof import('../audio/VideoCoverExporter')>(),
  drawCover: vi.fn(), exportCover: vi.fn(), videoFormat: () => ({ extension: 'mp4' })
}))

class Source {
  onended: (() => void) | null = null
  buffer?: AudioBuffer
  start = vi.fn()
  stop = vi.fn()
  connect = vi.fn()
  disconnect = vi.fn()
  constructor(readonly context: Clock) {}
}
class Clock {
  currentTime = 10
  destination = {}
  resume = vi.fn(async () => {})
  close = vi.fn(async () => {})
  sources: Source[] = []
  createBufferSource() {
    const source = new Source(this)
    this.sources.push(source)
    return source
  }
}

let root: Root, studio: Studio, clock: Clock
const mix = { duration: 6 } as AudioBuffer
const frames = new Map<number, FrameRequestCallback>()
const element = (selector: string) => document.querySelector<HTMLElement>(selector)!
const click = async (selector: string) => act(async () => element(selector).click())
const play = '.coverTransport button'
const rows = '.cueList .cue'
const lineButton = (n: number) => rows + ':nth-child(' + n + ') .cuePlay'
const seek = async (seconds: number) => act(async () => {
  const slider = element('.coverTransport input')
  Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value')!.set!.call(slider, String(seconds))
  slider.dispatchEvent(new Event('input', { bubbles: true }))
})
const tick = async (seconds: number) => act(async () => {
  clock.currentTime += seconds
  const callbacks = [...frames.values()]
  frames.clear()
  callbacks.forEach(cb => cb(0)) // no wall-clock progress
})
async function key(target: HTMLElement, code = 'Space') {
  const event = new KeyboardEvent('keydown', { key: code === 'Space' ? ' ' : code, code, bubbles: true, cancelable: true })
  await act(async () => { target.dispatchEvent(event) })
  return event.defaultPrevented
}
async function mount() {
  await act(async () => root.render(<CoverEditor s={studio}/>))
}

async function mountSavedStudio() {
  const lyrics = studio.project.lyrics.rawText
  const beginExport = vi.fn<Desk['beginExport']>().mockResolvedValue({
    path: '/tmp/夜航.mp4', fileName: '夜航.mp4', folderPath: '/tmp', isDirectory: false
  })
  vi.stubGlobal('matchMedia', () => ({ matches: false }))
  vi.stubGlobal('localStorage', { getItem: () => null, setItem() {} })
  vi.stubGlobal('desk', {
    setTheme: async () => false, onDark() {}, onCommand() {},
    beginSave: async () => true, appendAudio: async () => {}, finishProject: async () => {},
    beginExport, writeOutput: async () => {}, endExport: async () => 8, dismissExport: async () => {}
  })
  vi.mocked(exportCover).mockResolvedValue(new ArrayBuffer(8))
  function Host() {
    studio = useStudio()
    return studio.sheet === 'video' ? <CoverEditor s={studio}/> : null
  }
  await act(async () => root.render(<Host/>))
  studio.assets.set('take', { duration: 6, sampleRate: RATE, length: RATE * 6, numberOfChannels: 1,
    getChannelData: () => new Float32Array(RATE * 6), copyFromChannel: vi.fn(), copyToChannel: vi.fn() })
  await act(async () => studio.edit(p => {
    p.tracks[0].clips.push(createClip('take', '试音', RATE * 6))
    p.lyrics.rawText = lyrics
  }))
  await act(async () => studio.command('save'))
  expect(studio.dirty).toBe(false)
  await act(async () => studio.command('video'))
  return beginExport
}

const input = async (selector: string, value: string) => act(async () => {
  const field = element(selector)
  Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value')!.set!.call(field, value)
  field.dispatchEvent(new Event('input', { bubbles: true }))
})

beforeEach(() => {
  vi.stubGlobal('IS_REACT_ACT_ENVIRONMENT', true)
  clock = new Clock()
  vi.stubGlobal('AudioContext', class { constructor() { return clock } })
  let id = 0
  vi.stubGlobal('requestAnimationFrame', (cb: FrameRequestCallback) => { frames.set(++id, cb); return id })
  vi.stubGlobal('cancelAnimationFrame', (n: number) => frames.delete(n))
  if (!HTMLDialogElement.prototype.showModal) {
    HTMLDialogElement.prototype.showModal = function () { this.open = true }
    HTMLDialogElement.prototype.close = function () { this.open = false }
  }
  vi.mocked(fusionMix).mockResolvedValue(mix)
  const project = createProject()
  project.tracks[0].clips.push(createClip('take', '试音', RATE * 6))
  project.metronome = true
  project.countInBars = 2
  project.lyrics.rawText = '[00:01.00]甲\n[00:03.00]乙\n[00:05.00]丙'
  studio = { project, assets: new Map(), prefs: { tooltip: 0 }, busy: false, deliver: vi.fn(),
    setSheet: vi.fn() } as unknown as Studio
  document.body.innerHTML = '<div id="root"></div>'
  root = createRoot(element('#root'))
})
afterEach(async () => {
  await act(async () => root.unmount())
  expect(frames.size).toBe(0)
  vi.restoreAllMocks()
  vi.clearAllMocks()
  vi.unstubAllGlobals()
})

it.each(['cancel', 'escape', 'export'])('restores exact edits after %s, undo/redo and a new mix', async action => {
  const generate = vi.spyOn(SubtitleTimelineBuilder, 'autoGenerate')
  await mountSavedStudio()
  const original = studio.project
  await click('[aria-label="画面比例"] button:nth-child(2)')
  await click('[aria-label="封面背景"] button:nth-child(2)')
  await click('[aria-label="字幕字体"] button:nth-child(3)')
  await input('[aria-label="标题"]', '夜航')
  await input('[aria-label="演唱者"]', '艺人')
  await input('.coverControls .range input', '63')
  await input('[aria-label="第 1 屏字幕"]', '改过的词')
  const duration = element('[aria-label="第 1 屏时长"]') as HTMLInputElement
  duration.focus()
  duration.value = '2.1375'
  if (action === 'escape') await key(duration, 'Escape')
  else if (action === 'cancel') await click('footer button')
  else {
    await click('footer .primary')
    expect(studio.exportProgress?.phase).toBe('completed')
    expect(vi.mocked(exportCover).mock.lastCall?.[2].screens).toEqual(studio.project.videoCover?.screens)
    await act(async () => studio.dismissExportProgress())
  }
  expect(studio.sheet).toBeUndefined()
  expect(studio.dirty).toBe(true)
  const tuned = studio.project.videoCover!
  expect(tuned).toEqual({
    ratio: '9:16', font: '宋体', background: '流光律动', title: '夜航', subtitle: '艺人', dimming: 0.63,
    screens: [
      { text: '改过的词', startSec: 1, durationSec: 2.1375 },
      { text: '乙', startSec: 1 + 2.1375, durationSec: 2 },
      { text: '丙', startSec: 1 + 2.1375 + 2, durationSec: 1 }
    ]
  })
  await act(async () => studio.undo())
  expect(studio.project).toBe(original)
  expect(studio.dirty).toBe(false)
  await act(async () => studio.undo(true))
  await act(async () => studio.update(studio.track.id, t => {
    t.fx.reverb.enabled = true
    t.fx.reverb.wet = 30
  }, 'mix'))
  await act(async () => studio.command('video'))
  expect(generate).toHaveBeenCalledOnce()
  expect(vi.mocked(drawCover).mock.lastCall?.[1]).toEqual(tuned)
  expect(element('[aria-label="字幕字体"] .primary').textContent).toBe('宋体')
  const rearrange = Array.from(document.querySelectorAll<HTMLButtonElement>('.subtitles button'))
    .find(button => button.textContent === '按音频自动重排')!
  await act(async () => rearrange.click())
  await click('footer button')
  expect(studio.project.videoCover?.screens.map(line => line.startSec)).toEqual([1, 3, 5])
  expect(studio.project.videoCover?.font).toBe(tuned.font)
  expect(tuned.screens[1].startSec).toBe(1 + 2.1375)
})

it('keeps audition, reverted changes and cancelled export panels out of project history', async () => {
  const beginExport = await mountSavedStudio()
  const original = studio.project
  await click(lineButton(2))
  await click('[aria-label="字幕字体"] button:last-child')
  await click('[aria-label="字幕字体"] button:first-child')
  await click('footer button')
  expect(studio.project).toBe(original)
  expect(studio.dirty).toBe(false)
  await act(async () => studio.command('video'))
  await click(rows + ' [aria-label="延长0.5s"]')
  beginExport.mockResolvedValueOnce(null)
  await click('footer .primary')
  expect(studio.sheet).toBe('video')
  expect(studio.project).toBe(original)
  await click('footer button')
  expect(studio.project.videoCover?.screens[1].startSec).toBe(3.5)
  await act(async () => studio.undo())
  expect(studio.project).toBe(original)
  await act(async () => studio.command('video'))
  await click(lineButton(1))
  await key(element('dialog'), 'Escape')
  expect(studio.canRedo).toBe(true)
  expect(studio.dirty).toBe(false)
})

it.each(['image', 'video'])('recreates local %s and font resources across save, mix and reopen', async kind => {
  const revoke = vi.fn()
  const create = vi.fn().mockReturnValueOnce('blob:first').mockReturnValueOnce('blob:second')
  vi.stubGlobal('URL', class extends URL {
    static createObjectURL = create
    static revokeObjectURL = revoke
  })
  vi.stubGlobal('Image', class { decode = async () => {} })
  vi.spyOn(HTMLMediaElement.prototype, 'src', 'set').mockImplementation(function (this: HTMLMediaElement) {
    this.dispatchEvent(new Event('loadeddata'))
  })
  vi.spyOn(HTMLMediaElement.prototype, 'pause').mockImplementation(() => {})
  vi.stubGlobal('FontFace', class {
    constructor(readonly family: string) {}
    async load() { return this }
  })
  const fonts = new Set<FontFace>()
  Object.defineProperty(document, 'fonts', { configurable: true, value: fonts })
  const choose = async (selector: string, file: File) => act(async () => {
    const field = element(selector)
    Object.defineProperty(field, 'files', { value: [file] })
    field.dispatchEvent(new Event('change', { bubbles: true }))
  })
  const mediaFile = new File([], kind === 'image' ? '封面.png' : '背景.mp4')
  const fontFile = new File([], '字体.ttf')
  Object.defineProperty(fontFile, 'arrayBuffer', { value: async () => new ArrayBuffer(8) })
  try {
    await mountSavedStudio()
    await click('[aria-label="封面背景"] button:nth-child(' + (kind === 'image' ? 3 : 4) + ')')
    await choose('input[accept="' + kind + '/*"]', mediaFile)
    await choose('input[accept^=".ttf"]', fontFile)
    const first = vi.mocked(drawCover).mock.lastCall![1]
    expect(first.visual).toBeDefined()
    expect(first.customFont).toBeTruthy()
    await click('footer button')
    expect(revoke).toHaveBeenCalledWith('blob:first')
    expect(fonts.size).toBe(0)
    await act(async () => studio.update(studio.track.id, t => { t.volume = 0.8 }, 'mix'))
    await act(async () => studio.command('save'))
    const saved = studio.project
    expect(saved.videoCover?.mediaFile).toBe(mediaFile)
    expect(saved.videoCover?.fontFile).toBe(fontFile)
    expect(saved.videoCover).not.toHaveProperty('visual')
    expect(saved.videoCover).not.toHaveProperty('customFont')
    await act(async () => studio.command('video'))
    expect(create).toHaveBeenLastCalledWith(mediaFile)
    const restored = vi.mocked(drawCover).mock.lastCall![1]
    expect(restored.visual).toBeDefined()
    expect(restored.visual).not.toBe(first.visual)
    expect(restored.customFont).toBe([...fonts][0].family)
    expect(restored.customFont).not.toBe(first.customFont)
    await click('footer .primary')
    expect(vi.mocked(exportCover).mock.lastCall?.[2].visual).toBe(restored.visual)
    expect(revoke).toHaveBeenCalledWith('blob:second')
    expect(fonts.size).toBe(0)
    expect(studio.project).toBe(saved)
    expect(studio.dirty).toBe(false)
  } finally { Reflect.deleteProperty(document, 'fonts') }
})

it('preserves an intentionally empty subtitle list', async () => {
  await mountSavedStudio()
  for (let i = 0; i < 3; i++) await click(rows + ' [aria-label="删除本屏"]')
  await click('footer button')
  await act(async () => studio.command('video'))
  expect(studio.project.videoCover?.screens).toEqual([])
  expect(document.querySelectorAll(rows)).toHaveLength(0)
})

it('plays the export mix on the audio clock, pauses, resumes and replays from the end', async () => {
  const original = structuredClone(studio.project)
  await mount()
  expect(document.querySelector('.chosen')).toBeNull()
  expect(element(play).dataset.tip).toBe('试听音频与字幕对齐（空格）')
  await click(play)
  expect(element(play).textContent).toBe('暂停')
  expect(fusionMix).toHaveBeenCalledWith(studio.project, studio.assets, expect.any(Function))
  const first = clock.sources[0]
  expect(first.buffer).toBe(mix)
  expect(first.start).toHaveBeenCalledWith(10, 0)
  await tick(1.25)
  expect(element('.chosen')).toBe(element(rows))
  expect(vi.mocked(drawCover).mock.lastCall?.slice(2)).toEqual([1.25, 6])
  expect(element('.coverTransport span').textContent).toBe('00:01.3 / 00:06.0')
  await click(play)
  expect(first.stop).toHaveBeenCalledOnce()
  expect(frames.size).toBe(0)
  await tick(2)
  await click(play)
  expect(clock.sources[1].start).toHaveBeenCalledWith(13.25, 1.25)
  await act(async () => clock.sources[1].onended?.())
  expect(element(play).textContent).toBe('试听')
  expect(document.querySelector('.chosen')).toBeNull()
  expect(frames.size).toBe(0)
  await click(play)
  expect(clock.sources[2].start).toHaveBeenCalledWith(13.25, 0)
  expect(fusionMix).toHaveBeenCalledOnce()
  expect(studio.project).toEqual(original)
})

it('seeks a paused frame and ripples durations without restarting full-song playback', async () => {
  await mount()
  const second = rows + ':nth-child(2)'
  await click(second)
  expect(clock.sources).toHaveLength(0)
  expect(vi.mocked(drawCover).mock.lastCall?.[2]).toBe(3)
  await seek(2.25)
  expect(vi.mocked(drawCover).mock.lastCall?.[2]).toBe(2.25)
  await click(second)
  await click(play)
  expect(clock.sources[0].start).toHaveBeenCalledWith(10, 3)
  await tick(0.125)
  await click(rows + ' [aria-label="延长0.5s"]')
  expect(element('.chosen')).toBe(element(rows))
  expect(vi.mocked(drawCover).mock.lastCall?.[2]).toBe(3.125)
  await click(rows + ' [aria-label="缩短0.5s"]')
  expect(element('.chosen')).toBe(element(second))
  expect(clock.sources).toHaveLength(1)
  expect(clock.sources[0].stop).not.toHaveBeenCalled()
  await click(rows)
  expect(clock.sources[1].start).toHaveBeenCalledWith(10.125, 1)
  await seek(5.2)
  expect(clock.sources[1].disconnect).toHaveBeenCalledOnce()
  expect(clock.sources[2].start).toHaveBeenCalledWith(10.125, 5.2)
  expect(element('.chosen')).toBe(element(rows + ':last-child'))
  expect(frames.size).toBe(1)
})

it('plays only the requested line and stops at its end even when the canvas tick is late', async () => {
  await mount()
  expect(element(lineButton(1)).dataset.tip).toBe('试听当前这一句')
  await click(lineButton(1))
  const source = clock.sources[0]
  expect(source.start).toHaveBeenCalledWith(10, 1)
  expect(source.stop).toHaveBeenCalledWith(12) // audio clock 10 + (3 - 1)
  expect(element(lineButton(1)).dataset.tip).toBe('停止单句试听')
  expect(document.querySelectorAll('[aria-label="停止单句试听"]')).toHaveLength(1)
  await tick(1.875)
  expect(element('.chosen')).toBe(element(rows))
  await tick(0.25)
  expect(source.disconnect).toHaveBeenCalledOnce()
  expect(vi.mocked(drawCover).mock.lastCall?.[2]).toBe(3)
  expect(element(lineButton(1)).dataset.tip).toBe('试听当前这一句')
  expect(frames.size).toBe(0)
})

it('switches directly to another line and stops immediately on a second click', async () => {
  await mount()
  await click(lineButton(2))
  const first = clock.sources[0]
  const staleEnd = first.onended
  await tick(0.25)
  await click(lineButton(1))
  expect(first.disconnect).toHaveBeenCalledOnce()
  expect(first.stop).toHaveBeenLastCalledWith()
  expect(clock.sources[1].start).toHaveBeenCalledWith(10.25, 1)
  expect(clock.sources[1].stop).toHaveBeenCalledWith(12.25)
  await act(async () => staleEnd?.())
  expect(element(lineButton(2)).dataset.tip).toBe('试听当前这一句')
  expect(element(lineButton(1)).dataset.tip).toBe('停止单句试听')
  await tick(0.5)
  await click(lineButton(1))
  expect(clock.sources[1].stop).toHaveBeenLastCalledWith()
  expect(clock.sources[1].disconnect).toHaveBeenCalledOnce()
  expect(vi.mocked(drawCover).mock.lastCall?.[2]).toBe(1.5)
  expect(document.querySelector('[aria-label="停止单句试听"]')).toBeNull()
  expect(frames.size).toBe(0)
})

it('reschedules the audio cutoff in place and cuts immediately when shortened behind the cursor', async () => {
  await mount()
  await click(lineButton(1))
  const source = clock.sources[0]
  await tick(1.75)
  await click(rows + ' [aria-label="延长0.5s"]')
  expect(source.stop).toHaveBeenLastCalledWith(12.5)
  await tick(0.5)
  expect(element('.chosen')).toBe(element(rows))
  await click(rows + ' [aria-label="缩短0.1s"]')
  expect(source.stop).toHaveBeenLastCalledWith(12.4)
  expect(clock.sources).toHaveLength(1)
  expect(source.disconnect).not.toHaveBeenCalled()
  await click(rows + ' [aria-label="缩短0.5s"]')
  expect(source.disconnect).toHaveBeenCalledOnce()
  expect(vi.mocked(drawCover).mock.lastCall?.[2]).toBeCloseTo(2.9)
  expect(frames.size).toBe(0)
})

it.each(['left play', 'scrubber'])('clears the single-line limit with %s and continues past the cue', async action => {
  await mount()
  await click(lineButton(1))
  await tick(0.25)
  if (action === 'left play') {
    expect(element(play).textContent).toBe('试听')
    await click(play)
    expect(clock.sources).toHaveLength(1)
    expect(clock.sources[0].stop).toHaveBeenLastCalledWith(15)
    expect(vi.mocked(drawCover).mock.lastCall?.[2]).toBe(1.25)
    await tick(2)
  } else {
    await seek(2.75)
    expect(clock.sources[1].stop).not.toHaveBeenCalled()
    await tick(0.5)
  }
  expect(element(play).textContent).toBe('暂停')
  expect(element(lineButton(1)).dataset.tip).toBe('试听当前这一句')
  expect(element('.chosen')).toBe(element(rows + ':nth-child(2)'))
  expect(vi.mocked(drawCover).mock.lastCall?.[2]).toBe(3.25)
  expect(frames.size).toBe(1)
})

it('handles an edit or left play after the audio stop but before the next frame', async () => {
  await mount()
  await click(lineButton(1))
  clock.currentTime = 12
  await click(rows + ' [aria-label="延长0.5s"]')
  expect(element(lineButton(1)).dataset.tip).toBe('试听当前这一句')
  expect(vi.mocked(drawCover).mock.lastCall?.[2]).toBe(3)
  await click(lineButton(1))
  clock.currentTime = 14.5
  await click(play)
  expect(element(play).textContent).toBe('暂停')
  expect(clock.sources[2].start).toHaveBeenCalledWith(14.5, 3.5)
  expect(clock.sources[2].stop).not.toHaveBeenCalled()
})

it('clips overlapping LRC lines to the following timestamp and the last line to the mix', async () => {
  studio.project.lyrics.rawText = '[00:01.00]甲\n[00:01.25]乙\n[00:05.75]丙'
  await mount()
  await click(lineButton(1))
  expect(clock.sources[0].stop).toHaveBeenCalledWith(10.25)
  await act(async () => clock.sources[0].onended?.())
  expect(vi.mocked(drawCover).mock.lastCall?.[2]).toBe(1.25)
  await click(lineButton(3))
  expect(clock.sources[1].stop).toHaveBeenCalledWith(10.25)
  await act(async () => clock.sources[1].onended?.())
  expect(vi.mocked(drawCover).mock.lastCall?.[2]).toBe(6)
  expect(frames.size).toBe(0)
})

it('does not transfer an audition to the next lyric when its row is removed', async () => {
  await mount()
  await click(lineButton(1))
  await click(rows + ' [aria-label="删除本屏"]')
  expect(clock.sources[0].disconnect).toHaveBeenCalledOnce()
  expect(document.querySelectorAll(rows)).toHaveLength(2)
  expect(element(lineButton(1)).dataset.tip).toBe('试听当前这一句')
  expect(frames.size).toBe(0)
})

it('scopes Space to the dialog and keeps editing focus while the active line changes', async () => {
  await mount()
  expect(await key(element('dialog'))).toBe(true)
  for (const selector of ['[aria-label="标题"]', '[aria-label="演唱者"]', rows + ' input']) {
    const field = element(selector)
    field.focus()
    expect(await key(field)).toBe(false)
    expect(element(play).textContent).toBe('暂停')
  }
  await tick(3.25)
  expect(document.activeElement).toBe(element(rows + ' input'))
  expect(element('.chosen')).toBe(element(rows + ':nth-child(2)'))
  element(rows + ' input').blur()
  await key(element('dialog'))
  expect(element(play).textContent).toBe('试听')
})

it.each(['cancel', 'escape', 'export', 'unmount'])('releases audio and animation on %s', async action => {
  await mount()
  await click(play)
  const source = clock.sources[0]
  if (action === 'cancel') await click('footer button')
  if (action === 'escape') await key(element('dialog'), 'Escape')
  if (action === 'export') await click('footer .primary')
  if (action === 'unmount') await act(async () => root.render(null))
  expect(source.stop).toHaveBeenCalledOnce()
  expect(source.disconnect).toHaveBeenCalledOnce()
  expect(source.onended).toBeNull()
  expect(clock.close).toHaveBeenCalledOnce()
  expect(frames.size).toBe(0)
  if (action === 'export') {
    expect(studio.deliver).toHaveBeenCalledWith('video', expect.any(Object), expect.any(Promise))
    expect(source.stop).toHaveBeenCalledBefore(vi.mocked(studio.deliver))
  } else if (action !== 'unmount') expect(studio.setSheet).toHaveBeenCalledWith(undefined)
})

it('cannot start a pending offline render after closing', async () => {
  let finish!: (buffer: AudioBuffer) => void
  vi.mocked(fusionMix).mockReturnValueOnce(new Promise(resolve => { finish = resolve }))
  await mount()
  await click(play)
  await click('footer button')
  await act(async () => finish(mix))
  expect(clock.sources).toHaveLength(0)
  expect(clock.close).toHaveBeenCalledOnce()
  expect(frames.size).toBe(0)
})

it('pauses the workspace before opening and leaves its cursor and undo history intact', async () => {
  vi.stubGlobal('matchMedia', () => ({ matches: false }))
  vi.stubGlobal('localStorage', { getItem: () => null, setItem() {} })
  vi.stubGlobal('desk', { setTheme: async () => false, onDark() {}, onCommand() {} })
  function Host() {
    studio = useStudio()
    return studio.sheet === 'video' ? <CoverEditor s={studio}/> : null
  }
  await act(async () => root.render(<Host/>))
  await act(async () => studio.edit(p => { p.tracks[0].clips.push(createClip('take', '试音', RATE * 6)) }))
  const project = studio.project
  const engine = studio.engine
  vi.spyOn(engine, 'start').mockImplementation(async () => { engine.mode = 'play' })
  const stop = vi.spyOn(engine, 'stop').mockImplementation(async () => {
    expect(studio.sheet).toBeUndefined()
    engine.mode = undefined
    return { position: RATE * 2, take: undefined, start: 0 }
  })
  await act(async () => studio.toggle('play'))
  await act(async () => studio.command('video'))
  expect(stop).toHaveBeenCalledOnce()
  expect(studio.mode).toBeUndefined()
  await click(play)
  await seek(4)
  await click('footer button')
  expect(studio.sheet).toBeUndefined()
  expect(studio.frame).toBe(RATE * 2)
  expect(studio.project).toBe(project)
  await act(async () => studio.undo())
  expect(studio.dirty || studio.canUndo).toBe(false)
})

it('keeps a muted movie on the audio clock, including paused seeks and loop crossings', async () => {
  let movie!: HTMLMediaElement
  vi.stubGlobal('URL', class extends URL {
    static createObjectURL = () => 'blob:local-movie'
    static revokeObjectURL = vi.fn()
  })
  vi.spyOn(HTMLMediaElement.prototype, 'duration', 'get').mockReturnValue(2)
  vi.spyOn(HTMLMediaElement.prototype, 'src', 'set').mockImplementation(function (this: HTMLMediaElement) {
    movie = this
    this.dispatchEvent(new Event('loadeddata'))
  })
  const start = vi.spyOn(HTMLMediaElement.prototype, 'play').mockResolvedValue()
  const pause = vi.spyOn(HTMLMediaElement.prototype, 'pause').mockImplementation(() => {})
  await mount()
  await click('[aria-label="封面背景"] button:last-child')
  const file = element('input[accept="video/*"]')
  Object.defineProperty(file, 'files', { value: [new File([], 'test.mp4')] })
  await act(async () => { file.dispatchEvent(new Event('change', { bubbles: true })) })
  expect(movie.muted && movie.loop).toBe(true)
  await seek(3.25)
  expect(movie.currentTime).toBe(1.25)
  expect(start).not.toHaveBeenCalled()
  await click(play)
  expect(start).toHaveBeenCalledOnce()
  await tick(1)
  expect(movie.currentTime).toBe(0.25)
  await click(lineButton(2))
  expect(movie.currentTime).toBe(1)
  pause.mockClear()
  await tick(2.05)
  expect(pause).toHaveBeenCalled()
  expect(movie.currentTime).toBe(1) // end at 5s, loop length 2s
  expect(vi.mocked(drawCover).mock.lastCall?.[2]).toBe(5)
  expect(frames.size).toBe(0)
  await click(play)
  pause.mockClear()
  await click('footer .primary')
  expect(pause).toHaveBeenCalled()
  expect(frames.size).toBe(0)
})
