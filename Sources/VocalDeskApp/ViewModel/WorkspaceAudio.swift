import AVFAudio
import Foundation
import VocalDeskCore

enum MicrophoneAccess {
    @MainActor static func request() async throws {
        // A bare SwiftPM executable has no privacy usage string. Calling the
        // permission API from it can terminate the process before we can alert.
        guard Bundle.main.object(forInfoDictionaryKey: "NSMicrophoneUsageDescription") != nil else {
            throw CocoaError(.executableNotLoadable, userInfo: [
                NSLocalizedDescriptionKey: "请先运行 scripts/build-app.sh，再从 VocalDesk.app 启动录音。"
            ])
        }
        if AVAudioApplication.shared.recordPermission != .granted {
            guard await AVAudioApplication.requestRecordPermission() else {
                throw AudioError.microphonePermissionRequired
            }
        }
    }
}

extension WorkspaceViewModel {
    /// The graph owns the MicRecorder. Its output clock gates the input tap,
    /// so no second recording engine or UI timer is used to trim the count-in.
    private func playbackGraph() throws -> AudioGraphController {
        if let graph { return graph }
        let controller = try AudioGraphController(snapshot: snapshot)
        controller.onEvent = { [weak self] event in self?.handle(event) }
        graph = controller
        devices = controller.deviceSelection
        return controller
    }

    private func handle(_ event: AudioGraphEvent) {
        devices = graph?.deviceSelection
        switch event {
        case .playbackFailed(let error):
            if !isRecording { stop() }
            report(error)
        case .recordingInterrupted(let url, let error):
            guard take?.url == url else { return }
            finishTake(interrupted: true, failure: error)
        }
    }

    func refreshDevices() async {
        let route: DeviceSelection?
        if let graph {
            route = graph.deviceSelection
        } else {
            route = await Task.detached(priority: .utility) { try? DeviceGuard.current() }.value
            guard graph == nil, !Task.isCancelled else { return }
        }
        if devices != route { devices = route }
    }

    func updateTransport() {
        guard playing, let graph else { return }
        let state = graph.countInState
        if state != countdown { countdown = state }
        playhead = state == nil ? max(0, graph.playheadFrame) : (take?.start ?? 0)
        var values: [UUID: StereoPeak] = [:]
        for track in project.tracks {
            if let take, track.id == take.trackID {
                values[track.id] = graph.inputPeak
            } else {
                values[track.id] = graph.peak(for: track.id)
            }
        }
        if peaks != values { peaks = values }
        if take == nil, !project.isMetronomeEnabled {
            let plan = graph.snapshot
            if plan.endFrame > 0, playhead - plan.endFrame >= plan.reverbTailFrames { stop() }
        }
    }

    func clearTransport() {
        playing = false
        peaks = [:]
        countdown = nil
    }

    func toggleSpacebarTransport() {
        if take != nil {
            stop()
            return
        }
        if playing {
            togglePlayback()
            return
        }
        if lastTransportMode == .record && armedTrack != nil {
            record()
        } else {
            togglePlayback()
        }
    }

    func pausePlayback() {
        guard playing, !isRecording else { return }
        graph?.pause()
        playhead = max(0, graph?.playheadFrame ?? playhead)
        clearTransport()
    }

    func togglePlayback() {
        if take != nil { stop(); return }
        guard canEdit, commitBeforeCommand(togglePlayback) else { return }
        lastTransportMode = .play
        if playing {
            pausePlayback()
            return
        }
        if !project.isMetronomeEnabled && project.tracks.allSatisfy({ $0.clips.isEmpty }) {
            message = "先导入音频、录制，或打开节拍器。"
            return
        }
        do {
            let controller = try playbackGraph()
            if !project.isMetronomeEnabled && controller.snapshot.endFrame == 0 {
                message = "先导入音频、录制，或打开节拍器。"
                return
            }
            if playhead >= controller.snapshot.endFrame && controller.snapshot.endFrame > 0 { playhead = 0 }
            try controller.seek(to: playhead)
            try controller.play(withCountIn: false)
            playing = true
            message = nil
        } catch { clearTransport(); report(error) }
    }

    func stop() {
        #if ENABLE_SYSTEM_AUDIO_CAPTURE
        if capture.isRecording { finishCapture(); return }
        #endif
        if take != nil { finishTake(); return }
        graph?.stop()
        playhead = 0
        clearTransport()
        if project.lyrics?.autoScrollEnabled == true {
            lyricIndex = 0
            resetLyricsScrollClock()
        }
    }

    func seek(to frame: Int64) {
        guard canEdit else { return }
        playhead = max(0, frame)
        resetLyricsScrollClock()
        if project.lyrics?.syncWithTimestamps == true { syncLyricsDuringPlayback() }
        if playing {
            do { try graph?.seek(to: playhead) }
            catch { stop(); report(error) }
        }
    }

    func record(on trackID: UUID? = nil) {
        if take != nil { stop(); return }
        guard canEdit, commitBeforeCommand({ self.record(on: trackID) }),
              let target = trackID ?? armedTrack?.id, let track = track(target) else { return }
        lastTransportMode = .record
        busy = "正在准备录音"
        Task {
            do { try await MicrophoneAccess.request() }
            catch { busy = nil; report(error); return }
            busy = nil
            let url = scratch.appendingPathComponent("\(UUID()).caf")
            do {
                let controller = try playbackGraph()
                try prepareScratch()
                let start = playhead
                try controller.startRecording(to: url, at: start)
                devices = controller.deviceSelection
                let delay = calibratedDelay(for: controller)
                let compensation = track.clips.isEmpty && track.latencyOffsetMs == 0
                    ? max(-200, -Double(delay) * 1000 / Project.renderSampleRate) : track.latencyOffsetMs
                edit { project in
                    for i in project.tracks.indices { project.tracks[i].isArmed = project.tracks[i].id == target }
                }
                select(target)
                take = Take(trackID: target, start: start, url: url, compensation: compensation)
                playing = true
                message = nil
                updateTransport()
            } catch {
                report(error)
            }
        }
    }

    private func calibratedDelay(for controller: AudioGraphController) -> Int64 {
        if let input = controller.deviceSelection.input, let output = controller.deviceSelection.output,
           let profile = try? CalibrationProfileStore().profile(inputUID: input.uid, outputUID: output.uid) {
            return profile.roundTripLatencyFrames
        }
        return controller.baselineLatencyFrames
    }

    private func finishTake(interrupted: Bool = false, failure: Error? = nil) {
        guard let active = take else { return }
        let preRoll = graph?.countInState != nil
        take = nil
        var issue = failure
        do {
            if !interrupted { try graph?.stopRecording() }
        } catch { issue = error }
        graph?.stop()
        clearTransport()
        playhead = active.start
        if let issue { report(issue) }
        if preRoll && !interrupted {
            try? FileManager.default.removeItem(at: active.url)
            message = "已取消预备拍"
            return
        }
        let url = active.url
        let interruptedTake = interrupted || issue != nil
        runIO("正在整理录音") {
            let buffer = try AudioImporter().readCache(at: url)
            return (buffer, WaveformPyramid(buffer: buffer))
        } completion: { [self] result in
            let (buffer, waveform) = result
            let name = "录音 \((track(active.trackID)?.clips.count ?? 0) + 1)"
            let id = UUID()
            let asset = AudioSourceAsset(id: id, originalName: name + ".caf",
                                         cachedFileName: id.uuidString + ".caf", frameCount: Int64(buffer.frameCount))
            sources[id] = buffer
            waveforms[id] = waveform
            let clip = Clip(sourceID: id, name: name, lengthFrames: asset.frameCount, timelineStartFrame: active.start)
            edit { project in
                guard let i = project.tracks.firstIndex(where: { $0.id == active.trackID }) else { return }
                project.assets.append(asset)
                project.tracks[i].latencyOffsetMs = active.compensation
                project.tracks[i].clips.append(clip)
            }
            select(active.trackID, clip: clip.id)
            try? FileManager.default.removeItem(at: url)
            if interruptedTake { message = "录音中断，已保留录到的部分。" }
        }
    }
}
