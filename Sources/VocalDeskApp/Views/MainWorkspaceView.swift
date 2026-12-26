import SwiftUI
import VocalDeskCore

struct MainWorkspaceView: View {
    let model: WorkspaceViewModel
    @Binding var appearance: Appearance
    @Environment(\.accessibilityReduceMotion) private var reduced
    @AppStorage("inspectorWidth") private var inspectorWidth = 352.0
    @Environment(\.openSettings) private var openSettings
    @GestureState private var widthDelta = 0.0
    @ViewState private var renamingProject = false
    @ViewState private var projectNameDraft = ""
    @ViewState private var showProjectMenu = false
    @FocusState private var projectNameFocused: Bool

    var body: some View {
        @Bindable var workspace = model
        let modal = model.calibrationID != nil || model.videoCoverEditor != nil
        VStack(spacing: Studio.gap) {
            TransportBarView(model: model, appearance: $appearance)
            if let advisory = model.devices?.advisories.first {
                HStack(spacing: 5) {
                    Image(systemName: "headphones").padding(5)
                    Text(advisory.message)
                    Spacer()
                }
                .padding(.horizontal, 12)
            }
            HStack(spacing: Studio.gap) {
                studio
                if let id = model.inspectorID, let track = model.track(id) {
                    VocalFXDrawerView(model: model, track: track)
                        .id(id)
                        .frame(width: min(410, max(320, inspectorWidth - widthDelta)))
                        .studioCard()
                        .overlay(alignment: .leading) { handle }
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
            .animation(reduced ? nil : .easeOut(duration: 0.2), value: model.inspectorID != nil)
        }
        .padding(Studio.gap)
        .frame(minWidth: 1110, minHeight: 650)
        .background { AmbientParticlesView(obscured: model.shouldPauseParticles) }
        .font(Studio.body).foregroundStyle(Studio.ink).tint(Studio.blue)
        .blur(radius: modal ? 26 : 0)
        .animation(reduced ? nil : .easeOut(duration: 0.2), value: modal)
        // Swap the editor and progress view in a single presentation. This avoids
        // competing AppKit sheets when a nested save panel finishes dismissing.
        .sheet(isPresented: Binding(get: { model.exportProgress != nil || model.videoCoverEditor != nil },
                                    set: { _ in })) {
            if let progress = model.exportProgress {
                ExportProgressSheet(progress: progress)
                    .preferredColorScheme(appearance.scheme)
                    .interactiveDismissDisabled(true)
            } else if let draft = model.videoCoverEditor {
                VideoCoverExportSheet(model: model, draft: draft)
                    .preferredColorScheme(appearance.scheme)
                    .presentationBackground(.clear)
                    .interactiveDismissDisabled(true)
            }
        }
        .sheet(isPresented: Binding(get: { model.calibrationID != nil }, set: { if !$0 { model.calibrationID = nil } })) {
            CalibrationSheet(model: model).preferredColorScheme(appearance.scheme)
        }
        .sheet(item: $workspace.lyricsEditor) { draft in
            LyricsEditorSheet(model: model, draft: draft).preferredColorScheme(appearance.scheme)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { note in
            guard let window = note.object as? NSWindow, model.panels.workspace != nil else { return }
            model.workspaceIsKey = window === model.panels.workspace
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { note in
            StudioTooltipController.shared.dismiss()
            if let window = note.object as? NSWindow, window === model.panels.workspace {
                model.workspaceIsKey = false
                model.setAdjusting(false)
            }
        }
        .onChange(of: model.sessionID) { _, _ in
            renamingProject = false
            projectNameFocused = false
        }
        .alert("VocalDesk", isPresented: Binding(get: { model.problem != nil }, set: { if !$0 { model.problem = nil } })) {
            Button("知道了", role: .cancel) { model.problem = nil }
        } message: { Text(model.problem ?? "") }
        .task {
            while !Task.isCancelled {
                await model.refreshDevices()
                try? await Task.sleep(for: .seconds(2))
            }
        }
        #if ENABLE_SYSTEM_AUDIO_CAPTURE
        .task(id: model.capture.isRecording) {
            while model.capture.isRecording && !Task.isCancelled {
                model.updateCapture()
                try? await Task.sleep(for: .milliseconds(40))
            }
        }
        #endif
        .task(id: model.playing) {
            if model.playing { model.resetLyricsScrollClock() }
            while model.playing && !Task.isCancelled {
                model.updateTransport()
                model.syncLyricsDuringPlayback()
                try? await Task.sleep(for: .milliseconds(33))
            }
        }
    }

    private var studio: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                projectTitleControl
                Spacer(minLength: 6)
                Button {
                    model.snapEnabled.toggle()
                } label: {
                    HStack(spacing: 0) {
                        Image(systemName: "align.horizontal.center").padding(5)
                        Text(model.snapEnabled ? "吸附开" : "吸附关").padding(.trailing, 5)
                    }
                    .padding(.horizontal, 5).frame(height: 28)
                }
                .buttonStyle(StudioButtonStyle(accent: model.snapEnabled ? .primary : nil, ink: Studio.secondary))
                .help("吸附到节拍和播放头，按住 Option 临时关闭")
                Hairline(vertical: true).frame(height: 20)
                ToolButton("minus.magnifyingglass", "缩小时间线") { model.setZoom(model.zoom - 0.5) }
                Slider(value: Binding(get: { model.zoom }, set: model.setZoom), in: WorkspaceViewModel.zoomRange)
                    .frame(width: 105).accessibilityLabel("缩放时间线")
                ToolButton("plus.magnifyingglass", "放大时间线") { model.setZoom(model.zoom + 0.5) }
            }
            .padding(.horizontal, 19).frame(height: 56)
            if model.lyricsVisible {
                Hairline()
                LyricsBarView(model: model)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
            Hairline()
            TimelineCanvasView(model: model)
                .id(model.sessionID)
                .overlay { CountInOverlay(model: model).allowsHitTesting(false) }
            Hairline()
            status
        }
        .studioCard()
    }

    private var projectTitleControl: some View {
        HStack(spacing: 4) {
            if renamingProject {
                TextField("工程名称", text: $projectNameDraft)
                    .font(Studio.title)
                    .textFieldStyle(.plain)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .frame(width: 196)
                    .background(Studio.ink.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(Studio.blue, lineWidth: 1.2)
                    )
                    .focused($projectNameFocused)
                    .onSubmit { model.finishEditing() }
                    .onExitCommand { cancelProjectRename() }
                    .onChange(of: projectNameFocused) { _, focused in
                        model.setFocus(.projectName, active: focused, commit: commitProjectRename)
                    }
            } else {
                Button {
                    beginProjectRename()
                } label: {
                    Text(model.documentName)
                        .font(Studio.title)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 4)
                }
                .buttonStyle(StudioButtonStyle())
                .frame(maxWidth: 204, alignment: .leading)
                .disabled(!model.canEdit)
                .studioTooltip("点击直接重命名工程")
            }
            Button {
                StudioTooltipController.shared.dismiss()
                showProjectMenu.toggle()
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Studio.secondary)
                    .padding(7)
            }
            .buttonStyle(StudioButtonStyle())
            .disabled(!model.canEdit)
            .accessibilityLabel("工程菜单")
            .studioTooltip("工程菜单（新建 / 打开 / 保存 / 另存为）")
            .popover(isPresented: $showProjectMenu, arrowEdge: .bottom) {
                projectMenuPopover
            }
        }
    }

    private var projectMenuPopover: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("工程管理")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Studio.secondary)
                .padding(.horizontal, 10)
                .padding(.bottom, 4)
            StudioMenuOptionRow(symbol: "pencil", title: "重命名工程", subtitle: "修改当前工程名称与默认导出文件名") {
                showProjectMenu = false
                beginProjectRename()
            }
            Hairline().padding(.vertical, 4)
            StudioMenuOptionRow(symbol: "doc.badge.plus", title: "新建工程", shortcut: "⌘N") {
                showProjectMenu = false
                model.newProject()
            }
            StudioMenuOptionRow(symbol: "folder", title: "打开工程…", shortcut: "⌘O") {
                showProjectMenu = false
                model.chooseProject()
            }
            StudioMenuOptionRow(symbol: "square.and.arrow.down", title: "保存工程", shortcut: "⌘S") {
                showProjectMenu = false
                model.save()
            }
            StudioMenuOptionRow(symbol: "doc.on.doc", title: "另存为…", shortcut: "⇧⌘S") {
                showProjectMenu = false
                model.save(asCopy: true)
            }
            Hairline().padding(.vertical, 4)
            StudioMenuOptionRow(symbol: "waveform.badge.plus", title: "导入音频…", shortcut: "⌘I") {
                showProjectMenu = false
                model.chooseAudio()
            }
            StudioMenuOptionRow(symbol: "text.quote", title: "导入 LRC / TXT 歌词…") {
                showProjectMenu = false
                model.importLyricsFile()
            }
            StudioMenuOptionRow(symbol: "gearshape", title: "默认路径与清理设置…", subtitle: "当前临时缓存 \(model.tempCacheSizeText)", shortcut: "⌘,") {
                showProjectMenu = false
                openSettings()
            }
        }
        .padding(14)
        .frame(width: 276)
        .preferredColorScheme(appearance.scheme)
    }

    private func beginProjectRename() {
        projectNameDraft = model.documentName
        renamingProject = true
        DispatchQueue.main.async { projectNameFocused = true }
    }

    private func commitProjectRename() {
        guard renamingProject else { return }
        let draft = projectNameDraft
        renamingProject = false
        model.renameProject(to: draft)
    }

    private func cancelProjectRename() {
        renamingProject = false
        model.finishEditing(cancel: true)
    }

    private var recordingStatus: (icon: String, name: String)? {
        #if ENABLE_SYSTEM_AUDIO_CAPTURE
        if let active = model.capture.active { return ("waveform", active.option.target.displayName) }
        #endif
        guard let take = model.take else { return nil }
        return ("mic.fill", model.track(take.trackID)?.name ?? "")
    }

    private var status: some View {
        HStack(spacing: 7) {
            if let busy = model.busy {
                ProgressView().controlSize(.small)
                Text(busy)
            } else if let recording = recordingStatus {
                Image(systemName: recording.icon).foregroundStyle(Studio.recordSignal).padding(4)
                Text("正在录制  \(recording.name)")
            } else if let message = model.message {
                Text(message)
                ToolButton("xmark", "隐藏提示", color: Studio.secondary) { model.message = nil }
            } else {
                Image(systemName: "mic").padding(4)
                Text(model.devices?.input?.name ?? "未检测到麦克风").truncationMode(.middle)
                if let target = model.armedTrack {
                    Image(systemName: "arrow.right").padding(4)
                    Text(target.name).foregroundStyle(Studio.ink)
                }
            }
            Spacer(minLength: 8)
            Text("48 kHz").monospacedDigit()
            Hairline(vertical: true).frame(height: 16)
            Button("回环校准") {
                if let id = model.armedTrack?.id { model.showCalibration(on: id) }
            }
            .buttonStyle(StudioButtonStyle(ink: Studio.blue)).disabled(model.armedTrack == nil || !model.canEdit)
        }
        .lineLimit(1).foregroundStyle(Studio.secondary)
        .padding(.horizontal, 20).frame(height: 46)
    }

    private var handle: some View {
        Color.clear.frame(width: Studio.gap).contentShape(Rectangle())
            .overlay { Capsule().fill(Studio.secondary.opacity(0.5)).frame(width: 3, height: 30) }
            .onHover { ($0 ? NSCursor.resizeLeftRight : NSCursor.arrow).set() }
            .gesture(DragGesture(coordinateSpace: .global)
                .updating($widthDelta) { event, state, _ in state = event.translation.width }
                .onEnded { inspectorWidth = min(410, max(320, inspectorWidth - $0.translation.width)) })
            .offset(x: -Studio.gap)
    }
}

private struct CountInOverlay: View {
    let model: WorkspaceViewModel
    var body: some View {
        if let state = model.countdown {
            let remaining = (state.totalBars - state.bar) * state.beatsPerBar + state.beatsPerBar - state.beat + 1
            VStack(spacing: 4) {
                Text("预备拍").font(Studio.title).foregroundStyle(Studio.secondary)
                Text("\(remaining)").font(.system(size: 60, weight: .medium)).monospacedDigit()
                Text("第 \(state.bar) 小节 · 第 \(state.beat) 拍").monospacedDigit()
            }
            .padding(28).studioCard().shadow(color: Studio.ink.opacity(0.08), radius: 16, y: 5)
        }
    }
}

private struct ExportProgressSheet: View {
    let progress: WorkspaceViewModel.ExportProgressState
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let clamped = min(1.0, max(0.0, progress.fraction))
        let percent = Int((clamped * 100).rounded())
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 12) {
                Image(systemName: "waveform.path.ecg")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(Studio.blue)
                    .frame(width: 36, height: 36)
                    .background(Studio.blue.opacity(0.14), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                VStack(alignment: .leading, spacing: 3) {
                    Text(progress.title)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Studio.ink)
                    Text(progress.detail)
                        .font(.system(size: 13))
                        .foregroundStyle(Studio.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 8)
                Text("\(percent)%")
                    .font(.system(size: 18, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(Studio.ink)
            }

            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule(style: .continuous)
                        .fill(Studio.ink.opacity(0.10))
                    Capsule(style: .continuous)
                        .fill(Studio.selectedSegment)
                        .frame(width: max(12, proxy.size.width * clamped))
                        .animation(.easeOut(duration: 0.14), value: clamped)
                }
            }
            .frame(height: 10)

            Text("离线渲染完成后将自动关闭本窗口")
                .font(.system(size: 12))
                .foregroundStyle(Studio.secondary)
        }
        .padding(26)
        .frame(width: 440)
        .background {
            LinearGradient(
                colors: colorScheme == .dark
                    ? [Color(red: 0.085, green: 0.112, blue: 0.165), Color(red: 0.065, green: 0.088, blue: 0.132)]
                    : [Color(red: 0.99, green: 0.995, blue: 1.0), Color(red: 0.955, green: 0.965, blue: 0.982)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        }
        .font(Studio.body)
        .foregroundStyle(Studio.ink)
    }
}
