import SwiftUI
import VocalDeskCore

struct MainWorkspaceView: View {
    let model: WorkspaceViewModel
    @Binding var appearance: Appearance
    @Environment(\.accessibilityReduceMotion) private var reduced
    @AppStorage("inspectorWidth") private var inspectorWidth = 352.0
    @GestureState private var widthDelta = 0.0

    private var presentsOverlay: Bool {
        #if ENABLE_SYSTEM_AUDIO_CAPTURE
        if model.capture.isPresented { return true }
        #endif
        return model.calibrationID != nil
    }

    var body: some View {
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
        .background { AmbientParticlesView(obscured: presentsOverlay) }
        .font(Studio.body).foregroundStyle(Studio.ink).tint(Studio.blue)
        .blur(radius: presentsOverlay ? 26 : 0)
        .animation(reduced ? nil : .easeOut(duration: 0.2), value: presentsOverlay)
        .sheet(isPresented: Binding(get: { model.calibrationID != nil }, set: { if !$0 { model.calibrationID = nil } })) {
            CalibrationSheet(model: model).preferredColorScheme(appearance.scheme)
        }
        .alert("VocalDesk", isPresented: Binding(get: { model.problem != nil }, set: { if !$0 { model.problem = nil } })) {
            Button("知道了", role: .cancel) { model.problem = nil }
        } message: { Text(model.problem ?? "") }
        .task {
            while !Task.isCancelled {
                model.refreshDevices()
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
            while model.playing && !Task.isCancelled {
                model.updateTransport()
                try? await Task.sleep(for: .milliseconds(33))
            }
        }
    }

    private var studio: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Menu {
                    Button("新建工程", action: model.newProject)
                    Button("打开工程…", action: model.chooseProject)
                    Button("保存") { model.save() }
                    Button("另存为…") { model.save(asCopy: true) }
                } label: {
                    HStack(spacing: 4) {
                        Text(model.documentName).font(Studio.title).lineLimit(1).truncationMode(.middle)
                        Image(systemName: "chevron.down").padding(4)
                    }
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden)
                .fixedSize(horizontal: true, vertical: false).frame(maxWidth: 222, alignment: .leading).clipped()
                .disabled(!model.canEdit)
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
            Hairline()
            TimelineCanvasView(model: model)
                .id(model.sessionID)
                .overlay { CountInOverlay(model: model).allowsHitTesting(false) }
            Hairline()
            status
        }
        .studioCard()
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
