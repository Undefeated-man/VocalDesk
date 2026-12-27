import { RATE, createProject, type Assets, type Project } from './TimelineModel'
import { backgrounds, fonts, ratios } from './VideoCoverExporter'
import { presetNames } from './VocalFX'

const blockFrames = 262144
type Source = { id: string; length: number; channels: number }
type Manifest = { project: Project; sources: Source[]; sampleRate: number }
function requireValid(condition: unknown): asserts condition {
  if (!condition) throw new Error('工程数据损坏或版本不兼容')
}
const integer = (n: number) => Number.isSafeInteger(n) && n >= 0

// Check leaf types before letting a project supply DSP parameters or UI values.
function shape(input: unknown, template: unknown): boolean {
  if (Array.isArray(template)) return Array.isArray(input) && input.every(x => !template.length || shape(x, template[0]))
  if (template && typeof template === 'object') {
    return !!input && typeof input === 'object' &&
      Object.entries(template).every(([k, v]) => shape((input as Record<string, unknown>)[k], v))
  }
  return typeof input === typeof template && (typeof input !== 'number' || Number.isFinite(input))
}

export function validateManifest({ project: p, sources, sampleRate }: Manifest) {
  requireValid(sampleRate === RATE && shape(p, createProject()) && p.tracks.length && Array.isArray(sources))
  requireValid(p.bpm >= 40 && p.bpm <= 240 && [0, 1, 2].includes(p.countInBars) && p.clickVolume >= 0 && p.clickVolume <= 1)
  const cover = p.videoCover
  if (cover !== undefined) {
    requireValid(cover && typeof cover.ratio === 'string' && Object.hasOwn(ratios, cover.ratio) &&
      typeof cover.font === 'string' && Object.hasOwn(fonts, cover.font) && backgrounds.includes(cover.background) &&
      typeof cover.title === 'string' && typeof cover.subtitle === 'string' &&
      Number.isFinite(cover.dimming) && cover.dimming >= 0.15 && cover.dimming <= 0.75 && Array.isArray(cover.screens))
    let previous = 0
    for (const line of cover.screens) {
      requireValid(line && typeof line.text === 'string' && Number.isFinite(line.startSec) && line.startSec >= previous &&
        Number.isFinite(line.durationSec) && line.durationSec >= 0 && Number.isFinite(line.startSec + line.durationSec))
      previous = line.startSec
    }
  }
  const ids = new Set<string>()
  const unique = (id: string) => {
    requireValid(typeof id === 'string' && id && !ids.has(id))
    ids.add(id)
  }
  const lengths = new Map<string, number>()
  for (const s of sources) {
    unique(s.id)
    requireValid(integer(s.length) && s.length > 0 && s.length <= 0x7fffffff && [1, 2].includes(s.channels))
    lengths.set(s.id, s.length)
  }
  requireValid(p.tracks.filter(t => t.armed).length <= 1)
  for (const t of p.tracks) {
    unique(t.id)
    const { bands, reverb, compressor, gate } = t.fx
    requireValid(['vocal', 'backing'].includes(t.role) && t.volume >= 0 && t.volume <= 1.5 &&
      Math.abs(t.pan) <= 1 && Math.abs(t.latencyMs) <= 200 && Object.hasOwn(presetNames, t.fx.preset))
    requireValid(bands.length === 4 && bands.every(b => b.q >= 0.3 && b.q <= 8 && Math.abs(b.gainDb) <= 12 &&
      b.frequency >= 20 && b.frequency <= 20000 && ['highpass', 'peaking', 'lowshelf', 'highshelf'].includes(b.type)))
    requireValid([reverb.wet, reverb.space, reverb.brightness].every(x => x >= 0 && x <= 100) &&
      reverb.preDelayMs >= 0 && reverb.preDelayMs <= 80 && gate.attackMs > 0 && gate.releaseMs > 0 &&
      gate.reduction >= 0 && compressor.ratio >= 1 && compressor.ratio <= 20 && Math.abs(compressor.makeup) <= 18)
    for (const c of t.clips) {
      unique(c.id)
      requireValid(typeof c.name === 'string' && integer(c.start) && integer(c.offset) && integer(c.length) &&
        c.length > 0 && c.offset + c.length <= (lengths.get(c.sourceID) ?? 0) && c.start + c.length <= 0x7fffffff)
    }
  }
}

// Whitelist portable settings in both directions. Local files never cross the
// project bridge, and a JSON object cannot masquerade as a selected File.
function portableProject(project: Project): Project {
  if (!project.videoCover) return project
  const { ratio, font, background, title, subtitle, dimming, screens } = project.videoCover
  return { ...project, videoCover: { ratio, font, background, title, subtitle, dimming, screens } }
}

export async function saveProject(project: Project, assets: Assets, copy: boolean, progress: (n: number) => void) {
  const ids = new Set(project.tracks.flatMap(t => t.clips.map(c => c.sourceID)))
  const sources = Array.from(ids, id => {
    const audio = assets.get(id)!
    return { id, length: audio.length, channels: audio.numberOfChannels }
  })
  const manifest = { project: portableProject(project), sources, sampleRate: RATE }
  validateManifest(manifest)
  if (!await window.desk.beginSave(project.name, JSON.stringify(manifest), copy)) return false
  let complete = false
  try {
    const total = sources.reduce((n, s) => n + s.length * s.channels, 0)
    let written = 0
    for (const { id, length, channels } of sources) {
      for (let channel = 0; channel < channels; channel++) {
        const pcm = assets.get(id)!.getChannelData(channel)
        for (let offset = 0; offset < length; offset += blockFrames) {
          const data = pcm.slice(offset, offset + blockFrames).buffer
          await window.desk.appendAudio({ id, channel, offset, data })
          written += data.byteLength / 4
          progress(written / total)
        }
      }
    }
    complete = true
  } finally { await window.desk.finishProject(complete) }
  return true
}

export async function openProject(ctx: BaseAudioContext, progress: (n: number) => void) {
  const raw = await window.desk.openProject()
  if (raw === null) return
  let complete = false
  try {
    const manifest: Manifest = JSON.parse(raw)
    validateManifest(manifest)
    const assets: Assets = new Map()
    const total = manifest.sources.reduce((n, s) => n + s.length * s.channels, 0)
    let read = 0
    for (const { id, length, channels } of manifest.sources) {
      let buffer: AudioBuffer | undefined
      for (let channel = 0; channel < channels; channel++) {
        for (let offset = 0; offset < length; offset += blockFrames) {
          const chunk = await window.desk.readAudio()
          requireValid(chunk && chunk.id === id && channel === chunk.channel && offset === chunk.offset &&
            chunk.data.byteLength === Math.min(blockFrames, length - offset) * 4)
          buffer ??= ctx.createBuffer(channels, length, RATE)
          const data = new Float32Array(chunk.data)
          requireValid(data.every(Number.isFinite))
          buffer.copyToChannel(data, channel, offset)
          read += data.length
          progress(read / total)
        }
      }
      assets.set(id, buffer!)
    }
    requireValid(await window.desk.readAudio() === null)
    complete = true
    return { project: portableProject(manifest.project), assets }
  } finally { await window.desk.finishProject(complete) }
}
