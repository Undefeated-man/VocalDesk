import { useEffect, useLayoutEffect, useMemo, useRef, useState } from 'react'
import { lyricTimeline, parseLyrics, screenAt } from '../audio/LyricsModel'
import { RATE, clamp } from '../audio/TimelineModel'
import type { Studio } from '../useStudio'
import { Button, Range, Sheet } from './Controls'

function CurrentLine({ text, steps }: { text: string; steps: number }) {
  const span = useRef<HTMLSpanElement>(null)
  useLayoutEffect(() => {
    const el = span.current!
    const size = () => {
      const overflow = Math.max(0, el.scrollWidth - el.parentElement!.clientWidth)
      const dx = Math.min(overflow, steps * 5 * el.scrollWidth / Math.max(1, Array.from(text).length))
      el.style.transform = 'translateX(-' + dx + 'px)'
    }
    size()
    const observer = new ResizeObserver(size)
    observer.observe(el.parentElement!)
    return () => observer.disconnect()
  }, [text, steps])
  return <div className="currentLine"><span ref={span}>{text}</span></div>
}

export function Lyrics({ s }: { s: Studio }) {
  const doc = s.project.lyrics
  const { screens, timed } = useMemo(() => lyricTimeline(doc),
    [doc.rawText, doc.secondsPerLine, doc.timeOffsetSec, doc.syncWithTimestamps])
  const [manual, setManual] = useState<{ index: number; at: number; automatic: number }>()
  const now = s.frame / RATE
  const auto = Math.max(0, screenAt(screens, now + 0.02))
  const held = manual && (!doc.autoScrollEnabled || !timed || auto === manual.automatic)
  const anchor = held ? screens[manual.index]?.startSec ?? 0 : 0
  const clock = held ? now - manual.at + anchor : now
  const index = held && (!doc.autoScrollEnabled || timed) ? manual.index :
    doc.autoScrollEnabled ? Math.max(0, screenAt(screens, clock + 0.02)) : 0
  const current = screens[index]
  function turn(delta: number) {
    setManual({ index: clamp(index + delta, 0, screens.length - 1), at: now, automatic: auto })
  }
  useEffect(() => { setManual(undefined) }, [doc.rawText, doc.syncWithTimestamps])
  useEffect(() => {
    if (manual && doc.autoScrollEnabled && ((timed && manual.automatic !== auto) || now < manual.at)) setManual(undefined)
  }, [now, auto])
  useEffect(() => {
    function key(e: KeyboardEvent) {
      if (s.sheet || !screens.length || e.ctrlKey || e.metaKey || e.altKey || document.querySelector('.popover') ||
        (e.target instanceof Element && e.target.closest('input:not([type=range]), textarea'))) return
      if (e.key === 'ArrowLeft' || e.key === 'ArrowRight') {
        e.preventDefault()
        turn(e.key === 'ArrowLeft' ? -1 : 1)
      }
    }
    window.addEventListener('keydown', key)
    return () => window.removeEventListener('keydown', key)
  })
  const steps = current && s.mode && !s.beat
    ? Math.max(0, Math.floor((clock - current.startSec) / Math.max(0.1, current.durationSec * 5 / Array.from(current.text).length))) : 0
  return <div className="prompter">
    <div className="words"><div>
      <div>{screens[index - 1]?.text || '\u00a0'}</div>
      <CurrentLine key={index} text={current?.text ?? '暂无歌词，点击「编辑 / 导入」粘贴歌词或导入 LRC'} steps={steps}/>
      <div>{current ? screens[index + 1]?.text ?? '歌词结束' : '按字数自动估速，也可按 ← / → 手动翻页'}</div>
    </div></div>
    <div className="lyricTools">
      {current && <span>{index + 1} / {screens.length}</span>}
      <Button tip="上一句歌词（←）" icon="left" disabled={index === 0} onClick={() => turn(-1)}/>
      <Button tip="下一句歌词（→）" icon="right" disabled={index >= screens.length - 1} onClick={() => turn(1)}/>
      <i className="divider"/>
      <span>{timed ? 'LRC 同步' : '基准 ' + doc.secondsPerLine.toFixed(1) + 's'}</span>
      <Button tip="切换自动滚词与手动翻页" disabled={s.disabled} className={doc.autoScrollEnabled ? 'primary' : ''}
        onClick={() => {
          if (doc.autoScrollEnabled) turn(0)
          else setManual(undefined)
          s.edit(p => { p.lyrics.autoScrollEnabled = !doc.autoScrollEnabled }, 'metadata')
        }}>{doc.autoScrollEnabled ? '自动滚' : '手动翻'}</Button>
      <Button icon="edit" tip="编辑或导入歌词" disabled={s.disabled} onClick={() => s.setSheet('lyrics')}>编辑 / 导入</Button>
      <Button icon="close" tip="隐藏歌词提词器" disabled={s.disabled}
        onClick={() => s.edit(p => { p.lyrics.isVisible = false }, 'metadata')}/>
    </div>
  </div>
}

export function LyricsEditor({ s }: { s: Studio }) {
  const [draft, set] = useState(s.project.lyrics)
  const input = useRef<HTMLInputElement>(null)
  const parsed = useMemo(() => parseLyrics(draft.rawText), [draft.rawText])
  const close = () => s.setSheet(undefined)
  const text = (rawText: string) => {
    const offset = parseLyrics(rawText).offsetSec
    set({ ...draft, rawText, timeOffsetSec: offset == null ? draft.timeOffsetSec : clamp(offset, -10, 10) })
  }
  return <Sheet label="歌词提词器" className="lyricsEditor" close={close}>
    <div className="line"><h2>歌词提词器</h2>
      <Button tip="导入 LRC / TXT" icon="import" onClick={() => input.current?.click()}>导入 LRC / TXT</Button></div>
    <input ref={input} hidden type="file" accept=".lrc,.txt" onChange={async e => {
      const file = e.target.files?.[0]
      e.target.value = ''
      if (file) {
        const bytes = await file.arrayBuffer()
        try { text(new TextDecoder('utf-8', { fatal: true }).decode(bytes)) }
        catch { text(new TextDecoder('gb18030').decode(bytes)) }
      }
    }}/>
    <textarea value={draft.rawText} autoFocus onChange={e => text(e.target.value)}
      placeholder={'在此粘贴或输入歌词，每行一句…\n支持 QQ 音乐 [00:12.34] 时间戳格式'}/>
    <div className="line"><span>已识别 {parsed.lines.length} 行 · {parsed.timed ? '含 LRC 时间戳' : '按字数智能估速'}</span>
      <button onClick={() => text('')}>清空</button></div>
    {parsed.timed && <label className="line">跟随 LRC 时间戳
      <input type="checkbox" checked={draft.syncWithTimestamps} onChange={e => set({ ...draft, syncWithTimestamps: e.target.checked })}/></label>}
    {parsed.timed && draft.syncWithTimestamps ?
      <Range label="时间偏移" min={-10} max={10} step={0.05} value={draft.timeOffsetSec}
        readout={draft.timeOffsetSec.toFixed(2) + ' s'} onChange={timeOffsetSec => set({ ...draft, timeOffsetSec })}/> :
      <Range label="每 10 字基准时长" min={1} max={15} step={0.1} value={draft.secondsPerLine}
        readout={draft.secondsPerLine.toFixed(1) + ' s'} onChange={secondsPerLine => set({ ...draft, secondsPerLine })}/>}
    <footer><button onClick={close}>取消</button>
      <button className="primary" onClick={() => {
        s.edit(p => { p.lyrics = { ...draft, isVisible: true } }, 'metadata')
        close()
      }}>应用歌词</button></footer>
  </Sheet>
}
