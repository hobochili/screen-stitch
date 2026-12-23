import Foundation
import Testing

// The recordings kept for a week after their MP4s are saved: above all, what must never be deleted.
@MainActor
@Suite(.serialized) struct KeptOriginalTests {
    private let folder: TemporaryFolder
    private let trash: TemporaryFolder
    private let model: StitchModel
    private let undo = UndoManager()
    private let later = Date(timeIntervalSinceNow: 8 * 24 * 3600)

    init() throws {
        let trash = try TemporaryFolder()
        self.trash = trash
        folder = try TemporaryFolder()
        model = StitchModel()
        model.useGlobalShortcuts = false
        model.keepsOriginals = false
        StitchModel.defaults.removeObject(forKey: "keepsOriginals")
        model.recordingsFolder = folder.url
        model.screenshotsFolder = folder.url.appendingPathComponent("Screenshots")
        model.undoManager = undo
        model.moveToTrash = { url in
            let place = trash.file(url.lastPathComponent)
            try FileManager.default.moveItem(at: url, to: place)
            return place
        }
    }

    private func file(_ name: String) throws -> URL {
        let url = folder.file(name)
        try Data(name.utf8).write(to: url)
        return url.standardizedFileURL
    }

    // A recording and its MP4, written down as if the MP4 had just been saved.
    @discardableResult
    private func keep(_ name: String, texts: [String] = [], forGood: Bool = false) throws -> (original: URL, video: URL) {
        let original = try file("\(name).mov"), video = try file("\(name).mp4")
        try writeDown(original, video, texts: texts, forGood: forGood)
        return (original, video)
    }

    private func writeDown(_ original: URL, _ video: URL, texts: [String] = [], forGood: Bool = false) throws {
        model.originals.append(KeptOriginal(file: original, stamp: try #require(FileStamp(of: original)), video: try #require(FileStamp(of: video)),
                                            texts: texts, saved: Date(), deleteAfter: forGood ? nil : Date(timeIntervalSinceNow: KeptOriginal.week)))
    }

    private func exists(_ file: URL) -> Bool { SafeFile.exists(file) }

    private func clip(_ url: URL) -> Clip {
        Clip(url: url, date: Date(), duration: 1, width: 320, height: 240, videoStream: 0, audioStreams: 0, fileSize: 0)
    }

    private func settle(until done: () -> Bool) async {
        for _ in 0..<4800 where !done() {
            try? await Task.sleep(for: .milliseconds(25))
        }
    }

    // MARK: What's deleted, and what never is

    @Test func onlyWhatWasWrittenDownIsDeleted() throws {
        let kept = try keep("Screen Stitch 2026-12-02 at 9.14.08 AM")
        let older = try file("Screen Stitch 2026-11-02 at 9.14.08 AM.mov"), olderVideo = try file("Screen Stitch 2026-11-02 at 9.14.08 AM.mp4")
        let forGood = try keep("for good", forGood: true)
        try FileManager.default.setAttributes([.modificationDate: Date.distantPast], ofItemAtPath: older.path)
        model.deleteOldOriginals()
        #expect(exists(kept.original))
        model.deleteOldOriginals(now: later)
        #expect(!exists(kept.original))
        for file in [kept.video, older, olderVideo, forGood.original, forGood.video] {
            #expect(exists(file), "\(file.lastPathComponent)")
        }
        #expect(model.originals.map(\.file) == [forGood.original])
    }

    @Test func aFileThatIsntAsItWasIsNeverDeleted() throws {
        let replaced = try keep("replaced"), edited = try keep("edited"), linked = try keep("linked"), moved = try keep("moved")
        try FileManager.default.removeItem(at: replaced.original)
        _ = try file("replaced.mov")
        let handle = try FileHandle(forWritingTo: edited.original)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("more".utf8))
        try handle.close()
        let target = try file("someone else's.mov")
        try FileManager.default.removeItem(at: linked.original)
        try FileManager.default.createSymbolicLink(at: linked.original, withDestinationURL: target)
        let elsewhere = folder.file("renamed in the Finder.mov")
        try FileManager.default.moveItem(at: moved.original, to: elsewhere)
        model.deleteOldOriginals(now: later)
        for file in [replaced.original, edited.original, linked.original, target, elsewhere] {
            #expect(exists(file), "\(file.lastPathComponent)")
        }
        // None is offered as the recording's original either.
        for video in [replaced.video, edited.video, linked.video, moved.video] {
            #expect(model.keptOriginal(of: video) == nil)
        }
    }

    @Test func anOriginalInTheStitchStaysUntilItsTakenOut() throws {
        let (original, _) = try keep("take")
        let clip = clip(original)
        model.items = [.clip(clip)]
        model.deleteOldOriginals(now: later)
        #expect(exists(original))
        // Undo can still bring it back while the notice shows.
        model.remove([clip.id])
        model.deleteOldOriginals(now: later)
        #expect(exists(original))
        model.notice = nil
        model.deleteOldOriginals(now: later)
        #expect(!exists(original))
    }

    @Test func anOriginalBeingSavedOrSearchedStays() throws {
        let saving = try keep("saving"), searching = try keep("searching"), reading = try keep("reading")
        let export = Export(output: folder.file("out.mp4"), items: [.clip(clip(saving.original))], size: .p1080, quality: .standard, texts: [],
                            joins: false, session: 0)
        model.exports = [export]
        model.search(for: searching.original).look(for: ["9611"])
        model.originalsBeingRead = [reading.original]
        #expect(model.textSearches[searching.original]?.isBusy == true)
        model.deleteOldOriginals(now: later)
        #expect(exists(saving.original) && exists(searching.original) && exists(reading.original))
        model.textSearches[searching.original]?.cancel()
        export.status = .cancelled
        model.originalsBeingRead = []
        model.deleteOldOriginals(now: later)
        #expect(!exists(saving.original) && !exists(reading.original))
    }

    // The session's file says what's in the stitch before its clips are back, or when they can't be without FFmpeg.
    @Test func anOriginalInTheSavedSessionStays() throws {
        let (original, _) = try keep("take")
        let session = folder.file("session.json")
        try SavedSession(items: [.clip(original)], isManuallyOrdered: false, recordings: [], outputs: []).save(to: session)
        model.sessionFile = session
        model.deleteOldOriginals(now: later)
        #expect(exists(original) && model.clips.isEmpty)
        try SavedSession(items: [], isManuallyOrdered: false, recordings: [], outputs: []).save(to: session)
        model.deleteOldOriginals(now: later)
        #expect(!exists(original))
    }

    @Test func theSettingWhenTheWeekEndsDecides() throws {
        let (original, _) = try keep("take")
        model.keepsOriginals = true
        StitchModel.defaults.removeObject(forKey: "keepsOriginals")
        model.deleteOldOriginals(now: later)
        model.keepsOriginals = false
        StitchModel.defaults.removeObject(forKey: "keepsOriginals")
        model.deleteOldOriginals(now: later)
        #expect(exists(original) && model.originals.first?.deleteAfter == nil)
    }

    // MARK: Relaunches, and files that move

    @Test(.enabled(if: tools != nil, "needs FFmpeg"))
    func aWeekThatEndsWhileTheAppIsClosedCountsAtTheNextLaunch() async throws {
        let session = folder.file("session.json")
        model.sessionFile = session
        let recording = folder.file("take.mov")
        try makeVideo(recording, width: 320, height: 240)
        model.compressRecording(recording.standardizedFileURL)
        await settle { model.justSaved != nil }
        let video = try #require(model.justSaved?.file)

        let after = StitchModel()
        after.useGlobalShortcuts = false
        after.keepsOriginals = false
        StitchModel.defaults.removeObject(forKey: "keepsOriginals")
        after.sessionFile = session
        after.loadOriginals()
        #expect(after.originals == model.originals && after.keptOriginal(of: video) == recording.standardizedFileURL)
        after.deleteOldOriginals(now: later)
        #expect(!exists(recording) && exists(video))

        let last = StitchModel()
        last.useGlobalShortcuts = false
        last.sessionFile = session
        last.loadOriginals()
        #expect(last.originals.isEmpty)
    }

    @Test func aRenamedOrMovedVideoKeepsItsOriginal() throws {
        let (original, video) = try keep("take")
        model.recentVideos = StitchModel.videos(in: folder.url, screenshots: model.screenshotsFolder)
        model.renaming = Renaming(file: video, name: "Checkout bug")
        model.finishRenaming()
        #expect(model.keptOriginal(of: folder.file("Checkout bug.mp4")) == original)
        let moved = trash.file("somewhere else.mp4")
        try FileManager.default.moveItem(at: folder.file("Checkout bug.mp4"), to: moved)
        #expect(model.keptOriginal(of: moved) == original)
        // Another file with the old name isn't the recording.
        let other = try file("take.mp4")
        #expect(model.keptOriginal(of: other) == nil)
    }

    // One on a drive that isn't connected is deleted once it's back.
    @Test func anOriginalThatIsntThereIsRememberedForAWhile() throws {
        let (original, video) = try keep("take")
        let away = trash.file("take.mov")
        try FileManager.default.moveItem(at: original, to: away)
        #expect(model.keptOriginal(of: video) == nil && !model.canSearchAgain(video))
        model.deleteOldOriginals(now: later)
        #expect(model.originals.count == 1 && exists(away))
        try FileManager.default.moveItem(at: away, to: original)
        model.deleteOldOriginals(now: later)
        #expect(!exists(original))

        let gone = try keep("gone")
        try FileManager.default.removeItem(at: gone.original)
        model.deleteOldOriginals(now: Date(timeIntervalSinceNow: 91 * 24 * 3600))
        #expect(model.originals.isEmpty)
    }

    // MARK: The Trash

    @Test func theOriginalGoesToTheTrashWithItsVideoAndComesBack() throws {
        let (original, video) = try keep("take")
        let other = try file("other.mp4")
        model.addReady(video)
        undo.groupsByEvent = false
        undo.beginUndoGrouping()
        model.trashSaved([video, other])
        undo.endUndoGrouping()
        #expect(!exists(video) && !exists(original) && exists(trash.file("take.mov")))
        #expect(model.notice == "Moved 2 files to the Trash.")
        undo.undo()
        #expect(exists(video) && exists(original) && exists(other))
        #expect(model.librarySelection == [video, other] && model.keptOriginal(of: video) == original)
        undo.redo()
        #expect(!exists(video) && !exists(original))
        undo.undo()
        #expect(exists(video) && exists(original))
        // Back where it was, it still has only its week.
        model.deleteOldOriginals(now: later)
        #expect(!exists(original) && exists(video))
    }

    @Test func puttingBackSaysWhenTheOriginalCant() throws {
        let (original, video) = try keep("take")
        model.trashSaved([video])
        let taken = try file("take.mov")
        model.putBack(try #require(model.justTrashed))
        #expect(exists(video) && taken == original && exists(trash.file("take.mov")))
        #expect(model.warning == "Couldn't put back the original of “take.mp4”. It's still in the Trash.")
    }

    @Test func aRecordingAndItsOriginalBothStayIfEitherCantGo() throws {
        let (original, video) = try keep("take")
        for stuck in [original, video] {
            model.moveToTrash = { [trash] url in
                guard url != stuck else { throw CocoaError(.fileWriteNoPermission) }
                let place = trash.file(url.lastPathComponent)
                try FileManager.default.moveItem(at: url, to: place)
                return place
            }
            model.warning = nil
            model.trashSaved([video])
            #expect(exists(original) && exists(video) && model.keptOriginal(of: video) == original)
            #expect(model.warning?.hasPrefix("Couldn't move “take.mp4” to the Trash") == true)
        }
    }

    @Test func aRecordingWhoseOriginalIsAClipStays() throws {
        let (original, video) = try keep("take")
        model.items = [.clip(clip(original))]
        model.trashSaved([video])
        #expect(exists(original) && exists(video))
        #expect(model.warning == "Couldn't move “take.mp4” to the Trash, since it's also a clip.")
    }

    @Test func trashingARecordingInTheStitchTakesItsOriginal() throws {
        let (original, video) = try keep("take")
        let clip = clip(video)
        model.items = [.clip(clip)]
        model.trash([clip.id])
        #expect(!exists(video) && !exists(original))
        model.putBack()
        #expect(exists(video) && exists(original) && model.clips == [clip])
    }

    @Test func clearSessionTakesTheOriginalsOfWhatItMoves() throws {
        let (original, video) = try keep("take"), other = try keep("other")
        model.addReady(video)
        #expect(model.clearPrompt.message.contains("Any originals kept for them go too."))
        model.clearSession(.moveEverything)
        #expect(!exists(original) && !exists(video) && exists(other.original) && exists(other.video))
        #expect(model.notice == "Moved 1 file to the Trash.")
    }

    // MARK: Stitch and Search Again

    @Test(.enabled(if: tools != nil, "needs FFmpeg"))
    func stitchUsesTheOriginals() async throws {
        for name in ["a", "b", "c"] {
            try makeVideo(folder.file("\(name).mov"), width: 640, height: 480)
            try makeVideo(folder.file("\(name).mp4"), width: 320, height: 240)
        }
        let url = { (name: String) in folder.file(name).standardizedFileURL }
        try writeDown(url("a.mov"), url("a.mp4"), texts: ["9611"])
        try writeDown(url("b.mov"), url("b.mp4"), texts: ["Smith"])
        model.hiddenText = [HiddenTextEntry(text: "9611"), HiddenTextEntry(text: "Smith", isOn: false)]
        let videos = ["a.mp4", "b.mp4", "c.mp4"].map(url)
        model.stitchFromList(videos)
        #expect(model.videosToStitch(from: videos).isEmpty)
        await settle { model.clips.count == 3 }
        // b's original would show Smith, which nothing covers any more, and c has no original.
        #expect(Set(model.clips.map(\.name)) == ["a.mov", "b.mp4", "c.mp4"])
        #expect(model.videosToStitch(from: videos).isEmpty)
        // Screen Stitch recorded it, so the Trash needn't ask.
        #expect(model.sessionRecordings == [url("a.mov")])
        model.redactsText = false
    }

    @Test func searchAgainNeedsAnOriginalAndSomethingToFind() throws {
        let (original, video) = try keep("take"), covering = try keep("covering", texts: ["9611"])
        #expect(!model.canSearchAgain(video) && model.canSearchAgain(covering.video))
        model.hiddenText = [HiddenTextEntry(text: "Smith")]
        let other = try file("other.mp4")
        #expect(model.canSearchAgain(video) && !model.canSearchAgain(other))
        model.items = [.clip(clip(video))]
        #expect(!model.canSearchAgain(video))
        model.items = []
        let export = Export(output: folder.file("out.mp4"), items: [.clip(clip(original))], size: .p1080, quality: .standard, texts: [],
                            joins: false, session: 0)
        model.exports = [export]
        #expect(!model.canSearchAgain(video))
        model.exports = []
    }

    @Test(.enabled(if: tools != nil, "needs FFmpeg"))
    func searchAgainReplacesTheVideo() async throws {
        let recording = folder.file("take.mov").standardizedFileURL, video = folder.file("take.mp4").standardizedFileURL
        try makeVideo(recording, width: 320, height: 240)
        model.compressRecording(recording)
        await settle { model.justSaved != nil }
        let first = try #require(model.originals.first)
        // As if it covered a text since taken off the list.
        model.originals = [KeptOriginal(file: first.file, stamp: first.stamp, video: first.video, texts: ["9611"], saved: first.saved,
                                        deleteAfter: Date(timeIntervalSinceNow: 3600))]
        model.hiddenText = [HiddenTextEntry(text: "Smith")]
        model.justSaved = nil
        model.searchAgain(in: [video])
        // A second click does nothing more.
        model.searchAgain(in: [video])
        await settle { model.exports.count > 1 }
        let export = try #require(model.exports.last)
        #expect(export.texts == ["Smith", "9611"] && export.output == video)
        // Until the new one is saved, the old one stays listed and can't be trashed.
        #expect(model.library.map(\.url) == [video])
        model.trashSaved([video])
        #expect(exists(video) && model.warning == "Couldn't move “take.mp4” to the Trash, since it's still being saved.")
        await settle { model.justSaved != nil }
        #expect(model.exports.count == 2 && model.justSaved?.file == video)
        #expect(FileStamp(of: trash.file("take.mp4"))?.isSameFile(as: first.video) == true)
        #expect(FileStamp(of: video)?.isSameFile(as: first.video) == false)
        #expect(model.library.map(\.url) == [video] && !exists(folder.file("take 2.mp4")))
        // It has a week from the new video.
        #expect(model.keptOriginal(of: video) == recording && model.originals.count == 1)
        #expect(model.originals.first?.deleteAfter.map { $0 > Date(timeIntervalSinceNow: 6 * 24 * 3600) } == true)
        #expect(model.hiddenRecord(for: video)?.texts == ["Smith", "9611"])
    }

    @Test(.enabled(if: tools != nil, "needs FFmpeg"))
    func cancelingSearchAgainLeavesEverything() async throws {
        let recording = folder.file("take.mov").standardizedFileURL, video = folder.file("take.mp4").standardizedFileURL
        try makeVideo(recording, width: 320, height: 240)
        try makeVideo(video, width: 320, height: 240)
        try writeDown(recording, video)
        let before = model.originals
        model.hiddenText = [HiddenTextEntry(text: "Smith")]
        model.searchAgain(in: [video])
        await settle { !model.exports.isEmpty }
        let export = try #require(model.exports.first)
        model.cancel(export)
        await settle { !export.isActive }
        #expect(export.status == .cancelled && model.singleExport == nil)
        #expect(exists(recording) && FileStamp(of: video) == before[0].video && model.originals == before)
    }
}
