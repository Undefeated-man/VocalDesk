import SwiftUI
import VocalDeskCore

#if ENABLE_SYSTEM_AUDIO_CAPTURE
import SystemAudioCapture
private func makeCaptureProviders() -> [any CaptureSourceProvider] { [SystemAudioCaptureProvider()] }
#else
private func makeCaptureProviders() -> [any CaptureSourceProvider] { [] }
#endif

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
    }
}

@MainActor
final class StudioDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let model = WorkspaceViewModel(captureProviders: makeCaptureProviders())
    weak var original: NSWindowDelegate?
    private var closing = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if closing { return .terminateNow }
        guard model.confirmReplacement() else { return .terminateCancel }
        closing = true
        model.stop()
        return .terminateNow
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard !closing else { return true }
        guard model.confirmReplacement() else { return false }
        closing = true
        model.stop()
        return true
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

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("新建工程", action: model.newProject).keyboardShortcut("n").disabled(!model.canEdit)
            Button("打开工程…", action: model.chooseProject).keyboardShortcut("o").disabled(!model.canEdit)
            Button("导入音频…") { model.chooseAudio() }.keyboardShortcut("i").disabled(!model.canEdit)
        }
        CommandGroup(replacing: .saveItem) {
            Button("保存") { model.save() }.keyboardShortcut("s").disabled(!model.canEdit)
            Button("另存为…") { model.save(asCopy: true) }
                .keyboardShortcut("s", modifiers: [.command, .shift]).disabled(!model.canEdit)
            Button("导出混音…", action: model.exportMix).keyboardShortcut("e").disabled(!model.canEdit)
        }
        CommandGroup(replacing: .undoRedo) {
            Button("撤销") {
                if let field = NSApp.keyWindow?.firstResponder as? NSTextView { field.undoManager?.undo() }
                else { model.undo() }
            }.keyboardShortcut("z").disabled(!model.canUndo && !model.editingText)
            Button("重做") {
                if let field = NSApp.keyWindow?.firstResponder as? NSTextView { field.undoManager?.redo() }
                else { model.redo() }
            }.keyboardShortcut("z", modifiers: [.command, .shift]).disabled(!model.canRedo && !model.editingText)
        }
        CommandMenu("录音室") {
            Button(model.playing ? "暂停" : "播放", action: model.togglePlayback)
                .keyboardShortcut(.space, modifiers: []).disabled(!model.canEdit || model.editingText)
            Button("停止", action: model.stop).disabled(!model.capture.isRecording && !model.playing && model.playhead == 0)
            Button("录制") { model.record() }.keyboardShortcut("r")
                .disabled(!model.canEdit || model.armedTrack == nil)
            Divider()
            Button("剪切", action: model.splitClip).keyboardShortcut("b").disabled(!model.canSplit)
            Button("合并轨道片段", action: model.mergeClips).keyboardShortcut("j").disabled(!model.canMerge)
            Button("删除片段", action: model.deleteClip)
                .keyboardShortcut(.delete, modifiers: []).disabled(!model.canEdit || model.editingText || model.selectedClip == nil)
            Button("向前删除片段", action: model.deleteClip)
                .keyboardShortcut(.deleteForward, modifiers: []).disabled(!model.canEdit || model.editingText || model.selectedClip == nil)
            Divider()
            Button("放大时间线") { model.setZoom(model.zoom + 0.5) }.keyboardShortcut("+")
            Button("放大时间线一级") { model.setZoom(model.zoom + 0.5) }.keyboardShortcut("=")
            Button("缩小时间线") { model.setZoom(model.zoom - 0.5) }.keyboardShortcut("-")
        }
    }
}
