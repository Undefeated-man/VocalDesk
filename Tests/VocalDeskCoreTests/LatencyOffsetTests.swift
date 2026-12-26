import Foundation
import Testing
@testable import VocalDeskCore

@Test func signedLatencyShiftsExactlyOnce() {
    let id = UUID()
    let clip = Clip(sourceID: id, srcStartFrame: 2, lengthFrames: 4, timelineStartFrame: 1000)
    for (ms, expected) in [(-12.5, 401), (-0.02, 1000), (0, 1001), (1.375, 1067), (10, 1481)] {
        let track = Track(name: "Vocal", clips: [clip], latencyOffsetMs: ms)
        let plan = snapshot([track], [id: StereoBuffer(mono: [0, 0, 0, 1, 0, 0])])
        let samples = render(TimelineRenderer(snapshot: plan), count: 1600).left
        #expect(samples.firstIndex(of: 1) == expected)
        #expect(samples.reduce(0, +) == 1)
    }
}

@Test func hardwareDelayAddsBothClockDomains() {
    let input = HardwareLatency.Path(sampleRate: 44_100, deviceFrames: 310, safetyFrames: 100, streamFrames: 31)
    let output = HardwareLatency.Path(sampleRate: 96_000, deviceFrames: 96, safetyFrames: 60, streamFrames: 36)
    #expect(HardwareLatency(input: input, output: output).baselineFrames == 576)
}
