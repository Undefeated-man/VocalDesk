import { useEffect, useRef, useState } from 'react'
import { RATE, audible } from '../audio/TimelineModel'
import { renderFrames } from '../audio/OfflineMixdown'
import { SubtitleTimelineBuilder as Timeline, screenAt } from '../audio/LyricsModel'
import { backgrounds, drawCover, fonts, ratios, videoFormat, type Cover, type Visual } from '../audio/VideoCoverExporter'
import type { Studio } from '../useStudio'
import { Button, Range, Segments, Sheet, timecode } from './Controls'

function Preview({ cover, at, paused, length }: { cover: Cover; at: number; paused: boolean; length: number }) {
  const canvas = useRef<HTMLCanvasElement>(null)
  const latest = useRef(cover)
  latest.current = cover
  useEffect(() => {
    if (paused) return
    let t = at
    const video = cover.visual instanceof HTMLVideoElement ? cover.visual : undefined
    if (video && video.duration) {
      video.currentTime = at % video.duration
      void video.play().catch(() => undefined)
    }
    const start = performance.now()
    const paint = () => {
      t = (at + (performance.now() - start) / 1000) % Math.max(0.1, length)
      drawCover(canvas.current!, latest.current, t, length)
    }
    paint()
    const timer = window.setInterval(paint, 1000 / 24)
    return () => { clearInterval(timer); video?.pause() }
  }, [at, paused, length, cover.visual])
  const [w, h] = ratios[cover.ratio]
  return <div className="preview"><canvas ref={canvas} width={w / 2} height={h / 2}/></div>
}

export function CoverEditor({ s }: { s: Studio }) {
  const project = s.project
  const total = renderFrames(audible(project.tracks)) / RATE
  const generate = () => Timeline.autoGenerate(project.lyrics, total, project.name)
  const [cover, set] = useState<Cover>(() => ({
    ratio: '16:9', background: '仿黑胶', font: '行楷飞白', title: project.name, subtitle: '',
    dimming: 0.42, screens: generate()
  }))
  const [index, setIndex] = useState(0)
  const [error, setError] = useState('')
  const [loading, setLoading] = useState(false)
  const media = useRef<HTMLInputElement>(null)
  const fontFile = useRef<HTMLInputElement>(null)
  const face = useRef<FontFace | undefined>(undefined)
  const url = useRef('')
  const custom = cover.background.startsWith('自定义')
  const video = cover.background === '自定义视频'
  const close = () => { if (!s.busy) s.setSheet(undefined) }
  useEffect(() => () => {
    if (url.current) URL.revokeObjectURL(url.current)
    if (face.current) document.fonts.delete(face.current)
  }, [])
  const patch = (value: Partial<Cover>) => set(prev => ({ ...prev, ...value }))
  async function chooseMedia(file: File) {
    const src = URL.createObjectURL(file)
    setLoading(true)
    setError('')
    try {
      let visual: Visual
      if (video) {
        const player = document.createElement('video')
        player.muted = player.loop = player.playsInline = true
        await new Promise<void>((resolve, reject) => {
          player.onloadeddata = () => resolve()
          player.onerror = () => reject(new Error('无法解码视频'))
          player.src = src
        })
        visual = player
      } else {
        visual = new Image()
        visual.src = src
        await visual.decode()
      }
      if (url.current) URL.revokeObjectURL(url.current)
      url.current = src
      patch({ visual })
    } catch {
      URL.revokeObjectURL(src)
      setError('无法读取背景，请换一个本机支持的文件。')
    } finally { setLoading(false) }
  }
  async function chooseFont(file: File) {
    setLoading(true)
    try {
      const font = await new FontFace('VocalDeskCover-' + crypto.randomUUID(), await file.arrayBuffer()).load()
      if (face.current) document.fonts.delete(face.current)
      document.fonts.add(font)
      face.current = font
      patch({ customFont: font.family })
      setError('')
    } catch { setError('无法读取字体文件。') }
    finally { setLoading(false) }
  }
  const { screens } = cover
  const last = screens.at(-1)!
  const [w, h] = ratios[cover.ratio]
  let format: ReturnType<typeof videoFormat> | undefined
  try { format = videoFormat() } catch { /* Show an unavailable encoder in the footer. */ }
  return <Sheet label="字幕封面视频" className="coverEditor" close={close}>
    <fieldset className="coverFields" disabled={s.busy || loading}>
      <div className="coverControls">
        <div className="line"><h2>字幕封面视频</h2><span>{w} × {h}</span></div>
        <Preview cover={cover} at={screens[index]?.startSec ?? 0} paused={s.busy} length={total}/>
        <div className="line">画面比例<Segments label="画面比例" options={Object.keys(ratios) as Cover['ratio'][]}
          active={cover.ratio} onChange={ratio => patch({ ratio })}/></div>
        <div className="line">封面背景<Segments label="封面背景" options={backgrounds}
          active={cover.background} onChange={background => {
            if (background !== cover.background) { setError(''); patch({ background, visual: undefined }) }
          }}/></div>
        <div className="line">字幕字体<Segments label="字幕字体" options={Object.keys(fonts) as Cover['font'][]}
          active={cover.font} onChange={font => patch({ font, customFont: undefined })}/></div>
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
          <button onClick={() => { patch({ screens: generate() }); setIndex(0) }}>重新生成</button>
          <button onClick={() => patch({ screens: Timeline.fitToAudio(screens, total) })}>适配音频</button>
        </div>
        <div className="cue titles"><span>开始</span><span>字幕</span><span>时长（秒）</span></div>
        <div className="cueList">
          {screens.map((line, i) => <div className={'cue' + (i === index ? ' chosen' : '')} key={i}
            onClick={() => setIndex(i)} onFocus={() => setIndex(i)}>
            <button onClick={() => setIndex(i)}>{timecode(line.startSec * RATE, false)}</button>
            <input aria-label={'第 ' + (i + 1) + ' 屏字幕'} value={line.text} onChange={e => patch({
              screens: screens.map((x, j) => j === i ? { ...x, text: e.target.value } : x)
            })}/>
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
          </div>)}
        </div>
        <small>修改一屏时长会顺延后续字幕。视频在音频结束时停止。</small>
        <div className="line"><span>字幕 {timecode((last.startSec + last.durationSec) * RATE)}</span>
          <span>音频 {timecode(total * RATE)}</span></div>
        {screenAt(screens, total - 0.001) < screens.length - 1 && <span className="danger">有字幕超出音频长度</span>}
      </div>
    </fieldset>
    <footer>
      <small>{error || s.message || (!format ? '没有可用的视频编码器' : '24 fps · 导出用时约等于音频时长')}</small>
      <button disabled={s.busy} onClick={close}>取消</button>
      <button className="primary" disabled={s.busy || loading || !format || (custom && !cover.visual)}
        onMouseDown={e => { if (document.activeElement instanceof HTMLInputElement) {
          e.preventDefault(); document.activeElement.blur()
        } }}
        onClick={() => s.deliver('video', cover)}>导出 {format?.extension.toUpperCase()}</button>
    </footer>
  </Sheet>
}
