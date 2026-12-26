import SwiftUI
import Testing
@testable import VocalDeskApp

@MainActor
struct DesignTokensTests {
    @Test(arguments: [ColorScheme.light, .dark])
    func buttonAndTextContrast(_ scheme: ColorScheme) {
        var environment = EnvironmentValues()
        environment.colorScheme = scheme

        func luminance(_ color: Color) -> Double {
            let rgb = color.resolve(in: environment)
            #expect(rgb.opacity == 1)
            return 0.2126 * Double(rgb.linearRed) + 0.7152 * Double(rgb.linearGreen) + 0.0722 * Double(rgb.linearBlue)
        }

        func contrast(_ a: Color, _ b: Color) -> Double {
            let x = luminance(a), y = luminance(b)
            return (max(x, y) + 0.05) / (min(x, y) + 0.05)
        }

        for accent in [Studio.Accent.record, .primary, .solo, .disabled] {
            #expect(accent.ink.resolve(in: environment) == Color.white.resolve(in: environment))
            #expect(contrast(accent.ink, accent.fill) >= 4.5)
        }
        if scheme == .dark {
            #expect(contrast(Studio.recordInk, Studio.Accent.record.fill) > 5)
        }
        for ink in [Studio.ink, Studio.secondary, Studio.recordSignal, Studio.blue] {
            #expect(contrast(ink, Studio.surface) >= 4.5)
            #expect(contrast(ink, Studio.elevated) >= 4.5)
        }
    }
}
