import AppKit
import Observation
import VocalDeskCore

enum TempCacheRetention: Int, CaseIterable, Identifiable {
    case onQuit = 0
    case hours24 = 24
    case days3 = 72
    case days7 = 168

    var id: Int { rawValue }

    var label: String {
        switch self {
        case .onQuit: "退出时立即清理（推荐）"
        case .hours24: "保留 24 小时"
        case .days3: "保留 3 天"
        case .days7: "保留 7 天"
        }
    }
}

@MainActor @Observable
final class WorkspaceViewModel {
    private(set) var project: Project
    private var history: UndoStack<Project>
    private var adjusting = false
    var savedProject: Project
    var documentURL: URL?
    var customProjectName: String?
    private(set) var sessionID = UUID()
    var sources: [UUID: StereoBuffer] = [:]
    var waveforms: [UUID: WaveformPyramid] = [:]
    var selectedTrackID: UUID?
    var selectedClipID: UUID?
    var inspectorID: UUID?
    var calibrationID: UUID?
    enum Field: Hashable { case projectName, bpm, track(UUID), search }
    private(set) var focusedField: Field?
    var editingText: Bool { focusedField != nil || lyricsEditor != nil || videoCoverEditor != nil }
    @ObservationIgnored private var commitField: (() -> Void)?
    @ObservationIgnored private var commandAfterRename: (() -> Void)?
    let panels: StudioPanels
    var lyricsEditor: LyricsDraft?
    var videoCoverEditor: VideoCoverDraft? {
        didSet {
            guard let draft = oldValue, draft !== videoCoverEditor else { return }
            draft.stopPreview()
            // Cancel, Escape and successful export all end the same edit. A cancelled
            // destination panel or failed export leaves the draft open for retry.
            guard videoCoverEditor == nil, draft.config != draft.initialConfig else { return }
            commit { $0.videoCover = draft.config }
        }
    }
    var appearancePresented = false
    var timelineDragging = false
    var workspaceIsKey = true
    var shouldPauseParticles: Bool {
        #if ENABLE_SYSTEM_AUDIO_CAPTURE
        if capture.isPresented { return true }
        #endif
        return !workspaceIsKey || panels.isPresenting || calibrationID != nil || problem != nil || lyricsEditor != nil
            || videoCoverEditor != nil || exportProgress != nil || appearancePresented || timelineDragging || busy != nil
    }

    func setFocus(_ field: Field, active: Bool, commit: (() -> Void)? = nil) {
        if active {
            if focusedField != field { finishEditing() }
            focusedField = field
            commitField = commit
        } else if focusedField == field {
            finishEditing()
        }
    }

    func finishEditing(cancel: Bool = false) {
        let commit = commitField
        commitField = nil
        focusedField = nil
        if !cancel { commit?() }
    }

    /// A command shortcut can arrive before SwiftUI resigns the field editor.
    /// Flush the draft first and, for an on-disk rename, wait for the new URL.
    func commitBeforeCommand(_ retry: @escaping () -> Void) -> Bool {
        guard focusedField != nil else { return true }
        let renaming = focusedField == .projectName
        if renaming { commandAfterRename = retry }
        finishEditing()
        commandAfterRename = nil
        panels.workspace?.makeFirstResponder(nil)
        return !renaming || busy == nil
    }

    var snapEnabled = true
    var zoom = 6.0
    var pixelsPerSecond: Double { pow(2, zoom) }
    static let zoomRange = 2.0...10.0
    var busy: String?
    var exportProgress: ExportProgressState?
    @ObservationIgnored let openOutput: @MainActor (URL) -> Bool
    @ObservationIgnored let revealOutput: @MainActor (URL) -> Void
    var message: String?
    var problem: String?
    @ObservationIgnored let defaults: UserDefaults
    var tempCacheRetention: TempCacheRetention {
        didSet { defaults.set(tempCacheRetention.rawValue, forKey: "tempCacheRetentionHours") }
    }
    var tempCacheSizeText = "0 MB"
    var cleaningCache = false
    @ObservationIgnored var cacheTask: Task<Void, Never>?
    @ObservationIgnored var scratchLease: ScratchLease?
    @ObservationIgnored var graph: AudioGraphController?
    @ObservationIgnored let scratch: URL
    enum LastTransportMode { case play, record }

    var devices: DeviceSelection?
    var playing = false
    var playhead: Int64 = 0
    var lastTransportMode: LastTransportMode = .play
    var peaks: [UUID: StereoPeak] = [:]
    var countdown: CountInState?
    var take: Take?
    var lyricIndex: Int = 0
    @ObservationIgnored private var lyricStepAnchorDate = Date()
    @ObservationIgnored private var manualTimestampIndex: Int?
    @ObservationIgnored private var timedLyrics = false
    @ObservationIgnored private var estimatedLineDuration: Double?
    #if ENABLE_SYSTEM_AUDIO_CAPTURE
    @ObservationIgnored private(set) var captureProviders: [any CaptureSourceProvider] = []
    let capture = CaptureSession()

    convenience init(captureProviders: [any CaptureSourceProvider]) {
        self.init()
        self.captureProviders = captureProviders
    }
    #endif

    struct Take {
        let trackID: UUID
        let start: Int64
        let url: URL
        let compensation: Double
    }

    init(panels: StudioPanels? = nil, defaults: UserDefaults = .standard,
         scratchRoot: URL = FileManager.default.temporaryDirectory,
         openOutput: @escaping @MainActor (URL) -> Bool = { NSWorkspace.shared.open($0) },
         revealOutput: @escaping @MainActor (URL) -> Void = { NSWorkspace.shared.activateFileViewerSelecting([$0]) }) {
        self.panels = panels ?? StudioPanels()
        self.defaults = defaults
        self.openOutput = openOutput
        self.revealOutput = revealOutput
        scratch = scratchRoot.appendingPathComponent("VocalDesk-\(UUID())", isDirectory: true)
        tempCacheRetention = TempCacheRetention(rawValue: defaults.integer(forKey: "tempCacheRetentionHours")) ?? .onQuit
        let initial = StudioPreferences.makeConfiguredStudioProject(defaults: defaults)
        project = initial
        savedProject = initial
        history = UndoStack(initial)
        selectedTrackID = initial.tracks.first?.id
        snapEnabled = StudioPreferences.defaultSnapEnabled(defaults: defaults)
    }

    var isDirty: Bool { project != savedProject }
    var isRecording: Bool {
        #if ENABLE_SYSTEM_AUDIO_CAPTURE
        if capture.isRecording { return true }
        #endif
        return take != nil
    }
    var canStop: Bool { isRecording || playing || playhead != 0 }
    var canEdit: Bool {
        busy == nil && !isRecording && calibrationID == nil && lyricsEditor == nil
            && videoCoverEditor == nil && exportProgress == nil && !panels.isPresenting
    }
    var canUndo: Bool { canEdit && history.canUndo }
    var canRedo: Bool { canEdit && history.canRedo }
    var documentName: String {
        if let custom = customProjectName?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
            return custom
        }
        return documentURL?.deletingPathExtension().lastPathComponent ?? "未命名工程"
    }

    func renameProject(to rawName: String) {
        let cleaned = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
        guard canEdit, !cleaned.isEmpty, cleaned != documentName, cleaned != ".", cleaned != ".." else { return }
        guard let url = documentURL else {
            customProjectName = cleaned
            message = "工程已重命名为「\(cleaned)」"
            return
        }
        let dest = url.deletingLastPathComponent().appendingPathComponent(cleaned + ".vocaldesk", isDirectory: true)
        runIO("正在重命名工程") {
            try FileManager.default.moveItem(at: url, to: dest)
        } completion: { [self, commandAfterRename] _ in
            documentURL = dest
            customProjectName = nil
            message = "工程已重命名为「\(cleaned)」"
            // Reserve the next operation in this same main-actor turn.
            commandAfterRename?()
        }
    }

    func splitClip(trackID: UUID, clipID: UUID, atAudibleFrame audibleFrame: Int64) {
        guard canEdit,
              let track = track(trackID),
              let clip = track.clips.first(where: { $0.id == clipID }) else { return }
        let local = audibleFrame - track.latencyOffsetFrames
        guard let (left, right) = clip.split(at: local) else { return }
        select(trackID, clip: right.id)
        edit { project in
            guard let t = project.tracks.firstIndex(where: { $0.id == trackID }),
                  let c = project.tracks[t].clips.firstIndex(where: { $0.id == clipID }) else { return }
            project.tracks[t].clips.replaceSubrange(c...c, with: [left, right])
        }
    }

    func duplicateClip(trackID: UUID, clipID: UUID) {
        guard canEdit,
              let track = track(trackID),
              let clip = track.clips.first(where: { $0.id == clipID }) else { return }
        let copy = Clip(
            sourceID: clip.sourceID,
            name: clip.name,
            srcStartFrame: clip.srcStartFrame,
            lengthFrames: clip.lengthFrames,
            timelineStartFrame: clip.endFrame,
            fadeInFrames: clip.fadeInFrames,
            fadeOutFrames: clip.fadeOutFrames,
            gain: clip.gain
        )
        select(trackID, clip: copy.id)
        edit { project in
            guard let t = project.tracks.firstIndex(where: { $0.id == trackID }) else { return }
            project.tracks[t].clips.append(copy)
        }
    }

    func alignClipToZero(trackID: UUID, clipID: UUID) {
        guard canEdit, let track = track(trackID), track.clips.contains(where: { $0.id == clipID }) else { return }
        select(trackID, clip: clipID)
        let targetStart = max(0, -track.latencyOffsetFrames)
        edit { project in
            guard let t = project.tracks.firstIndex(where: { $0.id == trackID }),
                  let c = project.tracks[t].clips.firstIndex(where: { $0.id == clipID }) else { return }
            project.tracks[t].clips[c].timelineStartFrame = targetStart
        }
        if track.latencyOffsetFrames > 0 {
            message = "片段已到轨道起点。正延迟会让实际声音稍后开始。"
        }
    }

    func deleteClip(trackID: UUID, clipID: UUID) {
        guard canEdit else { return }
        edit { project in
            guard let t = project.tracks.firstIndex(where: { $0.id == trackID }),
                  let c = project.tracks[t].clips.firstIndex(where: { $0.id == clipID }) else { return }
            project.tracks[t].clips.remove(at: c)
            project.removeUnusedAssets()
        }
    }

    // MARK: - Lyrics Teleprompter

    var canPageLyrics: Bool {
        workspaceIsKey && lyricsVisible && !editingText && !panels.isPresenting && calibrationID == nil && problem == nil
    }

    var lyricsVisible: Bool { project.lyrics?.isVisible ?? false }

    func toggleLyricsVisibility() {
        updateLyrics { $0.isVisible.toggle() }
    }

    func updateLyrics(_ mutate: (inout LyricsDocument) -> Void) {
        guard canEdit else { return }
        edit { project in
            var doc = project.lyrics ?? LyricsDocument()
            mutate(&doc)
            project.lyrics = doc
        }
        resetLyricsScrollClock()
    }

    func applyLyricsEditor(rawText: String, secondsPerLine: Double, syncWithTimestamps: Bool, timeOffsetSec: Double,
                           parsed: LyricsParser.ParseResult? = nil) {
        guard canEdit else { return }
        updateLyrics { doc in
            if let parsed {
                doc.rawText = rawText
                doc.lines = parsed.lines
            } else {
                doc.applyRawText(rawText)
            }
            doc.secondsPerLine = min(15.0, max(1.0, secondsPerLine))
            doc.syncWithTimestamps = syncWithTimestamps
            doc.timeOffsetSec = min(10.0, max(-10.0, timeOffsetSec))
            doc.isVisible = true
        }
        lyricIndex = 0
    }

    func previousLyricLine() { stepLyric(by: -1) }
    func nextLyricLine() { stepLyric(by: 1) }

    private func stepLyric(by delta: Int) {
        guard let doc = project.lyrics, !doc.lines.isEmpty else { return }
        lyricIndex = min(doc.lines.count - 1, max(0, lyricIndex + delta))
        resetLyricsScrollClock()
        if timedLyrics && doc.syncWithTimestamps {
            manualTimestampIndex = doc.timestampLineIndex(at: Double(playhead) / Project.renderSampleRate)
        }
    }

    func resetLyricsScrollClock() {
        manualTimestampIndex = nil
        estimatedLineDuration = nil
        lyricStepAnchorDate = Date()
    }

    func syncLyricsDuringPlayback() {
        guard let doc = project.lyrics, doc.isVisible, doc.autoScrollEnabled, !doc.lines.isEmpty else { return }
        if countdown != nil { resetLyricsScrollClock(); return }
        if timedLyrics && doc.syncWithTimestamps {
            let playbackSec = Double(max(0, playhead)) / Project.renderSampleRate
            guard let idx = doc.timestampLineIndex(at: playbackSec), idx != manualTimestampIndex else { return }
            manualTimestampIndex = nil
            if lyricIndex != idx { lyricIndex = idx }
        } else if lyricIndex < doc.lines.count - 1 {
            let duration = estimatedLineDuration ?? doc.estimatedDuration(forLineAt: lyricIndex)
            estimatedLineDuration = duration
            if Date().timeIntervalSince(lyricStepAnchorDate) >= duration {
                lyricIndex += 1
                resetLyricsScrollClock()
            }
        }
    }

    private func clampLyricIndex() {
        let count = project.lyrics?.lines.count ?? 0
        if count == 0 {
            lyricIndex = 0
        } else {
            lyricIndex = min(max(0, lyricIndex), count - 1)
        }
    }

    var selectedTrack: Track? { project.tracks.first { $0.id == selectedTrackID } }
    var armedTrack: Track? { project.tracks.first(where: \.isArmed) ?? selectedTrack }
    var selectedClip: Clip? { selectedTrack?.clips.first { $0.id == selectedClipID } }
    var canMerge: Bool { canEdit && (selectedTrack?.clips.count ?? 0) > 1 }
    var canSplit: Bool {
        guard canEdit, let clip = selectedClip, let track = selectedTrack else { return false }
        let local = playhead - track.latencyOffsetFrames
        return local > clip.timelineStartFrame && local < clip.endFrame
    }

    var snapshot: RenderSnapshot { RenderSnapshot(project: project, sources: sources) }

    func select(_ trackID: UUID, clip: UUID? = nil) {
        selectedTrackID = trackID
        selectedClipID = clip
    }

    func setZoom(_ value: Double) {
        zoom = min(Self.zoomRange.upperBound, max(Self.zoomRange.lowerBound, value))
    }

    func track(_ id: UUID) -> Track? { project.tracks.first { $0.id == id } }

    func reset(to newProject: Project, url: URL?, buffers: [UUID: StereoBuffer] = [:],
               pyramids: [UUID: WaveformPyramid] = [:]) {
        stop()
        graph = nil
        sources = buffers
        waveforms = pyramids
        savedProject = newProject
        project = newProject
        timedLyrics = newProject.lyrics?.hasTimestamps == true
        history = UndoStack(newProject)
        adjusting = false
        finishEditing(cancel: true)
        customProjectName = nil
        lyricIndex = 0
        resetLyricsScrollClock()
        timelineDragging = false
        appearancePresented = false
        #if ENABLE_SYSTEM_AUDIO_CAPTURE
        capture.isPresented = false
        #endif
        snapEnabled = StudioPreferences.defaultSnapEnabled(defaults: defaults)
        sessionID = UUID()
        selectedTrackID = newProject.tracks.first?.id
        selectedClipID = nil
        inspectorID = nil
        documentURL = url
        message = nil
        zoom = 6
    }

    /// Publish slider changes live, but commit one history entry on mouse-up.
    func setAdjusting(_ active: Bool) {
        adjusting = active
        if !active && history.current != project { history.push(project) }
    }

    func edit(mixerID: UUID? = nil, _ change: (inout Project) -> Void) {
        guard canEdit else { return }
        commit(mixerID: mixerID, change)
    }

    private func commit(mixerID: UUID? = nil, _ change: (inout Project) -> Void) {
        var next = project
        change(&next)
        guard next != project else { return }
        if !adjusting { history.push(next) }
        publish(next, mixerID: mixerID)
    }

    func undo() {
        guard canEdit else { return }
        setAdjusting(false)
        if let previous = history.undo() { publish(previous) }
    }

    func redo() {
        guard canEdit else { return }
        setAdjusting(false)
        if let next = history.redo() { publish(next) }
    }

    private func publish(_ next: Project, mixerID: UUID? = nil) {
        let changedLyrics = project.lyrics != next.lyrics
        var previous = project
        previous.lyrics = next.lyrics
        previous.videoCover = next.videoCover
        project = next
        if changedLyrics {
            timedLyrics = next.lyrics?.hasTimestamps == true
            clampLyricIndex()
            resetLyricsScrollClock()
        }
        if selectedTrack == nil { selectedTrackID = next.tracks.first?.id }
        if selectedClip == nil { selectedClipID = nil }
        if let id = inspectorID, track(id) == nil { inspectorID = nil }
        message = nil
        guard let graph, previous != next else { return }
        do {
            if let id = mixerID, let track = track(id) {
                try graph.updateMixer(trackID: id, isMuted: track.isMuted, isSolo: track.isSolo,
                                      volume: track.volume, pan: track.pan, fxState: track.fxState)
            } else {
                try graph.replaceSnapshot(snapshot)
            }
        } catch {
            graph.stop()
            self.graph = nil
            clearTransport()
            report(error)
        }
    }

    func updateTrack(_ id: UUID, mixer: Bool = false, _ change: (inout Track) -> Void) {
        edit(mixerID: mixer ? id : nil) { project in
            if let index = project.tracks.firstIndex(where: { $0.id == id }) {
                change(&project.tracks[index])
            }
        }
    }

    func updateFX(on id: UUID, _ change: (inout VocalFXState) -> Void) {
        updateTrack(id, mixer: true) { change(&$0.fxState) }
    }

    func applyPreset(_ preset: VocalFXPreset, on id: UUID) {
        updateFX(on: id) { $0 = preset.state }
    }

    func restorePreset(on id: UUID) {
        guard let fx = track(id)?.fxState else { return }
        let base = VocalFXPreset.builtIns.first { $0.id == fx.modifiedFrom } ?? .dry
        applyPreset(base, on: id)
    }

    func addTrack(_ role: Track.Role) {
        guard canEdit else { return }
        let prefix = role == .backing ? "伴奏" : "人声"
        var n = project.tracks.contains { $0.name == prefix } ? 2 : 1
        while project.tracks.contains(where: { $0.name == "\(prefix) \(n)" }) { n += 1 }
        let track = Track(name: "\(prefix) \(n)", role: role, isArmed: role == .vocal,
                          fxState: role == .vocal ? StudioPreferences.vocalPreset(defaults: defaults).state : .init())
        edit { project in
            if track.isArmed { for i in project.tracks.indices { project.tracks[i].isArmed = false } }
            project.tracks.append(track)
        }
        select(track.id)
    }

    func removeTrack(_ id: UUID) {
        edit { project in
            project.tracks.removeAll { $0.id == id }
            if !project.tracks.contains(where: \.isArmed),
               let vocal = project.tracks.firstIndex(where: { $0.role == .vocal }) {
                project.tracks[vocal].isArmed = true
            }
            project.removeUnusedAssets()
        }
    }

    func renameTrack(_ id: UUID, to name: String) {
        let cleaned = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleaned.isEmpty { updateTrack(id) { $0.name = cleaned } }
    }

    func setLatency(_ ms: Double, on id: UUID) {
        updateTrack(id) { $0.latencyOffsetMs = min(200, max(-200, ms)) }
    }

    func splitClip() {
        guard let trackID = selectedTrackID, let clipID = selectedClipID else { return }
        splitClip(trackID: trackID, clipID: clipID, atAudibleFrame: playhead)
    }

    func deleteClip() {
        guard let trackID = selectedTrackID, let clipID = selectedClipID else { return }
        deleteClip(trackID: trackID, clipID: clipID)
    }

    func commit(_ drag: TimelineEdit, result: Clip, destination: UUID) {
        guard canEdit else { return }
        edit { drag.apply(result, to: destination, in: &$0) }
        select(destination, clip: result.id)
    }

    func report(_ error: Error) {
        switch error {
        case AudioError.microphonePermissionRequired: problem = "请在“系统设置”的“隐私与安全性”中允许 VocalDesk 使用麦克风。"
        case AudioError.inputUnavailable: problem = "没有可用的麦克风，请检查输入设备。"
        case AudioError.outputUnavailable: problem = "没有可用的播放设备，请检查音频输出。"
        case AudioError.audioComponentsUnavailable: problem = "系统音频组件不可用，请在 Mac 上重新打开应用。"
        case AudioError.emptyAudio: problem = "没有读到音频，请检查文件或录制时长。"
        case AudioError.unsupportedFormat, AudioError.conversionFailed: problem = "无法读取音频，请检查文件格式。"
        case AudioError.captureOverrun: problem = "写入速度不足，录音可能有缺失。"
        case AudioError.deviceProperty: problem = "无法读取音频设备参数，请检查设备连接。"
        case AudioError.renderFailed, AudioError.invalidRange: problem = "无法渲染这段音频，请检查片段范围。"
        case is ProjectPersistence.Failure, is DecodingError: problem = "工程或音频缓存不完整，或版本不兼容。"
        default: problem = error.localizedDescription
        }
        // Keep the subtitle edits available for a retry and show the error in the open sheet.
        if let videoCoverEditor {
            videoCoverEditor.error = problem
            problem = nil
        }
    }
}

extension Project {
    mutating func removeUnusedAssets() {
        // Buffers stay alive for undo/redo, but deleted audio is not exported with Save As.
        let used = Set(tracks.flatMap(\.clips).map(\.sourceID))
        assets.removeAll { !used.contains($0.id) }
    }
}
