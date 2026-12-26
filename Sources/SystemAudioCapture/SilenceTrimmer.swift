import AVFAudio
import Foundation
import VocalDeskCore

/// Stereo-linked edge detection. A quiet passage inside a song is never cut.
struct SilenceTrimmer {
    private static let window = 480       // 10 ms at 48 kHz
    private static let preRoll = 1_920    // 40 ms
    private static let hold = 2_400       // 50 ms below threshold before closing
    private static let fadeIn = 720
    private static let fadeOut = 1_440

    private(set) var frames = 0
    private var first: Int?
    private var last = 0

    /// Feed complete windows, except for the final partial window. Compare
    /// mean squares on the louder channel so phase cancellation cannot hide an intro.
    mutating func analyze(_ left: UnsafeBufferPointer<Float>, _ right: UnsafeBufferPointer<Float>) {
        precondition(left.count == right.count)
        for base in stride(from: 0, to: left.count, by: Self.window) {
            let end = min(left.count, base + Self.window)
            var l = 0.0, r = 0.0
            var begin = end, finish = base
            for i in base..<end {
                let a = Double(left[i]), b = Double(right[i])
                l += a * a
                r += b * b
                if a != 0 || b != 0 {
                    begin = min(begin, i)
                    finish = i + 1
                }
            }
            // -60 dBFS RMS = 0.001 amplitude = 1e-6 power.
            if max(l, r) >= Double(end - base) * 1e-6 {
                if first == nil { first = frames + begin }
                last = frames + finish
            }
        }
        frames += left.count
    }

    var range: Range<Int> {
        // Preserve sub-threshold recordings rather than producing a zero-length file.
        guard let first else { return 0..<frames }
        return max(0, first - Self.preRoll)..<min(frames, last + Self.hold)
    }

    /// Half-cosines reach zero with zero slope. Short takes can have overlapping ramps.
    static func gain(at index: Int, length: Int) -> Float {
        func ramp(_ distance: Int, _ size: Int) -> Float {
            if distance >= size - 1 { return 1 }
            return Float(0.5 - 0.5 * cos(.pi * Double(distance) / Double(size - 1)))
        }
        return ramp(index, fadeIn) * ramp(length - 1 - index, fadeOut)
    }

    /// Two bounded-memory passes. Keep the original intact until the new CAF is closed.
    static func trim(at url: URL) throws -> CaptureResult {
        let input = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        let format = input.processingFormat
        guard format.sampleRate == Project.renderSampleRate, format.channelCount == 2,
              let block = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(window * 32)),
              let channels = block.floatChannelData else { throw AudioError.unsupportedFormat }
        var detector = SilenceTrimmer()
        while input.framePosition < input.length {
            try input.read(into: block, frameCount: AVAudioFrameCount(min(Int64(block.frameCapacity), input.length - input.framePosition)))
            let count = Int(block.frameLength)
            guard count > 0 else { throw AudioError.conversionFailed }
            detector.analyze(UnsafeBufferPointer(start: channels[0], count: count),
                             UnsafeBufferPointer(start: channels[1], count: count))
        }

        let keep = detector.range
        guard detector.first != nil else { return CaptureResult(url: url) }
        let temporary = url.deletingLastPathComponent().appendingPathComponent("\(UUID()).caf")
        defer { try? FileManager.default.removeItem(at: temporary) }
        let file = try AVAudioFile(forWriting: temporary, settings: input.fileFormat.settings,
                                   commonFormat: .pcmFormatFloat32, interleaved: false)
        input.framePosition = Int64(keep.lowerBound)
        var written = 0
        while written < keep.count {
            let count = min(Int(block.frameCapacity), keep.count - written)
            try input.read(into: block, frameCount: AVAudioFrameCount(count))
            guard block.frameLength == count else { throw AudioError.conversionFailed }
            if written < fadeIn || written + count > keep.count - fadeOut {
                for i in 0..<count {
                    let scale = gain(at: written + i, length: keep.count)
                    channels[0][i] *= scale
                    channels[1][i] *= scale
                }
            }
            try file.write(from: block)
            written += count
        }
        file.close()
        input.close()
        guard rename(temporary.path, url.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        return CaptureResult(url: url, leadingFramesRemoved: Int64(keep.lowerBound),
                             trailingFramesRemoved: Int64(detector.frames - keep.upperBound))
    }
}
