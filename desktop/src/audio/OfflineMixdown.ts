import { installProcessors, LOOKAHEAD, scheduleTrack } from './AudioEngine'
import { RATE, audible, createTrack, endFrame, type Assets, type Project, type Track } from './TimelineModel'
import { irSeconds } from './VocalFX'

export type Progress = (fraction: number, stage?: string) => void

export function renderFrames(tracks: Track[]) {
  let length = 0
  for (const t of tracks) {
    const r = t.fx.reverb
    const tail = r.enabled && r.wet > 0 ? Math.ceil((irSeconds(r.space) + r.preDelayMs / 1000) * RATE) : 0
    length = Math.max(length, endFrame([t]) + tail)
  }
  return length
}

// Stereo-linked peak limiting for finished mixes and stems. A dry bounce must
// preserve the original floating-point headroom for later edits.
export function limitPeaks(left: Float32Array, right: Float32Array) {
  let gain = 1
  const release = 1 - Math.exp(-1 / (0.05 * RATE))
  for (let i = 0; i < left.length; i++) {
    const peak = Math.max(Math.abs(left[i]), Math.abs(right[i]))
    gain += (1 - gain) * release
    if (peak > 0.95) {
      const ceiling = 0.95 + 0.05 * Math.tanh((peak - 0.95) / 0.05)
      gain = Math.min(gain, ceiling / peak)
    }
    left[i] *= gain
    right[i] *= gain
  }
}

async function render(tracks: Track[], assets: Assets, length: number, progress: Progress, limit = true) {
  if (!tracks.length || length <= 0) throw new Error('请先导入或录制可听的音频')
  progress(0)
  const lead = tracks.some(t => t.fx.compressor.enabled) ? LOOKAHEAD : 0
  const ctx = new OfflineAudioContext(2, length + lead, RATE)
  if (tracks.some(t => t.fx.gate.enabled)) await installProcessors(ctx)
  for (const t of tracks) scheduleTrack(ctx, t, assets, lead, 0, ctx.destination)

  // Suspend at distinct render quanta. Wall-clock interpolation is inaccurate for offline audio.
  const steps = Math.min(80, Math.floor(length / 2048))
  for (let i = 1; i < steps; i++) {
    void ctx.suspend(length * i / steps / RATE).then(() => {
      try { progress(ctx.currentTime * RATE / ctx.length) }
      finally { void ctx.resume() }
    })
  }
  const buffer = await ctx.startRendering()
  const result = lead ? ctx.createBuffer(2, length, RATE) : buffer
  if (lead) for (let i = 0; i < 2; i++) result.copyToChannel(buffer.getChannelData(i).subarray(lead), i)
  if (limit) limitPeaks(result.getChannelData(0), result.getChannelData(1))
  progress(1)
  return result
}

export function fusionMix(p: Project, assets: Assets, progress: Progress) {
  const tracks = audible(p.tracks)
  return render(tracks, assets, renderFrames(tracks), progress)
}

export async function exportStems(p: Project, assets: Assets, progress: Progress,
  write: (name: string, data: ArrayBuffer) => Promise<void>) {
  const tracks = audible(p.tracks)
  const length = renderFrames(tracks)
  if (!tracks.length) throw new Error('没有可导出的分轨')
  for (let i = 0; i < tracks.length; i++) {
    const track = tracks[i]
    const stage = '第 ' + (i + 1) + ' / ' + tracks.length + ' 轨 · ' + track.name
    const buffer = await render([track], assets, length, x => progress((i + x * 0.95) / tracks.length, stage))
    await write(String(i + 1).padStart(2, '0') + '-' + track.name, encodeWav(buffer))
    progress((i + 1) / tracks.length, stage)
  }
}

export async function bounce(track: Track, assets: Assets, progress: Progress) {
  if (track.clips.length < 2) throw new Error('同一轨道至少需要两个片段')
  const origin = Math.min(...track.clips.map(c => c.start))
  // Print edits only. Inserts, fader, pan and latency remain live on the original track.
  const dry = createTrack(track.name, track.role)
  dry.clips = track.clips.map(c => ({ ...c, start: c.start - origin }))
  return { origin, buffer: await render([dry], assets, endFrame([dry]), progress, false) }
}

type PCM = Pick<AudioBuffer, 'length' | 'numberOfChannels' | 'sampleRate' | 'getChannelData'>
export function encodeWav(buffer: PCM) {
  const { numberOfChannels: channels, sampleRate, length } = buffer
  const size = length * channels * 2
  if (size > 0xffffffff - 36) throw new Error('音频超过 WAV 文件大小上限')
  const data = new ArrayBuffer(44 + size), view = new DataView(data)
  const tag = (at: number, s: string) => {
    for (let i = 0; i < s.length; i++) view.setUint8(at + i, s.charCodeAt(i))
  }
  tag(0, 'RIFF')
  view.setUint32(4, 36 + size, true)
  tag(8, 'WAVEfmt ')
  view.setUint32(16, 16, true)
  view.setUint16(20, 1, true)
  view.setUint16(22, channels, true)
  view.setUint32(24, sampleRate, true)
  view.setUint32(28, sampleRate * channels * 2, true)
  view.setUint16(32, channels * 2, true)
  view.setUint16(34, 16, true)
  tag(36, 'data')
  view.setUint32(40, size, true)
  const planes = Array.from({ length: channels }, (_, i) => buffer.getChannelData(i))
  let cursor = 44
  for (let i = 0; i < length; i++) for (let j = 0; j < channels; j++) {
    const sample = Math.max(-1, Math.min(1, planes[j][i]))
    view.setInt16(cursor, Math.round(sample * (sample < 0 ? 32768 : 32767)), true)
    cursor += 2
  }
  return data
}
