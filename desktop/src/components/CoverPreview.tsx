import { useLayoutEffect, useRef, useState } from 'react'
import type { CoverPlayback } from '../audio/CoverPlayback'
import { screenAt } from '../audio/LyricsModel'
import { cueAt, drawCover, ratios, type RenderCover } from '../audio/VideoCoverExporter'
import { Button } from './Controls'

export function coverTime(seconds: number) {
  const ticks = Math.round(seconds * 10)
  const pad = (n: number) => String(Math.floor(n)).padStart(2, '0')
  return pad(ticks / 600) + ':' + pad(ticks / 10 % 60) + '.' + ticks % 10
}

export function editingText(target: EventTarget | null) {
  return target instanceof Element && !!target.closest('input:not([type=range]),textarea,[contenteditable]')
}

interface Props {
  cover: RenderCover
  player: CoverPlayback
  busy: boolean
  onScreen: (index: number) => void
  onLine: (index: number | undefined) => void
  onPreparing: (preparing: boolean) => void
  onError: (message: string) => void
}

// Keep clock ticks local to the canvas and transport. The editor only needs
// a notification when the active line changes, never a render per frame.
export function CoverPreview({ cover, player, busy, onScreen, onLine, onPreparing, onError }: Props) {
  const canvas = useRef<HTMLCanvasElement>(null)
  const [time, setTime] = useState(0)
  const [playing, setPlaying] = useState(false)
  const video = cover.visual instanceof HTMLVideoElement ? cover.visual : undefined
  const paint = useRef<() => void>(() => {})
  const active = useRef(-1)
  const [w, h] = ratios[cover.ratio]

  useLayoutEffect(() => {
    paint.current = () => {
      const t = player.time
      setTime(t)
      const i = cueAt(cover.screens, t, player.duration) ? screenAt(cover.screens, t) : -1
      if (i !== active.current) { active.current = i; onScreen(i) }
      drawCover(canvas.current!, cover, t, player.duration)
    }
    // Caption edits and timing changes redraw even while paused.
    if (!busy) {
      player.updateLine(cover.screens)
      paint.current()
    }
  }, [cover, busy, player, onScreen])

  useLayoutEffect(() => {
    if (busy) return
    let raf = 0, next = 0
    const alignVideo = (force: boolean) => {
      if (!video || !(video.duration > 0)) return
      const target = player.time % video.duration
      const drift = Math.abs(video.currentTime - target)
      if (force ? drift > 0.001 : !video.seeking && drift > 0.075) video.currentTime = target
    }
    const tick = () => {
      if (!player.running) return
      const t = player.time
      if (t >= player.end) { player.pause(); return }
      if (t >= next) {
        alignVideo(false)
        paint.current()
        next = Math.max(next + 1 / 30, t + 1 / 60)
      }
      raf = requestAnimationFrame(tick)
    }
    function refresh(error?: string) {
      cancelAnimationFrame(raf)
      setPlaying(player.playing && player.lineIndex === undefined)
      onLine(player.lineIndex)
      onPreparing(player.playing && !player.running)
      if (error) onError(error)
      else if (player.playing && !player.running) onError('')
      alignVideo(true)
      if (player.running) {
        if (video?.paused) void video.play().catch(error => {
          if (error?.name !== 'AbortError' && player.onChange === refresh) onError('无法播放背景视频。')
        })
        next = player.time + 1 / 30
        raf = requestAnimationFrame(tick)
      } else video?.pause()
      paint.current()
    }
    const seeked = () => { if (!player.running) paint.current() }
    video?.addEventListener('seeked', seeked)
    player.onChange = refresh
    refresh()
    return () => {
      player.onChange = undefined
      cancelAnimationFrame(raf)
      video?.removeEventListener('seeked', seeked)
      video?.pause()
    }
  }, [player, video, busy, onLine, onPreparing, onError])

  return <>
    <div className="preview"><canvas ref={canvas} width={w / 2} height={h / 2}/></div>
    <div className="coverTransport">
      <Button className="primary" tip="试听音频与字幕对齐（空格）" aria-label={playing ? '暂停' : '试听'}
        icon={playing ? 'pause' : 'play'} onClick={() => player.toggle()}>{playing ? '暂停' : '试听'}</Button>
      <input type="range" aria-label="试听进度" min={0} max={player.duration} step="any" value={time}
        onChange={e => player.seek(e.target.valueAsNumber)}/>
      <span>{coverTime(time)} / {coverTime(player.duration)}</span>
    </div>
  </>
}
