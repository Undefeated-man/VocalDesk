import AVFAudio
import AudioToolbox
import Foundation

public enum ExportFormat: String, CaseIterable, Sendable {
    case wav, m4a

    fileprivate func createFile(at url: URL) throws -> AVAudioFile {
        switch self {
        case .wav:
            return try ProjectPCM.createFile(at: url)
        case .m4a:
            let settings: [String: Any] = [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: Project.renderSampleRate,
                AVNumberOfChannelsKey: 2,
                AVEncoderBitRateKey: 256_000
            ]
            return try AVAudioFile(forWriting: url, settings: settings,
                                   commonFormat: .pcmFormatFloat32, interleaved: false)
        }
    }
}

public struct TrackBounce: Sendable {
    public let clip: Clip
    public let audio: ImportedAudio
}

public struct OfflineExporter: Sendable {
    public init() {}

    /// Render from project zero. A wet mix defaults to a two-second reverb tail.
    /// The return value includes the tail, in 48 kHz frames.
    @discardableResult
    public func export(snapshot: RenderSnapshot, to url: URL, format: ExportFormat? = nil,
                       tailFrames: Int64? = nil) throws -> Int64 {
        guard let container = ExportFormat(rawValue: url.pathExtension.lowercased()),
              format == nil || format == container else { throw AudioError.unsupportedFormat }
        let tail = tailFrames ?? snapshot.reverbTailFrames
        guard tail >= 0, snapshot.endFrame > 0, snapshot.endFrame <= Int64.max - tail else {
            throw AudioError.invalidRange
        }
        let length = snapshot.endFrame + tail
        let manager = FileManager.default
        let directory = url.deletingLastPathComponent()
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        let staging = directory.appendingPathComponent(".\(UUID().uuidString).\(container.rawValue)")
        defer { try? manager.removeItem(at: staging) }
        try write(snapshot: snapshot, tail: tail, to: staging, format: container, limitPeaks: true)
        if manager.fileExists(atPath: url.path) {
            _ = try manager.replaceItemAt(url, withItemAt: staging)
        } else {
            try manager.moveItem(at: staging, to: url)
        }
        return length
    }

    /// Render an isolated stem before track fader, pan and latency. In-place clip
    /// consolidation opts out of printing effects so the original inserts stay editable.
    public func bounceTrack(
        id: UUID, snapshot: RenderSnapshot, into audioFolder: URL, includeEffects: Bool = true
    ) throws -> TrackBounce {
        guard let track = snapshot.project.tracks.first(where: { $0.id == id }) else {
            throw AudioError.missingTrack
        }
        guard let origin = track.clips.map(\.timelineStartFrame).min() else { throw AudioError.emptyAudio }
        var clips = track.clips
        for i in clips.indices {
            let (relative, overflow) = clips[i].timelineStartFrame.subtractingReportingOverflow(origin)
            guard !overflow else { throw AudioError.invalidRange }
            clips[i].timelineStartFrame = relative
        }
        let stem = Track(name: track.name, role: track.role, clips: clips,
                         fxState: includeEffects ? track.fxState : .init())
        let plan = RenderSnapshot(project: Project(tracks: [stem]), sources: snapshot.sources)
        guard plan.endFrame > 0 else { throw AudioError.emptyAudio }
        guard plan.endFrame <= Int64.max - plan.reverbTailFrames else { throw AudioError.invalidRange }
        try FileManager.default.createDirectory(at: audioFolder, withIntermediateDirectories: true)
        let assetID = UUID()
        let url = audioFolder.appendingPathComponent(assetID.uuidString + ".wav")
        do {
            try write(snapshot: plan, tail: plan.reverbTailFrames, to: url, format: .wav, limitPeaks: false)
            let buffer = try AudioImporter().readCache(at: url)
            let audio = ImportedAudio(
                id: assetID, originalName: track.name + ".wav", file: url, buffer: buffer)
            let clip = Clip(sourceID: assetID, name: track.name, lengthFrames: audio.asset.frameCount,
                            timelineStartFrame: origin)
            return TrackBounce(clip: clip, audio: audio)
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    private func write(snapshot: RenderSnapshot, tail: Int64, to url: URL,
                       format: ExportFormat, limitPeaks: Bool) throws {
        let graph = try PlaybackGraph(snapshot: snapshot, start: 0, offline: true)
        let engine = graph.engine
        let output = try ProjectPCM.makeBuffer(format: engine.manualRenderingFormat)
        let file = try format.createFile(at: url)
        defer {
            graph.engine.stop()
            file.close()
        }
        engine.prepare()
        try engine.start()
        var limiter = PeakLimiter()
        var remaining = snapshot.endFrame + tail
        // A cathedral can still be ringing after two seconds. Fade only the tail's
        // last 50 ms, never a source sample, even across a partial final render block.
        let fade = min(tail, Int64(0.05 * Project.renderSampleRate))
        var retries = 0
        while remaining > 0 {
            let request = AVAudioFrameCount(min(remaining, Int64(output.frameCapacity)))
            switch try engine.renderOffline(request, to: output) {
            case .success:
                guard output.frameLength > 0, output.frameLength <= request else { throw AudioError.renderFailed }
                retries = 0
                if limitPeaks { limiter.process(output) }
                let first = max(0, remaining - fade)
                if first < Int64(output.frameLength), let channels = output.floatChannelData {
                    for i in Int(first)..<Int(output.frameLength) {
                        let gain = Float(remaining - Int64(i) - 1) / Float(fade)
                        channels[0][i] *= gain
                        channels[1][i] *= gain
                    }
                }
                try file.write(from: output)
                remaining -= Int64(output.frameLength)
            case .cannotDoInCurrentContext where retries < 16:
                retries += 1
                Thread.sleep(forTimeInterval: 0.001)
            default:
                throw AudioError.renderFailed
            }
        }
    }
}

/// Zero-lookahead, stereo-linked sample peak limiter. Unity below the knee
/// until a peak triggers gain reduction. Instant attack and 50 ms release.
struct PeakLimiter {
    private var gain = 1.0
    private let release = 1 - exp(-1 / (0.05 * Project.renderSampleRate))

    mutating func process(_ buffer: AVAudioPCMBuffer) {
        let data = buffer.floatChannelData!
        let knee = 0.95
        for i in 0..<Int(buffer.frameLength) {
            let peak = Double(max(abs(data[0][i]), abs(data[1][i])))
            gain += (1 - gain) * release
            if peak > knee {
                let ceiling = knee + (1 - knee) * tanh((peak - knee) / (1 - knee))
                gain = min(gain, ceiling / peak)
            }
            data[0][i] *= Float(gain)
            data[1][i] *= Float(gain)
        }
    }
}
