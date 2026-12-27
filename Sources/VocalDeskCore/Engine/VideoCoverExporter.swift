import AVFoundation
import CoreVideo
import Foundation
import Synchronization
import VideoToolbox

public struct VideoCoverExporter: Sendable {
    public typealias Progress = @Sendable (Double, String) -> Void

    public init() {}

    /// Seek in the finished PCM so the limiter and effects keep their history.
    /// A prepared mix belongs to one immutable snapshot, including its measured tail.
    public final class Mix: Sendable {
        fileprivate let snapshot: RenderSnapshot
        fileprivate let url = FileManager.default.temporaryDirectory.appendingPathComponent("VocalDesk-\(UUID()).wav")
        fileprivate let samples: Int64
        public var duration: Double { Double(samples) / Project.renderSampleRate }

        public init(snapshot: RenderSnapshot, progress: (@Sendable (Double) -> Void)? = nil) throws {
            self.snapshot = snapshot
            samples = try OfflineExporter().export(snapshot: snapshot, to: url, format: .wav, progress: progress)
        }

        public func playerItem() -> AVPlayerItem { AVPlayerItem(url: url) }

        deinit { try? FileManager.default.removeItem(at: url) }
    }

    /// Synchronous, like OfflineExporter. Call on the workspace's I/O worker.
    public func exportVideo(snapshot: RenderSnapshot, config: VideoCoverConfig, to url: URL,
                            preparedMix: Mix? = nil, progress: Progress? = nil) throws {
        guard url.isFileURL, url.pathExtension.lowercased() == "mp4" else { throw VideoCoverError.writer }
        guard snapshot.endFrame > 0 else { throw AudioError.emptyAudio }
        if config.backgroundStyle == .customVideo && config.backgroundVideoURL == nil {
            throw VideoCoverError.video
        }
        let manager = FileManager.default
        let directory = url.deletingLastPathComponent()
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        let staging = directory.appendingPathComponent(".\(UUID()).mp4")
        defer { try? manager.removeItem(at: staging) }

        let mix: Mix
        if let preparedMix, preparedMix.snapshot === snapshot {
            mix = preparedMix
        } else {
            mix = try Mix(snapshot: snapshot) { fraction in
                progress?(0.20 * fraction, "正在渲染混音")
            }
        }
        progress?(0.20, "正在准备封面")
        try withExtendedLifetime(mix) {
            try writeMovie(wav: mix.url, samples: mix.samples, config: config, to: staging, progress: progress)
        }
        if manager.fileExists(atPath: url.path) {
            guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true
            else { throw VideoCoverError.writer }
            _ = try manager.replaceItemAt(url, withItemAt: staging)
        } else {
            try manager.moveItem(at: staging, to: url)
        }
        progress?(1, "导出完成")
    }

    private func videoSettings(for ratio: VideoAspectRatio) -> [String: Any] {
        [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: ratio.pixelWidth,
            AVVideoHeightKey: ratio.pixelHeight,
            AVVideoEncoderSpecificationKey: [
                kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder as String: true
            ],
            AVVideoCompressionPropertiesKey: [
                AVVideoExpectedSourceFrameRateKey: MovieFrames.fps,
                AVVideoAverageBitRateKey: 5_000_000,
                AVVideoMaxKeyFrameIntervalKey: MovieFrames.fps * 5,
                AVVideoAllowFrameReorderingKey: false,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel
            ]
        ]
    }

    private func writeMovie(wav: URL, samples: Int64, config: VideoCoverConfig, to url: URL,
                            progress: Progress?) throws {
        let renderer = try VideoCoverRenderer(config: config)
        // The background has a video-only reader. The sole audio input below
        // always receives the project's bounced WAV, never media from that reader.
        let background = config.backgroundStyle == .customVideo
            ? try config.backgroundVideoURL.map(BackgroundVideoReader.init) : nil
        let pcm = try MovieAudio(wav: wav)

        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let ratio = config.aspectRatio
        let video = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings(for: ratio))
        let audio = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: Project.renderSampleRate,
            AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 256_000
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: ratio.pixelWidth,
            kCVPixelBufferHeightKey as String: ratio.pixelHeight,
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any]
        ])
        guard writer.canAdd(video) else { throw VideoCoverError.writer }
        writer.add(video)
        guard writer.canAdd(audio) else { throw AudioError.audioComponentsUnavailable }
        writer.add(audio)

        defer { if writer.status == .writing { writer.cancelWriting() } }
        guard writer.startWriting() else { throw writer.error ?? VideoCoverError.writer }
        writer.startSession(atSourceTime: .zero)
        guard let pool = adaptor.pixelBufferPool else { throw VideoCoverError.frame }
        // Use the actual bounced length, including any measured reverb decay.
        let end = CMTime(value: samples, timescale: CMTimeScale(Project.renderSampleRate))
        let count = end.convertScale(MovieFrames.fps, method: .roundTowardPositiveInfinity).value
        var frames = MovieFrames(config: config, renderer: renderer, video: background, pool: pool, endSec: end.seconds)
        var index: Int64 = 0
        var audioDone = false
        var lastReport = 0.0
        // Drain both inputs on the same worker. Waiting on just one track can
        // deadlock the interleaver when the other track has fallen behind.
        while index < count || !audioDone {
            guard writer.status == .writing else { throw writer.error ?? VideoCoverError.writer }
            let advanced = try autoreleasepool {
                var advanced = false
                if !audioDone && audio.isReadyForMoreMediaData {
                    if let sample = try pcm.nextSample() {
                        guard audio.append(sample) else { throw writer.error ?? VideoCoverError.writer }
                    } else {
                        audio.markAsFinished()
                        audioDone = true
                    }
                    advanced = true
                }
                if index < count && video.isReadyForMoreMediaData {
                    let time = CMTime(value: index, timescale: MovieFrames.fps)
                    let buffer = try frames.buffer(at: time.seconds)
                    guard adaptor.append(buffer, withPresentationTime: time)
                    else { throw writer.error ?? VideoCoverError.writer }
                    index += 1
                    if index == count { video.markAsFinished() }
                    let fraction = Double(index) / Double(count)
                    if fraction - lastReport >= 0.01 {
                        progress?(0.20 + 0.79 * fraction, "正在编码视频与音频")
                        lastReport = fraction
                    }
                    advanced = true
                }
                return advanced
            }
            if !advanced { Thread.sleep(forTimeInterval: 0.0005) }
        }
        progress?(0.99, "正在写入 MP4")
        writer.endSession(atSourceTime: end)
        let done = DispatchSemaphore(value: 0)
        writer.finishWriting { done.signal() }
        done.wait()
        guard writer.status == .completed else { throw writer.error ?? VideoCoverError.writer }
    }
}

/// OfflineExporter already writes 48 kHz stereo Float32 PCM. Preserve the original
/// samples and timestamps without invoking a second audio converter.
final class MovieAudio {
    private let reader: AVAssetReader
    private let output: AVAssetReaderTrackOutput

    init(wav: URL) throws {
        let asset = AVURLAsset(url: wav)
        let loaded = DispatchSemaphore(value: 0)
        let result = Mutex<Result<AVAssetTrack, Error>>(.failure(VideoCoverError.audio))
        asset.loadTracks(withMediaType: .audio) { tracks, error in
            result.withLock { value in
                if let track = tracks?.first { value = .success(track) }
                else { value = .failure(error ?? VideoCoverError.audio) }
            }
            loaded.signal()
        }
        loaded.wait()
        let track = try result.withLock { try $0.get() }
        reader = try AVAssetReader(asset: asset)
        output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw VideoCoverError.audio }
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? VideoCoverError.audio }
    }

    func nextSample() throws -> CMSampleBuffer? {
        // A passthrough reader can emit a trailing marker with no format or PTS.
        while let sample = output.copyNextSampleBuffer() {
            if CMSampleBufferGetNumSamples(sample) > 0 { return sample }
        }
        guard reader.status == .completed else { throw reader.error ?? VideoCoverError.audio }
        return nil
    }

    deinit {
        if reader.status == .reading { reader.cancelReading() }
    }
}

/// A forward-only cursor, so looking up all frames costs O(frames + screens).
struct SubtitleFrameCursor {
    struct State: Equatable {
        let index: Int?
        let alpha: UInt8
    }

    let screens: [SubtitleScreen]
    let endSec: Double
    private var next = 0

    init(screens: [SubtitleScreen], endSec: Double) {
        self.screens = screens.sorted { $0.startSec < $1.startSec }
        self.endSec = endSec
    }

    mutating func state(at t: Double) -> State {
        while next < screens.count && screens[next].startSec <= t { next += 1 }
        guard let cue = SubtitleTimelineBuilder.cue(at: t, in: screens, endSec: endSec, next: next),
              cue.alpha > 0 else { return State(index: nil, alpha: 0) }
        return State(index: cue.index, alpha: cue.alpha)
    }
}

private struct MovieFrames {
    static let fps: CMTimeScale = 24
    private let renderer: VideoCoverRenderer
    private let video: BackgroundVideoReader?
    private let still: Bool
    private let pool: CVPixelBufferPool
    private var cursor: SubtitleFrameCursor
    private var cached: (state: SubtitleFrameCursor.State, buffer: CVPixelBuffer)?

    init(config: VideoCoverConfig, renderer: VideoCoverRenderer, video: BackgroundVideoReader?,
         pool: CVPixelBufferPool, endSec: Double) {
        self.renderer = renderer
        self.video = video
        still = config.backgroundStyle == .customImage
        self.pool = pool
        cursor = SubtitleFrameCursor(screens: config.screens, endSec: endSec)
    }

    mutating func buffer(at time: Double) throws -> CVPixelBuffer {
        let state = cursor.state(at: time)
        if still, let cached, cached.state == state { return cached.buffer }
        let videoFrame = try video?.frame(at: time)
        // The encoder may still own earlier buffers. Never draw into a submitted buffer.
        var output: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &output) == kCVReturnSuccess,
              let buffer = output, CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess
        else { throw VideoCoverError.frame }
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let data = CVPixelBufferGetBaseAddress(buffer) else { throw VideoCoverError.frame }
        let text = state.index.map { cursor.screens[$0].text } ?? ""
        try renderer.draw(text: text, alpha: CGFloat(state.alpha) / 255,
                          data: data, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                          time: time, videoFrame: videoFrame)
        if still { cached = (state, buffer) }
        return buffer
    }
}
