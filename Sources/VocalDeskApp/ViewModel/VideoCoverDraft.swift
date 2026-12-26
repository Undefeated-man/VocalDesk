import CoreGraphics
import Foundation
import Observation
import VocalDeskCore

/// Keep the entire sheet local to one immutable mix, including on panel cancellation.
@MainActor @Observable
final class VideoCoverDraft {
    let snapshot: RenderSnapshot
    var config: VideoCoverConfig
    var selectedID: UUID?
    private(set) var cover: CGImage?
    private(set) var videoThumbnail: CGImage?
    private(set) var loading = false
    var error: String?

    init(snapshot: RenderSnapshot, config: VideoCoverConfig) {
        self.snapshot = snapshot
        self.config = config
        selectedID = config.screens.first?.id
    }

    var audioDuration: Double { Double(snapshot.endFrame) / Project.renderSampleRate }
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
        selectedID = screen.id
        SubtitleTimelineBuilder.updateDuration(of: screen.id, to: screen.durationSec + delta, in: &config.screens)
    }

    /// Split the selected interval so a new last line is visible even on a full timeline.
    @discardableResult
    func insertScreen() -> UUID {
        let index = config.screens.firstIndex { $0.id == selectedID }.map { $0 + 1 } ?? config.screens.count
        var duration = max(0.4, audioDuration - timelineEnd)
        if index > 0 {
            let previous = config.screens[index - 1].durationSec
            duration = max(0.4, previous / 2)
            config.screens[index - 1].durationSec = max(0.4, previous - duration)
        }
        let screen = SubtitleScreen(text: "", startSec: 0, durationSec: duration)
        config.screens.insert(screen, at: index)
        SubtitleTimelineBuilder.reflowStartTimes(&config.screens)
        selectedID = screen.id
        return screen.id
    }

    func removeScreen(_ id: UUID) {
        guard let i = config.screens.firstIndex(where: { $0.id == id }) else { return }
        let intro = config.screens[0].startSec
        config.screens.remove(at: i)
        guard !config.screens.isEmpty else { selectedID = nil; return }
        config.screens[0].startSec = intro
        SubtitleTimelineBuilder.reflowStartTimes(&config.screens)
        if selectedID == id { selectedID = config.screens[min(i, config.screens.count - 1)].id }
    }
}
