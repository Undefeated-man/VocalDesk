import { useEffect, useState } from 'react'
import { clamp } from '../audio/TimelineModel'
import { useStudio, type Studio } from '../useStudio'
import { AmbientParticles } from './AmbientParticles'
import { Button, Icon, MenuButton, Rename, Sheet, timecode, Tooltip, type Choice } from './Controls'
import { CoverEditor } from './CoverEditor'
import { Effects } from './Effects'
import { ExportProgressCard } from './ExportProgressCard'
import { Lyrics, LyricsEditor } from './Lyrics'
import { Calibration, Settings, themes } from './Settings'
import { Timeline } from './Timeline'

const modifier = window.desk.mac ? '⌘' : 'Ctrl '
function Tempo({ s }: { s: Studio }) {
  const { bpm, countInBars, metronome } = s.project
  const [draft, set] = useState(String(bpm))
  useEffect(() => set(String(bpm)), [bpm])
  const commit = (n: number) => {
    const next = clamp(Math.round(n || bpm), 40, 240)
    if (next !== bpm) s.edit(p => { p.bpm = next })
    set(String(next))
  }
  return <div className="tempo">
    <input aria-label="每分钟 40 至 240 拍" inputMode="numeric" maxLength={3} disabled={s.disabled}
      value={draft} onChange={e => set(e.target.value.replace(/\D/g, ''))}
      onFocus={e => e.target.select()} onBlur={e => commit(Number(e.target.value))}
      onKeyDown={e => {
        if (e.key === 'Escape') { e.currentTarget.value = String(bpm); set(String(bpm)) }
        if (e.key === 'Escape' || e.key === 'Enter') e.currentTarget.blur()
      }}/>
    <span>BPM</span>
    <div className="stepper">{[1, -1].map(delta => <button key={delta} disabled={s.disabled}
      aria-label={delta > 0 ? '加速' : '减速'} onClick={() => commit(bpm + delta)}><Icon name="down" size={12}/></button>)}</div>
    <Button tip="节拍器" disabled={s.disabled} icon="tempo" aria-pressed={metronome} className={metronome ? 'primary' : ''}
      onClick={() => s.edit(p => { p.metronome = !p.metronome })}/>
    <MenuButton title="录音预备拍" tip="设置录音预备拍" disabled={s.disabled}
      options={([0, 1, 2] as const).map(n => ({
        icon: n ? 'clock' : 'bolt', label: n ? n + ' 小节预备拍' : '关闭',
        sub: ['点录制立即开始录音', '4 拍节拍提示后自动开录', '8 拍充裕准备后自动开录'][n],
        selected: countInBars === n, action: () => s.edit(p => { p.countInBars = n }, 'metadata')
      }))}>预备拍 {countInBars ? countInBars + ' 小节' : '关'} <Icon name="down" size={13}/></MenuButton>
  </div>
}
function Transport({ s }: { s: Studio }) {
  const { recording, mode, disabled, project, prefs } = s
  const playing = mode === 'play'
  const exports: Choice[] = [
    { icon: 'note', label: '导出融合混音', sub: '混合为单首 WAV', key: modifier + 'E', action: () => s.command('mix') },
    { icon: 'tracks', label: '导出全部分轨文件', sub: '每条分轨从 0:00 开始', key: 'Shift ' + modifier + 'E', action: () => s.command('stems') },
    { icon: 'video', label: '导出字幕封面视频', sub: '混音配上封面和分屏字幕', key: 'Alt ' + modifier + 'E', action: () => s.command('video') }
  ]
  return <header className="transport card">
    <div className="brand"><Icon name="wave" size={26}/><span>VocalDesk</span></div>
    <div className="playControls">
      <Button icon={playing ? 'pause' : 'play'} tip={playing ? '暂停' : '播放'} disabled={disabled}
        className={playing ? 'primary' : ''} onClick={() => s.toggle('play')}/>
      <Button icon="stop" tip="停止并返回起点" disabled={s.busy || (!mode && !s.frame)} onClick={() => s.stop()}/>
      <Button className="record" icon={recording ? 'stop' : 'record'}
        tip={recording ? '结束当前录音' : s.armed ? '一键录到「' + s.armed.name + '」' : '请先选择待录轨道'}
        disabled={s.busy || !s.armed} onClick={() => s.toggle('record')}>{recording ? '停止' : '录制'}</Button>
    </div>
    <time className={recording ? 'danger' : ''}>{timecode(s.frame)}</time>
    <i className="divider"/><Tempo s={s}/><i className="divider"/>
    <div className="tools">
      <Button icon="undo" tip="撤销" disabled={disabled || !s.canUndo} onClick={() => s.undo()}/>
      <Button icon="redo" tip="重做" disabled={disabled || !s.canRedo} onClick={() => s.undo(true)}/>
      <Button icon="split" tip="在播放头处切断" disabled={disabled || !s.canSplit()} onClick={() => s.clipAction('split')}/>
      <Button icon="merge" tip="合并这条轨道的全部片段" disabled={disabled || s.track.clips.length < 2} onClick={() => s.merge()}/>
    </div>
    <div className="actions">
      <Button icon="lyrics" tip="显示或隐藏三行歌词提词器" disabled={disabled} className={project.lyrics.isVisible ? 'primary' : ''}
        onClick={() => s.edit(p => { p.lyrics.isVisible = !p.lyrics.isVisible }, 'metadata')}>歌词</Button>
      <MenuButton icon="export" tip="导出混音、分轨或字幕封面视频" title="导出作品" disabled={disabled} options={exports}>
        导出<Icon name="down" size={13}/>
      </MenuButton>
      <i className="divider"/>
      <MenuButton title="外观主题" tip="切换系统 / 浅色 / 深色主题" icon={prefs.theme}
        options={(Object.keys(themes) as Theme[]).map((theme, i) => ({
          icon: theme, label: themes[theme], selected: prefs.theme === theme, action: () => s.preference({ theme }),
          sub: ['自动同步系统深浅色', '明亮通透的浅色工作室', '沉浸高对比的暗调录音棚'][i]
        }))}>
        <span>{themes[prefs.theme]}</span><Icon name="down" size={13}/>
      </MenuButton>
      <Button icon="settings" tip={'打开偏好设置（' + modifier + ',）'} disabled={disabled} onClick={() => s.command('settings')}/>
    </div>
  </header>
}

function ProjectBar({ s }: { s: Studio }) {
  const [rename, setRename] = useState(0)
  const options: Choice[] = [
    { icon: 'edit', label: '重命名工程', sub: '修改工程名与默认导出文件名', action: () => setRename(i => i + 1) },
    { icon: 'add', label: '新建工程', key: modifier + 'N', action: () => s.command('new') },
    { icon: 'folder', label: '打开工程…', key: modifier + 'O', action: () => s.command('open') },
    { icon: 'import', label: '保存工程', key: modifier + 'S', action: () => s.command('save') },
    { icon: 'copy', label: '另存为…', key: 'Shift ' + modifier + 'S', action: () => s.command('saveAs') },
    { icon: 'wave', label: '导入音频…', key: modifier + 'I', action: () => s.command('import') },
    { icon: 'lyrics', label: '导入 LRC / TXT 歌词…', action: () => s.setSheet('lyrics') },
    { icon: 'settings', label: '默认路径与偏好设置…', key: modifier + ',', action: () => s.command('settings') }
  ]
  return <div className="projectBar">
    <Rename label="点击直接重命名工程" request={rename} disabled={s.disabled} value={s.project.name}
      commit={name => s.edit(p => { p.name = name.replace(/[\\/:]/g, '-') }, 'metadata')}/>
    {s.dirty && <i aria-label="未保存" className="dirty"/>}
    <MenuButton tip="工程菜单（新建 / 打开 / 保存 / 另存为）" title="工程管理" options={options} disabled={s.disabled}>
      <Icon name="down" size={14}/></MenuButton>
    <Button className={'snap' + (s.snap ? ' primary' : '')} icon="snap" tip="吸附到节拍和播放头，按住 Alt 临时关闭"
      aria-pressed={s.snap} onClick={() => s.setSnap(!s.snap)}>吸附{s.snap ? '开' : '关'}</Button>
    <i className="divider"/>
    <Button icon="zoomOut" tip="缩小时间线" onClick={() => s.setZoom(Math.max(2, s.zoom - 0.5))}/>
    <input type="range" min="2" max="10" step="0.1" aria-label="缩放时间线" value={s.zoom} onChange={e => s.setZoom(e.target.valueAsNumber)}/>
    <Button icon="zoomIn" tip="放大时间线" onClick={() => s.setZoom(Math.min(10, s.zoom + 0.5))}/>
  </div>
}
function Status({ s }: { s: Studio }) {
  return <footer className="status">
    {s.message ? <><span role="status">{s.message}</span><Button icon="close" tip="隐藏提示" onClick={() => s.setMessage('')}/></> :
      <><Icon name="mic"/><span>{s.recording ? s.beat ? '预备拍' : '正在录制' : s.engine.micName || '默认麦克风'}</span>
        {s.armed && <><Icon name="right" size={14}/><b>{s.armed.name}</b></>}</>}
    <span>48 kHz</span><i className="divider"/>
    <button disabled={!s.armed || s.disabled} onClick={() => s.showCalibration(s.armed!.id)}>回环校准</button>
  </footer>
}
export function Workspace() {
  const s = useStudio()
  const { progress, exportProgress, sheet, fxTrack } = s
  useEffect(() => {
    const prevent = (event: DragEvent) => event.preventDefault()
    window.addEventListener('dragover', prevent)
    window.addEventListener('drop', prevent)
    return () => {
      window.removeEventListener('dragover', prevent)
      window.removeEventListener('drop', prevent)
    }
  }, [])
  return <main className={window.desk.mac ? 'mac' : ''}>
    {s.prefs.particles && <AmbientParticles dark={s.dark} paused={!!sheet || !!progress || !!exportProgress}/>}
    <Transport s={s}/>
    <div className="desk">
      <section className="card studio">
        <ProjectBar s={s}/>
        {s.project.lyrics.isVisible && <Lyrics s={s}/>}
        <Timeline s={s}/>
        <Status s={s}/>
      </section>
      {fxTrack && <Effects key={fxTrack.id} s={s} track={fxTrack}/>}
    </div>
    <input type="file" hidden multiple ref={s.audioInput} accept="audio/*,.aif,.aiff,.wav,.mp3,.m4a,.flac" onChange={e => {
      s.importAudio(Array.from(e.target.files ?? []))
      e.target.value = ''
    }}/>
    {sheet === 'lyrics' && <LyricsEditor s={s}/>}
    {sheet === 'settings' && <Settings s={s}/>}
    {sheet === 'video' && <CoverEditor s={s}/>}
    {sheet === 'calibration' && <Calibration s={s}/>}
    {exportProgress && <ExportProgressCard progress={exportProgress} dismiss={s.dismissExportProgress}/>}
    {progress && <Sheet label={progress.label} className="progress">
      <div className="line"><h3>{progress.label}</h3><b>{Math.round(progress.value * 100)}%</b></div>
      <progress max={1} value={progress.value}/>
    </Sheet>}
    <Tooltip delay={s.prefs.tooltip}/>
  </main>
}
