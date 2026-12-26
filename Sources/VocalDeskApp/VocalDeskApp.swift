import SwiftUI
import VocalDeskCore

@main
struct VocalDeskApp: App {
    @NSApplicationDelegateAdaptor(StudioDelegate.self) private var delegate
    @AppStorage("appearance") private var appearance = Appearance.system

    var body: some Scene {
        Window("VocalDesk", id: "studio") {
            MainWorkspaceView(model: delegate.model, appearance: $appearance)
                .preferredColorScheme(appearance.scheme)
                .background(WindowHook(delegate: delegate, edited: delegate.model.isDirty))
                .onOpenURL { delegate.model.openProject($0) }
        }
        .defaultSize(width: 1280, height: 780)
        .windowResizability(.contentMinSize)
        .commands { StudioCommands(model: delegate.model) }

        Settings {
            SettingsView(model: delegate.model, appearance: $appearance)
        }
    }
}

@MainActor
final class StudioDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    #if ENABLE_SYSTEM_AUDIO_CAPTURE
    let model = WorkspaceViewModel.makeLocalWorkspace()
    #else
    let model = WorkspaceViewModel()
    #endif
    weak var original: NSWindowDelegate?
    private var closing = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        model.cleanupExpiredScratch()
    }

    func applicationWillTerminate(_ notification: Notification) {
        model.cleanupCurrentScratchOnExit()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !closing else { return .terminateNow }
        guard model.commitBeforeCommand({ sender.terminate(nil) }) else { return .terminateCancel }
        if model.canEdit, !model.isDirty {
            model.stop()
            return .terminateNow
        }
        // Avoid terminateLater's nested modal run loop. Reissue quit only
        // after confirmation, with the normal main event loop still running.
        model.confirmReplacement { [weak self] in
            guard let self else { return }
            self.closing = true
            self.model.stop()
            sender.terminate(nil)
            self.closing = false
        }
        return .terminateCancel
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard !closing else { return true }
        guard model.commitBeforeCommand({ sender.performClose(nil) }) else { return false }
        if model.canEdit, !model.isDirty {
            model.stop()
            return true
        }
        model.confirmReplacement { [weak self, weak sender] in
            guard let self, let sender else { return }
            self.closing = true
            self.model.stop()
            sender.close()
            // AppKit may ask to quit on the next turn, after the last
            // window closes. Do not prompt again for an accepted discard.
            if self.model.isDirty {
                self.model.reset(to: StudioPreferences.makeConfiguredStudioProject(), url: nil)
            }
            self.closing = false
        }
        return false
    }

    // SwiftUI still owns restoration, sizing and the other delegate callbacks.
    override func responds(to selector: Selector!) -> Bool {
        super.responds(to: selector) || original?.responds(to: selector) == true
    }

    override func forwardingTarget(for selector: Selector!) -> Any? {
        original?.responds(to: selector) == true ? original : super.forwardingTarget(for: selector)
    }
}

private struct WindowHook: NSViewRepresentable {
    let delegate: StudioDelegate
    let edited: Bool

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ view: NSView, context: Context) {
        DispatchQueue.main.async {
            guard let window = view.window else { return }
            if delegate.model.panels.workspace !== window {
                delegate.model.panels.workspace = window
                delegate.model.workspaceIsKey = window.isKeyWindow
            }
            if window.delegate !== delegate {
                delegate.original = window.delegate
                window.delegate = delegate
            }
            window.isDocumentEdited = edited
        }
    }
}

struct StudioCommands: Commands {
    let model: WorkspaceViewModel
    @Environment(\.openSettings) private var openSettings
    @AppStorage(StudioPreferences.ambientParticlesKey) private var particlesEnabled = true

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("新建工程", action: model.newProject).keyboardShortcut("n").disabled(!model.canEdit)
            Button("打开工程…", action: model.chooseProject).keyboardShortcut("o").disabled(!model.canEdit)
            Button("导入音频…") { model.chooseAudio() }.keyboardShortcut("i").disabled(!model.canEdit)
            Button("导入 LRC / TXT…", action: model.importLyricsFile).disabled(!model.canEdit)
        }
        CommandGroup(replacing: .saveItem) {
            Button("保存") { model.save() }.keyboardShortcut("s").disabled(!model.canEdit)
            Button("另存为…") { model.save(asCopy: true) }
                .keyboardShortcut("s", modifiers: [.command, .shift]).disabled(!model.canEdit)
            Button("导出混音…", action: model.exportMix).keyboardShortcut("e").disabled(!model.canEdit)
            Button("导出全部分轨…", action: model.exportStems)
                .keyboardShortcut("e", modifiers: [.command, .shift]).disabled(!model.canEdit)
            Button("导出字幕封面视频（MP4）", action: model.openVideoCoverExport)
                .keyboardShortcut("e", modifiers: [.option, .command]).disabled(!model.canEdit)
        }
        CommandGroup(replacing: .undoRedo) {
            Button("撤销") {
                if let field = NSApp.keyWindow?.firstResponder as? NSTextView { field.undoManager?.undo() }
                else if !model.editingText { model.undo() }
            }.keyboardShortcut("z").disabled(!model.canUndo && !model.editingText)
            Button("重做") {
                if let field = NSApp.keyWindow?.firstResponder as? NSTextView { field.undoManager?.redo() }
                else if !model.editingText { model.redo() }
            }.keyboardShortcut("z", modifiers: [.command, .shift]).disabled(!model.canRedo && !model.editingText)
        }
        CommandMenu("录音室") {
            Button(model.take != nil ? "停止录音" : (model.playing ? "暂停" : (model.lastTransportMode == .record ? "继续录音" : "播放")),
                   action: model.toggleSpacebarTransport)
                .keyboardShortcut(.space, modifiers: [])
                .disabled(!model.workspaceIsKey || model.editingText || model.panels.isPresenting
                          || model.calibrationID != nil || model.problem != nil
                          || (model.take == nil && !model.canEdit))
            Button("停止", action: model.stop).disabled(!model.canStop)
            Button(model.take == nil ? "录制" : "停止录制") { model.record() }.keyboardShortcut("r")
                .disabled(model.take == nil && (!model.canEdit || model.armedTrack == nil))
            Divider()
            Button("剪切", action: model.splitClip).keyboardShortcut("b").disabled(!model.canSplit)
            Button("合并轨道片段", action: model.mergeClips).keyboardShortcut("j").disabled(!model.canMerge)
            Button("删除片段", action: model.deleteClip)
                .keyboardShortcut(.delete, modifiers: []).disabled(!model.workspaceIsKey || !model.canEdit || model.editingText || model.selectedClip == nil)
            Button("向前删除片段", action: model.deleteClip)
                .keyboardShortcut(.deleteForward, modifiers: []).disabled(!model.workspaceIsKey || !model.canEdit || model.editingText || model.selectedClip == nil)
            Divider()
            Button(model.lyricsVisible ? "隐藏歌词提词器" : "显示歌词提词器", action: model.toggleLyricsVisibility)
                .keyboardShortcut("l").disabled(!model.canEdit)
            Button("编辑歌词…", action: model.editLyrics).disabled(!model.canEdit)
            Button("上一句歌词", action: model.previousLyricLine)
                .keyboardShortcut(.leftArrow, modifiers: [])
                .disabled(!model.canPageLyrics || model.lyricIndex == 0)
            Button("下一句歌词", action: model.nextLyricLine)
                .keyboardShortcut(.rightArrow, modifiers: [])
                .disabled(!model.canPageLyrics || model.lyricIndex + 1 >= (model.project.lyrics?.lines.count ?? 0))
            Divider()
            Button("放大时间线") { model.setZoom(model.zoom + 0.5) }.keyboardShortcut("+")
            Button("放大时间线一级") { model.setZoom(model.zoom + 0.5) }.keyboardShortcut("=")
            Button("缩小时间线") { model.setZoom(model.zoom - 0.5) }.keyboardShortcut("-")
        }
        CommandMenu("设置") {
            Button("打开偏好设置…") { openSettings() }
            Button("默认工程保存路径…") { model.chooseDirectory(.project) }.disabled(!model.canEdit)
            Button("默认成品导出路径…") { model.chooseDirectory(.export) }.disabled(!model.canEdit)
            Divider()
            Toggle("背景 3D 光粒子曲面动效", isOn: $particlesEnabled)
            Button("立即清理未保存临时缓存（\(model.tempCacheSizeText)）") {
                model.cleanupExpiredScratch(forceAllInactive: true)
            }.disabled(model.cleaningCache)
            Divider()
            Button("回环延迟校准…") {
                if let trackID = model.armedTrack?.id ?? model.selectedTrackID {
                    model.showCalibration(on: trackID)
                }
            }
            .disabled(!model.canEdit || model.armedTrack == nil)
        }
    }
}
