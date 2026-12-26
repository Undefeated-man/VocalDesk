import AVFAudio
import CoreAudio
import Foundation
import Testing
@testable import VocalDeskCore

@Test func liveMixerPublishesAllSoloGainsWithoutEditingClips() throws {
    let id = UUID()
    let clip = Clip(sourceID: id, lengthFrames: 2)
    let a = Track(name: "A", clips: [clip])
    let b = Track(name: "B", clips: [clip])
    let original = snapshot([a, b], [id: StereoBuffer(mono: [1, 0.25])])
    let renderer = TimelineRenderer(snapshot: original)
    renderer.replaceSnapshot(try original.updatingMixer(trackID: a.id, isSolo: true, volume: 0.5, pan: 0.25))
    #expect(render(renderer, count: 2) == StereoBuffer(left: [0.375, 0.09375], right: [0.5, 0.125]))
    #expect(render(renderer, count: 2, trackID: b.id) == StereoBuffer(mono: [0, 0]))
    renderer.replaceSnapshot(try renderer.snapshot.updatingMixer(trackID: a.id, isMuted: true, isSolo: false))
    #expect(render(renderer, count: 2) == original.sources[id])
    #expect(renderer.snapshot.endFrame == original.endFrame)
    #expect(renderer.snapshot.project.tracks.map(\.clips) == original.project.tracks.map(\.clips))
    #expect(throws: AudioError.missingTrack) { try original.updatingMixer(trackID: UUID()) }
}

@Test func atomicStereoPeakHasLinearAndDecibelReadouts() throws {
    let meter = PeakMeter()
    let block = try ProjectPCM.makeBuffer()
    block.frameLength = 2
    let data = try #require(block.floatChannelData)
    data[0][0] = 0.25
    data[0][1] = -0.5
    data[1][0] = -1.25
    data[1][1] = 0.5
    meter.update(block.audioBufferList, frames: 2)
    let pair = meter.value
    #expect(pair.left == 0.5 && pair.right == 1.25)
    #expect(abs(pair.leftDBFS + 6.0206) < 0.0001)
    #expect(abs(pair.rightDBFS - 1.9382) < 0.0001)
    meter.reset()
    #expect(meter.value == .silence)
    #expect(meter.value.leftDBFS == -.infinity)
}

@MainActor @Test func countInTrimsOnlyPreRollAndFlushesPartialInputBlock() throws {
    try withAudioFolder { folder in
        let url = folder.appendingPathComponent("punch.caf")
        let clock = PlaybackTiming()
        clock.reset(countInTo: 123_456)
        let sink = try RecordingSink(format: ProjectPCM.format, url: url, timing: clock)
        let block = try ProjectPCM.makeBuffer()
        block.frameLength = 960
        let data = try #require(block.floatChannelData)
        for index in 0..<960 {
            data[0][index] = Float(index) / 1024
            data[1][index] = -data[0][index]
        }
        let second = UInt64(AudioGetHostClockFrequency())
        sink.receive(block.audioBufferList, frames: 960, hostTime: second)
        var output = AudioTimeStamp()
        output.mFlags = .hostTimeValid
        output.mHostTime = second * 10
        clock.observeOutput(frame: 123_456 - 96_000, timestamp: output)
        // The downbeat is at t=12s. This block starts 10ms before it.
        let host = 12 * second - second / 100
        #expect(clock.inputPrefix(hostTime: host, frames: 960, sampleRate: 44_100) == 441)
        sink.receive(block.audioBufferList, frames: 960, hostTime: host)
        try sink.finish()
        #expect(sink.meter.value.left == 959.0 / 1024)
        #expect(sink.meter.value.right == 959.0 / 1024)
        let take = try AudioImporter().readCache(at: url)
        #expect(take.frameCount == 480)
        #expect(take.left.first == 480.0 / 1024 && take.right.last == -959.0 / 1024)
    }
}

/// Use the real bounded writer without opening a device or asking for permission.
private final class TestCapture: CaptureSourceProvider {
    let baselineLatencyFrames: Int64 = 0
    var sink: RecordingSink?
    var isRecording: Bool { sink != nil }
    var stops = 0

    func startRecording(to url: URL) throws {
        sink = try RecordingSink(format: ProjectPCM.format, url: url)
    }

    func stopRecording() throws {
        stops += 1
        defer { sink = nil }
        try sink?.finish()
    }
}

@MainActor @Test func deviceInterruptionFlushesOnceBeforeReportingTheTake() throws {
    try withAudioFolder { folder in
        let url = folder.appendingPathComponent("interrupted.caf")
        let capture = TestCapture()
        try capture.startRecording(to: url)
        let block = try ProjectPCM.makeBuffer()
        block.frameLength = 1
        block.floatChannelData![0][0] = 0.625
        block.floatChannelData![1][0] = -0.125
        capture.sink?.receive(block.audioBufferList, frames: 1)
        var intent = TransportIntent.recording(url)
        let event = intent.finishTake(using: capture, interrupted: true)
        guard case .recordingInterrupted(let saved, nil) = event else {
            Issue.record("Expected a finalized, interrupted take")
            return
        }
        #expect(saved == url && !capture.isRecording)
        #expect(try AudioImporter().readCache(at: saved) == StereoBuffer(left: [0.625], right: [-0.125]))
        #expect(intent == .stopped)
        #expect(intent.finishTake(using: capture, interrupted: true) == nil)
        intent = .playing
        #expect(intent.finishTake(using: capture, interrupted: true) == nil)
        #expect(intent == .playing)
        #expect(capture.stops == 1)
    }
}
