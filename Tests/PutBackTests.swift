import Foundation
import Testing

// Undo and Put Back for files trashed from the list.
@MainActor
@Suite struct PutBackTests {
    private let folder: TemporaryFolder
    private let trash: TemporaryFolder
    private let model: StitchModel
    private let undo = UndoManager()

    init() throws {
        let trash = try TemporaryFolder()
        self.trash = trash
        folder = try TemporaryFolder()
        model = StitchModel()
        model.useGlobalShortcuts = false
        model.recordingsFolder = folder.url
        model.screenshotsFolder = folder.url
        model.undoManager = undo
        model.moveToTrash = { url in
            let place = trash.file(url.lastPathComponent)
            try FileManager.default.moveItem(at: url, to: place)
            return place
        }
    }

    private func file(_ name: String) throws -> URL {
        let url = folder.file(name).standardizedFileURL
        try Data(name.utf8).write(to: url)
        return url
    }

    // The app's event loop makes each event a group. The tests' has no events.
    private func step(_ action: () -> Void) {
        undo.groupsByEvent = false
        undo.beginUndoGrouping()
        action()
        undo.endUndoGrouping()
    }

    private func exists(_ file: URL) -> Bool { FileManager.default.fileExists(atPath: file.path) }

    @Test func undoBringsEachTrashBackAsItWas() throws {
        let a = try file("a.mp4"), b = try file("b.mp4"), c = try file("c.png")
        let record = HiddenRecord(texts: ["9611"], places: [])
        [a, b, c].forEach(model.addReady)
        model.stitchedVideos = [a, b]
        model.sessionOutputs = [a, b]
        model.hiddenRecords = [a: record]
        step { model.trashSaved([a]) }
        #expect(model.notice == "Moved “a” to the Trash." && model.justTrashed != nil)
        #expect(undo.undoMenuItemTitle.contains("Move to Trash"))
        step { model.trashSaved([b, c]) }
        #expect(model.notice == "Moved 2 files to the Trash.")
        #expect(model.readyFiles.isEmpty && model.stitchedVideos.isEmpty)
        undo.undo()
        #expect(model.readyFiles == [b, c] && model.stitchedVideos == [b])
        #expect(model.librarySelection == [b, c] && model.notice == nil)
        #expect(!exists(a) && exists(b) && exists(c))
        undo.undo()
        #expect(model.readyFiles == [a, b, c] && model.stitchedVideos == [a, b] && model.sessionOutputs == [a, b])
        #expect(model.hiddenRecords == [a: record])
        #expect(try Data(contentsOf: a) == Data("a.mp4".utf8))
        #expect(!undo.canUndo && undo.canRedo)
        undo.redo()
        #expect(!exists(a) && model.readyFiles == [b, c] && undo.canUndo)
    }

    @Test func putBackInTheNoticeLeavesNothingToUndo() throws {
        let a = try file("a.mp4")
        step { model.trashSaved([a]) }
        let trash = try #require(model.justTrashed)
        model.putBack(trash)
        #expect(exists(a) && model.notice == nil && model.justTrashed == nil && !undo.canUndo)
    }

    @Test func puttingBackNeverReplacesAFile() throws {
        let a = try file("a.mp4"), b = try file("b.mp4"), c = try file("c.mp4")
        step { model.trashSaved([a, b, c]) }
        try Data("new".utf8).write(to: a)
        try FileManager.default.removeItem(at: trash.file("b.mp4"))
        undo.undo()
        #expect(try Data(contentsOf: a) == Data("new".utf8))
        #expect(exists(trash.file("a.mp4")) && exists(c))
        #expect(model.warning == "Couldn't put back “a.mp4”, since another file has its name now. It's still in the Trash.\n"
            + "Couldn't put back “b.mp4”. It's no longer in the Trash.")
        #expect(model.librarySelection == [c])
    }

    // It comes back to the list, but the new session doesn't own it, so clearing that one can't trash it.
    @Test func aFileFromAnEarlierSessionStaysOutOfTheNewOne() throws {
        let a = try file("a.mp4"), record = HiddenRecord(texts: ["9611"], places: [])
        model.addReady(a)
        model.sessionOutputs = [a]
        model.hiddenRecords = [a: record]
        step { model.trashSaved([a]) }
        model.clearSession(.keepFiles)
        undo.undo()
        #expect(exists(a) && model.readyFiles.isEmpty && model.sessionOutputs.isEmpty)
        #expect(model.hiddenRecords == [a: record])
    }

    // Undo after taking a clip out brings back the clip, or nothing once that's no longer offered, never an older file.
    @Test func takingClipsOutIsUndoneFirst() throws {
        let a = try file("a.mp4"), clip = makeClip("1.mov")
        model.items = [.clip(clip)]
        step { model.trashSaved([a]) }
        // Dropping the earlier undo would close a step's own group.
        undo.groupsByEvent = true
        model.remove([clip.id])
        #expect(model.clips.isEmpty && undo.undoMenuItemTitle.contains("Remove from List"))
        undo.undo()
        #expect(model.clips == [clip] && !undo.canUndo)
        model.remove([clip.id])
        model.notice = nil
        undo.undo()
        #expect(model.clips.isEmpty && !undo.canUndo && !exists(a))
    }
}
