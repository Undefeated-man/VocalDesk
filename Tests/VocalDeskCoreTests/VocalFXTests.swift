import AudioToolbox
import AVFAudio
import Foundation
import Testing
@testable import VocalDeskCore

struct VocalFXTests {
    @Test func flatBypassAndZeroGain() {
        let bands: [EQBandSettings] = [
            .init(frequency: 150, filterType: .lowShelf),
            .init(frequency: 300, q: 8),
            .init(frequency: 90, isEnabled: false, filterType: .highPass),
            .init(frequency: 9_000, q: 0.3, filterType: .highShelf)
        ]
        let response = BiquadFrequencyResponse(bands: bands)
        for f in [20.0, 90, 150, 300, 1_500, 9_000, 20_000] {
            #expect(abs(response.magnitudeDb(at: f)) < 1e-8)
        }
    }

    @Test func parametricCenterAndInverseCascade() {
        for frequency: Float in [20, 280, 3_500, 20_000] {
            let boost = EQBandSettings(frequency: frequency, gainDb: 9, q: 3.5)
            let cut = EQBandSettings(frequency: frequency, gainDb: -9, q: 3.5)
            for band in [boost, cut] {
                let value = BiquadFrequencyResponse(bands: [band]).magnitudeDb(at: Double(frequency))
                #expect(abs(value - Double(band.gainDb)) < 1e-7)
            }
            let both = BiquadFrequencyResponse(bands: [boost, cut])
            #expect(abs(both.magnitudeDb(at: Double(frequency) * 0.95)) < 1e-7)
        }
    }

    @Test func highPassCornerAndShelfMidpoints() {
        let hp = EQBandSettings(frequency: 90, q: sqrt(0.5), filterType: .highPass)
        let highPass = BiquadFrequencyResponse(bands: [hp])
        #expect(abs(highPass.magnitudeDb(at: 90) + 3.0103) < 0.0001)
        #expect(highPass.magnitudeDb(at: 20) < -25)
        #expect(abs(highPass.magnitudeDb(at: 10_000)) < 0.001)
        for type in [EQFilterType.lowShelf, .highShelf] {
            let band = EQBandSettings(frequency: 1_000, gainDb: 8, q: sqrt(0.5), filterType: type)
            let shelf = BiquadFrequencyResponse(bands: [band])
            #expect(abs(shelf.magnitudeDb(at: 1_000) - 4) < 1e-8)
            #expect(abs(shelf.magnitudeDb(at: type == .lowShelf ? 20 : 20_000) - 8) < 0.001)
            #expect(abs(shelf.magnitudeDb(at: type == .lowShelf ? 20_000 : 20)) < 0.001)
        }
    }

    @Test func distinctCompletePresets() {
        let states = VocalFXPreset.builtIns.map(\.state)
        #expect(states.map(\.presetID) == [.dry, .clear, .ktv, .studio, .bathroom])
        #expect(states.allSatisfy { VocalFXState(presetID: $0.presetID) == $0 })
        #expect(states.map(\.reverb.wetDryMix) == [0, 14, 38, 16, 52])
        #expect(states.map(\.reverb.spaceSize) == [0, 24, 68, 28, 82])
        #expect(states.map(\.reverb.preDelayMs) == [0, 14, 28, 12, 18])
        #expect(states.map(\.reverb.brightness) == [50, 82, 72, 58, 85])
        #expect(states.map(\.reverb.isEnabled) == [false, true, true, true, true])
        #expect(states.allSatisfy { $0.eqBands.count == 4 })
        #expect(states.map { $0.eqBands[2].gainDb } == [0, 3, 2.5, 1.75, 2])
        let dry = VocalFXPreset.dry.state
        #expect(!dry.gate.isEnabled && !dry.compressor.isEnabled && !dry.eqBands.contains(where: \.isEnabled))
        let ktv = VocalFXPreset.ktv.state
        #expect(ktv.eqBands[2].frequency == 3_500 && ktv.eqBands[3].frequency == 10_000)
        #expect(ktv.eqBands[3].gainDb == 2 && ktv.eqBands[3].filterType == .highShelf)
        let studio = VocalFXPreset.studio.state
        #expect(studio.gate.isEnabled && studio.compressor.isEnabled && ktv.compressor.isEnabled)
        #expect(studio.compressor.headRoomDb < ktv.compressor.headRoomDb)
        #expect(studio.eqBands[0].frequency == 90 && studio.eqBands[0].filterType == .highPass)
        #expect(studio.eqBands[1].gainDb < 0 && VocalFXPreset.bathroom.state.eqBands[3].gainDb == 3)
    }

    @Test func legacyPackageAndModifiedPresetRoundTrip() throws {
        try withAudioFolder { folder in
            let package = folder.appendingPathComponent("Legacy.vocaldesk")
            let store = ProjectPersistence()
            try store.save(.makeDefaultVocalStudio(), to: package)
            let manifest = package.appendingPathComponent("project.json")
            var json = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: manifest)) as? [String: Any])
            var project = try #require(json["project"] as? [String: Any])
            var tracks = try #require(project["tracks"] as? [[String: Any]])
            tracks[0].removeValue(forKey: "fxState")
            tracks[1]["fxState"] = [
                "presetName": "Dry", "reverb": ["mix": 0.7],
                "gate": ["isEnabled": true, "thresholdDB": -53, "releaseMs": 150],
                "compressor": ["thresholdDB": -21, "ratio": 3, "attackMs": 12, "releaseMs": 125],
                "eqBands": [["frequencyHz": 220, "gainDB": -3, "q": 1.5]]
            ]
            project["tracks"] = tracks
            json["project"] = project
            try JSONSerialization.data(withJSONObject: json).write(to: manifest)
            var loaded = try store.load(from: package).project
            #expect(loaded.tracks[0].fxState == VocalFXPreset.dry.state)
            let old = loaded.tracks[1].fxState
            #expect(old.presetID == .custom && old.reverb.isEnabled && old.reverb.wetDryMix == 70)
            #expect(old.gate.thresholdDb == -53 && old.gate.isEnabled && old.gate.releaseMs == 150)
            #expect(old.compressor.thresholdDb == -21 && old.compressor.headRoomDb == 7)
            #expect(old.compressor.attackSec == 0.012 && old.compressor.releaseSec == 0.125)
            #expect(old.eqBands.count == 4 && old.eqBands[0].frequency == 220 && old.eqBands[0].gainDb == -3)
            loaded.tracks[0].fxState = VocalFXPreset.ktv.state
            loaded.tracks[0].fxState.eqBands[1].q = 2.2
            loaded.tracks[0].fxState.reverb.spaceSize = 45
            #expect(loaded.tracks[0].fxState.modifiedFrom == .ktv)
            try store.save(loaded, to: package)
            #expect(try store.load(from: package).project == loaded)
        }
    }

    @Test func partialAndOutOfRangeValuesAreNormalized() throws {
        let json = """
        {"gate":{"thresholdDb":-102},"compressor":{"headRoomDb":0,"makeupGainDb":25},
         "reverb":{"wetDryMix":125,"preDelayMs":-1,"brightness":105},
         "eqBands":[{"frequency":2,"q":16,"gainDb":-25}]}
        """
        var fx = try JSONDecoder().decode(VocalFXState.self, from: Data(json.utf8))
        #expect(fx.gate.thresholdDb == -70 && fx.compressor.headRoomDb == 0.1 && fx.compressor.makeupGainDb == 18)
        #expect(fx.reverb.wetDryMix == 100 && fx.reverb.preDelayMs == 0 && fx.reverb.brightness == 100)
        #expect(fx.eqBands.count == 4 && fx.eqBands[0] == .init(frequency: 20, gainDb: -12, q: 8))
        fx.eqBands.append(.init(frequency: 2_000))
        fx.eqBands[0].q = 0
        fx.reverb.spaceSize = -1
        fx.compressor.thresholdDb = 10
        #expect(fx.eqBands.count == 4 && fx.eqBands[0].q == 0.3)
        #expect(fx.reverb.spaceSize == 0 && fx.compressor.thresholdDb == 0)
        let p2 = #"{"presetName":"Dry","eqBands":[],"compressor":{"ratio":3},"gate":{},"reverb":{"mix":0}}"#
        #expect(try JSONDecoder().decode(VocalFXState.self, from: Data(p2.utf8)) == .init())
    }

    @Test func gateAttenuatesNoiseAndOpensSmoothlyForEitherChannel() {
        let gate = NoiseGateDSP()
        let settings = NoiseGateSettings(isEnabled: true, thresholdDb: -40, attackMs: 2,
                                         releaseMs: 30, reductionDb: 40)
        let parameters = NoiseGateDSP.Parameters(settings)
        let noise: Float = 0.001
        var left = [Float](repeating: noise, count: 24_000)
        var right = left
        for i in 4_000..<8_000 { right[i] = 0.4 }
        gate.process(left: &left, right: &right, frames: 24_000, parameters: parameters)
        #expect(abs(left[3_999] - 0.00001) < 1e-7)
        #expect(right[4_000] > 0 && right[4_000] < 0.02)
        #expect(abs(right[7_999] - 0.4) < 0.0001 && abs(left[7_999] - noise) < 1e-7)
        #expect(left[8_000] > 0.00099)
        #expect(left[23_999] < 0.000011)
        let largestStep = zip(left, left.dropFirst()).reduce(Float(0)) { max($0, abs($1.0 - $1.1)) }
        #expect(largestStep < noise * 0.02)
        gate.reset()
        var bypassL: [Float] = [0.1, noise, 0.4]
        var bypassR = bypassL
        gate.process(left: &bypassL, right: &bypassR, frames: 3, parameters: .init(.init()))
        #expect(bypassL == [0.1, noise, 0.4] && bypassR == bypassL)
    }

    @Test func loweringTrackFaderDoesNotCloseGateEarlier() throws {
        let id = UUID()
        let voice = [Float](repeating: 0.02, count: 8_000)
        let noise = [Float](repeating: 0.001, count: 12_000)
        let source = StereoBuffer(mono: voice + noise)
        let gate = NoiseGateSettings(isEnabled: true, thresholdDb: -40, releaseMs: 20, reductionDb: 40)
        let track = Track(name: "Voice", clips: [.init(sourceID: id, lengthFrames: Int64(source.frameCount))],
                          fxState: .init(gate: gate))
        let plan = snapshot([track], [id: source])
        func gated(_ snapshot: RenderSnapshot) -> StereoBuffer {
            var left = [Float](repeating: 0, count: source.frameCount)
            var right = left
            TimelineRenderer(snapshot: snapshot).renderSource(
                id: track.id, gate: NoiseGateDSP(), startFrame: 0, frameCount: source.frameCount,
                left: &left, right: &right, countInTo: nil)
            return StereoBuffer(left: left, right: right)
        }

        // The voice is above -40 dBFS at the gate, below it after a -20 dB fader move.
        let reference = gated(plan)
        #expect(reference.left[7_999] == 0.02 && reference.left[19_999] < 0.000011)
        let lowered = try plan.updatingMixer(trackID: track.id, volume: 0.1)
        #expect(gated(lowered) == reference)
        #expect(gated(try lowered.updatingMixer(trackID: track.id, volume: 0, pan: 1)) == reference)
        #expect(gated(try lowered.updatingMixer(trackID: track.id, isMuted: true)).left.allSatisfy { $0 == 0 })
    }

    @Test func renderCallbackPicksUpGateEditsWithoutLosingHistory() throws {
        let id = UUID()
        let track = Track(name: "Test", clips: [.init(sourceID: id, lengthFrames: 24_000)])
        let source = StereoBuffer(mono: Array(repeating: 0.001, count: 24_000))
        let renderer = TimelineRenderer(snapshot: snapshot([track], [id: source]))
        let gate = NoiseGateDSP()
        func block(_ start: Int64, _ count: Int) -> [Float] {
            var l = [Float](repeating: 0, count: count)
            var r = l
            renderer.renderSource(id: track.id, gate: gate, startFrame: start, frameCount: count,
                                  left: &l, right: &r, countInTo: nil)
            return l
        }
        #expect(block(0, 257)[0] == 0.001)
        var fx = track.fxState
        fx.gate = NoiseGateSettings(isEnabled: true, thresholdDb: -40, releaseMs: 20, reductionDb: 30)
        renderer.replaceSnapshot(try renderer.snapshot.updatingMixer(trackID: track.id, fxState: fx))
        let first = block(257, 256)
        let second = block(513, 12_000)
        #expect(first[0] > 0.00099)
        #expect(abs(first[255] - second[0]) < 0.000002)
        #expect(abs(second[11_999] - 0.00003162) < 1e-7)
        renderer.replaceSnapshot(try renderer.snapshot.updatingMixer(trackID: track.id, fxState: .init()))
        let bypass = block(12_513, 2_000)
        #expect(bypass[0] < 0.00005 && bypass[1_999] == 0.001)
    }

    @Test func spatialControlsAndTailRespectAudibleTracks() throws {
        let sizes: [Float] = [0, 28, 50, 68, 82, 100]
        #expect(sizes.map(VocalFXChain.room) == [.smallRoom, .mediumRoom, .mediumHall,
                                                .largeHall, .cathedral, .cathedral])
        var space = VocalFXPreset.ktv.state.reverb
        let original = VocalFXChain.levels(for: space)
        space.spaceSize += 5
        let larger = VocalFXChain.levels(for: space)
        #expect(original.dry == larger.dry && larger.wet > original.wet)
        space.wetDryMix = 100
        #expect(VocalFXChain.levels(for: space).dry == 0)
        space.wetDryMix = 0
        #expect(VocalFXChain.levels(for: space) == (1, 0))
        let id = UUID()
        var wet = Track(name: "Wet", clips: [.init(sourceID: id, lengthFrames: 8)], fxState: VocalFXPreset.ktv.state)
        let dry = Track(name: "Dry", clips: wet.clips)
        let source = StereoBuffer(mono: [Float](repeating: 0.1, count: 8))
        let plan = snapshot([wet, dry], [id: source])
        #expect(plan.reverbTailFrames == 96_000)
        #expect(try plan.updatingMixer(trackID: wet.id, isMuted: true).reverbTailFrames == 0)
        #expect(try plan.updatingMixer(trackID: wet.id, volume: 0).reverbTailFrames == 0)
        #expect(try plan.updatingMixer(trackID: dry.id, isSolo: true).reverbTailFrames == 0)
        #expect(snapshot([wet], [:]).reverbTailFrames == 0)
        wet.fxState.reverb.isEnabled = false
        #expect(snapshot([wet], [id: source]).reverbTailFrames == 0)
        wet.fxState.reverb = space
        #expect(snapshot([wet], [id: source]).reverbTailFrames == 0)
    }
}

/// Runs on a host with Apple's AU and codec registry available, without opening a device.
@MainActor @Suite(.serialized)
struct VocalFXRenderTests {
    @Test func m4aDecodesAsStereoAACWithAnAudibleTail() throws {
        try withAudioFolder { folder in
            let id = UUID()
            let samples = (0..<24_117).map { Float(sin(Double($0) * 0.06)) * 0.2 }
            let track = Track(name: "KTV", clips: [.init(sourceID: id, lengthFrames: Int64(samples.count))],
                              fxState: VocalFXPreset.ktv.state)
            let plan = snapshot([track], [id: StereoBuffer(mono: samples)])
            let url = folder.appendingPathComponent("混音.m4a")
            let frames = try OfflineExporter().export(snapshot: plan, to: url, format: .m4a)
            #expect(frames > plan.endFrame && frames <= plan.endFrame + 384_000)
            let file = try AVAudioFile(forReading: url)
            #expect(file.fileFormat.streamDescription.pointee.mFormatID == kAudioFormatMPEG4AAC)
            #expect(file.fileFormat.sampleRate == 48_000 && file.fileFormat.channelCount == 2)
            let decoded = try AudioImporter().readCache(at: url)
            #expect(abs(Int64(decoded.frameCount) - frames) <= 3_072)
            #expect(decoded.left.contains { abs($0) > 0.01 } && decoded.right.contains { abs($0) > 0.01 })
            #expect(decoded.left.dropFirst(samples.count + 4_096).contains { abs($0) > 0.00001 })
        }
    }

    @Test func stemPrintsWetPathAndClipConsolidationStaysDry() throws {
        try withAudioFolder { folder in
            let id = UUID()
            let source = StereoBuffer(mono: Array(repeating: Float(0.4), count: 64))
            let space = ReverbSettings(isEnabled: true, wetDryMix: 100, spaceSize: 60, preDelayMs: 60, brightness: 80)
            let track = Track(name: "Wet", clips: [.init(sourceID: id, lengthFrames: 64, timelineStartFrame: 70)],
                              fxState: .init(reverb: space))
            let plan = snapshot([track], [id: source])
            let exporter = OfflineExporter()
            let stem = try exporter.bounceTrack(id: track.id, snapshot: plan, into: folder)
            #expect(stem.clip.timelineStartFrame == 70)
            #expect(stem.clip.lengthFrames > 64 && stem.clip.lengthFrames <= 384_064)
            #expect(stem.audio.buffer.left.prefix(2_000).allSatisfy { abs($0) < 0.00001 })
            #expect(stem.audio.buffer.left.dropFirst(2_000).contains { abs($0) > 0.00001 })
            #expect(stem.audio.buffer.left.last == 0)
            let merged = try exporter.bounceTrack(id: track.id, snapshot: plan, into: folder, includeEffects: false)
            #expect(merged.audio.buffer == source)
        }
    }

    @Test func runningGraphAppliesEditsWithoutRestartingOrAdvancingTwice() throws {
        let id = UUID()
        let samples = (0..<20_480).map { Float(sin(2 * Double.pi * Double($0) / 48)) * 0.1 }
        let track = Track(name: "Tone", clips: [.init(sourceID: id, lengthFrames: Int64(samples.count))])
        let plan = snapshot([track], [id: StereoBuffer(mono: samples)])
        let graph = try PlaybackGraph(snapshot: plan, start: 0, offline: true)
        let buffer = try ProjectPCM.makeBuffer()
        graph.engine.prepare()
        try graph.engine.start()
        defer { graph.engine.stop() }
        func renderBlock() throws -> Float {
            try #require(graph.engine.renderOffline(4_096, to: buffer) == .success)
            let channel = try #require(buffer.floatChannelData?[0])
            return (3_000..<4_096).reduce(Float(0)) { max($0, abs(channel[$1])) }
        }
        let dry = try renderBlock()
        #expect(abs(dry - 0.1) < 0.0001 && graph.frame == 4_096)
        let gate = NoiseGateSettings(isEnabled: true, thresholdDb: -32, releaseMs: 10, reductionDb: 40)
        try graph.update(plan.updatingMixer(trackID: track.id, volume: 0.1, pan: 0.25, fxState: .init(gate: gate)))
        let quiet = try renderBlock()
        #expect(abs(quiet - dry * 0.1 * 0.75) < 0.0001)
        var edited = track.fxState
        edited.eqBands[1] = .init(frequency: 1_000, gainDb: -9)
        try graph.update(plan.updatingMixer(trackID: track.id, fxState: edited))
        let cut = try renderBlock()
        #expect(cut < dry * 0.5 && cut > 0.02)
        edited.compressor = .init(isEnabled: true, thresholdDb: 0, makeupGainDb: 6)
        try graph.update(plan.updatingMixer(trackID: track.id, fxState: edited))
        let lifted = try renderBlock()
        #expect(lifted > cut * 1.5)
        try graph.update(plan.updatingMixer(trackID: track.id, fxState: VocalFXPreset.studio.state))
        #expect(graph.engine.isRunning && graph.frame == 16_384)
        #expect(try renderBlock() > 0.01)
    }
}
