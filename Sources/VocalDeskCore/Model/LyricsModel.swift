import Foundation

public struct LyricLine: Codable, Equatable, Sendable, Identifiable {
    public var id: Int
    public var text: String
    public var timestampSec: Double?

    public init(id: Int, text: String, timestampSec: Double? = nil) {
        self.id = id
        self.text = text
        self.timestampSec = timestampSec
    }
}

public struct LyricsDocument: Codable, Equatable, Sendable {
    public var rawText: String
    public var lines: [LyricLine]
    public var secondsPerLine: Double
    public var autoScrollEnabled: Bool
    public var syncWithTimestamps: Bool
    public var timeOffsetSec: Double
    public var isVisible: Bool

    public init(
        rawText: String = "",
        lines: [LyricLine] = [],
        secondsPerLine: Double = 4.0,
        autoScrollEnabled: Bool = true,
        syncWithTimestamps: Bool = true,
        timeOffsetSec: Double = 0.0,
        isVisible: Bool = false
    ) {
        self.rawText = rawText
        self.lines = lines
        self.secondsPerLine = min(15.0, max(1.0, secondsPerLine))
        self.autoScrollEnabled = autoScrollEnabled
        self.syncWithTimestamps = syncWithTimestamps
        self.timeOffsetSec = min(10.0, max(-10.0, timeOffsetSec))
        self.isVisible = isVisible
    }

    public var hasTimestamps: Bool {
        lines.contains { $0.timestampSec != nil }
    }

    public mutating func applyRawText(_ text: String) {
        rawText = text
        let parsed = LyricsParser.parse(text)
        lines = parsed.lines
        if let lrcOffsetSec = parsed.offsetSec {
            timeOffsetSec = min(10.0, max(-10.0, lrcOffsetSec))
        }
    }

    /// Estimates how long a plain-text lyric line should stay on screen based on its
    /// singable character/word count relative to a standard 10-character reference line.
    public func estimatedDuration(forLineAt index: Int) -> Double {
        guard lines.indices.contains(index) else { return secondsPerLine }
        let weight = Self.singableWeight(of: lines[index].text)
        let scaled = (weight / 10.0) * secondsPerLine + 0.55
        return min(18.0, max(1.2, scaled))
    }

    public static func singableWeight(of text: String) -> Double {
        var cjkCount = 0.0
        var latinWords = 0.0
        var inLatinWord = false
        for scalar in text.unicodeScalars {
            if CharacterSet.punctuationCharacters.contains(scalar)
                || CharacterSet.symbols.contains(scalar)
                || CharacterSet.whitespacesAndNewlines.contains(scalar) {
                inLatinWord = false
                continue
            }
            if scalar.value >= 0x4E00 && scalar.value <= 0x9FFF
                || scalar.value >= 0x3040 && scalar.value <= 0x30FF
                || scalar.value >= 0xAC00 && scalar.value <= 0xD7AF {
                cjkCount += 1.0
                inLatinWord = false
            } else if CharacterSet.alphanumerics.contains(scalar) {
                if !inLatinWord {
                    latinWords += 1.0
                    inLatinWord = true
                }
            }
        }
        return max(2.0, cjkCount + latinWords * 1.45)
    }

    /// Computes the active line index for timestamp-synced LRC playback at `playbackSec`.
    public func timestampLineIndex(at playbackSec: Double) -> Int? {
        guard !lines.isEmpty else { return nil }
        let adjusted = playbackSec + timeOffsetSec + 0.02
        // Parsed LRC lines are all timed and sorted. Legacy mixed documents
        // can have untimed entries, so retain their previous lookup semantics.
        var low = 0
        var high = lines.count
        while low < high {
            let mid = low + (high - low) / 2
            guard let time = lines[mid].timestampSec else {
                guard hasTimestamps else { return nil }
                return lines.lastIndex { ($0.timestampSec ?? .infinity) <= adjusted } ?? 0
            }
            if time <= adjusted { low = mid + 1 } else { high = mid }
        }
        return max(0, low - 1)
    }
}

public enum LyricsParser {
    public struct ParseResult: Equatable, Sendable {
        public let lines: [LyricLine]
        public let offsetSec: Double?
    }

    private static let metadataPrefixes = ["ti:", "ar:", "al:", "by:", "re:", "ve:", "length:", "language:", "kana:"]

    /// Parses plain multi-line text, standard LRC, or QQ Music LRC/QRC-exported lyrics.
    public static func parse(_ raw: String) -> ParseResult {
        let normalized = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let rawLines = normalized.components(separatedBy: "\n")

        var offsetSec: Double?
        var timedEntries: [(Double, String)] = []
        var plainEntries: [String] = []

        for rawLine in rawLines {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }

            // Check [offset:ms] tag
            if let ms = parseOffsetTag(trimmed) {
                offsetSec = Double(ms) / 1000.0
                continue
            }

            // Skip metadata-only tags like [ti:晴天], [ar:周杰伦]
            if isMetadataOnly(trimmed) { continue }

            let (timestamps, remainder) = extractLeadingTimestamps(trimmed)
            let cleanedText = cleanInlineTimingMarkers(remainder)
                .trimmingCharacters(in: .whitespacesAndNewlines)

            if !timestamps.isEmpty {
                guard !cleanedText.isEmpty else { continue }
                for ts in timestamps {
                    timedEntries.append((ts, cleanedText))
                }
            } else if !cleanedText.isEmpty {
                plainEntries.append(cleanedText)
            }
        }

        if !timedEntries.isEmpty {
            timedEntries.sort { $0.0 < $1.0 }
            let lines = timedEntries.enumerated().map { idx, item in
                LyricLine(id: idx, text: item.1, timestampSec: item.0)
            }
            return ParseResult(lines: lines, offsetSec: offsetSec)
        } else {
            let lines = plainEntries.enumerated().map { idx, text in
                LyricLine(id: idx, text: text, timestampSec: nil)
            }
            return ParseResult(lines: lines, offsetSec: offsetSec)
        }
    }

    private static func parseOffsetTag(_ line: String) -> Int? {
        guard line.hasPrefix("["), line.hasSuffix("]") else { return nil }
        let inner = String(line.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
        guard inner.lowercased().hasPrefix("offset:") else { return nil }
        let value = inner.dropFirst("offset:".count).trimmingCharacters(in: .whitespaces)
        return Int(value)
    }

    private static func isMetadataOnly(_ line: String) -> Bool {
        guard line.hasPrefix("["), line.hasSuffix("]") else { return false }
        let inner = String(line.dropFirst().dropLast()).lowercased()
        return metadataPrefixes.contains { inner.hasPrefix($0) }
    }

    /// Extracts one or more leading `[mm:ss.xx]` / `[mm:ss:xx]` / `[mm:ss]` tags.
    private static func extractLeadingTimestamps(_ line: String) -> ([Double], String) {
        var result: [Double] = []
        var cursor = line.startIndex
        while cursor < line.endIndex, line[cursor] == "[" {
            guard let close = line[cursor...].firstIndex(of: "]") else { break }
            let inner = String(line[line.index(after: cursor)..<close])
            guard let sec = parseTimestamp(inner) else { break }
            result.append(sec)
            cursor = line.index(after: close)
            while cursor < line.endIndex, line[cursor] == " " {
                cursor = line.index(after: cursor)
            }
        }
        return (result, String(line[cursor...]))
    }

    private static func parseTimestamp(_ tag: String) -> Double? {
        // Supports mm:ss, mm:ss.xx, mm:ss.xxx, mm:ss:xx
        let parts = tag.split(separator: ":", maxSplits: 1)
        guard parts.count == 2, let minutes = Double(parts[0]), minutes >= 0 else { return nil }
        let secPart = String(parts[1]).replacingOccurrences(of: ":", with: ".")
        guard let seconds = Double(secPart), seconds >= 0, seconds < 60 else { return nil }
        let result = minutes * 60.0 + seconds
        return result.isFinite ? result : nil
    }

    /// Removes inline word-level timing markers such as `<00:12.34>` or QQ Music `(1234,567)`.
    private static let inlineMarkers = try? NSRegularExpression(
        pattern: #"<[0-9]{1,2}:[0-9]{2}(?:[.:][0-9]{1,3})?>|\([0-9]+,[0-9]+\)"#)

    private static func cleanInlineTimingMarkers(_ text: String) -> String {
        guard text.contains("<") || text.contains("("), let inlineMarkers else { return text }
        return inlineMarkers.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text),
                                                     withTemplate: "")
    }
}
