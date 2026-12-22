import Foundation
import Testing

@MainActor
@Suite(.serialized) struct FinishedVideoTests {
    private let folder: TemporaryFolder
    // Apart from the recordings folder, so that holds only what's saved.
    private let takes: TemporaryFolder
    private let model: StitchModel

    init() throws {
        folder = try TemporaryFolder()
        takes = try TemporaryFolder()
        model = StitchModel()
        model.useGlobalShortcuts = false
        model.recordingsFolder = folder.url
        model.screenshotsFolder = folder.url.appendingPathComponent("Screenshots")
    }

    private func settle(until done: () -> Bool) async {
        for _ in 0..<800 where !done() {
            try? await Task.sleep(for: .milliseconds(25))
        }
    }

    private func addClips(_ names: [String], width: Int = 320, height: Int = 240, seconds: Double = 1) throws {
        model.items = try names.map { name in
            try makeVideo(takes.file(name), width: width, height: height, seconds: seconds)
            return .clip(try Prober.probe(takes.file(name), ffprobe: tools!.ffprobe))
        }
    }

    private func file(_ name: String) throws -> URL {
        let url = folder.file(name)
        try Data(name.utf8).write(to: url)
        return url.standardizedFileURL
    }

    private var names: [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.url.path)) ?? []).sorted()
    }

    @Test(.enabled(if: tools != nil, "needs FFmpeg"))
    func combineStaysOnTheStitchAndDropsTheVideoDown() async throws {
        try addClips(["1.mov", "2.mov"])
        model.page = .stitch
        model.combine()
        #expect(model.page == .stitch && model.clips.count == 2)
        #expect(model.stitchedExports.count == 1 && model.stitchedFiles.isEmpty)
        #expect(model.libraryExports.map { ItemText.title(of: $0.output) } == ["Stitched Video"])
        #expect(model.justSaved == nil)
        await settle { model.justSaved != nil }
        let saved = try #require(model.justSaved)
        #expect(model.libraryExports.isEmpty)
        #expect(model.library.first?.url == saved.file)
        #expect(saved.file.deletingLastPathComponent() == folder.url.standardizedFileURL)
        #expect(saved.clipCount == 2 && saved.bytes > 0 && model.savedHighlight != nil)
        #expect(names == [saved.file.lastPathComponent])
        #expect(!model.showsSavedNotice)
        #expect(model.page == .stitch && (model.showsStitched || model.opensStitchedWhenActive))
        #expect(model.stitchedExports.isEmpty && model.stitchedFiles.map(\.url) == [saved.file])
        #expect(model.newsVideo == saved.file)
        // It outlasts the session, until it's cleared or its file goes.
        model.clearSession(.keepFiles)
        #expect(model.stitchedFiles.map(\.url) == [saved.file])
        #expect(model.offersStitched)
        model.page = .library
        #expect(!model.offersStitched)
        model.page = .stitch
        model.clearStitched()
        #expect(!model.offersStitched && model.stitchedFiles.isEmpty && names == [saved.file.lastPathComponent])
    }

    @Test(.enabled(if: tools != nil, "needs FFmpeg"))
    func aVideoSavedUnderASheetSaysSoAndShowClosesTheSheet() async throws {
        try addClips(["1.mov"])
        model.page = .stitch
        model.combine()
        #expect(model.libraryExports.map { ItemText.title(of: $0.output) } == ["Compressed Video"])
        model.showsHideTextList = true
        await settle { model.justSaved != nil }
        #expect(model.showsSavedNotice)
        // Closing Draw Redactions would stop a box being followed, so Show waits.
        let box = UUID()
        model.following[box] = 0.5
        model.showSaved()
        #expect(model.showsHideTextList)
        model.following[box] = nil
        model.showSaved()
        #expect(!model.showsHideTextList && !model.showsSavedNotice && model.page == .stitch)
        await settle { model.showsStitched }
        #expect(model.showsStitched)
    }

    // Saving never replaces a file, even one that turns up while the video saves.
    @Test(.enabled(if: tools != nil, "needs FFmpeg"))
    func aNameTakenWhileSavingIsNumbered() async throws {
        try addClips(["1.mov"])
        model.encode(to: folder.file("Demo.mp4"))
        let other = try file("Demo.mp4")
        await settle { !model.isExporting }
        #expect(try Data(contentsOf: other) == Data("Demo.mp4".utf8))
        #expect(names == ["Demo 2.mp4", "Demo.mp4"])
        #expect(model.justSaved?.file.lastPathComponent == "Demo 2.mp4")
        #expect(model.sessionOutputs.map(\.lastPathComponent) == ["Demo 2.mp4"])
    }

    // The next video's name keeps clear of files, links to nowhere, and videos still being saved.
    @Test func aFreeNameSkipsFilesAndVideosBeingSaved() throws {
        _ = try file("Demo.mp4")
        try FileManager.default.createSymbolicLink(at: folder.file("Demo 2.mp4"), withDestinationURL: folder.file("gone.mp4"))
        model.exports = [Export(output: folder.file("demo 3.mp4"), items: [], size: .p1080, quality: .standard, texts: [],
                                joins: false, session: 0)]
        #expect(model.freeOutput(named: "Demo", in: folder.url).lastPathComponent == "Demo 4.mp4")
        model.exports = []
    }

    @Test(.enabled(if: tools != nil, "needs FFmpeg"))
    func aCancelledOrFailedCombineLeavesNothingBehind() async throws {
        // Big enough that it's still being saved when it's canceled.
        try addClips(["1.mov"], width: 1920, height: 1080, seconds: 60)
        model.combine()
        await settle { !names.isEmpty }
        #expect(model.isExporting && names.allSatisfy { $0.hasPrefix(".") })
        model.refreshRecentVideos()
        try await Task.sleep(for: .milliseconds(100))
        #expect(model.library.isEmpty)
        model.cancel()
        await settle { !model.isExporting }
        #expect(names.isEmpty && model.library.isEmpty && model.justSaved == nil)

        try Data("not a video".utf8).write(to: model.clips[0].url)
        model.combine()
        await settle { !model.isExporting }
        #expect(names.isEmpty && model.library.isEmpty && model.justSaved == nil)
        #expect(model.libraryExports.count == 1)
    }

    @Test func aFolderThatCantBeMadeStaysOnTheStitch() throws {
        model.recordingsFolder = try file("not a folder").appendingPathComponent("Videos")
        model.items = [.clip(makeClip())]
        model.page = .stitch
        model.combine()
        #expect(model.page == .stitch && model.exports.isEmpty)
        #expect(model.barStatus == .failed)
    }

    // A crash's leftovers go, but not one another copy may still be writing.
    @Test func unfinishedVideosAreRemovedOnceOld() throws {
        let old = StitchModel.unfinishedFile(for: folder.file("a.mp4")), new = StitchModel.unfinishedFile(for: folder.file("b.mp4"))
        for url in [old, new] { try Data().write(to: url) }
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -2 * 24 * 3600)], ofItemAtPath: old.path)
        _ = try file("Demo.mp4")
        StitchModel.removeUnfinishedVideos(in: folder.url)
        #expect(names == [new.lastPathComponent, "Demo.mp4"].sorted())
    }

    @Test func renamingKeepsEverythingAboutTheFile() throws {
        let video = try file("Stitched 2026-12-22 at 10.41.12 AM.mp4")
        let record = HiddenRecord(texts: ["9611"], places: [])
        model.sessionOutputs = [video]
        model.stitchedVideos = [video]
        model.addReady(video)
        model.hiddenRecords[video] = record
        model.checkedVideos = [video]
        model.librarySelection = [video]
        model.justSaved = JustSaved(file: video, bytes: 1, clipCount: 2)
        model.state = .done(output: video, outputBytes: 1, inputBytes: 2)
        model.startRenaming(video)
        #expect(model.renaming?.name == "Stitched 2026-12-22 at 10.41.12 AM")
        model.renaming?.name = " Checkout: bug.mp4 "
        model.finishRenaming()
        let new = folder.file("Checkout- bug.mp4").standardizedFileURL
        #expect(names == ["Checkout- bug.mp4"])
        #expect(model.renaming == nil && model.warning == nil)
        #expect(model.library.map(\.url) == [new])
        #expect(model.stitchedVideos == [new] && model.sessionOutputs == [new] && model.readyFiles == [new] && model.librarySelection == [new])
        #expect(model.hiddenRecords == [new: record] && model.checkedVideos == [new])
        #expect(model.justSaved?.file == new && model.newsVideo == new)
    }

    @Test func renamingNeverReplacesAFile() throws {
        let video = try file("a.mp4"), other = try file("b.mp4")
        model.addReady(video)
        model.startRenaming(video)
        model.renaming?.name = "b"
        model.finishRenaming()
        #expect(model.warning == "There's already a file named “b.mp4” in that folder. Choose a different name.")
        #expect(model.renaming?.name == "b")
        #expect(try Data(contentsOf: other) == Data("b.mp4".utf8) && Data(contentsOf: video) == Data("a.mp4".utf8))
        // Only the case changes, which macOS counts as the same name.
        model.renaming?.name = "A"
        model.finishRenaming()
        #expect(model.warning == nil && model.renaming == nil)
        #expect(names == ["A.mp4", "b.mp4"])
    }

    @Test func aClipIsntRenamedAndAnEmptyNameChangesNothing() throws {
        let video = try file("a.mp4")
        model.addReady(video)
        model.startRenaming(video)
        model.renaming?.name = " . "
        model.finishRenaming()
        #expect(model.renaming == nil && names == ["a.mp4"])
        model.items = [.clip(Clip(url: video, date: Date(), duration: 5, width: 640, height: 360, videoStream: 0, audioStreams: 0, fileSize: 0))]
        model.startRenaming(video)
        model.renaming?.name = "b"
        model.finishRenaming()
        #expect(model.warning == "Couldn't rename “a.mp4”, since it's also a clip.")
        #expect(names == ["a.mp4"])
    }

    @Test(.enabled(if: tools != nil, "needs FFmpeg"))
    func stitchedVideosComeBackAfterARelaunchAndLeaveWithTheirFiles() async throws {
        let video = try file("a.mp4"), other = try file("b.mp4")
        let record = HiddenRecord(texts: ["9611"], places: [])
        model.sessionFile = takes.file("session.json")
        model.stitchedVideos = [video, other]
        model.hiddenRecords = [video: record]
        model.clearSession(.keepFiles)
        model.saveSession()
        let after = StitchModel()
        after.useGlobalShortcuts = false
        after.sessionFile = model.sessionFile
        await after.restoreSession()?.value
        #expect(after.stitchedFiles.map(\.url) == [other, video])
        #expect(after.hiddenRecords == [video: record])
        after.moveToTrash = { try FileManager.default.removeItem(at: $0); return nil }
        after.trashSaved([other])
        #expect(after.stitchedVideos == [video])
    }

    @Test(.enabled(if: tools != nil, "needs FFmpeg"))
    func severalSelectedVideosOpenTheStitchWithThem() async throws {
        for name in ["a.mp4", "b.mp4", "c.mp4"] { try makeVideo(folder.file(name), width: 320, height: 240) }
        let videos = ["a.mp4", "b.mp4", "c.mp4"].map { folder.file($0).standardizedFileURL }
        let screenshot = try file("shot.png")
        #expect(model.videosToStitch(from: [videos[0], screenshot, videos[1]]) == [videos[0], videos[1]])
        #expect(model.stitchTitle(for: [videos[0]]) == "Stitch 1 Video")
        #expect(model.stitchTitle(for: Array(videos.prefix(2))) == "Stitch 2 Videos")
        model.stitch(Array(videos.prefix(2)))
        #expect(model.page == .stitch)
        // Still being read, they already count as in the stitch.
        #expect(model.videosToStitch(from: videos) == [videos[2]])
        await settle { model.clips.count == 2 }
        #expect(Set(model.clips.map(\.url)) == Set(videos.prefix(2)))
        #expect(model.stitchTitle(for: [videos[2]]) == "Add 1 to Stitch")
        model.stitch([videos[2]])
        await settle { model.clips.count == 3 }
        #expect(model.clips.count == 3 && model.videosToStitch(from: videos).isEmpty)
        // They stay in the list, and keep their files.
        #expect(names == ["a.mp4", "b.mp4", "c.mp4", "shot.png"])
    }

    // The list still offers to check a video after its session is cleared.
    @Test func clearingTheSessionKeepsWhatASavedVideoRedacts() throws {
        let video = try file("a.mp4"), gone = folder.file("gone.mp4").standardizedFileURL
        let record = HiddenRecord(texts: ["9611"], places: [])
        model.hiddenRecords = [video: record, gone: record]
        model.clearSession(.keepFiles)
        #expect(model.hiddenRecords == [video: record])
    }
}
