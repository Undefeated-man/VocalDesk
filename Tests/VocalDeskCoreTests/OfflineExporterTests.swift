import AVFAudio
import Foundation
import Testing
import VocalDeskCore

@MainActor @Suite(.serialized)
struct OfflineExporterTests {
    @Test func exportNeverIncludesClickOrCountIn() throws {
        try withAudioFolder { directory in
            let id = UUID()
            let track = Track(name: "Silence", clips: [Clip(sourceID: id, lengthFrames: 48_001)])
            let project = Project(isMetronomeEnabled: true, countInBars: 2, tracks: [track])
            let source = StereoBuffer(mono: Array(repeating: 0, count: 48_001))
            let plan = RenderSnapshot(project: project, sources: [id: source])
            #expect(render(TimelineRenderer(snapshot: plan), count: 1).left[0] > 0)
            let url = directory.appendingPathComponent("no-click.wav")
            let count = try OfflineExporter().export(snapshot: plan, to: url)
            #expect(count == 48_001)
            #expect(try AudioImporter().readCache(at: url) == source)
        }
    }

    @Test func manualRenderingNullsAgainstTimeline() throws {
        try withAudioFolder { directory in
            let id = UUID()
            let samples = (0..<10_000).map { Float(sin(Double($0) * 0.14)) * 0.3 }
            let source = StereoBuffer(left: samples, right: samples.map { -$0 * 0.5 })
            let backing = Track(name: "Backing", role: .backing, clips: [
                Clip(sourceID: id, lengthFrames: 6100, timelineStartFrame: 111, fadeInFrames: 77),
                Clip(sourceID: id, srcStartFrame: 29, lengthFrames: 5000, timelineStartFrame: 4020,
                     fadeOutFrames: 298, gain: 0.4),
            ], volume: 0.75, pan: -0.4)
            let vocal = Track(name: "Vocal", clips: [
                Clip(sourceID: id, lengthFrames: 8300, timelineStartFrame: 181, gain: 0.7),
            ], pan: 0.2, latencyOffsetMs: -2)
            let plan = snapshot([backing, vocal], [id: source])
            let url = directory.appendingPathComponent("null.wav")
            let written = try OfflineExporter().export(snapshot: plan, to: url)
            #expect(written == 9020)
            let file = try AVAudioFile(forReading: url)
            #expect(file.length == written)
            #expect(file.fileFormat.commonFormat == .pcmFormatFloat32)
            #expect(file.fileFormat.channelCount == 2 && file.fileFormat.sampleRate == 48_000)
            let actual = try AudioImporter().readCache(at: url)
            let reference = render(TimelineRenderer(snapshot: plan), count: Int(written))
            try #require(actual.frameCount == reference.frameCount)
            var energy = 0.0
            for i in 0..<actual.frameCount {
                let l = Double(actual.left[i] - reference.left[i])
                let r = Double(actual.right[i] - reference.right[i])
                energy += l * l + r * r
            }
            #expect(10 * log10(energy / Double(2 * written)) < -90)
        }
    }

    @Test func stereoLimiterAndExplicitTail() throws {
        try withAudioFolder { directory in
            let id = UUID()
            let track = Track(name: "Hot", clips: [Clip(sourceID: id, lengthFrames: 4)])
            let signal = StereoBuffer(left: [0.1, 0.9, 1.6, -2], right: [0, 0, 0.8, -1])
            let url = directory.appendingPathComponent("limited.wav")
            let frames = try OfflineExporter().export(
                snapshot: snapshot([track], [id: signal]), to: url, tailFrames: 123)
            #expect(frames == 127)
            let result = try AudioImporter().readCache(at: url)
            try #require(result.frameCount == 127)
            #expect(abs(result.left[1] - 0.9) < 1e-6)
            #expect(abs(result.left[2]) > 0.95)
            #expect(result.left.allSatisfy { abs($0) <= 1.000001 })
            #expect(abs(result.left[2] - 2 * result.right[2]) < 1e-6)
            #expect(result.left.dropFirst(4).allSatisfy { $0 == 0 })
        }
    }

    @Test func wetExportContinuesAfterSourceEnds() throws {
        try withAudioFolder { directory in
            let id = UUID()
            let source = StereoBuffer(mono: Array(repeating: Float(0.4), count: 64))
            let track = Track(name: "Wet", clips: [Clip(sourceID: id, lengthFrames: 64)],
                              fxState: VocalFXState(reverb: .init(mix: 0.7)))
            let url = directory.appendingPathComponent("reverb.wav")
            let count = try OfflineExporter().export(snapshot: snapshot([track], [id: source]), to: url)
            #expect(count == 96_064)
            let result = try AudioImporter().readCache(at: url)
            #expect(result.left.dropFirst(64).contains { abs($0) > 0.00001 })
        }
    }

    @Test func bounceReplacesClipsWithoutApplyingTrackControlsTwice() throws {
        try withAudioFolder { directory in
            let id = UUID()
            let source = StereoBuffer(mono: Array(repeating: 0.8, count: 200))
            var track = Track(name: "Lead", clips: [
                Clip(sourceID: id, lengthFrames: 200, timelineStartFrame: 1024, gain: 1.5),
                Clip(sourceID: id, lengthFrames: 180, timelineStartFrame: 1190, fadeOutFrames: 40),
            ], volume: 0.5, pan: -0.25, latencyOffsetMs: -1)
            let original = snapshot([track], [id: source])
            let result = try OfflineExporter().bounceTrack(id: track.id, snapshot: original, into: directory)
            #expect(result.clip.timelineStartFrame == 1024)
            #expect(result.clip.lengthFrames == 346 && result.clip.sourceID == result.audio.asset.id)
            #expect((result.audio.buffer.left.max() ?? 0) > 1)
            track.clips = [result.clip]
            let replaced = snapshot([track], [result.audio.asset.id: result.audio.buffer])
            let a = render(TimelineRenderer(snapshot: original), count: 1500)
            let b = render(TimelineRenderer(snapshot: replaced), count: 1500)
            #expect(zip(a.left, b.left).allSatisfy { abs($0 - $1) < 1e-6 })
            #expect(zip(a.right, b.right).allSatisfy { abs($0 - $1) < 1e-6 })
        }
    }
}
