import AVFAudio
import Foundation
import Testing
import VocalDeskCore
@testable import SystemAudioCapture

struct CapturePipelineTests {
    @Test func zeroDetectorUsesInputRateAndClearsOnAnySignal() {
        let levels = CaptureLevels(sampleRate: 44_100)
        levels.observe(peak: 0, frames: 52_920)
        #expect(levels.notice == nil)
        levels.observe(peak: 0, frames: 1)
        #expect(levels.notice?.contains("仅系统音频录制") == true)
        levels.observe(peak: 0.0000001, frames: 1)
        #expect(levels.notice == nil && levels.peak > 0)
        levels.observe(peak: 0, frames: 60_000)
        #expect(levels.notice == nil)
    }

    @Test func activeHelpersAppearOnceUnderParentAndSelfIsExcluded() throws {
        typealias Scanner = ProcessAudioScanner
        let app = Scanner.Application(pid: 2, bundleID: "com.example.music", name: "QQ音乐", path: "/Music.app")
        let helper = Scanner.Application(pid: 3, bundleID: "com.example.helper", name: "Helper",
                                         path: "/Music.app/Contents/Helpers/Player.app")
        let processes: [Scanner.Process] = [
            .init(objectID: 10, pid: 1, bundleID: "own", path: nil, active: true),
            .init(objectID: 11, pid: 2, bundleID: app.bundleID, path: app.path, active: false),
            .init(objectID: 12, pid: 3, bundleID: helper.bundleID, path: helper.path, active: true),
            .init(objectID: 13, pid: 4, bundleID: "com.example.music.Renderer", path: nil, active: true),
            .init(objectID: 14, pid: 5, bundleID: "com.example.musicbox", path: nil, active: false)
        ]
        let entries = Scanner.group(processes, apps: [app, helper], excluding: 1)
        #expect(entries.count == 3)
        let first = try #require(entries.first)
        #expect(first.target.isActive && first.target.displayName == "QQ音乐")
        #expect(first.target.detail == "正在出声")
        #expect(first.processObjectIDs == [11, 12, 13])
        #expect(entries[1].target == Scanner.allSystemOutput)
        #expect(entries[2].processObjectIDs == [14])
        #expect(Scanner.group([], apps: [], excluding: 1).map(\.target) == [Scanner.allSystemOutput])
    }

    @Test func interleavedStereoDrainsAndResamplesWithoutSwappingChannels() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).caf")
        defer { try? FileManager.default.removeItem(at: url) }
        let format = try #require(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 44_100,
                                                channels: 2, interleaved: true))
        let input = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 11_025))
        input.frameLength = input.frameCapacity
        let samples = try #require(input.floatChannelData)[0]
        for frame in 0..<Int(input.frameLength) {
            samples[2 * frame] = 0.125
            samples[2 * frame + 1] = -0.625
        }
        let levels = CaptureLevels(sampleRate: 44_100)
        let sink = try RecordingSink(format: format, url: url) { peak, frames in
            levels.observe(peak: max(peak.left, peak.right), frames: frames)
        }
        sink.receive(input.audioBufferList, frames: Int(input.frameLength))
        try sink.finish()
        let output = try AudioImporter().readCache(at: url)
        #expect(abs(output.frameCount - 12_000) <= 1)
        #expect(abs(output.left[6_000] - 0.125) < 0.001)
        #expect(abs(output.right[6_000] + 0.625) < 0.001)
        #expect(levels.peak == 0.625)
    }
}
