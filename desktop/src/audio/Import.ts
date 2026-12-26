// Chromium's native decoders differ by platform. Decode uncompressed big-endian
// AIFF here, resampling through Web Audio before placing samples on the timeline.
export async function decodeFile(ctx: BaseAudioContext, file: File) {
  const data = await file.arrayBuffer()
  const view = new DataView(data)
  const tag = (at: number) => String.fromCharCode(...new Uint8Array(data, at, 4))
  if (data.byteLength < 12 || tag(0) !== 'FORM' || tag(8) !== 'AIFF') {
    const audio = await ctx.decodeAudioData(data)
    if (audio.numberOfChannels <= 2) return audio
    return resample(audio, ctx.sampleRate)
  }
  let channels = 0, frames = 0, bits = 0, rate = 0, pcm = 0
  for (let i = 12; i + 8 <= data.byteLength;) {
    const size = view.getUint32(i + 4), at = i + 8
    if (tag(i) === 'COMM') {
      channels = view.getUint16(at)
      frames = view.getUint32(at + 2)
      bits = view.getUint16(at + 6)
      const exponent = view.getUint16(at + 8)
      rate = Math.round(Number(view.getBigUint64(at + 10)) * 2 ** (exponent - 16383 - 63))
    }
    if (tag(i) === 'SSND') pcm = at + 8 + view.getUint32(at)
    i = at + size + (size % 2)
  }
  if (!pcm || ![8, 16, 24, 32].includes(bits) || pcm + frames * channels * bits / 8 > data.byteLength) {
    throw new Error('无法读取 AIFF 文件')
  }
  const buffer = ctx.createBuffer(channels, frames, rate)
  for (let ch = 0; ch < channels; ch++) {
    const samples = buffer.getChannelData(ch)
    for (let i = 0; i < frames; i++) {
      const at = pcm + (i * channels + ch) * bits / 8
      let v = view.getInt8(at)
      for (let b = 1; b < bits / 8; b++) v = v * 256 + view.getUint8(at + b)
      samples[i] = v / 2 ** (bits - 1)
    }
  }
  return resample(buffer, ctx.sampleRate)
}
async function resample(buffer: AudioBuffer, rate: number) {
  const ctx = new OfflineAudioContext(2, Math.round(buffer.duration * rate), rate)
  const source = ctx.createBufferSource()
  source.buffer = buffer
  source.connect(ctx.destination)
  source.start()
  return ctx.startRendering()
}
