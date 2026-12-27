import Foundation
import Testing
import VocalDeskCore
@testable import VocalDeskApp

@MainActor
private final class PreviewClock: CoverPreviewPlayer {
    var currentTime = 0.0
    var isPlaying = false
    var failed = false
    var cutoff: Double?
    var plays = 0
    var stops = 0

    func play(from time: Double, until end: Double?) {
        currentTime = time
        cutoff = end
        plays += 1
        isPlaying = true
    }
    func setEnd(_ end: Double?) { cutoff = end }
    func pause() { isPlaying = false }
    func stop() { stops += 1; isPlaying = false }
}

@MainActor
struct CoverPreviewTests {
    private func makeDraft(_ clock: PreviewClock) -> VideoCoverDraft {
        let id = UUID()
        let length = 6 * 48_000
        let track = Track(name: "试音", clips: [Clip(sourceID: id, lengthFrames: Int64(length))])
        let snapshot = RenderSnapshot(project: Project(isMetronomeEnabled: true, countInBars: 2, tracks: [track]),
                                      sources: [id: StereoBuffer(mono: Array(repeating: 0.1, count: length))])
        let screens = [SubtitleScreen(text: "一", startSec: 1, durationSec: 2),
                       SubtitleScreen(text: "二", startSec: 3, durationSec: 2)]
        return VideoCoverDraft(snapshot: snapshot, config: VideoCoverConfig(screens: screens), player: clock)
    }

    @Test func followsPlayerThroughIntroFadesGapsAndReplay() {
        let clock = PreviewClock()
        let draft = makeDraft(clock)
        let screens = draft.config.screens
        #expect(draft.previewTime == 0 && draft.activeScreenID == nil)
        draft.togglePreview()
        clock.currentTime = 1.125
        draft.syncPreview()
        #expect(draft.previewTime == 1.125 && draft.previewCue?.alpha == 128)
        #expect(draft.activeScreenID == screens[0].id)
        clock.currentTime = 3
        draft.syncPreview()
        #expect(draft.activeScreenID == screens[1].id && draft.previewCue?.alpha == 0)
        clock.currentTime = 5
        draft.syncPreview()
        #expect(draft.activeScreenID == nil && draft.previewPlaying)
        clock.currentTime = 0
        clock.isPlaying = false
        draft.syncPreview()
        #expect(!draft.previewPlaying && draft.previewTime == draft.audioDuration)
        draft.togglePreview()
        #expect(draft.previewPlaying && clock.currentTime == 0 && clock.plays == 2)
        clock.currentTime = 2.5
        draft.togglePreview()
        #expect(!clock.isPlaying && draft.previewTime == 2.5)
        draft.stopPreview()
    }

    @Test func jumpScrubAndOverlappingScreensUseTheLatestStart() {
        let clock = PreviewClock()
        let draft = makeDraft(clock)
        let screens = draft.config.screens
        draft.selectScreen(screens[1].id)
        #expect(draft.selectedID == screens[1].id && draft.previewTime == 3 && !clock.isPlaying)
        draft.selectScreen(screens[0].id, audition: true)
        #expect(clock.currentTime == 1 && clock.isPlaying)
        draft.selectScreen(screens[1].id)
        #expect(clock.currentTime == 3 && clock.isPlaying && clock.cutoff == nil)
        draft.config.screens[0].durationSec = 4
        draft.seekPreview(to: 2.875)
        #expect(draft.previewCue?.alpha == 128 && clock.currentTime == 2.875)
        draft.seekPreview(to: 3)
        #expect(draft.activeScreenID == screens[1].id)
        draft.seekPreview(to: -1)
        #expect(clock.currentTime == 0 && draft.activeScreenID == nil)
        draft.seekPreview(to: 100)
        #expect(draft.previewTime == 6 && !clock.isPlaying && !draft.previewPlaying)
    }

    @Test func lineStopsExactlyAtItsEndEvenWhenTheFrameIsLate() {
        let clock = PreviewClock()
        let draft = makeDraft(clock)
        let screens = draft.config.screens
        draft.selectScreen(screens[0].id, audition: true)
        #expect(draft.auditioningID == screens[0].id && !draft.playingSong)
        #expect(clock.currentTime == 1 && clock.cutoff == 3 && clock.isPlaying)
        clock.currentTime = 3.07
        draft.syncPreview()
        #expect(draft.previewTime == 3 && !clock.isPlaying && !draft.previewPlaying)
        #expect(draft.auditioningID == nil)

        draft.config.screens[0].durationSec = 4
        draft.selectScreen(screens[0].id, audition: true)
        #expect(clock.cutoff == 3) // next cue takes priority over overlapping lyrics
        draft.config.screens[1].durationSec = 5
        draft.selectScreen(screens[1].id, audition: true)
        #expect(clock.currentTime == 3 && clock.cutoff == 6)
        clock.isPlaying = false
        draft.syncPreview()
        #expect(draft.previewTime == draft.audioDuration && !draft.previewPlaying)
    }

    @Test func repeatingALineStopsAndSwitchingMovesTheCutoff() {
        let clock = PreviewClock()
        let draft = makeDraft(clock)
        let screens = draft.config.screens
        draft.selectScreen(screens[1].id, audition: true)
        clock.currentTime = 4.25
        draft.selectScreen(screens[0].id, audition: true)
        #expect(clock.currentTime == 1 && clock.cutoff == 3 && clock.isPlaying)
        #expect(draft.auditioningID == screens[0].id)
        clock.currentTime = 1.75
        draft.selectScreen(screens[0].id, audition: true)
        #expect(!clock.isPlaying && !draft.previewPlaying && draft.auditioningID == nil)
        #expect(draft.previewTime == 1.75)
    }

    @Test func liveEditsRescheduleTheCutWithoutRestartingTheLine() {
        let clock = PreviewClock()
        let draft = makeDraft(clock)
        let first = draft.config.screens[0]
        draft.selectScreen(first.id, audition: true)
        clock.currentTime = 2.8
        draft.adjust(first, by: 0.5)
        #expect(clock.cutoff == 3.5 && clock.plays == 1)
        clock.currentTime = 3.2
        draft.syncPreview()
        #expect(draft.previewPlaying && draft.activeScreenID == first.id)
        draft.adjust(first, by: -0.1)
        #expect(clock.cutoff == 3.4 && clock.currentTime == 3.2 && clock.plays == 1)
        draft.adjust(first, by: -0.5)
        #expect(!clock.isPlaying && !draft.previewPlaying && draft.previewTime == 2.9)
    }

    @Test func fullSongAndScrubberReleaseTheLineBoundary() {
        for scrub in [false, true] {
            let clock = PreviewClock()
            let draft = makeDraft(clock)
            let screens = draft.config.screens
            draft.selectScreen(screens[0].id, audition: true)
            clock.currentTime = 1.9
            if scrub { draft.seekPreview(to: 2.5) } else { draft.togglePreview() }
            #expect(clock.currentTime == (scrub ? 2.5 : 1.9) && clock.cutoff == nil)
            #expect(draft.playingSong && draft.auditioningID == nil)
            clock.currentTime = 3.25
            draft.syncPreview()
            #expect(clock.isPlaying && draft.activeScreenID == screens[1].id)
            draft.togglePreview()
            #expect(!clock.isPlaying && draft.previewTime == 3.25)
        }
    }

    @Test func handlesCommandsBetweenTheAudioStopAndTheNextFrame() {
        let clock = PreviewClock()
        let draft = makeDraft(clock)
        let first = draft.config.screens[0]
        draft.selectScreen(first.id, audition: true)
        clock.currentTime = 3
        clock.isPlaying = false
        draft.adjust(first, by: 0.5)
        #expect(!draft.previewPlaying && draft.previewTime == 3)
        draft.selectScreen(first.id, audition: true)
        clock.currentTime = 3.5
        clock.isPlaying = false
        draft.togglePreview()
        #expect(draft.playingSong && clock.isPlaying && clock.cutoff == nil && clock.currentTime == 3.5)
    }

    @Test func splitDeleteAndSpaceKeepTheStopWithTheAuditionedLine() {
        let clock = PreviewClock()
        let draft = makeDraft(clock)
        let first = draft.config.screens[0].id
        draft.selectScreen(first, audition: true)
        draft.insertScreen()
        #expect(draft.auditioningID == first && clock.cutoff == 2 && clock.plays == 1)
        draft.togglePreview(fromKeyboard: true)
        #expect(!clock.isPlaying && draft.auditioningID == nil)
        draft.selectScreen(first, audition: true)
        draft.removeScreen(first)
        #expect(!clock.isPlaying && draft.auditioningID == nil)
        draft.config.screens[1].startSec = 1
        #expect(!draft.canAudition(draft.config.screens[0].id))
    }

    @Test func editsReflowAroundTheRunningClockWithoutSeeking() {
        let clock = PreviewClock()
        let draft = makeDraft(clock)
        let screens = draft.config.screens
        draft.togglePreview()
        clock.currentTime = 3.125
        draft.syncPreview()
        #expect(draft.activeScreenID == screens[1].id)
        draft.adjust(screens[0], by: 0.5)
        #expect(draft.activeScreenID == screens[0].id && draft.previewCue?.alpha == 255)
        draft.adjust(draft.config.screens[0], by: -0.5)
        #expect(draft.activeScreenID == screens[1].id && draft.previewCue?.alpha == 128)
        #expect(draft.selectedID == screens[0].id)
        #expect(draft.previewTime == 3.125 && clock.currentTime == 3.125)
        #expect(clock.isPlaying && clock.plays == 1 && clock.stops == 0)
        draft.stopPreview()
    }

    @Test func openingPausesTheWorkspaceAndCancelInvalidatesPendingPlay() async throws {
        let model = WorkspaceViewModel()
        let plan = makeDraft(PreviewClock()).snapshot
        model.reset(to: plan.project, url: nil, buffers: plan.sources)
        model.playhead = 12_345
        model.playing = true
        model.openVideoCoverExport()
        #expect(!model.playing && model.playhead == 12_345)
        for _ in 0..<100 where model.busy != nil { try await Task.sleep(for: .milliseconds(5)) }
        let draft = try #require(model.videoCoverEditor)
        draft.togglePreview()
        #expect(draft.preparingPreview && draft.previewPlaying)
        model.videoCoverEditor = nil
        await Task.yield()
        #expect(!draft.preparingPreview && !draft.previewPlaying && draft.mix == nil)
        #expect(!model.isDirty && !model.canUndo && model.playhead == 12_345)
    }

    @Test func cancelAndSavePanelStopImmediatelyWithoutEditingWorkspace() async throws {
        let panels = StudioPanels { _, _, reply in reply(.cancel) }
        let model = WorkspaceViewModel(panels: panels)
        let original = model.project
        model.playhead = 42_000
        for export in [false, true] {
            let clock = PreviewClock()
            let draft = makeDraft(clock)
            model.videoCoverEditor = draft
            draft.selectScreen(draft.config.screens[1].id, audition: true)
            #expect(clock.isPlaying)
            if export { model.chooseVideoDestination() } else { model.videoCoverEditor = nil }
            #expect(!clock.isPlaying && !draft.previewPlaying && clock.stops == 1)
            if export {
                #expect(panels.isPresenting)
                for _ in 0..<100 where panels.isPresenting {
                    try await Task.sleep(for: .milliseconds(5))
                }
                #expect(!panels.isPresenting && model.videoCoverEditor === draft && !clock.isPlaying)
                model.videoCoverEditor = nil
            }
            #expect(model.playhead == 42_000 && model.project == original)
            #expect(!model.isDirty && !model.canUndo && !model.canRedo)
        }
    }
}
