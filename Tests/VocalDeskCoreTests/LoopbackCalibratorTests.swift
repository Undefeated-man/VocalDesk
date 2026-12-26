import Foundation
import Testing
import VocalDeskCore

@Test(arguments: [0, 1, 734, 24000])
func loopbackDetectsSampleDelay(_ delay: Int) {
    var reference = [Float](repeating: 0, count: 128)
    reference[17] = 1
    var take = [Float](repeating: 0, count: delay + 128)
    take[delay + 17] = -0.63
    let measured = LoopbackCalibrator.measureRoundTripLatencyFrames(
        referenceClick: reference, recordedSignal: take, sampleRate: 48_000)
    #expect(measured == Int64(delay))
}

@Test func loopbackMatchesBurstAtLastPossibleLagAndRejectsSilence() {
    let burst: [Float] = [0.5, -0.9, -0.6, 0.8, -0.2, 0.3]
    let take: [Float] = [1, 0, 0, 0, 0, 0, 0] + burst
    #expect(LoopbackCalibrator.measureRoundTripLatencyFrames(referenceClick: burst, recordedSignal: take) == 7)
    #expect(LoopbackCalibrator.measureRoundTripLatencyFrames(referenceClick: [1], recordedSignal: [0, 0]) == nil)
    #expect(LoopbackCalibrator.measureRoundTripLatencyFrames(referenceClick: [], recordedSignal: take) == nil)
}

@Test func calibrationSurvivesReopenPerRouteAndRate() throws {
    try withAudioFolder { folder in
        let url = folder.appending(path: "Settings/latency.json")
        let store = CalibrationProfileStore(url: url)
        #expect(try store.profile(inputUID: "mic", outputUID: "dac") == nil)
        try store.save(CalibrationProfile(inputUID: "mic", outputUID: "dac", roundTripLatencyFrames: 127))
        try store.save(CalibrationProfile(inputUID: "mic", outputUID: "pods", roundTripLatencyFrames: 5120))
        try store.save(CalibrationProfile(inputUID: "mic", outputUID: "dac", sampleRate: 44_100,
                                          roundTripLatencyFrames: 117))
        let latest = CalibrationProfile(inputUID: "mic", outputUID: "dac", roundTripLatencyFrames: 128)
        try store.save(latest)
        let reopened = CalibrationProfileStore(url: url)
        #expect(try reopened.profile(inputUID: "mic", outputUID: "dac") == latest)
        #expect(try reopened.profile(inputUID: "mic", outputUID: "pods")?.roundTripLatencyFrames == 5120)
        #expect(try reopened.profile(inputUID: "mic", outputUID: "dac", sampleRate: 44_100)?.roundTripLatencyFrames == 117)
        #expect(try reopened.profile(inputUID: "other", outputUID: "dac") == nil)
    }
}
