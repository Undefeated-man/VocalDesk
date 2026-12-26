import { mkdtemp, readFile, rm } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { expect, it } from 'vitest'
import { ProjectReader, ProjectWriter } from '../../electron/projects'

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
