import AVFAudio
import CoreAudio
import Foundation

/// AVAudioEngine posts on an internal queue after stopping itself. Always
/// leave the notification callback before tearing down either engine.
final class DeviceChangeObserver {
    private let system = AudioObjectID(kAudioObjectSystemObject)
    private let listener: AudioObjectPropertyListenerBlock
    private var addresses: [AudioObjectPropertyAddress] = []
    private var token: NSObjectProtocol?

    init(changed: @escaping @MainActor @Sendable (AVAudioEngine?) -> Void) throws {
        listener = { _, _ in
            DispatchQueue.main.async { changed(nil) }
        }
        for selector in [kAudioHardwarePropertyDefaultInputDevice, kAudioHardwarePropertyDefaultOutputDevice] {
            var address = AudioObjectPropertyAddress(
                mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            let status = AudioObjectAddPropertyListenerBlock(system, &address, .main, listener)
            guard status == noErr else { throw AudioError.deviceProperty(status) }
            addresses.append(address)
        }
        token = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: nil, queue: nil
        ) { note in
            guard let engine = note.object as? AVAudioEngine else { return }
            DispatchQueue.main.async { changed(engine) }
        }
    }

    deinit {
        if let token { NotificationCenter.default.removeObserver(token) }
        for var address in addresses {
            AudioObjectRemovePropertyListenerBlock(system, &address, .main, listener)
        }
    }
}
