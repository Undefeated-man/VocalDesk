export type Filter = 'highpass' | 'lowshelf' | 'peaking' | 'highshelf'
export interface Band { type: Filter; frequency: number; gainDb: number; q: number; enabled: boolean }
export const presetNames = {
  dry: '原声干声', clear: '清澈人声', ktv: 'KTV 模式', studio: '录音棚模式', bathroom: '浴室模式'
}
export type Preset = keyof typeof presetNames
export interface VocalFX {
  preset: Preset
  modified: boolean
  bands: Band[]
  reverb: { enabled: boolean; wet: number; space: number; preDelayMs: number; brightness: number }
  compressor: { enabled: boolean; threshold: number; ratio: number; attack: number; release: number; makeup: number }
  gate: { enabled: boolean; threshold: number; attackMs: number; releaseMs: number; reduction: number }
}

function band(type: Filter, frequency: number, gainDb = 0, q = Math.SQRT1_2): Band {
  return { type, frequency, gainDb, q, enabled: true }
}

export function preset(id: Preset): VocalFX {
  const settings = (bands: Band[], [wet, space, preDelayMs, brightness]: number[],
    [threshold, headroom, attack, release, makeup]: number[],
    [gateThreshold, attackMs, releaseMs, reduction] = [-50, 2, 120, 36]): VocalFX => ({
      preset: id, modified: false, bands,
      reverb: { enabled: wet > 0, wet, space, preDelayMs, brightness },
      // Match the Swift headroom at a 0 dBFS input.
      compressor: { enabled: id !== 'dry', threshold, ratio: -threshold / headroom, attack, release, makeup },
      gate: { enabled: id === 'clear' || id === 'studio', threshold: gateThreshold, attackMs, releaseMs, reduction }
    })
  switch (id) {
    case 'dry': return settings([
      band('lowshelf', 100), band('peaking', 320, 0, 1),
      band('peaking', 3500, 0, 1), band('highshelf', 10000)
    ].map(b => ({ ...b, enabled: false })), [0, 0, 0, 50], [-18, 6, 0.01, 0.1, 0])
    case 'clear': return settings([
      band('highpass', 100), band('peaking', 260, -2.5, 1.2),
      band('peaking', 3800, 3, 1), band('highshelf', 11000, 3.2)
    ], [14, 24, 14, 82], [-18, 8, 0.012, 0.14, 2.5], [-54, 1.5, 120, 14])
    case 'ktv': return settings([
      band('lowshelf', 120, -1), band('peaking', 320, -1.5, 1.1),
      band('peaking', 3500, 2.5, 0.9), band('highshelf', 10000, 2)
    ], [38, 68, 28, 72], [-16, 10, 0.016, 0.16, 2])
    case 'studio': return settings([
      band('highpass', 90), band('peaking', 280, -2, 1.25),
      band('peaking', 4200, 1.75, 1), band('highshelf', 11000, 1.25)
    ], [16, 28, 12, 58], [-20, 5, 0.008, 0.095, 3], [-52, 1.5, 140, 18])
    case 'bathroom': return settings([
      band('highpass', 110), band('peaking', 520, 1.5, 1.4),
      band('peaking', 2800, 2, 1.1), band('highshelf', 8500, 3)
    ], [52, 82, 18, 85], [-15, 12, 0.02, 0.2, 1])
  }
}

// Unnormalised RBJ sections. Both the graph and the editor use Q, not shelf slope.
function coefficients(b: Band, rate: number) {
  const w = 2 * Math.PI * b.frequency / rate
  const c = Math.cos(w), alpha = Math.sin(w) / (2 * b.q)
  const A = 10 ** (b.gainDb / 40), beta = 2 * Math.sqrt(A) * alpha
  const p = A + 1, m = A - 1
  switch (b.type) {
    case 'highpass': return {
      b: [(1 + c) / 2, -(1 + c), (1 + c) / 2],
      a: [1 + alpha, -2 * c, 1 - alpha]
    }
    case 'peaking': return {
      b: [1 + alpha * A, -2 * c, 1 - alpha * A],
      a: [1 + alpha / A, -2 * c, 1 - alpha / A]
    }
    case 'lowshelf': return {
      b: [A * (p - m * c + beta), 2 * A * (m - p * c), A * (p - m * c - beta)],
      a: [p + m * c + beta, -2 * (m + p * c), p + m * c - beta]
    }
    case 'highshelf': return {
      b: [A * (p + m * c + beta), -2 * A * (m + p * c), A * (p + m * c - beta)],
      a: [p - m * c + beta, 2 * (m - p * c), p - m * c - beta]
    }
  }
}
export class BiquadResponse {
  private sections: ReturnType<typeof coefficients>[]
  constructor(bands: Band[], private rate = 48000) {
    this.sections = bands.filter(b => b.enabled).map(b => coefficients(b, rate))
  }
  magnitudeDb(hz: number) {
    const w = 2 * Math.PI * hz / this.rate, c = Math.cos(w), s = Math.sin(w)
    const power = ([x, y, z]: number[]) => (y + (x + z) * c) ** 2 + ((x - z) * s) ** 2
    return 10 * Math.log10(this.sections.reduce((v, section) => v * power(section.b) / power(section.a), 1))
  }
}

export const irSeconds = (space: number) => 0.24 + 3.2 * (space / 100) ** 1.5
function impulse(ctx: BaseAudioContext, space: number) {
  const ir = ctx.createBuffer(2, Math.round(ctx.sampleRate * irSeconds(space)), ctx.sampleRate)
  let seed = 1709
  for (let channel = 0; channel < 2; channel++) {
    const data = ir.getChannelData(channel)
    for (let i = 0; i < data.length; i++) {
      seed = (Math.imul(1664525, seed) + 1013904223) >>> 0
      data[i] = (seed / 2147483648 - 1) * Math.exp(-6.9 * i / data.length)
    }
  }
  return ir
}

function gain(ctx: BaseAudioContext, volume: number) {
  const g = ctx.createGain()
  g.gain.value = volume
  return g
}

export function stereoBalance(pan: number) {
  return [1 - Math.max(0, pan), 1 + Math.min(0, pan)] as const
}

export function connectFX(ctx: BaseAudioContext, input: AudioNode, fx: VocalFX) {
  let node = input
  let gate: AudioWorkletNode | undefined
  if (fx.gate.enabled) {
    gate = new AudioWorkletNode(ctx, 'noise-gate', {
      processorOptions: fx.gate, outputChannelCount: [2], channelCount: 2, channelCountMode: 'explicit'
    })
    node = node.connect(gate)
  }
  for (const b of fx.bands) {
    if (!b.enabled) continue
    // Native shelves fix slope at 1. For variable Q, use the exact same RBJ section as the display.
    if (b.type.endsWith('shelf') && b.q !== Math.SQRT1_2) {
      const section = coefficients(b, ctx.sampleRate)
      node = node.connect(ctx.createIIRFilter(section.b, section.a))
    } else {
      const filter = ctx.createBiquadFilter()
      filter.type = b.type
      filter.frequency.value = b.frequency
      filter.Q.value = b.type === 'highpass' ? 20 * Math.log10(b.q) : b.q
      filter.gain.value = b.gainDb
      node = node.connect(filter)
    }
  }
  const c = fx.compressor
  if (c.enabled) {
    const comp = ctx.createDynamicsCompressor()
    comp.threshold.value = c.threshold
    comp.ratio.value = c.ratio
    comp.knee.value = 6
    comp.attack.value = c.attack
    comp.release.value = c.release
    node = node.connect(comp).connect(gain(ctx, 10 ** (c.makeup / 20)))
  }
  const r = fx.reverb
  if (r.enabled && r.wet > 0) {
    const delay = ctx.createDelay(0.1), conv = ctx.createConvolver(), tone = ctx.createBiquadFilter()
    delay.delayTime.value = r.preDelayMs / 1000
    conv.buffer = impulse(ctx, r.space)
    tone.type = 'highshelf'
    tone.frequency.value = 4500
    tone.gain.value = (r.brightness - 50) * 0.24
    const sum = gain(ctx, 1)
    node.connect(gain(ctx, 1 - r.wet / 100)).connect(sum)
    node.connect(delay).connect(conv).connect(tone).connect(gain(ctx, r.wet / 100)).connect(sum)
    node = sum
  }
  const fader = gain(ctx, 1)
  // The Swift fader is a stereo balance: moving right attenuates L without folding L into R.
  const split = ctx.createChannelSplitter(2), output = ctx.createChannelMerger(2)
  const left = gain(ctx, 1), right = gain(ctx, 1)
  node.connect(fader).connect(split)
  split.connect(left, 0)
  split.connect(right, 1)
  left.connect(output, 0, 0)
  right.connect(output, 0, 1)
  return {
    output,
    set(volume: number, pan: number, immediate = false) {
      const [l, r] = stereoBalance(pan)
      const setGain = (param: AudioParam, value: number) => {
        if (immediate) param.value = value
        else param.setTargetAtTime(value, ctx.currentTime, 0.005)
      }
      setGain(fader.gain, volume)
      setGain(left.gain, l)
      setGain(right.gain, r)
    },
    dispose() { gate?.port.postMessage('stop'); output.disconnect() }
  }
}
