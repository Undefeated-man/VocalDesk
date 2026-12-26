import AppKit
import SwiftUI
import UniformTypeIdentifiers
import VocalDeskCore

extension UTType {
    static let vocalDeskProject = UTType(exportedAs: "com.vocaldesk.project", conformingTo: .package)
}

extension ExportFormat {
    var contentType: UTType {
        switch self {
        case .wav: return .wav
        case .m4a:
            // The generic MPEG-4 audio type can make NSSavePanel append ".mp4".
            return UTType(filenameExtension: rawValue, conformingTo: .audio) ?? .mpeg4Audio
        }
    }
}

extension WorkspaceViewModel {
    static let audioExtensions = ["wav", "mp3", "m4a", "aiff", "aif"]

    /// Keep disk I/O, conversion, waveform generation and offline rendering off
    /// the UI thread. Lock edits until the result is committed to this document.
    func runIO<T: Sendable>(_ label: String, work: @escaping @Sendable () throws -> T,
                            completion: @escaping (T) -> Void) {
        guard busy == nil else { return }
        busy = label
        Task {
            do {
                let result = try await Task.detached(priority: .userInitiated, operation: work).value
                busy = nil
                completion(result)
            } catch {
                busy = nil
                report(error)
            }
        }
    }

    func chooseAudio(for id: UUID? = nil) {
        guard canEdit else { return }
        let panel = NSOpenPanel()
        panel.title = "导入音频"
        panel.allowedContentTypes = Self.audioExtensions.compactMap { UTType(filenameExtension: $0) }
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        importAudio(panel.urls, to: id ?? selectedTrackID, at: playhead)
    }

    @discardableResult
    func importAudio(_ urls: [URL], to id: UUID?, at frame: Int64) -> Bool {
        guard canEdit, !urls.isEmpty else { return false }
        guard urls.allSatisfy({ $0.isFileURL && Self.audioExtensions.contains($0.pathExtension.lowercased()) }) else {
            problem = "请选择 WAV、MP3、M4A 或 AIFF 音频文件。"
            return false
        }
        let folder = scratch.appendingPathComponent(UUID().uuidString)
        runIO("正在导入音频") {
            defer { try? FileManager.default.removeItem(at: folder) }
            return try urls.map { try AudioImporter().importAudio(from: $0, into: folder) }
        } completion: { [self] audio in
            let target = id.flatMap(track) ?? Track(name: "伴奏", role: .backing)
            var next = max(0, frame - target.latencyOffsetFrames)
            let clips = audio.map { item in
                sources[item.asset.id] = item.buffer
                waveforms[item.asset.id] = item.waveform
                defer { next += item.asset.frameCount }
                return Clip(sourceID: item.asset.id, name: item.asset.originalName,
                            lengthFrames: item.asset.frameCount, timelineStartFrame: next)
            }
            edit { project in
                if !project.tracks.contains(where: { $0.id == target.id }) { project.tracks.append(target) }
                if let i = project.tracks.firstIndex(where: { $0.id == target.id }) {
                    project.tracks[i].clips += clips
                    project.assets += audio.map(\.asset)
                }
            }
            select(target.id, clip: clips.first?.id)
        }
        return true
    }

    func mergeClips() {
        guard canMerge, let track = selectedTrack else { return }
        guard track.clips.allSatisfy({ sources[$0.sourceID] != nil }) else {
            problem = "这条轨道缺少音频，无法合并。"
            return
        }
        let plan = snapshot
        let folder = scratch.appendingPathComponent(UUID().uuidString)
        runIO("正在合并片段") {
            defer { try? FileManager.default.removeItem(at: folder) }
            return try OfflineExporter().bounceTrack(id: track.id, snapshot: plan, into: folder, includeEffects: false)
        } completion: { [self] bounce in
            var asset = bounce.audio.asset
            asset.cachedFileName = asset.id.uuidString + ".caf"
            sources[asset.id] = bounce.audio.buffer
            waveforms[asset.id] = bounce.audio.waveform
            edit { project in
                guard let i = project.tracks.firstIndex(where: { $0.id == track.id }) else { return }
                project.assets.append(asset)
                project.tracks[i].clips = [bounce.clip]
                project.removeUnusedAssets()
            }
            select(track.id, clip: bounce.clip.id)
        }
    }

    func exportMix() {
        guard canEdit else { return }
        let plan = snapshot
        guard plan.endFrame > 0 else { problem = "请先录制或导入音频。"; return }
        guard project.tracks.flatMap(\.clips).allSatisfy({ sources[$0.sourceID] != nil }) else {
            problem = "工程缺少音频，请先恢复或移除缺失的片段。"
            return
        }
        let panel = NSSavePanel()
        panel.title = "导出混音"
        panel.prompt = "导出"
        panel.allowedContentTypes = [ExportFormat.wav.contentType]
        panel.nameFieldStringValue = documentName + ".wav"
        panel.isExtensionHidden = false
        var selected = ExportFormat.wav
        let options = NSHostingView(rootView: ExportOptionsView { [weak panel] format in
            guard let panel else { return }
            let name = panel.nameFieldStringValue
            selected = format
            panel.allowedContentTypes = [format.contentType]
            panel.nameFieldStringValue = Self.exportName(name, format: format)
        })
        options.frame.size = options.fittingSize
        panel.accessoryView = options
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let format = selected
        runIO("正在导出 \(format.rawValue.uppercased())") {
            try OfflineExporter().export(snapshot: plan, to: url, format: format)
        } completion: { [self] _ in
            message = "已导出 \(url.lastPathComponent)"
        }
    }

    static func exportName(_ name: String, format: ExportFormat) -> String {
        let file = name as NSString
        let base = ExportFormat(rawValue: file.pathExtension.lowercased()) == nil ? name : file.deletingPathExtension
        return base + "." + format.rawValue
    }

    private func saveDestination(asCopy: Bool) -> URL? {
        if !asCopy, let documentURL { return documentURL }
        let panel = NSSavePanel()
        panel.title = "保存工程"
        panel.nameFieldStringValue = documentName + ".vocaldesk"
        panel.allowedContentTypes = [.vocalDeskProject]
        panel.canCreateDirectories = true
        return panel.runModal() == .OK ? panel.url : nil
    }

    func save(asCopy: Bool = false) {
        guard canEdit, let destination = saveDestination(asCopy: asCopy) else { return }
        let current = project
        let buffers = sources
        runIO("正在保存工程") {
            try ProjectPersistence().save(current, sources: buffers, to: destination)
        } completion: { [self] saved in
            documentURL = destination
            savedProject = saved
            message = "已保存 \(destination.lastPathComponent)"
        }
    }

    /// Sheet dismissal, quit and replacing this single workspace must not race a take or save.
    func confirmReplacement() -> Bool {
        guard canEdit else { NSSound.beep(); return false }
        guard isDirty else { return true }
        let alert = NSAlert()
        alert.messageText = "保存“\(documentName)”的修改？"
        alert.informativeText = "未保存的录音和编辑会丢失。"
        alert.addButton(withTitle: "保存")
        alert.addButton(withTitle: "取消")
        alert.addButton(withTitle: "不保存").hasDestructiveAction = true
        switch alert.runModal() {
        case .alertThirdButtonReturn: return true
        case .alertFirstButtonReturn:
            guard let url = saveDestination(asCopy: false) else { return false }
            do {
                savedProject = try ProjectPersistence().save(project, sources: sources, to: url)
                documentURL = url
                return true
            } catch { report(error); return false }
        default: return false
        }
    }

    func newProject() {
        guard confirmReplacement() else { return }
        reset(to: .makeDefaultVocalStudio(), url: nil)
    }

    func chooseProject() {
        guard canEdit else { return }
        let panel = NSOpenPanel()
        panel.title = "打开工程"
        panel.allowedContentTypes = [.vocalDeskProject]
        panel.treatsFilePackagesAsDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        openProject(url)
    }

    func openProject(_ url: URL) {
        guard confirmReplacement() else { return }
        runIO("正在打开工程") {
            let loaded = try ProjectPersistence().load(from: url)
            try loaded.project.validateTimeline()
            return loaded
        } completion: { [self] loaded in
            reset(to: loaded.project, url: url, buffers: loaded.sources, pyramids: loaded.waveforms)
            if !loaded.warnings.isEmpty {
                message = "有 \(loaded.warnings.count) 个音频文件缺失或损坏，相关片段将静音。"
            }
        }
    }
}

private struct ExportOptionsView: View {
    let select: (ExportFormat) -> Void
    @ViewState private var format = ExportFormat.wav

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("格式", selection: $format) {
                Text("WAV（无损）").tag(ExportFormat.wav)
                Text("M4A（AAC 分享版）").tag(ExportFormat.m4a)
            }
            .pickerStyle(.segmented)
            .tint(Studio.selectedSegment)
            .onChange(of: format) { _, value in select(value) }
            Text(format == .wav ? "48 kHz · 立体声 · 32 位浮点" : "48 kHz · 立体声 · 256 kbps")
                .monospacedDigit().foregroundStyle(Studio.secondary)
        }
        .font(Studio.body).frame(width: 350).padding(.vertical, 10)
    }
}

extension Project {
    /// Validate identifiers and ranges before using document data as view keys
    /// or converting coordinates to signed sample positions.
    func validateTimeline() throws {
        var trackIDs = Set<UUID>()
        var clipIDs = Set<UUID>()
        let lengths = Dictionary(uniqueKeysWithValues: assets.map { ($0.id, $0.frameCount) })
        for track in tracks {
            guard trackIDs.insert(track.id).inserted, abs(track.latencyOffsetMs) <= 200 else {
                throw ProjectPersistence.Failure.invalidPackage
            }
            for clip in track.clips {
                guard clipIDs.insert(clip.id).inserted, let length = lengths[clip.sourceID],
                      clip.timelineStartFrame >= 0, clip.timelineStartFrame < Int64.max / 4,
                      clip.lengthFrames > 0, clip.lengthFrames < Int64.max / 4,
                      clip.srcStartFrame >= 0, clip.srcStartFrame <= length - clip.lengthFrames else {
                    throw ProjectPersistence.Failure.invalidPackage
                }
            }
        }
    }
}
