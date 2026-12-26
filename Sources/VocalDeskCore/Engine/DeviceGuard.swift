import CoreAudio
import Foundation

public struct AudioDeviceInfo: Identifiable, Equatable, Sendable {
    public let id: AudioDeviceID
    public let uid: String
    public let name: String
    public let transportType: UInt32
    public let inputChannels: Int
    public let outputChannels: Int

    public init(
        id: AudioDeviceID, uid: String, name: String, transportType: UInt32,
        inputChannels: Int, outputChannels: Int
    ) {
        self.id = id
        self.uid = uid
        self.name = name
        self.transportType = transportType
        self.inputChannels = inputChannels
        self.outputChannels = outputChannels
    }

    public var isBluetooth: Bool {
        switch transportType {
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE,
             DeviceGuard.bluetoothA2DP, 0x41324450: // 'A2DP'
            return true
        default:
            return false
        }
    }

    fileprivate var isWired: Bool {
        switch transportType {
        case kAudioDeviceTransportTypeBuiltIn, kAudioDeviceTransportTypeUSB, kAudioDeviceTransportTypePCI,
             kAudioDeviceTransportTypeThunderbolt, kAudioDeviceTransportTypeFireWire,
             kAudioDeviceTransportTypeHDMI, kAudioDeviceTransportTypeDisplayPort,
             kAudioDeviceTransportTypeContinuityCaptureWired:
            return true
        default:
            return false
        }
    }
}

public enum DeviceAdvisory: Equatable, Sendable {
    case bluetoothOutputHighLatency

    public var message: String {
        switch self {
        case .bluetoothOutputHighLatency:
            return "蓝牙耳机播放延迟较高。请用内建或 USB 麦克风录音。实时监听请改用有线耳机。"
        }
    }
}

public struct DeviceSelection: Equatable, Sendable {
    public let input: AudioDeviceInfo?
    public let output: AudioDeviceInfo?
    public let allowsMonitoring: Bool
    public let isMonitoringEnabled: Bool
    public let advisories: [DeviceAdvisory]
}

public enum DeviceGuard {
    // CoreAudio's macOS SDK declares 'blue' and 'blea', but no separate
    // BluetoothA2DP transport. Also accept an explicit 'a2dp' FourCC.
    public static let bluetoothA2DP: UInt32 = 0x61326470

    public static func devices() throws -> [AudioDeviceInfo] {
        try AudioHardwareSystem.shared.devices.compactMap { device in
            // A device may disappear mid-enumeration or have only one direction.
            guard let uid = try? device.uid, let name = try? device.name,
                  let transport = try? device.transportType else { return nil }
            let inputs = (try? device.inputStreamConfiguration) ?? []
            let outputs = (try? device.outputStreamConfiguration) ?? []
            return AudioDeviceInfo(
                id: device.id, uid: uid, name: name, transportType: transport,
                inputChannels: inputs.reduce(0) { $0 + Int($1.mNumberChannels) },
                outputChannels: outputs.reduce(0) { $0 + Int($1.mNumberChannels) })
        }
    }

    public static func current(
        inputID: AudioDeviceID? = nil, outputID: AudioDeviceID? = nil, monitoringRequested: Bool = false
    ) throws -> DeviceSelection {
        let system = AudioHardwareSystem.shared
        let input = try inputID ?? system.defaultInputDevice?.id
        let output = try outputID ?? system.defaultOutputDevice?.id
        return try select(devices: devices(), inputID: input, outputID: output,
                          monitoringRequested: monitoringRequested)
    }

    /// Pure policy. A missing safe mic stays nil: never fall through to the
    /// system default (which may put a Bluetooth headset into hands-free mode).
    public static func select(
        devices: [AudioDeviceInfo], inputID: AudioDeviceID? = nil, outputID: AudioDeviceID?,
        monitoringRequested: Bool = false
    ) -> DeviceSelection {
        let output = devices.first { $0.id == outputID && $0.outputChannels > 0 }
        let inputs = devices.filter { $0.inputChannels > 0 }
        let preferred = inputs.first { $0.id == inputID }
        let bluetooth = output?.isBluetooth == true
        let input: AudioDeviceInfo?
        if let preferred, preferred.isWired || (output != nil && !bluetooth) {
            input = preferred
        } else {
            input = inputs.first { $0.transportType == kAudioDeviceTransportTypeBuiltIn }
                ?? inputs.first { $0.transportType == kAudioDeviceTransportTypeUSB }
                ?? inputs.first { $0.isWired }
        }
        let allows = output?.isWired == true && input != nil
        return DeviceSelection(input: input, output: output, allowsMonitoring: allows,
                               isMonitoringEnabled: allows && monitoringRequested,
                               advisories: bluetooth ? [.bluetoothOutputHighLatency] : [])
    }
}
