import Foundation
import Testing

@MainActor
@Suite(.serialized) struct SingleRecordingTests {
    private let source = FakeCaptureSource()
    private let overlays = FakeOverlays()
    private let folder: TemporaryFolder
    private let model: StitchModel
    private var flow: RecordingFlow { model.recording }

    init() throws {
        folder = try TemporaryFolder()
        model = StitchModel(capture: source, overlays: overlays)
        model.useGlobalShortcuts = false
        model.recordingsFolder = folder.url
        // Its own, since suites running alongside point the shared setting at folders of PNGs.
        model.screenshotsFolder = folder.url.appendingPathComponent("Screenshots")
        model.page = .library
        model.keepsOriginals = false
        // Other suites' models read these settings, so only this model keeps them.
        StitchModel.defaults.removeObject(forKey: "keepsOriginals")
    }

    private func settle(until done: () -> Bool) async {
        for _ in 0..<400 where !done() {
            try? await Task.sleep(for: .milliseconds(25))
        }
    }

    // Records through the macOS picker, which needs no target, and stops with a real video standing in for the clip.
    private func record(_ name: String, seconds: Double = 1) async throws -> URL {
        let url = folder.file(name)
        try makeVideo(url, width: 320, height: 240, seconds: seconds)
        flow.pickTarget()
        flow.useSystemPicker()
        source.send(.started)
        source.send(.finished(url))
        await settle { model.singleExport?.clips.first?.url == url.standardizedFileURL }
        return url
    }

    private var savedOutput: URL? {
        if case .done = model.singleExport?.status { model.singleExport?.output } else { nil }
    }

    @Test(.enabled(if: tools != nil, "needs FFmpeg"))
    func aRecordingIsCompressedBesideItAndKeptForAWeek() async throws {
        let recording = try await record("Screen Stitch take.mov")
        await settle { savedOutput != nil }
        #expect(savedOutput?.lastPathComponent == "Screen Stitch take.mp4")
        #expect(FileManager.default.fileExists(atPath: folder.file("Screen Stitch take.mp4").path))
        #expect(model.keptOriginal(of: folder.file("Screen Stitch take.mp4")) == recording.standardizedFileURL)
        // The original is only on disk, not a row.
        #expect(model.library.map(\.url.lastPathComponent) == ["Screen Stitch take.mp4"])
        model.deleteOldOriginals(now: Date(timeIntervalSinceNow: 6.9 * 24 * 3600))
        #expect(FileManager.default.fileExists(atPath: recording.path))
        model.deleteOldOriginals(now: Date(timeIntervalSinceNow: 7.1 * 24 * 3600))
        #expect(!FileManager.default.fileExists(atPath: recording.path))
        #expect(FileManager.default.fileExists(atPath: folder.file("Screen Stitch take.mp4").path))
        // It skips the Stitch Clips session, but waits in the tray.
        #expect(model.items.isEmpty && model.sessionOutputs.isEmpty && model.state == .idle)
        #expect(model.readyFiles == [folder.file("Screen Stitch take.mp4").standardizedFileURL])
    }

    @Test(.enabled(if: tools != nil, "needs FFmpeg"))
    func keepOriginalLeavesTheRecording() async throws {
        model.keepsOriginals = true
        let recording = try await record("take.mov")
        await settle { savedOutput != nil }
        #expect(FileManager.default.fileExists(atPath: recording.path))
        // For good, even once the setting is off again.
        model.keepsOriginals = false
        model.deleteOldOriginals(now: Date(timeIntervalSinceNow: 60 * 24 * 3600))
        #expect(FileManager.default.fileExists(atPath: recording.path))
        #expect(model.keptOriginal(of: folder.file("take.mp4")) == recording.standardizedFileURL)
    }

    @Test(.enabled(if: tools != nil, "needs FFmpeg"))
    func cancellingKeepsTheRecording() async throws {
        let recording = try await record("long.mov", seconds: 30)
        let export = try #require(model.singleExport)
        model.cancel(export)
        await settle { !export.isActive }
        #expect(export.status == .cancelled)
        model.deleteOldOriginals(now: .distantFuture)
        #expect(model.originals.isEmpty && FileManager.default.fileExists(atPath: recording.path))
        #expect(!FileManager.default.fileExists(atPath: folder.file("long.mp4").path))
    }

    @Test(.enabled(if: tools != nil, "needs FFmpeg"))
    func recentVideosListTheFoldersMP4sNewestFirst() async throws {
        try makeVideo(folder.file("old.mp4"), width: 320, height: 240)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -60)], ofItemAtPath: folder.file("old.mp4").path)
        try makeVideo(folder.file("new.mp4"), width: 320, height: 240)
        try makeVideo(folder.file("clip.mov"), width: 320, height: 240)
        model.refreshRecentVideos()
        await settle { model.recentVideos.count == 2 && model.recentVideos.allSatisfy { $0.duration != nil } }
        #expect(model.recentVideos.map(\.url.lastPathComponent) == ["new.mp4", "old.mp4"])
        #expect(model.recentVideos.first?.duration.map { abs($0 - 1) < 0.1 } == true)
    }

    // The session's files, wherever they are, and the folders' files make one list, each file once, newest first. Remove
    // from List is only for files outside the folders, which would otherwise stay listed.
    @Test func theListShowsEachFileOnceNewestFirst() async throws {
        let screenshots = model.screenshotsFolder
        try FileManager.default.createDirectory(at: screenshots, withIntermediateDirectories: true)
        let elsewhere = try TemporaryFolder()
        let old = folder.file("old.mp4"), shot = screenshots.appendingPathComponent("shot.png"), outside = elsewhere.file("combined.mp4")
        for url in [old, shot, outside] {
            try Data().write(to: url)
        }
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -120)], ofItemAtPath: old.path)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -60)], ofItemAtPath: outside.path)
        model.addReady(shot)
        model.addReady(outside)
        model.refreshRecentVideos()
        await settle { model.recentVideos.count == 2 }
        #expect(model.library.map(\.url.lastPathComponent) == ["shot.png", "combined.mp4", "old.mp4"])
        let urls = Dictionary(uniqueKeysWithValues: model.library.map { ($0.url.lastPathComponent, $0.url) })
        #expect(model.canRemoveFromLibrary(urls["combined.mp4"]!))
        #expect(!model.canRemoveFromLibrary(urls["shot.png"]!) && !model.canRemoveFromLibrary(urls["old.mp4"]!))
        model.removeReady([outside])
        #expect(model.library.map(\.url.lastPathComponent) == ["shot.png", "old.mp4"])
        #expect(FileManager.default.fileExists(atPath: outside.path))
    }

    // A button on a selected file acts on every selected one, in the list's order, and a drag takes them oldest first.
    @Test func buttonsAndDragsActOnTheSelection() throws {
        for (index, name) in ["a.mp4", "b.mp4", "c.mp4"].enumerated() {
            let url = folder.file(name)
            try Data().write(to: url)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: Double(-60 * index))], ofItemAtPath: url.path)
        }
        model.recentVideos = StitchModel.videos(in: folder.url, screenshots: model.screenshotsFolder)
        let files = model.library.map(\.url)
        #expect(files.map(\.lastPathComponent) == ["a.mp4", "b.mp4", "c.mp4"])
        let (a, b, c) = (files[0], files[1], files[2])
        model.librarySelection = [a, c]
        #expect(model.libraryTargets(c) == [a, c])
        #expect(model.libraryToDrag(a) == [c, a])
        #expect(model.libraryTargets(b) == [b])

        var shown: [URL]?
        model.showQuickLookPanel = { shown = model.quickLookItems }
        model.previewLibrary(c)
        #expect(shown == [a, c])
        model.librarySelection = []
        #expect(model.previewLibrarySelection())
        #expect(model.librarySelection == [a] && shown == [a])
        model.moveLibrarySelection(by: 1)
        #expect(model.librarySelection == [b] && model.quickLookItems == [b])

        model.moveToTrash = { url in
            try FileManager.default.removeItem(at: url)
            return nil
        }
        model.trashSaved(model.libraryTargets(b))
        #expect(model.librarySelection.isEmpty)
        #expect(model.library.map(\.url) == [a, c])
    }

    // The names Screen Stitch gives read as what the file is. Names someone chose stay as they are.
    @Test func givenNamesReadAsWhatTheFileIs() {
        let title = { (name: String) in ItemText.title(of: URL(fileURLWithPath: "/tmp/\(name)")) }
        #expect(title("Screen Stitch 2026-12-02 at 9.14.08 AM.mp4") == "Recording")
        #expect(title("Screen Stitch 2026-12-02 at 9.14.08 AM 2.mp4") == "Recording")
        #expect(title("Screenshot 2026-12-04 at 12.24.56 PM.png") == "Screenshot")
        #expect(title("Stitched 2026-12-22 at 10.41.12 AM.mp4") == "Stitched Video")
        #expect(title("Compressed 2026-12-22 at 10.41.12 AM 2.mp4") == "Compressed Video")
        #expect(title("Stitched together.mp4") == "Stitched together")
        #expect(title("Checkout retry.mp4") == "Checkout retry")
        #expect(title("Receipt redacted.png") == "Receipt redacted")
    }

    // Videos being saved head the list, newest first, after any that failed, until those are dismissed.
    @Test func videosBeingSavedComeFirst() {
        func export(_ name: String) -> Export {
            Export(output: folder.file(name), items: [], size: .p1080, quality: .standard, texts: [], joins: false, session: 0,
                   isSingle: true)
        }
        let older = export("older.mp4"), newer = export("newer.mp4"), failed = export("failed.mp4")
        failed.status = .failed("No room")
        model.exports = [failed, older, newer]
        model.state = .failed("No room")
        #expect(model.libraryExports.map(\.name) == ["failed.mp4", "newer.mp4", "older.mp4"])
        model.dismiss(failed)
        #expect(model.libraryExports.map(\.name) == ["newer.mp4", "older.mp4"])
        #expect(model.state == .idle)
        model.exports = []
    }

    // Any file in the list, a video or a screenshot, goes to the Trash and leaves the list straight away.
    @Test func trashingARecentFileTakesItOutOfTheList() throws {
        let screenshots = try TemporaryFolder()
        let video = folder.file("take.mp4"), screenshot = screenshots.file("shot.png")
        try Data().write(to: video)
        try Data().write(to: screenshot)
        model.recentVideos = StitchModel.videos(in: folder.url, screenshots: screenshots.url)
        var trashed: [URL] = []
        model.moveToTrash = { url in
            trashed.append(url)
            try FileManager.default.removeItem(at: url)
            return nil
        }
        model.trashSaved([screenshot])
        #expect(trashed == [screenshot.standardizedFileURL])
        #expect(model.recentVideos.map(\.url.lastPathComponent) == ["take.mp4"])
        model.trashSaved([video])
        #expect(model.recentVideos.isEmpty)
        #expect(model.warning == nil)
    }

    @Test func aFileThatCantBeTrashedStays() throws {
        let video = folder.file("take.mp4")
        try Data().write(to: video)
        model.recentVideos = StitchModel.videos(in: folder.url, screenshots: folder.url)
        model.moveToTrash = { _ in throw CocoaError(.fileWriteNoPermission) }
        model.trashSaved([video])
        #expect(model.recentVideos.map(\.url.lastPathComponent) == ["take.mp4"])
        #expect(model.warning?.hasPrefix("Couldn't move “take.mp4” to the Trash") == true)
    }

    @Test(.enabled(if: tools != nil, "needs FFmpeg"))
    func trashingTheSavedVideoClearsItsCard() async throws {
        _ = try await record("take.mov")
        await settle { savedOutput != nil }
        let output = try #require(savedOutput)
        model.moveToTrash = { try FileManager.default.removeItem(at: $0); return nil }
        #expect(model.readyFiles == [output.standardizedFileURL])
        model.trashSaved([output])
        #expect(model.singleExport == nil)
        #expect(model.readyFiles.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: output.path))
    }

    @Test func aTakenNameIsNumbered() throws {
        try Data().write(to: folder.file("take.mp4"))
        try Data().write(to: folder.file("take 2.mp4"))
        #expect(model.singleOutput(for: folder.file("take.mov")).lastPathComponent == "take 3.mp4")
    }

    @Test func recordAgainReusesTheLastTargetWithoutClips() async {
        flow.lastTarget = .display(id: 1, phrase: "the entire screen")
        flow.startRecording()
        await settle { flow.state != .starting }
        #expect(flow.state == .ready("the entire screen"))
    }

    @Test func theStitchForgetsTheLastTargetWithoutClips() async {
        model.page = .stitch
        flow.lastTarget = .display(id: 1, phrase: "the entire screen")
        flow.startRecording()
        #expect(flow.state == .picking)
    }

    @Test(.enabled(if: tools != nil, "needs FFmpeg"))
    func theStitchAddsRecordingsAsClips() async throws {
        model.page = .stitch
        let url = folder.file("take.mov")
        try makeVideo(url, width: 320, height: 240)
        flow.pickTarget()
        flow.useSystemPicker()
        source.send(.started)
        source.send(.finished(url))
        await settle { !model.clips.isEmpty }
        #expect(model.clips.map(\.url) == [url.standardizedFileURL])
        #expect(model.exports.isEmpty && model.singleExport == nil)
    }

    @Test func theWindowOpensOnTheList() {
        #expect(StitchModel().page == .library)
    }

    @Test func videosDroppedOnTheListGoToTheStitch() throws {
        let video = folder.file("take.mov")
        try Data("take".utf8).write(to: video)
        #expect(model.drop([video]))
        #expect(model.page == .stitch)
    }
}
