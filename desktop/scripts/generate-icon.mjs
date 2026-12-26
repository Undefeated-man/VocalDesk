// Same 1024-unit artwork as scripts/generate-icon.swift, downsampled to RGBA.
import { mkdirSync, writeFileSync } from 'node:fs'
import { deflateSync } from 'node:zlib'

function uint(n) {
  const b = Buffer.alloc(4)
  b.writeUInt32BE(n >>> 0)
  return b
}
function chunk(type, bytes) {
  const data = Buffer.concat([Buffer.from(type), bytes])
  let crc = 0xffffffff
  for (const byte of data) {
    crc ^= byte
    for (let bit = 0; bit < 8; bit++) crc = (crc >>> 1) ^ (crc & 1 ? 0xedb88320 : 0)
  }
  return Buffer.concat([uint(bytes.length), data, uint(~crc)])
}

const size = 512
const samples = 4
const heights = [88, 258, 406, 284, 204, 326, 102]
const stride = size * 4 + 1
const rows = Buffer.alloc(stride * size)
const p = 2 / 0.43
const edge = d => Math.pow(Math.abs(d) / 416, p)
for (let j = 0; j < size; j++) for (let i = 0; i < size; i++) {
  let red = 0, green = 0, blue = 0, alpha = 0
  for (let v = 0; v < samples; v++) for (let u = 0; u < samples; u++) {
    const x = (i + (u + 0.5) / samples) * 2 - 512
    const y = 512 - (j + (v + 0.5) / samples) * 2
    const r = (edge(x) + edge(y)) ** (1 / p)
    if (r > 1) {
      const d = Math.max(0, (edge(x) + edge(y + 10)) ** (1 / p) - 1) * 416
      const a = 0.22 * Math.exp(-d * d / 500)
      red += 31 * a
      green += 31 * a
      blue += 31 * a
      alpha += a
      continue
    }
    alpha++
    const n = Math.round(x / 86) + 3
    const dy = Math.max(0, Math.abs(y + (n === 3 ? 61 : 0)) - heights[n] / 2)
    if (x * x + (y - 189) ** 2 <= 52 ** 2) {
      red += 232
      green += 92
      blue += 89
    } else if ((x - 86 * (n - 3)) ** 2 + dy * dy <= 24.5 ** 2) {
      red += 220
      green += 228
      blue += 239
    } else {
      const t = Math.max(0, Math.min(1, ((x + 212) * 365 + (398 - y) * 810) / (365 ** 2 + 810 ** 2)))
      const highlight = r > 1 - 3 / 416 ? 0.18 : 0
      red += (42 - 22 * t) * (1 - highlight) + highlight * 255
      green += (55 - 30 * t) * (1 - highlight) + highlight * 255
      blue += (78 - 43 * t) * (1 - highlight) + highlight * 255
    }
  }
  const at = j * stride + 1 + i * 4
  if (alpha > 0) {
    rows[at] = Math.round(red / alpha)
    rows[at + 1] = Math.round(green / alpha)
    rows[at + 2] = Math.round(blue / alpha)
    rows[at + 3] = Math.round(alpha / (samples * samples) * 255)
  }
}
const dest = new URL('../build/', import.meta.url)
mkdirSync(dest, { recursive: true })
writeFileSync(new URL('icon.png', dest), Buffer.concat([
  Buffer.from('89504e470d0a1a0a', 'hex'),
  chunk('IHDR', Buffer.concat([uint(size), uint(size), Buffer.from([8, 6, 0, 0, 0])])),
  chunk('IDAT', deflateSync(rows, { level: 9 })),
  chunk('IEND', Buffer.alloc(0))
]))
