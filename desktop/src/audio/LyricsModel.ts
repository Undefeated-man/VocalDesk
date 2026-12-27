export interface LyricLine { text: string; timestampSec?: number }
export interface LyricsDocument {
  rawText: string
  secondsPerLine: number
  timeOffsetSec: number
  autoScrollEnabled: boolean
  syncWithTimestamps: boolean
  isVisible: boolean
}
export const emptyLyrics = (): LyricsDocument => ({
  rawText: '', secondsPerLine: 4, timeOffsetSec: 0,
  autoScrollEnabled: true, syncWithTimestamps: true, isVisible: false
})

export function parseLyrics(raw: string) {
  const timed: LyricLine[] = [], plain: LyricLine[] = []
  let offsetSec: number | undefined
  for (let text of raw.split(/\r\n?|\n/)) {
    text = text.trim()
    const offset = /^\[\s*offset:\s*([+-]?\d+)\s*\]$/i.exec(text)
    if (offset) {
      offsetSec = Number(offset[1]) / 1000
      continue
    }
    if (/^\[(ti|ar|al|by|re|ve|length|language|kana):.*\]$/i.test(text)) continue
    const times: number[] = []
    for (;;) {
      const tag = /^\[(\d+):([0-5]?\d)(?:[.:](\d+))?\]\s*/.exec(text)
      if (!tag) break
      const sec = Number(tag[1]) * 60 + Number(tag[2]) + Number('0.' + (tag[3] ?? '0'))
      if (Number.isFinite(sec)) times.push(sec)
      text = text.slice(tag[0].length)
    }
    text = text.replace(/<\d+:\d{2}(?:[.:]\d+)?>|\(\d+,\d+(?:,\d+)?\)/g, '').trim()
    if (!text) continue
    if (!times.length) plain.push({ text })
    for (const timestampSec of times) timed.push({ text, timestampSec })
  }
  const lines = timed.length ? timed.sort((a, b) => a.timestampSec! - b.timestampSec!) : plain
  return { lines, offsetSec, timed: timed.length > 0 }
}

export function singableWeight(text: string) {
  let weight = 0, word = false
  for (const char of text) {
    if (/[\p{P}\p{S}\s]/u.test(char)) word = false
    else if (/[\u4e00-\u9fff\u3040-\u30ff\uac00-\ud7af]/u.test(char)) {
      weight++
      word = false
    } else if (/[\p{L}\p{N}]/u.test(char)) {
      if (!word) weight += 1.45
      word = true
    }
  }
  return Math.max(2, weight)
}

export function estimatedDuration(text: string, secondsPerLine = 4) {
  return Math.min(18, Math.max(1.2, singableWeight(text) * secondsPerLine / 10 + 0.55))
}

export interface SubtitleScreen { text: string; startSec: number; durationSec: number }

export function lyricTimeline(doc: LyricsDocument) {
  const { lines, timed } = parseLyrics(doc.rawText)
  let cursor = 0
  const screens = lines.map(({ text, timestampSec }, i) => {
    let durationSec = estimatedDuration(text, doc.secondsPerLine)
    let startSec = cursor
    if (timed && doc.syncWithTimestamps) {
      startSec = timestampSec! - doc.timeOffsetSec
      const next = lines[i + 1]?.timestampSec
      if (next !== undefined) durationSec = next - timestampSec!
    }
    cursor = startSec + durationSec
    return { text, startSec, durationSec }
  })
  return { screens, timed: timed && doc.syncWithTimestamps }
}

export function screenAt(screens: SubtitleScreen[], seconds: number) {
  let low = 0, high = screens.length
  while (low < high) {
    const mid = (low + high) >>> 1
    if (screens[mid].startSec <= seconds) low = mid + 1
    else high = mid
  }
  return low - 1
}

// A later timestamp supersedes a line even if its minimum duration overlaps.
export function cueEnd(screens: SubtitleScreen[], index: number, duration: number) {
  const line = screens[index]
  return Math.min(duration, line.startSec + line.durationSec, screens[index + 1]?.startSec ?? duration)
}

function reflow(screens: SubtitleScreen[], from: number) {
  for (let i = Math.max(1, from); i < screens.length; i++) {
    screens[i].startSec = screens[i - 1].startSec + screens[i - 1].durationSec
  }
  return screens
}

// Redistribute short lines first. Even very short audio should fit every line.
export function fitToAudio(input: SubtitleScreen[], total: number) {
  const screens = input.map(s => ({ ...s }))
  if (!screens.length || !(total > 0)) return screens
  screens[0].startSec = screens[0].startSec < total ? Math.max(0, screens[0].startSec) : 0
  let left = total - screens[0].startSec
  const floor = Math.min(0.8, left / screens.length)
  const weights = screens.map(s => ({ s, w: singableWeight(s.text) })).sort((a, b) => a.w - b.w)
  let sum = weights.reduce((n, { w }) => n + w, 0)
  for (const { s, w } of weights) {
    s.durationSec = Math.max(floor, left * w / sum)
    left -= s.durationSec
    sum -= w
  }
  reflow(screens, 1)
  const last = screens[screens.length - 1]
  last.durationSec = Math.max(0, total - last.startSec)
  return screens
}

export const SubtitleTimelineBuilder = {
  autoGenerate(doc: LyricsDocument, total: number, fallbackTitle: string): SubtitleScreen[] {
    total = Number.isFinite(total) ? Math.max(0, total) : 0
    // The Swift export sheet offsets cue positions. The prompter offsets its playback clock.
    const { screens, timed } = lyricTimeline({ ...doc, timeOffsetSec: -doc.timeOffsetSec })
    if (!screens.length) return [{ text: fallbackTitle, startSec: 0, durationSec: total }]
    if (!timed) return fitToAudio(screens, total)
    for (const s of screens) s.startSec = Math.max(0, Math.min(total, s.startSec))
    return screens.map((s, i) => ({
      ...s, durationSec: Math.max(0.8, (screens[i + 1]?.startSec ?? total) - s.startSec)
    }))
  },
  fitToAudio,
  removeScreen(input: SubtitleScreen[], index: number) {
    const screens = input.filter((_, i) => i !== index).map(s => ({ ...s }))
    if (screens.length) screens[0].startSec = input[0].startSec
    return reflow(screens, 1)
  },
  updateDuration(input: SubtitleScreen[], index: number, seconds: number) {
    const screens = input.map(s => ({ ...s }))
    if (!screens[index]) return screens
    screens[index].durationSec = Number.isFinite(seconds) ? Math.max(0.4, seconds) : 0.4
    return reflow(screens, index + 1)
  }
}
