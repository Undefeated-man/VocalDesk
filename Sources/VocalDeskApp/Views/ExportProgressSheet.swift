import SwiftUI

struct ExportProgressSheet: View {
    let model: WorkspaceViewModel
    let progress: WorkspaceViewModel.ExportProgressState
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.colorScheme) private var colorScheme

    private var done: Bool { progress.isCompleted }
    private var transition: Animation? { reduced ? nil : .easeOut(duration: 0.2) }

    var body: some View {
        VStack(spacing: 20) {
            header
            HStack(spacing: 16) {
                status.frame(maxWidth: .infinity, alignment: .leading)
                focus.fixedSize()
            }
            .frame(height: 48)
            .animation(transition, value: done)
            track
        }
        .padding(28)
        .frame(width: 540)
        .font(Studio.body)
        .foregroundStyle(Studio.ink)
        .background(Studio.surface, in: Studio.panel)
        .overlay { Studio.panel.strokeBorder(Studio.edge, lineWidth: 0.5).allowsHitTesting(false) }
    }

    private var header: some View {
        HStack(spacing: 12) {
            ZStack {
                Image(systemName: progress.isDirectory ? "folder" : "waveform")
                    .opacity(done ? 0 : 1).scaleEffect(done && !reduced ? 0.8 : 1)
                Image(systemName: "checkmark")
                    .opacity(done ? 1 : 0).scaleEffect(done || reduced ? 1 : 0.8)
            }
            .font(.system(size: 20, weight: .semibold))
            .foregroundStyle(Studio.blue)
            .frame(width: 40, height: 40)
            .background(Studio.blue.opacity(0.12), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
            .accessibilityHidden(true)

            HStack(spacing: 0) {
                Text(verbatim: progress.fileStem).fontWeight(.semibold).truncationMode(.middle)
                Text(verbatim: progress.fileExtension).foregroundStyle(Studio.secondary).fixedSize()
            }
            .font(.system(size: 20))
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            .accessibilityLabel(progress.fileName)
            .studioTooltip(progress.fileName)

            ZStack {
                if done {
                    Button(action: model.dismissExportProgress) {
                        Image(systemName: "xmark").font(.system(size: 15, weight: .medium))
                            .frame(width: 32, height: 32)
                    }
                    .buttonStyle(StudioButtonStyle(ink: Studio.secondary))
                    .keyboardShortcut(.cancelAction)
                    .accessibilityLabel("关闭")
                    .studioTooltip("关闭（Esc）")
                }
            }
            .frame(width: 32, height: 32)
        }
        .animation(transition, value: done)
    }

    private var status: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(verbatim: progress.detail).font(Studio.title).foregroundStyle(Studio.ink)
                .lineLimit(1).truncationMode(.middle)
                .studioTooltip(progress.detail)
            if let finished = progress.finishedAt {
                HStack(spacing: 6) {
                    Text("用时")
                    reading(finished.timeIntervalSince(progress.startedAt))
                    if case .completed(_, _, let bytes?) = progress.phase {
                        Text("·")
                        Text(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
                            .foregroundStyle(Studio.ink)
                    }
                }
            } else {
                TimelineView(.periodic(from: progress.startedAt, by: 1)) { clock in
                    let elapsed = max(0, clock.date.timeIntervalSince(progress.startedAt))
                    HStack(spacing: 6) {
                        Text("已用")
                        reading(elapsed)
                        if elapsed >= 1, progress.fraction > 0, progress.fraction < 1 {
                            Text("预计剩余").padding(.leading, 8)
                            reading(ceil(elapsed * (1 - progress.fraction) / progress.fraction))
                        }
                    }
                }
            }
        }
        .lineLimit(1)
        .monospacedDigit()
        .foregroundStyle(Studio.secondary)
        .id(done)
        .transition(.opacity)
    }

    private func reading(_ interval: TimeInterval) -> some View {
        let seconds = Int(max(0, interval))
        return Text(verbatim: String(format: "%02d:%02d", seconds / 60, seconds % 60))
            .fontWeight(.medium).foregroundStyle(Studio.ink)
    }

    // Keep both states on one trailing anchor, independently of the stage text's length.
    private var focus: some View {
        ZStack(alignment: .trailing) {
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(verbatim: "\(progress.percent)").font(.system(size: 42, weight: .medium)).monospacedDigit()
                Text("%").font(.system(size: 20, weight: .medium)).foregroundStyle(Studio.secondary)
            }
            .opacity(done ? 0 : 1)
            .offset(y: done && !reduced ? -4 : 0)
            .accessibilityHidden(true)

            if done {
                HStack(spacing: 8) {
                    Button(action: model.revealExportedOutput) {
                        Text("在访达中显示").fontWeight(.medium).padding(.horizontal, 16).frame(height: 38)
                    }
                    .buttonStyle(StudioButtonStyle())
                    .clipShape(Capsule())
                    .overlay { Capsule().strokeBorder(Studio.edge).allowsHitTesting(false) }
                    Button(action: model.openExportedOutput) {
                        Text(progress.isDirectory ? "打开文件夹" : "打开")
                            .fontWeight(.semibold).frame(width: 104, height: 38)
                    }
                    .buttonStyle(StudioButtonStyle(accent: .primary))
                    .keyboardShortcut(.defaultAction)
                }
                .transition(.opacity)
            }
        }
    }

    private var track: some View {
        GeometryReader { bounds in
            let clamped = min(1.0, max(0.0, progress.fraction))
            let width = max(clamped > 0 ? 8 : 0, bounds.size.width * clamped)
            let runningBeam = LinearGradient(
                stops: [
                    .init(color: Color(red: 0.17, green: 0.35, blue: 0.86), location: 0.0),
                    .init(color: Color(red: 0.25, green: 0.50, blue: 0.98), location: 0.58),
                    .init(color: Color(red: 0.62, green: 0.80, blue: 1.00), location: 0.84),
                    .init(color: Color(red: 0.91, green: 0.96, blue: 1.00), location: 0.95),
                    .init(color: .white, location: 1.0)
                ],
                startPoint: .leading,
                endPoint: .trailing
            )
            let settledBeam = LinearGradient(
                colors: [
                    Color(red: 0.17, green: 0.35, blue: 0.86),
                    Studio.selectedSegment
                ],
                startPoint: .leading,
                endPoint: .trailing
            )

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Studio.ink.opacity(0.10))

                if !done && width > 0 {
                    ExportBeamBloom(isDark: colorScheme == .dark, reduced: reduced)
                        .position(x: max(12, width - 6), y: 4)
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }

                ZStack {
                    settledBeam
                    runningBeam
                        .opacity(done ? 0 : 1)
                }
                .frame(width: width, height: 8)
                .clipShape(Capsule())
                .shadow(
                    color: done
                        ? .clear
                        : Color(red: 0.32, green: 0.60, blue: 1.0).opacity(colorScheme == .dark ? 0.45 : 0.24),
                    radius: 8,
                    x: 0,
                    y: 0
                )
            }
            .animation(reduced ? nil : .easeOut(duration: 0.18), value: clamped)
            .animation(transition, value: done)
        }
        .frame(height: 8)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(done ? "导出完成" : progress.title)
        .accessibilityValue("\(progress.percent)%")
    }
}

private struct ExportBeamBloom: View {
    let isDark: Bool
    let reduced: Bool

    var body: some View {
        let halo = ZStack {
            Ellipse()
                .fill(
                    RadialGradient(
                        colors: [
                            Color(red: 0.30, green: 0.58, blue: 1.0).opacity(isDark ? 0.50 : 0.26),
                            Color(red: 0.24, green: 0.48, blue: 0.98).opacity(isDark ? 0.16 : 0.08),
                            .clear
                        ],
                        center: .center,
                        startRadius: 2,
                        endRadius: 48
                    )
                )
                .frame(width: 96, height: 38)
                .blur(radius: 10)

            Ellipse()
                .fill(
                    RadialGradient(
                        colors: [
                            Color.white.opacity(isDark ? 0.78 : 0.48),
                            Color(red: 0.55, green: 0.78, blue: 1.0).opacity(isDark ? 0.32 : 0.18),
                            .clear
                        ],
                        center: .center,
                        startRadius: 0,
                        endRadius: 20
                    )
                )
                .frame(width: 38, height: 15)
                .blur(radius: 4.5)
        }

        if reduced {
            halo
        } else {
            halo.phaseAnimator([false, true]) { content, lit in
                content.opacity(lit ? 1.0 : 0.82)
            } animation: { _ in
                .easeInOut(duration: 1.7)
            }
        }
    }
}
