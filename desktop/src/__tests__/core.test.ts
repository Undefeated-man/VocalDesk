import { bristles } from '../audio/CoverArtwork'
import { cueAt } from '../audio/VideoCoverExporter'
import { describe, expect, it } from 'vitest'
import {
  RATE, UndoStack, alignToZero, audible, createClip, createProject, crossfades, deleteClip,
  duplicateClip, endFrame, equalPower, fadeWeight, moveClip, snap, splitAtPlayhead, trimClip
} from '../audio/TimelineModel'
import { BiquadResponse, preset, presetNames, stereoBalance, type Band, type Preset } from '../audio/VocalFX'
import {
  emptyLyrics, estimatedDuration, lyricTimeline, parseLyrics, screenAt, singableWeight, SubtitleTimelineBuilder
} from '../audio/LyricsModel'
import { encodeWav, limitPeaks, renderFrames } from '../audio/OfflineMixdown'
import { countFrames } from '../audio/AudioEngine'
import { validateManifest } from '../audio/ProjectFile'

describe('TimelineModel', () => {
  it('starts with backing and one armed vocal and no count-in', () => {
    const p = createProject()
    expect(p.tracks.map(t => [t.name, t.armed])).toEqual([['伴奏', false], ['人声 1', true]])
    expect(countFrames(p)).toBe(0)
    p.countInBars = 1
    expect(countFrames(p)).toBe(2 * RATE)
    p.bpm = 137
    p.countInBars = 2
    expect(countFrames(p)).toBe(Math.round(8 * RATE * 60 / 137))
  })
  it('splits at the audible head including signed latency, never at an edge', () => {
    const t = createProject().tracks[0]
    const c = createClip('first', 'one', 800, 100)
    c.offset = 123
    t.clips.push(c)
    t.latencyMs = 2
    expect(splitAtPlayhead(t, 196)).toBeUndefined()
    expect(splitAtPlayhead(t, 996)).toBeUndefined()
    const right = splitAtPlayhead(t, 396, c.id)!
    expect(right).toMatchObject({ start: 300, length: 600, offset: 323, sourceID: 'first' })
    expect(c.length).toBe(200)
    expect(right.id).not.toBe(c.id)
    expect(endFrame([t])).toBe(996)
  })
  it('moves between lanes, trims to asset bounds, duplicates, aligns and deletes', () => {
    const [from, to] = createProject().tracks
    const c = createClip('id', 'take', 500, 100)
    from.clips = [c]
    moveClip(c, 123.6, from, to)
    expect(from.clips).toHaveLength(0)
    expect(to.clips[0].start).toBe(124)
    trimClip(c, 'left', 224, 700)
    expect(c).toMatchObject({ start: 224, offset: 100, length: 400 })
    trimClip(c, 'right', 2000, 700)
    expect(c.length).toBe(600)
    const copy = duplicateClip(to, c)
    expect(copy).toMatchObject({ start: 824, length: 600, offset: 100 })
    expect(copy.id).not.toEqual(c.id)
    alignToZero(to, copy)
    expect(copy.start).toBe(0)
    to.latencyMs = -1.5
    alignToZero(to, copy)
    expect(copy.start).toBe(72)
    deleteClip(to, c.id)
    expect(to.clips).toEqual([copy])
  })
  it('snaps to the closer of the beat or playhead only inside tolerance', () => {
    expect(snap(23990, 120, 24300, 40)).toBe(24000)
    expect(snap(24009, 120, 24010, 40)).toBe(24010)
    expect(snap(24200, 120, 24010, 40)).toBe(24200)
    expect(snap(-7, 120, 0, 0)).toBe(0)
  })
  it('coalesces a continuous edit and drops the redo branch on a fresh edit', () => {
    const history = new UndoStack(0, 2)
    history.push(1)
    history.push(2, true)
    expect(history.undo()).toBe(0)
    expect(history.redo()).toBe(2)
    history.push(3)
    history.undo()
    history.push(4)
    expect(history.canRedo).toBe(false)
    expect(history.undo()).toBe(2)
    expect(history.undo()).toBe(0)
    expect(history.canUndo).toBe(false)
  })
  it('keeps equal power through two, three and nested overlaps', () => {
    for (const x of [0, 0.125, 0.5, 0.8, 1]) {
      const [outgoing, incoming] = equalPower(x)
      expect(outgoing ** 2 + incoming ** 2).toBeCloseTo(1, 12)
    }
    const plan = crossfades([
      createClip('a', 'A', 100), createClip('b', 'B', 61, 10), createClip('c', 'C', 81, 40)
    ])
    expect(fadeWeight(plan[1].fades[0], 40)).toBe(1)
    expect(fadeWeight(plan[1].fades[0], 70)).toBe(0)
    for (let n = 0; n < 121; n++) {
      const active = plan.filter(({ clip }) => n >= clip.start && n < clip.start + clip.length)
      const power = active.reduce((sum, p) => sum + p.fades.reduce((v, f) => v * fadeWeight(f, n), 1) ** 2, 0)
      expect(power).toBeCloseTo(1, 10)
    }
  })
  it('gives all audible stems the same time origin and includes the reverb tail', () => {
    const p = createProject()
    p.tracks[0].clips.push(createClip('a', 'A', 100))
    p.tracks[1].clips.push(createClip('b', 'B', RATE, RATE))
    p.tracks[1].solo = true
    expect(audible(p.tracks)).toEqual([p.tracks[1]])
    expect(renderFrames(audible(p.tracks))).toBe(2 * RATE)
    p.tracks[1].fx = preset('studio')
    expect(renderFrames(audible(p.tracks))).toBeGreaterThan(2 * RATE)
    p.tracks[1].muted = true
    expect(audible(p.tracks)).toEqual([])
  })
})

describe('VocalFX', () => {
  it('ports all five presets and their independent room parameters', () => {
    const ids = Object.keys(presetNames) as Preset[]
    expect(Object.values(presetNames)).toEqual(['原声干声', '清澈人声', 'KTV 模式', '录音棚模式', '浴室模式'])
    expect(ids.map(id => {
      const fx = preset(id)
      expect(fx.bands.length).toBe(4)
      expect(fx.compressor.enabled).toBe(id !== 'dry')
      const r = fx.reverb
      return [r.wet, r.space, r.preDelayMs, r.brightness]
    })).toEqual([[0, 0, 0, 50], [14, 24, 14, 82], [38, 68, 28, 72], [16, 28, 12, 58], [52, 82, 18, 85]])
    const clear = preset('clear')
    expect(clear.gate).toMatchObject({ enabled: true, threshold: -54, reduction: 14 })
    expect(clear.bands[2]).toMatchObject({ frequency: 3800, gainDb: 3 })
    clear.bands[2].gainDb = 8
    expect(preset('clear').bands[2].gainDb).toBe(3)
  })
  it('balances stereo channels without summing the opposite side', () => {
    expect(stereoBalance(0)).toEqual([1, 1])
    expect(stereoBalance(-1)).toEqual([1, 0])
    expect(stereoBalance(0.75)).toEqual([0.25, 1])
  })
  it('has the correct RBJ response at DC, cutoff, peak center and Nyquist', () => {
    const b: Band = { frequency: 1700, gainDb: 8, type: 'peaking', q: 1.8, enabled: true }
    const response = new BiquadResponse([b])
    expect(response.magnitudeDb(1700)).toBeCloseTo(8, 9)
    expect(response.magnitudeDb(0)).toBeCloseTo(0, 9)
    expect(new BiquadResponse([b, { ...b, gainDb: -8 }]).magnitudeDb(2500)).toBeCloseTo(0, 8)
    expect(new BiquadResponse(preset('dry').bands).magnitudeDb(400)).toBe(0)
    const highpass = new BiquadResponse([preset('clear').bands[0]])
    expect(highpass.magnitudeDb(100)).toBeCloseTo(-3.0103, 4)
    expect(highpass.magnitudeDb(20)).toBeLessThan(-26)
    for (const type of ['lowshelf', 'highshelf'] as const) {
      const shelf = new BiquadResponse([{ ...b, type }])
      expect(shelf.magnitudeDb(1700)).toBeCloseTo(4, 8)
      expect(shelf.magnitudeDb(0)).toBeCloseTo(type === 'lowshelf' ? 8 : 0, 8)
      expect(shelf.magnitudeDb(RATE / 2)).toBeCloseTo(type === 'highshelf' ? 8 : 0, 8)
    }
  })
})

describe('LyricsModel', () => {
  it('strips QQ Music metadata and word markers, expands and orders every timestamp', () => {
    const lrc = '[ti:demo]\r\n[ar:demo]\n[offset:-250]\n[01:02.250] [00:01:50]测(1,22)试<00:02.34>\n[00:08]第二行\n[00:12]\n'
    const parsed = parseLyrics(lrc)
    expect(parsed.offsetSec).toBe(-0.25)
    expect(parsed.lines).toEqual([
      { text: '测试', timestampSec: 1.5 }, { text: '第二行', timestampSec: 8 }, { text: '测试', timestampSec: 62.25 }
    ])
    const { screens } = lyricTimeline({ ...emptyLyrics(), rawText: lrc, timeOffsetSec: parsed.offsetSec! })
    expect(screenAt(screens, 8.249)).toBe(0)
    expect(screenAt(screens, 8.25)).toBe(1)
  })
  it('weights characters and words, ignoring punctuation and empty lines', () => {
    expect(parseLyrics('一行\r\n\n  两行 ').lines).toEqual([{ text: '一行' }, { text: '两行' }])
    expect(singableWeight('你好，one two!')).toBeCloseTo(4.9)
    expect(singableWeight('……')).toBe(2)
    expect(estimatedDuration('一二三四五六七八九十')).toBeCloseTo(4.55)
    expect(estimatedDuration('短')).toBeLessThan(estimatedDuration('稍微长一点'))
    expect(estimatedDuration('长'.repeat(100))).toBe(18)
  })
})

describe('SubtitleTimelineBuilder', () => {
  const builder = SubtitleTimelineBuilder
  it('uses a title fallback, weighted plain text and a short-line floor', () => {
    expect(builder.autoGenerate(emptyLyrics(), 9, 'demo')).toEqual([{ text: 'demo', startSec: 0, durationSec: 9 }])
    const doc = { ...emptyLyrics(), rawText: '短\n一二三四五六七八九十\n一二三四五' }
    const screens = builder.autoGenerate(doc, 3.8, '')
    expect(screens.map(s => s.startSec)).toEqual([0, 0.8, 2.8])
    expect(screens.map(s => s.durationSec)).toEqual([0.8, 2, 1])
    const tiny = builder.fitToAudio(screens, 0.3)
    tiny.forEach(s => expect(s.durationSec).toBeCloseTo(0.1))
  })
  it('preserves the intro and ripples manual duration changes through following cues', () => {
    const doc = { ...emptyLyrics(), rawText: '[00:07.50]乙\n[00:02]甲\n[00:13]丙', timeOffsetSec: 1.25 }
    const screens = builder.autoGenerate(doc, 18, '')
    expect(screens.map(s => s.startSec)).toEqual([3.25, 8.75, 14.25])
    expect(screens.map(s => s.durationSec)).toEqual([5.5, 5.5, 3.75])
    const edited = builder.updateDuration(screens, 0, 3)
    expect(edited.map(s => s.startSec)).toEqual([3.25, 6.25, 11.75])
    expect(edited[2].durationSec).toBe(3.75)
    expect(builder.fitToAudio(edited, 18)[0].startSec).toBe(3.25)
    expect(builder.updateDuration(edited, 1, NaN)[1].durationSec).toBe(0.4)
  })
})

describe('PCM and projects', () => {
  it('limits peaks with a shared stereo gain and leaves earlier quiet audio unchanged', () => {
    const left = new Float32Array([0.25, 2, 0.25]), right = new Float32Array([-0.5, -1, -0.5])
    limitPeaks(left, right)
    expect(left[0]).toBe(0.25)
    expect(right[0]).toBe(-0.5)
    expect(left[1]).toBeLessThanOrEqual(1)
    expect(left[1]).toBeCloseTo(-2 * right[1])
    expect(left[2]).toBeGreaterThan(0.125)
    expect(left[2]).toBeLessThan(0.25)
  })
  it('encodes little-endian RIFF PCM with correctly interleaved signed stereo data', () => {
    const planes = [new Float32Array([-1, 0, 1]), new Float32Array([0.5, -0.5, 0])]
    const wav = encodeWav({ sampleRate: RATE, length: 3, numberOfChannels: 2, getChannelData: i => planes[i] })
    const v = new DataView(wav)
    const tag = (n: number) => String.fromCharCode(...new Uint8Array(wav, n, 4))
    expect([tag(0), tag(8), tag(12), tag(36)]).toEqual(['RIFF', 'WAVE', 'fmt ', 'data'])
    expect([4, 16, 24, 28, 40].map(i => v.getUint32(i, true))).toEqual([wav.byteLength - 8, 16, RATE, 192000, 12])
    expect([20, 22, 32, 34].map(i => v.getUint16(i, true))).toEqual([1, 2, 4, 16])
    expect(Array.from({ length: 6 }, (_, i) => v.getInt16(44 + i * 2, true))).toEqual([-32768, 16384, 0, -16384, 32767, 0])
  })
  it('rejects corrupt edits before replacing the open project', () => {
    const project = createProject()
    project.tracks[0].clips.push(createClip('a', 'take', 100))
    const data = { sampleRate: RATE, project, sources: [{ id: 'a', channels: 2, length: 100 }] }
    expect(() => validateManifest(data)).not.toThrow()
    project.tracks[0].clips[0].offset = 1
    expect(() => validateManifest(data)).toThrow()
  })
})

describe('cover composition', () => {
  it('fades in and out and prioritises the next timestamp in overlapping subtitles', () => {
    const screens = [{ text: 'A', startSec: 1, durationSec: 2 }, { text: 'B', startSec: 2, durationSec: 1 }]
    expect(cueAt(screens, 0, 5)).toBeUndefined()
    expect(cueAt(screens, 1.125, 5)?.opacity).toBeCloseTo(0.5)
    expect(cueAt(screens, 1.5, 5)?.opacity).toBe(1)
    expect(cueAt(screens, 2, 5)).toEqual({ text: 'B', opacity: 0 })
    expect(cueAt(screens, 2.5, 2.4)).toBeUndefined()
  })
  it('makes static brush streaks only near the original strokes', () => {
    const pixels = new Uint8ClampedArray(64 * 64 * 4)
    for (let y = 12; y < 52; y++) for (let x = 12; x < 52; x++) pixels[(y * 64 + x) * 4 + 3] = 255
    const original = pixels.slice()
    bristles(pixels, 64, 64)
    const changed = pixels.filter((value, i) => value !== original[i])
    expect(changed.length).toBeGreaterThan(0)
    expect(changed.every(n => n > 0 && n < 255)).toBe(true)
    expect(pixels[(32 * 64 + 32) * 4 + 3]).toBe(255)
    bristles(original, 64, 64)
    expect(pixels).toEqual(original)
  })
})
