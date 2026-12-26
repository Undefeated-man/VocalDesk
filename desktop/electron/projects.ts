import { createReadStream } from 'node:fs'
import { open, rename, rm, type FileHandle } from 'node:fs/promises'
import { randomUUID } from 'node:crypto'
import { createInterface } from 'node:readline'

// A single portable JSON document. Streaming one channel block per line avoids a
// second full copy of a multitrack project and V8's maximum JSON string length.
export class ProjectWriter {
  private temp: string
  private file?: FileHandle
  private first = true
  constructor(readonly path: string) { this.temp = path + '.' + randomUUID() + '.tmp' }
  async begin(manifest: string) {
    const metadata = JSON.parse(manifest)
    this.file = await open(this.temp, 'wx')
    await this.file.writeFile('{"version":1,"manifest":' + JSON.stringify(metadata) + ',"audio":[\n')
  }
  async append({ id, channel, offset, data }: AudioChunk) {
    if (!this.file || !(data instanceof ArrayBuffer)) throw new Error('无法写入工程')
    const block = JSON.stringify([id, channel, offset, Buffer.from(data).toString('base64')])
    await this.file.writeFile((this.first ? '' : ',') + block + '\n')
    this.first = false
  }
  async finish(save: boolean) {
    try {
      try {
        if (save) {
          await this.file!.writeFile(']}\n')
          await this.file!.sync()
        }
      } finally { await this.file?.close() }
      if (save) await rename(this.temp, this.path)
    } finally {
      if (this.file) await rm(this.temp, { force: true })
    }
  }
}

export class ProjectReader {
  private input
  private lines
  private done = false
  constructor(readonly path: string) {
    this.input = createReadStream(path, { encoding: 'utf8' })
    this.lines = createInterface({ input: this.input, crlfDelay: Infinity })[Symbol.asyncIterator]()
  }
  async begin(): Promise<string> {
    const line = (await this.lines.next()).value
    if (!line?.endsWith(',"audio":[')) throw new Error('不支持的工程格式')
    const { version, manifest } = JSON.parse(line + ']}')
    if (version !== 1) throw new Error('无法读取此工程版本')
    return JSON.stringify(manifest)
  }
  async read(): Promise<AudioChunk | null> {
    const line = (await this.lines.next()).value
    if (line === ']}') {
      this.done = true
      return null
    }
    if (!line) throw new Error('工程文件不完整')
    const [id, channel, offset, bytes] = JSON.parse(line.replace(/^,/, ''))
    if (typeof bytes !== 'string') throw new Error('工程音频格式错误')
    const data = Uint8Array.from(Buffer.from(bytes, 'base64')).buffer
    return { id, channel, offset, data }
  }
  async finish(accept: boolean) {
    this.input.destroy()
    if (accept && !this.done) throw new Error('工程未完整读取')
  }
}
