import AppKit
import SwiftUI
import VocalDeskCore

enum Appearance: String, CaseIterable, Identifiable {
    case system = "系统", light = "浅色", dark = "深色"
    var id: Self { self }
    var scheme: ColorScheme? {
        switch self { case .system: nil; case .light: .light; case .dark: .dark }
    }
    var symbol: String {
        switch self { case .system: "circle.lefthalf.filled"; case .light: "sun.max"; case .dark: "moon" }
    }
}

private extension Color {
    init(day: Int, night: Int) {
        self.init(nsColor: NSColor(name: nil) { appearance in
            let rgb = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? night : day
            return NSColor(srgbRed: CGFloat((rgb >> 16) & 255) / 255,
                           green: CGFloat((rgb >> 8) & 255) / 255,
                           blue: CGFloat(rgb & 255) / 255, alpha: 1)
        })
    }
}

enum Studio {
    static let canvas = Color(day: 0xFFFFFF, night: 0x141923)
    static let mist = Color(day: 0xF4F5F7, night: 0x1D2535)
    static let surface = Color(day: 0xFFFFFF, night: 0x1D2535)
    static let elevated = Color(day: 0xF4F5F7, night: 0x232E42)
    static let backdrop = LinearGradient(
        colors: [Color(day: 0xF7F8FA, night: 0x101520), Color(day: 0xF0F2F6, night: 0x161E2E)],
        startPoint: .topLeading, endPoint: .bottomTrailing
    )
    static let ink = Color(day: 0x16181D, night: 0xEDF1F7)
    static let secondary = Color(day: 0x525866, night: 0xA8B3C5)
    static let edge = ink.opacity(0.14)
    static let disabledOpacity = 0.42
    static let record = Color(day: 0xD64545, night: 0xCF3E3E)
    static let recordSignal = Color(day: 0xBA3636, night: 0xFF8888)
    static let blue = Color(day: 0x315FBF, night: 0x91B6FA)
    // AppKit keeps segmented-control selection text white in both appearances.
    static let selectedSegment = Color(day: 0x345EAE, night: 0x3C63AB)
    static let backing = Color(day: 0x4A6B6E, night: 0xBACBD7)
    static let vocal = Color(day: 0xB86B35, night: 0xE9B379)
    static let recordInk = Color.white
    static let onAccent = Color.white

    struct Accent {
        let fill: Color
        var ink = Studio.onAccent

        static let primary = Accent(fill: Studio.selectedSegment)
        static let solo = Accent(fill: Color(day: 0x995509, night: 0xA25B0F))
        // The base vermilion gives white only 4.38:1 / 4.76:1. Deepen just the button fill.
        static let record = Accent(fill: Studio.record.mix(with: .black, by: 0.04, in: .device),
                                   ink: Studio.recordInk)
        static let disabled = Accent(fill: Color(day: 0x656E7D, night: 0x566378))
    }

    static let gap: CGFloat = 15
    static let transportHeight: CGFloat = 70
    static let panel = RoundedRectangle(cornerRadius: 28, style: .continuous)
    static let headerWidth: CGFloat = 292
    static let rowHeight: CGFloat = 164
    static let rulerHeight: CGFloat = 56
    static let body = Font.system(size: 13)
    static let title = Font.system(size: 15, weight: .semibold)

    static func wave(_ role: Track.Role) -> Color { role == .backing ? backing : vocal }

    static func timecode(_ frame: Int64, fractional: Bool = true) -> String {
        let millis = max(0, frame) / 48
        let seconds = millis / 1000
        let whole = String(format: "%02lld:%02lld", seconds / 60, seconds % 60)
        return fractional ? whole + String(format: ".%03lld", millis % 1000) : whole
    }
}

struct Hairline: View {
    var vertical = false
    @Environment(\.displayScale) private var scale
    var body: some View {
        Rectangle().fill(Studio.edge)
            .frame(width: vertical ? 1 / scale : nil, height: vertical ? nil : 1 / scale)
    }
}

private struct StudioCard: ViewModifier {
    @Environment(\.displayScale) private var scale
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorScheme) private var colorScheme
    func body(content: Content) -> some View {
        let tintOpacity = opaque ? 1.0 : (colorScheme == .dark ? 0.62 : 0.72)
        content
            .background {
                if opaque {
                    Studio.surface
                } else {
                    ZStack {
                        Studio.surface.opacity(tintOpacity)
                        LinearGradient(
                            colors: [
                                Color.white.opacity(colorScheme == .dark ? 0.06 : 0.38),
                                Color.white.opacity(0.0)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    }
                }
            }
            .clipShape(Studio.panel)
            .overlay { Studio.panel.strokeBorder(Studio.edge, lineWidth: 1 / scale).allowsHitTesting(false) }
    }
}

extension View {
    func studioCard() -> some View { modifier(StudioCard()) }
}

/// A shared hit area keeps controls aligned even when their symbol changes.
struct StudioButtonStyle: ButtonStyle {
    var accent: Studio.Accent? = nil
    var ink: Color = Studio.ink
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduced
    @ViewState private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        let feedback = enabled ? (configuration.isPressed ? 0.11 : hovered ? 0.06 : 0) : 0
        return configuration.label
            .symbolRenderingMode(.monochrome)
            .foregroundStyle(accent?.ink ?? ink)
            .opacity(enabled || accent != nil ? 1 : Studio.disabledOpacity)
            .contentShape(Rectangle())
            .background {
                if let accent {
                    Capsule().fill(enabled ? accent.fill : Studio.Accent.disabled.fill)
                        .overlay { Capsule().fill(.black.opacity(feedback)) }
                } else {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(Studio.ink.opacity(feedback))
                }
            }
            .scaleEffect(configuration.isPressed && !reduced ? 0.985 : 1)
            .onHover { hovered = $0 }
            .animation(reduced ? nil : .easeOut(duration: 0.14), value: configuration.isPressed)
    }
}

struct ToolButton: View {
    let symbol: String
    let title: String
    let color: Color
    let accent: Studio.Accent?
    var action: () -> Void

    init(_ symbol: String, _ title: String, color: Color = Studio.ink,
         accent: Studio.Accent? = nil, action: @escaping () -> Void) {
        self.symbol = symbol
        self.title = title
        self.color = color
        self.accent = accent
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 17, weight: .medium))
                .frame(width: 24, height: 24).padding(7)
        }
        .buttonStyle(StudioButtonStyle(accent: accent, ink: color))
        .accessibilityLabel(title).studioTooltip(title)
    }
}

// MARK: - 0.5s Stationary Hover Tooltip

@MainActor @Observable
final class StudioTooltipController {
    static let shared = StudioTooltipController()
    private(set) var isVisible = false
    @ObservationIgnored private var panel: NSPanel?
    @ObservationIgnored private weak var owner: NSView?

    func show(_ text: String, anchoredTo view: NSView) {
        guard !text.isEmpty, let window = view.window, window.isKeyWindow, window.attachedSheet == nil, window.isVisible else { return }
        owner = view
        let isDark = view.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let content = Text(text)
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(isDark ? Color(red: 0.94, green: 0.96, blue: 0.99) : Color(red: 0.10, green: 0.12, blue: 0.16))
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(isDark ? Color(red: 0.13, green: 0.16, blue: 0.23, opacity: 0.96)
                                 : Color(red: 0.99, green: 0.995, blue: 1.0, opacity: 0.97))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(isDark ? Color.white.opacity(0.16) : Color.black.opacity(0.10), lineWidth: 1)
            )
            .fixedSize()

        let hosting = NSHostingView(rootView: content)
        let size = hosting.fittingSize
        hosting.frame = NSRect(origin: .zero, size: size)

        let screenRect = window.convertToScreen(view.convert(view.bounds, to: nil))
        var originX = screenRect.midX - size.width * 0.5
        var originY = screenRect.minY - size.height - 8
        if let screen = window.screen ?? NSScreen.main {
            let visible = screen.visibleFrame
            originX = min(max(originX, visible.minX + 8), visible.maxX - size.width - 8)
            if originY < visible.minY + 8 {
                originY = screenRect.maxY + 8
            }
        }

        let targetPanel: NSPanel
        if let existing = panel {
            targetPanel = existing
        } else {
            let created = NSPanel(
                contentRect: NSRect(origin: .zero, size: size),
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            created.isOpaque = false
            created.backgroundColor = .clear
            created.hasShadow = true
            created.ignoresMouseEvents = true
            created.level = .floating
            created.collectionBehavior = [.transient, .ignoresCycle]
            panel = created
            targetPanel = created
        }
        targetPanel.contentView = hosting
        targetPanel.setFrame(NSRect(x: originX, y: originY, width: size.width, height: size.height), display: true)
        targetPanel.alphaValue = 0
        targetPanel.orderFront(nil)
        isVisible = true
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.14
            targetPanel.animator().alphaValue = 1
        }
    }

    func hide(for view: NSView) {
        guard owner === view else { return }
        dismiss()
    }

    func dismiss() {
        guard isVisible else { return }
        owner = nil
        panel?.orderOut(nil)
        isVisible = false
    }
}

private final class TooltipTrackingView: NSView {
    var tooltipText = ""
    private var tracking: NSTrackingArea?
    private var hoverTask: Task<Void, Never>?
    private var isInside = false

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        isInside = true
        scheduleShow()
    }

    override func mouseMoved(with event: NSEvent) {
        guard isInside else { return }
        scheduleShow()
    }

    override func mouseExited(with event: NSEvent) {
        isInside = false
        cancelAndHide()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { cancelAndHide() }
    }

    private func scheduleShow() {
        hoverTask?.cancel()
        StudioTooltipController.shared.hide(for: self)
        let delayMs = StudioPreferences.tooltipDelayMs
        guard delayMs > 0 else { return }
        let text = tooltipText
        hoverTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(delayMs))
            guard !Task.isCancelled, let self, self.isInside else { return }
            StudioTooltipController.shared.show(text, anchoredTo: self)
        }
    }

    func cancelAndHide() {
        hoverTask?.cancel()
        hoverTask = nil
        StudioTooltipController.shared.hide(for: self)
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private struct TooltipOverlay: NSViewRepresentable {
    let text: String
    func makeNSView(context: Context) -> TooltipTrackingView {
        let view = TooltipTrackingView()
        view.tooltipText = text
        return view
    }
    func updateNSView(_ nsView: TooltipTrackingView, context: Context) {
        nsView.tooltipText = text
    }
}

extension View {
    func studioTooltip(_ text: String) -> some View {
        overlay { TooltipOverlay(text: text).allowsHitTesting(false) }
    }
}

/// Spacious, unified popover menu row matching the Appearance switcher aesthetic.
struct StudioMenuOptionRow: View {
    let symbol: String
    let title: String
    var subtitle: String? = nil
    var shortcut: String? = nil
    var selected: Bool = false
    var destructive: Bool = false
    var action: () -> Void
    @ViewState private var hovered = false

    var body: some View {
        let fg: Color = selected ? Studio.onAccent : (destructive ? Studio.recordSignal : Studio.ink)
        let subFg: Color = selected ? Studio.onAccent.opacity(0.84) : Studio.secondary
        Button {
            StudioTooltipController.shared.dismiss()
            action()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: symbol)
                    .font(.system(size: 16, weight: .medium))
                    .frame(width: 24, height: 24)
                    .padding(3)
                    .foregroundStyle(fg)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(fg)
                    if let subtitle {
                        Text(subtitle)
                            .font(.system(size: 12))
                            .foregroundStyle(subFg)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 10)
                if let shortcut, !selected {
                    Text(shortcut)
                        .font(.system(size: 12, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(Studio.secondary)
                }
                if selected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(Studio.onAccent)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(
                selected ? Studio.selectedSegment : (hovered ? Studio.ink.opacity(0.08) : Color.clear),
                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
    }
}

// Refer to the property wrapper explicitly. Some Command Line Tools SDKs
// declare a same-name State macro without shipping its compiler plug-in.
typealias ViewState<Value> = SwiftUI.State<Value>
