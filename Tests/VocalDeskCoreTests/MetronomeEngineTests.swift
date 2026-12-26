import Foundation
import Testing
@testable import VocalDeskCore

@Test func clickIsSampleAccurateAcrossCallbacksAndSeeks() {
    let project = Project(bpm: 137.5, isMetronomeEnabled: true, metronomeVolume: 1)
    let renderer = TimelineRenderer(snapshot: RenderSnapshot(project: project, sources: [:]))
    let count = 86_000
    let reference = render(renderer, count: count)
    #expect(reference.left == reference.right)
    var chunked: [Float] = []
    for start in stride(from: 0, to: count, by: 257) {
        chunked += render(renderer, start: Int64(start), count: min(257, count - start)).left
    }
    #expect(reference.left == chunked)
    for beat in [0, 1, 2, 3, 4, 5, 23, 100_001, 1_000_000] {
        let frame = Int64((Double(beat) * 2_880_000 / 137.5).rounded())
        let around = render(renderer, start: frame - 1, count: 3).left
        #expect(around[0] == 0)
        #expect(around[1] == (beat.isMultiple(of: 4) ? 0.9 : 0.5))
        #expect(abs(around[2]) < around[1])
    }
}

@Test func countInAtZeroOrPunchPointAndNoClickDuringTake() {
    let project = Project(bpm: 120, timeSignatureNumerator: 3, metronomeVolume: 0.5, countInBars: 2)
    let clock = MetronomeEngine(project: project)
    #expect(clock.countInFrames == 144_000)
    for target: Int64 in [0, 250_123] {
        let first = target - clock.countInFrames
        #expect(clock.countInState(at: first - 1, startFrame: target) == nil)
        for index in 0..<6 {
            let frame = first + Int64(index * 24_000)
            let state = clock.countInState(at: frame, startFrame: target)
            #expect(state?.bar == index / 3 + 1 && state?.beat == index % 3 + 1)
            #expect(state?.remainingFrames == target - frame)
            var left = [Float](repeating: 0, count: 2)
            var right = left
            clock.render(startFrame: frame - 1, frameCount: 2, left: &left, right: &right, beatOneFrame: target)
            #expect(left == [0, index.isMultiple(of: 3) ? 0.45 : 0.25])
            #expect(left == right)
        }
        #expect(clock.countInState(at: target - 1, startFrame: target)?.beat == 3)
        #expect(clock.countInState(at: target, startFrame: target) == nil)
    }
    let renderer = TimelineRenderer(snapshot: RenderSnapshot(project: project, sources: [:]))
    #expect(render(renderer, start: -24_000, count: 1).left == [0.25])
    #expect(render(renderer, count: 1).left == [0])
}

@Test func preRollGatesTracksButNeverDuplicatesClick() {
    let id = UUID()
    let track = Track(name: "Take", clips: [Clip(sourceID: id, lengthFrames: 5, timelineStartFrame: 999)])
    let project = Project(isMetronomeEnabled: true, metronomeVolume: 1, countInBars: 1, tracks: [track])
    let plan = RenderSnapshot(project: project, sources: [id: StereoBuffer(mono: [1, 1, 1, 1, 1])])
    #expect(plan.metronome.countInFrames == 96_000)
    let renderer = TimelineRenderer(snapshot: plan)
    var left = [Float](repeating: .nan, count: 3)
    var right = left
    renderer.renderTrack(id: track.id, startFrame: 999, frameCount: 3, left: &left, right: &right, countInTo: 1001)
    #expect(left == [0, 0, 1])
    renderer.renderMetronome(startFrame: 999, frameCount: 3, left: &left, right: &right, countInTo: 1001)
    #expect(left == [0, 0, 0.9])
    renderer.renderMix(startFrame: 999, frameCount: 3, left: &left, right: &right, countInTo: 1001)
    #expect(left == [0, 0, 1.9])
}

@Test func metronomeClampsAndZeroBars() {
    var project = Project(bpm: 300, timeSignatureNumerator: 0, metronomeVolume: -1, countInBars: 9)
    #expect(project.bpm == 240 && project.timeSignatureNumerator == 1)
    #expect(project.metronomeVolume == 0 && project.countInBars == 2)
    project.bpm = 2
    project.metronomeVolume = 1.5
    project.countInBars = -1
    #expect(project.bpm == 40 && project.metronomeVolume == 1)
    #expect(MetronomeEngine(project: project).countInFrames == 0)
}
