import AppKit
import Observation
import SwiftUI
import UniformTypeIdentifiers
import VocalDeskCore

/// The single workspace, its settings window and its lyric sheet share one reservation.
/// Reserve before leaving the menu action, release before chaining the next sheet.
@MainActor @Observable
final class StudioPanels {
    enum Request {
        case openProject
        case audio
        case save(name: String, asCopy: Bool, directory: URL)
        case export(name: String, format: ExportFormat, directory: URL)
        case exportStems(format: ExportFormat, directory: URL)
        case coverImage
        case backgroundVideo
        case exportVideo(name: String, directory: URL)
        case directory(title: String, current: URL)
        case lyrics
        case replacement(name: String)
    }

    enum Reply {
        case files([URL])
        case export(URL, ExportFormat)
        case exportStems(URL, ExportFormat, Bool)
        case save, discard, cancel
    }

    typealias Presenter = (Request, NSWindow?, @escaping (Reply) -> Void) -> Void

    @ObservationIgnored weak var workspace: NSWindow?
    @ObservationIgnored private let presenter: Presenter
    private(set) var isPresenting = false

    init(presenter: Presenter? = nil) {
        self.presenter = presenter ?? Self.present
    }

    func request(_ request: Request, completion: @escaping (Reply) -> Void) {
        guard !isPresenting else { return }
        isPresenting = true
        DispatchQueue.main.async { [self] in
            let owner: NSWindow?
            switch request {
            case .lyrics, .coverImage, .backgroundVideo, .exportVideo:
                // These panels may themselves be presented from a SwiftUI sheet.
                owner = workspace?.attachedSheet ?? workspace ?? NSApp?.keyWindow
            case .directory:
                owner = NSApp?.keyWindow ?? workspace
            default:
                owner = workspace ?? NSApp?.mainWindow ?? NSApp?.keyWindow
            }
            presenter(request, owner) { [self] reply in
                // AppKit can still be detaching the previous sheet in its callback.
                DispatchQueue.main.async {
                    self.isPresenting = false
                    completion(reply)
                }
            }
        }
    }

    private static func present(_ request: Request, on owner: NSWindow?, reply: @escaping (Reply) -> Void) {
        func begin(_ panel: NSSavePanel, accepted: @escaping () -> Reply) {
            let finish: (NSApplication.ModalResponse) -> Void = { response in
                reply(response == .OK ? accepted() : .cancel)
            }
            if let owner, owner.isVisible, owner.attachedSheet == nil {
                owner.makeKeyAndOrderFront(nil)
                panel.beginSheetModal(for: owner, completionHandler: finish)
            } else {
                panel.begin(completionHandler: finish)
            }
        }

        switch request {
        case .replacement(let name):
            guard let owner, owner.attachedSheet == nil else { reply(.cancel); return }
            owner.makeKeyAndOrderFront(nil)
            let alert = NSAlert()
            alert.messageText = "保存“\(name)”的修改？"
            alert.informativeText = "未保存的录音和编辑会丢失。"
            alert.addButton(withTitle: "保存")
            alert.addButton(withTitle: "取消").keyEquivalent = "\u{1b}"
            alert.addButton(withTitle: "不保存").hasDestructiveAction = true
            alert.beginSheetModal(for: owner) { response in
                switch response {
                case .alertFirstButtonReturn: reply(.save)
                case .alertThirdButtonReturn: reply(.discard)
                default: reply(.cancel)
                }
            }
        case .save(let name, let asCopy, let directory):
            let panel = NSSavePanel()
            panel.title = asCopy ? "另存为" : "保存工程"
            panel.directoryURL = directory
            panel.nameFieldStringValue = name + ".vocaldesk"
            panel.allowedContentTypes = [.vocalDeskProject]
            panel.canCreateDirectories = true
            begin(panel) { panel.url.map { .files([$0]) } ?? .cancel }
        case .export(let name, let initial, let directory):
            let panel = NSSavePanel()
            panel.title = "导出混音"
            panel.prompt = "导出"
            panel.directoryURL = directory
            panel.allowedContentTypes = [initial.contentType]
            panel.nameFieldStringValue = name
            panel.isExtensionHidden = false
            var selected = initial
            let options = NSHostingView(rootView: ExportOptionsView(initial: initial) { [weak panel] format in
                guard let panel else { return }
                let name = panel.nameFieldStringValue
                selected = format
                panel.allowedContentTypes = [format.contentType]
                panel.nameFieldStringValue = WorkspaceViewModel.exportName(name, format: format)
            })
            options.frame.size = options.fittingSize
            panel.accessoryView = options
            begin(panel) { panel.url.map { .export($0, selected) } ?? .cancel }
        case .exportVideo(let name, let directory):
            let panel = NSSavePanel()
            panel.title = "导出字幕封面视频（MP4）"
            panel.prompt = "导出"
            panel.directoryURL = directory
            panel.allowedContentTypes = [.mpeg4Movie]
            panel.nameFieldStringValue = name
            panel.isExtensionHidden = false
            panel.canCreateDirectories = true
            begin(panel) { panel.url.map { .files([$0]) } ?? .cancel }
        case .exportStems(let initial, let directory):
            let panel = NSOpenPanel()
            panel.title = "选择分轨导出目录"
            panel.prompt = "导出分轨"
            panel.canChooseFiles = false
            panel.canChooseDirectories = true
            panel.canCreateDirectories = true
            panel.directoryURL = directory
            var selectedFormat = initial
            var includeFX = true
            let options = NSHostingView(rootView: StemsExportOptionsView(initial: initial) { format, fx in
                selectedFormat = format
                includeFX = fx
            })
            options.frame.size = options.fittingSize
            panel.accessoryView = options
            begin(panel) { panel.url.map { .exportStems($0, selectedFormat, includeFX) } ?? .cancel }
        case .audio, .openProject, .directory, .lyrics, .coverImage, .backgroundVideo:
            let panel = NSOpenPanel()
            switch request {
            case .openProject:
                panel.title = "打开工程"
                panel.allowedContentTypes = [.vocalDeskProject]
                panel.treatsFilePackagesAsDirectories = false
            case .audio:
                panel.title = "导入音频"
                panel.allowedContentTypes = WorkspaceViewModel.audioExtensions.compactMap { UTType(filenameExtension: $0) }
                panel.allowsMultipleSelection = true
            case .directory(let title, let current):
                panel.title = title
                panel.canChooseFiles = false
                panel.canChooseDirectories = true
                panel.canCreateDirectories = true
                panel.directoryURL = current
            case .lyrics:
                panel.title = "导入 QQ 音乐 LRC 或纯文本歌词"
                panel.allowedContentTypes = ["lrc", "qrc"].compactMap { UTType(filenameExtension: $0) } + [.plainText]
            case .coverImage:
                panel.title = "选择封面图片"
                panel.allowedContentTypes = [.png, .jpeg, .heic, .webP]
            case .backgroundVideo:
                panel.title = "选择背景视频"
                panel.allowedContentTypes = [.mpeg4Movie, .quickTimeMovie, .movie]
                panel.message = "仅使用视频画面，成片声音来自工程混音。"
            default: break
            }
            begin(panel) { .files(panel.urls) }
        }
    }
}

private struct ExportOptionsView: View {
    let select: (ExportFormat) -> Void
    @ViewState private var format: ExportFormat

    init(initial: ExportFormat = .wav, select: @escaping (ExportFormat) -> Void) {
        self.select = select
        self._format = ViewState(initialValue: initial)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("格式", selection: $format) {
                Text("WAV（无损）").tag(ExportFormat.wav)
                Text("M4A（AAC 分享版）").tag(ExportFormat.m4a)
            }
            .pickerStyle(.segmented)
            .tint(Studio.selectedSegment)
            .onChange(of: format) { _, value in select(value) }
            Text(format == .wav ? "48 kHz · 立体声 · 32 位浮点" : "48 kHz · 立体声 · 256 kbps")
                .monospacedDigit().foregroundStyle(Studio.secondary)
        }
        .font(Studio.body).frame(width: 350).padding(.vertical, 10)
    }
}

private struct StemsExportOptionsView: View {
    let onChange: (ExportFormat, Bool) -> Void
    @ViewState private var format: ExportFormat
    @ViewState private var includeEffects = true

    init(initial: ExportFormat = .wav, onChange: @escaping (ExportFormat, Bool) -> Void) {
        self.onChange = onChange
        self._format = ViewState(initialValue: initial)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("分轨格式", selection: $format) {
                Text("WAV（无损）").tag(ExportFormat.wav)
                Text("M4A（AAC 分享版）").tag(ExportFormat.m4a)
            }
            .pickerStyle(.segmented)
            .tint(Studio.selectedSegment)
            .onChange(of: format) { _, value in onChange(value, includeEffects) }
            Toggle("保留各轨道的人声调音效果（EQ / 压缩 / 混响）", isOn: $includeEffects)
                .toggleStyle(.checkbox)
                .onChange(of: includeEffects) { _, value in onChange(format, value) }
            Text("每条非静音轨道将从 0:00 对齐单独导出，归整到一个分轨文件夹内。")
                .font(.footnote)
                .foregroundStyle(Studio.secondary)
        }
        .font(Studio.body).frame(width: 380).padding(.vertical, 10)
    }
}
