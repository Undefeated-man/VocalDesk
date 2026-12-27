import Foundation

extension WorkspaceViewModel {
    struct ExportProgressState: Equatable {
        enum Phase: Equatable {
            case running
            case completed(outputURL: URL, isDirectory: Bool, fileSizeBytes: Int64?)
        }

        let id = UUID()
        let startedAt = Date()
        let title: String
        let fileName: String
        let isDirectory: Bool
        var detail: String
        var fraction = 0.0
        var phase: Phase = .running
        var finishedAt: Date?

        var fileExtension: String {
            let ext = (fileName as NSString).pathExtension
            return isDirectory || ext.isEmpty ? "" : "." + ext
        }
        var fileStem: String { String(fileName.dropLast(fileExtension.count)) }
        var isCompleted: Bool { phase != .running }
        var percent: Int { isCompleted ? 100 : min(99, Int((fraction * 100).rounded())) }
    }

    typealias ExportUpdate = @Sendable (Double, String) -> Void

    func runExport(_ title: String, to url: URL, isDirectory: Bool = false, detail: String,
                   work: @escaping @Sendable (@escaping ExportUpdate) throws -> String) {
        guard busy == nil, exportProgress == nil else { return }
        let start = ExportProgressState(title: title, fileName: url.lastPathComponent,
                                        isDirectory: isDirectory, detail: detail)
        exportProgress = start
        let update: ExportUpdate = { [weak self] fraction, stage in
            // The worker may finish (or fail) before its queued callbacks reach the main actor.
            Task { @MainActor [weak self] in
                guard let self, var current = self.exportProgress, current.id == start.id,
                      current.phase == .running, fraction >= current.fraction, fraction < 1 else { return }
                current.fraction = fraction
                current.detail = stage
                self.exportProgress = current
            }
        }
        runIO(title) {
            let message = try work(update)
            let bytes = isDirectory ? nil : try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize
            return (message, bytes)
        } completion: { [self] message, bytes in
            var completed = start
            completed.fraction = 1
            completed.finishedAt = Date()
            completed.phase = .completed(outputURL: url, isDirectory: isDirectory, fileSizeBytes: bytes.map(Int64.init))
            let folder = isDirectory ? url : url.deletingLastPathComponent()
            completed.detail = "已保存到 " + (folder.path as NSString).abbreviatingWithTildeInPath
            exportProgress = completed
            videoCoverEditor = nil
            self.message = message
        }
    }

    func openExportedOutput() {
        guard case .completed(let url, _, _) = exportProgress?.phase else { return }
        if !openOutput(url) { exportProgress?.detail = "无法打开，请在访达中查看" }
    }

    func revealExportedOutput() {
        guard case .completed(let url, _, _) = exportProgress?.phase else { return }
        revealOutput(url)
    }

    func dismissExportProgress() {
        guard exportProgress?.isCompleted == true else { return }
        exportProgress = nil
    }
}
