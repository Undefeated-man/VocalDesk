import AVFAudio
import Testing
@testable import VocalDeskCore

@Test func limiterPreservesQuietSamplesAndReleasesAcrossBlocks() throws {
    var limiter = PeakLimiter()
    let block = try ProjectPCM.makeBuffer()
    let channels = try #require(block.floatChannelData)
    block.frameLength = 2
    channels[0][0] = 0.5
    channels[1][0] = -0.75
    channels[0][1] = 2
    channels[1][1] = -1
    limiter.process(block)
    #expect(channels[0][0] == 0.5 && channels[1][0] == -0.75)
    #expect(channels[0][1] <= 1 && channels[0][1] >= 0.95)
    #expect(channels[1][1] == channels[0][1] * -0.5)
    block.frameLength = 2400
    channels[0].update(repeating: 0.5, count: 2400)
    channels[1].update(repeating: 0.25, count: 2400)
    limiter.process(block)
    #expect(abs(channels[0][0] - 0.25) < 0.001)
    #expect(abs(channels[0][2399] - 0.40803) < 0.0001)
    #expect(channels[1][2399] == channels[0][2399] * 0.5)
}
