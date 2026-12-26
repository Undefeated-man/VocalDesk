import Foundation

/// One-based bar and beat within the pre-roll. The downbeat at the target
/// frame belongs to the take, so its count-in state is nil.
public struct CountInState: Equatable, Sendable {
    public let bar: Int
    public let beat: Int
    public let totalBars: Int
    public let beatsPerBar: Int
    public let remainingFrames: Int64
}

/// Immutable click track. Every onset is rounded once from its absolute beat
/// number, even when the transport seeks or a callback splits a burst.
public struct MetronomeEngine: Sendable {
    private static let framesPerMinute = Project.renderSampleRate * 60
    private static let length = Int(Project.renderSampleRate * 0.012)
    private static let waveTable = burst(frequency: 1760, amplitude: 0.9) + burst(frequency: 1100, amplitude: 0.5)

    private let pulses: [Float]
    private let bpm: Double
    private let numerator: Int
    private let enabled: Bool
    private let volume: Float
    private let bars: Int
    public let countInFrames: Int64

    public init(project: Project) {
        // Force lazy synthesis here, on the snapshot publisher's thread.
        pulses = Self.waveTable
        bpm = project.bpm
        numerator = project.timeSignatureNumerator
        enabled = project.isMetronomeEnabled
        volume = project.metronomeVolume
        bars = project.countInBars
        countInFrames = Int64((Double(bars * numerator) * Self.framesPerMinute / bpm).rounded())
    }

    private static func burst(frequency: Double, amplitude: Double) -> [Float] {
        // Start at the cosine peak for an unambiguous attack. Taper to zero in 12 ms.
        return (0..<length).map { i in
            let t = Double(i) / Project.renderSampleRate
            let envelope = exp(-450 * t) * (1 - Double(i) / Double(length - 1))
            return Float(amplitude * envelope * cos(2 * .pi * frequency * t))
        }
    }

    private func onset(_ beat: Int64) -> Int64 {
        let frame = (Double(beat) * Self.framesPerMinute / bpm).rounded()
        return Int64(exactly: frame) ?? (beat < 0 ? .min : .max)
    }

    private func beat(at frame: Int64) -> Int64 {
        let estimate = Int64(floor(Double(frame) * bpm / Self.framesPerMinute))
        // The nearest integer sample may precede the mathematical beat by half a sample.
        if onset(estimate + 1) <= frame { return estimate + 1 }
        return onset(estimate) > frame ? estimate - 1 : estimate
    }

    public func countInState(at frame: Int64, startFrame: Int64 = 0) -> CountInState? {
        let (relative, overflow) = frame.subtractingReportingOverflow(startFrame)
        guard !overflow, relative < 0, relative >= -countInFrames else { return nil }
        let index = Int(beat(at: relative)) + bars * numerator
        return CountInState(bar: index / numerator + 1, beat: index % numerator + 1,
                            totalBars: bars, beatsPerBar: numerator, remainingFrames: -relative)
    }

    /// Add into initialized stereo output. A count-in can be used on its own
    /// even when clicks during the take are disabled.
    public func render(
        startFrame: Int64, frameCount: Int, left: UnsafeMutablePointer<Float>,
        right: UnsafeMutablePointer<Float>, beatOneFrame: Int64 = 0
    ) {
        guard frameCount > 0, volume > 0, enabled || bars > 0 else { return }
        let (start, overflow) = startFrame.subtractingReportingOverflow(beatOneFrame)
        guard !overflow, enabled || start < 0 else { return }
        let end = min(start, Int64.max - Int64(frameCount)) + Int64(frameCount)
        var index = max(-Int64(bars * numerator), beat(at: start))
        while enabled || index < 0 {
            let attack = onset(index)
            if attack >= end { break }
            let base = index.isMultiple(of: Int64(numerator)) ? 0 : Self.length
            let first = max(start, attack)
            let last = min(end, min(attack, Int64.max - Int64(Self.length)) + Int64(Self.length))
            if first < last {
                for frame in first..<last {
                    let sample = pulses[base + Int(frame - attack)] * volume
                    let offset = Int(frame - start)
                    left[offset] += sample
                    right[offset] += sample
                }
            }
            index += 1
        }
    }
}
