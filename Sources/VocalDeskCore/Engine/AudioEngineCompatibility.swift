import AVFAudio

// The macOS 26 SDK ships AVFAudio 743. It cannot type-check the newer
// throwing overloads even inside a runtime availability check.
extension AVAudioEngine {
    func connectProject(_ source: AVAudioNode, to destination: AVAudioNode,
                        format: AVAudioFormat = ProjectPCM.format) throws {
        #if canImport(AVFAudio, _version: 750)
        if #available(macOS 27, *) {
            return try connectNode(source, to: destination, format: format)
        }
        #endif
        connect(source, to: destination, format: format)
    }

    func connectProject(_ source: AVAudioNode, to paths: [AVAudioConnectionPoint]) throws {
        #if canImport(AVFAudio, _version: 750)
        if #available(macOS 27, *) {
            return try connectNode(source, to: paths, fromBus: 0, format: ProjectPCM.format)
        }
        #endif
        connect(source, to: paths, fromBus: 0, format: ProjectPCM.format)
    }
}

extension AVAudioNode {
    func installProjectTap(format: AVAudioFormat?,
                           receive: @escaping @Sendable (UnsafePointer<AudioBufferList>, Int, AVAudioTime) -> Void) throws {
        #if canImport(AVFAudio, _version: 750)
        if #available(macOS 27, *) {
            return try installAudioTap(onBus: 0, bufferSize: 1024, format: format) { buffer, time in
                buffer.withUnsafeAudioBufferList { receive($0, buffer.frameLength, time) }
            }
        }
        #endif
        installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, time in
            receive(buffer.audioBufferList, Int(buffer.frameLength), time)
        }
    }
}
