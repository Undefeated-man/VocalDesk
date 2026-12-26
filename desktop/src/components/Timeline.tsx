import { memo, useLayoutEffect, useRef, useState, type CSSProperties, type PointerEvent } from 'react'
import {
  RATE, clamp, endFrame, moveClip, shift, snap, trimClip, type Clip, type Track
} from '../audio/TimelineModel'
import type { Studio } from '../useStudio'
import { Button, Icon, MenuButton, Popover, Range, Rename, timecode, type Choice } from './Controls'

const header = 292, row = 164, ruler = 56
const signed = (v: number) => (v >= 0 ? '+' : '') + v.toFixed(1)
function TrackHeader({ s, t }: { s: Studio; t: Track }) {
  const [rename, setRename] = useState(0)
  const peak = s.engine.peaks.get(t.id) ?? [0, 0]
  const selected = s.track.id === t.id
  const group = (fn: (track: Track) => void) => s.update(t.id, fn, 'mix')
  const options: Choice[] = [
    { icon: 'import', label: '导入音频到此轨…', action: () => s.pickAudio(t.id) },
    { icon: 'edit', label: '重命名轨道', action: () => setRename(v => v + 1) },
    { icon: 'tempo', label: '回环延迟校准…', action: () => s.showCalibration(t.id) },
    { icon: 'reset', label: '重置音量与声像', action: () => s.update(t.id, x => {
      x.volume = 1; x.pan = x.latencyMs = 0; x.muted = x.solo = false
    }) },
    { icon: 'trash', label: '移除轨道', danger: true, disabled: s.project.tracks.length === 1, action: () => s.removeTrack(t.id) }
  ]
  return <section className={'trackHeader' + (selected ? ' selected' : '')}
    onPointerDown={() => { if (!selected) s.select(t.id) }}
    onDragOver={e => e.preventDefault()} onDrop={e => {
      e.preventDefault()
      s.importAudio(Array.from(e.dataTransfer.files), t.id)
    }}>
    <div className="trackTitle">
      <Icon name={t.role === 'vocal' ? 'mic' : 'note'} size={17}/>
      <Rename label="点击修改轨道名称" value={t.name} commit={name => s.update(t.id, x => { x.name = name }, 'metadata')}
        disabled={s.disabled} request={rename}/>
      <Button tip={t.armed ? '取消待录，录制由顶栏控制' : '设为待录轨道'} disabled={s.disabled}
        className={t.armed ? 'record' : ''} aria-pressed={t.armed} onClick={() => {
          s.select(t.id)
          s.edit(p => p.tracks.forEach(x => { x.armed = !t.armed && x.id === t.id }), 'metadata')
        }}>R</Button>
      <Button tip="静音" disabled={s.disabled} aria-pressed={t.muted} className={t.muted ? 'primary' : ''}
        onClick={() => group(x => { x.muted = !x.muted })}>M</Button>
      <Button tip="独奏" disabled={s.disabled} aria-pressed={t.solo} className={t.solo ? 'solo' : ''}
        onClick={() => group(x => { x.solo = !x.solo })}>S</Button>
      <Button tip="轨道效果与人声预设" className={s.fxTrack === t ? 'primary' : ''}
        onClick={() => s.setInspector(s.fxTrack === t ? undefined : t.id)}>FX</Button>
      <MenuButton title={t.name} tip="轨道更多操作" icon="more" options={options} disabled={s.disabled}/>
    </div>
    <div className="meters" aria-label="左右声道峰值">
      {peak.map((level, i) => <div key={i}><b style={{ transform: 'scaleX(' + clamp((60 + 20 * Math.log10(level)) / 60, 0, 1) + ')',
        backgroundColor: level >= 1 || s.recording && t.armed ? 'var(--signal)' : 'var(--wave)' }}/></div>)}
    </div>
    <Range label="音量" min={0} max={1.5} step={0.01} value={t.volume} disabled={s.disabled}
      readout={(t.volume ? signed(20 * Math.log10(t.volume)) : '−∞') + ' dB'} onChange={n => group(x => { x.volume = n })}/>
    <Range label="声像" min={-1} max={1} step={0.01} value={t.pan} disabled={s.disabled}
      readout={t.pan ? (t.pan < 0 ? '左 ' : '右 ') + Math.round(Math.abs(t.pan) * 100) + '%' : '居中'}
      onChange={n => group(x => { x.pan = n })}/>
    <div className="offset" data-tip="负值让声音提前，正值让声音延后">
      <Range label="延迟微调" min={-200} max={200} value={t.latencyMs} disabled={s.disabled}
        readout={signed(t.latencyMs) + ' ms'} onChange={n => s.update(t.id, x => { x.latencyMs = n })}/>
      <div className="stepper">{[1, -1].map(delta => <button key={delta} disabled={s.disabled}
        aria-label={delta > 0 ? '增加延迟' : '减少延迟'} onClick={() => s.update(t.id, x => {
          x.latencyMs = clamp(x.latencyMs + delta, -200, 200)
        })}><Icon name="down" size={12}/></button>)}</div>
    </div>
  </section>
}

const summaries = new WeakMap<AudioBuffer, Float32Array[]>()
function peaks(buffer: AudioBuffer) {
  const cached = summaries.get(buffer)
  if (cached) return cached
  const levels = [new Float32Array(Math.ceil(buffer.length / 64))]
  const base = levels[0]
  for (let ch = 0; ch < buffer.numberOfChannels; ch++) {
    const data = buffer.getChannelData(ch)
    for (let i = 0; i < data.length; i++) base[i >>> 6] = Math.max(base[i >>> 6], Math.abs(data[i]))
  }
  while (levels.at(-1)!.length > 1) {
    const lower = levels.at(-1)!, level = new Float32Array(Math.ceil(lower.length / 2))
    for (let i = 0; i < level.length; i++) level[i] = Math.max(lower[2 * i], lower[2 * i + 1] ?? 0)
    levels.push(level)
  }
  summaries.set(buffer, levels)
  return levels
}
const Wave = memo(function Wave({ buffer, offset, scale, width, dark }: {
  buffer: AudioBuffer; offset: number; scale: number; width: number; dark: boolean
}) {
  const ref = useRef<HTMLCanvasElement>(null)
  useLayoutEffect(() => {
    const canvas = ref.current!, ctx = canvas.getContext('2d')!
    const dpr = devicePixelRatio
    canvas.width = Math.ceil(width * dpr)
    canvas.height = 108 * dpr
    ctx.scale(dpr, dpr)
    const levels = peaks(buffer)
    const n = clamp(Math.floor(Math.log2(scale / 64)), 0, levels.length - 1)
    const stride = 64 * 2 ** n, data = levels[n]
    ctx.fillStyle = getComputedStyle(canvas).color
    for (let i = 0; i < width; i++) {
      const from = Math.floor((offset + i * scale) / stride)
      const to = Math.ceil((offset + (i + 1) * scale) / stride)
      let peak = 0
      for (let j = from; j < to; j++) peak = Math.max(peak, data[j] ?? 0)
      const y = clamp(peak * 50, 0.5, 54)
      ctx.fillRect(i, 54 - y, 1, y * 2)
    }
  }, [buffer, offset, scale, width, dark])
  return <canvas ref={ref} style={{ width }}/>
})

const Ruler = memo(function Ruler({ pps, bpm, left, width }: { pps: number; bpm: number; left: number; width: number }) {
  const step = [1, 2, 5, 10, 15, 30, 60].find(n => n * pps > 64) ?? 60
  const labels = [], bar = 4 * pps * 60 / bpm
  const stride = Math.max(1, Math.ceil(46 / bar))
  for (let i = Math.floor(left / (step * pps)); i * step * pps < left + width; i++) {
    labels.push(<span key={'s' + i} style={{ left: i * step * pps }}>{timecode(i * step * RATE, false)}</span>)
  }
  for (let i = Math.floor(left / (bar * stride)) * stride; i * bar < left + width; i += stride) {
    labels.push(<small key={'b' + i} style={{ left: i * bar }}>{i + 1}</small>)
  }
  return <div className="ruler" data-ruler>{labels}</div>
})

interface Drag {
  source: Track; clip: Clip; edge?: 'left' | 'right'; start: number
  target: Track; preview: Clip; moved: boolean
}

export function Timeline({ s }: { s: Studio }) {
  const { project, frame, track, clip, disabled } = s
  const scroll = useRef<HTMLDivElement>(null)
  const [view, setView] = useState({ x: 0, width: 1000 })
  const [context, setContext] = useState<{ x: number; y: number; options: Choice[] }>()
  const drag = useRef<Drag | undefined>(undefined)
  const [preview, setPreview] = useState<Drag>()
  const [scrub, setScrub] = useState<number>()
  const [drop, setDrop] = useState(false)
  const pps = 2 ** s.zoom, scale = RATE / pps
  const oldScale = useRef(scale)
  const oldCount = useRef(project.tracks.length)
  const position = (scrub ?? frame) / scale
  const beat = pps * 60 / project.bpm
  const size = Math.max(view.width, 120 * pps, Math.max(frame, endFrame(project.tracks)) / scale + 30 * pps)
  const tick = beat >= 10 ? beat : beat * 4 * Math.ceil(10 / (beat * 4))
  const grid = { '--beat': tick + 'px', '--bar': (beat >= 10 ? 4 * beat : tick) + 'px', width: header + size } as CSSProperties
  function viewport() {
    const box = scroll.current!
    setView({ x: box.scrollLeft, width: box.clientWidth - header })
  }
  useLayoutEffect(() => {
    const observer = new ResizeObserver(viewport)
    observer.observe(scroll.current!)
    return () => observer.disconnect()
  }, [])
  useLayoutEffect(() => {
    const box = scroll.current!
    const x = frame / oldScale.current - box.scrollLeft
    const anchor = x >= 0 && x <= view.width ? x : view.width / 2
    box.scrollLeft = (box.scrollLeft + anchor) * oldScale.current / scale - anchor
    oldScale.current = scale
    viewport()
  }, [scale])
  useLayoutEffect(() => {
    if (s.mode && (position > view.x + view.width - 12 || position < view.x)) {
      scroll.current!.scrollLeft = Math.max(0, position - view.width * 0.2)
    } else if (!s.mode && frame === 0) scroll.current!.scrollLeft = 0
  }, [frame])
  useLayoutEffect(() => {
    if (project.tracks.length > oldCount.current) scroll.current!.scrollTop = scroll.current!.scrollHeight
    oldCount.current = project.tracks.length
  }, [project.tracks.length])
  function at(clientX: number) {
    const box = scroll.current!
    return Math.max(0, Math.round((clientX - box.getBoundingClientRect().left + box.scrollLeft - header) * scale))
  }
  function under(clientY: number) {
    const box = scroll.current!
    return project.tracks[Math.floor((clientY - box.getBoundingClientRect().top + box.scrollTop - ruler) / row)]
  }
  function down(e: PointerEvent<HTMLDivElement>) {
    const el = e.target as Element
    if (disabled || e.button !== 0 || !el.closest('.lane,.ruler,.emptyLane')) return
    e.preventDefault()
    document.activeElement instanceof HTMLElement && document.activeElement.blur()
    e.currentTarget.setPointerCapture(e.pointerId)
    const lane = !el.closest('.ruler') && under(e.clientY)
    const item = el.closest<HTMLElement>('[data-clip]')
    const hit = lane ? lane.clips.find(c => c.id === item?.dataset.clip) : undefined
    if (lane) s.select(lane.id, hit?.id)
    if (lane && hit) {
      const edge = el.getAttribute('data-edge') as Drag['edge']
      drag.current = { source: lane, clip: hit, edge, start: at(e.clientX), target: lane, preview: hit, moved: false }
    } else setScrub(at(e.clientX))
  }
  function move(e: PointerEvent<HTMLDivElement>) {
    if (!e.currentTarget.hasPointerCapture(e.pointerId)) return
    const d = drag.current
    if (!d) { setScrub(at(e.clientX)); return }
    const delta = at(e.clientX) - d.start
    if (!d.moved && Math.abs(delta) < 2 * scale && under(e.clientY) === d.source) return
    d.moved = true
    const snapAt = (n: number) => s.snap && !e.altKey ? snap(n, project.bpm, frame, 7 * scale) : n
    const c = { ...d.clip }
    if (d.edge) {
      const n = c.start + (d.edge === 'right' ? c.length : 0) + delta
      const offset = shift(d.source)
      trimClip(c, d.edge, snapAt(n + offset) - offset, s.assets.get(c.sourceID)!.length)
    } else {
      d.target = under(e.clientY) ?? d.source
      c.start = Math.max(0, snapAt(c.start + delta + shift(d.source)) - shift(d.target))
    }
    d.preview = c
    setPreview({ ...d })
  }
  function clearDrag() { drag.current = undefined; setPreview(undefined); setScrub(undefined) }
  function up(e: PointerEvent<HTMLDivElement>) {
    if (!e.currentTarget.hasPointerCapture(e.pointerId)) return
    const d = drag.current
    if (!d) s.seek(at(e.clientX))
    else if (d.moved) {
      s.edit(p => {
        const src = p.tracks.find(t => t.id === d.source.id)!, dest = p.tracks.find(t => t.id === d.target.id)!
        const c = src.clips.find(x => x.id === d.clip.id)!
        Object.assign(c, d.preview)
        moveClip(c, c.start, src, dest)
      })
      s.select(d.target.id, d.clip.id)
    }
    clearDrag()
  }
  function menu(e: React.MouseEvent, t: Track) {
    e.preventDefault()
    if (disabled) return
    const id = (e.target as Element).closest<HTMLElement>('[data-clip]')?.dataset.clip
    const hit = t.clips.find(c => c.id === id)
    const click = at(e.clientX)
    s.select(t.id, hit?.id)
    const options: Choice[] = hit ? [
      { icon: 'split', label: '在播放头处切断', disabled: !s.canSplit(t, hit), key: 'Ctrl B', action: () => s.clipAction('split', t, hit) },
      { icon: 'copy', label: '复制片段', key: 'Ctrl D', action: () => s.clipAction('duplicate', t, hit) },
      { icon: 'align', label: '对齐到 0:00 起点', action: () => s.clipAction('align', t, hit) }
    ] : [
      { icon: 'clock', label: '移动播放头到此处', action: () => s.seek(click) },
      { icon: 'import', label: '导入音频到此轨…', action: () => s.pickAudio(t.id) }
    ]
    if (t.clips.length > 1) options.push({ icon: 'merge', label: '合并该轨道全部片段', key: 'Ctrl J', action: () => s.merge(t) })
    if (hit) options.push({ icon: 'trash', label: '删除片段', danger: true, action: () => s.clipAction('delete', t, hit) })
    setContext({ x: e.clientX, y: e.clientY, options })
  }
  function draw(c: Clip, t: Track) {
    const x = (c.start + shift(t)) / scale
    const width = Math.max(1, c.length / scale)
    const left = Math.max(view.x, x), right = Math.min(x + width, view.x + view.width)
    const buffer = s.assets.get(c.sourceID)
    if (right <= left || !buffer) return null
    return <div className={'clip' + (clip?.id === c.id ? ' active' : '')} key={c.id} data-clip={c.id}
      style={{ left: x, width }}>
      <span style={{ left: left - x + 9 }}>{c.name}</span>
      <div className="wave" style={{ left: left - x }}>
        <Wave buffer={buffer} offset={c.offset + (left - x) * scale} scale={scale} width={right - left} dark={s.dark}/>
      </div>
      <b data-edge="left"/><b data-edge="right"/>
    </div>
  }
  return <div className={'timeline' + (drop ? ' dropping' : '')} onDragOver={e => {
    e.preventDefault(); if (!disabled) setDrop(true)
  }} onDragLeave={e => { if (!e.currentTarget.contains(e.relatedTarget as Node)) setDrop(false) }}
    onDrop={() => setDrop(false)}>
    <div className="timelineScroll" ref={scroll} onScroll={viewport} onPointerDown={down} onPointerMove={move}
      onPointerUp={up} onPointerCancel={clearDrag} onLostPointerCapture={clearDrag}>
      <div className="timelineInner" style={grid}>
        <div className="timelineTop">
          <div className="trackActions">
            <MenuButton title="新建轨道" tip="添加轨道" icon="add" disabled={disabled} options={[
              { icon: 'note', label: '添加伴奏轨', sub: '放置音乐伴奏或导入的片段', action: () => s.addTrack('backing') },
              { icon: 'mic', label: '添加人声轨', sub: '录唱主唱、和声或分句补录', action: () => s.addTrack('vocal') }
            ]}>添加轨道<Icon name="down" size={13}/></MenuButton>
            <Button tip="导入音频" icon="import" disabled={disabled} onClick={() => s.pickAudio()}>导入音频</Button>
          </div>
          <Ruler pps={pps} bpm={project.bpm} left={view.x} width={view.width}/>
        </div>
        {project.tracks.map(t => <div className={'trackRow ' + t.role} key={t.id}>
          <TrackHeader s={s} t={t}/>
          <div className={'lane' + (t === track ? ' focused' : '')} onContextMenu={e => menu(e, t)}
            onDrop={e => { e.preventDefault(); s.importAudio(Array.from(e.dataTransfer.files), t.id, at(e.clientX)) }}>
            {t.clips.map(c => c.id !== preview?.clip.id && draw(c, t))}
            {preview?.target === t && draw(preview.preview, t)}
            {s.recording && t.armed && !s.beat && <div className="take" style={{
              left: s.engine.recordingStart / scale, width: Math.max(1, (frame - s.engine.recordingStart) / scale)
            }}>录制中</div>}
          </div>
        </div>)}
        <div className="emptyLane" onDrop={e => {
          e.preventDefault(); s.importAudio(Array.from(e.dataTransfer.files), track.id, at(e.clientX))
        }}/>
      </div>
    </div>
    {position >= view.x && position <= view.x + view.width &&
      <div className="playhead" style={{ left: header + position - view.x,
        color: s.recording ? 'var(--record)' : 'var(--blue)' }}/>}
    {!!s.beat && <div className="countdown"><strong>{s.beat}</strong>预备拍</div>}
    {context && <Popover {...context} title={track.name} close={() => setContext(undefined)}/>}
  </div>
}
