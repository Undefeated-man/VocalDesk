import Foundation
import VocalDeskCore

func withAudioFolder(_ test: (URL) throws -> Void) throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("VocalDeskTest-\(UUID())")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: url) }
    try test(url)
}

func render(
    _ renderer: TimelineRenderer, start: Int64 = 0, count: Int, trackID: UUID? = nil
) -> StereoBuffer {
    var left = [Float](repeating: .nan, count: count)
    var right = left
    if let trackID {
        renderer.renderTrack(id: trackID, startFrame: start, frameCount: count, left: &left, right: &right)
    } else {
        renderer.renderMix(startFrame: start, frameCount: count, left: &left, right: &right)
    }
    return StereoBuffer(left: left, right: right)
}

func snapshot(_ tracks: [Track], _ sources: [UUID: StereoBuffer]) -> RenderSnapshot {
    RenderSnapshot(project: Project(tracks: tracks), sources: sources)
}
