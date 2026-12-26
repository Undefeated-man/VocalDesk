import CoreGraphics
import Foundation
import ImageIO

// Render every scale from the vector master. The outer contour is a
// superellipse, inset from the icon cell and from the waveform mark.
func icon(size: Int, at url: URL) throws {
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    guard let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
        throw CocoaError(.fileWriteUnknown)
    }
    let scale = CGFloat(size) / 1024
    context.scaleBy(x: scale, y: scale)
    let contour = CGMutablePath()
    for i in 0..<512 {
        let angle = 2 * Double.pi * Double(i) / 512
        func edge(_ value: Double) -> Double {
            512 + (value < 0 ? -416 : 416) * pow(abs(value), 0.43)
        }
        let p = CGPoint(x: edge(cos(angle)), y: edge(sin(angle)))
        if i == 0 { contour.move(to: p) } else { contour.addLine(to: p) }
    }
    contour.closeSubpath()
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -10 * scale), blur: 20 * scale,
                      color: CGColor(gray: 0.12, alpha: 0.28))
    context.addPath(contour)
    context.setFillColor(CGColor(red: 0.09, green: 0.11, blue: 0.16, alpha: 1))
    context.fillPath()
    context.restoreGState()

    context.addPath(contour)
    context.clip()
    let gradient = CGGradient(colorSpace: space, colorComponents: [
        0.165, 0.215, 0.304, 1,
        0.078, 0.098, 0.137, 1
    ], locations: [0, 1], count: 2)!
    context.drawLinearGradient(gradient, start: CGPoint(x: 300, y: 910),
                               end: CGPoint(x: 665, y: 100), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    context.addPath(contour)
    context.setLineWidth(6)
    context.setStrokeColor(CGColor(gray: 1, alpha: 0.18))
    context.strokePath()

    // A silver waveform with a vermilion record light on the playhead.
    let heights: [CGFloat] = [88, 258, 406, 284, 204, 326, 102]
    context.setLineCap(.round)
    context.setLineWidth(49)
    for (i, height) in heights.enumerated() {
        let x = 512 + CGFloat(i - 3) * 86
        let center: CGFloat = i == 3 ? 451 : 512
        context.setStrokeColor(CGColor(red: 0.864, green: 0.896, blue: 0.936, alpha: 1))
        context.move(to: CGPoint(x: x, y: center - height / 2))
        context.addLine(to: CGPoint(x: x, y: center + height / 2))
        context.strokePath()
    }
    context.setFillColor(CGColor(red: 0.91, green: 0.36, blue: 0.35, alpha: 1))
    context.fillEllipse(in: CGRect(x: 460, y: 649, width: 104, height: 104))

    guard let image = context.makeImage(),
          let destination = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)
    else { throw CocoaError(.fileWriteUnknown) }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
}

// iconutil can reject a valid iconset when the system icon services are
// unavailable. Each modern ICNS element contains one complete PNG.
func chunk(_ type: String, _ data: Data) -> Data {
    var result = Data(type.utf8)
    var length = UInt32(8 + data.count).bigEndian
    withUnsafeBytes(of: &length) { result.append(contentsOf: $0) }
    result.append(data)
    return result
}

guard (2...3).contains(CommandLine.arguments.count) else { throw CocoaError(.fileWriteInvalidFileName) }
let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
let types = [(16, "icp4", "ic11"), (32, "icp5", "ic12"), (128, "ic07", "ic13"),
             (256, "ic08", "ic14"), (512, "ic09", "ic10")]
var contents = Data()
for (base, single, retina) in types {
    for multiplier in [1, 2] {
        let suffix = multiplier == 1 ? "" : "@2x"
        let url = folder.appendingPathComponent("icon_\(base)x\(base)\(suffix).png")
        if CommandLine.arguments.count == 2 {
            try icon(size: base * multiplier, at: url)
        } else {
            contents.append(chunk(multiplier == 1 ? single : retina, try Data(contentsOf: url)))
        }
    }
}
if CommandLine.arguments.count == 3 {
    try chunk("icns", contents).write(to: URL(fileURLWithPath: CommandLine.arguments[2]), options: .atomic)
}
