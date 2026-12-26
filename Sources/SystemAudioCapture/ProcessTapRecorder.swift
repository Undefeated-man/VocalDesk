import AVFoundation
import AudioToolbox
import CoreAudio
import Synchronization
import VocalDeskCore

/// Single writer on the converter queue. UI reads only the published atomic values.
final class CaptureLevels: Sendable {
    static let guidance = "请确认音源正在播放，并在“系统设置 → 隐私与安全性 → 仅系统音频录制”中允许 VocalDesk 录制。"
    private let threshold: Int
    private let initialZeros = Atomic<Int>(0)
    private let peakBits = Atomic<UInt32>(0)
    let outputChanged = Atomic<Bool>(false)
    let invalidLayout = Atomic<Bool>(false)

    init(sampleRate: Double) {
        threshold = Int(sampleRate * 1.2)
    }

    func observe(peak: Float, frames: Int) {
        peakBits.store(peak.bitPattern, ordering: .relaxed)
        let count = initialZeros.load(ordering: .relaxed)
        if count >= 0 {
            // Once a nonzero sample arrived, later musical pauses are not a permission failure.
            initialZeros.store(peak == 0 ? count + frames : -1, ordering: .relaxed)
        }
    }

    var peak: Float { Float(bitPattern: peakBits.load(ordering: .relaxed)) }
    var notice: String? { initialZeros.load(ordering: .relaxed) > threshold ? Self.guidance : nil }
}

/// One instance per take. Control calls are serialized by the host, including
/// rollback of a partial start. HAL callbacks retain only the sink and flags.
final class ProcessTapRecorder {
    private let system = AudioObjectID(kAudioObjectSystemObject)
    private var outputProperty = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
        mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    private var listener: AudioObjectPropertyListenerBlock?
    private var tap = AudioObjectID(kAudioObjectUnknown)
    private var aggregate = AudioDeviceID(kAudioObjectUnknown)
    private var ioProc: AudioDeviceIOProcID?
    private var sink: RecordingSink?
    private var levels: CaptureLevels?
    private var started = false

    var status: CaptureStatus {
        guard let levels else { return CaptureStatus() }
        var interruption: String?
        if levels.outputChanged.load(ordering: .acquiring) {
            interruption = "输出设备已切换，录制已停止。"
        } else if levels.invalidLayout.load(ordering: .relaxed) {
            interruption = "音频通道已改变，录制已停止。"
        } else if sink?.failed == true {
            interruption = "音频写入中断。"
        }
        return CaptureStatus(peak: levels.peak, permissionNotice: levels.notice, interruption: interruption)
    }

    func start(_ entry: ProcessAudioScanner.Entry, to url: URL) throws {
        guard !started else { throw AudioError.alreadyRecording }
        do {
            guard let output = try AudioHardwareSystem.shared.defaultOutputDevice else { throw AudioError.outputUnavailable }
            let outputUID = try output.uid
            let description: CATapDescription
            if entry.target.id == ProcessAudioScanner.allSystemOutput.id {
                guard let selfProcessObjectID = try AudioHardwareSystem.shared.process(for: getpid())?.id,
                      selfProcessObjectID != kAudioObjectUnknown else {
                    throw CaptureFailure.cannotExcludeSelf
                }
                description = CATapDescription(stereoGlobalTapButExcludeProcesses: [selfProcessObjectID])
            } else {
                let processObjectIDs = entry.processObjectIDs
                guard !processObjectIDs.isEmpty else { throw CaptureFailure.targetUnavailable }
                description = CATapDescription(stereoMixdownOfProcesses: processObjectIDs)
            }
            description.name = "VocalDesk"
            description.uuid = UUID()
            description.isPrivate = true
            description.muteBehavior = .unmuted
            try check(AudioHardwareCreateProcessTap(description, &tap))

            let source = AudioHardwareTap(id: tap)
            let composition: [String: Any] = [
                kAudioAggregateDeviceNameKey: "VocalDesk",
                kAudioAggregateDeviceUIDKey: "com.vocaldesk.capture.\(UUID())",
                kAudioAggregateDeviceIsPrivateKey: true,
                kAudioAggregateDeviceIsStackedKey: false,
                kAudioAggregateDeviceMainSubDeviceKey: outputUID,
                kAudioAggregateDeviceSubDeviceListKey: [
                    [kAudioSubDeviceUIDKey: outputUID, kAudioSubDeviceInputChannelsKey: 0] as [String: Any]
                ],
                kAudioAggregateDeviceTapAutoStartKey: true,
                kAudioAggregateDeviceTapListKey: [
                    [kAudioSubTapUIDKey: try source.uid, kAudioSubTapDriftCompensationKey: true] as [String: Any]
                ]
            ]
            try check(AudioHardwareCreateAggregateDevice(composition as CFDictionary, &aggregate))
            let device = AudioHardwareDevice(id: aggregate)
            let stream = try source.format
            let rate = try device.nominalSampleRate
            guard stream.mFormatID == kAudioFormatLinearPCM, stream.mChannelsPerFrame == 2,
                  stream.mFormatFlags & kAudioFormatFlagIsFloat != 0, stream.mBitsPerChannel == 32,
                  rate.isFinite, rate > 0 else { throw AudioError.unsupportedFormat }

            // The tap is the last input of the aggregate. Never read earlier inputs
            // from a full-duplex output device, even if the driver exposes them.
            let inputs = try device.inputStreamConfiguration.map(\.mNumberChannels)
            let interleaved = inputs.last == 2
            guard interleaved || inputs.suffix(2) == [1, 1],
                  let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate,
                                             channels: 2, interleaved: interleaved) else {
                throw AudioError.unsupportedFormat
            }
            let levels = CaptureLevels(sampleRate: rate)
            self.levels = levels
            let writer = try RecordingSink(format: format, url: url) { peak, frames in
                levels.observe(peak: max(peak.left, peak.right), frames: frames)
            }
            sink = writer
            let outputID = output.id
            let changed: AudioObjectPropertyListenerBlock = { _, _ in
                if (try? AudioHardwareSystem.shared.defaultOutputDevice?.id) != outputID {
                    levels.outputChanged.store(true, ordering: .releasing)
                }
            }
            try check(AudioObjectAddPropertyListenerBlock(system, &outputProperty, .main, changed))
            listener = changed
            guard try AudioHardwareSystem.shared.defaultOutputDevice?.id == outputID else {
                throw AudioError.outputUnavailable
            }
            let inputCount = inputs.count
            let first = inputCount - (interleaved ? 1 : 2)
            let bytesPerFrame = (interleaved ? 2 : 1) * MemoryLayout<Float>.stride
            try check(AudioDeviceCreateIOProcIDWithBlock(&ioProc, aggregate, nil) { _, input, _, _, _ in
                guard !levels.outputChanged.load(ordering: .acquiring) else { return }
                let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
                guard buffers.count == inputCount else {
                    levels.invalidLayout.store(true, ordering: .relaxed)
                    return
                }
                let frames = Int(buffers[first].mDataByteSize) / bytesPerFrame
                writer.receive(input, frames: frames, firstBuffer: first)
            })
            guard let ioProc else { throw AudioError.outputUnavailable }
            try check(AudioDeviceStart(aggregate, ioProc))
            started = true
        } catch {
            try? stop()
            throw error
        }
    }

    private func check(_ status: OSStatus) throws {
        guard status == noErr else { throw CaptureFailure.hardware(status) }
    }

    func stop() throws {
        if let listener {
            AudioObjectRemovePropertyListenerBlock(system, &outputProperty, .main, listener)
            self.listener = nil
        }
        if let ioProc {
            if started { AudioDeviceStop(aggregate, ioProc) }
            started = false
            AudioDeviceDestroyIOProcID(aggregate, ioProc)
            self.ioProc = nil
        }
        if aggregate != kAudioObjectUnknown {
            AudioHardwareDestroyAggregateDevice(aggregate)
            aggregate = kAudioObjectUnknown
        }
        if tap != kAudioObjectUnknown {
            AudioHardwareDestroyProcessTap(tap)
            tap = kAudioObjectUnknown
        }
        let writer = sink
        sink = nil
        try writer?.finish()
    }

    deinit { try? stop() }
}
