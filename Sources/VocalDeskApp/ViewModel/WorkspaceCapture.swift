#if ENABLE_SYSTEM_AUDIO_CAPTURE
import Foundation
import Observation
import SystemAudioCapture
import VocalDeskCore

/// The workspace owns the session so dismissing a popover or opening Settings
/// never loses the stop control or the device-interruption monitor.
@MainActor @Observable
final class CaptureSession {
    struct Option: Identifiable {
        let id: String
        let target: CaptureTarget
        let provider: any CaptureSourceProvider
    }

    var isPresented = false
    private(set) var refreshing = false
    private var didSelectInitialTarget = false
    private(set) var options: [Option] = []
    var selection: String?
    var selected: Option? { options.first { $0.id == selection } }
    var autoTrimSilence = true
    var status = CaptureStatus()
    var active: (option: Option, url: URL)?
    var isRecording: Bool { active != nil }

    func refresh(_ providers: [any CaptureSourceProvider]) async throws {
        guard !isRecording, !refreshing else { return }
        refreshing = true
        defer { refreshing = false }
        let targets = try await Task.detached(priority: .userInitiated) {
            try providers.map { try $0.availableTargets() }
        }.value
        let available = targets.enumerated().flatMap { i, group in
            group.map { Option(id: "\(i):\($0.id)", target: $0, provider: providers[i]) }
        }
        options = available.filter { $0.target.isActive } + available.filter { !$0.target.isActive }
        if !didSelectInitialTarget, let first = options.first {
            selection = first.id
            didSelectInitialTarget = true
        }
        // Never silently replace a vanished selection with a wider source.
        if selected == nil { selection = nil }
    }
}

extension WorkspaceViewModel {
    static func makeLocalWorkspace() -> WorkspaceViewModel {
        WorkspaceViewModel(captureProviders: [SystemAudioCaptureProvider()])
    }

    func refreshCaptureTargets() async {
        guard canEdit else { return }
        do { try await capture.refresh(captureProviders) }
        catch { report(error) }
    }

    func startCapture() {
        guard canEdit, !capture.refreshing, let option = capture.selected else { return }
        do { try prepareScratch() } catch { report(error); return }
        if playing { stop() }
        let provider = option.provider
        let url = scratch.appendingPathComponent("\(UUID()).caf")
        let trim = capture.autoTrimSilence
        capture.status = CaptureStatus()
        message = nil
        busy = "正在准备录制"
        Task {
            do {
                try await Task.detached(priority: .userInitiated) {
                    try provider.selectTarget(option.target)
                    provider.autoTrimSilence = trim
                    try provider.startRecording(to: url)
                }.value
                capture.active = (option, url)
            } catch {
                try? FileManager.default.removeItem(at: url)
                capture.status = provider.captureStatus
                if capture.status.permissionNotice == nil { report(error) }
            }
            busy = nil
        }
    }

    func updateCapture() {
        guard let active = capture.active else { return }
        let status = active.option.provider.captureStatus
        if status != capture.status { capture.status = status }
        if status.interruption != nil { finishCapture() }
    }

    func finishCapture() {
        guard busy == nil, let active = capture.active else { return }
        capture.active = nil
        let interruption = capture.status.interruption
        capture.status = CaptureStatus()
        let url = active.url
        runIO("正在整理伴奏") {
            let result = try active.option.provider.finishCapture(at: url)
            if result.permissionNotice != nil { return (result, nil as StereoBuffer?, nil as WaveformPyramid?) }
            let buffer = try AudioImporter().readCache(at: result.url)
            return (result, buffer, WaveformPyramid(buffer: buffer))
        } completion: { [self] result, buffer, waveform in
            try? FileManager.default.removeItem(at: url)
            capture.status = CaptureStatus(permissionNotice: result.permissionNotice)
            guard let buffer, let waveform else {
                message = "未检测到声音，请检查音源和录制权限。"
                capture.isPresented = true
                return
            }
            let track = project.tracks.first { $0.role == .backing } ?? Track(name: "伴奏", role: .backing)
            let name = active.option.target.displayName
            let id = UUID()
            let asset = AudioSourceAsset(id: id, originalName: name + ".caf",
                                         cachedFileName: id.uuidString + ".caf", frameCount: Int64(buffer.frameCount))
            sources[id] = buffer
            waveforms[id] = waveform
            let clip = Clip(sourceID: id, name: name, lengthFrames: asset.frameCount, timelineStartFrame: 0)
            edit { project in
                if !project.tracks.contains(where: { $0.id == track.id }) { project.tracks.append(track) }
                guard let index = project.tracks.firstIndex(where: { $0.id == track.id }) else { return }
                project.assets.append(asset)
                project.tracks[index].clips.append(clip)
            }
            select(track.id, clip: clip.id)
            playhead = 0
            capture.isPresented = false
            let removed = result.leadingFramesRemoved + result.trailingFramesRemoved
            let trim = removed > 0 ? "，已去除 \(Studio.timecode(removed)) 静音" : ""
            message = (interruption ?? "") + "已从 0:00 导入“\(track.name)”\(trim)。"
        }
    }
}
#endif
