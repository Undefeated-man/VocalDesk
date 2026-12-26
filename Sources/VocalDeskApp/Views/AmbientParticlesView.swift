import SwiftUI

/// Coherent 4,624-grain (68 × 68 isotropic stratified surface) 3D particle sheet.
/// Equal spacing along both surface axes with sub-cell jitter eliminates any
/// visible "lines" or grid rows, reading as a continuous velvety 3D sand/silk
/// surface that morphs between a sculpted spiral blossom sphere and a full-screen
/// undulating 3D wave sheet.
struct AmbientParticlesView: View {
    var obscured = false
    @Environment(\.accessibilityReduceMotion) private var reducedMotion
    @Environment(\.appearsActive) private var appearsActive
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(StudioPreferences.ambientParticlesKey) private var particlesEnabled = true

    @ViewState private var trackingMenu = false

    var body: some View {
        let isWindowActive = appearsActive && scenePhase == .active && !obscured
            && !trackingMenu
        let reduced = reducedMotion
        let isDark = colorScheme == .dark
        ZStack {
            LinearGradient(
                colors: isDark
                    ? [Color(red: 0.04, green: 0.055, blue: 0.088),
                       Color(red: 0.072, green: 0.10, blue: 0.152),
                       Color(red: 0.036, green: 0.05, blue: 0.082)]
                    : [Color(red: 0.935, green: 0.952, blue: 0.975),
                       Color(red: 0.965, green: 0.972, blue: 0.985),
                       Color(red: 0.92, green: 0.938, blue: 0.965)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            if particlesEnabled {
                TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: reduced || !isWindowActive)) { tick in
                    let time = reduced ? 0 : tick.date.timeIntervalSinceReferenceDate
                    Canvas(rendersAsynchronously: true) { context, size in
                        SurfaceChoreographyField.draw(in: &context, size: size, time: time, dark: isDark)
                    }
                }
                .blur(radius: 0.65)
            }

            Studio.backdrop
                .opacity(isDark ? 0.18 : 0.24)
        }
        .clipped()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onReceive(NotificationCenter.default.publisher(for: NSMenu.didBeginTrackingNotification)) { _ in
            StudioTooltipController.shared.dismiss()
            trackingMenu = true
        }
        .onReceive(NotificationCenter.default.publisher(for: NSMenu.didEndTrackingNotification)) { _ in
            trackingMenu = false
        }
    }
}

enum SurfaceChoreographyField {
    private struct Grain {
        let u: Double           // 0...1 isotropic surface coord
        let v: Double           // 0...1 isotropic surface coord

        // State A: Sculpted 3D Spiral Blossom Sphere (velvety surface)
        let bx: Double
        let by: Double
        let bz: Double
        let blossomHighlight: Double

        // State B: Full-screen continuous 3D sand/silk wave surface
        let wx: Double
        let wy: Double
        let wz: Double
        let ripple: Double

        let morphDelay: Double
        let driftPhase: Double
        let driftSpeed: Double
        let driftX: Double
        let driftY: Double
        let driftZ: Double
        let radius: Double
        let tone: Int
    }

    private static let grains: [Grain] = {
        var seed: UInt64 = 0x564F43414C535552
        func unit() -> Double {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Double(seed >> 11) * 0x1p-53
        }

        let gridN = 68
        let invN = 1.0 / Double(gridN)
        var list: [Grain] = []
        list.reserveCapacity(gridN * gridN)

        for row in 0..<gridN {
            for col in 0..<gridN {
                // Stratified sub-cell jitter (±0.48 cell) breaks all rows/columns completely
                let u = min(0.999, max(0.001, (Double(col) + 0.04 + unit() * 0.92) * invN))
                let v = min(0.999, max(0.001, (Double(row) + 0.04 + unit() * 0.92) * invN))
                // Fine volumetric thickness so the surface has lush sand depth
                let thickness = (unit() - 0.5) * 0.055

                // --- State A: Continuous 3D Spiral Blossom Sphere Surface ---
                // Area-preserving spherical mapping (cosPhi uniform in [-1, 1]) prevents polar pinching
                let cosPhi = 1.0 - 2.0 * v
                let sinPhi = sqrt(max(0.0, 1.0 - cosPhi * cosPhi))
                let phi = acos(max(-1.0, min(1.0, cosPhi)))
                let baseTheta = u * 2.0 * .pi
                // Sculpted 5-petal spiral fold across the continuous sphere surface
                let spiralAngle = baseTheta + phi * 2.15
                let petalWave = sin(5.0 * spiralAngle) * sinPhi
                let secondaryFold = cos(3.0 * baseTheta - phi * 3.0) * sinPhi
                let rBlossom = (1.16 + 0.24 * petalWave + 0.10 * secondaryFold) + thickness
                let bx = rBlossom * sinPhi * cos(baseTheta)
                let by = rBlossom * cosPhi
                let bz = rBlossom * sinPhi * sin(baseTheta)
                let blossomHighlight = 0.5 + 0.35 * petalWave + 0.15 * secondaryFold

                // --- State B: Continuous Full-Screen 3D Sand/Silk Wave Sheet ---
                let wx = (u - 0.5) * 3.35
                let wz = (v - 0.5) * 2.45
                let wy = thickness * 1.4

                // Smooth radial-wave morph delay from center outward so the sheet unfurls as one continuous fabric
                let distFromCenter = hypot(u - 0.5, v - 0.5) * 1.414
                let morphDelay = min(1.0, max(0.0, distFromCenter))

                let driftPhase = unit() * 2.0 * .pi
                let driftSpeed = 0.42 + unit() * 0.72
                let driftAngleA = unit() * 2.0 * .pi
                let driftAngleB = unit() * 2.0 * .pi
                let driftAmp = 0.024 + unit() * 0.022
                let driftX = cos(driftAngleA) * driftAmp
                let driftY = sin(driftAngleB) * driftAmp
                let driftZ = sin(driftAngleA) * driftAmp

                // Match projected ink area after switching from 95² circles to 68² squares.
                let radius = (0.90 + pow(unit(), 1.9) * 1.15) * 1.238
                // Smooth color zones across the surface (titanium sapphire -> icy pearl -> warm champagne)
                let colorField = 0.5 + 0.5 * sin(u * 4.5 + v * 3.2) + (unit() - 0.5) * 0.35
                let tone = colorField < 0.48 ? 0 : (colorField < 0.78 ? 1 : 2)

                list.append(Grain(
                    u: u, v: v,
                    bx: bx, by: by, bz: bz, blossomHighlight: blossomHighlight,
                    wx: wx, wy: wy, wz: wz, ripple: hypot(wx * 0.82, wz * 1.05) * 3.4,
                    morphDelay: morphDelay,
                    driftPhase: driftPhase, driftSpeed: driftSpeed,
                    driftX: driftX, driftY: driftY, driftZ: driftZ,
                    radius: radius, tone: tone
                ))
            }
        }
        return list
    }()

    // Dark: titanium sapphire, icy pearl, warm champagne sand
    private static let darkColors: [Color] = [
        Color(red: 0.43, green: 0.68, blue: 0.96),
        Color(red: 0.87, green: 0.92, blue: 0.99),
        Color(red: 0.93, green: 0.80, blue: 0.60)
    ]

    // Light: cool sapphire-slate, pearl-steel, warm bronze-champagne
    private static let lightColors: [Color] = [
        Color(red: 0.24, green: 0.46, blue: 0.76),
        Color(red: 0.42, green: 0.53, blue: 0.68),
        Color(red: 0.70, green: 0.52, blue: 0.30)
    ]

    @inline(__always)
    private static func smootherstep(_ x: Double) -> Double {
        let c = max(0.0, min(1.0, x))
        return c * c * c * (c * (c * 6.0 - 15.0) + 10.0)
    }

    static func draw(in context: inout GraphicsContext, size: CGSize, time t: Double, dark: Bool) {
        let palette = dark ? darkColors : lightColors
        let w = size.width
        let h = size.height
        let cx = w * 0.5
        let cy = h * 0.5

        // Serene 34-second slow-motion cycle:
        // Hold blossom sphere -> unfurl smoothly as one continuous fabric -> hold wave sheet -> gather back
        let cycle = (t * 0.0294).truncatingRemainder(dividingBy: 1.0)
        let globalMorph: Double
        if cycle < 0.26 {
            globalMorph = 0.0
        } else if cycle < 0.50 {
            globalMorph = smootherstep((cycle - 0.26) / 0.24)
        } else if cycle < 0.76 {
            globalMorph = 1.0
        } else {
            globalMorph = 1.0 - smootherstep((cycle - 0.76) / 0.24)
        }

        // Volumetric soft underglow following the surface center
        let auraR = max(w, h) * (0.38 + 0.12 * globalMorph)
        let auraCenter = CGPoint(x: cx + w * 0.05 * sin(t * 0.07), y: cy + h * 0.04 * cos(t * 0.06))
        let auraA = dark ? Color(red: 0.22, green: 0.44, blue: 0.78) : Color(red: 0.34, green: 0.55, blue: 0.84)
        let auraB = dark ? Color(red: 0.80, green: 0.66, blue: 0.46) : Color(red: 0.78, green: 0.60, blue: 0.38)
        context.opacity = dark ? 0.18 : 0.11
        context.fill(
            Path(ellipseIn: CGRect(x: auraCenter.x - auraR, y: auraCenter.y - auraR, width: auraR * 2, height: auraR * 2)),
            with: .radialGradient(Gradient(colors: [auraA, auraB.opacity(0.32), .clear]),
                                  center: auraCenter, startRadius: 0, endRadius: auraR)
        )

        let paths = paths(size: size, time: t, morph: globalMorph)
        let bucketAlphas: [Double] = dark ? [0.34, 0.68, 0.96] : [0.24, 0.50, 0.78]
        for tone in 0..<3 {
            let color = palette[tone]
            for bucket in 0..<3 {
                context.opacity = bucketAlphas[bucket]
                context.fill(paths[tone * 3 + bucket], with: .color(color))
            }
        }
    }

    static func paths(size: CGSize, time t: Double, morph globalMorph: Double) -> [Path] {
        let w = size.width
        let h = size.height
        let cx = w * 0.5
        let cy = h * 0.5
        let focal = max(w, h) * 0.68
        // Calm, dignified 3D longitudinal (pitch) + lateral (yaw) + subtle roll rotation
        let yaw = t * 0.078 + 0.18 * sin(t * 0.039)
        let pitch = 0.28 * sin(t * 0.061) + 0.12 * cos(t * 0.037) + 0.26 * globalMorph
        let roll = 0.07 * sin(t * 0.047)

        let cosY = cos(yaw), sinY = sin(yaw)
        let cosP = cos(pitch), sinP = sin(pitch)
        let cosR = cos(roll), sinR = sin(roll)

        var paths = Array(repeating: Path(), count: 9)

        let tWave1 = t * 0.26
        let tWave2 = t * 0.17
        let tRipple = t * 0.31
        let tTwist = t * 0.12

        for g in grains {
            let m: Double
            if globalMorph <= 0.0005 {
                m = 0.0
            } else if globalMorph >= 0.9995 {
                m = 1.0
            } else {
                m = smootherstep((globalMorph * 1.26) - g.morphDelay * 0.26)
            }

            // State A: Calmly breathing, gently twisting 3D spiral blossom surface
            let twist = 0.20 * sin(tTwist + g.v * 3.14159)
            let cT = cos(twist), sT = sin(twist)
            let breath = 1.0 + 0.04 * sin(t * 0.22 + g.u * 6.283)
            let ax = (g.bx * cT - g.bz * sT) * breath
            let ay = g.by * breath
            let az = (g.bx * sT + g.bz * cT) * breath

            // State B: Continuous undulating 3D silk/sand cloth surface with directional fold shading
            let arg1 = g.wx * 1.75 + g.wz * 1.38 - tWave1
            let arg2 = g.wx * 2.83 - g.wz * 2.29 + tWave2
            let arg3 = g.ripple - tRipple
            let w1 = sin(arg1)
            let w2 = cos(arg2)
            let w3 = sin(arg3)
            let bx2 = g.wx + 0.09 * w2
            let by2 = g.wy + 0.34 * w1 + 0.16 * w2 + 0.16 * w3
            let bz2 = g.wz + 0.09 * w1

            // Approximate surface slope (dh/dx) so tilted wave faces catch directional studio light like silk!
            let slope = 0.60 * cos(arg1) - 0.45 * sin(arg2) + 0.35 * cos(arg3)

            // Individual organic floating micro-drift so grains feel alive without breaking the surface
            let dPhase = t * g.driftSpeed + g.driftPhase
            let dSin = sin(dPhase)
            let dCos = cos(dPhase * 0.83 + g.driftPhase * 0.5)
            let x = ax + (bx2 - ax) * m + g.driftX * dSin
            let y = ay + (by2 - ay) * m + g.driftY * dCos
            let z = az + (bz2 - az) * m + g.driftZ * (0.6 * dSin + 0.4 * dCos)

            // 3D Yaw (lateral) -> Pitch (longitudinal) -> Roll
            let x1 = x * cosY + z * sinY
            let z1 = -x * sinY + z * cosY
            let y2 = y * cosP - z1 * sinP
            let z2 = y * sinP + z1 * cosP
            let x3 = x1 * cosR - y2 * sinR
            let y3 = x1 * sinR + y2 * cosR

            let camZ = z2 + (1.82 + 0.18 * m)
            if camZ <= 0.35 { continue }

            let invZ = 1.0 / camZ
            let px = cx + x3 * focal * invZ
            let py = cy - y3 * focal * invZ
            if px < -6 || px > w + 6 || py < -6 || py > h + 6 { continue }

            // Surface-slope lighting + 3D depth creates lush velvety ridges & dark troughs
            let depthLight = max(0.28, min(1.0, (2.75 + 0.35 * m - camZ) * 0.55))
            let waveShade = max(0.18, min(1.0, 0.54 + 0.34 * slope + 0.22 * w1))
            let surfaceLight = g.blossomHighlight * (1.0 - m) + waveShade * m
            let energy = 0.46 * depthLight + 0.54 * surfaceLight
            let bucket = energy < 0.42 ? 0 : (energy < 0.68 ? 1 : 2)

            let r = g.radius * (0.58 + 1.05 * invZ) * (1.0 + 0.22 * m)
            let index = g.tone * 3 + bucket
            if r <= 1.5 {
                paths[index].addRect(CGRect(x: px - r, y: py - r, width: r * 2, height: r * 2))
            } else {
                // Perspective magnifies nearby grains beyond the blur footprint.
                // Three overlapping rectangles in one nonzero fill soften their
                // corners without curves, seams or additional draw calls.
                let outer = min(4, r * 1.08)
                let inner = outer * 0.42
                let middle = outer * 0.79
                paths[index].addRect(CGRect(x: px - outer, y: py - inner, width: outer * 2, height: inner * 2))
                paths[index].addRect(CGRect(x: px - inner, y: py - outer, width: inner * 2, height: outer * 2))
                paths[index].addRect(CGRect(x: px - middle, y: py - middle, width: middle * 2, height: middle * 2))
            }
        }

        return paths
    }
}
