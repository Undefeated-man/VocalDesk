import Foundation
import Synchronization

/// Compiled off the audio thread. All time ranges are half-open project frame ranges.
public final class RenderSnapshot: Sendable {
    public let project: Project
    public let sources: [UUID: StereoBuffer]
    public let endFrame: Int64
    public let metronome: MetronomeEngine
    fileprivate let tracks: [PreparedTrack]
    fileprivate let index: [UUID: Int]

    /// Live transport allowance. Offline rendering measures the actual decay.
    public var reverbTailFrames: Int64 { hasAudibleReverb ? Int64(2 * Project.renderSampleRate) : 0 }

    var hasAudibleReverb: Bool {
        tracks.indices.contains { i in
            let track = tracks[i]
            return track.fader.volume > 0 && (track.clips.last?.maxEnd ?? 0) > 0
                && project.tracks[i].fxState.reverb.isAudible
        }
    }

    func fader(at index: Int) -> TrackFader { tracks[index].fader }

    public init(project: Project, sources: [UUID: StereoBuffer]) {
        self.project = project
        self.sources = sources
        metronome = MetronomeEngine(project: project)
        let solo = project.tracks.contains(where: \.isSolo)
        tracks = project.tracks.map { PreparedTrack($0, solo: solo, sources: sources) }
        var lookup: [UUID: Int] = [:]
        for (i, track) in project.tracks.enumerated() { lookup[track.id] = i }
        index = lookup
        endFrame = tracks.reduce(0) { max($0, $1.clips.last?.maxEnd ?? 0) }
    }

    /// Solo can change every track's gain. Reuse all prepared clips and
    /// crossfades, then publish the complete set of gains in one snapshot.
    public func updatingMixer(
        trackID: UUID, isMuted: Bool? = nil, isSolo: Bool? = nil,
        volume: Float? = nil, pan: Float? = nil, fxState: VocalFXState? = nil
    ) throws -> RenderSnapshot {
        guard let i = index[trackID] else { throw AudioError.missingTrack }
        var edited = project
        if let isMuted { edited.tracks[i].isMuted = isMuted }
        if let isSolo { edited.tracks[i].isSolo = isSolo }
        if let volume { edited.tracks[i].volume = volume }
        if let pan { edited.tracks[i].pan = pan }
        if let fxState { edited.tracks[i].fxState = fxState }
        return RenderSnapshot(mixer: edited, reusing: self)
    }

    private init(mixer project: Project, reusing old: RenderSnapshot) {
        self.project = project
        sources = old.sources
        endFrame = old.endFrame
        metronome = old.metronome
        index = old.index
        let solo = project.tracks.contains(where: \.isSolo)
        tracks = zip(project.tracks, old.tracks).map { PreparedTrack($0, solo: solo, clips: $1.clips) }
    }
}

private struct Crossfade: Sendable {
    let start: Int64
    let end: Int64
    let incoming: Bool
    let contained: Bool

    @inline(__always)
    func weight(at frame: Int64) -> Float {
        if frame < start || frame >= end { return 1 }
        let width = end - start - 1
        if width == 0 { return Float(0.5).squareRoot() }
        var phase = Double(frame - start) / Double(width)
        // A take nested entirely in a longer clip must also hand back to that clip.
        if contained { phase = 2 * min(phase, 1 - phase) }
        if phase == 0 { return incoming ? 0 : 1 }
        if phase == 1 { return incoming ? 1 : 0 }
        let angle = phase * (.pi / 2)
        return Float(incoming ? sin(angle) : cos(angle))
    }
}

private struct PreparedClip: Sendable {
    let source: StereoBuffer
    let offset: Int
    let start: Int64
    let end: Int64
    let fadeIn: Int64
    let fadeOut: Int64
    let gain: Float
    var maxEnd: Int64
    var crossfades: [Crossfade] = []

    init?(_ clip: Clip, offsetFrames: Int64, sources: [UUID: StereoBuffer]) {
        guard let source = sources[clip.sourceID], clip.srcStartFrame >= 0,
              clip.srcStartFrame < source.frameCount, clip.lengthFrames > 0 else { return nil }
        let length = min(clip.lengthFrames, Int64(source.frameCount) - clip.srcStartFrame)
        let (first, overflow) = clip.timelineStartFrame.addingReportingOverflow(offsetFrames)
        guard !overflow, first <= Int64.max - length else { return nil }
        self.source = source
        offset = Int(clip.srcStartFrame)
        start = first
        end = first + length
        maxEnd = end
        fadeIn = min(length, max(0, clip.fadeInFrames))
        fadeOut = min(length, max(0, clip.fadeOutFrames))
        gain = clip.gain
    }

    @inline(__always)
    func amplitude(at frame: Int64) -> Float {
        var value = gain
        if frame - start < fadeIn {
            value *= Float(frame - start) / Float(max(1, fadeIn - 1))
        }
        if end - frame <= fadeOut {
            value *= Float(end - frame - 1) / Float(max(1, fadeOut - 1))
        }
        for fade in crossfades { value *= fade.weight(at: frame) }
        return value
    }
}

struct TrackFader: Sendable {
    let muted: Bool
    let volume: Float
    let pan: Float

    init(_ track: Track, solo: Bool) {
        muted = track.isMuted || (solo && !track.isSolo)
        volume = muted ? 0 : track.volume
        pan = track.pan
    }

    var leftGain: Float { volume * (1 - max(0, pan)) }
    var rightGain: Float { volume * (1 + min(0, pan)) }
}

private struct PreparedTrack: Sendable {
    let clips: [PreparedClip]
    let gate: NoiseGateDSP.Parameters
    let fader: TrackFader

    init(_ track: Track, solo: Bool, clips: [PreparedClip]) {
        self.clips = clips
        gate = NoiseGateDSP.Parameters(track.fxState.gate)
        fader = TrackFader(track, solo: solo)
    }

    init(_ track: Track, solo: Bool, sources: [UUID: StereoBuffer]) {
        let shift = track.latencyOffsetFrames
        var sorted = track.clips.compactMap {
            PreparedClip($0, offsetFrames: shift, sources: sources)
        }.sorted { $0.start < $1.start }

        // Blend each arriving take against the existing submix. Attenuating all
        // active predecessors by the same cosine also preserves power for 3+ clips.
        var active: [Int] = []
        var furthest = Int64.min
        for i in sorted.indices {
            let start = sorted[i].start
            let end = sorted[i].end
            active.removeAll { sorted[$0].end <= start }
            if start < furthest {
                let stop = min(furthest, end)
                let nested = end < furthest
                sorted[i].crossfades.append(
                    Crossfade(start: start, end: stop, incoming: true, contained: nested))
                let outgoing = Crossfade(start: start, end: stop, incoming: false, contained: nested)
                for j in active { sorted[j].crossfades.append(outgoing) }
            }
            active.append(i)
            furthest = max(furthest, end)
            sorted[i].maxEnd = furthest
        }
        self.init(track, solo: solo, clips: sorted)
    }

    func add(start: Int64, end: Int64, left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>,
             leftGain: Float = 1, rightGain: Float = 1) {
        guard !fader.muted else { return }
        // Binary search prefix maxima so a long clip starting before the block
        // cannot be skipped when other clips have already ended.
        var first = 0
        var limit = clips.count
        while first < limit {
            let mid = first + (limit - first) / 2
            if clips[mid].maxEnd <= start { first = mid + 1 } else { limit = mid }
        }
        for i in first..<clips.count {
            let clip = clips[i]
            if clip.start >= end { break }
            let lower = max(clip.start, start)
            let upper = min(clip.end, end)
            if lower >= upper { continue }
            var src = clip.offset + Int(lower - clip.start)
            var dst = Int(lower - start)
            for frame in lower..<upper {
                let amplitude = clip.amplitude(at: frame)
                left[dst] += clip.source.left[src] * amplitude * leftGain
                right[dst] += clip.source.right[src] * amplitude * rightGain
                src += 1
                dst += 1
            }
        }
    }
}

/// Only publishers take the mutex. The reader count pins old snapshots until a
/// publisher can reclaim them on the control thread. Sequential consistency
/// orders reader entry before loading the pointer and publication before reclamation.
public final class TimelineRenderer: Sendable {
    private let published: Atomic<Unmanaged<RenderSnapshot>>
    private let readers = Atomic<Int>(0)
    private let owners: Mutex<[RenderSnapshot]>

    public init(snapshot: RenderSnapshot) {
        owners = Mutex([snapshot])
        published = Atomic(.passUnretained(snapshot))
    }

    public func replaceSnapshot(_ snapshot: RenderSnapshot) {
        owners.withLock { retained in
            retained.append(snapshot)
            published.store(.passUnretained(snapshot), ordering: .sequentiallyConsistent)
            if readers.load(ordering: .sequentiallyConsistent) == 0 {
                retained = [snapshot]
            }
        }
    }

    /// Non-real-time convenience for edits and export. A render pins its own view.
    public var snapshot: RenderSnapshot {
        owners.withLock { $0[$0.count - 1] }
    }

    /// All entry points overwrite two non-overlapping buffers of at least frameCount samples.
    /// Track reads are pre-fader. Mute, solo and count-in still silence the source.
    public func renderTrack(
        id: UUID, startFrame: Int64, frameCount: Int,
        left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>, countInTo: Int64? = nil
    ) {
        render(.track(id, nil), startFrame, frameCount, left, right, countInTo)
    }

    /// A graph owns the gate history. Stateless timeline reads stay dry and seekable.
    func renderSource(
        id: UUID, gate: NoiseGateDSP, startFrame: Int64, frameCount: Int,
        left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>, countInTo: Int64?
    ) {
        render(.track(id, gate), startFrame, frameCount, left, right, countInTo)
    }

    /// Direct mix with inserts bypassed. Both playback graphs pull pre-fader tracks instead.
    public func renderMix(
        startFrame: Int64, frameCount: Int,
        left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>,
        includeMetronome: Bool = true, countInTo: Int64? = nil
    ) {
        render(.mix(includeMetronome), startFrame, frameCount, left, right, countInTo)
    }

    func renderMetronome(
        startFrame: Int64, frameCount: Int, left: UnsafeMutablePointer<Float>,
        right: UnsafeMutablePointer<Float>, countInTo: Int64?
    ) {
        render(.metronome, startFrame, frameCount, left, right, countInTo)
    }

    private enum Target { case track(UUID, NoiseGateDSP?), mix(Bool), metronome }

    private func render(
        _ target: Target, _ startFrame: Int64, _ frameCount: Int,
        _ left: UnsafeMutablePointer<Float>, _ right: UnsafeMutablePointer<Float>, _ countInTo: Int64?
    ) {
        guard frameCount > 0 else { return }
        left.update(repeating: 0, count: frameCount)
        right.update(repeating: 0, count: frameCount)
        let end = min(startFrame, Int64.max - Int64(frameCount)) + Int64(frameCount)
        readers.wrappingAdd(1, ordering: .sequentiallyConsistent)
        defer { readers.wrappingSubtract(1, ordering: .sequentiallyConsistent) }
        let state = published.load(ordering: .sequentiallyConsistent).takeUnretainedValue()
        let start = min(end, max(startFrame, countInTo ?? startFrame))
        let skip = Int(start - startFrame)
        switch target {
        case .track(let id, let gate):
            if start < end, let i = state.index[id] {
                state.tracks[i].add(start: start, end: end, left: left + skip, right: right + skip)
                gate?.process(left: left + skip, right: right + skip, frames: frameCount - skip,
                              parameters: state.tracks[i].gate)
            }
            return
        case .mix(let includeMetronome):
            if start < end {
                for track in state.tracks {
                    track.add(start: start, end: end, left: left + skip, right: right + skip,
                              leftGain: track.fader.leftGain, rightGain: track.fader.rightGain)
                }
            }
            if !includeMetronome { return }
        case .metronome:
            break
        }
        state.metronome.render(startFrame: startFrame, frameCount: frameCount, left: left, right: right,
                               beatOneFrame: countInTo ?? 0)
    }
}
