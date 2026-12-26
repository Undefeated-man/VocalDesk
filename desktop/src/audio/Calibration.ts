import { AudioEngine, type RecordOptions } from './AudioEngine'
import { RATE, createClip, createProject } from './TimelineModel'

const onsets = [16800, 38400]
const sweep = Float32Array.from({ length: 960 }, (_, i) => {
  const t = i / RATE
  return 0.16 * Math.sin(Math.PI * i / 960) * Math.sin(2 * Math.PI * (650 * t + 100000 * t * t))
})
const referenceEnergy = sweep.reduce((s, x) => s + x * x, 0)

// Use the raw take before any track offset has been applied.
function lag(data: Float32Array, onset: number) {
  let best = 0, result = NaN
  for (let d = 0; d <= 9600 && onset + d + sweep.length <= data.length; d++) {
    let dot = 0, power = 0
    for (let i = 0; i < sweep.length; i++) {
      const x = data[onset + d + i]
      dot += x * sweep[i]
      power += x * x
    }
    const score = Math.abs(dot) / Math.sqrt(referenceEnergy * power)
    if (power > 0.0001 && score > best) { best = score; result = d }
  }
  return best > 0.45 ? result : NaN
}
export async function calibrate(record: RecordOptions) {
  const engine = new AudioEngine()
  try {
    const p = createProject(), signal = engine.context.createBuffer(1, 57600, RATE)
    for (const at of onsets) signal.copyToChannel(sweep, 0, at)
    p.tracks[0].clips.push(createClip('chirp', '', signal.length))
    await engine.start(p, new Map([['chirp', signal]]), 0, record)
    await new Promise(resolve => setTimeout(resolve, 1450))
    const { take } = await engine.stop()
    if (take) for (let i = 0; i < take.numberOfChannels; i++) {
      const [a, b] = onsets.map(x => lag(take.getChannelData(i), x))
      if (Math.abs(a - b) <= 72) return -(a + b) * 500 / RATE
    }
    throw new Error('两次短音未能匹配，请检查连接和输入电平。')
  } finally {
    if (engine.mode) await engine.stop()
    await engine.context.close()
  }
}
