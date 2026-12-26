import CoreGraphics
import CoreText
import Foundation

extension SubtitleFontStyle {
    private var candidates: [String] {
        switch self {
        case .xingkaiBrush: ["Xingkai SC", "STXingkai"]
        case .xiaolai: ["Xiaolai SC", "XiaolaiSC-Regular", "Xiaolai Mono SC", "HanziPen SC", "Wawati SC"]
        case .songti: ["Songti SC", "STSong"]
        case .kaiti: ["Kaiti SC", "STKaiti"]
        }
    }

    /// CTFontCreateWithName can silently return Helvetica for a missing family.
    /// Keep a concrete PostScript name throughout layout, resizing and drawing.
    public var resolvedFontName: String {
        for name in candidates + ["Kaiti SC", "STKaiti", "PingFang SC"] {
            let font = CTFontCreateWithName(name as CFString, 96, nil)
            let postScript = CTFontCopyPostScriptName(font) as String
            let family = CTFontCopyFamilyName(font) as String
            let full = CTFontCopyFullName(font) as String
            if [postScript, family, full].contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) {
                // The default Xingkai face is Light. Preserve its hairlines when
                // the mask is reduced to a small preview or compressed to H.264.
                if self == .xingkaiBrush,
                   let bold = CTFontCreateCopyWithSymbolicTraits(font, 0, nil, .boldTrait, .boldTrait),
                   CTFontCopyFamilyName(bold) as String == family {
                    return CTFontCopyPostScriptName(bold) as String
                }
                return postScript
            }
        }
        return "PingFangSC-Medium"
    }
}

enum CoverTypography {
    /// A small, centered layout shared by the record label, credits and glyph mask.
    static func draw(_ text: String, in box: CGRect, size: CGFloat, context: CGContext,
                     fontName: String = "PingFangSC-Medium", color: CGColor = CGColor(gray: 1, alpha: 1)) {
        guard !text.isEmpty else { return }
        var alignment = CTTextAlignment.center
        let paragraph = withUnsafePointer(to: &alignment) { pointer in
            var setting = CTParagraphStyleSetting(spec: .alignment, valueSize: MemoryLayout<CTTextAlignment>.size,
                                                  value: pointer)
            return CTParagraphStyleCreate(&setting, 1)
        }
        var pointSize = size
        let range = CFRange(location: 0, length: 0)
        while true {
            let attributes: [NSAttributedString.Key: Any] = [
                .init(kCTFontAttributeName as String): CTFontCreateWithName(fontName as CFString, pointSize, nil),
                .init(kCTParagraphStyleAttributeName as String): paragraph,
                .init(kCTForegroundColorAttributeName as String): color
            ]
            let string = NSAttributedString(string: text, attributes: attributes)
            let setter = CTFramesetterCreateWithAttributedString(string)
            let measure = CTFramesetterSuggestFrameSizeWithConstraints(
                setter, range, nil, CGSize(width: box.width, height: .greatestFiniteMagnitude), nil)
            if measure.height > box.height && pointSize > 14 {
                pointSize = max(14, floor(pointSize * 0.88))
                continue
            }
            let h = min(box.height, ceil(measure.height) + 2)
            let rect = CGRect(x: box.minX, y: box.midY - h / 2, width: box.width, height: h)
            let frame = CTFramesetterCreateFrame(setter, range, CGPath(rect: rect, transform: nil), nil)
            context.saveGState()
            context.textMatrix = .identity
            CTFrameDraw(frame, context)
            context.restoreGState()
            return
        }
    }

    /// Rasterize at final output resolution even for the preview. Animate opacity
    /// on the finished layer so the bristles cannot shimmer as a line fades.
    static func subtitle(_ text: String, style: SubtitleFontStyle, area: CGRect, size: CGFloat) throws -> CGImage {
        let mask = try VideoCoverRenderer.bitmap(area.size)
        draw(text, in: area.insetBy(dx: 20, dy: 14), size: size, context: mask, fontName: style.resolvedFontName)
        if style == .xingkaiBrush { applyBristles(to: mask) }
        guard let glyphs = mask.makeImage() else { throw VideoCoverError.frame }
        let layer = try VideoCoverRenderer.bitmap(area.size)
        layer.setShadow(offset: CGSize(width: 0, height: -3), blur: 12, color: CGColor(gray: 0, alpha: 0.84))
        layer.draw(glyphs, in: area)
        guard let image = layer.makeImage() else { throw VideoCoverError.frame }
        return image
    }

    /// A white premultiplied glyph has equal BGRA components. Sample the original
    /// silhouette to choose a tangent, then thin short, oblique runs of one hair's
    /// width. Deep interiors and the empty space between strokes stay untouched.
    static func applyBristles(to mask: CGContext) {
        guard let data = mask.data else { return }
        let stride = mask.bytesPerRow / 4
        let pixels = data.assumingMemoryBound(to: UInt32.self)
        let source = Array(UnsafeBufferPointer(start: pixels, count: stride * mask.height))
        func grain(_ hair: Int, _ run: Int) -> UInt32 {
            var n = UInt32(truncatingIfNeeded: hair) &* 0x9E3779B9 &+ UInt32(truncatingIfNeeded: run) &* 0x85EBCA6B
            n = (n ^ (n >> 16)) &* 0x7FEB352D
            return n ^ (n >> 15)
        }
        for y in 5..<(mask.height - 5) {
            for x in 5..<(mask.width - 5) {
                let i = y * stride + x
                let alpha = source[i] >> 24
                guard alpha > 0 else { continue }
                let across = min(source[i - 3], source[i + 3]) >> 24
                let along = min(source[i - 3 * stride], source[i + 3 * stride]) >> 24
                guard min(across, along) < 180 else { continue }
                let horizontal = along <= across
                let hair = horizontal ? y + x / 5 : x + y / 6
                let length = horizontal ? x : y
                let pattern = grain(hair, (length + hair % 11) / 13)
                let trailing = source[i + (horizontal ? 5 : 5 * stride)] == 0
                guard pattern & 255 < (trailing ? 87 : 46) else { continue }
                let strength: UInt32 = (trailing ? 76 : 45) + ((pattern >> 8) & 63)
                let coverage = alpha * (255 - strength) / 255
                pixels[i] = coverage * 0x01010101
            }
        }
    }
}
