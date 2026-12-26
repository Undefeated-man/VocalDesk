#if ENABLE_SYSTEM_AUDIO_CAPTURE
import AVFAudio
import Foundation
import Testing
import VocalDeskCore
@testable import VocalDeskApp

private final class FixtureProvider: CaptureSourceProvider {
    var targets = [
        CaptureTarget(id: "idle", displayName: "A", isActive: false, detail: ""),
        CaptureTarget(id: "active", displayName: "B", isActive: true, detail: "")
    ]
    var captureStatus = CaptureStatus()
    var autoTrimSilence = false
    var selection: String?
    var isRecording = false
    var stopCount = 0
    let baselineLatencyFrames: Int64 = 42_000

    func availableTargets() -> [CaptureTarget] { targets }
    func selectTarget(_ target: CaptureTarget) { selection = target.id }
    func startRecording(to url: URL) throws {
        let format = try #require(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000,
                                                channels: 2, interleaved: true))
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        let block = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 480))
        block.frameLength = 480
        let data = try #require(block.floatChannelData)
        for i in 0..<480 {
            data[0][i] = 0.25
            data[1][i] = -0.125
        }
        try file.write(from: block)
        file.close()
        isRecording = true
    }

    func stopRecording() {
        isRecording = false
        stopCount += 1
    }

    func finishCapture(at url: URL) throws -> CaptureResult {
        stopRecording()
        return CaptureResult(url: url, leadingFramesRemoved: autoTrimSilence ? 960 : 0,
                             permissionNotice: captureStatus.permissionNotice)
    }
}

@MainActor
struct WorkspaceCaptureTests {
    private func waitForIO(_ model: WorkspaceViewModel) async throws {
        for _ in 0..<1_000 {
            if model.busy == nil { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(model.busy == nil && model.problem == nil)
    }

    @Test func importsAtZeroOnBackingOnlyAndUndoesInOneStep() async throws {
        let provider = FixtureProvider()
        let model = WorkspaceViewModel(captureProviders: [provider])
        defer { try? FileManager.default.removeItem(at: model.scratch) }
        let initial = model.project
        model.seek(to: 96_000)
        await model.refreshCaptureTargets()
        #expect(model.capture.selected?.target.id == "active")
        model.startCapture()
        try await waitForIO(model)
        #expect(!model.canEdit && provider.autoTrimSilence && provider.selection == "active")
        model.capture.isPresented = true
        #expect(model.shouldPauseParticles)
        model.capture.isPresented = false
        provider.captureStatus = CaptureStatus(peak: 0.25)
        model.updateCapture()
        #expect(model.capture.status.peak == 0.25)
        model.stop()
        model.finishCapture()
        try await waitForIO(model)
        #expect(provider.stopCount == 1 && model.canEdit)
        #expect(model.selectedTrack?.role == .backing && model.playhead == 0)
        #expect(model.armedTrack?.role == .vocal && model.armedTrack?.clips.isEmpty == true)
        let clip = try #require(model.selectedClip)
        #expect(clip.timelineStartFrame == 0 && clip.lengthFrames == 480)
        #expect(model.sources[clip.sourceID]?.right.first == -0.125)
        #expect(model.waveforms[clip.sourceID] != nil)
        model.undo()
        #expect(model.project == initial)
        model.redo()
        #expect(model.project.assets.first?.id == clip.sourceID)
    }

    @Test func interruptionCreatesMissingBackingAndDoesNotRearmVoice() async throws {
        let provider = FixtureProvider()
        let model = WorkspaceViewModel(captureProviders: [provider])
        defer { try? FileManager.default.removeItem(at: model.scratch) }
        model.removeTrack(model.project.tracks[0].id)
        await model.refreshCaptureTargets()
        model.capture.autoTrimSilence = false
        model.startCapture()
        try await waitForIO(model)
        provider.captureStatus = CaptureStatus(interruption: "设备更改")
        model.updateCapture()
        model.updateCapture()
        try await waitForIO(model)
        #expect(!provider.autoTrimSilence && provider.stopCount == 1)
        #expect(model.selectedTrack?.role == .backing && model.selectedClip?.timelineStartFrame == 0)
        #expect(model.message?.hasPrefix("设备更改") == true)
    }

    @Test func missingSelectionAndPermissionNoticeCannotInsertUnwantedAudio() async throws {
        let provider = FixtureProvider()
        let model = WorkspaceViewModel(captureProviders: [provider])
        defer { try? FileManager.default.removeItem(at: model.scratch) }
        await model.refreshCaptureTargets()
        let idle = provider.targets[0]
        provider.targets.removeAll()
        await model.refreshCaptureTargets()
        provider.targets = [idle]
        await model.refreshCaptureTargets()
        model.startCapture()
        #expect(model.capture.selected == nil && model.busy == nil)
        model.capture.selection = model.capture.options.first?.id
        model.startCapture()
        try await waitForIO(model)
        provider.captureStatus = CaptureStatus(permissionNotice: "请检查录制权限")
        model.finishCapture()
        try await waitForIO(model)
        #expect(!model.isDirty && model.project.assets.isEmpty)
        #expect(model.capture.isPresented && model.capture.status.permissionNotice != nil)
    }
}
#endif
