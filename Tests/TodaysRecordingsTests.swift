import Foundation
import Testing

// The recordings the empty stitch offers from the list.
@MainActor
@Suite(.serialized) struct TodaysRecordingsTests {
    private let folder: TemporaryFolder
    private let trash: TemporaryFolder
    private let model: StitchModel

    init() throws {
        let trash = try TemporaryFolder()
        self.trash = trash
        folder = try TemporaryFolder()
        model = StitchModel()
        model.useGlobalShortcuts = false
        model.recordingsFolder = folder.url
        model.screenshotsFolder = folder.url.appendingPathComponent("Screenshots")
        model.moveToTrash = { url in
            let place = trash.file(url.lastPathComponent)
            try FileManager.default.moveItem(at: url, to: place)
            return place
        }
    }

    private func file(_ name: String) throws -> URL {
        let url = folder.file(name)
        if !SafeFile.exists(url) { try Data(name.utf8).write(to: url) }
        return url.standardizedFileURL
    }

    // A recording and its MP4 in the list, as if the MP4 had just been saved.
    @discardableResult
    private func keep(_ name: String, texts: [String] = [], stopped: Date = Date()) throws -> (original: URL, video: URL) {
        let original = try file("\(name).mov"), video = try file("\(name).mp4")
        try FileManager.default.setAttributes([.modificationDate: stopped], ofItemAtPath: original.path)
        model.originals.append(KeptOriginal(file: original, stamp: try #require(FileStamp(of: original)), video: try #require(FileStamp(of: video)),
                                            texts: texts, saved: Date(), deleteAfter: nil))
        return (original, video)
    }

    private func clip(_ url: URL) -> Clip {
        Clip(url: url, date: Date(), duration: 1, width: 320, height: 240, videoStream: 0, audioStreams: 0, fileSize: 0)
    }

    private func export(of files: [URL], isSingle: Bool = false, texts: [String] = []) -> Export {
        Export(output: folder.file("out.mp4"), items: files.map { .clip(clip($0)) }, size: .p1080, quality: .standard, texts: texts,
               joins: false, session: 0, isSingle: isSingle, original: isSingle ? FileStamp(of: files[0]) : nil)
    }

    private func settle(until done: () -> Bool) async {
        for _ in 0..<4800 where !done() {
            try? await Task.sleep(for: .milliseconds(25))
        }
    }

    private func readList() async {
        model.refreshRecentVideos()
        let listed = StitchModel.videos(in: folder.url, screenshots: model.screenshotsFolder).map(\.url)
        await settle { Set(model.recentVideos.map(\.url)) == Set(listed) }
    }

    private var offered: [String] { model.todaysRecordings.map(\.lastPathComponent) }

    @Test func theButtonSaysHowMany() {
        #expect(StitchModel.todaysRecordingsTitle(1) == "Add 1 Recording from Today")
        #expect(StitchModel.todaysRecordingsTitle(3) == "Add 3 Recordings from Today")
    }

    @Test func onlyRecordingsFromTheListCount() async throws {
        let now = Date()
        try keep("second", stopped: now.addingTimeInterval(-1))
        try keep("first", stopped: now.addingTimeInterval(-2))
        _ = try file("Stitched 2026-12-23 at 9.14.08 AM.mp4")
        _ = try file("added from elsewhere.mp4")
        _ = try file("recorded on the stitch.mov")
        try FileManager.default.createDirectory(at: model.screenshotsFolder, withIntermediateDirectories: true)
        try Data("shot".utf8).write(to: model.screenshotsFolder.appendingPathComponent("shot.png"))
        await readList()
        #expect(model.library.count == 5 && offered == ["first.mp4", "second.mp4"])
    }

    @Test func onlyTodaysCount() async throws {
        let midnight = Calendar.current.startOfDay(for: Date())
        try keep("yesterday", stopped: midnight.addingTimeInterval(-1))
        try keep("today", stopped: midnight)
        await readList()
        #expect(offered == ["today.mp4"])
        // Past midnight, with nothing in the list changed.
        model.today = try #require(Calendar.current.date(byAdding: .day, value: 1, to: midnight))
        #expect(offered.isEmpty)
    }

    @Test func theCountFollowsTheTrashAndNewNames() async throws {
        let first = try keep("first"), second = try keep("second")
        await readList()
        model.trashSaved([first.video])
        #expect(offered == ["second.mp4"])
        model.putBack(try #require(model.justTrashed))
        await settle { model.todaysRecordings.count == 2 }
        #expect(model.todaysRecordings.count == 2)
        model.renaming = Renaming(file: second.video, name: "Checkout bug")
        model.finishRenaming()
        #expect(Set(offered) == ["first.mp4", "Checkout bug.mp4"])
        // Gone in the Finder, it goes when the list is read again.
        try FileManager.default.removeItem(at: first.video)
        await readList()
        #expect(offered == ["Checkout bug.mp4"])
    }

    // MARK: Ones already stitched

    @Test func aRecordingInAVideoBeingSavedIsOfferedAgainOnlyIfThatFails() async throws {
        let first = try keep("first"), second = try keep("second")
        try keep("third")
        await readList()
        // One went in as its original, and one as its MP4.
        let export = export(of: [first.original, second.video])
        model.exports = [export]
        for status in [Export.Status.waiting, .running] {
            export.status = status
            #expect(offered == ["third.mp4"])
        }
        for status in [Export.Status.cancelled, .failed("No")] {
            export.status = status
            #expect(model.todaysRecordings.count == 3)
        }
    }

    @Test func aStitchedRecordingIsntOfferedAgainAfterARelaunch() async throws {
        let session = folder.file("session.json")
        model.sessionFile = session
        let first = try keep("first"), second = try keep("second")
        try keep("third")
        await readList()
        model.markStitched(export(of: [first.original, second.video]))
        model.clearSession(.keepFiles)
        #expect(offered == ["third.mp4"])

        let after = StitchModel()
        after.useGlobalShortcuts = false
        after.recordingsFolder = folder.url
        after.screenshotsFolder = model.screenshotsFolder
        after.sessionFile = session
        after.loadOriginals()
        after.refreshRecentVideos()
        await settle { after.recentVideos.count == 3 }
        #expect(after.todaysRecordings.map(\.lastPathComponent) == ["third.mp4"])
    }

    @Test func originalsWrittenDownBeforeThisStillLoad() throws {
        model.sessionFile = folder.file("session.json")
        try keep("take")
        let written = try JSONEncoder().encode(model.originals)
        #expect(!String(decoding: written, as: UTF8.self).contains("isStitched"))
        try written.write(to: folder.file("originals.json"))
        let before = model.originals
        model.originals = []
        model.loadOriginals()
        #expect(model.originals == before)
    }

    // MARK: Ones still being compressed

    @Test func aRecordingBeingCompressedCountsOnce() async throws {
        try keep("saved", stopped: Date().addingTimeInterval(-5))
        let recording = try file("compressing.mov")
        await readList()
        let single = export(of: [recording], isSingle: true, texts: ["9611"])
        model.exports = [single]
        // The recording would show 9611, so it waits for its MP4.
        #expect(offered == ["saved.mp4"])
        model.hiddenText = [HiddenTextEntry(text: "9611")]
        #expect(offered == ["saved.mp4", "compressing.mov"])
        model.exports = [single, export(of: [recording])]
        #expect(offered == ["saved.mp4"])
        model.exports = [single]
        single.status = .cancelled
        #expect(offered == ["saved.mp4"])
        model.hiddenText = []
    }

    // MARK: Adding them

    @Test(.enabled(if: tools != nil, "needs FFmpeg"))
    func whatsAddedIsWhatWasCountedInRecordingOrder() async throws {
        // The first MP4s are made last, as when a recording waits its turn or is searched again.
        for name in ["1 gone.mov", "2 hidden.mov", "3 kept.mov", "4 compressing.mov", "3 kept.mp4", "2 hidden.mp4", "1 gone.mp4"] {
            try makeVideo(folder.file(name), width: 320, height: 240)
        }
        let start = Date().addingTimeInterval(-10)
        let gone = try keep("1 gone", stopped: start)
        try keep("2 hidden", texts: ["Smith"], stopped: start.addingTimeInterval(1))
        try keep("3 kept", stopped: start.addingTimeInterval(2))
        try FileManager.default.removeItem(at: gone.original)
        model.exports = [export(of: [try file("4 compressing.mov")], isSingle: true)]
        await readList()
        model.page = .stitch
        #expect(offered == ["1 gone.mp4", "2 hidden.mp4", "3 kept.mp4", "4 compressing.mov"])
        model.addTodaysRecordings()
        // A second click adds nothing twice.
        model.addTodaysRecordings()
        await settle { model.clips.count == 4 }
        #expect(model.clips.map(\.name) == ["1 gone.mp4", "2 hidden.mp4", "3 kept.mov", "4 compressing.mov"])
        #expect(model.warning == nil && model.page == .stitch)
        // The Trash needn't ask about the ones Screen Stitch recorded.
        #expect(Set(model.sessionRecordings.map(\.lastPathComponent)) == ["3 kept.mov", "4 compressing.mov"])
        model.exports = []
    }

    // From the recording stopping to its video being stitched, with the real files.
    @Test(.enabled(if: tools != nil, "needs FFmpeg"))
    func aRecordingIsOfferedUntilItsStitched() async throws {
        for name in ["a.mov", "b.mov"] {
            try makeVideo(folder.file(name), width: 320, height: 240)
            model.compressRecording(folder.file(name).standardizedFileURL)
        }
        await settle { model.exports.count == 2 }
        #expect(Set(model.todaysRecordings.map { $0.deletingPathExtension().lastPathComponent }) == ["a", "b"])
        await settle { !model.isExporting }
        #expect(Set(offered) == ["a.mp4", "b.mp4"])
        model.page = .stitch
        model.addTodaysRecordings()
        await settle { model.clips.count == 2 }
        #expect(model.encode(to: folder.file("both.mp4")))
        model.clearSession(.keepFiles)
        #expect(offered.isEmpty)
        await settle { !model.isExporting && model.library.count == 3 }
        #expect(model.library.count == 3 && offered.isEmpty)

        // Searched again, a recording gets a new video but is still stitched.
        model.hiddenText = [HiddenTextEntry(text: "Smith")]
        model.searchAgain(in: [folder.file("a.mp4").standardizedFileURL])
        await settle { model.exports.count == 4 && !model.isExporting }
        #expect(model.exports.last?.replaces != nil && model.originals.count == 2 && offered.isEmpty)
        model.hiddenText = []
    }
}
