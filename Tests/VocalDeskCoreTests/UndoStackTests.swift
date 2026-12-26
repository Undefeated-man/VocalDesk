import Testing
import VocalDeskCore

@Test func boundedHistory() {
    var history = UndoStack(0, limit: 2)
    for state in 1...3 { history.push(state) }
    #expect(history.undo() == 2)
    #expect(history.undo() == 1)
    #expect(history.undo() == nil)
    #expect(history.redo() == 2)
    history.push(4)
    #expect(!history.canRedo)
    #expect(history.current == 4)
}

@Test func projectHistoryKeepsIndependentValueCopies() {
    var project = Project(tracks: [Track(name: "Take")])
    var history = UndoStack(project)
    project.tracks[0].volume = 0.5
    history.push(project)
    project.tracks[0].name = "Edited"
    #expect(history.undo()?.tracks[0].volume == 1)
    #expect(history.redo()?.tracks[0].name == "Take")
    #expect(history.current.tracks[0].volume == 0.5)
    #expect(history.current.sampleRate == 48_000 && history.current.bpm == 120)
}
