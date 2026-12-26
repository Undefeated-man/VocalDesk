import Foundation

public struct CaptureTarget: Identifiable, Equatable, Sendable {
    public let id: String
    public let displayName: String
    public let isActive: Bool
    public let detail: String

    public init(id: String, displayName: String, isActive: Bool, detail: String) {
        self.id = id
        self.displayName = displayName
        self.isActive = isActive
        self.detail = detail
    }
}

public struct CaptureStatus: Equatable, Sendable {
    public let peak: Float
    public let permissionNotice: String?
    /// The host should finish the take once and preserve any recorded frames.
    public let interruption: String?

    public init(peak: Float = 0, permissionNotice: String? = nil, interruption: String? = nil) {
        self.peak = peak
        self.permissionNotice = permissionNotice
        self.interruption = interruption
    }
}

/// A closed, stereo Float32 CAF in project frames. Trim counts refer to the original take.
public struct CaptureResult: Equatable, Sendable {
    public let url: URL
    public let leadingFramesRemoved: Int64
    public let trailingFramesRemoved: Int64
    public let permissionNotice: String?

    public init(url: URL, leadingFramesRemoved: Int64 = 0, trailingFramesRemoved: Int64 = 0,
                permissionNotice: String? = nil) {
        self.url = url
        self.leadingFramesRemoved = leadingFramesRemoved
        self.trailingFramesRemoved = trailingFramesRemoved
        self.permissionNotice = permissionNotice
    }
}

/// The host serializes configuration, start, live reads and finish. Device setup
/// and file finalization may block and should run off the UI thread.
public protocol CaptureSourceProvider: AnyObject {
    var isRecording: Bool { get }
    var baselineLatencyFrames: Int64 { get }
    func startRecording(to url: URL) throws
    func stopRecording() throws

    func availableTargets() throws -> [CaptureTarget]
    func selectTarget(_ target: CaptureTarget) throws
    var autoTrimSilence: Bool { get set }
    var captureStatus: CaptureStatus { get }
    func finishCapture(at url: URL) throws -> CaptureResult
    @MainActor func openSettings()
}

/// A fixed input, such as the graph's microphone, needs no target picker or postprocessing.
public extension CaptureSourceProvider {
    func availableTargets() throws -> [CaptureTarget] { [] }
    func selectTarget(_ target: CaptureTarget) throws { throw AudioError.inputUnavailable }
    var autoTrimSilence: Bool {
        get { false }
        set {}
    }
    var captureStatus: CaptureStatus { CaptureStatus() }
    func finishCapture(at url: URL) throws -> CaptureResult {
        try stopRecording()
        return CaptureResult(url: url)
    }
    @MainActor func openSettings() {}
}
