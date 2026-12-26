import CoreAudio
import Foundation
import Synchronization

/// The two AVAudioEngines can run at different rates. The first live output
/// callback projects the downbeat onto the shared host clock. The input tap
/// then drops only the pre-roll prefix, including a partial input buffer.
final class PlaybackTiming: Sendable {
    private let target = Atomic<Int64>(-1)
    private let downbeat = Atomic<UInt64>(0)
    private let ticksPerSecond = AudioGetHostClockFrequency()

    var countInTo: Int64? {
        let value = target.load(ordering: .relaxed)
        return value < 0 ? nil : value
    }

    /// Only reset with both engines stopped.
    func reset(countInTo frame: Int64?) {
        target.store(frame ?? -1, ordering: .relaxed)
        downbeat.store(0, ordering: .relaxed)
    }

    func observeOutput(frame: Int64, timestamp: AudioTimeStamp) {
        guard let start = countInTo, downbeat.load(ordering: .relaxed) == 0 else { return }
        let host = timestamp.mFlags.contains(.hostTimeValid) ? timestamp.mHostTime : mach_absolute_time()
        let lead = max(0, Double(start) - Double(frame)) / Project.renderSampleRate
        let ticks = UInt64(exactly: (lead * ticksPerSecond).rounded()) ?? .max
        downbeat.store(host + min(ticks, UInt64.max - host), ordering: .releasing)
    }

    func inputPrefix(hostTime: UInt64?, frames: Int, sampleRate: Double) -> Int {
        let start = downbeat.load(ordering: .acquiring)
        guard start != 0 else { return frames }
        // Without a valid input timestamp estimate the buffer start from delivery time.
        let time = hostTime ?? (mach_absolute_time() &- UInt64(Double(frames) * ticksPerSecond / sampleRate))
        guard time < start else { return 0 }
        let skip = (Double(start - time) * sampleRate / ticksPerSecond).rounded()
        return Int(min(Double(frames), skip))
    }
}
