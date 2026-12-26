import AVFAudio
import AudioToolbox
import Foundation
import Synchronization

public struct StereoPeak: Equatable, Sendable {
    public let left: Float
    public let right: Float
    public static let silence = StereoPeak(left: 0, right: 0)
}

/// Publish a complete pair with a single atomic store. Values are linear peaks
/// from the most recent tap buffer, after track processing.
private final class PeakMeter: Sendable {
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

    private func update(_ list: UnsafePointer<AudioBufferList>, frames: Int) {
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
    let engine = AVAudioEngine()
    let renderer: TimelineRenderer
    private var cursors: [TrackCursor] = []
    private var meters: [UUID: PeakMeter] = [:]
    private let master = PeakMeter()
    private var origin: Int64

    init(snapshot: RenderSnapshot, start: Int64, offline: Bool) throws {
        try ProjectPCM.requireAudioComponents()
        renderer = TimelineRenderer(snapshot: snapshot)
        origin = start
        let format = ProjectPCM.format
        if offline {
            try engine.enableManualRenderingMode(
                .offline, format: format, maximumFrameCount: ProjectPCM.blockSize)
        }

        let main = engine.mainMixerNode
        for track in snapshot.project.tracks {
            // A separate cursor per source prevents advancing the transport once
            // per track. HAL sample time can be invalid under device resampling.
            let cursor = TrackCursor(start)
            cursors.append(cursor)
            let id = track.id
            let source = AVAudioSourceNode(format: format) { [renderer] silence, _, count, output in
                let buffers = UnsafeMutableAudioBufferListPointer(output)
                guard buffers.count == 2, let l = buffers[0].mData, let r = buffers[1].mData else {
                    return kAudio_ParamError
                }
                let position = cursor.frame.wrappingAdd(Int64(count), ordering: .relaxed).oldValue
                renderer.renderTrack(
                    id: id, startFrame: position, frameCount: Int(count),
                    left: l.assumingMemoryBound(to: Float.self), right: r.assumingMemoryBound(to: Float.self))
                silence.pointee = false
                return noErr
            }
            let mixer = AVAudioMixerNode()
            engine.attach(source)
            engine.attach(mixer)
            let mix = min(1, max(0, track.fxState.reverb.mix))
            if mix > 0 {
                let reverb = AVAudioUnitReverb()
                reverb.loadFactoryPreset(.mediumHall)
                reverb.wetDryMix = mix * 100
                engine.attach(reverb)
                try connect(source, to: reverb)
                try connect(reverb, to: mixer)
            } else {
                try connect(source, to: mixer)
            }
            try connect(mixer, to: main)
            if !offline {
                let meter = PeakMeter()
                try meter.install(on: mixer)
                meters[id] = meter
            }
        }
        if !offline { try master.install(on: main) }
    }

    private func connect(_ source: AVAudioNode, to destination: AVAudioNode) throws {
        if #available(macOS 27, *) {
            try engine.connectNode(source, to: destination, format: ProjectPCM.format)
        } else {
            engine.connect(source, to: destination, format: ProjectPCM.format)
        }
    }

    var frame: Int64 { cursors.first?.frame.load(ordering: .relaxed) ?? origin }
    var masterPeak: StereoPeak { master.value }
    func peak(for id: UUID) -> StereoPeak { meters[id]?.value ?? .silence }

    func resetMeters() {
        master.reset()
        for meter in meters.values { meter.reset() }
    }

    /// Only called while the engine is stopped.
    func reset(to position: Int64) {
        engine.reset()
        origin = position
        for cursor in cursors { cursor.frame.store(position, ordering: .relaxed) }
        resetMeters()
    }

    deinit { engine.stop() }
}

@MainActor
public final class AudioGraphController {
    private var graph: PlaybackGraph

    public init(snapshot: RenderSnapshot) throws {
        graph = try PlaybackGraph(snapshot: snapshot, start: 0, offline: false)
    }

    public var isPlaying: Bool { graph.engine.isRunning }
    public var playheadFrame: Int64 { graph.frame }
    public var masterPeak: StereoPeak { isPlaying ? graph.masterPeak : .silence }
    public func peak(for trackID: UUID) -> StereoPeak { isPlaying ? graph.peak(for: trackID) : .silence }

    public func play() throws {
        guard !isPlaying else { return }
        graph.engine.prepare()
        try graph.engine.start()
    }

    public func pause() {
        graph.engine.pause()
        graph.resetMeters()
    }

    public func stop() {
        graph.engine.stop()
        graph.reset(to: 0)
    }

    public func seek(to frame: Int64) throws {
        let resume = isPlaying
        graph.engine.stop()
        graph.reset(to: max(0, frame))
        if resume { try play() }
    }

    /// Edits to clips, gains and transport offsets only publish a new render plan.
    /// Adding or removing nodes requires rebuilding the graph at the current cursor.
    public func replaceSnapshot(_ snapshot: RenderSnapshot) throws {
        let old = graph.renderer.snapshot.project.tracks
        let new = snapshot.project.tracks
        if old.elementsEqual(new, by: { $0.id == $1.id && $0.fxState.reverb == $1.fxState.reverb }) {
            graph.renderer.replaceSnapshot(snapshot)
            return
        }
        let replacement = try PlaybackGraph(snapshot: snapshot, start: 0, offline: false)
        let resume = isPlaying
        graph.engine.stop()
        replacement.reset(to: graph.frame)
        graph = replacement
        if resume { try play() }
    }
}
