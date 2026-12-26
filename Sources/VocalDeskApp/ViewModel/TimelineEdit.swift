import Foundation
import VocalDeskCore

extension Clip {
    var endFrame: Int64 { timelineStartFrame + lengthFrames }

    func split(at frame: Int64) -> (Clip, Clip)? {
        guard frame > timelineStartFrame, frame < endFrame else { return nil }
        var left = self
        left.lengthFrames = frame - timelineStartFrame
        left.fadeInFrames = min(fadeInFrames, left.lengthFrames)
        left.fadeOutFrames = 0
        let right = Clip(
            sourceID: sourceID, name: name, srcStartFrame: srcStartFrame + left.lengthFrames,
            lengthFrames: endFrame - frame, timelineStartFrame: frame,
            fadeOutFrames: min(fadeOutFrames, endFrame - frame), gain: gain)
        return (left, right)
    }
}

/// Display, snapping and the playhead use audible frames. The project stores
/// clip positions before the track's latency offset, including after a bounce.
struct TimelineEdit: Equatable {
    enum Kind { case move, trimLeft, trimRight }
    let clip: Clip
    let trackID: UUID
    let kind: Kind
    let sourceFrames: Int64

    func preview(delta: Int64, destination: Track, snap: (Int64) -> Int64) -> Clip {
        let offset = destination.latencyOffsetFrames
        let edge = kind == .trimRight ? clip.endFrame : clip.timelineStartFrame
        let position = snap(edge + offset + delta) - offset
        var result = clip
        switch kind {
        case .move:
            result.timelineStartFrame = max(0, position)
        case .trimLeft:
            let earliest = max(0, clip.timelineStartFrame - clip.srcStartFrame)
            result.timelineStartFrame = min(clip.endFrame - 1, max(earliest, position))
            result.srcStartFrame += result.timelineStartFrame - clip.timelineStartFrame
            result.lengthFrames = clip.endFrame - result.timelineStartFrame
        case .trimRight:
            result.lengthFrames = min(sourceFrames - clip.srcStartFrame, max(1, position - clip.timelineStartFrame))
        }
        result.fadeInFrames = min(result.lengthFrames, clip.fadeInFrames)
        result.fadeOutFrames = min(result.lengthFrames, clip.fadeOutFrames)
        return result
    }

    func apply(_ result: Clip, to destination: UUID, in project: inout Project) {
        guard let from = project.tracks.firstIndex(where: { $0.id == trackID }),
              let index = project.tracks[from].clips.firstIndex(of: clip),
              let to = project.tracks.firstIndex(where: { $0.id == destination }) else { return }
        if from == to {
            project.tracks[from].clips[index] = result
        } else if kind == .move {
            project.tracks[from].clips.remove(at: index)
            project.tracks[to].clips.append(result)
        }
    }
}

struct BeatGrid {
    let framesPerBeat: Double
    let beatsPerBar: Int

    init(_ project: Project) {
        framesPerBeat = Project.renderSampleRate * 60 / project.bpm
        beatsPerBar = project.timeSignatureNumerator
    }

    func snapped(_ frame: Int64, playhead: Int64, tolerance: Double) -> Int64 {
        let beat = Int64(((Double(frame) / framesPerBeat).rounded() * framesPerBeat).rounded())
        let nearest = abs(playhead - frame) <= abs(beat - frame) ? playhead : beat
        return Double(abs(nearest - frame)) <= tolerance ? nearest : frame
    }
}
