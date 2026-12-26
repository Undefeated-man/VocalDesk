#if ENABLE_SYSTEM_AUDIO_CAPTURE
import SwiftUI
import VocalDeskCore

struct CaptureButton: View {
    let model: WorkspaceViewModel

    var body: some View {
        @Bindable var session = model.capture
        Button {
            session.isPresented = true
        } label: {
            HStack(spacing: 6) {
                Image(systemName: session.isRecording ? "waveform" : "waveform.badge.plus")
                    .font(.system(size: 17, weight: .medium))
                Text(session.isRecording ? "内录中" : "内录")
                    .font(.system(size: 15, weight: .medium))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .buttonStyle(StudioButtonStyle(accent: session.isRecording ? .record : nil))
        .disabled(!session.isRecording && !model.canEdit)
        .studioTooltip(session.isRecording ? "查看并停止伴奏内录" : "从指定应用或系统扬声器直接录制伴奏")
        .popover(isPresented: $session.isPresented, arrowEdge: .bottom) {
            CapturePopover(model: model)
                .task { await model.refreshCaptureTargets() }
        }
    }
}

private struct CapturePopover: View {
    let model: WorkspaceViewModel
    private var session: CaptureSession { model.capture }
    @ViewState private var query = ""
    @FocusState private var searchFocused: Bool

    private var filteredOptions: [CaptureSession.Option] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return session.options.filter { option in
            let name = option.target.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { return false }
            if trimmed.isEmpty { return true }
            return name.lowercased().contains(trimmed)
                || option.target.detail.lowercased().contains(trimmed)
        }
    }

    var body: some View {
        @Bindable var capture = session
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("录制伴奏").font(Studio.title)
                Spacer()
                if session.refreshing { ProgressView().controlSize(.small) }
                ToolButton("arrow.clockwise", "刷新音源") {
                    Task { await model.refreshCaptureTargets() }
                }
                .disabled(!model.canEdit || session.refreshing)
                ToolButton("xmark", "收起") { session.isPresented = false }
            }
            searchBar.disabled(!model.canEdit)
            targets.disabled(!model.canEdit || session.refreshing)
            Hairline()
            Toggle(isOn: $capture.autoTrimSilence) {
                Text("录完自动去首尾静音并对齐 0:00").frame(maxWidth: .infinity, alignment: .leading)
            }
            .toggleStyle(.switch).controlSize(.small).tint(Studio.Accent.primary.fill).disabled(!model.canEdit)
            level
            if let notice = session.status.permissionNotice {
                VStack(alignment: .leading, spacing: 6) {
                    Label(notice, systemImage: "exclamationmark.triangle")
                        .fixedSize(horizontal: false, vertical: true)
                    Button { session.selected?.provider.openSettings() } label: {
                        Text("打开系统设置").fontWeight(.medium)
                            .padding(.horizontal, 14).frame(height: 30)
                    }
                    .buttonStyle(StudioButtonStyle(accent: .primary))
                    .disabled(session.selected == nil)
                }
                .padding(.vertical, 4)
            }
            action
        }
        .lineLimit(nil)
        .font(Studio.body).foregroundStyle(Studio.ink).tint(Studio.blue)
        .padding(20).frame(width: 376)
        .onChange(of: searchFocused) { _, focused in
            model.setFocus(.search, active: focused)
        }
        .onDisappear { model.setFocus(.search, active: false) }
    }

    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Studio.secondary)
            TextField("搜索正在播放的应用…", text: $query)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .focused($searchFocused)
            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(Studio.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清空搜索")
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 34)
        .background(Studio.ink.opacity(0.07), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(Studio.edge, lineWidth: 1)
        )
    }

    private var targets: some View {
        let items = filteredOptions
        return ScrollViewReader { reader in
            ScrollView {
                if items.isEmpty {
                    Text(session.refreshing ? "正在获取音源…" : "没有匹配的应用")
                        .foregroundStyle(Studio.secondary)
                        .frame(maxWidth: .infinity, minHeight: 72)
                } else {
                    VStack(spacing: 3) {
                        ForEach(items) { option in
                            let selected = session.selection == option.id
                            let isPlaying = option.target.isActive
                            let isSystemAll = option.target.detail.contains("不含")
                            let nameColor: Color = selected
                                ? Studio.onAccent
                                : (isPlaying || isSystemAll ? Studio.ink : Studio.secondary.opacity(0.84))
                            let detailColor: Color = selected
                                ? Studio.onAccent.opacity(0.92)
                                : (isPlaying ? Studio.backing : Studio.secondary.opacity(0.72))
                            Button {
                                session.selection = option.id
                                session.status = CaptureStatus()
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: selected ? "checkmark" : "circle")
                                        .font(.system(size: 13, weight: isPlaying || selected ? .semibold : .regular))
                                        .foregroundStyle(nameColor)
                                        .frame(width: 18)
                                    Text(option.target.displayName)
                                        .fontWeight(isPlaying ? .bold : (selected || isSystemAll ? .medium : .regular))
                                        .foregroundStyle(nameColor)
                                    Spacer(minLength: 8)
                                    Text(option.target.detail)
                                        .font(.system(size: 12, weight: isPlaying ? .semibold : .regular))
                                        .fixedSize()
                                        .foregroundStyle(detailColor)
                                }
                                .lineLimit(1).frame(height: 36).padding(.horizontal, 12)
                            }
                            .buttonStyle(StudioButtonStyle(accent: selected ? .primary : nil))
                            .accessibilityAddTraits(selected ? .isSelected : [])
                            .id(option.id)
                        }
                    }
                }
            }
            .frame(height: CGFloat(max(2, min(6, items.count))) * 39)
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
                    Capsule().fill(peak >= 1 ? Studio.recordSignal : Studio.backing)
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
        let ready = active || (model.canEdit && !session.refreshing && filteredOptions.contains { $0.id == session.selection })
        return Button {
            if active { model.finishCapture() } else { model.startCapture() }
        } label: {
            HStack(spacing: 4) {
                if model.busy != nil {
                    ProgressView().controlSize(.small).tint(Studio.recordInk)
                } else {
                    Image(systemName: active ? "stop.fill" : "circle.fill").padding(4)
                }
                Text(model.busy ?? (active ? "停止并导入伴奏轨" : "开始录制")).font(Studio.title)
            }
            .frame(maxWidth: .infinity).frame(height: 42)
        }
        .buttonStyle(StudioButtonStyle(accent: .record)).keyboardShortcut(.defaultAction)
        .disabled(!ready)
    }
}
#endif
