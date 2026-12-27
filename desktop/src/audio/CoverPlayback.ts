import { fusionMix } from './OfflineMixdown'
import { cueEnd, type SubtitleScreen } from './LyricsModel'
import { RATE, clamp, type Assets, type Project } from './TimelineModel'

// One immutable, fully processed mix per sheet. Seeking creates a new source
// at the desired sample without restarting the vocal effects or workspace.
export class CoverPlayback {
  private context?: AudioContext
  private source?: AudioBufferSourceNode
  private offset = 0
  private start = 0
  private generation = 0
  private buffer?: AudioBuffer
  private line?: { index: number; end: number }
  mix?: Promise<AudioBuffer>
  playing = false
  onChange?: (error?: string) => void

  constructor(private project: Project, private assets: Assets, readonly duration: number) {}

  get running() { return !!this.source }
  get lineIndex() { return this.line?.index }
  get end() { return this.line?.end ?? this.duration }
  get time() {
    const elapsed = this.source ? this.source.context.currentTime - this.start : 0
    return clamp(this.offset + elapsed, 0, this.end)
  }

  prepare() {
    return this.mix ??= fusionMix(this.project, this.assets, () => {}).catch(error => {
      this.mix = undefined
      throw error
    })
  }

  toggle(fromKeyboard = false) {
    // The scheduled audio stop may have fired before RAF or onended.
    if (!fromKeyboard && this.line && this.time >= this.end) this.pause(this.end)
    if (!this.playing) this.move(this.offset >= this.duration ? 0 : this.offset, true)
    else if (!this.line || fromKeyboard) this.pause()
    else {
      // Promote the playing line to the full mix, keeping the same source.
      this.line = undefined
      this.scheduleEnd()
      this.onChange?.()
    }
  }

  seek(seconds: number) {
    this.line = undefined
    this.move(seconds, this.playing)
  }

  audition(screens: SubtitleScreen[], index: number) {
    if (this.lineIndex === index) { this.pause(); return }
    const { startSec } = screens[index]
    const end = cueEnd(screens, index, this.duration)
    if (startSec >= end) return
    this.line = { index, end }
    this.move(startSec, true)
  }

  updateLine(screens: SubtitleScreen[]) {
    if (!this.line) return
    const { index } = this.line
    const screen = screens[index]
    if (!screen) { this.pause(); return }
    const time = this.time
    const end = cueEnd(screens, index, this.duration)
    if (time >= this.line.end || time >= end || screen.startSec >= end) {
      this.pause(Math.min(end, this.line.end))
      return
    }
    const changed = this.line.end !== end
    this.line.end = end
    if (time < screen.startSec) this.move(screen.startSec, true)
    else if (changed) this.scheduleEnd()
  }

  private move(seconds: number, play: boolean) {
    this.offset = clamp(seconds, 0, this.duration)
    if (this.offset >= this.duration) {
      this.pause(this.duration)
    } else if (this.source) {
      this.startSource()
    } else if (play && !this.playing) {
      void this.play()
    } else this.onChange?.()
  }

  private async play() {
    const generation = ++this.generation
    this.playing = true
    this.onChange?.()
    try {
      const context = this.context ??= new AudioContext({ sampleRate: RATE, latencyHint: 'interactive' })
      const [buffer] = await Promise.all([this.prepare(), context.resume()])
      // Pause, close and export can all happen while the offline mix is rendering.
      if (generation !== this.generation) return
      this.buffer = buffer
      this.startSource()
    } catch {
      if (generation !== this.generation) return
      this.stop()
      this.onChange?.('无法试听，请检查音频素材和输出设备。')
    }
  }

  private startSource() {
    this.disconnect()
    const ctx = this.context!
    const source = ctx.createBufferSource()
    this.source = source
    source.buffer = this.buffer!
    source.connect(ctx.destination)
    source.onended = () => {
      if (source === this.source) this.pause(this.end)
    }
    this.start = ctx.currentTime
    source.start(this.start, this.offset)
    if (this.line) this.scheduleEnd()
    this.onChange?.()
  }

  private scheduleEnd() {
    // Web Audio replaces a pending stop when stop(when) is called again.
    // No dependence on RAF timing, even while a video seek is decoding.
    this.source?.stop(this.start + (this.end - this.offset))
  }

  private disconnect() {
    if (!this.source) return
    this.source.onended = null
    this.source.stop()
    this.source.disconnect()
    this.source = undefined
  }

  pause(time = this.time) {
    ++this.generation
    this.offset = time
    this.playing = false
    this.line = undefined
    this.disconnect()
    this.onChange?.()
  }

  stop() {
    this.pause()
    void this.context?.close()
    this.context = undefined
  }
}
