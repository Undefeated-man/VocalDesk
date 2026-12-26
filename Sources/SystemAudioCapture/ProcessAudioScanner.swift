import AppKit
import CoreAudio
import VocalDeskCore

struct ProcessAudioScanner {
    static let allSystemOutput = CaptureTarget(id: "allSystemOutput", displayName: "全部系统输出",
                                               isActive: false, detail: "不含 VocalDesk")

    struct Entry {
        let target: CaptureTarget
        let processObjectIDs: [AudioObjectID]
    }

    struct Application {
        let pid: pid_t
        let bundleID: String
        let name: String
        let path: String?
    }

    struct Process {
        let objectID: AudioObjectID
        let pid: pid_t
        let bundleID: String?
        let path: String?
        let active: Bool
    }

    func scan() -> [Entry] {
        let apps = NSWorkspace.shared.runningApplications.compactMap { app -> Application? in
            guard let id = app.bundleIdentifier, let name = app.localizedName, !app.isTerminated else { return nil }
            return Application(pid: app.processIdentifier, bundleID: id, name: name, path: app.bundleURL?.path)
        }
        let processes = processIDs().compactMap { id -> Process? in
            guard let pid = integer(id, kAudioProcessPropertyPID), pid > 0, pid != getpid() else { return nil }
            let app = apps.first { $0.pid == pid }
            var path = app?.path
            if path == nil {
                var bytes = [CChar](repeating: 0, count: 4096)
                if proc_pidpath(pid, &bytes, UInt32(bytes.count)) > 0 { path = String(cString: bytes) }
            }
            return Process(objectID: id, pid: pid, bundleID: bundleID(id) ?? app?.bundleID, path: path,
                           active: integer(id, kAudioProcessPropertyIsRunningOutput) == 1)
        }
        return Self.group(processes, apps: apps, excluding: getpid())
    }

    /// Prefer the enclosing app bundle over a nested helper's own identifier.
    /// Some audio services have no UI or use a distinct executable outside the app.
    static func group(_ processes: [Process], apps: [Application], excluding ownPID: pid_t) -> [Entry] {
        var groups: [String: (name: String, active: Bool, ids: [AudioObjectID])] = [:]
        for process in processes where process.pid != ownPID {
            let enclosing = apps.filter { app in
                guard let root = app.path, root.hasSuffix(".app"), let path = process.path else { return false }
                return path.hasPrefix(root + "/")
            }.min { ($0.path?.count ?? 0) < ($1.path?.count ?? 0) }
            let id = process.bundleID?.lowercased() ?? ""
            let owner = enclosing ?? apps.filter { app in
                let prefix = app.bundleID.lowercased()
                return id == prefix || id.hasPrefix(prefix + ".") || id == prefix + "helper"
            }.min { $0.bundleID.count < $1.bundleID.count } ?? apps.first { $0.pid == process.pid }
            guard owner?.pid != ownPID else { continue }
            let key = owner?.bundleID.lowercased() ?? (id.isEmpty ? "pid:\(process.pid)" : id)
            guard let name = owner?.name ?? process.path.map({ URL(fileURLWithPath: $0).lastPathComponent })
                    ?? process.bundleID, !name.isEmpty else { continue }
            var group = groups[key] ?? (name, false, [])
            group.active = group.active || process.active
            group.ids.append(process.objectID)
            groups[key] = group
        }
        var result = groups.map { key, group in
            Entry(target: CaptureTarget(id: key, displayName: group.name, isActive: group.active,
                                        detail: group.active ? "正在出声" : "未在播放"),
                  processObjectIDs: group.ids)
        }
        result.sort {
            if $0.target.isActive != $1.target.isActive { return $0.target.isActive }
            return $0.target.displayName.localizedStandardCompare($1.target.displayName) == .orderedAscending
        }
        result.insert(Entry(target: allSystemOutput, processObjectIDs: []),
                      at: result.firstIndex { !$0.target.isActive } ?? result.count)
        return result
    }

    private func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                   mElement: kAudioObjectPropertyElementMain)
    }

    private func processIDs() -> [AudioObjectID] {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var property = address(kAudioHardwarePropertyProcessObjectList)
        // Processes can appear between the size query and the read.
        for _ in 0..<2 {
            var size: UInt32 = 0
            let stride = MemoryLayout<AudioObjectID>.stride
            guard AudioObjectGetPropertyDataSize(system, &property, 0, nil, &size) == noErr,
                  size > 0, Int(size) % stride == 0 else { return [] }
            var ids = [AudioObjectID](repeating: 0, count: Int(size) / stride)
            let status = ids.withUnsafeMutableBytes {
                AudioObjectGetPropertyData(system, &property, 0, nil, &size, $0.baseAddress!)
            }
            if status == noErr { return Array(ids.prefix(Int(size) / stride)) }
        }
        return []
    }

    private func integer(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> Int32? {
        var property = address(selector)
        var value: Int32 = 0
        var size = UInt32(MemoryLayout.size(ofValue: value))
        guard AudioObjectGetPropertyData(id, &property, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }

    private func bundleID(_ id: AudioObjectID) -> String? {
        var property = address(kAudioProcessPropertyBundleID)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout.size(ofValue: value))
        guard AudioObjectGetPropertyData(id, &property, 0, nil, &size, &value) == noErr,
              let result = value?.takeRetainedValue() else { return nil }
        return result as String
    }
}
