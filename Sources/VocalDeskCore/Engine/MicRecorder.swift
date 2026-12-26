import AVFAudio
import CoreAudio
import Foundation
import Synchronization

/// Uses its own input engine so arming or stopping capture does not reset the
/// playback graph. Start/stop from a single control thread after mic authorization.
public final class MicRecorder: CaptureSourceProvider {
    private var recording: (engine: AVAudioEngine, sink: RecordingSink)?
    var recordingEngine: AVAudioEngine? { recording?.engine }
    public private(set) var baselineLatencyFrames: Int64 = 0
    public private(set) var deviceSelection: DeviceSelection?
    public var isRecording: Bool { recording != nil }
    public var inputPeak: StereoPeak { recording?.sink.meter.value ?? .silence }
    public var compensationMs: Double { -Double(baselineLatencyFrames) * 1000 / Project.renderSampleRate }

    public init() {}

    public func startRecording(to url: URL) throws {
        try startRecording(to: url, selection: DeviceGuard.current(), timing: nil)
    }

    func startRecording(to url: URL, selection: DeviceSelection, timing: PlaybackTiming?) throws {
        guard !isRecording else { throw AudioError.alreadyRecording }
        guard AVAudioApplication.shared.recordPermission == .granted else {
            throw AudioError.microphonePermissionRequired
        }
        guard ["caf", "wav"].contains(url.pathExtension.lowercased()) else { throw AudioError.unsupportedFormat }
        deviceSelection = selection
        guard let input = selection.input, let output = selection.output else { throw AudioError.inputUnavailable }
        let latency = try HardwareLatency.measure(input: input.id, output: output.id)
        try ProjectPCM.requireAudioComponents()
        let engine = AVAudioEngine()
        let node = engine.inputNode
        // Pin just this engine. Do not change the Mac's default microphone or
        // open the headset's default input as a fallback if routing fails.
        try node.auAudioUnit.setDeviceID(input.id)
        if selection.isMonitoringEnabled {
            try engine.outputNode.auAudioUnit.setDeviceID(output.id)
        }
        guard node.auAudioUnit.deviceID == input.id else { throw AudioError.inputUnavailable }
        let format = node.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0,
              format.commonFormat == .pcmFormatFloat32, !format.isInterleaved else {
            throw AudioError.inputUnavailable
        }
        if selection.isMonitoringEnabled {
            if #available(macOS 27, *) {
                try engine.connectNode(node, to: engine.mainMixerNode, format: format)
            } else {
                engine.connect(node, to: engine.mainMixerNode, format: format)
            }
        }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let sink = try RecordingSink(format: format, url: url, timing: timing)
        var installed = false
        do {
            if #available(macOS 27, *) {
                try node.installAudioTap(onBus: 0, bufferSize: 1024, format: format) { buffer, time in
                    buffer.withUnsafeAudioBufferList {
                        sink.receive($0, frames: buffer.frameLength, hostTime: time.isHostTimeValid ? time.hostTime : nil)
                    }
                }
            } else {
                node.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, time in
                    sink.receive(buffer.audioBufferList, frames: Int(buffer.frameLength),
                                 hostTime: time.isHostTimeValid ? time.hostTime : nil)
                }
            }
            installed = true
            engine.prepare()
            try engine.start()
            baselineLatencyFrames = latency.baselineFrames
            recording = (engine, sink)
        } catch {
            if installed { node.removeTap(onBus: 0) }
            engine.stop()
            try? sink.finish()
            throw error
        }
    }

    public func stopRecording() throws {
        guard let active = recording else { return }
        active.engine.inputNode.removeTap(onBus: 0)
        active.engine.stop()
        recording = nil
        try active.sink.finish()
    }

    deinit { try? stopRecording() }
}

/// Bounded single-producer/single-consumer queue. The tap only copies into
/// preallocated slots. Conversion, file I/O and error propagation stay off it.
final class RecordingSink: @unchecked Sendable {
    let meter = PeakMeter()
    private let slots: [AVAudioPCMBuffer]
    private let head = Atomic<Int>(0)
    private let tail = Atomic<Int>(0)
    private let accepting = Atomic<Bool>(true)
    private let producing = Atomic<Bool>(false)
    private let overrun = Atomic<Bool>(false)
    private let queue = DispatchQueue(label: "VocalDesk.MicWriter", qos: .userInitiated)
    private let timer: DispatchSourceTimer
    private let writer: PCMFileWriter
    private let timing: PlaybackTiming?
    private let sampleRate: Double
    private var failure: Error? // Accessed only on queue.

    init(format: AVAudioFormat, url: URL, timing: PlaybackTiming? = nil) throws {
        self.timing = timing
        sampleRate = format.sampleRate
        slots = try (0..<32).map { _ in try ProjectPCM.makeBuffer(format: format) }
        writer = try PCMFileWriter(inputFormat: format, url: url)
        timer = DispatchSource.makeTimerSource(queue: queue)
        timer.setEventHandler { [weak self] in self?.drain() }
        timer.schedule(deadline: .now(), repeating: .milliseconds(10))
        timer.resume()
    }

    func receive(_ input: UnsafePointer<AudioBufferList>, frames: Int, hostTime: UInt64? = nil) {
        if producing.exchange(true, ordering: .sequentiallyConsistent) {
            overrun.store(true, ordering: .relaxed)
            return
        }
        defer { producing.store(false, ordering: .sequentiallyConsistent) }
        guard accepting.load(ordering: .sequentiallyConsistent) else { return }
        let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        var copied = timing?.inputPrefix(hostTime: hostTime, frames: frames, sampleRate: sampleRate) ?? 0
        while copied < frames {
            let index = head.load(ordering: .relaxed)
            let slot = slots[index % slots.count]
            guard index - tail.load(ordering: .acquiring) < slots.count,
                  buffers.count == slot.format.channelCount, let channels = slot.floatChannelData else {
                overrun.store(true, ordering: .relaxed)
                return
            }
            let count = min(Int(slot.frameCapacity), frames - copied)
            for channel in 0..<buffers.count {
                guard let data = buffers[channel].mData,
                      buffers[channel].mDataByteSize >= frames * MemoryLayout<Float>.stride else {
                    overrun.store(true, ordering: .relaxed)
                    return
                }
                channels[channel].update(from: data.assumingMemoryBound(to: Float.self) + copied, count: count)
            }
            slot.frameLength = AVAudioFrameCount(count)
            head.store(index + 1, ordering: .releasing)
            copied += count
        }
    }

    private func drain() {
        guard failure == nil else { return }
        var index = tail.load(ordering: .relaxed)
        let end = head.load(ordering: .acquiring)
        do {
            while index < end {
                let block = slots[index % slots.count]
                // Meter on the writer queue, keeping the tap copy-only.
                meter.update(block.audioBufferList, frames: Int(block.frameLength))
                try writer.write(block)
                index += 1
                tail.store(index, ordering: .releasing)
            }
        } catch {
            failure = error
            accepting.store(false, ordering: .sequentiallyConsistent)
        }
    }

    func finish() throws {
        accepting.store(false, ordering: .sequentiallyConsistent)
        while producing.load(ordering: .sequentiallyConsistent) { Thread.sleep(forTimeInterval: 0.0001) }
        timer.cancel()
        try queue.sync {
            defer { writer.close() }
            drain()
            if let failure { throw failure }
            try writer.write(nil)
            if overrun.load(ordering: .relaxed) { throw AudioError.captureOverrun }
        }
    }
}
