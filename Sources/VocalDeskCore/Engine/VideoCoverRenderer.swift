import CoreGraphics
import Foundation
import ImageIO

enum VideoCoverError: LocalizedError {
    case image, video, frame, audio, writer

    var errorDescription: String? {
        switch self {
        case .image: "无法读取封面，请选择其他图片。"
        case .video: "无法读取背景视频，请选择可播放的视频文件。"
        case .frame: "无法绘制视频画面。"
        case .audio: "无法读取导出的混音。"
        case .writer: "无法写入 MP4 视频，请检查导出位置和可用空间。"
        }
    }
}

/// One renderer per export worker or preview. All scene geometry and typography
/// use video pixel coordinates. Only the preview's final composite is downscaled.
public final class VideoCoverRenderer {
    static let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    private static let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue
        | CGImageAlphaInfo.premultipliedFirst.rawValue

    private enum Background {
        case still(CGImage)
        case vinyl(VinylBackdrop)
        case flow(LuminousFlow)
        case video(matte: CGImage)
    }

    private let bounds: CGRect
    private let background: Background
    private let overlay: CGImage
    private let style: SubtitleFontStyle
    private let subtitleBox: CGRect
    private var caption: (text: String, image: CGImage)?
    private var previewVideo: BackgroundVideoReader?

    /// Apply EXIF orientation at decode time, including portrait phone photos.
    public static func loadCover(at url: URL) throws -> CGImage {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: 4096
        ]
        guard url.isFileURL, let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        else { throw VideoCoverError.image }
        return image
    }

    public static func videoThumbnail(at url: URL) async throws -> CGImage {
        try await BackgroundVideoReader.thumbnail(at: url)
    }

    convenience init(config: VideoCoverConfig) throws {
        let usesImage = config.backgroundStyle == .customImage || config.backgroundStyle == .vinyl
        let image = usesImage ? try config.coverImageURL.map(Self.loadCover) : nil
        try self.init(config: config, image: image, preview: false)
    }

    /// Custom movies use the same picture-only decoder and matte as export.
    /// Create and reuse the renderer off the main thread.
    public convenience init(preview config: VideoCoverConfig, image: CGImage?) throws {
        try self.init(config: config, image: image, preview: true)
    }

    private init(config: VideoCoverConfig, image: CGImage?, preview: Bool) throws {
        let bounds = CGRect(x: 0, y: 0, width: config.aspectRatio.pixelWidth, height: config.aspectRatio.pixelHeight)
        self.bounds = bounds
        style = config.fontStyle
        let vinyl = config.backgroundStyle == .vinyl
        let portrait = bounds.height > bounds.width
        let captionHeight = floor(bounds.height * (vinyl ? 0.18 : 0.44))
        let captionY: CGFloat = vinyl ? (portrait ? 0.225 : 0.177) : 0.50
        subtitleBox = CGRect(x: floor(bounds.width * 0.05), y: floor(bounds.height * captionY - captionHeight / 2),
                             width: floor(bounds.width * 0.90), height: captionHeight)

        let foreground = try Self.bitmap(bounds.size)
        switch config.backgroundStyle {
        case .vinyl:
            let record = try VinylBackdrop(bounds: bounds, cover: image, title: config.title)
            record.drawTonearm(in: foreground)
            background = .vinyl(record)
        case .luminousFlow:
            background = try .flow(LuminousFlow(bounds: bounds))
        case .customImage, .customVideo:
            let context = try Self.bitmap(bounds.size)
            Self.drawStudio(in: context, bounds: bounds)
            let video = config.backgroundStyle == .customVideo && (!preview || config.backgroundVideoURL != nil)
            if video, preview, let url = config.backgroundVideoURL {
                previewVideo = try BackgroundVideoReader(url: url)
            }
            if !video, let image { Self.aspectFill(image, in: bounds, context: context) }
            guard let still = context.makeImage() else { throw VideoCoverError.frame }
            background = video ? .video(matte: still) : .still(still)
        }

        foreground.setFillColor(CGColor(gray: 0, alpha: config.backdropDimming * (vinyl ? 0.52 : 1)))
        foreground.fill(bounds)
        foreground.setShadow(offset: CGSize(width: 0, height: -2), blur: 10, color: CGColor(gray: 0, alpha: 0.65))
        func credit(_ text: String, y: CGFloat, size: CGFloat, opacity: CGFloat) {
            let h = (vinyl ? 0.105 : 0.15) * bounds.height
            let box = CGRect(x: bounds.width * 0.07, y: bounds.height * y - h / 2, width: bounds.width * 0.86, height: h)
            CoverTypography.draw(text, in: box, size: size, context: foreground, color: CGColor(gray: 1, alpha: opacity))
        }
        if config.screens.count != 1 || config.screens.first?.text != config.title {
            credit(config.title, y: vinyl ? 0.921 : 0.84, size: vinyl ? 44 : 54, opacity: 0.92)
        }
        credit(config.subtitle, y: vinyl ? (portrait ? 0.109 : 0.063) : 0.14, size: vinyl ? 36 : 44, opacity: 0.82)
        guard let overlay = foreground.makeImage() else { throw VideoCoverError.frame }
        self.overlay = overlay
    }

    public static func preview(config: VideoCoverConfig, image: CGImage?, text: String,
                               time: Double = 0) throws -> CGImage {
        try VideoCoverRenderer(preview: config, image: image).previewFrame(text: text, time: time)
    }

    public func previewFrame(text: String, time: Double, alpha: CGFloat = 1) throws -> CGImage {
        let context = try Self.bitmap(CGSize(width: bounds.width / 2, height: bounds.height / 2))
        context.scaleBy(x: 0.5, y: 0.5)
        try compose(in: context, text: text, alpha: alpha, time: time, videoFrame: previewVideo?.frame(at: time))
        guard let frame = context.makeImage() else { throw VideoCoverError.frame }
        return frame
    }

    func draw(text: String, alpha: CGFloat, data: UnsafeMutableRawPointer, bytesPerRow: Int,
              time: Double = 0, videoFrame: BackgroundVideoReader.Frame? = nil) throws {
        guard let context = CGContext(data: data, width: Int(bounds.width), height: Int(bounds.height),
                                      bitsPerComponent: 8, bytesPerRow: bytesPerRow,
                                      space: Self.colorSpace, bitmapInfo: Self.bitmapInfo)
        else { throw VideoCoverError.frame }
        try compose(in: context, text: text, alpha: alpha, time: time, videoFrame: videoFrame)
    }

    private func compose(in context: CGContext, text: String, alpha: CGFloat,
                         time: Double, videoFrame: BackgroundVideoReader.Frame?) throws {
        switch background {
        case .still(let image):
            context.draw(image, in: bounds)
        case .vinyl(let vinyl):
            vinyl.draw(in: context, time: time)
        case .flow(let flow):
            try flow.draw(in: context, time: time)
        case .video(let matte):
            guard let videoFrame else { throw VideoCoverError.video }
            // A transparent MOV must reveal the same matte as its thumbnail,
            // never the previous contents of a recycled encoder buffer.
            context.draw(matte, in: bounds)
            Self.aspectFill(videoFrame.image, in: bounds, context: context, transform: videoFrame.transform)
        }
        context.draw(overlay, in: bounds)
        guard alpha > 0, !text.isEmpty else { return }
        if caption?.text != text {
            let image = try CoverTypography.subtitle(text, style: style,
                area: CGRect(origin: .zero, size: subtitleBox.size), size: bounds.width > 1080 ? 102 : 88)
            caption = (text, image)
        }
        if let caption {
            context.setAlpha(alpha)
            context.draw(caption.image, in: subtitleBox)
        }
    }

    static func bitmap(_ size: CGSize) throws -> CGContext {
        guard let context = CGContext(data: nil, width: Int(size.width), height: Int(size.height),
                                      bitsPerComponent: 8, bytesPerRow: 0, space: colorSpace, bitmapInfo: bitmapInfo)
        else { throw VideoCoverError.frame }
        return context
    }

    static func aspectFill(_ image: CGImage, in box: CGRect, context: CGContext,
                           transform: CGAffineTransform = .identity) {
        // AV track transforms are expressed in a top-left origin. Flip the two
        // off-diagonal terms for Quartz. Centering cancels the track translation.
        let orientation = CGAffineTransform(a: transform.a, b: -transform.b, c: -transform.c,
                                            d: transform.d, tx: 0, ty: 0)
        let source = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let extent = source.applying(orientation)
        let scale = max(box.width / extent.width, box.height / extent.height)
        context.saveGState()
        context.clip(to: box)
        context.translateBy(x: box.midX, y: box.midY)
        context.scaleBy(x: scale, y: scale)
        context.concatenate(orientation)
        context.interpolationQuality = .medium
        context.draw(image, in: source.offsetBy(dx: -source.midX, dy: -source.midY))
        context.restoreGState()
    }

    static func drawStudio(in context: CGContext, bounds: CGRect) {
        let gradient = CGGradient(colorSpace: colorSpace, colorComponents: [
            0.22, 0.32, 0.47, 1,   0.12, 0.18, 0.28, 1,   0.055, 0.085, 0.14, 1
        ], locations: [0, 0.56, 1], count: 3)!
        context.drawLinearGradient(gradient, start: CGPoint(x: 0, y: bounds.height),
                                   end: CGPoint(x: bounds.width, y: 0), options: [])
        let aura = CGGradient(colorSpace: colorSpace, colorComponents: [
            0.41, 0.65, 0.76, 0.40,   0.24, 0.42, 0.64, 0
        ], locations: nil, count: 2)!
        let center = CGPoint(x: bounds.width * 0.32, y: bounds.height * 0.64)
        context.drawRadialGradient(aura, startCenter: center, startRadius: 0, endCenter: center,
                                   endRadius: max(bounds.width, bounds.height) * 0.61, options: [])
    }
}
