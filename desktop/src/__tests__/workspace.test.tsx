// @vitest-environment jsdom
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { act } from 'react'
import { createRoot, type Root } from 'react-dom/client'
import { AudioEngine } from '../audio/AudioEngine'

let root: Root
const bridge = {
  mac: false,
  onCommand: () => () => {},
  setTheme: vi.fn(async (theme: Theme) => theme === 'dark'),
  onDark: () => () => {},
  directories: async () => ({ project: '', export: '' })
}
const button = (selector: string) => document.querySelector<HTMLButtonElement>(selector)!
const click = async (selector: string) => act(async () => button(selector).click())
const key = async (target: Element, key: string, code = key) => act(async () => {
  target.dispatchEvent(new KeyboardEvent('keydown', { key, code, bubbles: true, cancelable: true }))
})
beforeEach(async () => {
  vi.stubGlobal('IS_REACT_ACT_ENVIRONMENT', true)
  vi.stubGlobal('desk', bridge)
  vi.stubGlobal('matchMedia', () => ({ matches: false, addEventListener() {}, removeEventListener() {} }))
  vi.stubGlobal('ResizeObserver', class { observe() {} disconnect() {} })
  vi.spyOn(HTMLCanvasElement.prototype, 'getContext').mockImplementation(() => null)
  if (!HTMLDialogElement.prototype.showModal) {
    HTMLDialogElement.prototype.showModal = function () { this.open = true }
    HTMLDialogElement.prototype.close = function () { this.open = false }
  }
  Object.defineProperty(navigator, 'mediaDevices', { configurable: true, value: {
    enumerateDevices: async () => [], addEventListener() {}, removeEventListener() {}
  } })
  vi.stubGlobal('localStorage', {getItem: () => null, setItem: () => {}})
  document.body.innerHTML = '<div id="root"></div>'
  const { Workspace } = await import('../components/Workspace')
  root = createRoot(document.getElementById('root')!)
  await act(async () => { root.render(<Workspace/>) })
})
afterEach(async () => {
  await act(async () => root?.unmount())
  vi.restoreAllMocks()
  vi.unstubAllGlobals()
})

it('arms without starting, remembers record on Space and leaves inputs and sheets alone', async () => {
  const start = vi.spyOn(AudioEngine.prototype, 'start').mockImplementation(async function (this: AudioEngine, _p, _a, _n, options) {
    this.mode = options ? 'record' : 'play'
  })
  const stop = vi.spyOn(AudioEngine.prototype, 'stop').mockImplementation(async function (this: AudioEngine) {
    this.mode = undefined
    return { position: 0, take: undefined, start: 0 }
  })
  expect(document.querySelectorAll('.trackHeader')).toHaveLength(2)
  await click('.backing .trackTitle [aria-label="设为待录轨道"]')
  expect(document.querySelectorAll('.trackTitle .record')).toHaveLength(1)
  expect(button('.backing .trackTitle .record').textContent).toBe('R')
  expect(start).not.toHaveBeenCalled()
  await click('.playControls .record')
  await key(document.body, ' ', 'Space')
  expect(stop).toHaveBeenCalledOnce()
  await key(document.body, ' ', 'Space')
  expect(start).toHaveBeenCalledTimes(2)
  expect(start.mock.calls[1][3]).toMatchObject({ compensate: true })
  await key(document.body, ' ', 'Space')
  await key(document.querySelector('.tempo input')!, ' ', 'Space')
  await click('.actions button:last-child')
  await key(document.querySelector('dialog')!, ' ', 'Space')
  expect(start).toHaveBeenCalledTimes(2)
})

it('switches theme via popover, adds a track and edits Clear Vocal EQ', async () => {
  await click('.actions [aria-label^="切换系统"]')
  expect(document.querySelectorAll('.popover button')).toHaveLength(3)
  await click('.popover button:last-child')
  expect(document.documentElement.dataset.theme).toBe('dark')
  expect(document.querySelector('.popover')).toBeNull()
  await click('.trackActions [aria-haspopup]')
  await click('.popover button:last-child')
  expect(document.querySelectorAll('.trackRow')).toHaveLength(3)
  await click('.vocal .trackTitle [aria-label="轨道效果与人声预设"]')
  await click('.presets button:nth-child(2)')
  expect(document.querySelector('.presets .primary')?.textContent).toBe('清澈人声')
  expect(document.querySelectorAll('.eq .enabled')).toHaveLength(4)
  await click('.effectBody section:nth-child(2) input[type=checkbox]')
  expect(document.querySelector('.presets .modified')?.textContent).toBe('清澈人声')
  await click('.tools button:first-child')
  expect(document.querySelector('.presets .primary')?.textContent).toBe('清澈人声')
})

it('commits a title on Enter, cancels on Escape and navigates three lyrics lines', async () => {
  for (const [name, action] of [['测试工程', 'Enter'], ['丢弃', 'Escape']]) {
    await click('.projectBar .rename')
    const field = document.querySelector<HTMLInputElement>('.projectBar input.rename')!
    field.value = name
    await key(field, action)
    expect(button('.projectBar .rename').textContent).toBe('测试工程')
  }
  await click('.actions button:first-child')
  await click('.lyricTools [aria-label="编辑或导入歌词"]')
  const field = document.querySelector<HTMLTextAreaElement>('textarea')!
  await act(async () => {
    Object.getOwnPropertyDescriptor(HTMLTextAreaElement.prototype, 'value')!.set!.call(field, '甲\n乙\n丙')
    field.dispatchEvent(new Event('input', { bubbles: true }))
  })
  await click('dialog footer .primary')
  await key(document.body, 'ArrowRight')
  expect(document.querySelector('.currentLine')?.textContent).toBe('乙')
  expect(document.querySelector('.words')?.textContent).toBe('甲乙丙')
  await key(document.body, 'ArrowLeft')
  expect(document.querySelector('.currentLine')?.textContent).toBe('甲')
})
