import Testing
import VocalDeskCore

@Test func extremaUseBothChannelsAndPreservePartialBuckets() {
    var left = [Float](repeating: 0.1, count: 4097)
    var right = left
    left[63] = 0.7
    right[64] = -0.8
    left[4096] = 0.3
    right[4096] = 0.3
    let pyramid = WaveformPyramid(buffer: StereoBuffer(left: left, right: right))
    #expect(pyramid.levels.map(\.framesPerBucket) == [64, 512, 4096])
    #expect(pyramid.levels.map { $0.peaks.count } == [65, 9, 2])
    #expect(pyramid.levels[0].peaks[0].max == 0.7)
    #expect(pyramid.levels[0].peaks[0].min == 0.1)
    #expect(pyramid.levels[2].peaks[0].min == -0.8)
    #expect(pyramid.levels[2].peaks[1].min == 0.3)
    #expect(pyramid.level(framesPerPixel: 600).framesPerBucket == 512)
    #expect(WaveformPyramid(buffer: StereoBuffer(mono: [])).levels.allSatisfy { $0.peaks.isEmpty })
}
