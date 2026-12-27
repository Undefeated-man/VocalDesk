import { useEffect, useRef, useState } from 'react'
import { AudioEngine, type Transport } from './audio/AudioEngine'
import {
  UndoStack, RATE, audible, clamp, createClip, createProject, createTrack, shift, end, splitAtPlayhead,
  duplicateClip, alignToZero, deleteClip, type Assets, type Project, type Track
} from './audio/TimelineModel'
import { bounce, encodeWav, exportStems, fusionMix, renderFrames, type Progress } from './audio/OfflineMixdown'
import { exportCover, videoFormat, type Cover, type RenderCover } from './audio/VideoCoverExporter'
import { openProject, saveProject } from './audio/ProjectFile'
import { preset, type Preset } from './audio/VocalFX'
import { decodeFile } from './audio/Import'

const defaults = {
  theme: 'system' as Theme, tooltip: 500, particles: true, snap: true, bpm: 120,
  clickVolume: 0.6, countInBars: 0, preset: 'dry' as Preset, deviceId: '', compensate: true, width: 352
}
export type Preferences = typeof defaults
function loadPreferences(): Preferences {
  try { return { ...defaults, ...JSON.parse(localStorage.getItem('preferences') ?? '{}') } }
  catch { return defaults }
}
function fresh(prefs: Preferences) {
  const p = createProject()
  p.bpm = prefs.bpm
  p.clickVolume = prefs.clickVolume
  p.countInBars = prefs.countInBars
  p.tracks[1].fx = preset(prefs.preset)
  return p
}

type EditType = 'timeline' | 'mix' | 'metadata'
type SheetName = 'lyrics' | 'video' | 'settings' | 'calibration' | undefined
export type ClipAction = 'split' | 'duplicate' | 'align' | 'delete'
export type ExportProgress = ExportDestination & { label: string; startedAt: number } & (
  | { phase: 'running'; fraction: number; detail: string }
  | { phase: 'completed'; fraction: 1; finishedAt: number; fileSizeBytes: number | null }
)

export function useStudio() {
  const [prefs, setPrefs] = useState(loadPreferences)
  const [dark, setDark] = useState(() => matchMedia('(prefers-color-scheme: dark)').matches)
  const [engine] = useState(() => new AudioEngine())
  const [assets] = useState<Assets>(() => new Map())
  const [project, setProject] = useState(() => fresh(prefs))
  const [initialStack] = useState(() => new UndoStack(project))
  const stack = useRef(initialStack)
  const saved = useRef(project)
  const [trackId, setTrack] = useState(project.tracks[0].id)
  const [clipId, setClip] = useState<string>()
  const [inspector, setInspector] = useState<string>()
  const [zoom, setZoom] = useState(6)
  const [snap, setSnap] = useState(prefs.snap)
  const [frame, setFrame] = useState(0)
  const [mode, setMode] = useState<Transport>()
  const [beat, setBeat] = useState(0)
  const lastMode = useRef<Transport>('play')
  const [sheet, setSheet] = useState<SheetName>()
  const [calibrationId, setCalibration] = useState('')
  const [message, setMessage] = useState('')
  const [busy, setBusy] = useState(false)
  const [progress, setProgress] = useState<{ label: string; value: number }>()
  const [exportProgress, setExportProgress] = useState<ExportProgress>()
  const lock = useRef(false)
  const gesture = useRef(false), changed = useRef(false)
  const refresh = useRef(0)
  const audioInput = useRef<HTMLInputElement>(null), target = useRef('')
  const track = project.tracks.find(t => t.id === trackId) ?? project.tracks[0]
  const clip = track.clips.find(c => c.id === clipId)
  const armed = project.tracks.find(t => t.armed)
  const fxTrack = project.tracks.find(t => t.id === inspector)
  const recording = mode === 'record'
  const disabled = busy || recording
  const dirty = saved.current !== project

  function preference(patch: Partial<Preferences>) { setPrefs(p => ({ ...p, ...patch })) }
  useEffect(() => { localStorage.setItem('preferences', JSON.stringify(prefs)) }, [prefs])
  useEffect(() => {
    void window.desk.setTheme(prefs.theme).then(setDark)
    return window.desk.onDark(setDark)
  }, [prefs.theme])
  useEffect(() => { document.documentElement.dataset.theme = dark ? 'dark' : 'light' }, [dark])
  useEffect(() => {
    const start = () => { gesture.current = true; changed.current = false }
    const stop = () => { gesture.current = false; changed.current = false }
    window.addEventListener('pointerdown', start, true)
    window.addEventListener('pointerup', stop)
    window.addEventListener('pointercancel', stop)
    window.addEventListener('blur', stop)
    return () => {
      window.removeEventListener('pointerdown', start, true)
      window.removeEventListener('pointerup', stop)
      window.removeEventListener('pointercancel', stop)
      window.removeEventListener('blur', stop)
    }
  }, [])
  useEffect(() => {
    const guard = (e: BeforeUnloadEvent) => {
      if (dirty || disabled) { e.preventDefault(); e.returnValue = true }
    }
    window.addEventListener('beforeunload', guard)
    return () => window.removeEventListener('beforeunload', guard)
  }, [dirty, disabled])

  function select(id: string, clip?: string) { setTrack(id); setClip(clip) }
  function collectAssets() {
    const used = new Set<string>()
    for (const p of stack.current.states) for (const t of p.tracks) for (const c of t.clips) used.add(c.sourceID)
    for (const id of assets.keys()) if (!used.has(id)) assets.delete(id)
  }
  function apply(next: Project, kind: EditType) {
    setProject(next)
    if (engine.mode !== 'play') return
    if (kind === 'mix') engine.mix(next)
    if (kind === 'timeline') {
      window.clearTimeout(refresh.current)
      refresh.current = window.setTimeout(() => engine.refresh(stack.current.current, assets), 48)
    }
  }
  function commit(fn: (draft: Project) => void, kind: EditType = 'timeline') {
    // Local media are immutable and shared across edits. Subtitle rows are editable.
    const { videoCover, ...rest } = stack.current.current
    const p: Project = structuredClone(rest)
    if (videoCover) p.videoCover = { ...videoCover, screens: videoCover.screens.map(line => ({ ...line })) }
    fn(p)
    stack.current.push(p, gesture.current && changed.current)
    changed.current = true
    apply(p, kind)
    if (!gesture.current) collectAssets()
  }
  function edit(fn: (p: Project) => void, kind?: EditType) {
    if (!disabled && !lock.current) commit(fn, kind)
  }
  function update(id: string, fn: (t: Track) => void, kind?: EditType) {
    edit(p => fn(p.tracks.find(t => t.id === id)!), kind)
  }
  function undo(redo = false) {
    if (disabled) return
    const p = redo ? stack.current.redo() : stack.current.undo()
    apply(p, 'timeline')
  }
  function addTrack(role: Track['role']) {
    const name = role === 'vocal' ? '人声' : '伴奏'
    let i = 1
    while (project.tracks.some(t => t.name === name + ' ' + i)) i++
    const t = createTrack(name + ' ' + i, role, role === 'vocal')
    if (t.armed) t.fx = preset(prefs.preset)
    edit(p => {
      if (t.armed) p.tracks.forEach(t => { t.armed = false })
      p.tracks.push(t)
    })
    select(t.id)
  }
  function removeTrack(id: string) {
    if (project.tracks.length <= 1) return
    edit(p => { p.tracks = p.tracks.filter(t => t.id !== id) })
    if (track.id === id) select(project.tracks.find(t => t.id !== id)!.id)
    if (inspector === id) setInspector(undefined)
  }
  function canSplit(t = track, c = clip) {
    return !!c && c.start < frame - shift(t) && frame - shift(t) < end(c)
  }
  function clipAction(action: ClipAction, t = track, c = clip) {
    if (!c || disabled || (action === 'split' && !canSplit(t, c))) return
    update(t.id, draft => {
      const item = draft.clips.find(x => x.id === c.id)!
      if (action === 'split') select(t.id, splitAtPlayhead(draft, frame, item.id)?.id)
      if (action === 'duplicate') select(t.id, duplicateClip(draft, item).id)
      if (action === 'align') alignToZero(draft, item)
      if (action === 'delete') { deleteClip(draft, item.id); select(t.id) }
    })
  }

  function report(error: unknown) {
    setMessage(error instanceof Error ? error.message : String(error))
  }
  async function task(fn: () => Promise<void>) {
    if (lock.current || exportProgress) return
    lock.current = true
    setBusy(true)
    setMessage('')
    try { await fn() }
    catch (e) { setExportProgress(undefined); report(e) }
    finally {
      lock.current = false
      setBusy(false)
      setProgress(undefined)
    }
  }
  function meter(label: string): Progress {
    return value => setProgress({ label, value })
  }
  function addAudio(t: Track, buffer: AudioBuffer, name: string, start: number) {
    const id = crypto.randomUUID()
    assets.set(id, buffer)
    const c = createClip(id, name, buffer.length, Math.max(0, start))
    t.clips.push(c)
    select(t.id, c.id)
    return c
  }
  async function halt(rewind = false) {
    window.clearTimeout(refresh.current)
    if (engine.mode) {
      const wasRecording = engine.mode === 'record'
      const { position, take, start } = await engine.stop().finally(() => {
        setMode(undefined)
        setBeat(0)
      })
      if (take && armed) commit(p => {
        const t = p.tracks.find(t => t.id === armed.id)!
        if (!t.clips.length && t.latencyMs === 0) t.latencyMs = engine.deviceOffsetMs
        addAudio(t, take, '录音 ' + (t.clips.length + 1), start)
      })
      if (wasRecording && !take) setMessage('已取消录音，未写入片段')
      setFrame(wasRecording ? start : rewind ? 0 : position)
    } else if (rewind) setFrame(0)
  }
  function stop(rewind = true) { void task(() => halt(rewind)) }
  function toggle(want: Transport = armed ? lastMode.current : 'play') {
    void task(async () => {
      if (engine.mode) {
        const was = engine.mode
        await halt()
        if (was === want || was === 'record') return
      }
      if (want === 'record' && !armed) throw new Error('请先点轨道的 R，选中待录轨道')
      const length = renderFrames(audible(project.tracks))
      if (want === 'play' && !length && !project.metronome) throw new Error('请先导入音频，或点「录制」开始录音')
      const at = want === 'play' && length && frame >= length ? 0 : frame
      await engine.start(project, assets, at, want === 'record' ? prefs : undefined, () => {
        void task(async () => { await halt(); setMessage('麦克风已断开，录音已停止') })
      })
      lastMode.current = want
      if (want === 'record' && armed) select(armed.id)
      setMode(want)
      setFrame(at)
    })
  }
  function seek(value: number) {
    if (disabled || lock.current) return
    const at = Math.max(0, Math.round(value))
    setFrame(at)
    if (engine.mode === 'play') void task(async () => {
      await engine.stop()
      setMode(undefined)
      await engine.start(project, assets, at)
      setMode('play')
    })
  }
  useEffect(() => {
    if (!mode) return
    const length = renderFrames(audible(project.tracks))
    const tick = window.setInterval(() => {
      if (!engine.mode || lock.current) return
      setFrame(engine.position)
      setBeat(recording && project.countInBars ? clamp(Math.ceil(-engine.elapsed * project.bpm / (60 * RATE)),
        0, project.countInBars * 4) : 0)
      if (!recording && length && engine.position >= length) stop()
    }, 33)
    return () => clearInterval(tick)
  }, [mode, project])

  function pickAudio(id = track.id) {
    if (disabled) return
    target.current = id
    audioInput.current?.click()
  }
  function importAudio(files: File[], id = target.current || track.id, at = frame) {
    if (!files.length || disabled) return
    void task(async () => {
      if (engine.mode) await halt()
      const decoded: [File, AudioBuffer][] = []
      for (const file of files) {
        meter('导入音频')(decoded.length / files.length)
        decoded.push([file, await decodeFile(engine.context, file)])
      }
      commit(p => {
        const t = p.tracks.find(t => t.id === id)!
        let cursor = Math.max(0, at - shift(t))
        for (const [file, buffer] of decoded) {
          cursor = end(addAudio(t, buffer, file.name, cursor))
        }
      })
    })
  }
  function merge(t = track) {
    if (disabled || t.clips.length < 2) return
    void task(async () => {
      if (engine.mode) await halt()
      const { origin, buffer } = await bounce(t, assets, meter('合并轨道片段'))
      commit(p => {
        const draft = p.tracks.find(x => x.id === t.id)!
        draft.clips = []
        addAudio(draft, buffer, t.name + ' · 合并', origin)
      })
    })
  }
  function reset(p: Project, audio: Assets = new Map()) {
    assets.clear()
    audio.forEach((value, key) => assets.set(key, value))
    stack.current = new UndoStack(p)
    saved.current = p
    setProject(p)
    select(p.tracks[0].id)
    setInspector(undefined)
    setSnap(prefs.snap)
    setFrame(0)
    setZoom(6)
    lastMode.current = 'play'
  }
  function showCalibration(id: string) {
    setCalibration(id)
    if (mode === 'play') stop(false)
    setSheet('calibration')
  }
  function deliver(format: 'mix' | 'stems' | 'video', cover?: RenderCover & { edits?: Cover }, previewMix?: Promise<AudioBuffer>) {
    if (disabled) return
    void task(async () => {
      if (engine.mode) await halt()
      const video = format === 'video' ? videoFormat() : undefined
      if (format === 'video' && (!cover || !video)) throw new Error('无法导出字幕封面视频')
      const type = video?.extension ?? (format === 'mix' ? 'wav' : 'stems')
      const destination = await window.desk.beginExport(type, project.name)
      if (!destination) return
      const label = { mix: '导出融合混音', stems: '导出全部分轨文件', video: '导出字幕封面视频' }[format]
      const session = { ...destination, label, startedAt: Date.now() }
      const initialStage = format === 'stems' ? '正在准备轨道' : '正在渲染混音'
      setExportProgress({ ...session, phase: 'running', fraction: 0, detail: initialStage })
      const update: Progress = (fraction, detail = initialStage) => {
        setExportProgress(current => current?.phase === 'running' && current.startedAt === session.startedAt &&
          fraction >= current.fraction && fraction < 1 ? { ...current, fraction, detail } : current)
      }
      // Single-file exporters finish rendering before the final disk write. Stems report each write themselves.
      const render: Progress = (fraction, stage) => update(fraction * 0.98, stage)
      let success = false
      let fileSizeBytes: number | null
      try {
        if (format === 'stems') {
          await exportStems(project, assets, update, (name, data) => window.desk.writeOutput(data, name))
        } else {
          const data = cover && video
            ? await exportCover(project, assets, cover, video.mimeType, render, previewMix)
            : encodeWav(await fusionMix(project, assets, render))
          update(0.98, '正在写入 ' + type.toUpperCase())
          await window.desk.writeOutput(data)
        }
        success = true
      } finally { fileSizeBytes = await window.desk.endExport(success) }
      if (cover?.edits) commit(p => { p.videoCover = cover.edits }, 'metadata')
      setSheet(undefined)
      setExportProgress({ ...session, phase: 'completed', fraction: 1, finishedAt: Date.now(), fileSizeBytes })
      setMessage('已导出 ' + destination.fileName)
    })
  }
  function dismissExportProgress() {
    if (exportProgress?.phase !== 'completed') return
    setExportProgress(undefined)
    void window.desk.dismissExport().catch(report)
  }
  function command(cmd: Command) {
    if (disabled || sheet || exportProgress) return
    if (cmd === 'settings') { setSheet('settings'); return }
    if (cmd === 'import') { pickAudio(); return }
    if (cmd === 'mix' || cmd === 'stems' || cmd === 'video') {
      if (!renderFrames(audible(project.tracks))) { setMessage('请先导入或录制可听的音频'); return }
      if (cmd !== 'video') { deliver(cmd); return }
      if (engine.mode) void task(async () => { await halt(); setSheet('video') })
      else setSheet('video')
      return
    }
    void task(async () => {
      if (engine.mode) await halt()
      if (cmd === 'new' || cmd === 'open') {
        if (dirty && !window.confirm('当前工程尚未保存，放弃修改并继续？')) return
        if (cmd === 'new') {
          await window.desk.newProject()
          reset(fresh(prefs))
        } else {
          const data = await openProject(engine.context, meter('打开工程'))
          if (data) reset(data.project, data.assets)
        }
      } else if (await saveProject(project, assets, cmd === 'saveAs', meter('保存工程'))) {
        saved.current = project
        setMessage('工程已保存')
      }
    })
  }
  useEffect(() => window.desk.onCommand(command))
  useEffect(() => {
    function key(e: KeyboardEvent) {
      if (sheet || busy || exportProgress || e.isComposing || document.querySelector('.popover') ||
          (e.target instanceof Element && e.target.closest('input:not([type=range]),textarea,[contenteditable]'))) return
      if (e.code === 'Space') {
        e.preventDefault()
        if (!e.repeat) toggle()
      }
      if (disabled) return
      if (e.key === 'Delete' || e.key === 'Backspace') clipAction('delete')
      if (!e.ctrlKey && !e.metaKey) return
      switch (e.key.toLowerCase()) {
        case 'z': undo(e.shiftKey); break
        case 'y': undo(true); break
        case 'b': clipAction('split'); break
        case 'j': merge(); break
        case 'd': clipAction('duplicate'); break
        default: return
      }
      e.preventDefault()
    }
    window.addEventListener('keydown', key)
    return () => window.removeEventListener('keydown', key)
  })
  return {
    project, engine, assets, prefs, preference, dark, edit, update, track, clip, select, addTrack, removeTrack,
    armed, fxTrack, setInspector, snap, setSnap, zoom, setZoom, frame, mode, recording, beat, disabled, busy, dirty,
    sheet, setSheet, message, setMessage, progress, pickAudio, importAudio, audioInput, showCalibration, calibrationId,
    canUndo: stack.current.canUndo, canRedo: stack.current.canRedo, undo, canSplit, clipAction, toggle, stop,
    seek, merge, command, deliver, exportProgress, dismissExportProgress
  }
}
export type Studio = ReturnType<typeof useStudio>
