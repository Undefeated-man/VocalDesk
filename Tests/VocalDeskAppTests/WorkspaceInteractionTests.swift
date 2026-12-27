import AVFAudio
import AudioToolbox
import Foundation
import ImageIO
import Testing
import VocalDeskCore
@testable import VocalDeskApp

/// Drive the real completion chain without displaying AppKit UI or touching
/// the user's preferences, recordings, or projects.
@MainActor
private final class Fixture {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    let suite = "test.vocaldesk." + UUID().uuidString
    let defaults: UserDefaults
    var requests: [StudioPanels.Request] = []
    var replies: [StudioPanels.Reply] = []
    lazy var panels = StudioPanels { [unowned self] request, _, reply in
        requests.append(request)
        guard !replies.isEmpty else {
            Issue.record("Unexpected panel: \(request)")
            reply(.cancel)
            return
        }
        reply(replies.removeFirst())
    }
    var opened: [URL] = []
    var revealed: [URL] = []
    lazy var model = WorkspaceViewModel(
        panels: panels, defaults: defaults, scratchRoot: root,
        openOutput: { [unowned self] in opened.append($0); return true },
        revealOutput: { [unowned self] in revealed.append($0) }
    )

    init() throws {
        defaults = try #require(UserDefaults(suiteName: suite))
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    func cleanup() {
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: root)
    }

    func waitUntilIdle() async throws {
        for _ in 0..<1_000 {
            if !panels.isPresenting && model.busy == nil && model.lyricsEditor?.loading != true
                && model.videoCoverEditor?.loading != true { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(!panels.isPresenting && model.busy == nil && model.lyricsEditor?.loading != true
                     && model.videoCoverEditor?.loading != true)
        #expect(replies.isEmpty)
    }

    func project(_ name: String) -> URL {
        root.appendingPathComponent(name + ".vocaldesk", isDirectory: true)
    }

    func openCover() async throws -> VideoCoverDraft {
        model.openVideoCoverExport()
        try await waitUntilIdle()
        return try #require(model.videoCoverEditor)
    }

    func seedClip() -> (track: UUID, clip: Clip) {
        let source = UUID()
        let clip = Clip(sourceID: source, name: "素材", srcStartFrame: 10, lengthFrames: 900,
                        timelineStartFrame: 1200, fadeInFrames: 20, fadeOutFrames: 30, gain: 0.7)
        model.sources[source] = StereoBuffer(mono: Array(repeating: 0.2, count: 1_000))
        model.edit {
            $0.assets = [AudioSourceAsset(id: source, originalName: "a", cachedFileName: "a.caf", frameCount: 1_000)]
            $0.tracks[0].clips = [clip]
            $0.tracks[0].latencyOffsetMs = -10
        }
        return (model.project.tracks[0].id, clip)
    }
}

@MainActor
struct WorkspaceInteractionTests {
    @Test func coverEditsSurviveCloseMixChangesAndExplicitReflow() async throws {
        let f = try Fixture()
        defer { f.cleanup() }
        let model = f.model
        let id = UUID()
        let track = Track(name: "人声", clips: [Clip(sourceID: id, lengthFrames: 6 * 48_000)])
        var lyrics = LyricsDocument()
        lyrics.applyRawText("[00:01.00]甲\n[00:03.00]乙")
        model.reset(to: Project(tracks: [track], lyrics: lyrics), url: nil,
                    buffers: [id: StereoBuffer(mono: Array(repeating: 0.1, count: 6 * 48_000))])
        let draft = try await f.openCover()
        draft.adjust(draft.config.screens[0], by: 0.125)
        draft.config.screens[0].text = "改"
        draft.fontStyle = .songti
        draft.backgroundStyle = .luminousFlow
        draft.title = "歌名"
        draft.config.subtitle = "艺人"
        draft.config.aspectRatio = .square1x1
        draft.config.backdropDimming = 0.63
        let tuned = draft.config
        #expect(tuned.screens.map(\.startSec) == [1, 3.125])
        model.videoCoverEditor = nil
        #expect(model.project.videoCover == tuned && model.isDirty && model.canUndo)
        model.undo()
        #expect(model.project.videoCover == nil && !model.isDirty && !model.canUndo)

        let preview = try await f.openCover()
        preview.selectScreen(preview.config.screens[1].id, audition: true)
        #expect(preview.previewPlaying)
        model.videoCoverEditor = nil
        #expect(!model.isDirty && !model.canUndo && model.canRedo)
        model.redo()
        model.updateFX(on: track.id) {
            $0.reverb.isEnabled = true
            $0.reverb.wetDryMix = 30
        }
        let reopened = try await f.openCover()
        #expect(reopened.config == tuned)
        reopened.fitToAudio()
        #expect(reopened.config.screens.map(\.startSec) == [1, 3.5])
        #expect(reopened.config.screens.map(\.durationSec) == [2.5, 2.5])
        #expect(reopened.config.screens.map(\.text) == ["改", "乙"])
        model.videoCoverEditor = nil
        #expect(model.project.videoCover == reopened.config)
        model.undo()
        #expect(model.project.videoCover == tuned && model.project.tracks[0].fxState.reverb.wetDryMix == 30)
    }

    @Test func completedExportRestoresCoverAndMissingMediaDoesNotDirtyProject() async throws {
        let f = try Fixture()
        defer { f.cleanup() }
        let model = f.model
        _ = f.seedClip()
        let draft = try await f.openCover()
        draft.adjust(draft.config.screens[0], by: 0.5)
        draft.fontStyle = .xiaolai
        draft.backgroundStyle = .customImage
        let imageURL = f.root.appendingPathComponent("封面 01.png")
        let image = try VideoCoverRenderer.preview(config: draft.config, image: nil, text: "封面")
        let destination = try #require(CGImageDestinationCreateWithURL(imageURL as CFURL, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        try #require(CGImageDestinationFinalize(destination))
        f.replies = [.files([imageURL])]
        draft.chooseCover(using: f.panels)
        try await f.waitUntilIdle()
        let tuned = draft.config
        let output = f.root.appendingPathComponent("试听.mp4")
        // Exercise the completion path independently of hardware codec availability.
        model.runExport("导出字幕封面视频", to: output, detail: "正在准备封面") { _ in
            try Data([1]).write(to: output)
            return "已导出"
        }
        try await f.waitUntilIdle()
        #expect(model.exportProgress?.isCompleted == true && model.videoCoverEditor == nil)
        #expect(model.project.videoCover == tuned)
        model.dismissExportProgress()
        let reopened = try await f.openCover()
        #expect(reopened.config == tuned && reopened.previewImage != nil)
        model.videoCoverEditor = nil
        model.undo()
        #expect(model.project.videoCover == nil)
        model.redo()

        let package = f.project("已保存")
        try ProjectPersistence().save(model.project, sources: model.sources, to: package)
        let loaded = try ProjectPersistence().load(from: package)
        model.reset(to: loaded.project, url: package, buffers: loaded.sources)
        let fromDisk = try await f.openCover()
        #expect(fromDisk.config == tuned && fromDisk.previewImage != nil)
        model.videoCoverEditor = nil
        #expect(!model.isDirty && !model.canUndo)
        try FileManager.default.removeItem(at: imageURL)
        let fallback = try await f.openCover()
        #expect(fallback.config.coverImageURL == nil && fallback.backgroundStyle == .vinyl)
        #expect(fallback.config.screens == tuned.screens && fallback.fontStyle == tuned.fontStyle)
        #expect(fallback.canExport && fallback.error != nil)
        model.videoCoverEditor = nil
        #expect(model.project.videoCover == tuned && !model.isDirty && !model.canUndo)
    }

    @Test func missingMovieAndEmptySubtitlesOpenWithoutRegeneration() async throws {
        let f = try Fixture()
        defer { f.cleanup() }
        let model = f.model
        _ = f.seedClip()
        var project = model.project
        project.videoCover = VideoCoverConfig(title: "无字幕", screens: [], backgroundStyle: .customVideo,
                                              backgroundVideoURL: f.root.appendingPathComponent("已移动.mov"))
        model.reset(to: project, url: nil, buffers: model.sources)
        let draft = try await f.openCover()
        #expect(draft.config.screens.isEmpty && draft.config.title == "无字幕")
        #expect(draft.backgroundVideoURL == nil && draft.backgroundStyle == .vinyl && draft.canExport)
        model.videoCoverEditor = nil
        #expect(model.project == project && !model.isDirty && !model.canUndo)
    }

    @Test func videoCoverDraftKeepsProjectAndPanelCancellationIndependent() async throws {
        let f = try Fixture()
        defer { f.cleanup() }
        let model = f.model
        model.openVideoCoverExport()
        #expect(model.problem != nil && model.videoCoverEditor == nil)
        model.problem = nil
        let source = UUID()
        let length: Int64 = 48_000 * 10
        var lyrics = LyricsDocument()
        lyrics.applyRawText("[00:02.00]第一句\n[00:06.00]第二句")
        let track = Track(name: "人声", clips: [Clip(sourceID: source, lengthFrames: length)])
        let project = Project(tracks: [track], lyrics: lyrics)
        let original = f.project("改名前")
        try FileManager.default.createDirectory(at: original, withIntermediateDirectories: true)
        model.reset(to: project, url: original)
        model.openVideoCoverExport()
        #expect(model.problem != nil && model.videoCoverEditor == nil)
        model.problem = nil
        model.sources[source] = StereoBuffer(mono: Array(repeating: 0.1, count: Int(length)))
        model.setFocus(.projectName, active: true) { model.renameProject(to: "夜航") }
        model.openVideoCoverExport()
        try await f.waitUntilIdle()
        let draft = try #require(model.videoCoverEditor)
        #expect(model.documentURL == f.project("夜航"))
        #expect(!model.canEdit && model.editingText && model.shouldPauseParticles)
        #expect(draft.audioDuration == 10 && draft.selectedText == "第一句")
        #expect(draft.config.title == "夜航" && draft.config.screens.map(\.startSec) == [2, 6])
        let newID = draft.insertScreen()
        draft.config.screens[1].text = "新增字幕"
        #expect(draft.selectedText == "新增字幕" && draft.timelineEnd == 10)
        draft.adjust(draft.config.screens[1], by: 0.5)
        #expect(draft.config.screens.map(\.startSec) == [2, 4, 6.5])
        draft.fitToAudio()
        #expect(draft.timelineEnd == 10 && draft.selectedText == "新增字幕")
        draft.removeScreen(newID)
        #expect(draft.selectedText == "第二句")
        draft.fitToAudio()
        #expect(draft.config.screens.map(\.startSec) == [2, 6])

        let imageURL = f.root.appendingPathComponent("cover.png")
        let image = try VideoCoverRenderer.preview(config: draft.config, image: nil, text: "封面")
        let destination = try #require(CGImageDestinationCreateWithURL(imageURL as CFURL, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        try #require(CGImageDestinationFinalize(destination))
        f.replies = [.files([imageURL])]
        draft.chooseCover(using: f.panels)
        model.chooseVideoDestination()
        try await f.waitUntilIdle()
        guard case .coverImage = f.requests.last else { Issue.record("Missing image panel"); return }
        #expect(draft.cover != nil && draft.config.coverImageURL == imageURL)
        #expect(draft.fontStyle == .xingkaiBrush && draft.backgroundStyle == .vinyl)
        draft.fontStyle = .xiaolai
        draft.backgroundStyle = .customVideo
        #expect(!draft.canExport && draft.previewImage == nil && draft.backgroundVideoURL == nil)
        let priorCount = f.requests.count
        model.chooseVideoDestination()
        #expect(!f.panels.isPresenting && f.requests.count == priorCount)
        f.replies = [.cancel]
        draft.chooseBackgroundVideo(using: f.panels)
        try await f.waitUntilIdle()
        guard case .backgroundVideo = f.requests.last else { Issue.record("Missing video panel"); return }
        #expect(draft.error == nil && draft.cover != nil && draft.videoThumbnail == nil)
        f.replies = [.files([imageURL])]
        draft.chooseBackgroundVideo(using: f.panels)
        try await f.waitUntilIdle()
        #expect(draft.error != nil && !draft.canExport && draft.backgroundVideoURL == nil)
        draft.backgroundStyle = .luminousFlow
        #expect(draft.previewImage == nil && draft.canExport)
        draft.backgroundStyle = .customImage
        #expect(draft.previewImage === draft.cover && draft.config.fontStyle == .xiaolai)
        #expect(draft.config.backgroundStyle == .customImage && draft.canExport)
        f.replies = [.cancel]
        model.chooseVideoDestination()
        try await f.waitUntilIdle()
        guard case .exportVideo("夜航.mp4", _) = f.requests.last else { Issue.record("Missing MP4 panel"); return }
        #expect(model.videoCoverEditor === draft && model.exportProgress == nil && draft.cover != nil)
        draft.clearCover()
        #expect(draft.cover == nil && draft.config.coverImageURL == nil)
        f.replies = [.files([f.root.appendingPathComponent("invalid.wav")])]
        model.chooseVideoDestination()
        try await f.waitUntilIdle()
        #expect(model.videoCoverEditor === draft && draft.error != nil && model.problem == nil)
        #expect(model.project == project && !model.isDirty && model.exportProgress == nil)
        model.videoCoverEditor = nil
        #expect(model.canEdit && !model.editingText && !model.shouldPauseParticles)
    }

    @Test func newProjectReadsFreshPreferencesAndResetsSession() throws {
        let f = try Fixture()
        defer { f.cleanup() }
        let model = f.model
        let previous = model.sessionID
        model.renameProject(to: "旧工程")
        model.lyricIndex = 8
        model.playhead = 1234
        f.defaults.set(96.0, forKey: StudioPreferences.defaultBPMKey)
        f.defaults.set(2, forKey: StudioPreferences.defaultCountInKey)
        f.defaults.set(0.25, forKey: StudioPreferences.defaultMetronomeVolumeKey)
        f.defaults.set("studio", forKey: StudioPreferences.defaultVocalPresetKey)
        f.defaults.set(false, forKey: StudioPreferences.defaultSnapKey)
        model.newProject()
        #expect(model.project.bpm == 96 && model.project.countInBars == 2)
        #expect(model.project.metronomeVolume == 0.25 && !model.snapEnabled)
        #expect(model.armedTrack?.fxState == VocalFXPreset.studio.state)
        #expect(model.project.tracks.first?.fxState == VocalFXPreset.dry.state)
        #expect(model.sessionID != previous && model.playhead == 0)
        #expect(model.customProjectName == nil && model.documentURL == nil && model.lyricIndex == 0)
        #expect(model.documentName == "未命名工程" && !model.isDirty && !model.canUndo)
    }

    @Test func renameChangesSuggestedNamesAndDiskFailureKeepsIdentity() async throws {
        let f = try Fixture()
        defer { f.cleanup() }
        let model = f.model
        model.renameProject(to: "  试唱/第二版  ")
        model.renameProject(to: "  ")
        #expect(model.documentName == "试唱-第二版")
        #expect(model.suggestedExportName(format: .wav) == "试唱-第二版.wav")
        let original = f.project("原工程")
        model.documentURL = original
        model.save()
        try await f.waitUntilIdle()
        model.renameProject(to: "新名")
        try await f.waitUntilIdle()
        #expect(model.problem == nil && model.documentName == "新名")
        #expect(model.suggestedExportName(format: .m4a) == "新名.m4a")
        #expect(!FileManager.default.fileExists(atPath: original.path))
        let collision = f.project("已有工程")
        try FileManager.default.createDirectory(at: collision, withIntermediateDirectories: true)
        model.renameProject(to: "已有工程")
        try await f.waitUntilIdle()
        #expect(model.problem != nil && model.documentURL == f.project("新名"))
        #expect(model.documentName == "新名" && model.canEdit)
    }

    @Test func deferredPanelsAreExclusiveAndCancelIsReversible() async throws {
        let f = try Fixture()
        defer { f.cleanup() }
        let model = f.model
        f.replies = [.cancel]
        model.chooseProject()
        #expect(f.requests.isEmpty && model.shouldPauseParticles && !model.canEdit)
        model.save(asCopy: true)
        model.chooseAudio()
        model.chooseDirectory(.export)
        try await f.waitUntilIdle()
        #expect(f.requests.count == 1 && model.canEdit && !model.shouldPauseParticles)
        f.replies = [.cancel]
        model.chooseAudio()
        try await f.waitUntilIdle()
        guard case .audio = f.requests.last else { Issue.record("Missing audio picker"); return }
        #expect(!model.isDirty && model.problem == nil)
    }

    @Test func saveAsAlwaysPromptsSaveReusesURLAndOpenClearsOverrides() async throws {
        let f = try Fixture()
        defer { f.cleanup() }
        let model = f.model
        let first = f.project("首版")
        let second = f.project("副本")
        model.renameProject(to: "草稿")
        model.edit { $0.bpm = 95 }
        f.replies = [.files([first])]
        model.save()
        try await f.waitUntilIdle()
        guard case .save("草稿", false, _) = f.requests.first else { Issue.record("Missing first save panel"); return }
        #expect(model.documentURL == first && model.customProjectName == nil && !model.isDirty)
        model.edit { $0.bpm = 135 }
        f.replies = [.cancel]
        model.save(asCopy: true)
        try await f.waitUntilIdle()
        #expect(model.documentURL == first && model.isDirty)
        f.replies = [.files([second])]
        model.save(asCopy: true)
        try await f.waitUntilIdle()
        guard case .save("首版", true, _) = f.requests.last else { Issue.record("Missing Save As panel"); return }
        #expect(model.documentName == "副本" && model.customProjectName == nil && model.documentURL == second)
        model.edit { $0.bpm = 140 }
        model.save()
        try await f.waitUntilIdle()
        #expect(f.requests.count == 3)
        #expect(try ProjectPersistence().load(from: second).project.bpm == 140)
        #expect(try ProjectPersistence().load(from: first).project.bpm == 95)
        model.customProjectName = "过期名称"
        model.lyricIndex = 8
        f.replies = [.files([first])]
        model.chooseProject()
        try await f.waitUntilIdle()
        #expect(model.customProjectName == nil && model.lyricIndex == 0 && model.documentName == "首版")
        #expect(model.project.bpm == 95 && !model.isDirty && model.problem == nil)
    }

    @Test func replacementWaitsForSaveAndNeverDiscardsOnCancelOrError() async throws {
        let f = try Fixture()
        defer { f.cleanup() }
        let model = f.model
        model.edit { $0.bpm = 123 }
        let session = model.sessionID
        for replies: [StudioPanels.Reply] in [[.cancel], [.save, .cancel],
                                                [.save, .files([f.root.appendingPathComponent("invalid")])]] {
            f.replies = replies
            model.newProject()
            try await f.waitUntilIdle()
            #expect(model.sessionID == session && model.project.bpm == 123 && model.isDirty)
            #expect(model.documentURL == nil && model.canEdit)
        }
        #expect(model.problem != nil)
        model.problem = nil
        let url = f.project("保存后切换")
        f.replies = [.save, .files([url])]
        model.newProject()
        try await f.waitUntilIdle()
        #expect(model.sessionID != session && !model.isDirty && model.documentURL == nil)
        #expect(try ProjectPersistence().load(from: url).project.bpm == 123)
        model.edit { $0.bpm = 151 }
        f.replies = [.discard]
        model.openProject(url)
        try await f.waitUntilIdle()
        #expect(model.project.bpm == 123 && !model.isDirty)
        model.edit { $0.bpm = 160 }
        f.replies = [.save]
        var confirmed = 0
        model.confirmReplacement { confirmed += 1 }
        #expect(confirmed == 0)
        try await f.waitUntilIdle()
        #expect(confirmed == 1 && !model.isDirty)
        #expect(try ProjectPersistence().load(from: url).project.bpm == 160)
    }

    @Test func failedOpenDoesNotReplaceCurrentProject() async throws {
        let f = try Fixture()
        defer { f.cleanup() }
        let model = f.model
        let initial = model.sessionID
        model.renameProject(to: "保留")
        model.edit { $0.bpm = 88 }
        f.replies = [.discard]
        model.openProject(f.project("不存在"))
        try await f.waitUntilIdle()
        #expect(model.problem != nil && model.sessionID == initial && model.documentName == "保留")
        #expect(model.isDirty && model.canEdit && model.project.bpm == 88)
    }

    @Test func exportPickerUsesRenameAndDoesNotChangeDocument() async throws {
        let f = try Fixture()
        defer { f.cleanup() }
        _ = f.seedClip()
        f.defaults.set("wav", forKey: StudioPreferences.exportFormatKey)
        f.defaults.set(f.root.path, forKey: StudioPreferences.exportDirKey)
        f.model.renameProject(to: "试听")
        f.replies = [.cancel]
        f.model.exportMix()
        try await f.waitUntilIdle()
        guard case .export(let name, let format, let directory) = f.requests.last else { Issue.record("Missing export"); return }
        #expect(name == "试听.wav" && format == .wav && directory.path == f.root.path)
        #expect(f.model.documentName == "试听" && f.model.isDirty && f.model.documentURL == nil)
        #expect(f.model.exportProgress == nil)
    }

    @Test func exportProgressKeepsOneSessionAndOnlyDispatchesCompletedActions() async throws {
        let f = try Fixture()
        defer { f.cleanup() }
        let model = f.model
        let url = f.root.appendingPathComponent("大梦归.试听.MP4")
        let (callbacks, sender) = AsyncStream.makeStream(of: WorkspaceViewModel.ExportUpdate.self)
        model.runExport("导出字幕封面视频", to: url, detail: "正在渲染混音") { update in
            sender.yield(update)
            sender.finish()
            update(0.64, "正在编码视频与音频")
            try Data([1, 2, 3]).write(to: url)
            return "已导出"
        }
        let initial = try #require(model.exportProgress)
        #expect(initial.phase == .running && initial.fraction == 0 && initial.detail == "正在渲染混音")
        #expect(initial.fileStem == "大梦归.试听" && initial.fileExtension == ".MP4")
        model.openExportedOutput()
        model.revealExportedOutput()
        model.dismissExportProgress()
        #expect(model.exportProgress == initial && f.opened.isEmpty && f.revealed.isEmpty)

        try await f.waitUntilIdle()
        let done = try #require(model.exportProgress)
        #expect(done.id == initial.id && done.startedAt == initial.startedAt && done.finishedAt != nil)
        #expect(done.fraction == 1 && done.percent == 100)
        #expect(done.phase == .completed(outputURL: url, isDirectory: false, fileSizeBytes: 3))
        #expect(!model.canEdit && model.shouldPauseParticles)
        model.openExportedOutput()
        model.revealExportedOutput()
        #expect(f.opened == [url] && f.revealed == [url] && model.exportProgress == done)
        model.dismissExportProgress()
        for await update in callbacks { update(0.98, "迟到的回调") }
        await Task.yield()
        model.openExportedOutput()
        model.revealExportedOutput()
        #expect(model.exportProgress == nil && model.canEdit && !model.shouldPauseParticles)
        #expect(f.opened == [url] && f.revealed == [url])
    }

    @Test func exportProgressKeepsDottedFolderNamesIntact() async throws {
        let f = try Fixture()
        defer { f.cleanup() }
        let model = f.model
        let folder = f.root.appendingPathComponent("大梦归.v2-分轨", isDirectory: true)
        model.runExport("导出分轨", to: folder, isDirectory: true, detail: "正在准备轨道") { update in
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            update(1, "第 1 / 1 轨 · 人声")
            return "已导出"
        }
        try await f.waitUntilIdle()
        let stems = try #require(model.exportProgress)
        #expect(stems.fileStem == "大梦归.v2-分轨" && stems.fileExtension.isEmpty)
        #expect(stems.phase == .completed(outputURL: folder, isDirectory: true, fileSizeBytes: nil))
        model.openExportedOutput()
        model.revealExportedOutput()
        #expect(f.opened == [folder] && f.revealed == [folder])
    }

    @Test(.enabled(if: {
        var any = AudioComponentDescription()
        return AudioComponentCount(&any) > 0
    }(), "Offline rendering needs registered macOS audio components"))
    func exportProgressUsesActualMixFileAndStemsFolder() async throws {
        let f = try Fixture()
        defer { f.cleanup() }
        let model = f.model
        _ = f.seedClip()
        model.renameProject(to: "大梦归.v2")
        let url = f.root.appendingPathComponent("另存名称.wav")
        f.replies = [.export(url, .wav)]
        model.exportMix()
        try await f.waitUntilIdle()
        try #require(model.problem == nil)
        let bytes = try Data(contentsOf: url).count
        let mix = try #require(model.exportProgress)
        #expect(mix.fileName == "另存名称.wav" && mix.fileStem == "另存名称" && mix.fileExtension == ".wav")
        #expect(mix.phase == .completed(outputURL: url, isDirectory: false, fileSizeBytes: Int64(bytes)))
        model.dismissExportProgress()

        let folder = f.root.appendingPathComponent("大梦归.v2-分轨", isDirectory: true)
        f.replies = [.exportStems(f.root, .wav, false)]
        model.exportStems()
        try await f.waitUntilIdle()
        try #require(model.problem == nil)
        let stems = try #require(model.exportProgress)
        #expect(stems.phase == .completed(outputURL: folder, isDirectory: true, fileSizeBytes: nil))
        model.dismissExportProgress()
        #expect(model.canEdit && model.exportProgress == nil)
    }

    @Test func exportProgressClearsOnFailureAndCancellation() async throws {
        let f = try Fixture()
        defer { f.cleanup() }
        let model = f.model
        let url = f.root.appendingPathComponent("未完成.m4a")
        model.runExport("导出", to: url, detail: "准备") { update in
            update(0.5, "渲染")
            throw AudioError.renderFailed
        }
        try await f.waitUntilIdle()
        #expect(model.exportProgress == nil && model.problem != nil && model.canEdit)
        model.problem = nil
        model.runExport("导出", to: url, detail: "准备") { _ in throw CancellationError() }
        try await f.waitUntilIdle()
        #expect(model.exportProgress == nil && model.problem == nil && model.canEdit)
    }

    @Test func duplicateAlignAndDeleteShareSourcesUntilLastReference() throws {
        let f = try Fixture()
        defer { f.cleanup() }
        let model = f.model
        let (id, original) = f.seedClip()
        model.duplicateClip(trackID: id, clipID: original.id)
        let copy = try #require(model.selectedClip)
        #expect(copy.id != original.id && copy.sourceID == original.sourceID && copy.timelineStartFrame == original.endFrame)
        #expect(copy.srcStartFrame == original.srcStartFrame && copy.gain == original.gain)
        #expect(copy.fadeInFrames == 20 && copy.fadeOutFrames == 30 && copy.lengthFrames == original.lengthFrames)
        model.alignClipToZero(trackID: id, clipID: copy.id)
        #expect(model.selectedClip?.timelineStartFrame == 480)
        model.alignClipToZero(trackID: id, clipID: UUID())
        #expect(model.selectedClipID == copy.id)
        model.deleteClip(trackID: id, clipID: original.id)
        #expect(model.project.assets.count == 1 && model.selectedClipID == copy.id)
        model.deleteClip(trackID: id, clipID: copy.id)
        #expect(model.project.assets.isEmpty && model.selectedClipID == nil)
        model.undo()
        #expect(model.project.assets.count == 1 && model.snapshot.endFrame == original.lengthFrames)
        model.redo()
        #expect(model.project.assets.isEmpty)
    }

    @Test func contextSplitUsesOnlyTheAudiblePlayhead() throws {
        let f = try Fixture()
        defer { f.cleanup() }
        let (id, clip) = f.seedClip()
        let model = f.model
        model.select(model.project.tracks[1].id)
        for edge: Int64 in [600, 720, 1620] {
            model.seek(to: edge)
            model.splitClip(trackID: id, clipID: clip.id, atAudibleFrame: model.playhead)
            #expect(model.track(id)?.clips == [clip] && model.selectedTrackID != id)
        }
        model.seek(to: 900)
        model.splitClip(trackID: id, clipID: clip.id, atAudibleFrame: model.playhead)
        #expect(model.selectedTrackID == id && model.selectedClip?.lengthFrames == 720)
        #expect(model.selectedClip?.srcStartFrame == 190)
    }

    @Test func teleprompterBoundsUndoAndManualPageDuringLRC() throws {
        let f = try Fixture()
        defer { f.cleanup() }
        let model = f.model
        model.applyLyricsEditor(rawText: "一\n二\n三", secondsPerLine: 99, syncWithTimestamps: false, timeOffsetSec: -50)
        #expect(model.project.lyrics?.secondsPerLine == 15 && model.project.lyrics?.timeOffsetSec == -10)
        #expect(model.lyricsVisible && model.canPageLyrics && model.lyricIndex == 0)
        model.previousLyricLine()
        #expect(model.lyricIndex == 0)
        for _ in 0...3 { model.nextLyricLine() }
        #expect(model.lyricIndex == 2)
        model.toggleLyricsVisibility()
        #expect(!model.lyricsVisible && !model.canPageLyrics)
        model.toggleLyricsVisibility()
        model.previousLyricLine()
        #expect(model.lyricsVisible && model.lyricIndex == 1)
        model.applyLyricsEditor(rawText: "[00:00]甲\n[00:01]乙\n[00:02]丙", secondsPerLine: 4,
                                syncWithTimestamps: true, timeOffsetSec: 0)
        #expect(model.lyricIndex == 0)
        model.nextLyricLine()
        model.syncLyricsDuringPlayback()
        #expect(model.lyricIndex == 1)
        model.playhead = 96_000
        model.syncLyricsDuringPlayback()
        #expect(model.lyricIndex == 2)
        model.undo()
        model.undo()
        model.undo()
        model.undo()
        #expect(model.lyricIndex == 0 && !model.lyricsVisible)
        model.nextLyricLine()
        #expect(model.lyricIndex == 0)
    }

    @Test func lyricImportIsStagedUntilApplyAndRestoresShortcuts() async throws {
        let f = try Fixture()
        defer { f.cleanup() }
        let model = f.model
        let url = f.root.appendingPathComponent("歌词.lrc")
        try "\u{feff}[offset:750]\n[00:01.00]甲\n[00:02.00]乙".write(to: url, atomically: true, encoding: .utf8)
        model.editLyrics()
        #expect(model.editingText && !model.canEdit && model.shouldPauseParticles)
        f.replies = [.cancel]
        model.importLyricsFile()
        try await f.waitUntilIdle()
        let draft = try #require(model.lyricsEditor)
        draft.paste("测试\n粘贴")
        await draft.updatePreview()
        #expect(draft.preview?.lines.count == 2 && !model.isDirty)
        draft.paste(nil)
        #expect(draft.text == "测试\n粘贴")
        model.lyricsEditor = nil
        #expect(!model.editingText && model.canEdit && !model.isDirty)
        f.replies = [.files([url])]
        model.importLyricsFile()
        try await f.waitUntilIdle()
        let imported = try #require(model.lyricsEditor)
        await imported.updatePreview()
        model.applyDraft(imported)
        #expect(model.lyricsVisible && model.project.lyrics?.lines.count == 2)
        #expect(model.project.lyrics?.timeOffsetSec == 0.75 && model.project.lyrics?.hasTimestamps == true)
        #expect(model.canPageLyrics && model.canEdit && !model.editingText)
    }

    @Test func directoriesPersistIndependentlyAndCancelDoesNotReset() async throws {
        let f = try Fixture()
        defer { f.cleanup() }
        for kind in StudioDirectory.allCases {
            let folder = f.root.appendingPathComponent(kind.key)
            f.replies = [.files([folder])]
            f.model.chooseDirectory(kind)
            try await f.waitUntilIdle()
            f.replies = [.cancel]
            f.model.chooseDirectory(kind)
            try await f.waitUntilIdle()
            #expect(f.defaults.string(forKey: kind.key) == folder.path)
        }
    }

    @Test func staleBlurCannotReleaseNewFieldAndOverlaysPauseParticles() throws {
        let f = try Fixture()
        defer { f.cleanup() }
        let model = f.model
        var commits = 0
        model.setFocus(.bpm, active: true) { commits += 1 }
        model.setFocus(.projectName, active: true)
        model.setFocus(.bpm, active: false)
        #expect(model.editingText && commits == 1)
        model.finishEditing(cancel: true)
        #expect(!model.editingText)
        model.timelineDragging = true
        #expect(model.shouldPauseParticles)
        model.timelineDragging = false
        model.appearancePresented = true
        #expect(model.shouldPauseParticles)
        model.appearancePresented = false
        model.calibrationID = model.armedTrack?.id
        #expect(model.shouldPauseParticles && !model.canEdit)
        model.calibrationID = nil
        model.problem = "测试"
        #expect(model.shouldPauseParticles)
        model.problem = nil
        #expect(!model.shouldPauseParticles && model.canEdit)
    }

    @Test func audioPickerPinsTargetAndPositionAndRoundTripsThroughSaveAs() async throws {
        let f = try Fixture()
        defer { f.cleanup() }
        let model = f.model
        let url = f.root.appendingPathComponent("signal.wav")
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
        let pcm = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 480))
        pcm.frameLength = 480
        let data = try #require(pcm.floatChannelData)
        data[0].update(repeating: 0.125, count: 480)
        data[1].update(repeating: -0.25, count: 480)
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        try file.write(from: pcm)
        file.close()
        let target = try #require(model.armedTrack?.id)
        model.seek(to: 24_000)
        f.replies = [.files([url, url])]
        model.chooseAudio(for: target)
        model.playhead = 48_000
        try await f.waitUntilIdle()
        #expect(model.selectedTrackID == target && model.selectedTrack?.clips.map(\.timelineStartFrame) == [24_000, 24_480])
        #expect(model.canMerge && model.project.assets.count == 2)
        let project = f.project("带音频")
        f.replies = [.files([project])]
        model.save(asCopy: true)
        try await f.waitUntilIdle()
        let loaded = try ProjectPersistence().load(from: project)
        #expect(loaded.warnings.isEmpty && loaded.project == model.project && loaded.sources == model.sources)
        #expect(model.problem == nil && !model.isDirty)
    }

    @Test func pendingTextEditsAreCommittedBeforeSaving() async throws {
        let f = try Fixture()
        defer { f.cleanup() }
        let model = f.model
        model.documentURL = f.project("旧名")
        model.setFocus(.bpm, active: true) { model.edit { $0.bpm = 99 } }
        model.save()
        try await f.waitUntilIdle()
        #expect(try ProjectPersistence().load(from: f.project("旧名")).project.bpm == 99)
        model.edit { $0.bpm = 118 }
        model.setFocus(.projectName, active: true) { model.renameProject(to: "重命名") }
        model.save()
        try await f.waitUntilIdle()
        #expect(!model.editingText && !model.isDirty && model.documentURL == f.project("重命名"))
        #expect(try ProjectPersistence().load(from: f.project("重命名")).project.bpm == 118)
    }

    @Test func failurePathsUnlockEditingAndLeaveSourceAndDestinationIntact() async throws {
        let f = try Fixture()
        defer { f.cleanup() }
        let model = f.model
        model.togglePlayback()
        #expect(!model.playing && model.message != nil && model.graph == nil)
        model.exportMix()
        #expect(model.problem != nil && f.requests.isEmpty)
        model.problem = nil
        f.replies = [.files([f.root.appendingPathComponent("missing.wav")])]
        model.chooseAudio()
        try await f.waitUntilIdle()
        #expect(model.project.assets.isEmpty && model.problem != nil && model.canEdit)
        model.problem = nil
        let (_, clip) = f.seedClip()
        let url = f.root.appendingPathComponent("unchanged.wav")
        let original = Data([1, 2, 3, 4])
        try original.write(to: url)
        f.replies = [.export(url, .m4a)]
        model.exportMix()
        try await f.waitUntilIdle()
        #expect(model.problem != nil && model.canEdit && model.isDirty && model.exportProgress == nil)
        #expect(try Data(contentsOf: url) == original)
        model.problem = nil
        model.sources[clip.sourceID] = nil
        model.exportMix()
        #expect(model.problem?.contains("缺少音频") == true && f.requests.count == 2)
    }

    @Test func mixerTogglesTrackRemovalAndUndoMaintainSelection() throws {
        let f = try Fixture()
        defer { f.cleanup() }
        let model = f.model
        let (id, clip) = f.seedClip()
        model.select(id, clip: clip.id)
        model.inspectorID = id
        model.updateTrack(id, mixer: true) {
            $0.isMuted.toggle()
            $0.isSolo.toggle()
            $0.pan = 2
            $0.volume = 4
        }
        #expect(model.track(id)?.pan == 1 && model.track(id)?.volume == 1.5)
        model.removeTrack(id)
        #expect(model.inspectorID == nil && model.selectedClip == nil && model.selectedTrackID == model.armedTrack?.id)
        #expect(model.project.assets.isEmpty)
        model.undo()
        #expect(model.track(id)?.isMuted == true && model.track(id)?.isSolo == true)
        #expect(model.project.assets.count == 1)
        model.undo()
        #expect(model.track(id)?.isMuted == false && model.track(id)?.isSolo == false)
        model.setZoom(100)
        #expect(model.zoom == WorkspaceViewModel.zoomRange.upperBound)
        model.setZoom(-5)
        #expect(model.zoom == WorkspaceViewModel.zoomRange.lowerBound)
    }

    @Test func retentionCleanupIsBoundedToInactiveScratchFolders() async throws {
        let f = try Fixture()
        defer { f.cleanup() }
        let fm = FileManager.default
        let model = f.model
        try model.prepareScratch()
        model.tempCacheRetention = .days3
        let other = WorkspaceViewModel(defaults: f.defaults, scratchRoot: f.root)
        #expect(other.tempCacheRetention == .days3)
        try other.prepareScratch()
        func folder(_ name: String) throws -> URL {
            let url = f.root.appendingPathComponent(name, isDirectory: true)
            try fm.createDirectory(at: url, withIntermediateDirectories: true)
            try Data(repeating: 0, count: 1_048_576).write(to: url.appendingPathComponent("take.caf"))
            return url
        }
        let expired = try folder("VocalDesk-\(UUID())")
        let fresh = try folder("VocalDesk-\(UUID())")
        let unrelated = try folder("VocalDesk-audit.example")
        let saved = try folder("VocalDesk-\(UUID()).vocaldesk")
        let link = f.root.appendingPathComponent("VocalDesk-\(UUID())")
        try fm.createSymbolicLink(at: link, withDestinationURL: unrelated)
        for item in [expired, model.scratch, other.scratch, unrelated] {
            try fm.setAttributes([.modificationDate: Date().addingTimeInterval(-96 * 3600)], ofItemAtPath: item.path)
        }
        await model.cleanupExpiredScratch().value
        #expect(!fm.fileExists(atPath: expired.path) && fm.fileExists(atPath: fresh.path))
        #expect(model.tempCacheSizeText == "1.0 MB")
        await model.cleanupExpiredScratch(forceAllInactive: true).value
        #expect(!fm.fileExists(atPath: fresh.path) && model.tempCacheSizeText == "0 MB")
        for item in [model.scratch, other.scratch, unrelated, saved, link] {
            #expect(fm.fileExists(atPath: item.path))
        }
        other.cleanupCurrentScratchOnExit()
        #expect(fm.fileExists(atPath: other.scratch.path))
        model.tempCacheRetention = .onQuit
        model.cleanupCurrentScratchOnExit()
        #expect(!fm.fileExists(atPath: model.scratch.path))
    }
}
