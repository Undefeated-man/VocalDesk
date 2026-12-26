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
    static let backdrop = Color(day: 0xF4F5F7, night: 0x141923)
    static let ink = Color(day: 0x16181D, night: 0xDCE0E6)
    static let secondary = Color(day: 0x525866, night: 0x9AA4B5)
    static let edge = Color(day: 0x16181D, night: 0xDCE0E6).opacity(0.14)
    static let record = Color(day: 0xD64545, night: 0xE05A5A)
    static let blue = Color(day: 0x3B6FD8, night: 0x91B6FA)
    // AppKit keeps segmented-control selection text white in both appearances.
    static let selectedSegment = Color(day: 0x345EAE, night: 0x3C63AB)
    static let backing = Color(day: 0x4A6B6E, night: 0xBACBD7)
    static let vocal = Color(day: 0xB86B35, night: 0xE9B379)
    static let recordInk = Color(day: 0xFFFFFF, night: 0x141923)
    static let gap: CGFloat = 15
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
    func body(content: Content) -> some View {
        content.background(Studio.surface)
            .clipShape(Studio.panel)
            .overlay { Studio.panel.strokeBorder(Studio.edge, lineWidth: 1 / scale).allowsHitTesting(false) }
    }
}

extension View {
    func studioCard() -> some View { modifier(StudioCard()) }
}

/// A shared hit area keeps controls aligned even when their symbol changes.
struct StudioButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduced
    @ViewState private var hovered = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(Rectangle())
            .background(Studio.ink.opacity(configuration.isPressed ? 0.11 : hovered ? 0.06 : 0))
            .scaleEffect(configuration.isPressed && !reduced ? 0.985 : 1)
            .onHover { hovered = $0 }
            .animation(reduced ? nil : .easeOut(duration: 0.14), value: configuration.isPressed)
    }
}

struct ToolButton: View {
    let symbol: String
    let title: String
    var color: Color = Studio.ink
    var action: () -> Void
    @Environment(\.isEnabled) private var enabled

    init(_ symbol: String, _ title: String, color: Color = Studio.ink, action: @escaping () -> Void) {
        self.symbol = symbol
        self.title = title
        self.color = color
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 15, weight: .medium))
                .frame(width: 20, height: 20).padding(5)
                .foregroundStyle(color.opacity(enabled ? 1 : 0.35))
        }
        .buttonStyle(StudioButtonStyle())
        .accessibilityLabel(title).help(title)
    }
}

// Refer to the property wrapper explicitly. Some Command Line Tools SDKs
// declare a same-name State macro without shipping its compiler plug-in.
typealias ViewState<Value> = SwiftUI.State<Value>
