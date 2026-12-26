import SwiftUI
import VocalDeskCore

struct TransportBarView: View {
    let model: WorkspaceViewModel
    @Binding var appearance: Appearance
    @Environment(\.openSettings) private var openSettings
    @ViewState private var bpmDraft = ""
    @ViewState private var showExport = false
    @ViewState private var showCountIn = false
    @FocusState private var editingBPM: Bool

    private var recording: Bool { model.take != nil }

    var body: some View {
        GeometryReader { proxy in
            controls(width: proxy.size.width)
                .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .frame(height: Studio.transportHeight)
        .studioCard()
    }

    private func controls(width: CGFloat) -> some View {
        @Bindable var workspace = model
        #if ENABLE_SYSTEM_AUDIO_CAPTURE
        let available = width - (model.captureProviders.isEmpty ? 0 : 90)
        #else
        let available = width
        #endif
        let compact = available < 1170
        return HStack(spacing: compact ? 4 : available < 1280 ? 6 : 10) {
            HStack(spacing: 3) {
                Image(systemName: "waveform").font(.system(size: 20, weight: .semibold)).padding(4)
                if !compact { Text("VocalDesk").font(.system(size: 20, weight: .semibold)).tracking(-0.5) }
            }
            Spacer(minLength: 0)
            transport
            TransportTimecode(model: model)
            divider
            tempo.fixedSize(horizontal: true, vertical: false)
            divider
            HStack(spacing: 1) {
                ToolButton("arrow.uturn.backward", "撤销", action: model.undo).disabled(!model.canUndo)
                ToolButton("arrow.uturn.forward", "重做", action: model.redo).disabled(!model.canRedo)
                SplitButton(model: model)
                ToolButton("rectangle.compress.vertical", "合并这条轨道的全部片段", action: model.mergeClips)
                    .disabled(!model.canMerge)
            }
            Spacer(minLength: 0)
            Button {
                model.toggleLyricsVisibility()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "text.quote")
                        .font(.system(size: 16, weight: .medium))
                    Text("歌词")
                        .font(.system(size: 15, weight: .medium))
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 8)
            }
            .buttonStyle(StudioButtonStyle(accent: model.lyricsVisible ? .primary : nil))
            .disabled(!model.canEdit)
            .studioTooltip(model.lyricsVisible ? "隐藏三行滚动歌词提词器" : "打开三行滚动歌词提词器（支持 QQ 音乐 LRC & ←/→ 翻页）")
            #if ENABLE_SYSTEM_AUDIO_CAPTURE
            if !model.captureProviders.isEmpty { CaptureButton(model: model) }
            #endif
            Button {
                StudioTooltipController.shared.dismiss()
                showExport.toggle()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "square.and.arrow.up")
                        .font(.system(size: 17, weight: .medium))
                    Text("导出")
                        .font(.system(size: 15, weight: .medium))
                    Image(systemName: "chevron.down")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Studio.secondary)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }
            .buttonStyle(StudioButtonStyle())
            .disabled(!model.canEdit)
            .studioTooltip("导出混音、分轨或字幕封面视频")
            .popover(isPresented: $showExport, arrowEdge: .bottom) {
                exportPopover
            }
            divider
            Button {
                StudioTooltipController.shared.dismiss()
                model.appearancePresented.toggle()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: appearance.symbol)
                        .font(.system(size: 17, weight: .medium))
                    if !compact { Text(appearance.rawValue).font(.system(size: 15, weight: .medium)) }
                    Image(systemName: "chevron.down")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Studio.secondary)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }
            .buttonStyle(StudioButtonStyle())
            .accessibilityLabel("外观主题，\(appearance.rawValue)")
            .studioTooltip("切换系统 / 浅色 / 深色主题")
            .popover(isPresented: $workspace.appearancePresented, arrowEdge: .bottom) {
                appearancePopover
            }
            ToolButton("gearshape", "打开偏好设置（⌘,）") {
                openSettings()
            }
        }
        .lineLimit(1)
        .padding(.horizontal, compact ? 10 : 18)
    }

    private var divider: some View { Hairline(vertical: true).frame(height: 24) }

    private var exportPopover: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("导出作品")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Studio.secondary)
                .padding(.horizontal, 10)
                .padding(.bottom, 4)
            StudioMenuOptionRow(
                symbol: "music.note.list",
                title: "导出融合混音",
                subtitle: "混合为单首 WAV / M4A",
                shortcut: "⌘E"
            ) {
                showExport = false
                model.exportMix()
            }
            StudioMenuOptionRow(
                symbol: "square.stack.3d.up",
                title: "导出全部分轨文件",
                subtitle: "每条分轨从 0:00 开始",
                shortcut: "⇧⌘E"
            ) {
                showExport = false
                model.exportStems()
            }
            StudioMenuOptionRow(
                symbol: "film",
                title: "导出字幕封面视频（MP4）",
                subtitle: "混音配上封面和分屏字幕",
                shortcut: "⌥⌘E"
            ) {
                showExport = false
                model.openVideoCoverExport()
            }
        }
        .padding(14)
        .frame(width: 320)
        .preferredColorScheme(appearance.scheme)
    }

    private var countInPopover: some View {
        let current = model.project.countInBars
        return VStack(alignment: .leading, spacing: 6) {
            Text("录音预备拍")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Studio.secondary)
                .padding(.horizontal, 10)
                .padding(.bottom, 4)
            StudioMenuOptionRow(symbol: "bolt.fill", title: "关闭", subtitle: "点录制立即开始录音", selected: current == 0) {
                model.edit { $0.countInBars = 0 }
                showCountIn = false
            }
            StudioMenuOptionRow(symbol: "1.circle", title: "1 小节预备拍", subtitle: "4 拍节拍提示后自动开录", selected: current == 1) {
                model.edit { $0.countInBars = 1 }
                showCountIn = false
            }
            StudioMenuOptionRow(symbol: "2.circle", title: "2 小节预备拍", subtitle: "8 拍充裕准备后自动开录", selected: current == 2) {
                model.edit { $0.countInBars = 2 }
                showCountIn = false
            }
        }
        .padding(14)
        .frame(width: 256)
        .preferredColorScheme(appearance.scheme)
    }

    private var appearancePopover: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("外观主题")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Studio.secondary)
                .padding(.horizontal, 10)
                .padding(.bottom, 4)
            ForEach(Appearance.allCases) { option in
                let active = appearance == option
                Button {
                    appearance = option
                    model.appearancePresented = false
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: option.symbol)
                            .font(.system(size: 16, weight: .medium))
                            .frame(width: 24, height: 24)
                            .padding(4)
                            .foregroundStyle(active ? Studio.onAccent : Studio.ink)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(option.rawValue)
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(active ? Studio.onAccent : Studio.ink)
                            Text(appearanceSubtitle(option))
                                .font(.system(size: 12))
                                .foregroundStyle(active ? Studio.onAccent.opacity(0.84) : Studio.secondary)
                        }
                        Spacer(minLength: 8)
                        if active {
                            Image(systemName: "checkmark")
                                .font(.system(size: 13, weight: .bold))
                                .foregroundStyle(Studio.onAccent)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(
                        active ? Studio.selectedSegment : Color.clear,
                        in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(14)
        .frame(width: 248)
        .preferredColorScheme(appearance.scheme)
    }

    private func appearanceSubtitle(_ option: Appearance) -> String {
        switch option {
        case .system: "自动同步 macOS 系统深浅色"
        case .light: "明亮通透的浅色工作室"
        case .dark: "沉浸高对比的暗调录音棚"
        }
    }

    private var transport: some View {
        HStack(spacing: 4) {
            let playing = model.playing && !recording
            ToolButton(playing ? "pause.fill" : "play.fill", playing ? "暂停" : "播放",
                       accent: playing ? .primary : nil, action: model.togglePlayback)
                .disabled(!model.canEdit)
            ToolButton("stop.fill", "停止并返回起点", action: model.stop)
                .disabled(!model.canStop)
            Button { model.record() } label: {
                HStack(spacing: 0) {
                    Image(systemName: recording ? "stop.fill" : "circle.fill").padding(5)
                    Text(recording ? "停止" : "录制").font(Studio.title)
                }
                .frame(width: 86, height: 38)
            }
            .buttonStyle(StudioButtonStyle(accent: .record))
            .disabled(!recording && (!model.canEdit || model.armedTrack == nil))
            .studioTooltip(recording ? "结束当前录音" : "一键录到「\(model.armedTrack?.name ?? "所选轨道")」")
        }
    }

    private var tempo: some View {
        HStack(spacing: 5) {
            TextField("速度", text: $bpmDraft)
                .font(Studio.title).monospacedDigit().textFieldStyle(.plain)
                .multilineTextAlignment(.trailing).frame(width: 36)
                .focused($editingBPM)
                .onSubmit { editingBPM = false }
                .onExitCommand { bpmDraft = String(Int(model.project.bpm.rounded())); editingBPM = false }
                .onDisappear { model.setFocus(.bpm, active: false) }
                .onChange(of: editingBPM) { _, focused in
                    model.setFocus(.bpm, active: focused) {
                        if let value = Int(bpmDraft) { model.edit { $0.bpm = Double(value) } }
                        bpmDraft = String(Int(model.project.bpm.rounded()))
                    }
                }
                .onChange(of: model.project.bpm, initial: true) { _, bpm in
                    bpmDraft = String(Int(bpm.rounded()))
                }
                .help("每分钟 40 至 240 拍")
            Text("BPM").foregroundStyle(Studio.secondary).monospacedDigit()
            Stepper("速度", value: Binding(get: { model.project.bpm }, set: { value in
                model.edit { $0.bpm = value }
            }), in: 40...240)
            .labelsHidden().controlSize(.small)
            ToolButton(model.project.isMetronomeEnabled ? "metronome.fill" : "metronome",
                       "节拍器", accent: model.project.isMetronomeEnabled ? .primary : nil) {
                model.edit { $0.isMetronomeEnabled.toggle() }
            }
            Button {
                StudioTooltipController.shared.dismiss()
                showCountIn.toggle()
            } label: {
                let bars = model.project.countInBars
                let value = bars == 0 ? "关" : "\(bars) 小节"
                HStack(spacing: 4) {
                    Text("预备拍 \(value)")
                        .font(.system(size: 13.5, weight: .medium))
                        .monospacedDigit()
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(Studio.secondary)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
            }
            .buttonStyle(StudioButtonStyle())
            .studioTooltip("设置录音前倒计时预备拍小节数")
            .popover(isPresented: $showCountIn, arrowEdge: .bottom) {
                countInPopover
            }
        }
        .disabled(!model.canEdit)
    }
}

private struct TransportTimecode: View {
    let model: WorkspaceViewModel
    var body: some View {
        Text(Studio.timecode(model.playhead))
            .font(.system(size: 20, weight: .medium)).monospacedDigit()
            .foregroundStyle(model.take != nil ? Studio.recordSignal : Studio.ink)
            .frame(minWidth: 111, alignment: .leading)
    }
}

private struct SplitButton: View {
    let model: WorkspaceViewModel
    var body: some View {
        ToolButton("scissors", "在播放头处剪切", action: model.splitClip).disabled(!model.canSplit)
    }
}
