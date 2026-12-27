import CoreGraphics
import Foundation
import Observation
import VocalDeskCore

/// Keep the entire sheet local to one immutable mix, including on panel cancellation.
@MainActor @Observable
final class VideoCoverDraft {
    let snapshot: RenderSnapshot
    let initialConfig: VideoCoverConfig
    var config: VideoCoverConfig {
        didSet {
            refreshAudition()
            resolveScreen()
        }
    }
    var selectedID: UUID?
    private(set) var cover: CGImage?
    private(set) var videoThumbnail: CGImage?
    private(set) var loading = false
    var error: String?

    private(set) var audioDuration: Double
    private(set) var previewTime = 0.0
    private(set) var previewPlaying = false
    private(set) var activeScreenID: UUID?
    private struct Audition: Equatable {
        let id: UUID
        let start, end: Double
    }
    private var audition: Audition?
    var auditioningID: UUID? { audition?.id }
    var playingSong: Bool { previewPlaying && audition == nil }
    private(set) var preparingPreview = false
    @ObservationIgnored private var player: (any CoverPreviewPlayer)?
    @ObservationIgnored private(set) var mix: VideoCoverExporter.Mix?
    @ObservationIgnored private var preparation: Task<Void, Never>?

    init(snapshot: RenderSnapshot, config: VideoCoverConfig, cover: CGImage? = nil,
         videoThumbnail: CGImage? = nil, player: (any CoverPreviewPlayer)? = nil) {
        self.snapshot = snapshot
        self.initialConfig = config
        self.config = config
        self.cover = cover
        self.videoThumbnail = videoThumbnail
        self.player = player
        audioDuration = Double(snapshot.endFrame) / Project.renderSampleRate
        selectedID = config.screens.first?.id
        resolveScreen()
    }

    var timelineEnd: Double { config.screens.last?.endSec ?? 0 }
    var selectedText: String { config.screens.first { $0.id == selectedID }?.text ?? "" }
    var fontStyle: SubtitleFontStyle {
        get { config.fontStyle }
        set { config.fontStyle = newValue }
    }
    var backgroundStyle: VideoBackgroundStyle {
        get { config.backgroundStyle }
        set { config.backgroundStyle = newValue; error = nil }
    }
    var backgroundVideoURL: URL? { config.backgroundVideoURL }
    var canExport: Bool { !loading && (backgroundStyle != .customVideo || backgroundVideoURL != nil) }
    var previewImage: CGImage? {
        switch backgroundStyle {
        case .vinyl, .customImage: cover
        case .luminousFlow: nil
        case .customVideo: videoThumbnail
        }
    }

    var title: String {
        get { config.title }
        set {
            if snapshot.project.lyrics?.lines.isEmpty != false, config.screens.count == 1,
               config.screens[0].text == config.title {
                config.screens[0].text = newValue
            }
            config.title = newValue
        }
    }

    func chooseCover(using panels: StudioPanels) {
        chooseMedia(using: panels, video: false)
    }

    func chooseBackgroundVideo(using panels: StudioPanels) {
        chooseMedia(using: panels, video: true)
    }

    private func chooseMedia(using panels: StudioPanels, video: Bool) {
        guard !loading else { return }
        panels.request(video ? .backgroundVideo : .coverImage) { [weak self] reply in
            guard let self, case .files(let urls) = reply, let url = urls.first else { return }
            self.loading = true
            Task {
                defer { self.loading = false }
                do {
                    let image = try await Task.detached(priority: .userInitiated) {
                        if video { return try await VideoCoverRenderer.videoThumbnail(at: url) }
                        return try VideoCoverRenderer.loadCover(at: url)
                    }.value
                    if video {
                        self.videoThumbnail = image
                        self.config.backgroundVideoURL = url
                    } else {
                        self.cover = image
                        self.config.coverImageURL = url
                    }
                    self.error = nil
                } catch {
                    self.error = video ? "无法读取背景视频，请选择可播放的 MP4、MOV 或 M4V。" : error.localizedDescription
                }
            }
        }
    }

    func clearBackgroundVideo() {
        videoThumbnail = nil
        config.backgroundVideoURL = nil
        error = nil
    }

    func clearCover() {
        cover = nil
        config.coverImageURL = nil
        error = nil
    }

    func fitToAudio() {
        SubtitleTimelineBuilder.fitToAudio(&config.screens, totalDurationSec: audioDuration)
    }

    func adjust(_ screen: SubtitleScreen, by delta: Double) {
        guard let current = config.screens.first(where: { $0.id == screen.id }) else { return }
        selectedID = screen.id
        SubtitleTimelineBuilder.updateDuration(of: screen.id, to: current.durationSec + delta, in: &config.screens)
    }

    /// Split the selected interval so a new last line is visible even on a full timeline.
    @discardableResult
    func insertScreen() -> UUID {
        // Publish the completed reflow once. A temporary zero start would
        // incorrectly cut off an audition of the preceding line.
        var screens = config.screens
        let index = screens.firstIndex { $0.id == selectedID }.map { $0 + 1 } ?? screens.count
        var duration = max(0.4, audioDuration - timelineEnd)
        if index > 0 {
            let previous = screens[index - 1].durationSec
            duration = max(0.4, previous / 2)
            screens[index - 1].durationSec = max(0.4, previous - duration)
        }
        let screen = SubtitleScreen(text: "", startSec: 0, durationSec: duration)
        screens.insert(screen, at: index)
        SubtitleTimelineBuilder.reflowStartTimes(&screens)
        config.screens = screens
        selectedID = screen.id
        return screen.id
    }

    func removeScreen(_ id: UUID) {
        var screens = config.screens
        guard let i = screens.firstIndex(where: { $0.id == id }) else { return }
        let intro = screens[0].startSec
        screens.remove(at: i)
        if !screens.isEmpty {
            screens[0].startSec = intro
            SubtitleTimelineBuilder.reflowStartTimes(&screens)
        }
        config.screens = screens
        if selectedID == id { selectedID = screens.isEmpty ? nil : screens[min(i, screens.count - 1)].id }
    }
}

extension VideoCoverDraft {
    var previewCue: (index: Int, alpha: UInt8)? {
        SubtitleTimelineBuilder.cue(at: previewTime, in: config.screens, endSec: audioDuration)
    }

    // Observe only cue changes in the list, not each audio clock tick.
    private func resolveScreen() {
        let id = previewCue.map { config.screens[$0.index].id }
        if activeScreenID != id { activeScreenID = id }
    }

    private func interval(for id: UUID) -> Audition? {
        let screens = config.screens
        guard let i = screens.firstIndex(where: { $0.id == id }) else { return nil }
        let start = screens[i].startSec
        let end = SubtitleTimelineBuilder.cueEnd(at: i, in: screens, endSec: audioDuration)
        guard start >= 0, start < end else { return nil }
        return Audition(id: id, start: start, end: end)
    }

    func canAudition(_ id: UUID) -> Bool { interval(for: id) != nil }

    private var clockTime: Double {
        guard let time = player?.currentTime, time.isFinite else { return previewTime }
        return min(audition?.end ?? audioDuration, max(audition?.start ?? 0, time))
    }

    private func refreshAudition() {
        guard let previous = audition else { return }
        let time = clockTime
        guard let updated = interval(for: previous.id) else { pausePreview(at: time); return }
        guard updated != previous else { return }
        // The media clock may already have stopped before the next frame.
        if time >= min(previous.end, updated.end) {
            pausePreview(at: min(previous.end, updated.end))
            return
        }
        audition = updated
        if time < updated.start {
            previewTime = updated.start
            player?.play(from: updated.start, until: updated.end)
        } else {
            previewTime = time
            player?.setEnd(updated.end)
        }
    }

    func preparePreview() {
        guard player == nil, mix == nil, preparation == nil else { return }
        preparingPreview = true
        preparation = Task { [weak self, snapshot] in
            guard !Task.isCancelled else { return }
            let work = Task.detached(priority: .userInitiated) {
                try Task.checkCancellation()
                return try VideoCoverExporter.Mix(snapshot: snapshot)
            }
            do {
                let result = try await withTaskCancellationHandler {
                    try await work.value
                } onCancel: { work.cancel() }
                guard !Task.isCancelled, let self else { return }
                self.mix = result
                self.audioDuration = result.duration // includes measured reverb decay
                self.refreshAudition()
                self.resolveScreen()
                if self.previewPlaying { self.startPlayer() }
            } catch {
                guard !Task.isCancelled, let self else { return }
                if self.previewPlaying {
                    self.pausePreview(at: self.previewTime)
                    self.error = "无法准备试听混音，请检查音频设备和可用空间。"
                }
            }
            self?.preparingPreview = false
            self?.preparation = nil
        }
    }

    private func startPlayer() {
        if player == nil, let mix { player = CoverMixPlayer(item: mix.playerItem()) }
        guard let player else { preparePreview(); return }
        player.play(from: previewTime, until: audition?.end)
    }

    private func pausePreview(at time: Double) {
        player?.pause()
        previewPlaying = false
        audition = nil
        previewTime = time
        resolveScreen()
    }

    /// The left transport takes over a running line without rewinding it.
    func togglePreview(fromKeyboard: Bool = false) {
        if playingSong || (fromKeyboard && previewPlaying) {
            pausePreview(at: clockTime)
            return
        }
        syncPreview()
        if previewPlaying {
            audition = nil
            player?.setEnd(nil)
            return
        }
        if previewTime >= audioDuration { seekPreview(to: 0) }
        error = nil
        previewPlaying = true
        startPlayer()
    }

    func seekPreview(to seconds: Double) {
        audition = nil
        previewTime = min(audioDuration, max(0, seconds))
        if previewTime >= audioDuration { pausePreview(at: audioDuration); return }
        if previewPlaying { startPlayer() }
        resolveScreen()
    }

    func selectScreen(_ id: UUID, audition: Bool = false) {
        guard let screen = config.screens.first(where: { $0.id == id }) else { return }
        selectedID = id
        guard audition else { seekPreview(to: screen.startSec); return }
        if auditioningID == id { pausePreview(at: clockTime); return }
        guard let line = interval(for: id) else { return }
        self.audition = line
        previewTime = line.start
        previewPlaying = true
        error = nil
        resolveScreen()
        startPlayer()
    }

    func syncPreview() {
        guard previewPlaying, let player else { return }
        let end = audition?.end ?? audioDuration
        let time = clockTime
        if player.failed {
            pausePreview(at: previewTime)
            self.player = nil
            error = "无法试听，请检查音频输出设备。"
        } else if !player.isPlaying || time >= end {
            pausePreview(at: end)
        } else {
            previewTime = time
            resolveScreen()
        }
    }

    func stopPreview(keepMix: Bool = false) {
        preparation?.cancel()
        preparation = nil
        preparingPreview = false
        previewPlaying = false
        audition = nil
        player?.stop()
        player = nil
        if !keepMix { mix = nil }
    }
}
