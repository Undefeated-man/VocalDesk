// swift-tools-version: 6.0
import Foundation
import PackageDescription

let privateBuild = ProcessInfo.processInfo.environment["VOCALDESK_PRIVATE"] == "1"
var appDependencies: [Target.Dependency] = ["VocalDeskCore"]
var appSettings: [SwiftSetting] = [.swiftLanguageMode(.v5)]
var targets: [Target] = [
    .target(name: "VocalDeskCore", swiftSettings: [.swiftLanguageMode(.v5)]),
    .executableTarget(name: "VocalDeskAuditCLI", dependencies: ["VocalDeskCore"]),
    .testTarget(name: "VocalDeskCoreTests", dependencies: ["VocalDeskCore"]),
]

if privateBuild {
    targets.append(.target(
        name: "SystemAudioCapture", dependencies: ["VocalDeskCore"],
        swiftSettings: [.swiftLanguageMode(.v5)],
        linkerSettings: [
            .linkedFramework("CoreAudio"), .linkedFramework("AudioToolbox"),
            .linkedFramework("AVFoundation"), .linkedFramework("AppKit"),
        ]))
    targets.append(.testTarget(name: "SystemAudioCaptureTests", dependencies: ["SystemAudioCapture", "VocalDeskCore"]))
    appDependencies.append("SystemAudioCapture")
    appSettings.append(.define("ENABLE_SYSTEM_AUDIO_CAPTURE"))
}
targets.append(.executableTarget(name: "VocalDeskApp", dependencies: appDependencies, swiftSettings: appSettings))
targets.append(.testTarget(name: "VocalDeskAppTests", dependencies: ["VocalDeskApp", "VocalDeskCore"],
                           swiftSettings: appSettings))

let package = Package(
    name: "VocalDesk",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "VocalDeskCore", targets: ["VocalDeskCore"]),
        .executable(name: "VocalDeskApp", targets: ["VocalDeskApp"]),
        .executable(name: "VocalDeskAuditCLI", targets: ["VocalDeskAuditCLI"]),
    ],
    targets: targets
)
