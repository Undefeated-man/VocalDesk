import AVFAudio
import AudioToolbox
import CoreAudio
import Foundation
import Synchronization

public struct StereoPeak: Equatable, Sendable {
    public let left: Float
    public let right: Float
    public static let silence = StereoPeak(left: 0, right: 0)

    /// Full scale is 0 dBFS. Silence is negative infinity and hot peaks can exceed 0 dBFS.
    public var leftDBFS: Float { left > 0 ? 20 * log10(left) : -.infinity }
    public var rightDBFS: Float { right > 0 ? 20 * log10(right) : -.infinity }
}

/// Publish a complete pair with a single atomic store. Values are linear peaks
/// from the most recent tap buffer, after track processing.
final class PeakMeter: Sendable {
    private let pair = Atomic<UInt64>(0)

    var value: StereoPeak {
        let bits = pair.load(ordering: .relaxed)
        return StereoPeak(left: Float(bitPattern: UInt32(bits >> 32)),
                          right: Float(bitPattern: UInt32(truncatingIfNeeded: bits)))
    }

    func reset() { pair.store(0, ordering: .relaxed) }

    func install(on node: AVAudioNode) throws {
        if #available(macOS 27, *) {
            try node.installAudioTap(onBus: 0, bufferSize: 1024, format: nil) { [self] buffer, _ in
                buffer.withUnsafeAudioBufferList { update($0, frames: buffer.frameLength) }
            }
        } else {
            node.installTap(onBus: 0, bufferSize: 1024, format: nil) { [self] buffer, _ in
                update(buffer.audioBufferList, frames: Int(buffer.frameLength))
            }
        }
    }

    func update(_ list: UnsafePointer<AudioBufferList>, frames: Int) {
        let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: list))
        guard !buffers.isEmpty, let data = buffers[0].mData else { return }
        let left = data.assumingMemoryBound(to: Float.self)
        let stride = Int(buffers[0].mNumberChannels)
        let right = buffers.count > 1
            ? buffers[1].mData?.assumingMemoryBound(to: Float.self) ?? left
            : left.advanced(by: stride > 1 ? 1 : 0)
        var l: Float = 0
        var r: Float = 0
        for i in 0..<frames {
            l = max(l, abs(left[i * stride]))
            r = max(r, abs(right[i * stride]))
        }
        pair.store(UInt64(l.bitPattern) << 32 | UInt64(r.bitPattern), ordering: .relaxed)
    }
}

private final class TrackCursor: Sendable {
    let frame: Atomic<Int64>
    init(_ frame: Int64) { self.frame = Atomic(frame) }
}

/// A fresh graph owns its source cursors and effect history. Live and manual
/// rendering use the same connections, project rate and source callback.
final class PlaybackGraph {
    let engine: AVAudioEngine
    let renderer: TimelineRenderer
    let timing = PlaybackTiming()
    private var cursors: [TrackCursor] = []
    private var chains: [UUID: VocalFXChain] = [:]
    private var meters: [UUID: PeakMeter] = [:]
    private let master = PeakMeter()
    private var origin: Int64

    init(snapshot: RenderSnapshot, start: Int64, offline: Bool, outputID: AudioDeviceID? = nil) throws {
        try ProjectPCM.requireAudioComponents()
        engine = AVAudioEngine()
        renderer = TimelineRenderer(snapshot: snapshot)
        origin = start
        let format = ProjectPCM.format
        if offline {
            try engine.enableManualRenderingMode(
                .offline, format: format, maximumFrameCount: ProjectPCM.blockSize)
        } else if let outputID {
            try engine.outputNode.auAudioUnit.setDeviceID(outputID)
        }

        let main = engine.mainMixerNode
        // One dry, live-only click source also clocks projects with no tracks.
        // Manual rendering (including track bounces) never attaches this node.
        if !offline {
            let click = makeSource(track: nil, start: start)
            engine.attach(click)
            try engine.connectProject(click, to: main)
        }
        let solo = snapshot.project.tracks.contains(where: \.isSolo)
        for track in snapshot.project.tracks {
            let id = track.id
            let chain = VocalFXChain()
            let source = makeSource(track: (id, chain.gate), start: start)
            try chain.attach(to: engine, source: source, state: track.fxState)
            chain.output.outputVolume = track.isMuted || (solo && !track.isSolo) || track.volume == 0 ? 0 : 1
            chains[id] = chain
            if !offline {
                let meter = PeakMeter()
                try meter.install(on: chain.output)
                meters[id] = meter
            }
        }
        if !offline { try master.install(on: main) }
    }

    private func makeSource(track: (id: UUID, gate: NoiseGateDSP)?, start: Int64) -> AVAudioSourceNode {
        // A separate cursor per source prevents advancing once per track.
        // HAL sample time can be invalid under device resampling.
        let cursor = TrackCursor(start)
        cursors.append(cursor)
        return AVAudioSourceNode(format: ProjectPCM.format) { [renderer, timing] silence, time, count, output in
            let buffers = UnsafeMutableAudioBufferListPointer(output)
            guard buffers.count == 2, let l = buffers[0].mData, let r = buffers[1].mData else {
                return kAudio_ParamError
            }
            let position = cursor.frame.wrappingAdd(Int64(count), ordering: .relaxed).oldValue
            let left = l.assumingMemoryBound(to: Float.self)
            let right = r.assumingMemoryBound(to: Float.self)
            if let track {
                renderer.renderSource(id: track.id, gate: track.gate, startFrame: position,
                                      frameCount: Int(count), left: left, right: right, countInTo: timing.countInTo)
            } else {
                timing.observeOutput(frame: position, timestamp: time.pointee)
                renderer.renderMetronome(startFrame: position, frameCount: Int(count),
                                         left: left, right: right, countInTo: timing.countInTo)
            }
            silence.pointee = false
            return noErr
        }
    }

    /// Called on the control thread for edits that retain the track layout.
    func update(_ snapshot: RenderSnapshot) throws {
        let solo = snapshot.project.tracks.contains(where: \.isSolo)
        for track in snapshot.project.tracks {
            guard let chain = chains[track.id] else { throw AudioError.missingTrack }
            try chain.update(track.fxState)
            // Mute any existing room tail as well as new input.
            let muted = track.isMuted || (solo && !track.isSolo) || track.volume == 0
            if chain.output.outputVolume != (muted ? 0 : 1) { chain.output.outputVolume = muted ? 0 : 1 }
        }
        renderer.replaceSnapshot(snapshot)
    }

    var frame: Int64 { cursors.first?.frame.load(ordering: .relaxed) ?? origin }
    var masterPeak: StereoPeak { master.value }
    func peak(for id: UUID) -> StereoPeak { meters[id]?.value ?? .silence }

    func resetMeters() {
        master.reset()
        for meter in meters.values { meter.reset() }
    }

    /// Only called while the engine is stopped.
    func reset(to position: Int64, countInTo: Int64? = nil) {
        engine.reset()
        timing.reset(countInTo: countInTo)
        origin = position
        for cursor in cursors { cursor.frame.store(position, ordering: .relaxed) }
        for chain in chains.values { chain.gate.reset() }
        resetMeters()
    }

    deinit { engine.stop() }
}

public enum AudioGraphEvent {
    /// The file is already closed. A non-nil error means the flush reported a problem.
    case recordingInterrupted(url: URL, error: Error?)
    case playbackFailed(Error)
}

/// An engine may have stopped itself before a configuration notification.
/// Keep user intent separately so a paused document stays paused and a take
/// is closed exactly once even if both engines report the same interruption.
enum TransportIntent: Equatable {
    case stopped
    case playing
    case recording(URL)

    mutating func finishTake(using recorder: CaptureSourceProvider, interrupted: Bool) -> AudioGraphEvent? {
        guard case .recording(let url) = self else { return nil }
        self = .stopped
        do {
            try recorder.stopRecording()
            return interrupted ? .recordingInterrupted(url: url, error: nil) : nil
        } catch {
            return .recordingInterrupted(url: url, error: error)
        }
    }
}

@MainActor
public final class AudioGraphController {
    private var graph: PlaybackGraph
    private var observer: DeviceChangeObserver?
    private let recorder = MicRecorder()
    private var outputID: AudioDeviceID?
    private var intent = TransportIntent.stopped
    public private(set) var deviceSelection: DeviceSelection
    public private(set) var lastEvent: AudioGraphEvent?
    public var onEvent: ((AudioGraphEvent) -> Void)?

    public init(snapshot: RenderSnapshot, outputID: AudioDeviceID? = nil) throws {
        self.outputID = outputID
        deviceSelection = try DeviceGuard.current(outputID: outputID)
        guard deviceSelection.output != nil else { throw AudioError.outputUnavailable }
        graph = try PlaybackGraph(snapshot: snapshot, start: 0, offline: false, outputID: outputID)
        observer = try DeviceChangeObserver { [weak self] engine in
            self?.handleDeviceChange(engine)
        }
    }

    public var isPlaying: Bool { graph.engine.isRunning }
    public var isRecording: Bool { recorder.isRecording }
    public var inputPeak: StereoPeak { recorder.inputPeak }
    public var baselineLatencyFrames: Int64 { recorder.baselineLatencyFrames }
    public var playheadFrame: Int64 { graph.frame }
    public var snapshot: RenderSnapshot { graph.renderer.snapshot }
    public var masterPeak: StereoPeak { intent == .stopped ? .silence : graph.masterPeak }
    public func peak(for trackID: UUID) -> StereoPeak { intent == .stopped ? .silence : graph.peak(for: trackID) }

    public var countInState: CountInState? {
        guard let target = graph.timing.countInTo else { return nil }
        return snapshot.metronome.countInState(at: playheadFrame, startFrame: target)
    }

    /// Starting from zero uses the project's pre-roll. Resuming a paused
    /// transport or seeking plays from its cursor without restarting the count.
    public func play(withCountIn: Bool = true) throws {
        guard !isPlaying else { return }
        if withCountIn, graph.frame == 0, graph.timing.countInTo == nil, snapshot.metronome.countInFrames > 0 {
            graph.engine.stop()
            graph.reset(to: -snapshot.metronome.countInFrames, countInTo: 0)
        }
        try startPlayback()
    }

    private func startPlayback() throws {
        graph.engine.prepare()
        try graph.engine.start()
        if !isRecording { intent = .playing }
    }

    public func pause() {
        let event = intent.finishTake(using: recorder, interrupted: false)
        intent = .stopped
        graph.engine.pause()
        graph.resetMeters()
        if let event { report(event) }
    }

    public func stop() {
        let event = intent.finishTake(using: recorder, interrupted: false)
        intent = .stopped
        graph.engine.stop()
        graph.reset(to: 0)
        if let event { report(event) }
    }

    public func seek(to frame: Int64) throws {
        guard !isRecording else { throw AudioError.alreadyRecording }
        graph.engine.stop()
        graph.reset(to: max(0, frame))
        if intent == .playing { try startPlayback() }
    }

    /// Arm the input before starting the output clock. Count-in clicks are
    /// monitored, but the file starts at the requested timeline frame.
    public func startRecording(
        to url: URL, at frame: Int64? = nil, inputID: AudioDeviceID? = nil, monitoring: Bool = false
    ) throws {
        guard !isRecording else { throw AudioError.alreadyRecording }
        deviceSelection = try DeviceGuard.current(inputID: inputID, outputID: outputID, monitoringRequested: monitoring)
        guard deviceSelection.output != nil else { throw AudioError.outputUnavailable }
        guard deviceSelection.input != nil else { throw AudioError.inputUnavailable }
        let previousIntent = intent
        graph.engine.stop()
        let previous = graph.frame
        let previousTarget = graph.timing.countInTo
        let start = max(0, frame ?? previous)
        graph.reset(to: start - snapshot.metronome.countInFrames, countInTo: start)
        do {
            try recorder.startRecording(to: url, selection: deviceSelection, timing: graph.timing)
            intent = .recording(url)
            try startPlayback()
        } catch {
            let event = intent.finishTake(using: recorder, interrupted: true)
            graph.engine.stop()
            graph.reset(to: previous, countInTo: previousTarget)
            intent = previousIntent
            if intent == .playing {
                do { try startPlayback() } catch { report(.playbackFailed(error)) }
            }
            if let event { report(event) }
            throw error
        }
    }

    /// End the take and leave accompaniment playing.
    public func stopRecording() throws {
        guard isRecording else { return }
        intent = .playing
        try recorder.stopRecording()
    }

    public func updateMixer(
        trackID: UUID, isMuted: Bool? = nil, isSolo: Bool? = nil, volume: Float? = nil, pan: Float? = nil,
        fxState: VocalFXState? = nil
    ) throws {
        let edited = try snapshot.updatingMixer(trackID: trackID, isMuted: isMuted, isSolo: isSolo,
                                                volume: volume, pan: pan, fxState: fxState)
        try graph.update(edited)
    }

    /// Presets, bypasses and parameter changes retain the running graph and its cursors.
    public func replaceSnapshot(_ snapshot: RenderSnapshot) throws {
        let old = graph.renderer.snapshot.project.tracks
        let new = snapshot.project.tracks
        if old.elementsEqual(new, by: { $0.id == $1.id }) {
            try graph.update(snapshot)
            return
        }
        guard !isRecording else { throw AudioError.alreadyRecording }
        let replacement = try PlaybackGraph(snapshot: snapshot, start: 0, offline: false, outputID: outputID)
        graph.engine.stop()
        replacement.reset(to: graph.frame, countInTo: graph.timing.countInTo)
        graph = replacement
        if intent == .playing { try startPlayback() }
    }

    private func report(_ event: AudioGraphEvent) {
        lastEvent = event
        onEvent?(event)
    }

    private func handleDeviceChange(_ engine: AVAudioEngine?) {
        // Ignore notifications from exporters, other documents and retired graphs.
        if let engine, engine !== graph.engine && engine !== recorder.recordingEngine { return }
        let interruption = intent.finishTake(using: recorder, interrupted: true)
        graph.engine.stop()
        graph.resetMeters()
        let frame = graph.frame
        let target = graph.timing.countInTo
        do {
            deviceSelection = try DeviceGuard.current(outputID: outputID)
            // A pinned device can disappear. Follow the system output again
            // and re-evaluate the microphone policy for the replacement route.
            if outputID != nil && deviceSelection.output == nil {
                outputID = nil
                deviceSelection = try DeviceGuard.current()
            }
            // During hot unplug there may briefly be no output. Leave the
            // cursor and playback intent intact for the next default change.
            guard deviceSelection.output != nil else { throw AudioError.outputUnavailable }
            let replacement = try PlaybackGraph(snapshot: snapshot, start: frame, offline: false, outputID: outputID)
            replacement.timing.reset(countInTo: target)
            graph = replacement
            if intent == .playing { try startPlayback() }
        } catch {
            report(.playbackFailed(error))
        }
        if let interruption { report(interruption) }
    }
}
