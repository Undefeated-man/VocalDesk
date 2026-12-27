import Foundation

public enum VideoAspectRatio: String, CaseIterable, Codable, Sendable {
    case landscape16x9, portrait9x16, square1x1

    public var displayName: String {
        switch self {
        case .landscape16x9: "16:9 横屏"
        case .portrait9x16: "9:16 竖屏"
        case .square1x1: "1:1 方形"
        }
    }

    public var pixelWidth: Int { self == .landscape16x9 ? 1920 : 1080 }
    public var pixelHeight: Int { self == .portrait9x16 ? 1920 : 1080 }
}

public enum SubtitleFontStyle: String, CaseIterable, Codable, Identifiable, Sendable {
    case xingkaiBrush, xiaolai, songti, kaiti

    public var id: Self { self }
    public var displayName: String {
        switch self {
        case .xingkaiBrush: "行楷飞白"
        case .xiaolai: "小赖手写"
        case .songti: "宋体"
        case .kaiti: "楷书"
        }
    }
}

public enum VideoBackgroundStyle: String, CaseIterable, Codable, Identifiable, Sendable {
    case vinyl, luminousFlow, customImage, customVideo

    public var id: Self { self }
    public var displayName: String {
        switch self {
        case .vinyl: "仿黑胶"
        case .luminousFlow: "流光律动"
        case .customImage: "自定义图片"
        case .customVideo: "自定义视频"
        }
    }

    public var isAnimated: Bool { self == .vinyl || self == .luminousFlow }
}

public struct SubtitleScreen: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var text: String
    public var startSec: Double
    public var durationSec: Double
    public var endSec: Double { startSec + durationSec }

    public init(id: UUID = UUID(), text: String, startSec: Double, durationSec: Double) {
        self.id = id
        self.text = text
        self.startSec = startSec
        self.durationSec = durationSec
    }
}

public struct VideoCoverConfig: Codable, Equatable, Sendable {
    public static let dimmingRange = 0.15...0.75
    public var aspectRatio: VideoAspectRatio
    public var coverImageURL: URL?
    public var title: String
    public var subtitle: String
    public var backdropDimming: Double {
        didSet { backdropDimming = Self.clamp(backdropDimming) }
    }
    public var screens: [SubtitleScreen]
    public var fontStyle: SubtitleFontStyle
    public var backgroundStyle: VideoBackgroundStyle
    public var backgroundVideoURL: URL?

    public init(aspectRatio: VideoAspectRatio = .landscape16x9, coverImageURL: URL? = nil,
                title: String = "", subtitle: String = "", backdropDimming: Double = 0.42,
                screens: [SubtitleScreen] = [], fontStyle: SubtitleFontStyle = .xingkaiBrush,
                backgroundStyle: VideoBackgroundStyle = .vinyl, backgroundVideoURL: URL? = nil) {
        self.aspectRatio = aspectRatio
        self.coverImageURL = coverImageURL
        self.title = title
        self.subtitle = subtitle
        self.backdropDimming = Self.clamp(backdropDimming)
        self.screens = screens
        self.fontStyle = fontStyle
        self.backgroundStyle = backgroundStyle
        self.backgroundVideoURL = backgroundVideoURL
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        // External media can be unavailable independently of the project and its subtitles.
        func localFile(_ key: CodingKeys) -> URL? {
            guard let url = try? values.decode(URL.self, forKey: key), url.isFileURL,
                  url.host?.isEmpty != false, url.path.hasPrefix("/") else { return nil }
            return url
        }
        try self.init(
            aspectRatio: values.decode(VideoAspectRatio.self, forKey: .aspectRatio),
            coverImageURL: localFile(.coverImageURL),
            title: values.decode(String.self, forKey: .title),
            subtitle: values.decode(String.self, forKey: .subtitle),
            backdropDimming: values.decode(Double.self, forKey: .backdropDimming),
            screens: values.decode([SubtitleScreen].self, forKey: .screens),
            fontStyle: values.decode(SubtitleFontStyle.self, forKey: .fontStyle),
            backgroundStyle: values.decode(VideoBackgroundStyle.self, forKey: .backgroundStyle),
            backgroundVideoURL: localFile(.backgroundVideoURL))
    }

    private static func clamp(_ value: Double) -> Double {
        min(dimmingRange.upperBound, max(dimmingRange.lowerBound, value))
    }
}

public enum SubtitleTimelineBuilder {
    /// Shared by the encoder, live preview and the single-line audio stop.
    public static func cueEnd(at index: Int, in screens: [SubtitleScreen], endSec: Double) -> Double {
        let next = index + 1
        return min(endSec, screens[index].endSec, next < screens.count ? screens[next].startSec : endSec)
    }

    /// Random access for the editor. Like the movie cursor, use the last cue
    /// starting at or before t, even when closely spaced LRC lines overlap.
    public static func cue(at t: Double, in screens: [SubtitleScreen], endSec: Double)
        -> (index: Int, alpha: UInt8)? {
        var low = 0, high = screens.count
        while low < high {
            let mid = (low + high) / 2
            if screens[mid].startSec <= t { low = mid + 1 } else { high = mid }
        }
        return cue(at: t, in: screens, endSec: endSec, next: low)
    }

    static func cue(at t: Double, in screens: [SubtitleScreen], endSec: Double, next: Int)
        -> (index: Int, alpha: UInt8)? {
        guard next > 0 else { return nil }
        let screen = screens[next - 1]
        let end = cueEnd(at: next - 1, in: screens, endSec: endSec)
        guard t < end else { return nil }
        let fade = min(0.25, (end - screen.startSec) / 2)
        let x = min(1, min(t - screen.startSec, end - t) / fade)
        // The row is already active on the first, fully transparent frame.
        return (next - 1, UInt8((255 * x * x * (3 - 2 * x)).rounded()))
    }

    public static func autoGenerate(lyrics: LyricsDocument?, totalDurationSec: Double,
                                    fallbackTitle: String) -> [SubtitleScreen] {
        let total = totalDurationSec.isFinite ? max(0, totalDurationSec) : 0
        let lines = lyrics?.lines.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? []
        guard let lyrics, !lines.isEmpty else {
            return [SubtitleScreen(text: fallbackTitle, startSec: 0, durationSec: total)]
        }
        if lyrics.syncWithTimestamps && lyrics.hasTimestamps {
            var timed = lines.compactMap { line -> SubtitleScreen? in
                guard let timestamp = line.timestampSec, timestamp.isFinite else { return nil }
                let start = min(total, max(0, timestamp + lyrics.timeOffsetSec))
                return SubtitleScreen(text: line.text, startSec: start, durationSec: 0)
            }.sorted { $0.startSec < $1.startSec }
            if !timed.isEmpty {
                for i in timed.indices {
                    let end = i + 1 < timed.count ? timed[i + 1].startSec : total
                    timed[i].durationSec = max(0.8, end - timed[i].startSec)
                }
                return timed
            }
        }
        var screens = lines.map { SubtitleScreen(text: $0.text, startSec: 0, durationSec: 0) }
        fitToAudio(&screens, totalDurationSec: total)
        return screens
    }

    /// Keep the intro, edited text and IDs. Allocate short lines first so the floor
    /// never steals time from the end of the song or distorts the other weight ratios.
    public static func fitToAudio(_ screens: inout [SubtitleScreen], totalDurationSec: Double) {
        guard let first = screens.first, totalDurationSec.isFinite, totalDurationSec > 0 else { return }
        let intro = first.startSec < totalDurationSec ? max(0, first.startSec) : 0
        var remaining = totalDurationSec - intro
        // For clips too short for 0.8 s per line, still show every line inside the clip.
        let minimum = min(0.8, remaining / Double(screens.count))
        let weights = screens.map { LyricsDocument.singableWeight(of: $0.text) }
        var weightLeft = weights.reduce(0, +)
        for i in weights.indices.sorted(by: { weights[$0] < weights[$1] }) {
            let duration = max(minimum, remaining * weights[i] / weightLeft)
            screens[i].durationSec = duration
            remaining -= duration
            weightLeft -= weights[i]
        }
        screens[0].startSec = intro
        reflowStartTimes(&screens)
        let last = screens.count - 1
        screens[last].durationSec = max(0, totalDurationSec - screens[last].startSec)
    }

    public static func updateDuration(of screenID: UUID, to newDuration: Double,
                                      in screens: inout [SubtitleScreen]) {
        guard let i = screens.firstIndex(where: { $0.id == screenID }) else { return }
        screens[i].durationSec = newDuration.isFinite ? max(0.4, newDuration) : 0.4
        for next in (i + 1)..<screens.count {
            screens[next].startSec = screens[next - 1].endSec
        }
    }

    public static func reflowStartTimes(_ screens: inout [SubtitleScreen]) {
        for i in screens.indices.dropFirst() {
            screens[i].startSec = screens[i - 1].endSec
        }
    }
}
