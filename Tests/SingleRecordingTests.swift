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
        model.mode = .single
        model.keepsOriginals = false
        // Other suites' models read these settings, so only this model keeps them.
        StitchModel.defaults.removeObject(forKey: "mode")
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
    func aRecordingIsCompressedBesideItAndDeleted() async throws {
        let recording = try await record("Screen Stitch take.mov")
        await settle { savedOutput != nil }
        #expect(savedOutput?.lastPathComponent == "Screen Stitch take.mp4")
        #expect(FileManager.default.fileExists(atPath: folder.file("Screen Stitch take.mp4").path))
        #expect(!FileManager.default.fileExists(atPath: recording.path))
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
        #expect(model.singleExport?.keepsOriginal == true)
    }

    @Test(.enabled(if: tools != nil, "needs FFmpeg"))
    func cancellingKeepsTheRecording() async throws {
        let recording = try await record("long.mov", seconds: 30)
        let export = try #require(model.singleExport)
        model.cancel(export)
        await settle { !export.isActive }
        #expect(export.status == .cancelled)
        #expect(FileManager.default.fileExists(atPath: recording.path))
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

    // The recent list leaves out the tray's files, so one taken off the tray but kept shows up there.
    @Test func aFileRemovedFromTheTrayJoinsTheRecentList() async throws {
        let video = folder.file("take.mp4")
        try Data().write(to: video)
        model.addReady(video)
        // Long enough for the refresh to read the folder.
        try await Task.sleep(for: .milliseconds(200))
        #expect(model.ready.count == 1 && model.recentVideos.isEmpty)
        model.removeReady([video])
        await settle { !model.recentVideos.isEmpty }
        #expect(model.recentVideos.map(\.url.lastPathComponent) == ["take.mp4"])
        #expect(model.ready.isEmpty)
        #expect(FileManager.default.fileExists(atPath: video.path))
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

    @Test func stitchClipsForgetsTheLastTargetWithoutClips() async {
        model.mode = .stitch
        flow.lastTarget = .display(id: 1, phrase: "the entire screen")
        flow.startRecording()
        #expect(flow.state == .picking)
    }

    @Test(.enabled(if: tools != nil, "needs FFmpeg"))
    func stitchClipsStillAddsRecordingsToTheList() async throws {
        model.mode = .stitch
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

    @Test func stitchClipsIsTheDefault() {
        #expect(StitchModel().mode == .stitch)
    }
}
