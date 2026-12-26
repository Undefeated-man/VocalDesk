import SwiftUI
import VocalDeskCore

struct TrackHeaderView: View {
    let model: WorkspaceViewModel
    let track: Track
    @ViewState private var name = ""
    @ViewState private var showTrackMenu = false
    @FocusState private var renaming: Bool

    private var selected: Bool { model.selectedTrackID == track.id }
    private var recording: Bool { model.take?.trackID == track.id }
    private var color: Color { Studio.wave(track.role) }

    var body: some View {
        VStack(spacing: 5) {
            titleRow
            StereoMeter(model: model, id: track.id, color: recording ? Studio.recordSignal : color)
                .frame(height: 9).padding(.vertical, 3)
            control("音量", value: track.volume == 0 ? "−∞ dB" : String(format: "%+.1f dB", 20 * log10(track.volume))) {
                Slider(value: mixer(\.volume), in: 0...1.5, onEditingChanged: model.setAdjusting)
                    .accessibilityLabel("音量")
            }
            control("声像", value: panLabel) {
                Slider(value: mixer(\.pan), in: -1...1, onEditingChanged: model.setAdjusting)
                    .accessibilityLabel("声像")
            }
            HStack(spacing: 8) {
                Text("延迟微调").foregroundStyle(Studio.secondary)
                Slider(value: latency, in: -200...200, onEditingChanged: model.setAdjusting)
                    .accessibilityLabel("延迟微调")
                Text(String(format: "%+.1f ms", track.latencyOffsetMs)).monospacedDigit()
                    .frame(width: 80, alignment: .trailing)
                Stepper("延迟微调", value: latency, in: -200...200, step: 1)
                    .labelsHidden().controlSize(.small)
            }
            .frame(height: 23)
            .disabled(!model.canEdit)
            .help("负值让声音提前，正值让声音延后")
        }
        .lineLimit(1).tint(Studio.blue)
        .padding(.horizontal, 16)
        .frame(width: Studio.headerWidth, height: Studio.rowHeight)
        .background(selected ? Studio.blue.opacity(0.06) : .clear)
        .overlay(alignment: .leading) {
            if selected { Rectangle().fill(Studio.blue).frame(width: 3) }
        }
        .overlay(alignment: .bottom) { Hairline() }
        .contentShape(Rectangle())
        .onTapGesture { if !selected { model.select(track.id) } }
    }

    private var titleRow: some View {
        HStack(spacing: 2) {
            Image(systemName: track.role == .backing ? "music.note" : "mic")
                .font(Studio.title).foregroundStyle(color).padding(5)
            TextField("轨道名称", text: $name)
                .font(Studio.title).textFieldStyle(.plain).focused($renaming)
                .onChange(of: track.name, initial: true) { _, value in name = value }
                .onChange(of: renaming) { _, focused in
                    if focused { model.select(track.id) }
                    model.setFocus(.track(track.id), active: focused) {
                        model.renameTrack(track.id, to: name)
                        name = model.track(track.id)?.name ?? track.name
                    }
                }
                .onDisappear { model.setFocus(.track(track.id), active: false) }
                .onSubmit { renaming = false }
                .onExitCommand { name = track.name; renaming = false }
                .disabled(!model.canEdit)
                .help("点击修改轨道名称")
            Button {
                model.select(track.id)
                let willArm = !track.isArmed
                model.edit { project in
                    for i in project.tracks.indices {
                        project.tracks[i].isArmed = willArm && project.tracks[i].id == track.id
                    }
                }
            } label: {
                Text("R").fontWeight(.semibold).frame(width: 26, height: 28)
            }
            .buttonStyle(StudioButtonStyle(accent: track.isArmed || recording ? .record : nil, ink: Studio.secondary))
            .disabled(!model.canEdit)
            .accessibilityLabel(track.isArmed ? "取消武装录音" : "设为待录轨道")
            .accessibilityValue(track.isArmed ? "开" : "关")
            .studioTooltip(track.isArmed ? "已设为待录轨道（点击顶栏「录制」开录）" : "点击设为待录轨道")
            toggle("M", "静音", \.isMuted, .primary)
            toggle("S", "独奏", \.isSolo, .solo)
            Button {
                model.inspectorID = model.inspectorID == track.id ? nil : track.id
            } label: {
                Text("FX").fontWeight(.semibold).frame(width: 30, height: 28)
            }
            .buttonStyle(StudioButtonStyle(accent: model.inspectorID == track.id ? .primary : nil, ink: Studio.secondary))
            .studioTooltip("打开轨道人声调音抽屉（预设 / EQ / 混响 / 压缩）")
            Button {
                StudioTooltipController.shared.dismiss()
                showTrackMenu.toggle()
            } label: {
                Image(systemName: "ellipsis").font(.system(size: 15, weight: .medium)).frame(width: 20, height: 20).padding(5)
            }
            .buttonStyle(StudioButtonStyle())
            .disabled(!model.canEdit).accessibilityLabel("轨道选项").studioTooltip("轨道更多操作")
            .popover(isPresented: $showTrackMenu, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(track.name)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Studio.secondary)
                        .padding(.horizontal, 10)
                        .padding(.bottom, 4)
                    StudioMenuOptionRow(symbol: "square.and.arrow.down", title: "导入音频到此轨…") {
                        showTrackMenu = false
                        model.chooseAudio(for: track.id)
                    }
                    StudioMenuOptionRow(symbol: "pencil", title: "重命名轨道") {
                        showTrackMenu = false
                        DispatchQueue.main.async { renaming = true }
                    }
                    StudioMenuOptionRow(symbol: "metronome", title: "回环延迟校准…") {
                        showTrackMenu = false
                        model.showCalibration(on: track.id)
                    }
                    StudioMenuOptionRow(symbol: "arrow.counterclockwise", title: "重置音量与声像") {
                        showTrackMenu = false
                        model.updateTrack(track.id) {
                            $0.volume = 1
                            $0.pan = 0
                            $0.latencyOffsetMs = 0
                            $0.isMuted = false
                            $0.isSolo = false
                        }
                    }
                    Hairline().padding(.vertical, 4)
                    StudioMenuOptionRow(symbol: "trash", title: "移除轨道", destructive: true) {
                        showTrackMenu = false
                        model.removeTrack(track.id)
                    }
                }
                .padding(14)
                .frame(width: 244)
            }
        }
    }

    private func toggle(_ text: String, _ title: String, _ key: WritableKeyPath<Track, Bool>,
                        _ accent: Studio.Accent) -> some View {
        let active = track[keyPath: key]
        return Button {
            model.updateTrack(track.id, mixer: true) { $0[keyPath: key].toggle() }
        } label: {
            Text(text).fontWeight(.semibold)
                .frame(width: 26, height: 28)
        }
        .buttonStyle(StudioButtonStyle(accent: active ? accent : nil, ink: Studio.secondary))
        .help(title).accessibilityLabel(title)
        .accessibilityValue(active ? "开" : "关").disabled(!model.canEdit)
    }

    private func control(_ label: String, value: String, @ViewBuilder slider: () -> some View) -> some View {
        HStack(spacing: 10) {
            Text(label).foregroundStyle(Studio.secondary)
            slider()
            Text(value).monospacedDigit().frame(width: 76, alignment: .trailing)
        }
        .frame(height: 23).disabled(!model.canEdit)
    }

    private var panLabel: String {
        let amount = Int((abs(track.pan) * 100).rounded())
        return amount == 0 ? "居中" : (track.pan < 0 ? "左 " : "右 ") + "\(amount)%"
    }

    private func mixer(_ key: WritableKeyPath<Track, Float>) -> Binding<Float> {
        Binding(get: { model.track(track.id)?[keyPath: key] ?? track[keyPath: key] },
                set: { value in
                    model.updateTrack(track.id, mixer: true) {
                        $0[keyPath: key] = key == \Track.pan ? (value * 100).rounded() / 100 : value
                    }
                })
    }

    private var latency: Binding<Double> {
        Binding(get: { model.track(track.id)?.latencyOffsetMs ?? 0 },
                set: { model.setLatency($0.rounded(), on: track.id) })
    }
}

private struct StereoMeter: View {
    let model: WorkspaceViewModel
    let id: UUID
    let color: Color

    var body: some View {
        let peak = model.peaks[id] ?? .silence
        Canvas { context, size in
            for (i, db) in [peak.leftDBFS, peak.rightDBFS].enumerated() {
                let fraction = CGFloat(max(0, min(1, (db + 60) / 60)))
                let row = CGRect(x: 0, y: CGFloat(i) * 5, width: size.width, height: 3)
                context.fill(Path(row), with: .color(Studio.edge))
                let level = CGRect(x: 0, y: row.minY, width: row.width * fraction, height: row.height)
                context.fill(Path(level), with: .color(db >= 0 ? Studio.recordSignal : color))
            }
        }
        .accessibilityLabel("左右声道电平")
    }
}
