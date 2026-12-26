import AVFAudio
import Darwin
import Foundation
import VocalDeskCore

private struct Failure: Error, CustomStringConvertible {
    let description: String
    init(_ message: String) { description = message }
}

private func check(_ condition: Bool, _ message: String) throws {
    if !condition { throw Failure(message) }
}

private func fixture(
    at url: URL, rate: Double, channels: Int, frames: Int,
    sample: (Int, Int) -> Float
) throws {
    let disk = AVAudioFormat(
        commonFormat: .pcmFormatFloat32, sampleRate: rate,
        channels: AVAudioChannelCount(channels), interleaved: true)!
    let file = try AVAudioFile(
        forWriting: url, settings: disk.settings, commonFormat: .pcmFormatFloat32, interleaved: false)
    defer { file.close() }
    let pcm = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(frames))!
    pcm.frameLength = pcm.frameCapacity
    for c in 0..<channels {
        for i in 0..<frames { pcm.floatChannelData![c][i] = sample(i, c) }
    }
    try file.write(from: pcm)
}

private func checkFormat(at url: URL, frames: Int64) throws {
    let file = try AVAudioFile(forReading: url)
    let format = file.fileFormat
    try check(format.sampleRate == 48_000 && format.channelCount == 2 &&
              format.commonFormat == .pcmFormatFloat32 && file.length == frames,
              "unexpected PCM format or length in \(url.lastPathComponent): \(format), \(file.length) frames")
}

private func render(_ snapshot: RenderSnapshot, count: Int, block: Int = 257) -> StereoBuffer {
    let renderer = TimelineRenderer(snapshot: snapshot)
    var left = [Float](repeating: 0, count: count)
    var right = left
    left.withUnsafeMutableBufferPointer { l in
        right.withUnsafeMutableBufferPointer { r in
            for start in stride(from: 0, to: count, by: block) {
                renderer.renderMix(
                    startFrame: Int64(start), frameCount: min(block, count - start),
                    left: l.baseAddress! + start, right: r.baseAddress! + start)
            }
        }
    }
    return StereoBuffer(left: left, right: right)
}

private func alignment(_ impulse: ImportedAudio) throws {
    let clip = Clip(sourceID: impulse.asset.id, srcStartFrame: 37, lengthFrames: 1800, timelineStartFrame: 3807)
    for (ms, shift) in [(-2.5, -120), (0, 0), (1.375, 66), (-1.0 / 48, -1)] {
        let track = Track(name: "Clicks", clips: [clip], latencyOffsetMs: ms)
        let plan = RenderSnapshot(project: Project(tracks: [track]), sources: [impulse.asset.id: impulse.buffer])
        let result = render(plan, count: 6000)
        let expected = 3807 + 513 - 37 + shift
        let peak = result.left.indices.max { abs(result.left[$0]) < abs(result.left[$1]) }!
        try check(peak == expected && result.left[peak] == 0.5 && result.right[peak] == -0.25,
                  "\(ms) ms impulse error: \(peak - expected) frames, L=\(result.left[peak])")
    }
}

private func crossfade() throws {
    // Orthogonal test signals expose both envelope coefficients on every sample.
    let a = UUID(), b = UUID()
    let length = 6_144, overlap = 2_049
    let first = length - overlap
    let on = [Float](repeating: 0.25, count: length), off = [Float](repeating: 0, count: length)
    let track = Track(name: "Overlap", clips: [
        Clip(sourceID: a, lengthFrames: Int64(length)),
        Clip(sourceID: b, lengthFrames: Int64(length), timelineStartFrame: Int64(first)),
    ])
    let plan = RenderSnapshot(project: Project(tracks: [track]), sources: [
        a: StereoBuffer(left: on, right: off), b: StereoBuffer(left: off, right: on),
    ])
    let out = render(plan, count: first + length)
    let stepBound = 0.25 * Double.pi / (2 * Double(overlap - 1)) + 1e-7
    for i in first...length {
        let angle = Double(min(i - first, overlap - 1)) * Double.pi / (2 * Double(overlap - 1))
        let l = Double(out.left[i]), r = Double(out.right[i])
        try check(abs(l - 0.25 * cos(angle)) < 1e-7 && abs(r - 0.25 * sin(angle)) < 1e-7 &&
                  abs(l * l + r * r - 0.0625) < 1e-7, "crossfade curve mismatch at \(i)")
        try check(abs(l - Double(out.left[i - 1])) <= stepBound &&
                  abs(r - Double(out.right[i - 1])) <= stepBound, "crossfade discontinuity at \(i)")
    }
}

private func nullTest(_ tone: ImportedAudio, _ click: ImportedAudio, directory: URL) throws -> Double {
    let backing = Track(name: "Tone", role: .backing, clips: [
        Clip(sourceID: tone.asset.id, srcStartFrame: 57, lengthFrames: 7901,
             timelineStartFrame: 201, fadeInFrames: 131, gain: 0.85),
        Clip(sourceID: tone.asset.id, srcStartFrame: 2101, lengthFrames: 6613,
             timelineStartFrame: 6240, fadeOutFrames: 214, gain: 0.70),
    ], volume: 0.8, pan: -0.2)
    let vocal = Track(name: "Clicks", clips: [
        Clip(sourceID: click.asset.id, lengthFrames: 1900, timelineStartFrame: 3901),
        Clip(sourceID: click.asset.id, lengthFrames: 1900, timelineStartFrame: 9702),
    ], volume: 0.65, pan: 0.15, latencyOffsetMs: -2.5)
    let snapshot = RenderSnapshot(project: Project(tracks: [backing, vocal]), sources: [
        tone.asset.id: tone.buffer, click.asset.id: click.buffer,
    ])
    let url = directory.appendingPathComponent("mix.wav")
    let written = try OfflineExporter().export(snapshot: snapshot, to: url)
    try check(written == 12_853, "wrong project end \(written)")
    try checkFormat(at: url, frames: written)
    let actual = try AudioImporter().readCache(at: url)
    let expected = render(snapshot, count: Int(written))
    var residual = 0.0
    var signal = 0.0
    for i in 0..<expected.frameCount {
        let l = Double(expected.left[i]), r = Double(expected.right[i])
        let dl = Double(actual.left[i]) - l, dr = Double(actual.right[i]) - r
        residual += dl * dl + dr * dr
        signal += l * l + r * r
    }
    try check(signal > 1, "silent reference")
    let db = 10 * log10(residual / Double(2 * expected.frameCount))
    try check(db < -90, "residual RMS \(db) dBFS exceeds -90 dBFS")
    return db
}

private func run() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("VocalDesk-\(UUID())")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let folder = directory.appendingPathComponent("Audio")
    let sineURL = directory.appendingPathComponent("tone.wav")
    let clickURL = directory.appendingPathComponent("impulse.wav")
    try fixture(at: sineURL, rate: 44_100, channels: 1, frames: 11_025) { i, _ in
        0.25 * Float(sin(2 * Double.pi * 330 * Double(i) / 44_100))
    }
    try fixture(at: clickURL, rate: 48_000, channels: 2, frames: 2048) { i, channel in
        i == 513 ? (channel == 0 ? 0.5 : -0.25) : 0
    }
    let importer = AudioImporter()
    let tone = try importer.importAudio(from: sineURL, into: folder)
    let click = try importer.importAudio(from: clickURL, into: folder)
    try check(abs(tone.buffer.frameCount - 12_000) <= 1 && tone.buffer.left == tone.buffer.right &&
              (tone.buffer.left.max() ?? 0) > 0.24 && click.buffer.frameCount == 2048,
              "unexpected resampling or channel mapping: \(tone.buffer.frameCount), \(click.buffer.frameCount)")
    for audio in [tone, click] {
        let cache = folder.appendingPathComponent(audio.asset.cachedFileName)
        try checkFormat(at: cache, frames: Int64(audio.buffer.frameCount))
        try check(try importer.readCache(at: cache) == audio.buffer, "cache differs from memory")
    }
    print("PASS  WAV import → 48 kHz stereo Float32 CAF + matching PCM")
    try alignment(click)
    print("PASS  placement and signed latency offsets · 0 samples error")
    try crossfade()
    print("PASS  equal-power overlap · 0 discontinuities")
    let db = try nullTest(tone, click, directory: directory)
    print("PASS  offline WAV null · residual RMS \(String(format: "%.2f", db)) dBFS (< -90)")
    print("VocalDesk P0 · 4/4 passed")
}

do {
    try run()
} catch {
    print("FAIL  \(error)")
    exit(EXIT_FAILURE)
}
