import Accelerate
import Foundation

public enum LoopbackCalibrator {
    /// Matched filter over all nonnegative lags, in samples at the supplied
    /// common rate. A reversed cable polarity still gives a valid peak.
    public static func measureRoundTripLatencyFrames(
        referenceClick: [Float], recordedSignal: [Float], sampleRate: Double = Project.renderSampleRate
    ) -> Int64? {
        guard sampleRate.isFinite, sampleRate > 0,
              let first = referenceClick.firstIndex(where: { $0 != 0 }),
              let last = referenceClick.lastIndex(where: { $0 != 0 }),
              last < recordedSignal.count else { return nil }
        // Trim silent padding on both sides without changing the reference origin.
        let kernel = Array(referenceClick[first...last])
        var correlation = [Float](repeating: 0, count: recordedSignal.count - last)
        recordedSignal.withUnsafeBufferPointer { signal in
            let input = UnsafeBufferPointer(rebasing: signal[first...])
            vDSP.correlate(input, withKernel: kernel, result: &correlation)
        }
        let (lag, magnitude) = vDSP.indexOfMaximumMagnitude(correlation)
        guard magnitude.isFinite, magnitude > 0 else { return nil }
        return Int64(lag)
    }
}

/// The input and output together determine round-trip latency. HAL object
/// IDs are transient, so key a calibration by stable UIDs and sample rate.
public struct CalibrationProfile: Codable, Equatable, Sendable {
    public let inputUID: String
    public let outputUID: String
    public let sampleRate: Double
    public let roundTripLatencyFrames: Int64

    public init(inputUID: String, outputUID: String, sampleRate: Double = Project.renderSampleRate,
                roundTripLatencyFrames: Int64) {
        self.inputUID = inputUID
        self.outputUID = outputUID
        self.sampleRate = sampleRate
        self.roundTripLatencyFrames = roundTripLatencyFrames
    }

    fileprivate func matches(input: String, output: String, rate: Double) -> Bool {
        inputUID == input && outputUID == output && sampleRate == rate
    }
}

/// Use from the control thread, never from an audio callback.
public struct CalibrationProfileStore: Sendable {
    public let url: URL

    public init(url: URL = URL.applicationSupportDirectory.appending(path: "VocalDesk/calibration.json")) {
        self.url = url
    }

    public func profile(inputUID: String, outputUID: String,
                        sampleRate: Double = Project.renderSampleRate) throws -> CalibrationProfile? {
        try read().first { $0.matches(input: inputUID, output: outputUID, rate: sampleRate) }
    }

    public func save(_ profile: CalibrationProfile) throws {
        guard profile.sampleRate.isFinite, profile.sampleRate > 0,
              profile.roundTripLatencyFrames >= 0 else { throw AudioError.invalidRange }
        var profiles = try read()
        profiles.removeAll { $0.matches(input: profile.inputUID, output: profile.outputUID, rate: profile.sampleRate) }
        profiles.append(profile)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(profiles).write(to: url, options: .atomic)
    }

    private func read() throws -> [CalibrationProfile] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        return try JSONDecoder().decode([CalibrationProfile].self, from: Data(contentsOf: url))
    }
}
