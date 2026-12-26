import AppKit
import Observation
import VocalDeskCore

@MainActor @Observable
final class WorkspaceViewModel {
    private(set) var project: Project
    private var history: UndoStack<Project>
    private var adjusting = false
    var savedProject: Project
    var documentURL: URL?
    private(set) var sessionID = UUID()
    var sources: [UUID: StereoBuffer] = [:]
    var waveforms: [UUID: WaveformPyramid] = [:]
    var selectedTrackID: UUID?
    var selectedClipID: UUID?
    var inspectorID: UUID?
    var calibrationID: UUID?
    var editingText = false
    var snapEnabled = true
    var zoom = 6.0
    var pixelsPerSecond: Double { pow(2, zoom) }
    static let zoomRange = 2.0...10.0
    var busy: String?
    var message: String?
    var problem: String?

    @ObservationIgnored var graph: AudioGraphController?
    @ObservationIgnored let scratch = FileManager.default.temporaryDirectory
        .appendingPathComponent("VocalDesk-\(UUID())", isDirectory: true)
    var devices: DeviceSelection?
    var playing = false
    var playhead: Int64 = 0
    var peaks: [UUID: StereoPeak] = [:]
    var countdown: CountInState?
    var take: Take?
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

    init() {
        let initial = Project.makeDefaultVocalStudio()
        project = initial
        savedProject = initial
        history = UndoStack(initial)
        selectedTrackID = initial.tracks.first?.id
    }

    var isDirty: Bool { project != savedProject }
    var isRecording: Bool {
        #if ENABLE_SYSTEM_AUDIO_CAPTURE
        if capture.isRecording { return true }
        #endif
        return take != nil
    }
    var canStop: Bool { isRecording || playing || playhead != 0 }
    var canEdit: Bool { busy == nil && !isRecording && calibrationID == nil }
    var canUndo: Bool { canEdit && history.canUndo }
    var canRedo: Bool { canEdit && history.canRedo }
    var documentName: String { documentURL?.deletingPathExtension().lastPathComponent ?? "未命名工程" }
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
        history = UndoStack(newProject)
        adjusting = false
        editingText = false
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
        project = next
        if selectedTrack == nil { selectedTrackID = next.tracks.first?.id }
        if selectedClip == nil { selectedClipID = nil }
        if let id = inspectorID, track(id) == nil { inspectorID = nil }
        message = nil
        guard let graph else { return }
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
        let track = Track(name: "\(prefix) \(n)", role: role, isArmed: role == .vocal)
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
        guard canEdit, let track = selectedTrack, let clip = selectedClip,
              let (left, right) = clip.split(at: playhead - track.latencyOffsetFrames) else { return }
        updateTrack(track.id) { track in
            guard let index = track.clips.firstIndex(of: clip) else { return }
            track.clips.replaceSubrange(index...index, with: [left, right])
        }
        select(track.id, clip: right.id)
    }

    func deleteClip() {
        guard let id = selectedClipID, let track = selectedTrack else { return }
        edit { project in
            if let index = project.tracks.firstIndex(where: { $0.id == track.id }) {
                project.tracks[index].clips.removeAll { $0.id == id }
                project.removeUnusedAssets()
            }
        }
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
    }
}

extension Project {
    mutating func removeUnusedAssets() {
        // Buffers stay alive for undo/redo, but deleted audio is not exported with Save As.
        let used = Set(tracks.flatMap(\.clips).map(\.sourceID))
        assets.removeAll { !used.contains($0.id) }
    }
}
