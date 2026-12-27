import { emptyLyrics, type LyricsDocument } from './LyricsModel'
import type { Cover } from './VideoCoverExporter'
import { preset, type VocalFX } from './VocalFX'

export const RATE = 48_000
export const clamp = (v: number, min: number, max: number) => Math.max(min, Math.min(max, v))
export type Assets = Map<string, AudioBuffer>
export interface Clip {
  id: string
  sourceID: string
  name: string
  start: number
  offset: number
  length: number
}
export interface Track {
  id: string
  name: string
  role: 'vocal' | 'backing'
  armed: boolean
  muted: boolean
  solo: boolean
  volume: number
  pan: number
  latencyMs: number
  clips: Clip[]
  fx: VocalFX
}
export interface Project {
  name: string
  bpm: number
  countInBars: number
  metronome: boolean
  clickVolume: number
  tracks: Track[]
  lyrics: LyricsDocument
  videoCover?: Cover
}
export function createTrack(name: string, role: Track['role'], armed = false): Track {
  return { id: crypto.randomUUID(), name, role, armed, muted: false, solo: false, volume: 1,
    pan: 0, latencyMs: 0, clips: [], fx: preset('dry') }
}
export function createProject(): Project {
  return { name: '未命名工程', bpm: 120, countInBars: 0, metronome: false, clickVolume: 0.7,
    tracks: [createTrack('伴奏', 'backing'), createTrack('人声 1', 'vocal', true)], lyrics: emptyLyrics() }
}
export function createClip(sourceID: string, name: string, length: number, start = 0): Clip {
  return { id: crypto.randomUUID(), sourceID, name, length, start, offset: 0 }
}
export const end = (c: Clip) => c.start + c.length
export const shift = (t: Track) => Math.round(t.latencyMs * RATE / 1000)
export function audible(tracks: Track[]) {
  const solo = tracks.some(t => t.solo)
  return tracks.filter(t => !t.muted && (!solo || t.solo) && t.clips.length)
}
export function endFrame(tracks: Track[]) {
  let frame = 0
  for (const t of tracks) for (const c of t.clips) frame = Math.max(frame, end(c) + shift(t))
  return frame
}

export function splitAtPlayhead(t: Track, frame: number, clipID?: string) {
  const at = Math.round(frame) - shift(t)
  const c = t.clips.find(c => (!clipID || c.id === clipID) && c.start < at && at < end(c))
  if (!c) return
  const length = at - c.start
  const right = { ...c, id: crypto.randomUUID(), start: at, offset: c.offset + length, length: c.length - length }
  c.length = length
  t.clips.splice(t.clips.indexOf(c) + 1, 0, right)
  return right
}
export function moveClip(c: Clip, start: number, source: Track, target = source) {
  if (source !== target) {
    deleteClip(source, c.id)
    target.clips.push(c)
  }
  c.start = Math.max(0, Math.round(start))
}
export function trimClip(c: Clip, edge: 'left' | 'right', frame: number, sourceLength: number) {
  if (edge === 'left') {
    const delta = clamp(Math.round(frame) - c.start, -Math.min(c.offset, c.start), c.length - 1)
    c.offset += delta
    c.start += delta
    c.length -= delta
  } else c.length = clamp(Math.round(frame) - c.start, 1, sourceLength - c.offset)
}
export function snap(frame: number, bpm: number, head: number, tolerance: number) {
  const beat = RATE * 60 / bpm
  const grid = Math.round(Math.round(frame / beat) * beat)
  const near = Math.abs(frame - head) <= Math.abs(frame - grid) ? head : grid
  return Math.max(0, Math.round(Math.abs(frame - near) <= tolerance ? near : frame))
}
export function duplicateClip(track: Track, clip: Clip) {
  const copy = { ...clip, id: crypto.randomUUID(), start: end(clip) }
  track.clips.push(copy)
  return copy
}
export function alignToZero(track: Track, c: Clip) { c.start = Math.max(0, -shift(track)) }
export function deleteClip(track: Track, id: string) { track.clips = track.clips.filter(c => c.id !== id) }

export function equalPower(phase: number) {
  const angle = clamp(phase, 0, 1) * Math.PI / 2
  return [Math.cos(angle), Math.sin(angle)] as const
}
export interface Fade { start: number; end: number; incoming: boolean; nested: boolean }
export function fadeWeight(f: Fade, frame: number) {
  if (frame < f.start || frame >= f.end) return 1
  const width = f.end - f.start - 1
  if (!width) return Math.SQRT1_2
  let phase = (frame - f.start) / width
  if (f.nested) phase = 2 * Math.min(phase, 1 - phase)
  return equalPower(phase)[f.incoming ? 1 : 0]
}

// Fade each new take against the whole active submix, then hand back for a nested take.
export function crossfades(clips: Clip[]) {
  const plan = [...clips].sort((a, b) => a.start - b.start).map(clip => ({ clip, fades: [] as Fade[] }))
  let furthest = 0
  let active: typeof plan = []
  for (const item of plan) {
    const { start } = item.clip
    const stop = end(item.clip)
    active = active.filter(p => end(p.clip) > start)
    if (start < furthest) {
      const fade = { start, end: Math.min(stop, furthest), nested: stop < furthest }
      item.fades.push({ ...fade, incoming: true })
      for (const p of active) p.fades.push({ ...fade, incoming: false })
    }
    active.push(item)
    furthest = Math.max(furthest, stop)
  }
  return plan
}

// History holds immutable project metadata. The PCM itself is shared by sourceID.
export class UndoStack<T> {
  private past: T[] = []
  private future: T[] = []
  constructor(public current: T, private limit = 100) {}
  get canUndo() { return this.past.length > 0 }
  get canRedo() { return this.future.length > 0 }
  get states() { return [...this.past, this.current, ...this.future] }
  push(next: T, coalesce = false) {
    if (!coalesce || !this.canUndo) this.past.push(this.current)
    if (this.past.length > this.limit) this.past.shift()
    this.current = next
    this.future.length = 0
    return next
  }
  undo() {
    if (this.canUndo) { this.future.push(this.current); this.current = this.past.pop()! }
    return this.current
  }
  redo() {
    if (this.canRedo) { this.past.push(this.current); this.current = this.future.pop()! }
    return this.current
  }
}
