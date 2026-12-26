import AVFAudio
import CoreAudio
import Foundation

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
        if selection.isMonitoringEnabled && output.id == input.id {
            try engine.outputNode.auAudioUnit.setDeviceID(output.id)
        }
        guard node.auAudioUnit.deviceID == input.id else { throw AudioError.inputUnavailable }
        let format = node.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0,
              format.commonFormat == .pcmFormatFloat32, !format.isInterleaved else {
            throw AudioError.inputUnavailable
        }
        if selection.isMonitoringEnabled && output.id == input.id {
            try engine.connectProject(node, to: engine.mainMixerNode, format: format)
        }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let sink = try RecordingSink(format: format, url: url, timing: timing)
        var installed = false
        do {
            try node.installProjectTap(format: format) { input, frames, time in
                sink.receive(input, frames: frames, hostTime: time.isHostTimeValid ? time.hostTime : nil)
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
