import Foundation
import Testing

@MainActor
@Suite(.enabled(if: tools != nil, "needs FFmpeg"), .serialized)
struct ExportQueueTests {
    private let folder: TemporaryFolder

    init() throws {
        folder = try TemporaryFolder()
    }

    private func clip(_ name: String, seconds: Double = 1) throws -> SessionItem {
        try makeVideo(folder.file(name), width: 320, height: 240, seconds: seconds)
        return .clip(try Prober.probe(folder.file(name), ffprobe: tools!.ffprobe))
    }

    private func model(_ names: [String]) throws -> StitchModel {
        let model = StitchModel()
        model.useGlobalShortcuts = false
        model.items = try names.map { try clip($0) }
        return model
    }

    private func waitForExports(_ model: StitchModel) async throws {
        for _ in 0..<400 where model.isExporting {
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    @Test func theNextSessionCanBeCombinedWhileTheLastOneSaves() async throws {
        let model = try model(["1.mov", "2.mov"])
        model.encode(to: folder.file("first.mp4"))
        model.clearSession(.keepFiles)
        model.items = [try clip("3.mov")]
        model.encode(to: folder.file("second.mp4"))
        #expect(model.exports.map(\.status) == [.running, .waiting])
        try await waitForExports(model)
        #expect(model.exports.allSatisfy { if case .done = $0.status { true } else { false } })
        #expect(FileManager.default.fileExists(atPath: folder.file("first.mp4").path))
        // Each video shows only in the session it came from.
        #expect(model.sessionOutputs.map(\.lastPathComponent) == ["second.mp4"])
        #expect(model.readyFiles.map(\.lastPathComponent) == ["second.mp4"])
        if case let .done(output, _, _) = model.state {
            #expect(output.lastPathComponent == "second.mp4")
        } else {
            Issue.record("the second session should show its saved video")
        }
    }

    @Test func clipsBeingExportedStayOutOfTheTrash() async throws {
        let model = try model(["1.mov", "2.mov"])
        var trashed: [URL] = []
        model.moveToTrash = { url in
            trashed.append(url)
            return nil
        }
        model.encode(to: folder.file("out.mp4"))
        model.trash([model.clips[0].id])
        #expect(trashed.isEmpty)
        #expect(model.warning == "“1.mov” is part of a video that's still being saved. Move it to the Trash once that's done.")
        #expect(model.clearPrompt.message.hasSuffix("Clips in videos that are still being saved stay where they are."))
        model.clearSession(.moveClips)
        #expect(trashed.isEmpty)
        #expect(model.notice == "Kept 2 clips that are still being saved.")
        try await waitForExports(model)
        #expect(FileManager.default.fileExists(atPath: folder.file("out.mp4").path))
    }

    @Test func aWaitingExportCanBeCancelledAndTheSameFileIsntSavedTwice() async throws {
        let model = try model(["1.mov"])
        model.encode(to: folder.file("a.mp4"))
        model.encode(to: folder.file("a.mp4"))
        #expect(model.exports.count == 1)
        #expect(model.state == .failed("“a.mp4” is already being saved. Choose a different name, or wait until it's done."))
        model.encode(to: folder.file("b.mp4"))
        let waiting = try #require(model.exports.last)
        #expect(waiting.status == .waiting)
        model.cancel(waiting)
        #expect(waiting.status == .cancelled)
        try await waitForExports(model)
        #expect(!FileManager.default.fileExists(atPath: folder.file("b.mp4").path))
        #expect(model.logLines.contains { $0.text.hasPrefix("Queued “a.mp4”") })
    }

    @Test func theButtonSaysItAddsAnotherWhileAVideoSaves() async throws {
        let model = try model(["1.mov"])
        #expect(model.combineTitle == "Compress…")
        model.encode(to: folder.file("out.mp4"))
        #expect(model.combineTitle == "Save Another…")
        #expect(model.joinTitle == "Save Another Without Compressing…")
        try await waitForExports(model)
        #expect(model.combineTitle == "Compress…")
        model.items.append(try clip("2.mov"))
        #expect(model.combineTitle == "Combine & Compress…")
        #expect(model.joinTitle == "Combine Without Compressing…")
    }

    // The bar's percentage counts the search as the first part of the save, so the redaction status and list don't add
    // their own.
    @Test func aSearchTheSaveIsWaitingOnShowsOneProgress() async throws {
        let model = try model(["1.mov"])
        model.addHiddenText("9611")
        #expect(model.searchesToShow.map(\.name) == ["1.mov"])
        model.encode(to: folder.file("out.mp4"))
        let entry = model.hiddenText[0]
        #expect(model.barStatus == .saving)
        #expect(model.searchingClip == model.clips.first)
        // The save's row in the Exports list shows its search, so the list has no row of its own for it.
        #expect(model.searchesToShow.isEmpty)
        #expect(model.hidingStatus?.detail == "Looking through the clip for the save…")
        // Once something outranks the save in the bar, the status gives the search's own progress.
        model.notice = "Removed 1 clip."
        #expect(model.hidingStatus?.detail == "Looking through the clip…")
        model.notice = nil
        // The next session's clip is searched once the save's has been.
        model.clearSession(.keepFiles)
        model.items = [try clip("2.mov")]
        #expect(model.hidingStatus?.detail == "Waiting to look through the clip…")
        #expect(model.hiddenTextState(entry)?.text == "Waiting…")
        #expect(model.searchesToShow.map(\.name) == ["2.mov"])
        model.exports.forEach { model.cancel($0) }
        try await waitForExports(model)
    }
}
