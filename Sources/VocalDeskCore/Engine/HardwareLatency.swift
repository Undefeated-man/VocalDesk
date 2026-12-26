import CoreAudio
import Foundation

/// Latencies are measured in each device's native frames. A duplex setup may
/// have different clocks on input and output, so sum seconds before rounding.
public struct HardwareLatency: Equatable, Sendable {
    public struct Path: Equatable, Sendable {
        public let sampleRate: Double
        public let deviceFrames: UInt32
        public let safetyFrames: UInt32
        public let streamFrames: UInt32

        var seconds: Double {
            (Double(deviceFrames) + Double(safetyFrames) + Double(streamFrames)) / sampleRate
        }
    }

    public let input: Path
    public let output: Path

    public var baselineFrames: Int64 {
        Int64(((input.seconds + output.seconds) * Project.renderSampleRate).rounded())
    }

    public static func current() throws -> HardwareLatency {
        let system = AudioHardwareSystem.shared
        guard let input = try system.defaultInputDevice, let output = try system.defaultOutputDevice else {
            throw AudioError.inputUnavailable
        }
        return try measure(input: input.id, output: output.id)
    }

    static func measure(input: AudioDeviceID, output: AudioDeviceID) throws -> HardwareLatency {
        try HardwareLatency(input: path(for: input, scope: kAudioObjectPropertyScopeInput),
                            output: path(for: output, scope: kAudioObjectPropertyScopeOutput))
    }

    private static func path(
        for device: AudioDeviceID, scope: AudioObjectPropertyScope
    ) throws -> Path {
        guard device != kAudioObjectUnknown else { throw AudioError.inputUnavailable }
        let rate = try scalar(device, kAudioDevicePropertyNominalSampleRate, initial: 0.0)
        guard rate.isFinite, rate > 0 else { throw AudioError.unsupportedFormat }
        let hardware = try scalar(device, kAudioDevicePropertyLatency, scope: scope, initial: UInt32(0))
        let safety = try scalar(device, kAudioDevicePropertySafetyOffset, scope: scope, initial: UInt32(0))

        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreams, mScope: scope, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        try check(AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size))
        let stride = MemoryLayout<AudioStreamID>.stride
        guard size > 0, Int(size) % stride == 0 else { throw AudioError.inputUnavailable }
        var streams = [AudioStreamID](repeating: 0, count: Int(size) / stride)
        try streams.withUnsafeMutableBytes { raw in
            try check(AudioObjectGetPropertyData(device, &address, 0, nil, &size, raw.baseAddress!))
        }

        // Streams run in parallel. Use the slowest path, not a sum of channels.
        var longest: UInt32 = 0
        for stream in streams.prefix(Int(size) / stride) {
            let frames = try scalar(stream, kAudioStreamPropertyLatency, initial: UInt32(0))
            longest = max(longest, frames)
        }
        return Path(sampleRate: rate, deviceFrames: hardware, safetyFrames: safety, streamFrames: longest)
    }

    private static func scalar<T: BitwiseCopyable>(
        _ id: AudioObjectID, _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal, initial: T
    ) throws -> T {
        var address = AudioObjectPropertyAddress(
            mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
        var value = initial
        var size = UInt32(MemoryLayout<T>.size)
        try withUnsafeMutableBytes(of: &value) { raw in
            try check(AudioObjectGetPropertyData(id, &address, 0, nil, &size, raw.baseAddress!))
        }
        guard size == MemoryLayout<T>.size else { throw AudioError.inputUnavailable }
        return value
    }

    private static func check(_ status: OSStatus) throws {
        if status != noErr { throw AudioError.deviceProperty(status) }
    }
}
