#if ENABLE_SYSTEM_AUDIO_CAPTURE
import SwiftUI
import VocalDeskCore

struct CaptureButton: View {
    let model: WorkspaceViewModel

    var body: some View {
        @Bindable var session = model.capture
        ToolButton(session.isRecording ? "waveform.circle.fill" : "waveform.badge.plus",
                   session.isRecording ? "查看并停止伴奏录制" : "录制伴奏",
                   color: session.isRecording ? Studio.record : Studio.ink) {
            model.refreshCaptureTargets()
            session.isPresented = true
        }
        .disabled(!session.isRecording && !model.canEdit)
        .popover(isPresented: $session.isPresented, arrowEdge: .bottom) {
            CapturePopover(model: model)
        }
    }
}

private struct CapturePopover: View {
    let model: WorkspaceViewModel
    private var session: CaptureSession { model.capture }
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var opaque

    var body: some View {
        @Bindable var capture = session
        VStack(alignment: .leading, spacing: Studio.gap) {
            HStack {
                Text("录制伴奏").font(Studio.title)
                Spacer()
                ToolButton("arrow.clockwise", "刷新音源", action: model.refreshCaptureTargets)
                    .disabled(!model.canEdit)
                ToolButton("xmark", "收起") { session.isPresented = false }
            }
            targets.disabled(!model.canEdit)
            Hairline()
            Toggle(isOn: $capture.autoTrimSilence) {
                Text("录完自动去首尾静音并对齐 0:00").frame(maxWidth: .infinity, alignment: .leading)
            }
            .toggleStyle(.switch).controlSize(.small).disabled(!model.canEdit)
            level
            if let notice = session.status.permissionNotice {
                VStack(alignment: .leading, spacing: 6) {
                    Label(notice, systemImage: "exclamationmark.triangle")
                        .fixedSize(horizontal: false, vertical: true)
                    Button { session.selected?.provider.openSettings() } label: {
                        Text("打开系统设置").foregroundStyle(Studio.blue).fontWeight(.medium)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.vertical, 4)
            }
            action
        }
        .lineLimit(nil)
        .font(Studio.body).foregroundStyle(Studio.ink).tint(Studio.blue)
        .padding(22).frame(width: 366)
        .background(Studio.surface.opacity(opaque ? 1 : scheme == .dark ? 0.8 : 0.42), in: Studio.panel)
        .background(.regularMaterial, in: Studio.panel)
        .overlay { Studio.panel.strokeBorder(.white.opacity(scheme == .dark ? 0.16 : 0.7), lineWidth: 1) }
        .presentationBackground(.clear)
    }

    private var targets: some View {
        ScrollViewReader { reader in
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(session.options) { option in
                        let selected = session.selection == option.id
                        Button {
                            session.selection = option.id
                            session.status = CaptureStatus()
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(selected ? Studio.blue : Studio.secondary)
                                    .padding(4)
                                Text(option.target.displayName).fontWeight(selected ? .medium : .regular)
                                Spacer(minLength: 6)
                                Text(option.target.detail).fixedSize()
                                    .foregroundStyle(option.target.isActive ? Studio.backing : Studio.secondary)
                            }
                            .lineLimit(1).frame(height: 34).padding(.trailing, 8)
                        }
                        .buttonStyle(StudioButtonStyle())
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .id(option.id)
                    }
                }
            }
            .frame(height: CGFloat(min(5, session.options.count)) * 34)
            .onAppear { if let id = session.selection { reader.scrollTo(id) } }
        }
    }

    private var level: some View {
        let peak = session.status.peak
        let db = peak > 0 ? 20 * log10(peak) : -Float.infinity
        let fraction = CGFloat(min(1, max(0, (db + 60) / 60)))
        let reading = db.isFinite ? String(format: "%.1f dBFS", db) : "−∞ dBFS"
        return HStack(spacing: 10) {
            Text("峰值")
            GeometryReader { proxy in
                Capsule().fill(Studio.edge).overlay(alignment: .leading) {
                    Capsule().fill(peak >= 1 ? Studio.record : Studio.backing)
                        .frame(width: proxy.size.width * fraction)
                }
            }.frame(height: 6)
            Text(reading).monospacedDigit().frame(width: 80, alignment: .trailing)
        }
        .foregroundStyle(Studio.secondary)
        .accessibilityElement(children: .ignore).accessibilityLabel("峰值").accessibilityValue(reading)
    }

    private var action: some View {
        let active = session.isRecording
        let ready = active || (model.canEdit && session.selected != nil)
        return Button {
            if active { model.finishCapture() } else { model.startCapture() }
        } label: {
            HStack(spacing: 4) {
                if model.busy != nil {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: active ? "stop.fill" : "circle.fill").padding(4)
                }
                Text(model.busy ?? (active ? "停止并导入伴奏轨" : "开始录制")).font(Studio.title)
            }
            .frame(maxWidth: .infinity).frame(height: 42)
            .foregroundStyle(Studio.recordInk)
            .background(active ? Studio.record : Studio.ink, in: Capsule(style: .continuous))
        }
        .buttonStyle(.plain).keyboardShortcut(.defaultAction)
        .disabled(!ready).opacity(ready ? 1 : 0.55)
    }
}
#endif
