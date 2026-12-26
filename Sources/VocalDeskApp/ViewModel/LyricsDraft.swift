import AppKit
import Observation
import VocalDeskCore

/// Keep edits local to the sheet. Import, preview and cancel never mutate the project.
@MainActor @Observable
final class LyricsDraft: Identifiable {
    let id = UUID()
    var text: String {
        didSet { if oldValue != text { preview = nil; hint = nil } }
    }
    var secondsPerLine: Double
    var syncWithTimestamps: Bool
    var timeOffsetSec: Double
    var hint: String?
    var preview: LyricsParser.ParseResult?
    var loading = false

    init(_ lyrics: LyricsDocument?) {
        let doc = lyrics ?? LyricsDocument()
        originalText = doc.rawText
        text = doc.rawText
        secondsPerLine = doc.secondsPerLine
        syncWithTimestamps = doc.syncWithTimestamps
        timeOffsetSec = doc.timeOffsetSec
    }

    func updatePreview() async {
        let raw = text
        if !raw.isEmpty {
            do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
        }
        let parsed = await Task.detached(priority: .userInitiated) { LyricsParser.parse(raw) }.value
        guard !Task.isCancelled, text == raw else { return }
        if let offset = parsed.offsetSec, raw != originalText {
            timeOffsetSec = min(10, max(-10, offset))
        }
        preview = parsed
    }

    private let originalText: String

    nonisolated static func read(_ url: URL) throws -> String {
        let data = try Data(contentsOf: url)
        let gb18030 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: gb18030),
              !text.contains("\0") else { throw CocoaError(.fileReadInapplicableStringEncoding) }
        return text.trimmingCharacters(in: CharacterSet(charactersIn: "\u{feff}"))
    }

    func paste(_ text: String?) {
        guard let text, !text.isEmpty else { hint = "剪贴板没有文本"; return }
        self.text = text
        hint = "已从剪贴板读取歌词"
    }
}

extension WorkspaceViewModel {
    func editLyrics() {
        guard canEdit, commitBeforeCommand(editLyrics) else { return }
        lyricsEditor = LyricsDraft(project.lyrics)
    }

    func importLyricsFile() {
        guard canEdit || lyricsEditor != nil, lyricsEditor?.loading != true else { return }
        guard lyricsEditor != nil || commitBeforeCommand(importLyricsFile) else { return }
        let draft = lyricsEditor ?? LyricsDraft(project.lyrics)
        panels.request(.lyrics) { [self] result in
            guard case .files(let urls) = result, let url = urls.first else { return }
            draft.loading = true
            lyricsEditor = draft
            Task {
                defer { draft.loading = false }
                do {
                    let text = try await Task.detached(priority: .userInitiated) { try LyricsDraft.read(url) }.value
                    draft.text = text
                    draft.hint = "已导入 \(url.lastPathComponent)"
                } catch {
                    draft.hint = "无法读取歌词，请选择 UTF-8 或 GB18030 文本。"
                }
            }
        }
    }

    func applyDraft(_ draft: LyricsDraft) {
        guard lyricsEditor === draft, !draft.loading, let parsed = draft.preview else { return }
        lyricsEditor = nil
        applyLyricsEditor(rawText: draft.text, secondsPerLine: draft.secondsPerLine,
                          syncWithTimestamps: draft.syncWithTimestamps, timeOffsetSec: draft.timeOffsetSec,
                          parsed: parsed)
    }
}
