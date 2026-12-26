import CoreGraphics
import Foundation

/// Broad, softly lit folds are sampled on a smaller canvas. The fine strands
/// follow the very same curves in output pixels, keeping the edges crisp.
struct LuminousFlow {
    private typealias Light = SIMD3<Float>

    private struct Fold {
        let center: Float
        let width: Float
        let intensity: Float
    }

    private let bounds: CGRect
    private let wash: CGContext
    private let profile: [Float]
    private let colors: [Light] = [
        Light(0.99, 0.71, 0.43), Light(0.18, 0.53, 1), Light(0.71, 0.88, 0.98)
    ]

    init(bounds: CGRect) throws {
        self.bounds = bounds
        wash = try VideoCoverRenderer.bitmap(CGSize(width: bounds.width / 4, height: bounds.height / 4))
        // Asymmetric light falloff across each folded edge, with a second,
        // softer reflection on its inside.
        profile = (-512...512).map { sample in
            let x = Float(sample) / 160
            let halo = 0.24 * exp(-x * x * 1.3)
            let reflection = 0.40 * exp(-x * x * (x < 0 ? 65 : 8))
            let rim = 0.26 * exp(-x * x * 740)
            let echo = 0.17 * exp(-pow((x - 0.55) * 6, 2))
            return halo + reflection + rim + echo
        }
    }

    private func folds(_ x: Float, _ t: Float) -> (Fold, Fold, Fold) {
        let a = sin(4.8 * x + t * 0.31)
        let b = cos(5.3 * x - t * 0.26)
        let c = sin(3.7 * x + t * 0.39 + 0.7)
        let gold = Fold(center: 0.10 + 0.65 * x + 0.15 * a + 0.06 * b,
                        width: 0.24 + 0.09 * c, intensity: 0.92 - 0.69 * x)
        let blue = Fold(center: 0.86 - 0.49 * x + 0.16 * b - 0.07 * c,
                        width: -0.33 + 0.13 * a, intensity: 0.55 + 0.43 * x)
        let pearl = Fold(center: 0.65 - 0.47 * x + 0.20 * c + 0.09 * a,
                         width: 0.19 + 0.09 * b, intensity: 0.43 + 0.19 * b)
        return (gold, blue, pearl)
    }

    func draw(in context: CGContext, time: Double) throws {
        let t = Float(time)
        guard let pixels = wash.data?.assumingMemoryBound(to: UInt8.self) else { throw VideoCoverError.frame }
        let width = wash.width, height = wash.height
        let stride = wash.bytesPerRow
        let tint = Light(15, 28, 53)
        let amber = colors[0] * 255, blue = colors[1] * 255, pearl = colors[2] * 255
        for x in 0..<width {
            let u = (Float(x) + 0.5) / Float(width)
            let (a, b, c) = folds(u, t)
            let base = tint + amber * (0.09 * (1 - u)) + blue * (0.10 * u)
            let center = Light(a.center, b.center, c.center)
            let scale = Light(repeating: 160) / Light(a.width, b.width, c.width)
            let goldLight = amber * a.intensity
            let blueLight = blue * b.intensity
            let whiteLight = pearl * c.intensity
            for y in 0..<height {
                let v = (Float(y) + 0.5) / Float(height)
                let d = (Light(repeating: v) - center) * scale
                let gold = profile[max(0, min(1024, Int(d.x) + 512))]
                let sapphire = profile[max(0, min(1024, Int(d.y) + 512))]
                let white = profile[max(0, min(1024, Int(d.z) + 512))]
                let light = base + goldLight * gold + blueLight * sapphire + whiteLight * white
                let p = pixels + y * stride + 4 * x
                p[0] = UInt8(min(255, light.z))
                p[1] = UInt8(min(255, light.y))
                p[2] = UInt8(min(255, light.x))
                p[3] = 255
            }
        }
        guard let image = wash.makeImage() else { throw VideoCoverError.frame }
        context.saveGState()
        context.interpolationQuality = .medium
        context.draw(image, in: bounds)

        let samples = (0...120).map { folds(Float($0) / 120, t) }
        for (index, color) in colors.enumerated() {
            for strand in 0..<14 {
                let offset = Float(strand) / 13
                let path = CGMutablePath()
                for (i, sample) in samples.enumerated() {
                    let fold = index == 0 ? sample.0 : index == 1 ? sample.1 : sample.2
                    let u = Float(i) / 120
                    let ripple = sin(7 * u + 2 * offset + t * 0.39) * 0.12
                    let y = fold.center + fold.width * (offset * (0.52 + ripple) - 0.018)
                    let point = CGPoint(x: bounds.width * CGFloat(u), y: bounds.height * CGFloat(1 - y))
                    if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
                }
                context.setStrokeColor(CGColor(srgbRed: CGFloat(color.x), green: CGFloat(color.y),
                    blue: CGFloat(color.z), alpha: strand == 0 ? 0.4 : 0.105))
                context.setLineWidth(strand == 0 ? 1.5 : 0.75)
                context.addPath(path)
                context.strokePath()
            }
        }
        context.restoreGState()
    }
}
