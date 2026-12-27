import { useEffect, useLayoutEffect, useRef, useState, type ButtonHTMLAttributes, type ReactNode } from 'react'
import { createPortal } from 'react-dom'
import { clamp, RATE } from '../audio/TimelineModel'

const paths = {
  wave: 'M2 10v4m4-8v12M10 3v18m4-13v8m4-11v14m4-9v4',
  play: 'M6 4L20 12 6 20Z', pause: 'M6 4h4v16H6zM14 4h4v16h-4z',
  stop: 'M6 5h12q1 0 1 1v12q0 1-1 1H6q-1 0-1-1V6q0-1 1-1z',
  record: 'M19 12a7 7 0 1 1-14 0 7 7 0 1 1 14 0',
  clock: 'M12 7v5l3 2M21 12a9 9 0 1 1-18 0 9 9 0 1 1 18 0',
  tempo: 'M4 20 9 4h5l5 16zM8 15h8m-5 0L20 5m-3 0 3 3',
  undo: 'M4 11h11a5 5 0 1 1 0 10h-3M9 5l-6 6 6 6', redo: 'M20 11H9a5 5 0 1 0 0 10h3M15 5l6 6-6 6',
  split: 'M9 6a3 3 0 1 1-6 0 3 3 0 1 1 6 0M9 18a3 3 0 1 1-6 0 3 3 0 1 1 6 0M8 8l13 12M8 16 21 4',
  merge: 'M2 5v14m20-14v14M2 12h8m4 0h8M7 9l3 3-3 3m10-6-3 3 3 3',
  lyrics: 'M3 5h18M3 10h12M3 15h8m4-1v4h3l-2 3m4-7v4h2l-1 3',
  export: 'M5 11H3v10h18V11h-2M12 15V2m-5 5 5-5 5 5', import: 'M3 14v7h18v-7M12 2v13m-5-5 5 5 5-5',
  folder: 'M2 6q0-2 2-2h5l3 3h8q2 0 2 2v9q0 2-2 2H4q-2 0-2-2zM2 10h20',
  down: 'M5 9l7 7 7-7', left: 'M15 5l-7 7 7 7', right: 'M9 5l7 7-7 7',
  system: 'M12 3a9 9 0 1 1 0 18 9 9 0 1 1 0-18M12 3v18a9 9 0 0 1 0-18',
  light: 'M17 12a5 5 0 1 1-10 0 5 5 0 1 1 10 0M12 1v2m0 18v2M1 12h2m18 0h2M4 4l1 1m14 14 1 1M4 20l1-1M19 5l1-1',
  dark: 'M21 15A9.3 9.3 0 0 1 9 3a9.4 9.4 0 1 0 12 12Z',
  settings: 'M9 4l1-2h4l1 2 2 1 2-.3 2 3.4-1.4 1.8v4.2l1.4 1.8-2 3.4-2-.3-2 1-1 2h-4l-1-2-2-1-2 .3-2-3.4 1.4-1.8V10L3 8l2-3.4L7 5Z M16 12a4 4 0 1 1-8 0 4 4 0 1 1 8 0',
  check: 'M4 12l5 5L20 6', add: 'M12 4v16M4 12h16', close: 'M5 5l14 14M5 19 19 5',
  more: 'M5 12h.01M12 12h.01M19 12h.01', mic: 'M8 6a4 4 0 0 1 8 0v5a4 4 0 1 1-8 0zM5 10v1a7 7 0 1 0 14 0v-1m-7 8v4m-4 0h8',
  note: 'M9 17V6l12-3v13M9 18a3 2.6 0 1 1-6 0 3 2.6 0 1 1 6 0M21 16a3 2.6 0 1 1-6 0 3 2.6 0 1 1 6 0M9 10l12-3',
  snap: 'M12 2v20M5 7h14v3H5zM7 14h10v3H7z',
  zoomIn: 'M17 10a7 7 0 1 1-14 0 7 7 0 1 1 14 0m-2 5 6 6M7 10h6m-3-3v6',
  zoomOut: 'M17 10a7 7 0 1 1-14 0 7 7 0 1 1 14 0m-2 5 6 6M7 10h6',
  video: 'M3 4h18v16H3zM7 4v16m10-16v16M3 9h4m10 0h4M3 15h4m10 0h4',
  edit: 'M4 16 17 3l4 4L8 20l-5 1zM14 6l4 4', copy: 'M8 8h13v13H8zM4 16H3V3h13v2',
  trash: 'M4 6h16m-11 0V3h6v3M6 6l1 15h10l1-15m-8 4v7m4-7v7',
  tracks: 'M2 5h20v5H2zM2 14h20v5H2z', reset: 'M3 4v6h6M3 10a9 9 0 1 1 1 7',
  align: 'M4 3v18m4-15h13v4H8zm0 8h8v4H8z', bolt: 'M14 2 4 14h7l-1 8 10-13h-7Z'
}
export type SymbolName = keyof typeof paths
export function Icon({ name, size = 18 }: { name: SymbolName; size?: number }) {
  const solid = ['play', 'pause', 'stop', 'record'].includes(name)
  return <svg width={size} height={size} viewBox="0 0 24 24" aria-hidden="true" fill={solid ? 'currentColor' : 'none'}
    stroke="currentColor" strokeWidth={name === 'more' ? 3.5 : 1.85} strokeLinecap="round" strokeLinejoin="round">
    <path d={paths[name]}/>{name === 'system' && <path d="M12 3v18a9 9 0 0 1 0-18" fill="currentColor"/>}
  </svg>
}
export function Button({ icon, tip, children, ...props }: ButtonHTMLAttributes<HTMLButtonElement> &
  { icon?: SymbolName; tip: string }) {
  return <button type="button" data-tip={tip} aria-label={tip} {...props}>
    {icon && <Icon name={icon}/>}{children}
  </button>
}
export function timecode(frame: number, fraction = true) {
  const ms = Math.max(0, Math.floor(frame * 1000 / RATE))
  const pad = (n: number) => String(Math.floor(n)).padStart(2, '0')
  return pad(ms / 60000) + ':' + pad(ms / 1000 % 60) + (fraction ? '.' + String(ms % 1000).padStart(3, '0') : '')
}
export interface Choice {
  icon: SymbolName; label: string; sub?: string; key?: string; selected?: boolean
  danger?: boolean; disabled?: boolean; action: () => void
}

export function Popover({ title, options, x, y, top, anchor, close }: {
  title: string; options: Choice[]; x: number; y: number; top?: number; anchor?: HTMLElement; close: () => void
}) {
  const ref = useRef<HTMLDivElement>(null)
  useLayoutEffect(() => {
    const el = ref.current!
    el.style.left = clamp(x, 10, innerWidth - el.offsetWidth - 10) + 'px'
    el.style.top = clamp(y + el.offsetHeight > innerHeight - 10 ? (top ?? y) - el.offsetHeight - 8 : y + 6,
      10, innerHeight - el.offsetHeight - 10) + 'px'
    el.querySelector<HTMLButtonElement>('button:enabled')?.focus({ preventScroll: true })
    const dismiss = (e: Event) => {
      if (!el.contains(e.target as Node) && !anchor?.contains(e.target as Node)) close()
    }
    document.addEventListener('pointerdown', dismiss, true)
    window.addEventListener('resize', close)
    window.addEventListener('blur', close)
    return () => {
      document.removeEventListener('pointerdown', dismiss, true)
      window.removeEventListener('resize', close)
      window.removeEventListener('blur', close)
      anchor?.focus({ preventScroll: true })
    }
  }, [])
  return createPortal(<div className="popover" role="menu" aria-label={title} ref={ref} onKeyDown={e => {
    const rows = Array.from(ref.current!.querySelectorAll<HTMLButtonElement>('button:enabled'))
    const i = rows.indexOf(document.activeElement as HTMLButtonElement)
    if (e.key === 'Escape' || e.key === 'Tab') close()
    if (e.key === 'ArrowDown' || e.key === 'ArrowUp') {
      e.preventDefault()
      rows[(rows.length + i + (e.key === 'ArrowDown' ? 1 : -1)) % rows.length]?.focus()
    }
  }}>
    <strong>{title}</strong>
    {options.map(o => <button role="menuitem" key={o.label} disabled={o.disabled}
      className={o.selected ? 'primary' : o.danger ? 'danger' : ''} onClick={() => { close(); o.action() }}>
      <Icon name={o.icon}/><span>{o.label}{o.sub && <small>{o.sub}</small>}</span>
      {o.selected ? <Icon name="check" size={16}/> : o.key && <kbd>{o.key}</kbd>}
    </button>)}
  </div>, document.body)
}

export function MenuButton({ title, options, children, ...props }: {
  title: string; options: Choice[]; children?: ReactNode
} & React.ComponentProps<typeof Button>) {
  const [anchor, setAnchor] = useState<HTMLElement | null>(null)
  const rect = anchor?.getBoundingClientRect()
  return <>
    <Button {...props} aria-haspopup="menu" aria-expanded={!!anchor}
      onClick={e => setAnchor(anchor ? null : e.currentTarget)}>{children}</Button>
    {anchor && rect && <Popover title={title} options={options} x={rect.x} y={rect.bottom}
      top={rect.top} anchor={anchor} close={() => setAnchor(null)} />}
  </>
}

export function Sheet({ label, className = '', close, children }: {
  label: string; className?: string; close?: () => void; children: ReactNode
}) {
  const ref = useRef<HTMLDialogElement>(null)
  useLayoutEffect(() => {
    const dialog = ref.current!
    const previous = document.activeElement as HTMLElement | null
    dialog.showModal()
    return () => { dialog.close(); previous?.focus({ preventScroll: true }) }
  }, [])
  return <dialog ref={ref} className={className} aria-label={label}
    onCancel={e => { e.preventDefault(); close?.() }}>{children}</dialog>
}

export function Tooltip({ delay }: { delay: number }) {
  const ref = useRef<HTMLDivElement>(null)
  useEffect(() => {
    const el = ref.current!
    let timer = 0
    const hide = () => { clearTimeout(timer); el.hidden = true }
    function move(e: PointerEvent) {
      hide()
      const button = (e.target as Element).closest<HTMLElement>('[data-tip]')
      if (!button || !delay || e.buttons || document.querySelector('.popover') ||
          button.closest('dialog') !== el.closest('dialog')) return
      timer = window.setTimeout(() => {
        if (!button.isConnected || !button.matches(':hover')) return
        el.textContent = button.dataset.tip!
        el.hidden = false
        const r = button.getBoundingClientRect()
        el.style.left = clamp(r.x + (r.width - el.offsetWidth) / 2, 8, innerWidth - el.offsetWidth - 8) + 'px'
        el.style.top = (r.bottom + 8 + el.offsetHeight < innerHeight ? r.bottom + 8 : r.top - el.offsetHeight - 8) + 'px'
      }, delay)
    }
    document.addEventListener('pointermove', move)
    const events = ['pointerdown', 'pointerleave', 'keydown', 'scroll']
    events.forEach(name => document.addEventListener(name, hide, true))
    window.addEventListener('blur', hide)
    return () => {
      hide()
      document.removeEventListener('pointermove', move)
      events.forEach(name => document.removeEventListener(name, hide, true))
      window.removeEventListener('blur', hide)
    }
  }, [delay])
  return <div className="tooltip" role="tooltip" ref={ref} hidden/>
}

export function Rename({ value, label, commit, disabled, request = 0 }: {
  value: string; label: string; commit: (value: string) => void; disabled: boolean; request?: number
}) {
  const [editing, setEditing] = useState(false)
  const cancel = useRef(false)
  useEffect(() => { if (request) setEditing(true) }, [request])
  if (!editing) return <Button className="rename" tip={label} disabled={disabled}
    onClick={() => setEditing(true)}>{value}</Button>
  return <input className="rename" aria-label={label} defaultValue={value} maxLength={96} autoFocus
    onFocus={e => { e.target.select(); cancel.current = false }}
    onKeyDown={e => {
      if (e.nativeEvent.isComposing) return
      if (e.key === 'Escape' || e.key === 'Enter') {
        cancel.current = e.key === 'Escape'
        e.currentTarget.blur()
      }
    }}
    onBlur={e => {
      const name = e.target.value.trim()
      if (!cancel.current && name && name !== value) commit(name)
      setEditing(false)
    }}/>
}

export function Range({ label, value, min, max, step = 1, readout, disabled, onChange }: {
  label: string; value: number; min: number; max: number; step?: number; readout?: string
  disabled?: boolean; onChange: (n: number) => void
}) {
  return <label className="range"><span>{label}</span><input type="range" min={min} max={max}
    value={value} step={step} disabled={disabled} onChange={e => onChange(e.target.valueAsNumber)}/>
    <output>{readout ?? value}</output></label>
}

export function Segments<T extends string>({ options, active, onChange, label }: {
  options: readonly T[]; active: T; onChange: (s: T) => void; label: string
}) {
  return <div className="segments" role="group" aria-label={label}>
    {options.map(option => <button key={option} className={active === option ? 'primary' : ''}
      aria-pressed={active === option} onClick={() => onChange(option)}>{option}</button>)}
  </div>
}
