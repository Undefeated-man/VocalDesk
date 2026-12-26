import processors from './processors.js?raw'
import {
  RATE, end, shift, crossfades, fadeWeight, type Assets, type Project, type Track
} from './TimelineModel'
import { connectFX } from './VocalFX'

export type Peaks = [number, number]
type Block = { left: Float32Array<ArrayBuffer>; right: Float32Array<ArrayBuffer>; offset: number }
export const LOOKAHEAD = Math.round(0.006 * RATE) // Web Audio's fixed compressor pre-delay
export const countFrames = (p: Project) => Math.round(p.countInBars * 4 * 60 * RATE / p.bpm)

export async function installProcessors(ctx: BaseAudioContext) {
  const url = URL.createObjectURL(new Blob([processors], { type: 'text/javascript' }))
  try { await ctx.audioWorklet.addModule(url) }
  finally { URL.revokeObjectURL(url) }
}

function meterNode(ctx: BaseAudioContext, receive: (p: Peaks) => void) {
  const node = new AudioWorkletNode(ctx, 'stereo-meter', {
    channelCount: 2, channelCountMode: 'explicit', outputChannelCount: [2]
  })
  node.port.onmessage = e => receive(e.data)
  return node
}

// All times remain integer project samples until the scheduling boundary.
export function scheduleTrack(ctx: BaseAudioContext, track: Track, assets: Assets,
  origin: number, head: number, output: AudioNode, meter?: (p: Peaks) => void) {
  const input = ctx.createGain()
  input.channelCountMode = 'explicit'
  input.channelCount = 2
  const fx = connectFX(ctx, input, track.fx)
  fx.set(track.volume, track.pan, true)
  const last = meter ? fx.output.connect(meterNode(ctx, meter)) : fx.output
  last.connect(output)
  const sources: AudioBufferSourceNode[] = []
  const local = head - shift(track)
  const zero = origin - local - (track.fx.compressor.enabled ? LOOKAHEAD : 0)
  for (const { clip, fades } of crossfades(track.clips)) {
    const first = Math.max(clip.start, local), stop = end(clip)
    if (first >= stop) continue
    const buffer = assets.get(clip.sourceID)
    if (!buffer) throw new Error('缺少音频素材 ' + clip.name)
    const source = ctx.createBufferSource()
    source.buffer = buffer
    let node: AudioNode = source
    // Separate gain stages multiply overlapping fades without intersecting automation events.
    for (const fade of fades) {
      const from = Math.max(first, fade.start), to = Math.min(stop, fade.end)
      if (from >= to) continue
      const g = ctx.createGain()
      const time = (zero + from) / RATE
      if (to - from === 1) g.gain.setValueAtTime(fadeWeight(fade, from), time)
      else {
        const curve = new Float32Array(Math.min(4097, to - from))
        for (let i = 0; i < curve.length; i++) {
          curve[i] = fadeWeight(fade, from + (to - from - 1) * i / (curve.length - 1))
        }
        g.gain.setValueCurveAtTime(curve, time, (to - from - 1) / RATE)
      }
      if (to < stop) g.gain.setValueAtTime(1, (zero + to) / RATE)
      node = node.connect(g)
    }
    node.connect(input)
    source.start((zero + first) / RATE, (clip.offset + first - clip.start) / RATE, (stop - first) / RATE)
    sources.push(source)
  }
  return {
    update(t: Track, solo: boolean, immediate: boolean) {
      fx.set(t.muted || (solo && !t.solo) ? 0 : t.volume, t.pan, immediate)
    },
    dispose() {
      for (const source of sources) { source.stop(); source.disconnect() }
      if (last instanceof AudioWorkletNode) {
        last.port.postMessage('stop')
        last.port.onmessage = null
        last.disconnect()
      }
      fx.dispose()
      input.disconnect()
    }
  }
}

export interface RecordOptions { deviceId: string; compensate: boolean }
export type Transport = 'play' | 'record'
export class AudioEngine {
  private ctx?: AudioContext
  private ready?: Promise<void>
  private stream?: MediaStream
  private writer?: AudioWorkletNode
  private mic?: MediaStreamAudioSourceNode
  private micMeter?: AudioWorkletNode
  private click?: AudioWorkletNode
  private bus?: GainNode
  private blocks: Block[] = []
  private graphs = new Map<string, ReturnType<typeof scheduleTrack>>()
  private finish?: () => void
  private zero = 0
  private head = 0
  private compensation = 0
  readonly peaks = new Map<string, Peaks>()
  mode?: Transport
  micName = ''
  get context() {
    if (!this.ctx) this.ctx = new AudioContext({ sampleRate: RATE, latencyHint: 'interactive' })
    return this.ctx
  }
  get elapsed() { return Math.round(this.context.currentTime * RATE) - this.zero }
  get position() { return this.head + Math.max(0, this.elapsed) }
  get deviceOffsetMs() { return -Math.min(200, 1000 * this.compensation / RATE) }
  get recordingStart() { return this.head }

  async start(project: Project, assets: Assets, head: number, record?: RecordOptions,
    onDeviceLost?: () => void) {
    const ctx = this.context
    try {
      await ctx.resume()
      await (this.ready ??= installProcessors(ctx))
      if (record) {
        this.stream = await navigator.mediaDevices.getUserMedia({
          audio: { echoCancellation: false, noiseSuppression: false, autoGainControl: false,
            sampleRate: RATE, deviceId: record.deviceId ? { exact: record.deviceId } : undefined },
          video: false
        })
        const mic = this.stream.getAudioTracks()[0]
        this.micName = mic.label
        mic.onended = () => onDeviceLost?.()
        const settings = mic.getSettings() as MediaTrackSettings & { latency?: number }
        this.compensation = record.compensate
          ? Math.round(RATE * (ctx.baseLatency + (ctx.outputLatency || 0) + (settings.latency || 0))) : 0
      }
      this.mode = record ? 'record' : 'play'
      this.head = Math.round(head)
      this.bus = ctx.createGain()
      this.bus.connect(ctx.destination)
      // Prepare heavy IRs before starting the shared clock. Suspend only this app's context.
      await ctx.suspend()
      this.zero = Math.ceil(ctx.currentTime * RATE) + 2048 + (record ? countFrames(project) : 0)
      const armed = project.tracks.find(t => t.armed)
      for (const t of project.tracks) {
        if (!t.clips.length) continue
        const meter = record && armed === t ? undefined : (p: Peaks) => this.peaks.set(t.id, p)
        this.graphs.set(t.id, scheduleTrack(ctx, t, assets, this.zero, this.head, this.bus, meter))
      }
      this.mix(project, true)
      if (this.stream && armed) {
        this.mic = ctx.createMediaStreamSource(this.stream)
        this.micMeter = meterNode(ctx, p => this.peaks.set(armed.id, p))
        this.writer = new AudioWorkletNode(ctx, 'mic-writer', {
          processorOptions: { start: this.zero }, outputChannelCount: [1]
        })
        this.writer.port.onmessage = ({ data }) => {
          if (data) this.blocks.push(data)
          else this.finish?.()
        }
        this.mic.connect(this.micMeter).connect(this.writer).connect(ctx.destination)
      }
      if (project.metronome || (record && project.countInBars)) {
        this.click = new AudioWorkletNode(ctx, 'click-track', {
          numberOfInputs: 0, outputChannelCount: [1],
          processorOptions: { start: this.zero, count: record ? project.countInBars * 4 : 0,
            head: this.head, bpm: project.bpm, enabled: project.metronome, volume: project.clickVolume }
        })
        this.click.connect(this.bus)
      }
      await ctx.resume()
    } catch (error) {
      this.release()
      throw error
    }
  }

  mix(project: Project, immediate = false) {
    const solo = project.tracks.some(t => t.solo)
    for (const t of project.tracks) {
      this.graphs.get(t.id)?.update(t, solo, immediate)
    }
  }

  refresh(project: Project, assets: Assets) {
    if (this.mode !== 'play' || !this.bus) return
    const now = Math.round(this.context.currentTime * RATE)
    const origin = Math.max(now + 2048, this.zero)
    const head = this.head + origin - this.zero
    const oldBus = this.bus
    const oldGraphs = this.graphs
    const oldClick = this.click
    const bus = this.context.createGain()
    const graphs = new Map<string, ReturnType<typeof scheduleTrack>>()
    for (const t of project.tracks) {
      if (!t.clips.length) continue
      graphs.set(t.id, scheduleTrack(this.context, t, assets, origin, head, bus, p => this.peaks.set(t.id, p)))
    }
    const start = origin / RATE
    bus.gain.setValueAtTime(0, start)
    bus.gain.linearRampToValueAtTime(1, start + 0.008)
    bus.connect(this.context.destination)
    oldBus.gain.setValueAtTime(1, start)
    oldBus.gain.linearRampToValueAtTime(0, start + 0.008)
    this.bus = bus
    this.graphs = graphs
    this.mix(project, true)
    this.click = undefined
    if (project.metronome) {
      this.click = new AudioWorkletNode(this.context, 'click-track', {
        numberOfInputs: 0, outputChannelCount: [1],
        processorOptions: { start: origin, count: 0, head, bpm: project.bpm, enabled: true, volume: project.clickVolume }
      })
      this.click.connect(bus)
    }
    window.setTimeout(() => {
      for (const graph of oldGraphs.values()) graph.dispose()
      oldClick?.port.postMessage('stop')
      oldClick?.disconnect()
      oldBus.disconnect()
    }, 100)
  }

  async stop() {
    const position = this.position
    let take: AudioBuffer | undefined
    try {
      this.bus?.disconnect()
      if (this.writer) {
        await new Promise<void>(resolve => {
          const timeout = window.setTimeout(resolve, 500)
          this.finish = () => { clearTimeout(timeout); resolve() }
          this.writer!.port.postMessage('flush')
        })
        const last = this.blocks.at(-1)
        if (last) {
          const length = last.offset + last.left.length
          take = this.context.createBuffer(2, length, RATE)
          for (const { left, right, offset } of this.blocks) {
            take.copyToChannel(left, 0, offset)
            take.copyToChannel(right, 1, offset)
          }
        }
      }
      return { position, take, start: this.head }
    } finally {
      this.release()
      await this.context.suspend()
    }
  }

  private release() {
    this.stream?.getTracks().forEach(t => t.stop())
    this.mic?.disconnect()
    this.micMeter?.disconnect()
    this.micMeter?.port.postMessage('stop')
    if (this.micMeter) this.micMeter.port.onmessage = null
    this.writer?.disconnect()
    this.writer?.port.close()
    this.click?.port.postMessage('stop')
    this.click?.disconnect()
    this.bus?.disconnect()
    for (const graph of this.graphs.values()) graph.dispose()
    this.graphs.clear()
    this.peaks.clear()
    this.mic = undefined
    this.micMeter = this.writer = this.click = undefined
    this.stream = undefined
    this.bus = undefined
    this.finish = this.mode = undefined
    this.blocks = []
  }
}
