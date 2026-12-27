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
    @discardableResult
    func runIO<T: Sendable>(_ label: String, work: @escaping @Sendable () async throws -> T,
                            completion: @escaping (T) -> Void) -> Task<Bool, Never>? {
        guard busy == nil else { return nil }
        busy = label
        return Task {
            do {
                let result = try await Task.detached(priority: .userInitiated, operation: work).value
                busy = nil
                completion(result)
                return true
            } catch {
                busy = nil
                if exportProgress?.phase == .running {
                    exportProgress = nil
                    if error is CancellationError { return false }
                }
                report(error)
                return false
            }
        }
    }

    func chooseAudio(for id: UUID? = nil) {
        guard canEdit, commitBeforeCommand({ self.chooseAudio(for: id) }) else { return }
        let target = id ?? selectedTrackID
        let frame = playhead
        panels.request(.audio) { [self] reply in
            guard case .files(let urls) = reply else { return }
            importAudio(urls, to: target, at: frame)
        }
    }

    @discardableResult
    func importAudio(_ urls: [URL], to id: UUID?, at frame: Int64) -> Bool {
        guard canEdit, !urls.isEmpty else { return false }
        guard urls.allSatisfy({ $0.isFileURL && Self.audioExtensions.contains($0.pathExtension.lowercased()) }) else {
            problem = "请选择 WAV、MP3、M4A 或 AIFF 音频文件。"
            return false
        }
        do { try prepareScratch() } catch { report(error); return false }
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
        let current = project
        let buffers = sources
        do { try prepareScratch() } catch { report(error); return }
        let folder = scratch.appendingPathComponent(UUID().uuidString)
        runIO("正在合并片段") {
            defer { try? FileManager.default.removeItem(at: folder) }
            let plan = RenderSnapshot(project: current, sources: buffers)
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

    private func validateExportAudio() -> Bool {
        guard project.tracks.contains(where: { !$0.clips.isEmpty }) else {
            problem = "请先录制或导入音频。"
            return false
        }
        guard project.tracks.allSatisfy({ $0.clips.allSatisfy { sources[$0.sourceID] != nil } }) else {
            problem = "工程缺少音频，请先恢复或移除缺失的片段。"
            return false
        }
        return true
    }

    func openVideoCoverExport() {
        guard canEdit, commitBeforeCommand(openVideoCoverExport), validateExportAudio() else { return }
        pausePlayback()
        let current = project
        let buffers = sources
        let title = documentName
        runIO("正在准备分屏字幕") {
            let snapshot = RenderSnapshot(project: current, sources: buffers)
            guard snapshot.endFrame > 0 else { throw AudioError.emptyAudio }
            let config = current.videoCover ?? VideoCoverConfig(title: title, screens: SubtitleTimelineBuilder.autoGenerate(
                lyrics: current.lyrics, totalDurationSec: Double(snapshot.endFrame) / Project.renderSampleRate,
                fallbackTitle: title))
            let image = try? config.coverImageURL.map(VideoCoverRenderer.loadCover)
            var thumbnail: CGImage?
            if let url = config.backgroundVideoURL {
                thumbnail = try? await VideoCoverRenderer.videoThumbnail(at: url)
            }
            return (snapshot, config, image, thumbnail)
        } completion: { [self] snapshot, stored, image, thumbnail in
            // Fall back only in the draft. An unplugged drive should not dirty the project.
            var config = stored
            if config.coverImageURL != nil && image == nil {
                config.coverImageURL = nil
                if config.backgroundStyle == .customImage { config.backgroundStyle = .vinyl }
            }
            if config.backgroundVideoURL != nil && thumbnail == nil {
                config.backgroundVideoURL = nil
                if config.backgroundStyle == .customVideo { config.backgroundStyle = .vinyl }
            }
            let draft = VideoCoverDraft(snapshot: snapshot, config: config, cover: image, videoThumbnail: thumbnail)
            if config != stored { draft.error = "无法读取原封面素材，可重新选择图片或视频。" }
            videoCoverEditor = draft
        }
    }

    func chooseVideoDestination() {
        guard let draft = videoCoverEditor, !panels.isPresenting, busy == nil, draft.canExport else { return }
        draft.stopPreview(keepMix: true)
        let directory = StudioDirectory.export.url(defaults: defaults)
        let title = draft.config.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = (title.isEmpty ? documentName : title)
            .replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        let name = base.lowercased().hasSuffix(".mp4") ? base : base + ".mp4"
        panels.request(.exportVideo(name: name, directory: directory)) { [self] reply in
            guard videoCoverEditor === draft, case .files(let urls) = reply, let url = urls.first else { return }
            performVideoCoverExport(config: draft.config, to: url)
        }
    }

    func performVideoCoverExport(config: VideoCoverConfig, to url: URL) {
        guard let draft = videoCoverEditor, !panels.isPresenting, busy == nil, draft.canExport else { return }
        let mix = draft.mix
        draft.stopPreview()
        let plan = draft.snapshot
        draft.error = nil
        runExport("正在导出字幕封面视频（MP4）", to: url, detail: mix == nil ? "正在渲染混音" : "正在准备封面") { update in
            try VideoCoverExporter().exportVideo(snapshot: plan, config: config, to: url, preparedMix: mix, progress: update)
            return "已导出 \(url.lastPathComponent)"
        }
    }

    func exportMix() {
        guard canEdit, commitBeforeCommand(exportMix), validateExportAudio() else { return }
        let current = project
        let buffers = sources
        let initial = StudioPreferences.defaultExportFormat(defaults: defaults)
        let directory = StudioDirectory.export.url(defaults: defaults)
        panels.request(.export(name: suggestedExportName(format: initial), format: initial, directory: directory)) { [self] reply in
            guard case .export(let url, let format) = reply else { return }
            let formatLabel = format.rawValue.uppercased()
            runExport("正在导出融合混音（\(formatLabel)）", to: url, detail: "正在准备混音") { update in
                let plan = RenderSnapshot(project: current, sources: buffers)
                guard plan.endFrame > 0 else { throw AudioError.emptyAudio }
                try OfflineExporter().export(snapshot: plan, to: url, format: format) { fraction in
                    update(fraction, "正在渲染混音")
                }
                return "已导出 \(url.lastPathComponent)"
            }
        }
    }

    func exportStems() {
        guard canEdit, commitBeforeCommand(exportStems), validateExportAudio() else { return }
        let current = project
        let buffers = sources
        let initial = StudioPreferences.defaultExportFormat(defaults: defaults)
        let directory = StudioDirectory.export.url(defaults: defaults)
        let folderName = documentName.replacingOccurrences(of: "/", with: "-") + "-分轨"
        panels.request(.exportStems(format: initial, directory: directory)) { [self] reply in
            guard case .exportStems(let rootDir, let format, let includeFX) = reply else { return }
            let targetDir = rootDir.appendingPathComponent(folderName, isDirectory: true)
            let formatLabel = format.rawValue.uppercased()
            runExport("正在导出全部分轨（\(formatLabel)）", to: targetDir, isDirectory: true,
                      detail: "正在准备轨道") { update in
                let plan = RenderSnapshot(project: current, sources: buffers)
                let urls = try OfflineExporter().exportStems(
                    snapshot: plan,
                    toDirectory: targetDir,
                    format: format,
                    includeEffects: includeFX
                ) { fraction, trackName, currentIdx, total in
                    update(fraction, "第 \(currentIdx) / \(total) 轨 · \(trackName)")
                }
                return "已导出 \(urls.count) 条分轨至「\(targetDir.lastPathComponent)」"
            }
        }
    }

    func suggestedExportName(format: ExportFormat) -> String {
        Self.exportName(documentName, format: format)
    }

    static func exportName(_ name: String, format: ExportFormat) -> String {
        let file = name as NSString
        let base = ExportFormat(rawValue: file.pathExtension.lowercased()) == nil ? name : file.deletingPathExtension
        return base + "." + format.rawValue
    }

    func save(asCopy: Bool = false) {
        save(asCopy: asCopy, onSuccess: {})
    }

    private func save(asCopy: Bool, onSuccess: @escaping () -> Void) {
        guard canEdit, commitBeforeCommand({ self.save(asCopy: asCopy, onSuccess: onSuccess) }) else { return }
        if !asCopy, let documentURL {
            writeProject(to: documentURL, onSuccess: onSuccess)
            return
        }
        let directory = StudioDirectory.project.url(defaults: defaults)
        panels.request(.save(name: documentName, asCopy: asCopy, directory: directory)) { [self] reply in
            guard case .files(let urls) = reply, let url = urls.first else { return }
            writeProject(to: url, onSuccess: onSuccess)
        }
    }

    private func writeProject(to destination: URL, onSuccess: @escaping () -> Void) {
        let current = project
        let buffers = sources
        runIO("正在保存工程") {
            try ProjectPersistence().save(current, sources: buffers, to: destination)
        } completion: { [self] _ in
            documentURL = destination
            customProjectName = nil
            savedProject = current
            message = "已保存 \(destination.lastPathComponent)"
            onSuccess()
        }
    }

    /// Only continue after explicit discard or a successful save. Cancelling
    /// either sheet or failing I/O leaves the original session fully usable.
    func confirmReplacement(_ proceed: @escaping () -> Void) {
        guard canEdit else { NSSound.beep(); return }
        guard commitBeforeCommand({ self.confirmReplacement(proceed) }) else { return }
        guard isDirty else { proceed(); return }
        panels.request(.replacement(name: documentName)) { [self] reply in
            switch reply {
            case .discard: proceed()
            case .save: save(asCopy: false, onSuccess: proceed)
            default: break
            }
        }
    }

    func newProject() {
        confirmReplacement { [self] in
            reset(to: StudioPreferences.makeConfiguredStudioProject(defaults: defaults), url: nil)
        }
    }

    func chooseProject() {
        guard canEdit, commitBeforeCommand(chooseProject) else { return }
        panels.request(.openProject) { [self] reply in
            guard case .files(let urls) = reply, let url = urls.first else { return }
            openProject(url)
        }
    }

    func openProject(_ url: URL) {
        confirmReplacement { [self] in loadProject(url) }
    }

    private func loadProject(_ url: URL) {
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

extension Project {
    /// Validate identifiers and ranges before using document data as view keys
    /// or converting coordinates to signed sample positions.
    func validateTimeline() throws {
        var screenIDs = Set<UUID>()
        var previousStart = 0.0
        for screen in videoCover?.screens ?? [] {
            guard screenIDs.insert(screen.id).inserted, screen.startSec >= previousStart,
                  screen.durationSec >= 0, screen.endSec < Double(Int64.max) / Project.renderSampleRate else {
                throw ProjectPersistence.Failure.invalidPackage
            }
            previousStart = screen.startSec
        }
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
