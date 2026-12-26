import { useEffect, useState } from 'react'
import { presetNames, type Preset } from '../audio/VocalFX'
import { calibrate } from '../audio/Calibration'
import type { Studio } from '../useStudio'
import { Button, Icon, Range, Segments, Sheet } from './Controls'

export const themes = { system: '系统', light: '浅色', dark: '深色' }
const sections = ['通用与存储', '录音与调音', '外观与交互']
const delay = [300, 500, 1000, 0]
const delays = ['0.3 秒', '0.5 秒', '1.0 秒', '关闭']
export function Settings({ s }: { s: Studio }) {
  const { prefs: p, preference: set } = s
  const [tab, setTab] = useState(0)
  const [dirs, setDirs] = useState({ project: '', export: '' })
  const [devices, setDevices] = useState<MediaDeviceInfo[]>([])
  const [search, setSearch] = useState('')
  const [error, setError] = useState('')
  const close = () => s.setSheet(undefined)
  useEffect(() => {
    void window.desk.directories().then(setDirs)
    const refresh = () => navigator.mediaDevices.enumerateDevices().then(list =>
      setDevices(list.filter(d => d.kind === 'audioinput' && d.deviceId && d.deviceId !== 'default')))
    void refresh()
    navigator.mediaDevices.addEventListener('devicechange', refresh)
    return () => navigator.mediaDevices.removeEventListener('devicechange', refresh)
  }, [])
  async function directory(kind: Folder, reset = false) {
    try {
      const path = await window.desk.chooseDirectory(kind, reset)
      setDirs(old => ({ ...old, [kind]: path }))
    } catch (e) { setError(String(e)) }
  }
  return <Sheet className="settings" label="偏好设置" close={close}>
    <nav><h3>偏好设置</h3>{sections.map((label, i) =>
      <button key={label} onClick={() => setTab(i)} className={i === tab ? 'primary' : ''}>
        <Icon name={(['folder', 'mic', 'light'] as const)[i]}/>{label}
      </button>)}</nav>
    <div className="settingsBody">
      <div className="line"><h2>{sections[tab]}</h2><Button icon="close" tip="关闭设置" onClick={close}/></div>
      {tab === 0 && <>
        <h3>默认路径</h3>
        {(['project', 'export'] as const).map(kind => <section key={kind}>
          <div className="line"><b>{kind === 'project' ? '工程保存位置' : '成品导出位置'}</b>
            <button onClick={() => void directory(kind)}>选择目录…</button>
            <button onClick={() => void directory(kind, true)} disabled={!dirs[kind]}>还原</button>
          </div>
          <small>{dirs[kind] || '使用系统文件面板默认位置'}</small>
        </section>)}
        <h3>音频与工程</h3>
        <section><div className="line">混音与分轨<span>WAV · 48 kHz · 16 位立体声</span></div>
          <small>录音和导入素材保存在内存中。保存工程时，原始采样会随工程一起写入文件。</small>
        </section>
        {error && <span className="danger">{error}</span>}
      </>}
      {tab === 1 && <>
        <h3>新建工程</h3>
        <section>
          <Range label="默认速度" min={40} max={240} value={p.bpm} readout={p.bpm + ' BPM'} onChange={bpm => set({ bpm })}/>
          <Range label="节拍器音量" min={0} max={100} value={p.clickVolume * 100}
            readout={Math.round(p.clickVolume * 100) + '%'} onChange={v => set({ clickVolume: v / 100 })}/>
          <div className="line">预备拍<Segments label="默认预备拍" options={['关闭', '1 小节', '2 小节']}
            active={p.countInBars ? p.countInBars + ' 小节' : '关闭'} onChange={v => set({ countInBars: parseInt(v) || 0 })}/></div>
          <div>默认人声预设</div>
          <Segments label="默认人声预设" active={presetNames[p.preset]} options={Object.values(presetNames)}
            onChange={v => set({ preset: (Object.keys(presetNames) as Preset[]).find(k => presetNames[k] === v) })}/>
        </section>
        <h3>麦克风</h3>
        <label className="line">自动补偿设备延迟<input type="checkbox" checked={p.compensate}
          onChange={e => set({ compensate: e.target.checked })}/></label>
        <input type="search" placeholder="搜索录音设备" value={search} onChange={e => setSearch(e.target.value)}/>
        <div className="devices">
          <button className={!p.deviceId ? 'primary' : ''} onClick={() => set({ deviceId: '' })}>系统默认麦克风</button>
          {devices.filter(d => d.label.toLowerCase().includes(search.toLowerCase())).map(d =>
            <button key={d.deviceId} className={p.deviceId === d.deviceId ? 'primary' : ''}
              onClick={() => set({ deviceId: d.deviceId })}>{d.label}</button>)}
        </div>
        {!devices.length && <small>首次允许麦克风权限后可选择具体设备。</small>}
      </>}
      {tab === 2 && <>
        <h3>工作室外观</h3>
        <section>
          <div className="line">外观主题<Segments label="外观主题" active={themes[p.theme]} options={Object.values(themes)}
            onChange={v => set({ theme: (Object.keys(themes) as Theme[]).find(k => themes[k] === v) })}/></div>
          <label className="line">3D 光粒子背景动效<input type="checkbox" checked={p.particles}
            onChange={e => set({ particles: e.target.checked })}/></label>
        </section>
        <h3>时间线与提示</h3>
        <section>
          <label className="line">新工程默认开启吸附<input type="checkbox" checked={p.snap}
            onChange={e => set({ snap: e.target.checked })}/></label>
          <div className="line">悬停提示延迟<Segments label="悬停提示延迟" active={delays[delay.indexOf(p.tooltip)]}
            options={delays} onChange={v => set({ tooltip: delay[delays.indexOf(v)] })}/></div>
        </section>
      </>}
    </div>
  </Sheet>
}

export function Calibration({ s }: { s: Studio }) {
  const [running, setRunning] = useState(false)
  const [offset, setOffset] = useState<number>()
  const [error, setError] = useState('')
  const close = () => s.setSheet(undefined)
  async function measure() {
    setRunning(true)
    setOffset(undefined)
    setError('')
    try { setOffset(await calibrate(s.prefs)) }
    catch (e) { setError(String(e)) }
    finally { setRunning(false) }
  }
  return <Sheet label="回环校准" className="calibration" close={running ? undefined : close}>
    <h2>回环校准</h2>
    <p>将音频接口的输出接回输入，关闭直接监听并调低音量。开始后会播放两次短音，录音仅用于测量延迟。</p>
    <div className="line">应用到<span>{s.project.tracks.find(x => x.id === s.calibrationId)?.name}</span></div>
    {running && <p>正在测量往返延迟…</p>}
    {error && <p className="danger">{error}</p>}
    {offset !== undefined && <div className="line">延迟微调<span>{offset.toFixed(2)} ms</span></div>}
    <footer><button disabled={running} onClick={close}>取消</button>
      <button className={offset === undefined ? 'primary' : ''} disabled={running || s.busy} onClick={() => void measure()}>
        {offset === undefined ? '开始测量' : '重新测量'}</button>
      {offset !== undefined && <button className="primary" onClick={() => {
        s.update(s.calibrationId, t => { t.latencyMs = offset })
        close()
      }}>应用</button>}</footer>
  </Sheet>
}
