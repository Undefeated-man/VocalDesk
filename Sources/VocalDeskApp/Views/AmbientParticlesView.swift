import SwiftUI

/// Keep the animation clock local to the backdrop, independent of the audio transport.
struct AmbientParticlesView: View {
    var obscured = false
    @Environment(\.accessibilityReduceMotion) private var reducedMotion
    @Environment(\.appearsActive) private var appearsActive
    @Environment(\.scenePhase) private var scenePhase

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let isWindowActive = appearsActive && scenePhase == .active && !obscured
        let reduced = reducedMotion
        let isDark = colorScheme == .dark
        ZStack {
            Studio.backdrop
            TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: reduced || !isWindowActive)) { tick in
                Canvas(renderer: ParticleField.draw)
                    .environment(\.particleTime, reduced ? 0 : tick.date.timeIntervalSinceReferenceDate)
            }
            // Theme-matched frosted glass veil above the particle layer so the
            // luminous ripples stay soft and never compete with foreground controls.
            Rectangle()
                .fill(.ultraThinMaterial)
                .opacity(isDark ? 0.62 : 0.72)
            Studio.backdrop
                .opacity(isDark ? 0.42 : 0.48)
        }
        .clipped()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// Pass a scalar through the canvas environment so its renderer never needs a new
// escaping closure capturing the time on each tick.
private enum ParticleTime: EnvironmentKey {
    static let defaultValue: TimeInterval = 0
}

private extension EnvironmentValues {
    var particleTime: TimeInterval {
        get { self[ParticleTime.self] }
        set { self[ParticleTime.self] = newValue }
    }
}

private enum ParticleField {
    private struct Particle {
        let origin: CGPoint
        let inset: CGPoint
        let drift: CGSize
        let phase: Double
        let speed: Double
        let radius: Double
        let color: Int
        let depth: Depth
    }

    private enum Depth { case dust, grain, glint }

    // The same seed and normalized coordinates keep both appearances and resizes in sync.
    private static let particles: [Particle] = {
        var seed: UInt64 = 0x564F43414C
        func unit() -> Double {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Double(seed >> 11) * 0x1p-53
        }

        return (0..<110).map { index in
            let depth: Depth = index < 60 ? .dust : index < 100 ? .grain : .glint
            let radius = (depth == .dust ? 3.4 : depth == .grain ? 5.6 : 8.4) * (0.85 + unit() * 0.3)
            var origin = CGPoint(x: unit(), y: unit())
            var inset = CGPoint.zero
            var drift = CGSize(width: radius * 3.5, height: radius * 1.8)

            // Let some grains follow the exposed margins, even with the FX drawer closed.
            let margin = Studio.gap * (0.2 + 0.6 * unit())
            switch index % 10 {
            case 0, 1:
                origin.y = 0
                inset.y = Studio.gap + Studio.transportHeight + margin
                drift.height *= 0.55
            case 2:
                origin.y = unit() < 0.5 ? 0 : 1
                inset.y = origin.y == 0 ? margin : -margin
                drift.height *= 0.5
            case 3:
                origin.x = unit() < 0.5 ? 0 : 1
                inset.x = origin.x == 0 ? margin : -margin
                drift = CGSize(width: drift.height * 0.5, height: drift.width)
            default: break
            }
            return Particle(origin: origin, inset: inset, drift: drift, phase: unit() * 2 * .pi,
                            speed: 0.04 + unit() * 0.065, radius: radius, color: Int(unit() * 3), depth: depth)
        }
    }()

    // Cache the unit path and both palettes. Only scalar math and canvas transforms change per frame.
    private static let disc = Path(ellipseIn: CGRect(x: -1, y: -1, width: 2, height: 2))
    private static let night = [0xE8C89B, 0xD8E3F2, 0x8AB4F8].map(glow)
    private static let day = [0xB28751, 0x8999AC, 0x6480A5].map(glow)

    private static func glow(_ rgb: Int) -> GraphicsContext.Shading {
        let color = Color(.sRGB, red: Double(rgb >> 16) / 255, green: Double((rgb >> 8) & 255) / 255,
                          blue: Double(rgb & 255) / 255)
        let gradient = Gradient(stops: [
            .init(color: color, location: 0),
            .init(color: color.opacity(0.9), location: 0.09),
            .init(color: color.opacity(0.22), location: 0.24),
            .init(color: color.opacity(0.06), location: 0.55),
            .init(color: color.opacity(0), location: 1)
        ])
        return .radialGradient(gradient, center: .zero, startRadius: 0, endRadius: 1)
    }

    static func draw(in context: inout GraphicsContext, size: CGSize) {
        let seconds = context.environment.particleTime
        let dark = context.environment.colorScheme == .dark
        let palette = dark ? night : day
        let base = context.transform
        let centerX = size.width * 0.48
        let centerY = size.height * 0.52
        let normScale = max(1.0, hypot(size.width, size.height) * 0.5)
        for p in particles {
            let baseX = p.origin.x * size.width + p.inset.x
            let baseY = p.origin.y * size.height + p.inset.y
            let dx = baseX - centerX
            let dy = baseY - centerY
            let dist = hypot(dx, dy)
            let radial = dist / normScale
            let nx = dist > 0.001 ? dx / dist : 0
            let ny = dist > 0.001 ? dy / dist : 0

            // Slow concentric ripple + gentle cross-swell, never converging into a shape.
            let ripple = sin(radial * 9.0 - seconds * 0.68 + p.phase * 0.15)
            let swell = sin((p.origin.x * 4.2 + p.origin.y * 3.1) - seconds * 0.34 + p.phase * 0.25)
            let wave = 0.5 + 0.5 * (0.68 * ripple + 0.32 * swell)
            let radialShift = ripple * (p.radius * 1.15)
            let driftAngle = seconds * p.speed + p.phase
            let x = baseX + nx * radialShift + p.drift.width * 0.38 * sin(driftAngle)
            let y = baseY + ny * radialShift + p.drift.height * 0.45 * cos(driftAngle * 0.85) + swell * 4.5

            switch p.depth {
            case .dust: context.opacity = dark ? 0.22 + 0.16 * wave : 0.14 + 0.08 * wave
            case .grain: context.opacity = dark ? 0.34 + 0.24 * wave : 0.18 + 0.11 * wave
            case .glint:
                let crest = wave * wave * wave
                context.opacity = dark ? 0.34 + 0.44 * crest : 0.20 + 0.15 * crest
            }
            let scale = p.radius * (0.92 + 0.22 * wave)
            context.transform = base.translatedBy(x: x, y: y).scaledBy(x: scale, y: scale)
            context.fill(disc, with: palette[p.color])
        }
    }
}
