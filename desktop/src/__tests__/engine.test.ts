import { afterEach, expect, it, vi } from 'vitest'
import { AudioEngine } from '../audio/AudioEngine'
import { bounce, exportStems, fusionMix } from '../audio/OfflineMixdown'
import { RATE, createClip, createProject } from '../audio/TimelineModel'

// A node-level scheduling probe, not an acoustic simulation. The DSP worklets
// themselves are exercised with sample buffers in worklets.test.ts.
class Link {
  connect<T>(to: T) { return to }
  disconnect() {}
  gain = { value: 1, setTargetAtTime: vi.fn() }
}
const starts: number[][] = []
const worklets: string[] = []
class Processor extends Link {
  constructor(_: unknown, name: string) { super(); worklets.push(name) }
  port = {
    close() {},
    onmessage: (_: { data: null }) => {},
    postMessage: (cmd: string) => { if (cmd === 'flush') this.port.onmessage({ data: null }) }
  }
}
class Clock {
  currentTime = 0
  sampleRate = RATE
  baseLatency = 0.01
  outputLatency = 0.02
  destination = new Link()
  audioWorklet = { addModule: vi.fn().mockResolvedValue(undefined) }
  createGain() { return new Link() }
  createChannelSplitter() { return new Link() }
  createChannelMerger() { return new Link() }
  createMediaStreamSource() { return new Link() }
  createBufferSource() {
    return Object.assign(new Link(), { start: (...args: number[]) => starts.push(args), stop() {} })
  }
  resume() { return Promise.resolve() }
  suspend() { return Promise.resolve() }
}
class OfflineClock extends Clock {
  steps: (() => void)[] = []
  constructor(_: number, public length: number) { super() }
  suspend(at = 0) {
    return new Promise<void>(resolve => this.steps.push(() => { this.currentTime = at; resolve() }))
  }
  async startRendering() {
    for (const step of this.steps) { step(); await Promise.resolve() }
    return pcm(this.length)
  }
}
function pcm(length: number) {
  const data = new Float32Array(length)
  return { numberOfChannels: 2, sampleRate: RATE, length, getChannelData: () => data } as unknown as AudioBuffer
}
afterEach(() => {
  starts.length = worklets.length = 0
  vi.unstubAllGlobals()
  vi.restoreAllMocks()
})

it('requests an unprocessed microphone, stops it, and separates count-in from the recorded take', async () => {
  vi.stubGlobal('window', globalThis)
  vi.stubGlobal('AudioContext', Clock)
  vi.stubGlobal('AudioWorkletNode', Processor)
  const stop = vi.fn()
  const mic = { label: 'Mic', getSettings: () => ({ latency: 0.005 }), stop }
  const getUserMedia = vi.fn(async () => ({ getTracks: () => [mic], getAudioTracks: () => [mic] }))
  vi.stubGlobal('navigator', { mediaDevices: { getUserMedia } })
  const engine = new AudioEngine(), project = createProject()
  project.countInBars = 1
  await engine.start(project, new Map(), 4200, { deviceId: 'one', compensate: true })
  expect(getUserMedia).toHaveBeenCalledWith({ audio: {
    echoCancellation: false, autoGainControl: false, noiseSuppression: false,
    deviceId: { exact: 'one' }, sampleRate: RATE
  }, video: false })
  expect(engine.deviceOffsetMs).toBeCloseTo(-35)
  expect(engine.position).toBe(4200)
  expect(engine.elapsed).toBeLessThanOrEqual(-2 * RATE)
  expect(worklets).toEqual(['stereo-meter', 'mic-writer', 'click-track'])
  expect((await engine.stop()).take).toBeUndefined()
  expect(stop).toHaveBeenCalledOnce()
  expect(engine.mode).toBeUndefined()
})

it('releases the device even if graph creation fails after permissions are granted', async () => {
  vi.stubGlobal('AudioContext', Clock)
  const stop = vi.fn()
  const mic = { stop, label: 'Mic', getSettings: () => ({}) }
  vi.stubGlobal('navigator', { mediaDevices: {
    getUserMedia: async () => ({ getTracks: () => [mic], getAudioTracks: () => [mic] })
  } })
  vi.spyOn(Clock.prototype, 'createMediaStreamSource').mockImplementation(() => { throw new Error('Device removed') })
  const engine = new AudioEngine()
  await expect(engine.start(createProject(), new Map(), 0, { deviceId: '', compensate: false })).rejects.toThrow('Device removed')
  expect(stop).toHaveBeenCalledOnce()
  expect(engine.mode).toBeUndefined()
})

it('schedules both 0:00 stems with signed offsets, aligned lengths, and actual render progress', async () => {
  vi.stubGlobal('OfflineAudioContext', OfflineClock)
  const p = createProject()
  p.tracks[0].clips.push(createClip('a', 'one', RATE))
  p.tracks[1].clips.push(createClip('a', 'two', RATE, RATE))
  p.tracks[0].latencyMs = -100
  p.tracks[1].latencyMs = 125
  const assets = new Map([['a', pcm(RATE)]])
  const progress: number[] = []
  const files = new Map<string, ArrayBuffer>()
  await exportStems(p, assets, n => progress.push(n), async (name, data) => { files.set(name, data) })
  expect(starts).toEqual([[0, 0.1, 0.9], [1.125, 0, 1]])
  expect([...files.keys()]).toEqual(['01-伴奏', '02-人声 1'])
  for (const file of files.values()) expect(file.byteLength).toBe(44 + RATE * 2.125 * 4)
  expect(progress[0]).toBe(0)
  expect(progress.at(-1)).toBe(1)
  expect(progress.length).toBeGreaterThan(30)
  expect(progress.every((v, i) => !i || v >= progress[i - 1])).toBe(true)
  starts.length = 0
  await fusionMix(p, assets, () => {})
  expect(starts).toEqual([[0, 0.1, 0.9], [1.125, 0, 1]])
})

it('bounces from the first clip, retaining gaps without baking in the fader or latency', async () => {
  vi.stubGlobal('OfflineAudioContext', OfflineClock)
  const t = createProject().tracks[0]
  t.volume = 0.4
  t.latencyMs = 100
  t.clips = [createClip('a', 'one', RATE, RATE), createClip('a', 'two', RATE, RATE * 3)]
  const { origin, buffer } = await bounce(t, new Map([['a', pcm(RATE)]]), () => {})
  expect(origin).toBe(RATE)
  expect(buffer.length).toBe(RATE * 3)
  expect(starts).toEqual([[0, 0, 1], [2, 0, 1]])
  expect(t.volume).toBe(0.4)
  expect(t.clips).toHaveLength(2)
})
