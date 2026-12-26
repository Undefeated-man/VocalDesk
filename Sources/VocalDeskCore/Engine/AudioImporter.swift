import AudioToolbox
import AVFAudio
import Foundation

public enum AudioError: Error, Equatable {
    case unsupportedFormat
    case emptyAudio
    case conversionFailed
    case invalidRange
    case missingTrack
    case renderFailed
    case audioComponentsUnavailable
    case microphonePermissionRequired
    case inputUnavailable
    case outputUnavailable
    case alreadyRecording
    case captureOverrun
    case deviceProperty(OSStatus)
}

public struct ImportedAudio: Sendable {
    public let asset: AudioSourceAsset
    public let waveform: WaveformPyramid
    public let buffer: StereoBuffer

    init(id: UUID, originalName: String, file: URL, buffer: StereoBuffer) {
        self.buffer = buffer
        waveform = WaveformPyramid(buffer: buffer)
        asset = AudioSourceAsset(
            id: id, originalName: originalName, cachedFileName: file.lastPathComponent,
            frameCount: Int64(buffer.frameCount))
    }
}

enum ProjectPCM {
    static let format = AVAudioFormat(standardFormatWithSampleRate: Project.renderSampleRate, channels: 2)!
    static let blockSize: AVAudioFrameCount = 4096

    static func requireAudioComponents() throws {
        // AVFAudio can raise an Objective-C exception if no system audio units
        // are registered. Report that condition before requesting an I/O unit or codec.
        var any = AudioComponentDescription()
        guard AudioComponentCount(&any) > 0 else { throw AudioError.audioComponentsUnavailable }
    }

    static func createFile(at url: URL) throws -> AVAudioFile {
        let disk = AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: Project.renderSampleRate,
            channels: 2, interleaved: true)!
        return try AVAudioFile(
            forWriting: url, settings: disk.settings, commonFormat: .pcmFormatFloat32, interleaved: false)
    }

    static func makeBuffer(format: AVAudioFormat = format) throws -> AVAudioPCMBuffer {
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: blockSize) else {
            throw AudioError.unsupportedFormat
        }
        return buffer
    }

    static func read(_ file: AVAudioFile, consume: (AVAudioPCMBuffer) throws -> Void) throws {
        let block = try makeBuffer(format: file.processingFormat)
        var remaining = file.length
        while remaining > 0 {
            let count = min(Int64(block.frameCapacity), remaining)
            try file.read(into: block, frameCount: AVAudioFrameCount(count))
            if block.frameLength == 0 { break }
            try consume(block)
            remaining -= Int64(block.frameLength)
        }
    }
}

/// Used on a worker thread for both file imports and microphone takes. Supply each
/// input buffer once, then send nil at EOF to flush the sample-rate converter.
final class PCMFileWriter {
    private let converter: AVAudioConverter
    private let file: AVAudioFile
    private let output: AVAudioPCMBuffer

    init(inputFormat: AVAudioFormat, url: URL) throws {
        guard let converter = AVAudioConverter(from: inputFormat, to: ProjectPCM.format) else {
            throw AudioError.unsupportedFormat
        }
        if inputFormat.channelCount == 1 { converter.channelMap = [0, 0] }
        if inputFormat.channelCount > 2 { converter.downmix = true }
        self.converter = converter
        output = try ProjectPCM.makeBuffer()
        file = try ProjectPCM.createFile(at: url)
    }

    func write(_ input: AVAudioPCMBuffer?, observe: (AVAudioPCMBuffer) -> Void = { _ in }) throws {
        var pending = input
        while true {
            var error: NSError?
            output.frameLength = 0
            let status = converter.convert(to: output, error: &error) { _, status in
                if let buffer = pending {
                    pending = nil
                    status.pointee = .haveData
                    return buffer
                }
                status.pointee = input == nil ? .endOfStream : .noDataNow
                return nil
            }
            if let error { throw error }
            if status == .error { throw AudioError.conversionFailed }
            if output.frameLength > 0 {
                try file.write(from: output)
                observe(output)
            }
            if status == .inputRanDry || status == .endOfStream { break }
            guard status == .haveData, output.frameLength > 0 else { throw AudioError.conversionFailed }
        }
    }

    func close() { file.close() }
}

private struct PCMAccumulator {
    var left: [Float] = []
    var right: [Float] = []

    mutating func append(_ pcm: AVAudioPCMBuffer) {
        let data = pcm.floatChannelData!
        let count = Int(pcm.frameLength)
        left.append(contentsOf: UnsafeBufferPointer(start: data[0], count: count))
        right.append(contentsOf: UnsafeBufferPointer(start: data[1], count: count))
    }

    func result() throws -> StereoBuffer {
        guard !left.isEmpty else { throw AudioError.emptyAudio }
        return StereoBuffer(left: left, right: right)
    }
}

public struct AudioImporter: Sendable {
    public init() {}

    /// AVAudioFile decodes the input codec. Conversion and the waveform use the
    /// resulting project frames, including any partial final block.
    public func importAudio(from url: URL, into audioFolder: URL) throws -> ImportedAudio {
        let input = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        if input.fileFormat.streamDescription.pointee.mFormatID != kAudioFormatLinearPCM {
            try ProjectPCM.requireAudioComponents()
        }
        try FileManager.default.createDirectory(at: audioFolder, withIntermediateDirectories: true)
        let id = UUID()
        let cache = audioFolder.appendingPathComponent(id.uuidString + ".caf")
        do {
            let writer = try PCMFileWriter(inputFormat: input.processingFormat, url: cache)
            defer { writer.close() }
            var collected = PCMAccumulator()
            try ProjectPCM.read(input) { chunk in
                try writer.write(chunk) { collected.append($0) }
            }
            try writer.write(nil) { collected.append($0) }
            return try ImportedAudio(
                id: id, originalName: url.lastPathComponent, file: cache, buffer: collected.result())
        } catch {
            try? FileManager.default.removeItem(at: cache)
            throw error
        }
    }

    /// Reload a cache or bounce without a second conversion or duplicate file.
    public func readCache(at url: URL) throws -> StereoBuffer {
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        return try readCache(file)
    }

    func readCache(_ file: AVAudioFile) throws -> StereoBuffer {
        guard file.processingFormat.sampleRate == Project.renderSampleRate,
              file.processingFormat.channelCount == 2 else { throw AudioError.unsupportedFormat }
        var collected = PCMAccumulator()
        try ProjectPCM.read(file) { collected.append($0) }
        return try collected.result()
    }
}
