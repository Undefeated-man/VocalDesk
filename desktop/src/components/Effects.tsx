import { useMemo, useState } from 'react'
import { BiquadResponse, preset, presetNames, type Band, type Filter, type Preset, type VocalFX } from '../audio/VocalFX'
import { clamp, type Track } from '../audio/TimelineModel'
import type { Studio } from '../useStudio'
import { Button, Range, Segments } from './Controls'

const filterNames = { highpass: '高通', lowshelf: '低架', peaking: '峰值', highshelf: '高架' }
const types = Object.keys(filterNames) as Filter[]
const xAt = (frequency: number) => 300 * Math.log10(frequency / 20) / 3
const yAt = (db: number) => 70 - db * 5
const hzAt = (x: number) => Math.round(20 * 1000 ** (x / 300))
function Equalizer({ bands, change, disabled }: { bands: Band[]; change: (i: number, patch: Partial<Band>) => void; disabled: boolean }) {
  const [index, setIndex] = useState(1)
  const [dragging, setDragging] = useState<number>()
  const b = bands[index]
  const path = useMemo(() => {
    const response = new BiquadResponse(bands)
    return Array.from({ length: 301 }, (_, x) =>
      (x ? 'L' : 'M') + x + ' ' + yAt(clamp(response.magnitudeDb(hzAt(x)), -20, 20)).toFixed(2)).join(' ')
  }, [bands])
  return <section>
    <div className="line"><h3>可视化参数 EQ</h3><span>{b.frequency} Hz · {b.gainDb.toFixed(1)} dB</span></div>
    <svg viewBox="0 0 300 145" className="eq" aria-label="四段均衡器响应曲线" onPointerMove={e => {
      if (dragging === undefined || !e.currentTarget.hasPointerCapture(e.pointerId)) return
      const pt = new DOMPoint(e.clientX, e.clientY).matrixTransform(e.currentTarget.getScreenCTM()!.inverse())
      change(dragging, { frequency: hzAt(clamp(pt.x, 0, 300)), enabled: true,
        gainDb: bands[dragging].type === 'highpass' ? 0 : clamp(Math.round((70 - pt.y) * 2) / 10, -12, 12) })
    }} onLostPointerCapture={() => setDragging(undefined)}>
      {[20, 100, 500, 2000, 10000].map(hz => <g key={hz}>
        <path d={'M' + xAt(hz) + ' 0v130'}/><text x={xAt(hz) + 2} y="142">{hz >= 1000 ? hz / 1000 + 'k' : hz}</text>
      </g>)}
      {[-12, -6, 0, 6, 12].map(db => <path key={db} d={'M0 ' + yAt(db) + 'h300'}/>)}
      <path className="response" d={path}/>
      {bands.map((item, i) => <g key={i} transform={'translate(' + xAt(item.frequency) + ',' + yAt(item.gainDb) + ')'}
        className={'dot' + (item.enabled ? ' enabled' : '') + (i === index ? ' current' : '')}
        onPointerDown={e => {
          if (disabled) return
          setIndex(i)
          setDragging(i)
          e.currentTarget.ownerSVGElement!.setPointerCapture(e.pointerId)
        }}>
        <circle r="9"/><text textAnchor="middle" y="4">{i + 1}</text>
      </g>)}
    </svg>
    <div className="line">
      <Segments label="频段" active={String(index + 1)} options={['1', '2', '3', '4']} onChange={v => setIndex(Number(v) - 1)}/>
      <label>启用 <input type="checkbox" checked={b.enabled} onChange={() => change(index, { enabled: !b.enabled })}/></label>
    </div>
    <Segments label="滤波方式" options={Object.values(filterNames)} active={filterNames[b.type]}
      onChange={v => change(index, { type: types.find(t => filterNames[t] === v), gainDb: v === '高通' ? 0 : b.gainDb, enabled: true })}/>
    <Range label="频率" value={xAt(b.frequency)} min={0} max={300} step={0.1} readout={b.frequency + ' Hz'}
      onChange={x => change(index, { frequency: hzAt(x), enabled: true })}/>
    <Range label="增益" disabled={b.type === 'highpass'} value={b.gainDb} min={-12} max={12} step={0.1}
      readout={b.gainDb.toFixed(1) + ' dB'} onChange={gainDb => change(index, { gainDb, enabled: true })}/>
    <Range label="Q 值" value={b.q} min={0.3} max={8} step={0.01} readout={b.q.toFixed(2)}
      onChange={q => change(index, { q, enabled: true })}/>
  </section>
}

export function Effects({ s, track }: { s: Studio; track: Track }) {
  const fx = track.fx
  const change = (fn: (v: VocalFX) => void) => s.update(track.id, t => { fn(t.fx); t.fx.modified = true })
  const choose = (id: Preset) => s.update(track.id, t => { t.fx = preset(id) })
  const { compressor: c, gate, reverb: r } = fx
  const toggle = (key: 'compressor' | 'gate' | 'reverb', label: string) => <label className="line">
    <h3>{label}</h3><input type="checkbox" checked={fx[key].enabled} onChange={() => change(f => {
      f[key].enabled = !f[key].enabled
    })}/>
  </label>
  return <aside className="card effects" style={{ width: s.prefs.width }}>
    <div className="resize" role="separator" onPointerDown={e => e.currentTarget.setPointerCapture(e.pointerId)}
      onPointerMove={e => {
        if (e.currentTarget.hasPointerCapture(e.pointerId)) s.preference({ width: clamp(innerWidth - 15 - e.clientX, 320, 410) })
      }}/>
    <header><h3>轨道效果</h3><span>{track.name}</span>
      <Button tip="收起效果面板" icon="close" onClick={() => s.setInspector(undefined)}/>
    </header>
    <fieldset disabled={s.disabled} className="effectBody">
      <section>
        <div className="line"><h3>一键模式预设</h3>{fx.modified && <span>已修改</span>}
          <button disabled={!fx.modified} onClick={() => choose(fx.preset)}>还原</button></div>
        <div className="presets">{(Object.keys(presetNames) as Preset[]).map(id =>
          <button key={id} onClick={() => choose(id)} className={fx.preset === id ? fx.modified ? 'modified' : 'primary' : ''}>
            {presetNames[id]}
          </button>)}</div>
      </section>
      <section>
        {toggle('reverb', '混响与空间感')}
        <fieldset disabled={!r.enabled}>
          {(['wet', 'space', 'preDelayMs', 'brightness'] as const).map((key, i) =>
            <Range key={key} label={['干湿比', '空间感', '预延迟', '明亮度'][i]} min={0} max={i === 2 ? 80 : 100}
              value={r[key]} readout={r[key] + (i === 2 ? ' ms' : '%')} onChange={n => change(f => { f.reverb[key] = n })}/>)}
        </fieldset>
      </section>
      <Equalizer bands={fx.bands} disabled={s.disabled} change={(i, patch) => change(f => Object.assign(f.bands[i], patch))}/>
      <section>
        {toggle('compressor', '压缩器')}
        <fieldset disabled={!c.enabled}>
          <Range label="阈值" min={-40} max={0} value={c.threshold} readout={c.threshold + ' dB'} onChange={v => change(f => { f.compressor.threshold = v })}/>
          <Range label="压缩比" min={1} max={20} step={0.1} value={c.ratio} readout={c.ratio.toFixed(1) + ' ∶ 1'} onChange={v => change(f => { f.compressor.ratio = v })}/>
          <Range label="启动" min={1} max={200} value={c.attack * 1000} readout={Math.round(c.attack * 1000) + ' ms'} onChange={v => change(f => { f.compressor.attack = v / 1000 })}/>
          <Range label="释放" min={10} max={1000} value={c.release * 1000} readout={Math.round(c.release * 1000) + ' ms'} onChange={v => change(f => { f.compressor.release = v / 1000 })}/>
          <Range label="补偿增益" min={-6} max={18} step={0.5} value={c.makeup} readout={c.makeup + ' dB'} onChange={v => change(f => { f.compressor.makeup = v })}/>
        </fieldset>
      </section>
      <section>
        {toggle('gate', '噪声门')}
        <fieldset disabled={!gate.enabled}>
          <Range label="阈值" min={-70} max={0} value={gate.threshold} readout={gate.threshold + ' dB'} onChange={v => change(f => { f.gate.threshold = v })}/>
          <Range label="启动" min={0.1} max={100} step={0.1} value={gate.attackMs} readout={gate.attackMs + ' ms'} onChange={v => change(f => { f.gate.attackMs = v })}/>
          <Range label="释放" min={5} max={2000} value={gate.releaseMs} readout={gate.releaseMs + ' ms'} onChange={v => change(f => { f.gate.releaseMs = v })}/>
          <Range label="衰减" min={0} max={90} value={gate.reduction} readout={gate.reduction + ' dB'} onChange={v => change(f => { f.gate.reduction = v })}/>
        </fieldset>
      </section>
    </fieldset>
  </aside>
}
