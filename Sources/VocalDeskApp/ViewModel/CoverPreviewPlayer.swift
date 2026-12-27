import AVFoundation
import VocalDeskCore

@MainActor
protocol CoverPreviewPlayer: AnyObject {
    var currentTime: TimeInterval { get }
    var isPlaying: Bool { get }
    var failed: Bool { get }
    func play(from time: Double, until end: Double?)
    func setEnd(_ end: Double?)
    func pause()
    func stop()
}

/// Enforce the cut on the media clock, even if the next canvas frame is late.
@MainActor
final class CoverMixPlayer: CoverPreviewPlayer {
    private let player: AVPlayer
    private var seek: Task<Void, Never>?
    private var pendingTime: Double?
    private var seekFailed = false

    init(item: AVPlayerItem) {
        player = AVPlayer(playerItem: item)
        player.actionAtItemEnd = .pause
    }

    var currentTime: Double { pendingTime ?? player.currentTime().seconds }
    var isPlaying: Bool { pendingTime != nil || player.rate > 0 }
    var failed: Bool { seekFailed || player.status == .failed || player.currentItem?.status == .failed }

    private func timestamp(_ seconds: Double) -> CMTime {
        CMTime(value: Int64((seconds * Project.renderSampleRate).rounded()),
               timescale: CMTimeScale(Project.renderSampleRate))
    }

    func setEnd(_ end: Double?) {
        player.currentItem?.forwardPlaybackEndTime = end.map(timestamp) ?? .invalid
    }

    func play(from time: Double, until end: Double?) {
        pause()
        setEnd(end)
        pendingTime = time
        seekFailed = false
        let target = timestamp(time)
        // A new row can be earlier than the previous playhead. Do not resume
        // against its new end time until the matching seek has completed.
        seek = Task { [weak self, player] in
            guard !Task.isCancelled else { return }
            let ready = await player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
            guard !Task.isCancelled, let self else { return }
            self.pendingTime = nil
            self.seekFailed = !ready
            if ready { player.play() }
        }
    }

    func pause() {
        seek?.cancel()
        seek = nil
        pendingTime = nil
        player.pause()
    }

    func stop() {
        pause()
        player.replaceCurrentItem(with: nil)
    }
}
