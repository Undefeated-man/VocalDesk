import Darwin
import Foundation

/// Hold an advisory lock on the directory itself while this process uses it.
/// A second running copy of the app must not clean up an active recording.
final class ScratchLease {
    private let descriptor: Int32

    init?(_ folder: URL) {
        let fd = open(folder.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { close(fd); return nil }
        descriptor = fd
    }

    deinit { close(descriptor) }
}

enum ScratchCache {
    struct Result: Sendable {
        var bytes: Int64 = 0
        var removed = 0
        var failed = 0
    }

    static func scan(current: URL, olderThan cutoff: Date?) -> Result {
        let fm = FileManager.default
        let prefix = "VocalDesk-"
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .contentModificationDateKey]
        var result = Result()
        guard let folders = try? fm.contentsOfDirectory(at: current.deletingLastPathComponent(),
                                                       includingPropertiesForKeys: Array(keys)) else {
            result.failed += 1
            return result
        }
        for folder in folders {
            let name = folder.lastPathComponent
            guard name.hasPrefix(prefix), UUID(uuidString: String(name.dropFirst(prefix.count))) != nil,
                  let values = try? folder.resourceValues(forKeys: keys),
                  values.isDirectory == true, values.isSymbolicLink == false else { continue }

            if let cutoff, name != current.lastPathComponent,
               let modified = values.contentModificationDate, modified <= cutoff,
               let lease = ScratchLease(folder) {
                do {
                    try withExtendedLifetime(lease) { try fm.removeItem(at: folder) }
                    result.removed += 1
                    continue
                } catch { result.failed += 1 }
            }
            guard let files = fm.enumerator(at: folder, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey],
                                             options: [.skipsHiddenFiles]) else { continue }
            for case let url as URL in files {
                if let info = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
                   info.isRegularFile == true {
                    result.bytes += Int64(info.fileSize ?? 0)
                }
            }
        }
        return result
    }
}

extension WorkspaceViewModel {
    func prepareScratch() throws {
        if scratchLease != nil { return }
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        guard let lease = ScratchLease(scratch) else { throw CocoaError(.fileWriteUnknown) }
        scratchLease = lease
    }

    @discardableResult
    func refreshTempCacheSize() -> Task<Void, Never> {
        scanCache(cutoff: nil, manual: false)
    }

    @discardableResult
    func cleanupExpiredScratch(forceAllInactive: Bool = false) -> Task<Void, Never> {
        let hours = max(1, tempCacheRetention.rawValue)
        let cutoff = forceAllInactive ? Date.distantFuture : Date().addingTimeInterval(-Double(hours) * 3600)
        return scanCache(cutoff: cutoff, manual: forceAllInactive)
    }

    private func scanCache(cutoff: Date?, manual: Bool) -> Task<Void, Never> {
        if let cacheTask, cutoff == nil || cleaningCache { return cacheTask }
        let previous = cacheTask
        let folder = scratch
        cleaningCache = cutoff != nil
        let task = Task { [self] in
            await previous?.value
            let result = await Task.detached(priority: .utility) {
                ScratchCache.scan(current: folder, olderThan: cutoff)
            }.value
            let mb = Double(result.bytes) / 1_048_576
            tempCacheSizeText = mb < 0.05 ? "0 MB" : String(format: "%.1f MB", mb)
            if manual {
                message = result.failed > 0 ? "有 \(result.failed) 处缓存未能清理" :
                    result.removed > 0 ? "已清理 \(result.removed) 组未保存的临时录音缓存" : "当前没有多余的临时缓存"
            }
            if cutoff != nil || !cleaningCache {
                cleaningCache = false
                cacheTask = nil
            }
        }
        cacheTask = task
        return task
    }

    func cleanupCurrentScratchOnExit() {
        if tempCacheRetention == .onQuit {
            try? FileManager.default.removeItem(at: scratch)
        }
        scratchLease = nil
    }
}
