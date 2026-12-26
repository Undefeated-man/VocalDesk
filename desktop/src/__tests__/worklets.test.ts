import { runInNewContext } from 'node:vm'
import { describe, expect, it } from 'vitest'
import source from '../audio/processors.js?raw'
import { RATE } from '../audio/TimelineModel'

function processor(name: string, options: object) {
  const messages: unknown[] = []
  class Processor {
    port = {
      onmessage: () => {},
      postMessage: (data: unknown) => messages.push(data)
    }
    constructor(_options: { processorOptions: object }) {}
    process(_input: Float32Array[][], _output: Float32Array[][]) { return true }
  }
  const types = new Map<string, typeof Processor>()
  const scope = {
    sampleRate: RATE, currentFrame: 0, AudioWorkletProcessor: Processor,
    registerProcessor: (id: string, ctor: typeof Processor) => types.set(id, ctor)
  }
  runInNewContext(source, scope)
  const Ctor = types.get(name)!
  return { node: new Ctor({ processorOptions: options }), messages, scope }
}

describe('worklet render quanta', () => {
  it('places a two-bar count-in on absolute beats without accumulated rounding error', () => {
    const period = 60 * RATE / 137
    const start = Math.round(8 * period) + 100
    const { node, scope } = processor('click-track', { start, head: 0, bpm: 137, count: 8, volume: 1, enabled: false })
    const pulses: number[] = []
    for (scope.currentFrame = 0; scope.currentFrame < start + 2048; scope.currentFrame += 128) {
      const out = new Float32Array(128)
      node.process([], [[out]])
      out.forEach((x, i) => { if (x > 0.49 && (!pulses.length || scope.currentFrame + i - pulses.at(-1)! > 600)) pulses.push(scope.currentFrame + i) })
    }
    expect(pulses).toEqual(Array.from({ length: 8 }, (_, i) => start + Math.round((i - 8) * period)))
  })
  it('excludes pre-roll, duplicates mono and flushes the final partial microphone block', () => {
    const { node, scope, messages } = processor('mic-writer', { start: 281 })
    const input = new Float32Array(128).fill(0.25)
    for (let i = 0; i < 40; i++) {
      scope.currentFrame = i * 128
      node.process([[input]], [])
    }
    node.port.onmessage()
    const [first, last, done] = messages as (AudioChunk & { left: Float32Array; right: Float32Array })[]
    expect([first.offset, last.offset]).toEqual([0, 4096])
    expect(last.right.length).toBe(40 * 128 - 281 - 4096)
    expect(last.right).toEqual(last.left)
    expect(last.right[0]).toBe(0.25)
    expect(done).toBeNull()
  })
  it('gates quiet signals and preserves stereo balance as the gate opens', () => {
    const { node } = processor('noise-gate', { threshold: -30, reduction: 40, attackMs: 0.1, releaseMs: 50 })
    const out = [new Float32Array(128), new Float32Array(128)]
    const input = [new Float32Array(128).fill(0.001), new Float32Array(128).fill(0.001)]
    node.process([input], [out])
    expect(out[0][127]).toBeCloseTo(0.00001, 7)
    input[0].fill(0.8)
    node.process([input], [out])
    expect(out[0][127]).toBeCloseTo(0.8)
    expect(out[1][127]).toBeCloseTo(0.001, 6)
  })
})
