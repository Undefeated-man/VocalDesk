import AVFAudio
import Foundation
import Testing
import VocalDeskCore

@Test func defaultVocalStudioIsArmed() {
    let project = Project.makeDefaultVocalStudio()
    #expect(project.tracks.map(\.name) == ["伴奏", "人声 1"])
    #expect(project.tracks.map(\.role) == [.backing, .vocal])
    #expect(project.tracks.map(\.isArmed) == [false, true])
    #expect(project.tracks[0].id != project.tracks[1].id)
    #expect(project.sampleRate == 48_000 && project.timeSignatureNumerator == 4)
}

@Test func legacyProjectDecodesWithoutVideoCover() throws {
    let legacy = Data(#"{"sampleRate":48000,"bpm":120,"tracks":[],"assets":[]}"#.utf8)
    let project = try JSONDecoder().decode(Project.self, from: legacy)
    #expect(project.videoCover == nil)
}

@Test func videoCoverRoundTripsInProjectPackage() throws {
    try withAudioFolder { folder in
        let package = folder.appendingPathComponent("夜航.vocaldesk")
        let image = folder.appendingPathComponent("封面 #1.png")
        let video = folder.appendingPathComponent("夜景 01.mov")
        let config = VideoCoverConfig(
            aspectRatio: .portrait9x16, coverImageURL: image, title: "夜航", subtitle: "演唱者",
            backdropDimming: 0.635, screens: [
                SubtitleScreen(text: "改过的第一句", startSec: 1.012345, durationSec: 3.16875),
                SubtitleScreen(text: "第二句\n换行", startSec: 5.75, durationSec: 1.9375)
            ], fontStyle: .kaiti, backgroundStyle: .customVideo, backgroundVideoURL: video)
        let store = ProjectPersistence()
        try store.save(Project(videoCover: config), to: package)
        let loaded = try store.load(from: package)
        // Media are external references. Availability is checked when the editor opens.
        #expect(loaded.project.videoCover == config)
        #expect(loaded.warnings.isEmpty)
    }
}

@MainActor @Test func packageRoundTripAndMissingAudio() throws {
    try withAudioFolder { folder in
        let package = folder.appendingPathComponent("我的录音.vocaldesk")
        let store = ProjectPersistence()
        var project = Project.makeDefaultVocalStudio()
        project.bpm = 119.5
        project.timeSignatureNumerator = 3
        project.isMetronomeEnabled = true
        project.metronomeVolume = 0.42
        project.countInBars = 2
        let a = AudioSourceAsset(originalName: "a.wav", cachedFileName: "a.caf", frameCount: 4127)
        let b = AudioSourceAsset(originalName: "b.wav", cachedFileName: "b.caf", frameCount: 2)
        project.assets = [a, b]
        project.tracks[0].clips = [Clip(sourceID: a.id, lengthFrames: 4127, fadeOutFrames: 120)]
        project.tracks[1].clips = [Clip(sourceID: b.id, lengthFrames: 2, timelineStartFrame: 99)]
        let samples = (0..<4127).map { Float($0) / 5000 }
        let sources = [a.id: StereoBuffer(left: samples, right: samples.map { -$0 }),
                       b.id: StereoBuffer(mono: [0.25, 0.5])]
        try store.save(project, sources: sources, to: package)
        let url = package.appendingPathComponent("Audio/a.caf")
        let file = try AVAudioFile(forReading: url)
        #expect(file.fileFormat.commonFormat == .pcmFormatFloat32)
        #expect(file.fileFormat.channelCount == 2 && file.fileFormat.sampleRate == 48_000)
        #expect(try Data(contentsOf: url).prefix(4) == Data("caff".utf8))
        project.tracks[1].pan = -0.25
        try store.save(project, to: package)
        let loaded = try store.load(from: package)
        #expect(loaded.project == project)
        #expect(loaded.sources == sources)
        #expect(loaded.waveforms == sources.mapValues(WaveformPyramid.init(buffer:)))
        #expect(loaded.warnings.isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: package.path).sorted() == ["Audio", "project.json"])

        try FileManager.default.removeItem(at: url)
        let partial = try store.load(from: package)
        #expect(partial.project == project)
        #expect(partial.warnings == [.missingAudio(assetID: a.id, cachedFileName: "a.caf")])
        #expect(partial.sources.count == 1 && partial.sources[b.id] == sources[b.id])
        #expect(partial.waveforms.count == 1 && partial.waveforms[b.id] == loaded.waveforms[b.id])
        let renderer = TimelineRenderer(snapshot: RenderSnapshot(project: partial.project, sources: partial.sources))
        let backing = render(renderer, start: 98, count: 3, trackID: project.tracks[0].id)
        let vocal = render(renderer, start: 98, count: 3, trackID: project.tracks[1].id)
        #expect(backing.left == [0, 0, 0])
        #expect(vocal.left == [0, 0.25, 0.5])
    }
}

@MainActor @Test func packageRejectsInvalidSaveAndFutureSchema() throws {
    try withAudioFolder { folder in
        let package = folder.appendingPathComponent("song.vocaldesk")
        let store = ProjectPersistence()
        try store.save(Project(), to: package)
        let asset = AudioSourceAsset(originalName: "take", cachedFileName: "../../escape.caf", frameCount: 1)
        #expect(throws: ProjectPersistence.Failure.invalidAsset(asset.id)) {
            try store.save(Project(assets: [asset]), sources: [asset.id: StereoBuffer(mono: [1])], to: package)
        }
        #expect(try store.load(from: package).project == Project())
        let json = package.appendingPathComponent("project.json")
        try Data(#"{"version":42}"#.utf8).write(to: json)
        #expect(throws: ProjectPersistence.Failure.unsupportedVersion(42)) { try store.load(from: package) }
    }
}

@MainActor @Test func saveStagesBouncesAndPreservesPreviousTakeOnValidationFailure() throws {
    try withAudioFolder { folder in
        let package = folder.appendingPathComponent("Session.vocaldesk")
        let store = ProjectPersistence()
        let wav = AudioSourceAsset(originalName: "bounce.wav", cachedFileName: "take.wav", frameCount: 2)
        let original = StereoBuffer(mono: [0.5, -0.5])
        var saved = try store.save(Project(assets: [wav]), sources: [wav.id: original], to: package)
        #expect(saved.assets.first?.cachedFileName == wav.id.uuidString + ".caf")
        let absent = AudioSourceAsset(originalName: "missing", cachedFileName: "other.caf", frameCount: 2)
        saved.assets.append(absent)
        #expect(throws: ProjectPersistence.Failure.missingSource(absent.id)) {
            try store.save(saved, sources: [wav.id: StereoBuffer(mono: [1, 1])], to: package)
        }
        let loaded = try store.load(from: package)
        #expect(loaded.project.assets.count == 1)
        #expect(loaded.sources[wav.id] == original)
        #expect(try FileManager.default.contentsOfDirectory(atPath: package.path).sorted() == ["Audio", "project.json"])
    }
}
