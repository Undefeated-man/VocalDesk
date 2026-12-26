import Foundation
import VocalDeskCore

enum LoopbackTest {
    // Two low-level 20 ms sweeps. Leave enough separation to check each
    // response independently and reject a spurious peak or a route change.
    static let starts = [16_800, 38_400]
    static let sweep: [Float] = (0..<960).map { i in
        let t = Double(i) / Project.renderSampleRate
        let envelope = sin(.pi * Double(i) / 960)
        return Float(0.16 * envelope * sin(2 * .pi * (650 * t + 100_000 * t * t)))
    }

    static func signal() -> StereoBuffer {
        var samples = [Float](repeating: 0, count: 57_600)
        for start in starts { samples.replaceSubrange(start..<(start + sweep.count), with: sweep) }
        return StereoBuffer(mono: samples)
    }

    static func measure(_ buffer: StereoBuffer) -> Int64? {
        for channel in [buffer.left, buffer.right] {
            var delays: [Int64] = []
            for start in starts {
                guard channel.count >= start + 12_000 else { return nil }
                let input = Array(channel[start..<(start + 12_000)])
                guard let lag = LoopbackCalibrator.measureRoundTripLatencyFrames(
                    referenceClick: sweep, recordedSignal: input), lag <= 9_600 else { break }
                let region = input[Int(lag)..<(Int(lag) + sweep.count)]
                let energy = region.reduce(Float.zero) { $0 + $1 * $1 }
                let reference = sweep.reduce(Float.zero) { $0 + $1 * $1 }
                let dot = zip(region, sweep).reduce(Float.zero) { $0 + $1.0 * $1.1 }
                guard energy > 0.0001, abs(dot) > 0.45 * sqrt(energy * reference) else { break }
                delays.append(lag)
            }
            if delays.count == 2, abs(delays[0] - delays[1]) <= 72 {
                return (delays[0] + delays[1]) / 2
            }
        }
        return nil
    }

    @MainActor static func run() async throws -> CalibrationProfile? {
        try await MicrophoneAccess.request()
        try Task.checkCancellation()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).caf")
        let source = UUID()
        let reference = signal()
        let clip = Clip(sourceID: source, lengthFrames: Int64(reference.frameCount))
        let track = Track(name: "回环校准", clips: [clip])
        let graph = try AudioGraphController(snapshot: RenderSnapshot(
            project: Project(tracks: [track]), sources: [source: reference]))
        defer {
            graph.stop()
            try? FileManager.default.removeItem(at: url)
        }
        try graph.startRecording(to: url, at: 0)
        try await Task.sleep(for: .milliseconds(1350))
        guard graph.isRecording, let input = graph.deviceSelection.input, let output = graph.deviceSelection.output
        else { throw AudioError.inputUnavailable }
        try graph.stopRecording()
        graph.stop()
        let latency = try await Task.detached {
            measure(try AudioImporter().readCache(at: url))
        }.value
        guard let latency else { return nil }
        return CalibrationProfile(inputUID: input.uid, outputUID: output.uid, roundTripLatencyFrames: latency)
    }
}

extension WorkspaceViewModel {
    func showCalibration(on id: UUID) {
        guard canEdit else { return }
        if playing { togglePlayback() }
        Task { await refreshDevices() }
        calibrationID = id
    }

    func applyCalibration(_ profile: CalibrationProfile) {
        guard let id = calibrationID else { return }
        do {
            let route = try DeviceGuard.current()
            guard profile.inputUID == route.input?.uid, profile.outputUID == route.output?.uid else {
                throw AudioError.inputUnavailable
            }
            try CalibrationProfileStore().save(profile)
            calibrationID = nil
            setLatency(-Double(profile.roundTripLatencyFrames) * 1000 / Project.renderSampleRate, on: id)
        } catch {
            calibrationID = nil
            report(error)
        }
    }
}
