import { useEffect, useLayoutEffect, useRef, useState } from 'react'
import type { ExportProgress } from '../useStudio'
import { Icon, Sheet } from './Controls'

function duration(seconds: number) {
  const pad = (n: number) => String(Math.floor(n)).padStart(2, '0')
  return pad(seconds / 60) + ':' + pad(seconds % 60)
}

function fileSize(bytes: number) {
  const units = ['B', 'KB', 'MB', 'GB', 'TB']
  let i = 0
  while (bytes >= 1000 && i < units.length - 1) { bytes /= 1000; i++ }
  return Number(bytes.toFixed(1)) + ' ' + units[i]
}

function Timing({ progress }: { progress: ExportProgress }) {
  const [now, setNow] = useState(Date.now)
  useEffect(() => {
    if (progress.phase !== 'running') return
    const timer = window.setInterval(() => setNow(Date.now()), 1000)
    return () => clearInterval(timer)
  }, [progress.phase])
  const done = progress.phase === 'completed'
  const elapsed = Math.max(0, (done ? progress.finishedAt : now) - progress.startedAt) / 1000
  const fraction = progress.fraction
  return <div className="exportTiming">
    {done ? '用时' : '已用'}<b>{duration(elapsed)}</b>
    {done && progress.fileSizeBytes != null && <>·<b>{fileSize(progress.fileSizeBytes)}</b></>}
    {!done && elapsed >= 1 && fraction > 0 && fraction < 1 && <>
      <span>预计剩余</span><b>{duration(Math.ceil(elapsed * (1 - fraction) / fraction))}</b>
    </>}
  </div>
}

export function ExportProgressCard({ progress, dismiss }: { progress: ExportProgress; dismiss: () => void }) {
  const { fileName, path, isDirectory, fraction } = progress
  const done = progress.phase === 'completed'
  const percent = done ? 100 : Math.min(99, Math.round(fraction * 100))
  const dot = fileName.lastIndexOf('.')
  const split = !isDirectory && dot > 0 && dot < fileName.length - 1 ? dot : fileName.length
  const [error, setError] = useState('')
  const primary = useRef<HTMLButtonElement>(null)
  const detail = done ? error || '已保存到 ' + progress.folderPath : progress.detail
  useLayoutEffect(() => {
    if (done) primary.current?.focus({ preventScroll: true })
  }, [done])

  async function perform(action: 'openPath' | 'showItemInFolder') {
    setError('')
    try { await window.desk[action](path) }
    catch { setError(action === 'openPath' ? '无法打开，请在文件夹中查看' : '找不到导出位置') }
  }

  return <Sheet className={'exportProgress' + (done ? ' completed' : '')}
    label={done ? '导出完成' : progress.label} close={done ? dismiss : undefined}>
    <div className="exportHeader">
      <div className="exportIcon">
        <Icon name={isDirectory ? 'folder' : 'wave'} size={22}/>
        <Icon name="check" size={24}/>
      </div>
      <h2 title={fileName}><span>{fileName.slice(0, split)}</span><span>{fileName.slice(split)}</span></h2>
      {done && <button type="button" aria-label="关闭" onClick={dismiss}><Icon name="close"/></button>}
    </div>
    <div className="exportBody">
      <div className="exportStatus" key={progress.phase}>
        <h3 role="status" title={detail}>{detail}</h3>
        <Timing progress={progress}/>
      </div>
      <div className="exportFocus">
        <div className="exportPercent" aria-hidden="true">{percent}<small>%</small></div>
        {done && <div className="exportActions">
          <button type="button" onClick={() => perform('showItemInFolder')}>在文件夹中显示</button>
          <button type="button" ref={primary} className="primary" onClick={() => perform('openPath')}>
            {isDirectory ? '打开文件夹' : '打开'}
          </button>
        </div>}
      </div>
    </div>
    <div className="exportTrack" role="progressbar" aria-label="导出进度" aria-valuenow={percent}>
      <div style={{ width: fraction * 100 + '%' }}/>
    </div>
  </Sheet>
}
