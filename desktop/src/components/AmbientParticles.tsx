import { memo, useEffect, useRef } from 'react'

const N = 68
const { sin, cos, PI, sqrt, hypot, min, max } = Math
function field() {
  let seed = 0x564f4341
  const unit = () => ((seed = (Math.imul(seed, 1664525) + 1013904223) >>> 0) / 4294967296)
  return Array.from({ length: N * N }, (_, i) => {
    const u = (i % N + 0.04 + 0.92 * unit()) / N
    const v = (Math.floor(i / N) + 0.04 + 0.92 * unit()) / N
    const thickness = (unit() - 0.5) * 0.055
    const y = 1 - 2 * v, s = sqrt(1 - y * y), phi = Math.acos(y), theta = 2 * PI * u
    const fold = sin(5 * (theta + phi * 2.15)) * s, ridge = cos(3 * (theta - phi)) * s
    const r = 1.16 + 0.24 * fold + 0.1 * ridge + thickness
    const wx = (u - 0.5) * 3.35, wz = (v - 0.5) * 2.45
    const angle = unit() * 2 * PI, amp = 0.024 + unit() * 0.022
    const tint = 0.5 + 0.5 * sin(4.5 * u + 3.2 * v) + (unit() - 0.5) * 0.35
    return {
      u, v, bx: r * s * cos(theta), by: r * y, bz: r * s * sin(theta),
      shine: 0.5 + 0.35 * fold + 0.15 * ridge,
      wx, wy: thickness * 1.4, wz, ripple: hypot(wx * 0.82, wz * 1.05) * 3.4,
      delay: min(1, hypot(u - 0.5, v - 0.5) * 1.414), phase: unit() * 2 * PI,
      speed: 0.42 + unit() * 0.72, dx: cos(angle) * amp, dy: sin(unit() * 2 * PI) * amp, dz: sin(angle) * amp,
      size: (0.9 + unit() ** 1.9 * 1.15) * 1.238, bucket: tint < 0.48 ? 0 : tint < 0.78 ? 3 : 6
    }
  })
}
function smooth(t: number) {
  const x = min(1, max(0, t))
  return x * x * x * (x * (x * 6 - 15) + 10)
}

const grains = field()
export const AmbientParticles = memo(function AmbientParticles({ dark, paused }: { dark: boolean; paused: boolean }) {
  const canvas = useRef<HTMLCanvasElement>(null)
  const clock = useRef(0)
  useEffect(() => {
    const el = canvas.current!, ctx = el.getContext('2d')!
    if (!ctx) return
    const reduced = matchMedia('(prefers-reduced-motion: reduce)')
    const colors = dark ? ['#6EADF5', '#DEEBFC', '#EDCC99'] : ['#3D75C2', '#6B87AD', '#B2854D']
    const alpha = dark ? [0.34, 0.68, 0.96] : [0.24, 0.5, 0.78]
    // Nine persistent position buffers. No new paths, arrays or objects in the frame loop.
    const coords = new Float32Array(9 * N * N * 3), counts = new Uint16Array(9)
    let w = 0, h = 0, last = 0, frame = 0, active = true
    function paint(t: number) {
      const cycle = (t * 0.0294) % 1
      const morph = cycle < 0.5 ? smooth((cycle - 0.26) / 0.24) : 1 - smooth((cycle - 0.76) / 0.24)
      const focal = max(w, h) * 0.68
      const yaw = t * 0.078 + 0.18 * sin(t * 0.039)
      const pitch = 0.28 * sin(t * 0.061) + 0.12 * cos(t * 0.037) + 0.26 * morph
      const roll = 0.07 * sin(t * 0.047)
      const cy = cos(yaw), sy = sin(yaw), cp = cos(pitch), sp = sin(pitch), cr = cos(roll), sr = sin(roll)
      counts.fill(0)
      for (let i = 0; i < grains.length; i++) {
        const g = grains[i]
        const m = smooth(morph * 1.26 - g.delay * 0.26)
        const twist = 0.20 * sin(t * 0.12 + g.v * PI), ct = cos(twist), st = sin(twist)
        const scale = (1 + 0.04 * sin(t * 0.22 + g.u * 2 * PI)) * (1 - m)
        const a = g.wx * 1.75 + g.wz * 1.38 - t * 0.26
        const b = g.wx * 2.83 - g.wz * 2.29 + t * 0.17, c = g.ripple - t * 0.31
        const wave = sin(a), fold = cos(b), phase = t * g.speed + g.phase
        const d = sin(phase), e = cos(phase * 0.83 + g.phase * 0.5)
        const x = (g.bx * ct - g.bz * st) * scale + (g.wx + 0.09 * fold) * m + g.dx * d
        const y = g.by * scale + (g.wy + 0.34 * wave + 0.16 * (fold + sin(c))) * m + g.dy * e
        const z = (g.bx * st + g.bz * ct) * scale + (g.wz + 0.09 * wave) * m + g.dz * (0.6 * d + 0.4 * e)
        const x1 = x * cy + z * sy, z1 = z * cy - x * sy, y2 = y * cp - z1 * sp
        const depth = y * sp + z1 * cp + 1.82 + 0.18 * m
        if (depth <= 0.35) continue
        const px = w / 2 + (x1 * cr - y2 * sr) * focal / depth
        const py = h / 2 - (x1 * sr + y2 * cr) * focal / depth
        if (px < -6 || px > w + 6 || py < -6 || py > h + 6) continue
        const slope = 0.60 * cos(a) - 0.45 * sin(b) + 0.35 * cos(c)
        const shade = max(0.18, min(1, 0.54 + 0.34 * slope + 0.22 * wave))
        const energy = 0.46 * max(0.28, min(1, (2.75 + 0.35 * m - depth) * 0.55)) +
          0.54 * (g.shine * (1 - m) + shade * m)
        const bucket = g.bucket + (energy < 0.42 ? 0 : energy < 0.68 ? 1 : 2)
        const at = (bucket * N * N + counts[bucket]++) * 3
        coords[at] = px
        coords[at + 1] = py
        coords[at + 2] = min(4, g.size * (0.58 + 1.05 / depth) * (1 + 0.22 * m))
      }
      ctx.clearRect(0, 0, w, h)
      for (let b = 0; b < 9; b++) {
        ctx.fillStyle = colors[Math.floor(b / 3)]
        ctx.globalAlpha = alpha[b % 3]
        ctx.beginPath()
        const start = b * N * N * 3, limit = start + counts[b] * 3
        for (let j = start; j < limit; j += 3) {
          const r = coords[j + 2]
          ctx.rect(coords[j] - r, coords[j + 1] - r, 2 * r, 2 * r)
        }
        ctx.fill()
      }
    }
    function loop(now: number) {
      if (now - last >= 1000 / 30 - 0.6) {
        clock.current += min(0.08, (now - last) / 1000)
        last = now
        paint(clock.current)
      }
      frame = requestAnimationFrame(loop)
    }
    function update() {
      cancelAnimationFrame(frame)
      if (!paused && active && !document.hidden && !reduced.matches) frame = requestAnimationFrame(loop)
    }
    function focus() { active = true; update() }
    function blur() { active = false; update() }
    const observer = new ResizeObserver(() => {
      w = el.clientWidth
      h = el.clientHeight
      const dpr = min(2, devicePixelRatio)
      el.width = Math.round(w * dpr)
      el.height = Math.round(h * dpr)
      ctx.setTransform(dpr, 0, 0, dpr, 0, 0)
      paint(clock.current)
    })
    observer.observe(el)
    window.addEventListener('focus', focus)
    window.addEventListener('blur', blur)
    document.addEventListener('visibilitychange', update)
    reduced.addEventListener('change', update)
    update()
    return () => {
      observer.disconnect()
      cancelAnimationFrame(frame)
      window.removeEventListener('focus', focus)
      window.removeEventListener('blur', blur)
      document.removeEventListener('visibilitychange', update)
      reduced.removeEventListener('change', update)
    }
  }, [dark, paused])
  return <canvas ref={canvas} className="ambient" aria-hidden="true" />
})
