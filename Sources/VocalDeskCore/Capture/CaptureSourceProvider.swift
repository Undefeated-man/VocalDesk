import Foundation

/// The host owns the capture permission workflow and the destination URL.
/// Positive latency means the take should be moved earlier by this many project frames.
public protocol CaptureSourceProvider: AnyObject {
    var isRecording: Bool { get }
    var baselineLatencyFrames: Int64 { get }
    func startRecording(to url: URL) throws
    func stopRecording() throws
}
