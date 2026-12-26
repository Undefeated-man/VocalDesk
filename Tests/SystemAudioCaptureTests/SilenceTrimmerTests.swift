import AVFAudio
import Foundation
import Testing
import VocalDeskCore
@testable import SystemAudioCapture

struct SilenceTrimmerTests {
    private func trimmed(_ left: [Float], _ right: [Float]) throws -> (CaptureResult, StereoBuffer) {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).caf")
        defer { try? FileManager.default.removeItem(at: url) }
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(left.count)))
        buffer.frameLength = buffer.frameCapacity
        let channels = try #require(buffer.floatChannelData)
        channels[0].update(from: left, count: left.count)
        channels[1].update(from: right, count: right.count)
        let disk = try #require(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000,
                                              channels: 2, interleaved: true))
        let file = try AVAudioFile(forWriting: url, settings: disk.settings)
        try file.write(from: buffer)
        file.close()
        let result = try SilenceTrimmer.trim(at: url)
        let output = try AVAudioFile(forReading: result.url)
        #expect(output.fileFormat.commonFormat == .pcmFormatFloat32)
        #expect(output.fileFormat.channelCount == 2)
        #expect(output.fileFormat.sampleRate == 48_000)
        return (result, try AudioImporter().readCache(at: result.url))
    }

    @Test func trimsBothEdgesKeepsFortyMillisecondsAndInternalPauses() throws {
        let silence = [Float](repeating: 0, count: 9_637)
        let sound = [Float](repeating: 0.2, count: 12_000)
        let input = silence + sound + silence + sound + silence
        let (result, output) = try trimmed(input, input.map { -$0 })
        #expect(result.leadingFramesRemoved == Int64(silence.count - 1_920))
        #expect(result.trailingFramesRemoved == Int64(silence.count - 2_400))
        #expect(output.frameCount == 1_920 + sound.count * 2 + silence.count + 2_400)
        #expect(output.left.firstIndex(where: { $0 != 0 }) == 1_920)
        #expect(output.left[1_920 + sound.count + 200] == 0)
        #expect(output.right[1_920 + sound.count + silence.count] == -0.2)
    }

    @Test func fadesAreSmoothStereoLinkedAndReachZero() throws {
        let input = [Float](repeating: 1, count: 16_321)
        let (_, output) = try trimmed(input, input.map { -$0 })
        let signal = output.left
        #expect(signal.first == 0 && signal.last == 0)
        #expect(signal[719] == 1 && signal[signal.count - 1_440] == 1)
        #expect(abs(signal[360] - 0.5) < 0.002)
        #expect(abs(signal[signal.count - 720] - 0.5) < 0.002)
        #expect(zip(signal, signal.dropFirst()).allSatisfy { abs($0 - $1) < 0.0023 })
        #expect(zip(output.left, output.right).allSatisfy { $0 == -$1 })
    }

    @Test func allSilenceAndVeryShortTakesRemainValid() throws {
        let zeros = [Float](repeating: 0, count: 57_601)
        let (result, silent) = try trimmed(zeros, zeros)
        #expect(result.leadingFramesRemoved == 0 && result.trailingFramesRemoved == 0)
        #expect(silent.left == zeros && silent.right == zeros)
        let (_, short) = try trimmed([1, 1, 1], [1, 1, 1])
        #expect(short.frameCount == 3 && short.left[0] == 0 && short.left[2] == 0)
        #expect(short.left[1].isFinite)
    }

    @Test func quietOneSidedIntroAndOutroArePreserved() throws {
        let silence = [Float](repeating: 0, count: 9_600)
        let quiet = [Float](repeating: 0.0011, count: 7_200)
        let music = [Float](repeating: 0.25, count: 4_800)
        let right = silence + quiet + music + quiet + silence
        let (_, output) = try trimmed(Array(repeating: 0, count: right.count), right)
        #expect(output.right[1_920] == quiet[0])
        #expect(output.right[1_920 + quiet.count] == music[0])
        #expect(output.right[output.frameCount - 2_401] == quiet[0])
        #expect(output.left.allSatisfy { $0 == 0 })
    }
}
