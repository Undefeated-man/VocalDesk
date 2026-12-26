import AppKit
import CoreAudio
import VocalDeskCore

enum CaptureFailure: LocalizedError {
    case missingBundle, targetUnavailable, cannotExcludeSelf
    case hardware(OSStatus)

    var errorDescription: String? {
        switch self {
        case .missingBundle: return "请从安装好的 VocalDesk 应用启动录制。"
        case .targetUnavailable: return "音源已退出或尚未播放。请播放音频后刷新列表。"
        case .cannotExcludeSelf: return "无法排除 VocalDesk 自身的声音，请选择具体应用后重试。"
        case .hardware(let status): return "无法启动音频录制（\(status)）。请检查输出设备和录制权限。"
        }
    }
}

public final class SystemAudioCaptureProvider: CaptureSourceProvider {
    private let scanner = ProcessAudioScanner()
    private var selected: CaptureTarget?
    private var recording: (recorder: ProcessTapRecorder, url: URL)?
    private var notice: String?
    public var autoTrimSilence = true
    public let baselineLatencyFrames: Int64 = 0
    public var isRecording: Bool { recording != nil }
    public var captureStatus: CaptureStatus {
        recording?.recorder.status ?? CaptureStatus(permissionNotice: notice)
    }

    public init() {}

    public func availableTargets() -> [CaptureTarget] {
        scanner.scan().map(\.target)
    }

    public func selectTarget(_ target: CaptureTarget) throws {
        guard !isRecording else { throw AudioError.alreadyRecording }
        selected = target
    }

    public func startRecording(to url: URL) throws {
        guard !isRecording else { throw AudioError.alreadyRecording }
        notice = nil
        guard Bundle.main.object(forInfoDictionaryKey: "NSAudioCaptureUsageDescription") != nil else {
            throw CaptureFailure.missingBundle
        }
        guard url.pathExtension.lowercased() == "caf" else { throw AudioError.unsupportedFormat }
        // Refresh volatile object IDs at the last possible moment. A missing
        // selection must never silently widen the recording to every app.
        guard let selected, let entry = scanner.scan().first(where: { $0.target.id == selected.id }) else {
            throw CaptureFailure.targetUnavailable
        }
        let recorder = ProcessTapRecorder()
        do {
            try recorder.start(entry, to: url)
            recording = (recorder, url)
        } catch {
            if case CaptureFailure.hardware(kAudioDevicePermissionsError) = error {
                notice = CaptureLevels.guidance
            }
            throw error
        }
    }

    public func stopRecording() throws {
        guard let current = recording else { return }
        recording = nil
        try current.recorder.stop()
        notice = current.recorder.status.permissionNotice
    }

    public func finishCapture(at url: URL) throws -> CaptureResult {
        guard recording?.url == url else { throw AudioError.invalidRange }
        try stopRecording()
        if autoTrimSilence && notice == nil { return try SilenceTrimmer.trim(at: url) }
        return CaptureResult(url: url, permissionNotice: notice)
    }

    @MainActor public func openSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture") {
            NSWorkspace.shared.open(url)
        }
    }
}
