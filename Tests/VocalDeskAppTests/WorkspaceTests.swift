import AVFAudio
import Foundation
import Testing
import UniformTypeIdentifiers
import VocalDeskCore
@testable import VocalDeskApp

@MainActor
struct WorkspaceTests {
    @Test func liveFXAdjustmentIsOneUndoAndRestoreRecallsThePreset() throws {
        let model = WorkspaceViewModel()
        let id = try #require(model.armedTrack?.id)
        model.applyPreset(.ktv, on: id)
        model.setAdjusting(true)
        for mix: Float in [28, 12, 44] {
            model.updateFX(on: id) { $0.reverb.wetDryMix = mix }
        }
        model.setAdjusting(false)
        let modified = try #require(model.track(id)?.fxState)
        #expect(modified.presetID == .custom && modified.modifiedFrom == .ktv)
        #expect(modified.reverb.spaceSize == 68 && modified.reverb.wetDryMix == 44)
        #expect(modified.eqBands == VocalFXPreset.ktv.state.eqBands)
        #expect(model.project.tracks[0].fxState == VocalFXPreset.dry.state)
        model.undo()
        #expect(model.track(id)?.fxState == VocalFXPreset.ktv.state)
        model.redo()
        #expect(model.track(id)?.fxState == modified)
        model.restorePreset(on: id)
        #expect(model.track(id)?.fxState == VocalFXPreset.ktv.state)
        model.applyPreset(.studio, on: id)
        model.updateFX(on: id) { $0.eqBands[2].gainDb = -2 }
        #expect(model.track(id)?.fxState.modifiedFrom == .studio)
        model.applyPreset(.dry, on: id)
        #expect(model.track(id)?.fxState == .init())
    }

    @Test func switchingFormatsKeepsTheEditedBasename() {
        for format in ExportFormat.allCases {
            #expect(format.contentType.preferredFilenameExtension == format.rawValue)
        }
        #expect(WorkspaceViewModel.exportName("试唱.第二版.WAV", format: .m4a) == "试唱.第二版.m4a")
        #expect(WorkspaceViewModel.exportName("试唱.第二版", format: .m4a) == "试唱.第二版.m4a")
        #expect(WorkspaceViewModel.exportName("试唱.m4a", format: .wav) == "试唱.wav")
    }

    @Test func importEditSaveAndReopen() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let fileURL = root.appendingPathComponent("伴奏.wav")
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1200))
        buffer.frameLength = 1200
        for i in 0..<1200 {
            buffer.floatChannelData![0][i] = Float(i) / 1600
            buffer.floatChannelData![1][i] = -Float(i) / 1600
        }
        let file = try AVAudioFile(forWriting: fileURL, settings: format.settings)
        try file.write(from: buffer)
        file.close()

        func waitForIO(_ model: WorkspaceViewModel) async throws {
            for _ in 0..<1000 {
                if model.busy == nil { break }
                try await Task.sleep(for: .milliseconds(5))
            }
            try #require(model.busy == nil && model.problem == nil)
        }

        let model = WorkspaceViewModel()
        let destination = root.appendingPathComponent("工程.vocaldesk")
        #expect(model.importAudio([fileURL], to: model.selectedTrackID, at: 120))
        try await waitForIO(model)
        #expect(model.selectedClip?.lengthFrames == 1200)
        model.seek(to: 720)
        model.splitClip()
        #expect(model.project.tracks[0].clips.map(\.lengthFrames) == [600, 600])
        model.documentURL = destination
        model.save()
        try await waitForIO(model)
        #expect(!model.isDirty)
        let reopened = WorkspaceViewModel()
        reopened.openProject(destination)
        try await waitForIO(reopened)
        #expect(reopened.project == model.project)
        #expect(reopened.sources == model.sources)
        #expect(reopened.waveforms == model.waveforms)
        #expect(!reopened.canUndo)
        #expect(reopened.snapshot.endFrame == 1320)
    }

    @Test func defaultStudioAndMixerHistory() throws {
        let model = WorkspaceViewModel()
        #expect(model.project.tracks.map(\.name) == ["伴奏", "人声 1"])
        let vocal = try #require(model.armedTrack)
        #expect(vocal.name == "人声 1")
        #if ENABLE_SYSTEM_AUDIO_CAPTURE
        #expect(model.captureProviders.isEmpty)
        #endif
        model.setAdjusting(true)
        for value: Float in [0.9, 0.7, 0.35] {
            model.updateTrack(vocal.id, mixer: true) { $0.volume = value }
        }
        model.setAdjusting(false)
        #expect(model.track(vocal.id)?.volume == 0.35)
        model.undo()
        #expect(model.track(vocal.id)?.volume == 1)
        #expect(!model.canUndo)
        model.redo()
        model.setLatency(-220, on: vocal.id)
        #expect(model.track(vocal.id)?.latencyOffsetMs == -200)
        model.addTrack(.vocal)
        #expect(model.armedTrack?.name == "人声 2")
        #expect(model.project.tracks.filter(\.isArmed).count == 1)
        model.renameTrack(vocal.id, to: "  主唱  ")
        model.removeTrack(vocal.id)
        model.undo()
        #expect(model.track(vocal.id)?.name == "主唱")
        model.undo()
        #expect(model.track(vocal.id)?.name == "人声 1")
    }

    @Test func splitFollowsAudiblePlayheadAndUndoRetainsSource() throws {
        let model = WorkspaceViewModel()
        let track = try #require(model.armedTrack)
        let id = UUID()
        let clip = Clip(sourceID: id, srcStartFrame: 45, lengthFrames: 5000, timelineStartFrame: 48_000)
        model.sources[id] = StereoBuffer(mono: [Float](repeating: 0.5, count: 5200))
        model.edit {
            $0.assets = [AudioSourceAsset(id: id, originalName: "a", cachedFileName: "a.caf", frameCount: 5200)]
            $0.tracks[1].clips = [clip]
            $0.tracks[1].latencyOffsetMs = -10
        }
        model.select(track.id, clip: clip.id)
        model.seek(to: 47_520)
        #expect(!model.canSplit)
        model.seek(to: 48_000)
        model.splitClip()
        let clips = try #require(model.track(track.id)?.clips)
        #expect(clips.map(\.lengthFrames) == [480, 4520])
        #expect(clips.last?.srcStartFrame == 525)
        #expect(clips.last?.timelineStartFrame == 48_480)
        model.deleteClip()
        #expect(model.project.tracks[1].clips.count == 1)
        model.undo()
        model.undo()
        #expect(model.project.tracks[1].clips == [clip])
        model.select(track.id, clip: clip.id)
        model.deleteClip()
        #expect(model.project.assets.isEmpty)
        model.undo()
        #expect(model.snapshot.endFrame == 52_520)
    }

    @Test func trimBoundsAndMoveToOtherTrack() {
        let clip = Clip(sourceID: UUID(), srcStartFrame: 100, lengthFrames: 500, timelineStartFrame: 200)
        let track = Track(name: "甲", clips: [clip])
        let other = Track(name: "乙")
        var project = Project(tracks: [track, other])
        func drag(_ kind: TimelineEdit.Kind) -> TimelineEdit {
            TimelineEdit(clip: clip, trackID: track.id, kind: kind, sourceFrames: 800)
        }
        let left = drag(.trimLeft).preview(delta: -999, destination: track, snap: { $0 })
        #expect(left.timelineStartFrame == 100 && left.srcStartFrame == 0 && left.endFrame == 700)
        let right = drag(.trimRight).preview(delta: 999, destination: track, snap: { $0 })
        #expect(right.lengthFrames == 700)
        let short = drag(.trimLeft).preview(delta: 999, destination: track, snap: { $0 })
        #expect(short.lengthFrames == 1)
        let move = drag(.move)
        let result = move.preview(delta: -500, destination: other, snap: { $0 })
        move.apply(result, to: other.id, in: &project)
        #expect(project.tracks[0].clips.isEmpty)
        #expect(project.tracks[1].clips.first?.timelineStartFrame == 0)
    }

    @Test func snapAndZoomUseAbsoluteFrames() {
        let grid = BeatGrid(Project(bpm: 120))
        #expect(grid.snapped(23_985, playhead: 20_000, tolerance: 20) == 24_000)
        #expect(grid.snapped(23_985, playhead: 23_986, tolerance: 20) == 23_986)
        #expect(grid.snapped(23_900, playhead: 20_000, tolerance: 20) == 23_900)
        for scale: Double in [4, 11.5, 64, 1024] {
            let time = TimeScale(pointsPerSecond: scale, offset: 872)
            #expect(time.frame(time.x(1_337_899)) == 1_337_899)
        }
    }

    @Test func calibrationRequiresTwoMatchingReturns() {
        let signal = LoopbackTest.signal().left
        let delayed = [Float](repeating: 0, count: 2048) + signal.map { -0.3 * $0 }
        #expect(LoopbackTest.measure(StereoBuffer(mono: delayed)) == 2048)
        var single = delayed
        single.replaceSubrange(38_400..<single.count, with: repeatElement(0, count: single.count - 38_400))
        #expect(LoopbackTest.measure(StereoBuffer(mono: single)) == nil)
        #expect(LoopbackTest.measure(StereoBuffer(mono: [Float](repeating: 0, count: 60_000))) == nil)
    }
}
