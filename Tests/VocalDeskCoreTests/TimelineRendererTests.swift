import Dispatch
import Foundation
import Synchronization
import Testing
import VocalDeskCore

@Test func trimmedSourceAndFades() {
    let id = UUID()
    let source = StereoBuffer(mono: [99, 99, 1, 2, 3, 4, 5, 6, 7])
    let clip = Clip(sourceID: id, srcStartFrame: 2, lengthFrames: 7, timelineStartFrame: 93,
                    fadeInFrames: 3, fadeOutFrames: 3, gain: 0.5)
    let track = Track(name: "Lead", clips: [clip])
    let renderer = TimelineRenderer(snapshot: snapshot([track], [id: source]))
    let output = render(renderer, start: 92, count: 9, trackID: track.id)
    #expect(output.left == [0, 0, 0.5, 1.5, 2, 2.5, 1.5, 0, 0])
    #expect(output.right == output.left)
    #expect(render(renderer, start: 97, count: 3).left == [2.5, 1.5, 0])
    #expect(render(renderer, start: 94, count: 3, trackID: UUID()).left == [0, 0, 0])
}

@Test func muteSoloAndStereoBalance() {
    let id = UUID()
    let sources = [id: StereoBuffer(left: [1], right: [-0.5])]
    let clip = Clip(sourceID: id, lengthFrames: 1)
    var a = Track(name: "Left", clips: [clip], volume: 1.25, pan: -1)
    var b = Track(name: "Right", clips: [clip], volume: 0.5, pan: 0.5)
    let renderer = TimelineRenderer(snapshot: snapshot([a, b], sources))
    #expect(render(renderer, count: 1) == StereoBuffer(left: [1.5], right: [-0.25]))
    a.isSolo = true
    renderer.replaceSnapshot(snapshot([a, b], sources))
    #expect(render(renderer, count: 1) == StereoBuffer(left: [1.25], right: [0]))
    a.isMuted = true
    b.isSolo = true
    renderer.replaceSnapshot(snapshot([a, b], sources))
    #expect(render(renderer, count: 1) == StereoBuffer(left: [0.25], right: [-0.25]))
    b.pan = 10
    b.volume = 3
    #expect(b.pan == 1 && b.volume == 1.5)
    b.pan = -10
    b.volume = -1
    #expect(b.pan == -1 && b.volume == 0)
}

@Test func missingAndShortSourcesAreBounded() {
    let id = UUID()
    let track = Track(name: "Edits", clips: [
        Clip(sourceID: UUID(), lengthFrames: 10),
        Clip(sourceID: id, srcStartFrame: 2, lengthFrames: 999, timelineStartFrame: -1),
        Clip(sourceID: id, srcStartFrame: 10, lengthFrames: 12, timelineStartFrame: 3),
        Clip(sourceID: id, lengthFrames: 5, timelineStartFrame: .max),
    ])
    let plan = snapshot([track], [id: StereoBuffer(mono: [1, 2, 3, 4])])
    #expect(plan.endFrame == 1)
    #expect(render(TimelineRenderer(snapshot: plan), start: -2, count: 5).left == [0, 3, 4, 0, 0])
}

@Test func concurrentEditsDoNotTearBlocks() {
    let id = UUID()
    let track = Track(name: "Take", clips: [Clip(sourceID: id, lengthFrames: 128)])
    let plans = [Float(0.25), Float(-0.75)].map {
        snapshot([track], [id: StereoBuffer(mono: Array(repeating: $0, count: 128))])
    }
    let renderer = TimelineRenderer(snapshot: plans[0])
    let torn = Atomic<Bool>(false)
    DispatchQueue.concurrentPerform(iterations: 4) { worker in
        for i in 0..<200 {
            if worker.isMultiple(of: 2) {
                renderer.replaceSnapshot(plans[i % 2])
            } else {
                let block = render(renderer, count: 128)
                let first = block.left[0]
                if (first != 0.25 && first != -0.75) || !block.left.allSatisfy({ $0 == first })
                    || block.left != block.right {
                    torn.store(true, ordering: .relaxed)
                }
            }
        }
    }
    let detected = torn.load(ordering: .relaxed)
    #expect(!detected)
}
