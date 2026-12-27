import { mkdtemp, readFile, rm } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { expect, it, vi } from 'vitest'
import { ProjectReader, ProjectWriter } from '../../electron/projects'
import { openProject, saveProject, validateManifest } from '../audio/ProjectFile'
import { createProject, RATE } from '../audio/TimelineModel'
import type { Cover } from '../audio/VideoCoverExporter'

const tuned: Cover = {
  title: '夜航', subtitle: '艺人', ratio: '9:16', background: '自定义视频', font: '宋体', dimming: 0.63,
  screens: [
    { text: '第一句\n换行', startSec: 1.012345, durationSec: 2.123456 },
    { text: '空拍后', startSec: 4.0123, durationSec: 1.96875 }
  ]
}

it.each(['legacy', 'tuned'])('round-trips a %s project through ProjectFile and the JSON file bridge', async mode => {
  const dir = await mkdtemp(join(tmpdir(), 'vocaldesk-test-'))
  const path = join(dir, 'test.vocaldesk-project.json')
  const writer = new ProjectWriter(path)
  let reader: ProjectReader | undefined
  const desk: Partial<Desk> = {
    beginSave: async (_, manifest) => { await writer.begin(manifest); return true },
    openProject: () => { reader = new ProjectReader(path); return reader.begin() },
    readAudio: () => reader!.read(),
    finishProject: ok => reader ? reader.finish(ok) : writer.finish(ok)
  }
  vi.stubGlobal('window', { desk })
  try {
    const project = createProject()
    const mediaFile = new File(['movie'], 'local.mp4')
    if (mode === 'tuned') project.videoCover = { ...tuned, mediaFile, fontFile: new File(['font'], 'local.ttf') }
    expect(await saveProject(project, new Map(), false, () => {})).toBe(true)
    const raw = JSON.parse(await readFile(path, 'utf8'))
    const expected = mode === 'tuned' ? tuned : undefined
    expect(raw.manifest.project.videoCover).toEqual(expected)
    const loaded = await openProject({} as BaseAudioContext, () => {})
    expect(loaded?.project.videoCover).toEqual(expected)
    if (mode === 'tuned') expect(project.videoCover?.mediaFile).toBe(mediaFile)
  } finally {
    vi.unstubAllGlobals()
    await rm(dir, { recursive: true, force: true })
  }
})

it('rejects unsafe cover choices and invalid timing data before opening the editor', () => {
  const project = createProject()
  const manifest = { project, sources: [], sampleRate: RATE }
  project.videoCover = { ...tuned, screens: [] }
  expect(() => validateManifest(manifest)).not.toThrow()
  project.videoCover = { ...tuned, ratio: 'constructor' as Cover['ratio'] }
  expect(() => validateManifest(manifest)).toThrow()
  project.videoCover = { ...tuned, screens: [...tuned.screens].reverse() }
  expect(() => validateManifest(manifest)).toThrow()
  project.videoCover = { ...tuned, screens: [{ text: '一', startSec: 1, durationSec: Infinity }] }
  expect(() => validateManifest(manifest)).toThrow()
})

it('streams portable JSON, restores exact PCM, and keeps the previous save on abort', async () => {
  const dir = await mkdtemp(join(tmpdir(), 'vocaldesk-test-'))
  const path = join(dir, 'test.vocaldesk-project.json')
  try {
    const pcm = new Float32Array([-0.999123, -0.251, 0, 0.236, 0.781])
    const metadata = JSON.stringify({ name: '新工程', lyrics: '甲\n乙' })
    const writer = new ProjectWriter(path)
    await writer.begin(metadata)
    await writer.append({ id: 'id', channel: 0, offset: 0, data: pcm.slice(0, 2).buffer })
    await writer.append({ id: 'id', channel: 0, offset: 2, data: pcm.slice(2).buffer })
    await writer.finish(true)
    const replacement = new ProjectWriter(path)
    await replacement.begin('{}')
    await replacement.finish(false)
    const raw = JSON.parse(await readFile(path, 'utf8'))
    expect(raw.version).toBe(1)
    expect(raw.audio).toHaveLength(2)
    const reader = new ProjectReader(path)
    expect(await reader.begin()).toBe(metadata)
    const result = new Float32Array(5)
    for (let chunk = await reader.read(); chunk; chunk = await reader.read()) {
      result.set(new Float32Array(chunk.data), chunk.offset)
    }
    await reader.finish(true)
    expect(result).toEqual(pcm)
  } finally { await rm(dir, { recursive: true, force: true }) }
})
