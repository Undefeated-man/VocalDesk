// Loaded into the same worklet scope for playback and offline rendering.
class NoiseGate extends AudioWorkletProcessor {
  constructor({ processorOptions: p }) {
    super()
    this.threshold = 10 ** (p.threshold / 20)
    this.floor = this.value = 10 ** (-p.reduction / 20)
    this.attack = 1 - Math.exp(-1000 / (p.attackMs * sampleRate))
    this.release = 1 - Math.exp(-1000 / (p.releaseMs * sampleRate))
    this.hold = 0
    this.port.onmessage = () => { this.done = true }
  }
  process([input], [out]) {
    if (this.done) return false
    if (!input.length) return true
    const left = input[0], right = input[1] || left
    for (let i = 0; i < left.length; i++) {
      if (Math.max(Math.abs(left[i]), Math.abs(right[i])) >= this.threshold) this.hold = sampleRate * 0.012
      const open = this.hold-- > 0
      this.value += ((open ? 1 : this.floor) - this.value) * (open ? this.attack : this.release)
      out[0][i] = left[i] * this.value
      out[1][i] = right[i] * this.value
    }
    return true
  }
}
registerProcessor('noise-gate', NoiseGate)

class StereoMeter extends AudioWorkletProcessor {
  constructor() {
    super()
    this.l = this.r = this.frames = 0
    this.port.onmessage = () => { this.done = true }
  }
  process([input], [out]) {
    if (this.done) return false
    if (!input.length) return true
    const left = input[0], right = input[1] || left
    out[0].set(left)
    out[1].set(right)
    for (let i = 0; i < left.length; i++) {
      this.l = Math.max(this.l, Math.abs(left[i]))
      this.r = Math.max(this.r, Math.abs(right[i]))
    }
    if ((this.frames += left.length) >= sampleRate / 30) {
      this.port.postMessage([this.l, this.r])
      this.l = this.r = this.frames = 0
    }
    return true
  }
}
registerProcessor('stereo-meter', StereoMeter)

// Keep the mic branch silent. Emit PCM blocks with absolute sample positions,
// so the count-in and the clip boundary use the same clock as the backing.
class MicWriter extends AudioWorkletProcessor {
  constructor({ processorOptions }) {
    super()
    this.start = processorOptions.start
    this.buffers = [new Float32Array(4096), new Float32Array(4096)]
    this.used = 0
    this.port.onmessage = () => {
      this.flush()
      this.port.postMessage(null)
      this.done = true
    }
  }
  flush() {
    if (!this.used) return
    const left = this.buffers[0].slice(0, this.used), right = this.buffers[1].slice(0, this.used)
    this.port.postMessage({ left, right, offset: this.offset }, [left.buffer, right.buffer])
    this.used = 0
  }
  process([input]) {
    if (this.done) return false
    if (!input.length) return true
    const left = input[0], right = input[1] || left
    for (let i = Math.max(0, this.start - currentFrame); i < left.length; i++) {
      if (!this.used) this.offset = currentFrame + i - this.start
      this.buffers[0][this.used] = left[i]
      this.buffers[1][this.used++] = right[i]
      if (this.used === this.buffers[0].length) this.flush()
    }
    return true
  }
}
registerProcessor('mic-writer', MicWriter)

class ClickTrack extends AudioWorkletProcessor {
  constructor({ processorOptions: p }) {
    super()
    this.p = p
    this.period = sampleRate * 60 / p.bpm
    this.port.onmessage = () => { this.done = true }
    this.pulses = [1760, 1100].map((freq, i) => {
      const data = new Float32Array(Math.round(sampleRate * 0.012))
      for (let n = 0; n < data.length; n++) {
        const t = n / sampleRate
        data[n] = p.volume * (i ? 0.5 : 0.9) * Math.exp(-450 * t) *
          (1 - n / (data.length - 1)) * Math.cos(2 * Math.PI * freq * t)
      }
      return data
    })
  }
  process(_, [[out]]) {
    if (this.done) return false
    const p = this.p
    for (let i = 0; i < out.length; i++) {
      const elapsed = currentFrame + i - p.start
      if (elapsed < 0 ? !p.count : !p.enabled) continue
      const frame = elapsed < 0 ? elapsed : elapsed + p.head
      const beat = Math.floor((frame + 0.5) / this.period)
      if (beat < -p.count) continue
      const index = frame - Math.round(beat * this.period)
      const pulse = this.pulses[beat % 4 === 0 ? 0 : 1]
      if (index >= 0 && index < pulse.length) out[i] = pulse[index]
    }
    return true
  }
}
registerProcessor('click-track', ClickTrack)
