import SwiftUI
import Testing
@testable import VocalDeskApp

struct ParticleRenderingTests {
    @Test func grainPathsAreClosedRectanglesInBothShapesAndDuringMorph() {
        let size = CGSize(width: 1280, height: 780)
        for morph in [0.0, 0.5, 1.0] {
            let paths = SurfaceChoreographyField.paths(size: size, time: 825_100_000, morph: morph)
            #expect(paths.count == 9)
            var moves = 0, closes = 0, curves = 0
            for path in paths {
                path.forEach { element in
                    switch element {
                    case .move: moves += 1
                    case .closeSubpath: closes += 1
                    case .curve, .quadCurve: curves += 1
                    case .line: break
                    }
                }
            }
            #expect(moves > 0 && moves == closes && moves <= 68 * 68 * 3)
            #expect(curves == 0)
        }
    }

    /// Opt in to a full cycle with VOCALDESK_PARTICLE_BENCHMARK=1 in Release.
    /// Measures the Canvas callback, excluding the compositor and display.
    @Test @MainActor func renderDarkAndLightParticleFrames() throws {
        let benchmark = ProcessInfo.processInfo.environment["VOCALDESK_PARTICLE_BENCHMARK"] == "1"
        let samples = benchmark ? 68 : 2
        var times = [Double]()
        for index in -1..<samples {
            try autoreleasepool {
                let time = 825_100_000.0 + Double(index) * 34.0 / Double(samples)
                let canvas = Canvas { context, size in
                    let start = DispatchTime.now().uptimeNanoseconds
                    SurfaceChoreographyField.draw(in: &context, size: size, time: time, dark: index.isMultiple(of: 2))
                    let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
                    if index >= 0 { times.append(elapsed) }
                }.frame(width: 1280, height: 780).blur(radius: 0.65)
                let image = try #require(ImageRenderer(content: canvas).cgImage)
                #expect(image.width == 1280 && image.height == 780)
            }
        }
        try #require(times.count >= samples)
        if benchmark {
            times.sort()
            print("Canvas CPU ms/frame, n=\(times.count), median=\(times[times.count / 2]), p95=\(times[times.count * 95 / 100])")
        }
    }
}
