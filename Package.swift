// swift-tools-version: 6.0
import Foundation
import PackageDescription

var targets: [Target] = [
    .target(name: "VocalDeskCore", swiftSettings: [.swiftLanguageMode(.v5)]),
    .executableTarget(name: "VocalDeskAuditCLI", dependencies: ["VocalDeskCore"]),
    .testTarget(name: "VocalDeskCoreTests", dependencies: ["VocalDeskCore"]),
]

// Enable this when the private sources are added. Public builds never depend on them.
// if ProcessInfo.processInfo.environment["VOCALDESK_PRIVATE"] == "1" {
//     targets.append(.target(name: "SystemAudioCapture", dependencies: ["VocalDeskCore"]))
// }

let package = Package(
    name: "VocalDesk",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "VocalDeskCore", targets: ["VocalDeskCore"]),
        .executable(name: "VocalDeskAuditCLI", targets: ["VocalDeskAuditCLI"]),
    ],
    targets: targets
)
