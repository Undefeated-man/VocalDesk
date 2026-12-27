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

    /// Render from project zero through the measured decay, or an explicit tail.
    /// Returns the actual number of 48 kHz frames written, including the tail.
    @discardableResult
    public func export(snapshot: RenderSnapshot, to url: URL, format: ExportFormat? = nil,
                       tailFrames: Int64? = nil, progress: (@Sendable (Double) -> Void)? = nil) throws -> Int64 {
        guard let container = ExportFormat(rawValue: url.pathExtension.lowercased()),
              format == nil || format == container else { throw AudioError.unsupportedFormat }
        let tail = try ExportTail(snapshot: snapshot, requested: tailFrames)
        let manager = FileManager.default
        let directory = url.deletingLastPathComponent()
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        let staging = directory.appendingPathComponent(".\(UUID().uuidString).\(container.rawValue)")
        defer { try? manager.removeItem(at: staging) }
        let length = try write(snapshot: snapshot, tail: tail, to: staging, format: container, limitPeaks: true, progress: progress)
        if manager.fileExists(atPath: url.path) {
            _ = try manager.replaceItemAt(url, withItemAt: staging)
        } else {
            try manager.moveItem(at: staging, to: url)
        }
        progress?(1.0)
        return length
    }

    /// Exports each audible non-empty track as an individual 0:00-aligned stem file
    /// (`01-伴奏.wav`, `02-人声 1.wav`, etc.) inside `directory`.
    @discardableResult
    public func exportStems(
        snapshot: RenderSnapshot,
        toDirectory directory: URL,
        format: ExportFormat = .wav,
        includeEffects: Bool = true,
        progress: (@Sendable (_ fraction: Double, _ trackName: String, _ current: Int, _ total: Int) -> Void)? = nil
    ) throws -> [URL] {
        let hasSolo = snapshot.project.tracks.contains(where: \.isSolo)
        let activeTracks = snapshot.project.tracks.filter { track in
            guard !track.clips.isEmpty else { return false }
            return !track.isMuted && (!hasSolo || track.isSolo)
        }
        guard !activeTracks.isEmpty else { throw AudioError.emptyAudio }

        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        var exported: [URL] = []
        var usedNames: Set<String> = []
        let total = activeTracks.count

        for (index, track) in activeTracks.enumerated() {
            progress?(Double(index) / Double(total), track.name, index + 1, total)
            var isolated = track
            isolated.isMuted = false
            isolated.isSolo = false
            if !includeEffects {
                isolated.fxState = VocalFXState()
            }
            let stemProject = Project(
                bpm: snapshot.project.bpm,
                timeSignatureNumerator: snapshot.project.timeSignatureNumerator,
                tracks: [isolated],
                assets: snapshot.project.assets
            )
            let stemSnapshot = RenderSnapshot(project: stemProject, sources: snapshot.sources)
            guard stemSnapshot.endFrame > 0 else { continue }

            let cleaned = track.name
                .replacingOccurrences(of: "/", with: "-")
                .replacingOccurrences(of: ":", with: "-")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let baseName = String(format: "%02d-%@", index + 1, cleaned.isEmpty ? "轨道" : cleaned)
            var candidate = baseName
            var suffix = 2
            while usedNames.contains(candidate.lowercased()) {
                candidate = "\(baseName)-\(suffix)"
                suffix += 1
            }
            usedNames.insert(candidate.lowercased())

            let fileURL = directory.appendingPathComponent(candidate).appendingPathExtension(format.rawValue)
            let trackName = track.name
            try export(snapshot: stemSnapshot, to: fileURL, format: format) { trackFraction in
                let overall = (Double(index) + min(1.0, max(0.0, trackFraction))) / Double(total)
                progress?(overall, trackName, index + 1, total)
            }
            exported.append(fileURL)
        }
        guard !exported.isEmpty else { throw AudioError.emptyAudio }
        progress?(1.0, activeTracks.last?.name ?? "", total, total)
        return exported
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
        let tail = try ExportTail(snapshot: plan)
        try FileManager.default.createDirectory(at: audioFolder, withIntermediateDirectories: true)
        let assetID = UUID()
        let url = audioFolder.appendingPathComponent(assetID.uuidString + ".wav")
        do {
            _ = try write(snapshot: plan, tail: tail, to: url, format: .wav, limitPeaks: false)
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

    private func write(snapshot: RenderSnapshot, tail: ExportTail, to url: URL,
                       format: ExportFormat, limitPeaks: Bool,
                       progress: (@Sendable (Double) -> Void)? = nil) throws -> Int64 {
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
        var tail = tail
        var written: Int64 = 0
        var retries = 0
        var lastReported = -1.0
        let estimatedTotal = Double(max(1, snapshot.endFrame + min(tail.remaining, Int64(Project.renderSampleRate * 2))))
        progress?(0.0)
        while written < snapshot.endFrame || tail.remaining > 0 {
            try Task.checkCancellation()
            if let progress {
                let raw = min(0.98, Double(written) / estimatedTotal)
                if raw - lastReported >= 0.015 {
                    lastReported = raw
                    progress(raw)
                }
            }
            // Split at the exact project end so a short last clip never enters the fade.
            let inTail = written >= snapshot.endFrame
            let remaining = inTail ? tail.remaining : snapshot.endFrame - written
            let request = AVAudioFrameCount(min(remaining, Int64(output.frameCapacity)))
            switch try engine.renderOffline(request, to: output) {
            case .success:
                guard output.frameLength > 0, output.frameLength <= request else { throw AudioError.renderFailed }
                retries = 0
                if limitPeaks { limiter.process(output) }
                if inTail { tail.process(output) }
                try file.write(from: output)
                written += Int64(output.frameLength)
            case .cannotDoInCurrentContext where retries < 16:
                retries += 1
                Thread.sleep(forTimeInterval: 0.001)
            default:
                throw AudioError.renderFailed
            }
        }
        return written
    }
}

struct ExportTail {
    private static let silence: Float = pow(10, -90 / 20.0)
    private let automatic: Bool
    private let fade: Int64
    private var quietFrames: Int64 = 0
    private(set) var remaining: Int64

    init(snapshot: RenderSnapshot, requested: Int64? = nil) throws {
        automatic = requested == nil
        remaining = requested ?? (snapshot.hasAudibleReverb ? Int64(8 * Project.renderSampleRate) : 0)
        guard remaining >= 0, snapshot.endFrame > 0, snapshot.endFrame <= Int64.max - remaining else {
            throw AudioError.invalidRange
        }
        fade = min(remaining, Int64(0.010 * Project.renderSampleRate))
    }

    mutating func process(_ block: AVAudioPCMBuffer) {
        let channels = block.floatChannelData!
        let frames = Int64(block.frameLength)
        if automatic {
            let quiet = (0..<Int(frames)).allSatisfy {
                max(abs(channels[0][$0]), abs(channels[1][$0])) < Self.silence
            }
            // Require two blocks of quiet to cover pre-delay and sparse early reflections.
            quietFrames = quiet ? quietFrames + frames : 0
            if quietFrames >= 2 * Int64(ProjectPCM.blockSize) {
                remaining = min(remaining, max(frames, fade))
            }
        }

        // Smoothstep from unity to exact zero, including a fade split across blocks.
        let first = max(0, remaining - fade)
        if first < frames {
            for i in Int(first)..<Int(frames) {
                let t = Float(remaining - Int64(i) - 1) / Float(max(1, fade - 1))
                let gain = t * t * (3 - 2 * t)
                channels[0][i] *= gain
                channels[1][i] *= gain
            }
        }
        remaining -= frames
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
