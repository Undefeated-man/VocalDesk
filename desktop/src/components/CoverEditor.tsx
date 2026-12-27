import { useEffect, useLayoutEffect, useRef, useState } from 'react'
import { RATE, audible } from '../audio/TimelineModel'
import { renderFrames } from '../audio/OfflineMixdown'
import { SubtitleTimelineBuilder as Timeline, cueEnd, screenAt } from '../audio/LyricsModel'
import { backgrounds, fonts, ratios, videoFormat, type Cover, type RenderCover, type Visual } from '../audio/VideoCoverExporter'
import type { Studio } from '../useStudio'
import { Button, Range, Segments, Sheet, Tooltip, timecode } from './Controls'
import { CoverPlayback } from '../audio/CoverPlayback'
import { CoverPreview, coverTime, editingText } from './CoverPreview'

function coverEdits(initial: Cover, { visual, customFont, ...next }: RenderCover): Cover | undefined {
  if (initial.ratio === next.ratio && initial.background === next.background && initial.font === next.font &&
    initial.title === next.title && initial.subtitle === next.subtitle && initial.dimming === next.dimming &&
    initial.mediaFile === next.mediaFile && initial.fontFile === next.fontFile &&
    initial.screens.length === next.screens.length && initial.screens.every((line, i) => {
      const other = next.screens[i]
      return line.text === other.text && line.startSec === other.startSec && line.durationSec === other.durationSec
    })) return
  return next
}

export function CoverEditor({ s }: { s: Studio }) {
  const project = s.project
  const total = renderFrames(audible(project.tracks)) / RATE
  const generate = () => Timeline.autoGenerate(project.lyrics, total, project.name)
  const [initial] = useState<Cover>(() => project.videoCover ?? {
    ratio: '16:9', background: '仿黑胶', font: '行楷飞白', title: project.name, subtitle: '',
    dimming: 0.42, screens: generate()
  })
  const [cover, setCover] = useState<RenderCover>(initial)
  const latest = useRef<RenderCover>(initial)
  const patch = (value: Partial<RenderCover>) => {
    latest.current = { ...latest.current, ...value }
    setCover(latest.current)
  }
  const [player] = useState(() => new CoverPlayback(project, s.assets, total))
  const [index, setIndex] = useState(-1)
  const [audition, setAudition] = useState<number>()
  const [preparing, setPreparing] = useState(false)
  const list = useRef<HTMLDivElement>(null)
  const [error, setError] = useState('')
  const [pending, setPending] = useState(0)
  const loading = pending > 0
  const media = useRef<HTMLInputElement>(null)
  const fontFile = useRef<HTMLInputElement>(null)
  const face = useRef<FontFace | undefined>(undefined)
  const url = useRef('')
  const pendingURL = useRef('')
  const custom = cover.background.startsWith('自定义')
  const video = cover.background === '自定义视频'
  const finish = () => {
    // Escape and native dialog cancellation can arrive before the duration
    // field blurs. Read the edit synchronously, including that last change.
    if (document.activeElement instanceof HTMLInputElement) document.activeElement.blur()
    player.stop()
    return coverEdits(initial, latest.current)
  }
  const close = () => {
    if (s.busy) return
    const edits = finish()
    if (edits) s.edit(p => { p.videoCover = edits }, 'metadata')
    s.setSheet(undefined)
  }
  useLayoutEffect(() => {
    if (initial.mediaFile) void chooseMedia(initial.mediaFile)
    if (initial.fontFile) void chooseFont(initial.fontFile)
    return () => {
      player.onChange = undefined
      player.stop()
      if (url.current) URL.revokeObjectURL(url.current)
      if (pendingURL.current) URL.revokeObjectURL(pendingURL.current)
      if (face.current) document.fonts.delete(face.current)
    }
  }, [player, initial])
  useEffect(() => {
    // Warm up the mix without opening an output device until Play.
    void player.prepare().catch(() => {}) // A play request retries and reports errors.
  }, [player])
  useEffect(() => {
    const key = (e: KeyboardEvent) => {
      if (s.busy || e.isComposing || e.defaultPrevented) return
      if (e.key === 'Escape') { e.preventDefault(); close(); return }
      if ((e.code !== 'Space' && e.key !== ' ') || e.ctrlKey || e.metaKey || e.altKey || e.shiftKey ||
          editingText(e.target) || editingText(document.activeElement)) return
      e.preventDefault()
      if (!loading && !e.repeat) player.toggle(true)
    }
    window.addEventListener('keydown', key)
    return () => window.removeEventListener('keydown', key)
  }, [s.busy, loading, player])
  useEffect(() => {
    if (index < 0 || editingText(document.activeElement)) return
    list.current?.children[index]?.scrollIntoView?.({
      block: 'nearest', behavior: window.matchMedia?.('(prefers-reduced-motion: reduce)').matches ? 'instant' : 'smooth'
    })
  }, [index])
  async function chooseMedia(file: File) {
    setPending(n => n + 1)
    setError('')
    try {
      const src = URL.createObjectURL(file)
      pendingURL.current = src
      let visual: Visual
      if (video) {
        const movie = document.createElement('video')
        movie.muted = movie.loop = movie.playsInline = true
        await new Promise<void>((resolve, reject) => {
          movie.onloadeddata = () => resolve()
          movie.onerror = () => reject(new Error('无法解码视频'))
          movie.src = src
        })
        movie.onloadeddata = movie.onerror = null
        visual = movie
      } else {
        visual = new Image()
        visual.src = src
        await visual.decode()
      }
      if (!media.current) return
      if (url.current) URL.revokeObjectURL(url.current)
      url.current = src
      patch({ visual, mediaFile: file })
    } catch {
      if (pendingURL.current) URL.revokeObjectURL(pendingURL.current)
      setError('无法读取背景，请换一个本机支持的文件。')
    } finally { pendingURL.current = ''; setPending(n => n - 1) }
  }
  async function chooseFont(file: File) {
    setPending(n => n + 1)
    setError('')
    try {
      const font = await new FontFace('VocalDeskCover-' + crypto.randomUUID(), await file.arrayBuffer()).load()
      if (!fontFile.current) return
      if (face.current) document.fonts.delete(face.current)
      document.fonts.add(font)
      face.current = font
      patch({ customFont: font.family, fontFile: file })
    } catch { setError('无法读取字体文件。') }
    finally { setPending(n => n - 1) }
  }
  const { screens } = cover
  const last = screens.at(-1)
  const replaceScreens = (next: Cover['screens']) => {
    // A regenerated or deleted line must not transfer its stop to a new row at that index.
    if (player.lineIndex !== undefined) player.pause()
    patch({ screens: next })
  }
  const [w, h] = ratios[cover.ratio]
  let format: ReturnType<typeof videoFormat> | undefined
  try { format = videoFormat() } catch { /* Show an unavailable encoder in the footer. */ }
  return <Sheet label="字幕封面视频" className="coverEditor" close={close}>
    <fieldset className="coverFields" disabled={s.busy || loading}>
      <div className="coverControls">
        <div className="line"><h2>字幕封面视频</h2><span>{w} × {h}</span></div>
        <CoverPreview cover={cover} player={player} busy={s.busy} onScreen={setIndex} onLine={setAudition}
          onPreparing={setPreparing} onError={setError}/>
        <div className="line">画面比例<Segments label="画面比例" options={Object.keys(ratios) as Cover['ratio'][]}
          active={cover.ratio} onChange={ratio => patch({ ratio })}/></div>
        <div className="line">封面背景<Segments label="封面背景" options={backgrounds}
          active={cover.background} onChange={background => {
            if (background !== cover.background) { setError(''); patch({ background, visual: undefined, mediaFile: undefined }) }
          }}/></div>
        <div className="line">字幕字体<Segments label="字幕字体" options={Object.keys(fonts) as Cover['font'][]}
          active={cover.font} onChange={font => patch({ font, customFont: undefined, fontFile: undefined })}/></div>
        <div className="line">
          <input aria-label="标题" placeholder="标题" value={cover.title} onChange={e => {
            const title = e.target.value
            const useTitle = screens.length === 1 && screens[0].text === cover.title
            patch({ title, screens: useTitle ? [{ ...screens[0], text: title }] : screens })
          }}/>
          <input aria-label="演唱者" placeholder="演唱者 / 副标题" value={cover.subtitle} onChange={e => patch({ subtitle: e.target.value })}/>
        </div>
        <Range label="封面压暗" min={15} max={75} value={cover.dimming * 100}
          readout={Math.round(cover.dimming * 100) + '%'} onChange={n => patch({ dimming: n / 100 })}/>
        <div className="line">
          {cover.background !== '流光律动' && <Button tip="选择本地背景" icon="folder" onClick={() => media.current?.click()}>
            {cover.visual ? '更换' : '选择'}{video ? '静音循环视频' : custom ? '背景图片' : '唱片封面'}
          </Button>}
          <button onClick={() => fontFile.current?.click()}>{cover.customFont ? '已载入本地字体' : '载入本地字体…'}</button>
        </div>
        <input hidden type="file" ref={media} accept={video ? 'video/*' : 'image/*'}
          onChange={e => { const f = e.target.files?.[0]; e.target.value = ''; if (f) void chooseMedia(f) }}/>
        <input hidden type="file" ref={fontFile} accept=".ttf,.otf,.woff,.woff2"
          onChange={e => { const f = e.target.files?.[0]; e.target.value = ''; if (f) void chooseFont(f) }}/>
      </div>
      <div className="subtitles">
        <div className="line"><h3>分屏字幕 · {screens.length} 屏</h3>
          <button title="按工程歌词和时间戳重新生成字幕" onClick={() => replaceScreens(generate())}>按音频自动重排</button>
          <button disabled={!screens.length} onClick={() => patch({ screens: Timeline.fitToAudio(screens, total) })}>适配音频</button>
        </div>
        <div className="cueList" ref={list}>
          {screens.map((line, i) => {
            const playing = i === audition
            const adjust = (delta: number) => <button key={delta}
              disabled={delta < 0 && line.durationSec <= 0.4}
              aria-label={(delta < 0 ? '缩短' : '延长') + Math.abs(delta) + 's'}
              onClick={() => patch({ screens: Timeline.updateDuration(screens, i, line.durationSec + delta) })}
            >{delta < 0 ? '−' : '+'}{Math.abs(delta)}s</button>
            return <div className={'cue' + (i === index ? ' chosen' : '')} key={i}
              aria-current={i === index ? 'true' : undefined}
              onClick={e => {
                if (!(e.target as Element).closest('button,input[type=number]')) player.seek(line.startSec)
              }}>
              <input aria-label={'第 ' + (i + 1) + ' 屏字幕'} value={line.text} onChange={e => patch({
                screens: screens.map((x, j) => j === i ? { ...x, text: e.target.value } : x)
              })}/>
              <Button className={playing ? 'cuePlay primary' : 'cuePlay'} icon={playing ? 'stop' : 'play'}
                tip={playing ? '停止单句试听' : '试听当前这一句'} disabled={line.startSec >= cueEnd(screens, i, total)}
                onClick={() => player.audition(screens, i)}/>
              <Button className="cueDelete" icon="trash" tip="删除本屏"
                onClick={() => replaceScreens(Timeline.removeScreen(screens, i))}/>
              <div className="cueTiming">
                <button className="cueRange" onClick={() => player.seek(line.startSec)}>
                  {coverTime(line.startSec)} – {coverTime(line.startSec + line.durationSec)}
                </button>
                {adjust(-0.5)}{adjust(-0.1)}
                <input aria-label={'第 ' + (i + 1) + ' 屏时长'} type="number" min="0.4" step="0.1"
                  key={line.durationSec} defaultValue={line.durationSec.toFixed(2)}
                  onKeyDown={e => { if (e.key === 'Enter') e.currentTarget.blur() }}
                  onBlur={e => {
                    const n = e.target.valueAsNumber
                    if (n !== Number(line.durationSec.toFixed(2))) {
                      patch({ screens: Timeline.updateDuration(screens, i, n) })
                      e.currentTarget.value = String(Math.max(0.4, n || 0))
                    }
                  }}/>
                {adjust(0.1)}{adjust(0.5)}
              </div>
            </div>
          })}
        </div>
        <small>{screens.length ? '修改一屏时长会顺延后续字幕。视频在音频结束时停止。'
          : '可点「按音频自动重排」恢复字幕，或仅导出封面和混音。'}</small>
        <div className="line"><span>字幕 {timecode(last ? (last.startSec + last.durationSec) * RATE : 0)}</span>
          <span>音频 {timecode(total * RATE)}</span></div>
        {screenAt(screens, total - 0.001) < screens.length - 1 && <span className="danger">有字幕超出音频长度</span>}
      </div>
    </fieldset>
    <footer>
      <small>{preparing ? '正在准备试听混音…' : error ||
        (custom && !cover.visual && !loading ? '请重新选择本地背景' + (video ? '视频' : '图片') + '。' : '') || s.message ||
        (!format ? '没有可用的视频编码器' : '24 fps · 导出用时约等于音频时长')}</small>
      <button disabled={s.busy} onClick={close}>取消</button>
      <button className="primary" disabled={s.busy || loading || !format || (custom && !cover.visual)}
        onClick={() => {
          const edits = finish()
          s.deliver('video', { ...latest.current, edits }, player.mix)
        }}>选择位置并导出 {format?.extension.toUpperCase()}</button>
    </footer>
    <Tooltip delay={s.prefs.tooltip}/>
  </Sheet>
}
