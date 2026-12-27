import { artwork, caption } from './CoverArtwork'
import { fusionMix, type Progress } from './OfflineMixdown'
import { RATE, type Assets, type Project } from './TimelineModel'
import { cueEnd, screenAt, type SubtitleScreen } from './LyricsModel'

export const ratios = { '16:9': [1920, 1080], '9:16': [1080, 1920], '1:1': [1080, 1080] } as const
export const fonts = {
  行楷飞白: '"Xingkai SC", STXingkai, "华文行楷", "FZShuTi", "Kaiti SC", KaiTi, cursive',
  小赖手写: '"Xiaolai SC", "Xiaolai Mono SC", Xiaolai, "HanziPen SC", "Wawati SC", "FZKai-Z03", cursive',
  宋体: 'SimSun, "Songti SC", STSong, "Noto Serif CJK SC", serif',
  楷书: 'KaiTi, "Kaiti SC", STKaiti, "AR PL UKai CN", "Noto Serif CJK SC", serif'
}
export const backgrounds = ['仿黑胶', '流光律动', '自定义图片', '自定义视频'] as const
export type Visual = HTMLImageElement | HTMLVideoElement
export interface Cover {
  ratio: keyof typeof ratios
  font: keyof typeof fonts
  background: typeof backgrounds[number]
  title: string
  subtitle: string
  dimming: number
  screens: SubtitleScreen[]
  // Keep the original files in session history. Each editor owns its decoded
  // elements, object URLs and registered font family for the life of the sheet.
  mediaFile?: File
  fontFile?: File
}
export interface RenderCover extends Cover {
  customFont?: string
  visual?: Visual
}
export function videoFormat() {
  for (const mimeType of ['video/mp4;codecs=avc1.420028,mp4a.40.2', 'video/mp4;codecs=vp9,opus', 'video/webm;codecs=vp9,opus', 'video/webm']) {
    if (MediaRecorder.isTypeSupported(mimeType)) {
      return { mimeType, extension: mimeType.startsWith('video/mp4') ? 'mp4' as const : 'webm' as const }
    }
  }
  throw new Error('当前设备没有可用的视频编码器')
}

type Scene = {
  cover: RenderCover
  background: ReturnType<typeof artwork>
  cue?: { text: string; font: string; brush: boolean; image: HTMLCanvasElement }
}
const scenes = new WeakMap<HTMLCanvasElement, Scene>()

export function cueAt(screens: SubtitleScreen[], t: number, duration: number) {
  const i = screenAt(screens, t)
  const screen = screens[i]
  if (!screen) return
  const end = cueEnd(screens, i, duration)
  if (t >= end) return
  const fade = Math.min(0.25, (end - screen.startSec) / 2)
  const phase = Math.min(1, Math.min(t - screen.startSec, end - t) / fade)
  return { text: screen.text, opacity: phase * phase * (3 - 2 * phase) }
}

export function drawCover(canvas: HTMLCanvasElement, cover: RenderCover, t: number, duration = Infinity) {
  const g = canvas.getContext('2d')!
  const [w, h] = ratios[cover.ratio]
  let scene = scenes.get(canvas)
  if (!scene || scene.cover.ratio !== cover.ratio || scene.cover.background !== cover.background ||
      scene.cover.visual !== cover.visual || scene.cover.title !== cover.title) {
    scene = { cover, background: artwork(w, h, cover) }
    scenes.set(canvas, scene)
  }
  g.save()
  g.scale(canvas.width / w, canvas.height / h)
  scene.background(g, t)
  const disc = cover.background === '仿黑胶', portrait = h > w
  g.fillStyle = 'rgba(0,0,0,' + cover.dimming * (disc ? 0.52 : 1) + ')'
  g.fillRect(0, 0, w, h)
  g.textAlign = 'center'
  g.textBaseline = 'middle'
  g.shadowColor = '#000a'
  g.shadowBlur = 10
  g.shadowOffsetY = 2
  if (cover.screens.length !== 1 || cover.screens[0].text !== cover.title) {
    g.fillStyle = '#ffffffeb'
    g.font = (disc ? 44 : 54) + 'px sans-serif'
    g.fillText(cover.title, w / 2, h * (disc ? 0.079 : 0.16), w * 0.86)
  }
  g.fillStyle = '#ffffffd1'
  g.font = (disc ? 36 : 44) + 'px sans-serif'
  g.fillText(cover.subtitle, w / 2, h * (disc ? portrait ? 0.891 : 0.937 : 0.86), w * 0.86)
  const cue = cueAt(cover.screens, t, duration)
  if (cue?.text) {
    const font = cover.customFont || fonts[cover.font], brush = cover.font === '行楷飞白'
    const width = Math.floor(w * 0.9), height = Math.floor(h * (disc ? 0.18 : 0.44))
    const y = h * (disc ? portrait ? 0.775 : 0.823 : 0.5)
    if (scene.cue?.text !== cue.text || scene.cue.font !== font || scene.cue.brush !== brush) {
      scene.cue = { text: cue.text, font, brush, image: caption(cue.text, font, brush, width, height) }
    }
    g.globalAlpha = cue.opacity
    g.shadowColor = '#000d'
    g.shadowOffsetY = 3
    g.shadowBlur = 12
    g.drawImage(scene.cue.image, (w - width) / 2, y - height / 2)
  }
  g.restore()
}

export async function exportCover(project: Project, assets: Assets, cover: RenderCover, mimeType: string, progress: Progress,
  previewMix?: Promise<AudioBuffer>) {
  const mix = await (previewMix ?? fusionMix(project, assets, f => progress(f * 0.15, '正在渲染混音')))
  progress(0.15, '正在准备封面')
  const canvas = document.createElement('canvas')
  ;[canvas.width, canvas.height] = ratios[cover.ratio]
  const video = cover.visual instanceof HTMLVideoElement ? cover.visual : undefined
  const ctx = new AudioContext({ sampleRate: RATE })
  const stream = canvas.captureStream(24)
  const destination = ctx.createMediaStreamDestination()
  const source = ctx.createBufferSource()
  source.buffer = mix
  source.connect(destination)
  stream.addTrack(destination.stream.getAudioTracks()[0])
  let timer = 0
  let recorder: MediaRecorder | undefined
  try {
    await ctx.resume()
    if (video) {
      video.muted = video.loop = true
      video.currentTime = 0
      await video.play()
    }
    drawCover(canvas, cover, 0, mix.duration)
    const parts: Blob[] = []
    recorder = new MediaRecorder(stream, { mimeType, videoBitsPerSecond: 8_000_000, audioBitsPerSecond: 192000 })
    const writer = recorder
    await new Promise<void>((resolve, reject) => {
      writer.ondataavailable = e => { if (e.data.size) parts.push(e.data) }
      writer.onerror = () => reject(new Error('视频编码失败'))
      writer.onstop = () => resolve()
      source.onended = () => { if (writer.state !== 'inactive') writer.stop() }
      writer.start(1000)
      const start = ctx.currentTime
      source.start(start)
      timer = window.setInterval(() => {
        const sec = ctx.currentTime - start
        try {
          drawCover(canvas, cover, sec, mix.duration)
          progress(0.15 + 0.84 * Math.min(1, sec / mix.duration), '正在编码视频与音频')
        } catch (error) { reject(error) }
      }, 1000 / 24)
    })
    clearInterval(timer)
    if (!parts.length) throw new Error('未生成视频数据')
    progress(0.99, '正在封装视频')
    const data = await new Blob(parts, { type: mimeType }).arrayBuffer()
    progress(1, '正在封装视频')
    return data
  } finally {
    clearInterval(timer)
    if (recorder && recorder.state !== 'inactive') recorder.stop()
    video?.pause()
    stream.getTracks().forEach(t => t.stop())
    await ctx.close()
  }
}
