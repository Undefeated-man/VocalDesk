import AVFoundation
import Foundation
import Synchronization
import VideoToolbox

/// Only the picture track participates in the loop, even when the file contains
/// longer audio tracks. At most one displayed picture and one lookahead are kept.
final class BackgroundVideoReader {
    struct Frame {
        let image: CGImage
        let transform: CGAffineTransform
    }

    private struct Source {
        let track: AVAssetTrack
        let range: CMTimeRange
        let transform: CGAffineTransform

        static func load(_ asset: AVURLAsset) async throws -> Source {
            guard let track = try await asset.loadTracks(withMediaType: .video).first else {
                throw VideoCoverError.video
            }
            let (range, transform) = try await track.load(.timeRange, .preferredTransform)
            guard range.start.isNumeric, range.duration.isNumeric, range.duration.seconds > 0 else {
                throw VideoCoverError.video
            }
            return Source(track: track, range: range, transform: transform)
        }
    }

    static func thumbnail(at url: URL) async throws -> CGImage {
        guard url.isFileURL else { throw VideoCoverError.video }
        let asset = AVURLAsset(url: url)
        let source = try await Source.load(asset)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 2560, height: 2560)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .positiveInfinity
        return try await generator.image(at: source.range.start).image
    }

    private let asset: AVURLAsset
    private let source: Source
    private var reader: AVAssetReader?
    private var output: AVAssetReaderTrackOutput?
    private var cycle = -1
    private var lastTarget: Double?
    private var current: Frame?
    private var upcoming: CMSampleBuffer?

    /// Called on the render worker, never on the UI thread.
    init(url: URL) throws {
        guard url.isFileURL else { throw VideoCoverError.video }
        let asset = AVURLAsset(url: url)
        self.asset = asset
        let loaded = DispatchSemaphore(value: 0)
        let result = Mutex<Result<Source, Error>>(.failure(VideoCoverError.video))
        Task.detached(priority: .userInitiated) {
            defer { loaded.signal() }
            do {
                let source = try await Source.load(asset)
                result.withLock { $0 = .success(source) }
            } catch {
                result.withLock { $0 = .failure(error) }
            }
        }
        loaded.wait()
        source = try result.withLock { try $0.get() }
    }

    private func startCycle(_ number: Int, from start: Double) throws {
        if reader?.status == .reading { reader?.cancelReading() }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: source.track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ])
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw VideoCoverError.video }
        reader.add(output)
        // Keep a little lookbehind for a seek between presentation times.
        let offset = max(0, start - source.range.start.seconds - 0.15)
        reader.timeRange = offset == 0 ? source.range : CMTimeRange(
            start: source.range.start + CMTime(seconds: offset, preferredTimescale: 60_000),
            end: source.range.end)
        guard reader.startReading() else { throw reader.error ?? VideoCoverError.video }
        self.reader = reader
        self.output = output
        cycle = number
        current = nil
        upcoming = try nextSample()
        if upcoming == nil && offset > 0 {
            // A long final held frame can start before the requested range.
            try startCycle(number, from: source.range.start.seconds)
        }
    }

    private func nextSample() throws -> CMSampleBuffer? {
        while let sample = output?.copyNextSampleBuffer() {
            if CMSampleBufferGetImageBuffer(sample) != nil { return sample }
        }
        guard reader?.status == .completed else { throw reader?.error ?? VideoCoverError.video }
        return nil
    }

    /// Decode sequentially during playback. Reopen at the target on scrub,
    /// instead of decoding every frame between the old and new playheads.
    func frame(at seconds: Double) throws -> Frame {
        let duration = source.range.duration.seconds
        let cycleIndex = Int((seconds + 1e-9) / duration)
        let target = source.range.start.seconds + seconds - Double(cycleIndex) * duration
        if cycleIndex != cycle || lastTarget.map({ target < $0 || target - $0 > 0.25 }) == true {
            try startCycle(cycleIndex, from: target)
        }
        lastTarget = target
        var selected: CMSampleBuffer?
        while let next = upcoming {
            if (current != nil || selected != nil) && next.presentationTimeStamp.seconds > target + 1e-9 { break }
            selected = next
            upcoming = try nextSample()
        }
        if let selected, let buffer = CMSampleBufferGetImageBuffer(selected) {
            var image: CGImage?
            guard VTCreateCGImageFromCVPixelBuffer(buffer, options: nil, imageOut: &image) == noErr,
                  let image else { throw VideoCoverError.video }
            current = Frame(image: image, transform: source.transform)
        }
        guard let current else { throw VideoCoverError.video }
        return current
    }

    deinit {
        if reader?.status == .reading { reader?.cancelReading() }
    }
}
