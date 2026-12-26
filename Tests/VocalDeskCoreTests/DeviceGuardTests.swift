import CoreAudio
import Testing
import VocalDeskCore

private let builtIn = AudioDeviceInfo(id: 1, uid: "builtin", name: "MacBook Microphone",
                                      transportType: kAudioDeviceTransportTypeBuiltIn,
                                      inputChannels: 1, outputChannels: 0)
private let usb = AudioDeviceInfo(id: 2, uid: "usb", name: "USB Interface", transportType: kAudioDeviceTransportTypeUSB,
                                  inputChannels: 2, outputChannels: 2)
private let podsMic = AudioDeviceInfo(id: 3, uid: "pod-mic", name: "AirPods Mic",
                                     transportType: kAudioDeviceTransportTypeBluetooth,
                                     inputChannels: 1, outputChannels: 0)

@Test(arguments: [kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE,
                  DeviceGuard.bluetoothA2DP, 0x41324450])
func bluetoothDoesNotOpenHeadsetMicrophone(_ transport: UInt32) {
    let pods = AudioDeviceInfo(id: 4, uid: "pods", name: "AirPods", transportType: transport,
                               inputChannels: 0, outputChannels: 2)
    let route = DeviceGuard.select(devices: [podsMic, pods, builtIn], inputID: podsMic.id, outputID: pods.id,
                                   monitoringRequested: true)
    #expect(route.input == builtIn)
    #expect(route.output == pods)
    #expect(!route.allowsMonitoring && !route.isMonitoringEnabled)
    #expect(route.advisories == [.bluetoothOutputHighLatency])

    let alternative = DeviceGuard.select(devices: [podsMic, pods, usb], inputID: podsMic.id, outputID: pods.id)
    #expect(alternative.input == usb)
    let unsafe = DeviceGuard.select(devices: [podsMic, pods], inputID: podsMic.id, outputID: pods.id)
    #expect(unsafe.input == nil)
}

@Test func wiredAllowsExplicitMonitoringOnly() {
    let devices = [builtIn, usb, podsMic]
    let route = DeviceGuard.select(devices: devices, inputID: builtIn.id, outputID: usb.id)
    #expect(route.allowsMonitoring && !route.isMonitoringEnabled)
    let enabled = DeviceGuard.select(devices: devices, inputID: usb.id, outputID: usb.id, monitoringRequested: true)
    #expect(enabled.isMonitoringEnabled)
    #expect(enabled.advisories.isEmpty)
    let disconnected = DeviceGuard.select(devices: devices, inputID: podsMic.id, outputID: 99, monitoringRequested: true)
    #expect(!disconnected.isMonitoringEnabled && disconnected.input != podsMic)
}
