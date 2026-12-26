import CoreGraphics
import Foundation

/// The stylus stays on the deck. Only the highlights, label and spindle rotate.
/// Concentric grooves are rotationally symmetric, so draw them just once.
struct VinylBackdrop {
    private let bounds: CGRect
    private let center: CGPoint
    private let radius: CGFloat
    private let deck: CGImage
    private let disc: CGImage

    init(bounds: CGRect, cover: CGImage?, title: String) throws {
        self.bounds = bounds
        let portrait = bounds.height > bounds.width
        let center = CGPoint(x: bounds.midX, y: bounds.height * (portrait ? 0.567 : 0.573))
        let radius = floor(min(bounds.width * 0.317, bounds.height * 0.276))
        self.center = center
        self.radius = radius

        let base = try VideoCoverRenderer.bitmap(bounds.size)
        VideoCoverRenderer.drawStudio(in: base, bounds: bounds)
        base.translateBy(x: center.x, y: center.y)
        base.setShadow(offset: CGSize(width: 1, height: -22), blur: 36, color: CGColor(gray: 0, alpha: 0.85))
        base.setFillColor(CGColor(gray: 0.035, alpha: 1))
        base.fillEllipse(in: Self.circle(radius + 3))
        base.setShadow(offset: .zero, blur: 0, color: nil)
        for band in 0...Int(radius / 2) {
            let r = radius - CGFloat(band) * 2.15
            guard r > radius * 0.36 else { break }
            let runout = band % 24
            let brightness = 0.14 + 0.06 * sin(CGFloat(band) * 0.32)
            base.setStrokeColor(CGColor(gray: brightness, alpha: runout < 2 ? 0.20 : 0.78))
            base.setLineWidth(band == 0 ? 2 : 1)
            base.strokeEllipse(in: Self.circle(r))
        }
        base.setStrokeColor(CGColor(gray: 0.7, alpha: 0.46))
        base.strokeEllipse(in: Self.circle(radius + 1))
        base.strokeEllipse(in: Self.circle(radius * 0.346))
        guard let deck = base.makeImage() else { throw VideoCoverError.frame }
        self.deck = deck

        let face = try VideoCoverRenderer.bitmap(CGSize(width: 2 * radius, height: 2 * radius))
        Self.drawReflection(in: face, radius: radius)
        face.translateBy(x: radius, y: radius)
        Self.drawLabel(in: face, radius: radius * 0.322, cover: cover, title: title)
        guard let disc = face.makeImage() else { throw VideoCoverError.frame }
        self.disc = disc
    }

    private static func circle(_ r: CGFloat) -> CGRect {
        CGRect(x: -r, y: -r, width: 2 * r, height: 2 * r)
    }

    /// A pair of opposing, tapered highlights across the grooves. Vary the
    /// reflection tangentially, fading near the rim to avoid a hard wedge.
    private static func drawReflection(in context: CGContext, radius: CGFloat) {
        guard let pixels = context.data?.assumingMemoryBound(to: UInt8.self) else { return }
        for y in 0..<context.height {
            for x in 0..<context.width {
                let u = CGFloat(x) - radius, v = CGFloat(y) - radius
                let r = sqrt(u * u + v * v) / radius
                guard r > 0.33, r < 1 else { continue }
                let d = (0.66 * u - 0.751 * v) / (radius * r)
                let light = 0.17 * exp(-d * d * 9) + 0.20 * exp(-d * d * 128)
                    + 0.085 * exp(-pow((d + 0.29) * 14, 2)) + 0.055 * pow(abs(d), 8)
                let a = light * min(1, (1 - r) * 36) * (u < 0 ? 1 : 0.76)
                let p = pixels + y * context.bytesPerRow + 4 * x
                p[0] = UInt8(249 * a)
                p[1] = UInt8(231 * a)
                p[2] = UInt8(214 * a)
                p[3] = UInt8(255 * a)
            }
        }
    }

    private static func drawLabel(in context: CGContext, radius r: CGFloat, cover: CGImage?, title: String) {
        let label = circle(r)
        context.saveGState()
        context.addEllipse(in: label)
        context.clip()
        context.setFillColor(CGColor(srgbRed: 0.90, green: 0.79, blue: 0.61, alpha: 1))
        context.fill(label)
        if let cover {
            VideoCoverRenderer.aspectFill(cover, in: label, context: context)
        } else {
            let ink = CGColor(srgbRed: 0.17, green: 0.13, blue: 0.10, alpha: 1)
            context.setStrokeColor(ink.copy(alpha: 0.55)!)
            context.setLineWidth(1.3)
            context.strokeEllipse(in: circle(r * 0.94))
            context.strokeEllipse(in: circle(r * 0.89))
            context.move(to: CGPoint(x: -r * 0.48, y: -r * 0.32))
            context.addLine(to: CGPoint(x: r * 0.48, y: -r * 0.32))
            context.strokePath()
            let box = CGRect(x: -r * 0.72, y: r * 0.13, width: r * 1.44, height: r * 0.46)
            CoverTypography.draw(title, in: box, size: r * 0.26, context: context, color: ink)
        }
        context.restoreGState()
        context.setFillColor(CGColor(gray: 0.08, alpha: 1))
        context.fillEllipse(in: circle(r * 0.094))
        context.setFillColor(CGColor(gray: 0.88, alpha: 1))
        context.fillEllipse(in: circle(r * 0.054))
    }

    func draw(in context: CGContext, time: Double) {
        context.draw(deck, in: bounds)
        context.saveGState()
        context.translateBy(x: center.x, y: center.y)
        context.rotate(by: -time * .pi / 9)
        context.interpolationQuality = .medium
        context.draw(disc, in: Self.circle(radius))
        context.restoreGState()
    }

    func drawTonearm(in context: CGContext) {
        context.saveGState()
        defer { context.restoreGState() }
        context.translateBy(x: center.x, y: center.y)
        let unit = radius / 300
        context.scaleBy(x: unit, y: unit)
        context.translateBy(x: 384, y: 192)
        let metal = CGGradient(colorSpace: VideoCoverRenderer.colorSpace, colorComponents: [
            0.19, 0.23, 0.29, 1,  0.71, 0.76, 0.82, 1,  1, 0.99, 0.93, 1,
            0.56, 0.61, 0.67, 1,  0.21, 0.25, 0.29, 1
        ], locations: [0, 0.17, 0.36, 0.67, 1], count: 5)!
        func brushed(_ path: CGPath) {
            let box = path.boundingBox
            context.saveGState()
            context.setShadow(offset: CGSize(width: 3, height: -7), blur: 7, color: CGColor(gray: 0, alpha: 0.78))
            context.setFillColor(CGColor(gray: 0.06, alpha: 1))
            context.addPath(path)
            context.fillPath()
            context.addPath(path)
            context.clip()
            context.drawLinearGradient(metal, start: CGPoint(x: box.minX, y: 0),
                                       end: CGPoint(x: box.maxX, y: 0), options: [])
            context.restoreGState()
        }
        func bar(_ width: CGFloat, from bottom: CGFloat, to top: CGFloat) {
            let box = CGRect(x: -width / 2, y: bottom, width: width, height: top - bottom)
            brushed(CGPath(roundedRect: box, cornerWidth: 3, cornerHeight: 3, transform: nil))
        }
        brushed(CGPath(ellipseIn: Self.circle(44), transform: nil))
        context.setFillColor(CGColor(gray: 0.095, alpha: 1))
        context.fillEllipse(in: Self.circle(37))
        context.rotate(by: -0.34)
        bar(14, from: -243, to: 76)
        bar(40, from: 45, to: 88)
        brushed(CGPath(ellipseIn: Self.circle(28), transform: nil))
        context.setFillColor(CGColor(gray: 0.15, alpha: 1))
        context.fillEllipse(in: Self.circle(13))
        context.translateBy(x: 0, y: -235)
        context.rotate(by: -0.54)
        bar(14, from: -58, to: 5)
        bar(31, from: -98, to: -40)
        context.setFillColor(CGColor(gray: 0.10, alpha: 1))
        context.fill(CGRect(x: -12, y: -94, width: 24, height: 43))
        context.setFillColor(CGColor(srgbRed: 0.96, green: 0.78, blue: 0.51, alpha: 1))
        context.fill(CGRect(x: -10, y: -104, width: 20, height: 11))
    }
}
