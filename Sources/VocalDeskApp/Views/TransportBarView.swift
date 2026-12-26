import SwiftUI
import VocalDeskCore

struct TransportBarView: View {
    let model: WorkspaceViewModel
    @Binding var appearance: Appearance
    @ViewState private var bpmDraft = ""
    @FocusState private var editingBPM: Bool

    private var recording: Bool { model.take != nil }

    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 3) {
                Image(systemName: "waveform").font(.system(size: 20, weight: .semibold)).padding(4)
                Text("VocalDesk").font(.system(size: 20, weight: .semibold)).tracking(-0.5)
            }
            Spacer(minLength: 0)
            transport
            Text(Studio.timecode(model.playhead))
                .font(.system(size: 20, weight: .medium)).monospacedDigit()
                .foregroundStyle(recording ? Studio.record : Studio.ink)
                .frame(minWidth: 111, alignment: .leading)
            divider
            tempo.fixedSize(horizontal: true, vertical: false)
            divider
            HStack(spacing: 1) {
                ToolButton("arrow.uturn.backward", "撤销", action: model.undo).disabled(!model.canUndo)
                ToolButton("arrow.uturn.forward", "重做", action: model.redo).disabled(!model.canRedo)
                ToolButton("scissors", "在播放头处剪切", action: model.splitClip).disabled(!model.canSplit)
                ToolButton("rectangle.compress.vertical", "合并这条轨道的全部片段", action: model.mergeClips)
                    .disabled(!model.canMerge)
            }
            Spacer(minLength: 0)
            if !model.captureProviders.isEmpty { captureMenu }
            Button(action: model.exportMix) {
                HStack(spacing: 0) {
                    Image(systemName: "square.and.arrow.up").padding(5)
                    Text("导出").fontWeight(.medium).padding(.trailing, 5)
                }
            }
            .buttonStyle(StudioButtonStyle()).disabled(!model.canEdit).help("导出 WAV 或 M4A 混音")
            divider
            Menu {
                Picker("外观", selection: $appearance) {
                    ForEach(Appearance.allCases) { option in
                        Label(option.rawValue, systemImage: option.symbol).tag(option)
                    }
                }
                .pickerStyle(.inline)
            } label: {
                HStack(spacing: 0) {
                    Image(systemName: appearance.symbol).padding(5)
                    Text(appearance.rawValue)
                    Image(systemName: "chevron.down").padding(5)
                }
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("外观")
        }
        .lineLimit(1)
        .padding(.horizontal, 18).frame(height: 70)
        .studioCard()
    }

    private var divider: some View { Hairline(vertical: true).frame(height: 24) }

    private var transport: some View {
        HStack(spacing: 4) {
            ToolButton(model.playing && !recording ? "pause.fill" : "play.fill",
                       model.playing ? "暂停" : "播放", action: model.togglePlayback)
                .disabled(!model.canEdit)
            ToolButton("stop.fill", "停止并返回起点", action: model.stop)
                .disabled(!model.playing && model.playhead == 0)
            Button { model.record() } label: {
                HStack(spacing: 0) {
                    Image(systemName: recording ? "stop.fill" : "circle.fill").padding(5)
                    Text(recording ? "停止" : "录制").font(Studio.title)
                }
                .frame(width: 86, height: 38)
                .foregroundStyle(Studio.recordInk)
                .background(Studio.record, in: Capsule(style: .continuous))
            }
            .buttonStyle(.plain)
            .disabled(!recording && (!model.canEdit || model.armedTrack == nil))
            .help(recording ? "结束录音" : "录到\(model.armedTrack?.name ?? "所选轨道")")
        }
    }

    private var tempo: some View {
        HStack(spacing: 5) {
            TextField("速度", text: $bpmDraft)
                .font(Studio.title).monospacedDigit().textFieldStyle(.plain)
                .multilineTextAlignment(.trailing).frame(width: 36)
                .focused($editingBPM)
                .onSubmit { editingBPM = false }
                .onChange(of: editingBPM) { _, focused in
                    model.editingText = focused
                    guard !focused else { return }
                    if let value = Int(bpmDraft) { model.edit { $0.bpm = Double(value) } }
                    bpmDraft = String(Int(model.project.bpm.rounded()))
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
                       "节拍器", color: model.project.isMetronomeEnabled ? Studio.blue : Studio.ink) {
                model.edit { $0.isMetronomeEnabled.toggle() }
            }
            Menu {
                Picker("预备拍", selection: Binding(get: { model.project.countInBars }, set: { value in
                    model.edit { $0.countInBars = value }
                })) {
                    Text("关").tag(0)
                    Text("1 小节").tag(1)
                    Text("2 小节").tag(2)
                }
                .pickerStyle(.inline)
            } label: {
                let bars = model.project.countInBars
                let value = bars == 0 ? "关" : "\(bars) 小节"
                Label("预备拍 \(value)", systemImage: "chevron.down").monospacedDigit().padding(4)
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().tint(Studio.ink)
        }
        .disabled(!model.canEdit)
    }

    private var captureMenu: some View {
        Menu {
            ForEach(model.captureProviders.indices, id: \.self) { i in
                Button("音源 \(i + 1)") { model.record(provider: model.captureProviders[i]) }
            }
        } label: {
            Image(systemName: "waveform.badge.plus").padding(5)
        }
        .menuStyle(.borderlessButton).fixedSize()
        .disabled(!model.canEdit || model.armedTrack == nil).help("选择录音来源")
    }
}
