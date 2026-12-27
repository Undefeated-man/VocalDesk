import type { RenderCover, Visual } from './VideoCoverExporter'

type Painter = CanvasRenderingContext2D
function layer(w: number, h: number) {
  const canvas = document.createElement('canvas')
  canvas.width = w
  canvas.height = h
  return canvas.getContext('2d')!
}
function circle(g: Painter, r: number, color: string | CanvasGradient) {
  g.fillStyle = color
  g.beginPath()
  g.arc(0, 0, r, 0, 2 * Math.PI)
  g.fill()
}
function fillMedia(g: Painter, media: Visual, w: number, h: number) {
  const mw = media instanceof HTMLVideoElement ? media.videoWidth : media.naturalWidth
  const mh = media instanceof HTMLVideoElement ? media.videoHeight : media.naturalHeight
  const scale = Math.max(w / mw, h / mh)
  g.drawImage(media, (w - mw * scale) / 2, (h - mh * scale) / 2, mw * scale, mh * scale)
}
function studio(g: Painter, w: number, h: number) {
  const base = g.createLinearGradient(0, 0, w, h)
  base.addColorStop(0, '#385278')
  base.addColorStop(0.56, '#1f2e47')
  base.addColorStop(1, '#0e1624')
  g.fillStyle = base
  g.fillRect(0, 0, w, h)
  const x = w * 0.32, y = h * 0.36
  const light = g.createRadialGradient(x, y, 0, x, y, Math.max(w, h) * 0.61)
  light.addColorStop(0, '#69a6c266')
  light.addColorStop(1, '#3d6ba300')
  g.fillStyle = light
  g.fillRect(0, 0, w, h)
}

function tonearm(g: Painter, r: number) {
  g.save()
  g.scale(r / 300, r / 300)
  g.translate(384, -192)
  function metal(width: number) {
    const fill = g.createLinearGradient(-width / 2, 0, width / 2, 0)
    const stops = [0, 0.17, 0.36, 0.67, 1]
    ;['#303b4a', '#b5c2d1', '#fffced', '#8f9cab', '#36404a'].forEach((v, i) => fill.addColorStop(stops[i], v))
    return fill
  }
  function bar(width: number, top: number, bottom: number) {
    g.beginPath()
    g.roundRect(-width / 2, top, width, bottom - top, 3)
    g.fillStyle = metal(width)
    g.fill()
  }
  g.shadowColor = '#000c'
  g.shadowOffsetX = 3
  g.shadowOffsetY = 7
  g.shadowBlur = 7
  circle(g, 44, metal(88))
  circle(g, 37, '#181818')
  g.rotate(0.34)
  bar(14, -76, 243)
  bar(40, -88, -45)
  circle(g, 28, metal(56))
  circle(g, 13, '#262626')
  g.translate(0, 235)
  g.rotate(0.54)
  bar(14, -5, 58)
  bar(31, 40, 98)
  g.fillStyle = '#1a1a1a'
  g.fillRect(-12, 51, 24, 43)
  g.fillStyle = '#f5c782'
  g.fillRect(-10, 93, 20, 11)
  g.restore()
}

// Keep the deck, grooves and stylus still. Only the reflection and label turn.
function vinyl(w: number, h: number, cover: RenderCover) {
  const x = w / 2, y = h * (h > w ? 0.433 : 0.427)
  const r = Math.floor(Math.min(w * 0.317, h * 0.276))
  const deck = layer(w, h), face = layer(2 * r, 2 * r), arm = layer(w, h)
  studio(deck, w, h)
  deck.translate(x, y)
  deck.shadowColor = '#000d'
  deck.shadowOffsetY = 22
  deck.shadowBlur = 36
  circle(deck, r + 3, '#090909')
  deck.shadowColor = 'transparent'
  for (let i = 0; r - 2.15 * i > 0.36 * r; i++) {
    deck.beginPath()
    deck.arc(0, 0, r - 2.15 * i, 0, 2 * Math.PI)
    deck.strokeStyle = 'hsl(0 0% ' + (14 + 6 * Math.sin(i * 0.32)) + '% / ' + (i % 24 < 2 ? 0.2 : 0.78) + ')'
    deck.stroke()
  }
  face.translate(r, r)
  const sheen = face.createConicGradient(-0.74, 0, 0)
  for (let i = 0; i <= 256; i++) {
    const d = Math.sin(i / 128 * Math.PI)
    const alpha = 0.17 * Math.exp(-d * d * 9) + 0.2 * Math.exp(-d * d * 128) +
      0.085 * Math.exp(-(((d + 0.29) * 14) ** 2)) + 0.055 * d ** 8
    sheen.addColorStop(i / 256, 'rgba(214,231,249,' + alpha + ')')
  }
  circle(face, r, sheen)
  const label = r * 0.322
  circle(face, label, '#e6c99c')
  if (cover.visual) {
    face.save()
    face.clip()
    face.translate(-label, -label)
    fillMedia(face, cover.visual, 2 * label, 2 * label)
    face.restore()
  } else {
    face.strokeStyle = '#2b211a8c'
    face.lineWidth = 1.3
    for (const size of [0.94, 0.89]) {
      face.beginPath()
      face.arc(0, 0, label * size, 0, Math.PI * 2)
      face.stroke()
    }
    face.textAlign = 'center'
    face.fillStyle = '#2b211a'
    face.fillRect(-label * 0.48, label * 0.32, label * 0.96, 1)
    face.font = label * 0.26 + 'px sans-serif'
    face.fillText(cover.title, 0, -label * 0.26, label * 1.44)
  }
  circle(face, label * 0.094, '#141414')
  circle(face, label * 0.054, '#e0e0e0')
  arm.translate(x, y)
  tonearm(arm, r)
  return (g: Painter, t: number) => {
    g.drawImage(deck.canvas, 0, 0)
    g.save()
    g.translate(x, y)
    g.rotate(t * Math.PI / 9)
    g.drawImage(face.canvas, -r, -r)
    g.restore()
    g.drawImage(arm.canvas, 0, 0)
  }
}

// The broad wash and fine strands sample the same three moving folds.
function flow(w: number, h: number) {
  const width = w / 4, height = h / 4
  const wash = layer(width, height), image = wash.createImageData(width, height)
  const profile = Float32Array.from({ length: 1025 }, (_, i) => {
    const x = (i - 512) / 160
    return 0.24 * Math.exp(-x * x * 1.3) + 0.4 * Math.exp(-x * x * (x < 0 ? 65 : 8)) +
      0.26 * Math.exp(-x * x * 740) + 0.17 * Math.exp(-(((x - 0.55) * 6) ** 2))
  })
  const falloff = (d: number) => profile[Math.min(1024, Math.max(0, 512 + Math.trunc(d)))]
  const colors = ['#fcb56e', '#2e87ff', '#b5e0fa']
  const samples = new Float32Array(9 * (width + 1))
  return (g: Painter, t: number) => {
    for (let x = 0; x <= width; x++) {
      const u = x / width, k = x * 9
      const a = Math.sin(4.8 * u + t * 0.31), b = Math.cos(5.3 * u - t * 0.26), c = Math.sin(3.7 * u + t * 0.39 + 0.7)
      samples[k] = 0.1 + 0.65 * u + 0.15 * a + 0.06 * b
      samples[k + 1] = 0.24 + 0.09 * c
      samples[k + 2] = 0.92 - 0.69 * u
      samples[k + 3] = 0.86 - 0.49 * u + 0.16 * b - 0.07 * c
      samples[k + 4] = -0.33 + 0.13 * a
      samples[k + 5] = 0.55 + 0.43 * u
      samples[k + 6] = 0.65 - 0.47 * u + 0.20 * c + 0.09 * a
      samples[k + 7] = 0.19 + 0.09 * b
      samples[k + 8] = 0.43 + 0.19 * b
      if (x === width) break
      for (let y = 0; y < height; y++) {
        const v = (y + 0.5) / height, i = (y * width + x) * 4
        const amber = 0.09 * (1 - u) + samples[k + 2] * falloff((v - samples[k]) * 160 / samples[k + 1])
        const blue = 0.10 * u + samples[k + 5] * falloff((v - samples[k + 3]) * 160 / samples[k + 4])
        const pearl = samples[k + 8] * falloff((v - samples[k + 6]) * 160 / samples[k + 7])
        image.data[i] = 15 + 252 * amber + 46 * blue + 181 * pearl
        image.data[i + 1] = 28 + 181 * amber + 135 * blue + 224 * pearl
        image.data[i + 2] = 53 + 110 * amber + 255 * blue + 250 * pearl
        image.data[i + 3] = 255
      }
    }
    wash.putImageData(image, 0, 0)
    g.drawImage(wash.canvas, 0, 0, w, h)
    g.save()
    for (let i = 0; i < 3; i++) for (let strand = 0; strand < 14; strand++) {
      const offset = strand / 13
      g.beginPath()
      for (let j = 0; j <= 120; j++) {
        const u = j / 120, k = Math.round(width * u) * 9 + i * 3
        const ripple = Math.sin(7 * u + 2 * offset + t * 0.39) * 0.12
        const y = samples[k] + samples[k + 1] * (offset * (0.52 + ripple) - 0.018)
        g.lineTo(u * w, y * h)
      }
      g.strokeStyle = colors[i]
      g.globalAlpha = strand ? 0.105 : 0.4
      g.lineWidth = strand ? 0.75 : 1.5
      g.stroke()
    }
    g.restore()
  }
}

export function artwork(w: number, h: number, cover: RenderCover) {
  if (cover.background === '仿黑胶') return vinyl(w, h, cover)
  if (cover.background === '流光律动') return flow(w, h)
  const base = layer(w, h)
  studio(base, w, h)
  return (g: Painter) => {
    g.drawImage(base.canvas, 0, 0)
    if (cover.visual) fillMedia(g, cover.visual, w, h)
  }
}

// Thin only short runs along the stroke boundary. Rasterise once per cue, so
// the brush texture stays registered while the subtitle fades in and out.
export function bristles(data: Uint8ClampedArray, w: number, h: number) {
  const source = data.slice()
  for (let y = 5; y < h - 5; y++) for (let x = 5; x < w - 5; x++) {
    const at = (y * w + x) * 4 + 3
    if (!source[at]) continue
    const across = Math.min(source[at - 12], source[at + 12])
    const along = Math.min(source[at - 12 * w], source[at + 12 * w])
    if (Math.min(across, along) >= 180) continue
    const horizontal = along <= across
    const hair = horizontal ? y + Math.floor(x / 5) : x + Math.floor(y / 6)
    const run = Math.floor(((horizontal ? x : y) + hair % 11) / 13)
    let grain = Math.imul(hair, 0x9e3779b9) + Math.imul(run, 0x85ebca6b)
    grain = Math.imul(grain ^ (grain >>> 16), 0x7feb352d)
    grain ^= grain >>> 15
    const trailing = !source[at + (horizontal ? 20 : 20 * w)]
    if ((grain & 255) >= (trailing ? 87 : 46)) continue
    const strength = (trailing ? 76 : 45) + ((grain >>> 8) & 63)
    data[at] = source[at] * (255 - strength) / 255
  }
}

export function caption(text: string, font: string, brush: boolean, width: number, height: number) {
  const g = layer(width, height)
  const chars = Array.from(text)
  let lines: string[] = []
  let size = width > 1080 ? 102 : 88
  for (; size >= 16; size -= 2) {
    g.font = (brush ? 'bold ' : '') + size + 'px ' + font
    lines = []
    let row = '', rowWidth = 0
    for (const ch of chars) {
      const advance = g.measureText(ch).width
      if (rowWidth + advance > width - 40) {
        lines.push(row)
        row = ''
        rowWidth = 0
      }
      row += ch
      rowWidth += advance
    }
    lines.push(row)
    if (lines.length * size * 1.21 <= height - 28) break
  }
  g.fillStyle = '#fff'
  g.textAlign = 'center'
  g.textBaseline = 'middle'
  const pitch = Math.min(size * 1.21, (height - 28) / lines.length)
  lines.forEach((line, i) => g.fillText(line, width / 2, height / 2 + (i - (lines.length - 1) / 2) * pitch, width - 40))
  if (brush) {
    const image = g.getImageData(0, 0, width, height)
    bristles(image.data, width, height)
    g.putImageData(image, 0, 0)
  }
  return g.canvas
}
