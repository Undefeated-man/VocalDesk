import AppKit
import SwiftUI
import VocalDeskCore

enum TooltipDelayOption: Int, CaseIterable, Identifiable {
    case fast = 300
    case standard = 500
    case slow = 1000
    case off = 0

    var id: Int { rawValue }

    var label: String {
        switch self {
        case .fast: "0.3 秒"
        case .standard: "0.5 秒"
        case .slow: "1.0 秒"
        case .off: "关闭"
        }
    }
}

enum StudioPreferences {
    static let saveDirKey = "defaultSaveDirectory"
    static let exportDirKey = "defaultExportDirectory"
    static let exportFormatKey = "defaultExportFormat"
    static let defaultCountInKey = "defaultCountInBars"
    static let defaultBPMKey = "defaultBPM"
    static let defaultVocalPresetKey = "defaultVocalPreset"
    static let defaultSnapKey = "defaultSnapEnabled"
    static let defaultMetronomeVolumeKey = "defaultMetronomeVolume"
    static let ambientParticlesKey = "ambientParticlesEnabled"
    static let tooltipDelayKey = "tooltipDelayMs"

    static let fallbackMusicURL: URL = {
        FileManager.default.urls(for: .musicDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser
    }()

    static func defaultExportFormat(defaults: UserDefaults = .standard) -> ExportFormat {
        guard let raw = defaults.string(forKey: exportFormatKey),
              let format = ExportFormat(rawValue: raw) else { return .m4a }
        return format
    }

    static func defaultSnapEnabled(defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: defaultSnapKey) as? Bool ?? true
    }

    static var tooltipDelayMs: Int {
        let obj = UserDefaults.standard.object(forKey: tooltipDelayKey) as? Int
        return obj ?? TooltipDelayOption.standard.rawValue
    }

    static func vocalPreset(defaults: UserDefaults = .standard) -> VocalFXPreset {
        let raw = defaults.string(forKey: defaultVocalPresetKey)
        return VocalFXPreset.builtIns.first { $0.id.rawValue == raw } ?? .dry
    }

    static func makeConfiguredStudioProject(defaults: UserDefaults = .standard) -> Project {
        var project = Project.makeDefaultVocalStudio()
        let bpm = defaults.double(forKey: defaultBPMKey)
        project.bpm = (40...240).contains(bpm) ? bpm : 120
        project.countInBars = defaults.integer(forKey: defaultCountInKey)
        project.metronomeVolume = Float(defaults.object(forKey: defaultMetronomeVolumeKey) as? Double ?? 0.6)
        let preset = vocalPreset(defaults: defaults)
        for i in project.tracks.indices where project.tracks[i].role == .vocal {
            project.tracks[i].fxState = preset.state
        }
        return project
    }
}

enum StudioDirectory: CaseIterable {
    case project, export
    var title: String { self == .project ? "默认工程保存路径" : "默认成品导出路径" }
    var key: String { self == .project ? StudioPreferences.saveDirKey : StudioPreferences.exportDirKey }

    func url(defaults: UserDefaults = .standard) -> URL {
        guard let path = defaults.string(forKey: key), !path.isEmpty else { return StudioPreferences.fallbackMusicURL }
        return URL(fileURLWithPath: path, isDirectory: true)
    }
}

extension WorkspaceViewModel {
    func chooseDirectory(_ kind: StudioDirectory) {
        guard canEdit, commitBeforeCommand({ self.chooseDirectory(kind) }) else { return }
        let current = kind.url(defaults: defaults)
        panels.request(.directory(title: kind.title, current: current)) { [defaults] reply in
            guard case .files(let urls) = reply, let folder = urls.first else { return }
            defaults.set(folder.path, forKey: kind.key)
        }
    }
}

private enum SettingsSection: String, CaseIterable, Identifiable {
    case general = "通用与存储"
    case recording = "录音与调音"
    case appearance = "外观与交互"

    var id: Self { self }

    var symbol: String {
        switch self {
        case .general: "folder"
        case .recording: "mic"
        case .appearance: "sparkles"
        }
    }

    var subtitle: String {
        switch self {
        case .general: "默认保存路径、导出格式与未保存临时录音清理"
        case .recording: "新建工程默认人声预设、预备拍、速度与声卡校准"
        case .appearance: "深浅色主题、3D 光粒子背景动效与悬停提示节奏"
        }
    }
}

/// Apply the title bar once when the hosting view joins a window.
private struct SeamlessSettingsWindowHook: NSViewRepresentable {
    final class Hook: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.isMovableByWindowBackground = true
            if !window.styleMask.contains(.fullSizeContentView) {
                window.styleMask.insert(.fullSizeContentView)
            }
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    func makeNSView(context: Context) -> Hook { Hook() }
    func updateNSView(_ view: Hook, context: Context) {}
}

struct SettingsView: View {
    let model: WorkspaceViewModel
    @Binding var appearance: Appearance
    @Environment(\.colorScheme) private var colorScheme
    @ViewState private var activeSection: SettingsSection = .general
    @ViewState private var showRetentionMenu = false

    @AppStorage(StudioPreferences.saveDirKey) private var saveDirPath = ""
    @AppStorage(StudioPreferences.exportDirKey) private var exportDirPath = ""
    @AppStorage(StudioPreferences.exportFormatKey) private var exportFormatRaw = ExportFormat.m4a.rawValue
    @AppStorage(StudioPreferences.defaultCountInKey) private var defaultCountInBars = 0
    @AppStorage(StudioPreferences.defaultBPMKey) private var defaultBPM = 120.0
    @AppStorage(StudioPreferences.defaultVocalPresetKey) private var defaultVocalPresetRaw = VocalFXPresetID.dry.rawValue
    @AppStorage(StudioPreferences.defaultSnapKey) private var defaultSnapEnabled = true
    @AppStorage(StudioPreferences.defaultMetronomeVolumeKey) private var defaultMetronomeVolume = 0.6
    @AppStorage(StudioPreferences.ambientParticlesKey) private var ambientParticlesEnabled = true
    @AppStorage(StudioPreferences.tooltipDelayKey) private var tooltipDelayMs = TooltipDelayOption.standard.rawValue

    var body: some View {
        HStack(spacing: Studio.gap) {
            sidebar
            detailPane
        }
        .padding(.top, 38)
        .padding(.horizontal, Studio.gap)
        .padding(.bottom, Studio.gap)
        .frame(width: 760, height: 590)
        .background {
            ZStack {
                LinearGradient(
                    colors: colorScheme == .dark
                        ? [Color(red: 0.055, green: 0.075, blue: 0.115), Color(red: 0.088, green: 0.118, blue: 0.175)]
                        : [Color(red: 0.945, green: 0.958, blue: 0.978), Color(red: 0.975, green: 0.98, blue: 0.99)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                SeamlessSettingsWindowHook()
            }
            .ignoresSafeArea()
        }
        .font(Studio.body)
        .foregroundStyle(Studio.ink)
        .tint(Studio.blue)
        .preferredColorScheme(appearance.scheme)
        .onAppear { model.refreshTempCacheSize() }
    }

    // MARK: - Sidebar

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "waveform")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(Studio.blue)
                    .padding(4)
                VStack(alignment: .leading, spacing: 1) {
                    Text("VocalDesk")
                        .font(.system(size: 16, weight: .semibold))
                    Text("偏好设置")
                        .font(.system(size: 12))
                        .foregroundStyle(Studio.secondary)
                }
            }
            .padding(.horizontal, 10)
            .padding(.top, 6)
            .padding(.bottom, 14)

            ForEach(SettingsSection.allCases) { section in
                let selected = activeSection == section
                Button {
                    activeSection = section
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: section.symbol)
                            .font(.system(size: 15, weight: .medium))
                            .frame(width: 22, height: 22)
                            .padding(2)
                        Text(section.rawValue)
                            .font(.system(size: 14, weight: selected ? .semibold : .medium))
                        Spacer()
                    }
                    .foregroundStyle(selected ? Studio.onAccent : Studio.ink)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(
                        selected ? Studio.selectedSegment : Color.clear,
                        in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            Spacer()

            Text("新建工程默认项从下个工程生效")
                .font(.system(size: 11.5))
                .foregroundStyle(Studio.secondary)
                .padding(.horizontal, 12)
                .padding(.bottom, 6)
        }
        .padding(14)
        .frame(width: 204)
        .studioCard()
    }

    // MARK: - Detail Pane (Zero nested rounded-box clutter, zero native scrollbar gutter)

    private var detailPane: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(activeSection.rawValue)
                        .font(.system(size: 20, weight: .semibold))
                    Text(activeSection.subtitle)
                        .font(.system(size: 13))
                        .foregroundStyle(Studio.secondary)
                }

                switch activeSection {
                case .general: generalContent
                case .recording: recordingContent
                case .appearance: appearanceContent
                }
            }
            .padding(26)
        }
        .id(activeSection)
        .scrollIndicators(.never)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .studioCard()
    }

    // MARK: - General & Storage

    private var generalContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            sectionHeading("文件与导出")
            directoryRow(
                kind: .project,
                hint: "新建工程保存时默认定位到此文件夹",
                path: saveDirPath,
                fallback: StudioPreferences.fallbackMusicURL,
                onReset: { saveDirPath = "" }
            )
            Hairline()
            directoryRow(
                kind: .export,
                hint: "导出 WAV 或 M4A 混音时的默认输出位置",
                path: exportDirPath,
                fallback: StudioPreferences.fallbackMusicURL,
                onReset: { exportDirPath = "" }
            )
            Hairline()
            settingsRow("默认导出格式", hint: "分享推荐 M4A，后期精修推荐 WAV 无损") {
                pillSegment(
                    options: [(ExportFormat.m4a.rawValue, "M4A 分享版"), (ExportFormat.wav.rawValue, "WAV 无损")],
                    selection: $exportFormatRaw
                )
            }

            sectionHeading("未保存的临时录音缓存")
                .padding(.top, 18)
            settingsRow("自动清理策略", hint: "仅清理未保存临时目录，绝不动已保存工程") {
                Button {
                    StudioTooltipController.shared.dismiss()
                    showRetentionMenu.toggle()
                } label: {
                    HStack(spacing: 6) {
                        Text(model.tempCacheRetention.label)
                            .font(.system(size: 13.5, weight: .medium))
                        Image(systemName: "chevron.down")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(Studio.secondary)
                    }
                    .padding(.horizontal, 14)
                    .frame(height: 34)
                    .background(Studio.ink.opacity(0.08), in: Capsule(style: .continuous))
                }
                .buttonStyle(.plain)
                .popover(isPresented: $showRetentionMenu, arrowEdge: .bottom) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("未保存临时缓存保留时长")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Studio.secondary)
                            .padding(.horizontal, 10)
                            .padding(.bottom, 4)
                        ForEach(TempCacheRetention.allCases) { option in
                            StudioMenuOptionRow(
                                symbol: option == .onQuit ? "trash" : "clock",
                                title: option.label,
                                selected: model.tempCacheRetention == option
                            ) {
                                model.tempCacheRetention = option
                                showRetentionMenu = false
                            }
                        }
                    }
                    .padding(14)
                    .frame(width: 264)
                    .preferredColorScheme(appearance.scheme)
                }
            }
            Hairline()
            settingsRow("当前临时缓存占用", hint: "异常退出残留的未保存片段可在此一键清理") {
                HStack(spacing: 12) {
                    Text(model.tempCacheSizeText)
                        .font(.system(size: 13.5, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(Studio.ink)
                    Button {
                        model.cleanupExpiredScratch(forceAllInactive: true)
                    } label: {
                        Text(model.cleaningCache ? "清理中…" : "立即清理")
                            .font(.system(size: 13, weight: .medium))
                            .padding(.horizontal, 14)
                            .frame(height: 32)
                    }
                    .buttonStyle(StudioButtonStyle(accent: .primary))
                    .disabled(model.cleaningCache)
                }
            }
        }
    }

    // MARK: - Recording & Tuning

    private var recordingContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            sectionHeading("新建工程默认项")
            settingsRow("人声轨默认预设", hint: "打开新工程即自动套用你最习惯的唱歌模式") {
                pillSegment(
                    options: [
                        (VocalFXPresetID.dry.rawValue, "原声"),
                        (VocalFXPresetID.clear.rawValue, "清澈"),
                        (VocalFXPresetID.ktv.rawValue, "KTV"),
                        (VocalFXPresetID.studio.rawValue, "录音棚"),
                        (VocalFXPresetID.bathroom.rawValue, "浴室")
                    ],
                    selection: $defaultVocalPresetRaw
                )
            }
            Hairline()
            settingsRow("默认预备拍倒计时", hint: "录音开始前的节拍器提示小节数") {
                pillSegment(
                    options: [(0, "关"), (1, "1 小节"), (2, "2 小节")],
                    selection: $defaultCountInBars
                )
            }
            Hairline()
            settingsRow("默认节拍速度", hint: "新建工程的初始速度（40 – 240 BPM）") {
                HStack(spacing: 8) {
                    Button { defaultBPM = max(40, defaultBPM - 2) } label: {
                        Image(systemName: "minus").font(.system(size: 12, weight: .semibold)).frame(width: 28, height: 28)
                    }
                    .buttonStyle(StudioButtonStyle())
                    Text("\(Int(defaultBPM.rounded())) BPM")
                        .font(.system(size: 13.5, weight: .semibold))
                        .monospacedDigit()
                        .frame(width: 66)
                    Button { defaultBPM = min(240, defaultBPM + 2) } label: {
                        Image(systemName: "plus").font(.system(size: 12, weight: .semibold)).frame(width: 28, height: 28)
                    }
                    .buttonStyle(StudioButtonStyle())
                }
            }
            Hairline()
            settingsRow("节拍器默认音量", hint: "实时播放与倒计时提示音的响度") {
                HStack(spacing: 10) {
                    Slider(value: $defaultMetronomeVolume, in: 0...1)
                        .frame(width: 140)
                    Text("\(Int((defaultMetronomeVolume * 100).rounded()))%")
                        .font(.system(size: 13, weight: .medium))
                        .monospacedDigit()
                        .frame(width: 40, alignment: .trailing)
                }
            }
            Hairline()
            settingsRow("时间轴磁吸对齐", hint: "拖动和裁剪片段时自动吸附到节拍与播放头") {
                Toggle("", isOn: $defaultSnapEnabled)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(Studio.selectedSegment)
            }

            sectionHeading("音频设备与延迟")
                .padding(.top, 18)
            settingsRow(
                "输出：\(model.devices?.output?.name ?? "系统默认")",
                hint: "输入：\(model.devices?.input?.name ?? "系统默认")"
            ) {
                Button {
                    if let trackID = model.armedTrack?.id ?? model.selectedTrackID {
                        model.showCalibration(on: trackID)
                        model.panels.workspace?.makeKeyAndOrderFront(nil)
                    }
                } label: {
                    Text("回环延迟校准")
                        .font(.system(size: 13, weight: .medium))
                        .padding(.horizontal, 14)
                        .frame(height: 32)
                }
                .buttonStyle(StudioButtonStyle(accent: .primary))
                .disabled(!model.canEdit || model.armedTrack == nil)
            }
        }
    }

    // MARK: - Appearance & Interaction

    private var appearanceContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            sectionHeading("主题与氛围")
            settingsRow("外观主题", hint: "与右上角外观菜单实时同步") {
                pillSegment(
                    options: Appearance.allCases.map { ($0, $0.rawValue) },
                    selection: $appearance
                )
            }
            Hairline()
            settingsRow("背景 3D 光粒子曲面", hint: "关闭后切为纯净哑光底；窗口失焦时会自动静帧省电") {
                Toggle("", isOn: $ambientParticlesEnabled)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(Studio.selectedSegment)
            }

            sectionHeading("交互提示")
                .padding(.top, 18)
            settingsRow("悬停说明浮窗延迟", hint: "鼠标静止停在按钮上多久后弹出说明气泡") {
                pillSegment(
                    options: TooltipDelayOption.allCases.map { ($0.rawValue, $0.label) },
                    selection: $tooltipDelayMs
                )
            }
        }
    }

    // MARK: - Reusable Studio Components

    private func sectionHeading(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(Studio.secondary)
            .padding(.bottom, 6)
    }

    private func pillSegment<Value: Hashable>(
        options: [(Value, String)],
        selection: Binding<Value>
    ) -> some View {
        HStack(spacing: 3) {
            ForEach(options, id: \.0) { value, label in
                let active = selection.wrappedValue == value
                Button {
                    selection.wrappedValue = value
                } label: {
                    Text(label)
                        .font(.system(size: 12.5, weight: active ? .semibold : .medium))
                        .foregroundStyle(active ? Studio.onAccent : Studio.ink)
                        .padding(.horizontal, 11)
                        .frame(height: 28)
                        .background(
                            active ? Studio.selectedSegment : Color.clear,
                            in: Capsule(style: .continuous)
                        )
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(Studio.ink.opacity(0.08), in: Capsule(style: .continuous))
    }

    private func settingsRow<Control: View>(
        _ title: String,
        hint: String,
        @ViewBuilder control: () -> Control
    ) -> some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(Studio.ink)
                Text(hint)
                    .font(.system(size: 12))
                    .foregroundStyle(Studio.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 10)
            control()
        }
        .padding(.vertical, 12)
    }

    private func directoryRow(
        kind: StudioDirectory,
        hint: String,
        path: String,
        fallback: URL,
        onReset: @escaping () -> Void
    ) -> some View {
        let title = kind.title
        let activeURL = path.isEmpty ? fallback : URL(fileURLWithPath: path, isDirectory: true)
        let displayPath = activeURL.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 14, weight: .medium))
                    Text(hint)
                        .font(.system(size: 12))
                        .foregroundStyle(Studio.secondary)
                }
                Spacer(minLength: 8)
                HStack(spacing: 6) {
                    Button {
                        model.chooseDirectory(kind)
                    } label: {
                        Text("选择…")
                            .font(.system(size: 12.5, weight: .medium))
                            .padding(.horizontal, 12)
                            .frame(height: 30)
                    }
                    .buttonStyle(StudioButtonStyle())
                    .disabled(!model.canEdit)
                    Button {
                        NSWorkspace.shared.open(activeURL)
                    } label: {
                        Image(systemName: "folder")
                            .font(.system(size: 13.5, weight: .medium))
                            .frame(width: 30, height: 30)
                    }
                    .buttonStyle(StudioButtonStyle())
                    .studioTooltip("在访达中打开该文件夹")
                    if !path.isEmpty {
                        Button {
                            onReset()
                        } label: {
                            Image(systemName: "arrow.counterclockwise")
                                .font(.system(size: 13, weight: .medium))
                                .frame(width: 30, height: 30)
                        }
                        .buttonStyle(StudioButtonStyle())
                        .studioTooltip("恢复默认路径")
                    }
                }
            }
            Text(displayPath)
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(Studio.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(.vertical, 12)
    }
}
