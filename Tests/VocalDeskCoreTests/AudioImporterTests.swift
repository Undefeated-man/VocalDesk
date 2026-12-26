import AudioToolbox
import AVFAudio
import Foundation
import Testing
@testable import VocalDeskCore

private func tone(format: AVAudioFormat, frames: AVAudioFrameCount) throws -> AVAudioPCMBuffer {
    let pcm = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
    pcm.frameLength = frames
    for i in 0..<Int(frames) {
        pcm.floatChannelData![0][i] = 0.25 * Float(sin(Double(i) * 2 * Double.pi * 440 / format.sampleRate))
    }
    return pcm
}

private func writeTone(to url: URL, frames: AVAudioFrameCount) throws {
    var settings: [String: Any] = [AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 1]
    if url.pathExtension == "m4a" {
        settings[AVFormatIDKey] = kAudioFormatMPEG4AAC
        settings[AVEncoderBitRateKey] = 96_000
    } else {
        settings[AVFormatIDKey] = kAudioFormatLinearPCM
        settings[AVLinearPCMBitDepthKey] = 16
        settings[AVLinearPCMIsFloatKey] = false
        settings[AVLinearPCMIsBigEndianKey] = url.pathExtension == "aiff"
    }
    let file = try AVAudioFile(
        forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
    defer { file.close() }
    try file.write(from: tone(format: file.processingFormat, frames: frames))
}

// Keep AVAudioFile fixtures on one actor. Parallel codec initialization can
// stall when CoreAudio component discovery is restricted.
@MainActor @Test(arguments: ["wav", "aiff"])
func importResamplesAndPersists(_ ext: String) throws {
    try checkImport(ext)
}

@MainActor @Test func importM4A() throws {
    try checkImport("m4a")
}

private func checkImport(_ ext: String) throws {
    try withAudioFolder { directory in
        let url = directory.appendingPathComponent("input.\(ext)")
        try writeTone(to: url, frames: 22_050)
        let imported = try AudioImporter().importAudio(from: url, into: directory)
        #expect(imported.asset.originalName == url.lastPathComponent)
        #expect(imported.asset.channelCount == 2 && imported.asset.sampleRate == 48_000)
        #expect(imported.asset.frameCount == Int64(imported.buffer.frameCount))
        #expect(abs(imported.buffer.frameCount - 24_000) <= (ext == "m4a" ? 1200 : 1))
        #expect(imported.buffer.left == imported.buffer.right)
        #expect((imported.buffer.left.max() ?? 0) > 0.2)
        let cache = directory.appendingPathComponent(imported.asset.cachedFileName)
        let file = try AVAudioFile(forReading: cache)
        #expect(file.fileFormat.commonFormat == .pcmFormatFloat32)
        #expect(file.fileFormat.sampleRate == 48_000 && file.fileFormat.channelCount == 2)
        #expect(file.length == imported.asset.frameCount)
        let reloaded = try AudioImporter().readCache(at: cache)
        #expect(reloaded == imported.buffer)
        #expect(imported.waveform == WaveformPyramid(buffer: reloaded))
    }
}

@MainActor @Test func importMP3Silence() throws {
    try withAudioFolder { directory in
        // MPEG-1 Layer III, 128 kb/s, 48 kHz, stereo, no padding. Zero side
        // information and zero granule lengths encode silence in each frame.
        let frame = Data([0xff, 0xfb, 0x94, 0x00]) + Data(repeating: 0, count: 380)
        var data = Data()
        for _ in 0..<20 { data.append(frame) }
        let url = directory.appendingPathComponent("silence.mp3")
        try data.write(to: url)
        let audio = try AudioImporter().importAudio(from: url, into: directory)
        #expect(audio.asset.frameCount >= 18 * 1152)
        #expect(audio.buffer.left.allSatisfy { abs($0) < 1e-6 })
        #expect(audio.buffer.right == audio.buffer.left)
    }
}

@MainActor @Test func failedImportLeavesNoCache() throws {
    try withAudioFolder { directory in
        let url = directory.appendingPathComponent("bad.wav")
        try Data([0, 1, 2, 3]).write(to: url)
        #expect(throws: (any Error).self) {
            _ = try AudioImporter().importAudio(from: url, into: directory)
        }
        let remaining = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        #expect(remaining == ["bad.wav"])
    }
}

@MainActor @Test func microphoneSinkDrainsPendingAudio() throws {
    try withAudioFolder { directory in
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1))
        let url = directory.appendingPathComponent("take.wav")
        let sink = try RecordingSink(format: format, url: url)
        let buffer = try tone(format: format, frames: 11_025)
        sink.receive(buffer.audioBufferList, frames: Int(buffer.frameLength))
        try sink.finish()
        let result = try AudioImporter().readCache(at: url)
        #expect(abs(result.frameCount - 12_000) <= 1)
        #expect(result.left == result.right)
        #expect((result.left.max() ?? 0) > 0.24)
    }
}

@MainActor @Test func exactBlockBoundaryRoundTrip() throws {
    try withAudioFolder { directory in
        let source = directory.appendingPathComponent("exact.wav")
        let file = try ProjectPCM.createFile(at: source)
        let chunk = try ProjectPCM.makeBuffer()
        chunk.frameLength = chunk.frameCapacity
        let data = try #require(chunk.floatChannelData)
        for i in 0..<Int(chunk.frameLength) {
            data[0][i] = Float(i) / Float(chunk.frameLength)
            data[1][i] = -data[0][i]
        }
        try file.write(from: chunk)
        try file.write(from: chunk)
        file.close()
        let result = try AudioImporter().importAudio(from: source, into: directory)
        let expected = Array(UnsafeBufferPointer(start: data[0], count: Int(chunk.frameLength)))
        #expect(result.buffer.left == expected + expected)
        #expect(result.buffer.right == result.buffer.left.map { -$0 })
    }
}
