import Foundation
import Testing
import VocalDeskCore

@Test func equalPowerAcrossArbitraryBlockBoundaries() {
    let a = UUID(), b = UUID()
    let left = StereoBuffer(left: Array(repeating: 1, count: 40), right: Array(repeating: 0, count: 40))
    let right = StereoBuffer(left: left.right, right: left.left)
    let track = Track(name: "Crossfade", clips: [
        Clip(sourceID: b, lengthFrames: 40, timelineStartFrame: 23),
        Clip(sourceID: a, lengthFrames: 40),
    ])
    let renderer = TimelineRenderer(snapshot: snapshot([track], [a: left, b: right]))
    let output = render(renderer, count: 63)
    for i in 0..<63 {
        let t = Double(min(16, max(0, i - 23))) * Double.pi / 32
        #expect(abs(output.left[i] - Float(cos(t))) < 1e-6)
        #expect(abs(output.right[i] - Float(sin(t))) < 1e-6)
        let power = output.left[i] * output.left[i] + output.right[i] * output.right[i]
        #expect(abs(power - 1) < 1e-6)
    }
    let subrange = render(renderer, start: 28, count: 12)
    #expect(subrange.left == Array(output.left[28..<40]))
    #expect(subrange.right == Array(output.right[28..<40]))
}

@Test func containedClipReturnsToPreviousAudio() {
    let a = UUID(), b = UUID()
    let track = Track(name: "Punch", clips: [
        Clip(sourceID: a, lengthFrames: 11),
        Clip(sourceID: b, lengthFrames: 5, timelineStartFrame: 3),
    ])
    let renderer = TimelineRenderer(snapshot: snapshot([track], [
        a: StereoBuffer(mono: Array(repeating: 0.5, count: 11)),
        b: StereoBuffer(mono: Array(repeating: -1, count: 5)),
    ]))
    let out = render(renderer, start: 2, count: 7)
    #expect(out.left[0] == 0.5 && out.left[1] == 0.5 && out.left[3] == -1)
    #expect(out.left == Array(out.left.reversed()))
}

@Test func tripleOverlapKeepsUnitPower() {
    let ids = [UUID(), UUID(), UUID()]
    let track = Track(name: "Stacked", clips: ids.enumerated().map { i, id in
        Clip(sourceID: id, lengthFrames: 30, timelineStartFrame: Int64(i * 5))
    })
    var power = [Float](repeating: 0, count: 40)
    // Isolate each contribution without changing the overlap geometry.
    for active in ids {
        var sources: [UUID: StereoBuffer] = [:]
        for id in ids {
            sources[id] = StereoBuffer(mono: Array(repeating: id == active ? 1 : 0, count: 30))
        }
        let samples = render(TimelineRenderer(snapshot: snapshot([track], sources)), count: 40).left
        for i in power.indices { power[i] += samples[i] * samples[i] }
    }
    #expect(power.allSatisfy { abs($0 - 1) < 1e-6 })
}
