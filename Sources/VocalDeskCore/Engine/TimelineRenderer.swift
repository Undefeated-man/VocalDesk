import Foundation
import Synchronization

/// Compiled off the audio thread. All time ranges are half-open project frame ranges.
public final class RenderSnapshot: Sendable {
    public let project: Project
    public let sources: [UUID: StereoBuffer]
    public let endFrame: Int64
    fileprivate let tracks: [PreparedTrack]
    fileprivate let index: [UUID: Int]

    public init(project: Project, sources: [UUID: StereoBuffer]) {
        self.project = project
        self.sources = sources
        let solo = project.tracks.contains(where: \.isSolo)
        tracks = project.tracks.map { PreparedTrack($0, solo: solo, sources: sources) }
        var lookup: [UUID: Int] = [:]
        for (i, track) in project.tracks.enumerated() { lookup[track.id] = i }
        index = lookup
        endFrame = tracks.reduce(0) { max($0, $1.clips.last?.maxEnd ?? 0) }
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

private struct PreparedTrack: Sendable {
    let clips: [PreparedClip]
    let leftGain: Float
    let rightGain: Float

    init(_ track: Track, solo: Bool, sources: [UUID: StereoBuffer]) {
        let volume = track.isMuted || (solo && !track.isSolo) ? 0 : min(1.5, max(0, track.volume))
        let balance = min(1, max(-1, track.pan))
        leftGain = volume * (1 - max(0, balance))
        rightGain = volume * (1 + min(0, balance))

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
        clips = sorted
    }

    func add(start: Int64, end: Int64, left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>) {
        guard leftGain != 0 || rightGain != 0 else { return }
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

    /// Both entry points overwrite two non-overlapping buffers of at least frameCount samples.
    public func renderTrack(
        id: UUID, startFrame: Int64, frameCount: Int,
        left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>
    ) {
        render(id: id, startFrame: startFrame, frameCount: frameCount, left: left, right: right)
    }

    public func renderMix(
        startFrame: Int64, frameCount: Int,
        left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>
    ) {
        render(id: nil, startFrame: startFrame, frameCount: frameCount, left: left, right: right)
    }

    private func render(
        id: UUID?, startFrame: Int64, frameCount: Int,
        left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>
    ) {
        guard frameCount > 0 else { return }
        left.update(repeating: 0, count: frameCount)
        right.update(repeating: 0, count: frameCount)
        let end = min(startFrame, Int64.max - Int64(frameCount)) + Int64(frameCount)
        readers.wrappingAdd(1, ordering: .sequentiallyConsistent)
        defer { readers.wrappingSubtract(1, ordering: .sequentiallyConsistent) }
        let state = published.load(ordering: .sequentiallyConsistent).takeUnretainedValue()
        if let id {
            if let i = state.index[id] {
                state.tracks[i].add(start: startFrame, end: end, left: left, right: right)
            }
        } else {
            for track in state.tracks {
                track.add(start: startFrame, end: end, left: left, right: right)
            }
        }
    }
}
