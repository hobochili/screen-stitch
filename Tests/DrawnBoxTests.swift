import Foundation
import Testing

@MainActor
@Suite struct DrawnBoxTests {
    private let model: StitchModel
    private let clip = makeClip("Clip 1.mov", duration: 10)

    init() {
        model = StitchModel()
        model.useGlobalShortcuts = false
        model.items = [.clip(clip)]
    }

    @Test func aNewBoxCoversTheWholeClipUntilItsEndsMove() throws {
        let id = try #require(model.drawBox(CGRect(x: 0.5, y: 0.5, width: 0.8, height: 0.2), in: clip))
        var box = try #require(model.boxes(in: clip).first)
        #expect(box.start == 0 && box.end == 10)
        // Kept inside the frame.
        #expect(abs(box.rect.maxX - 1) < 1e-9 && abs(box.rect.width - 0.5) < 1e-9 && abs(box.rect.height - 0.2) < 1e-9)
        model.changeBox(id, in: clip, start: 4)
        model.changeBox(id, in: clip, end: 12)
        box = try #require(model.boxes(in: clip).first)
        #expect(box.start == 4 && box.end == 10)
        // An end set before the start stops at the start, and a start set past the end stops at the end.
        model.changeBox(id, in: clip, end: 2)
        #expect(model.boxes(in: clip).first?.end == 4)
        model.changeBox(id, in: clip, start: 7)
        #expect(model.boxes(in: clip).first?.start == 4)
        model.removeBox(id, from: clip)
        #expect(model.boxes(in: clip).isEmpty && model.drawnBoxes.isEmpty)
    }

    @Test func aClickWithoutADragDrawsNothing() {
        #expect(model.drawBox(CGRect(x: 0.2, y: 0.2, width: 0.001, height: 0.3), in: clip) == nil)
        #expect(model.boxes(in: clip).isEmpty)
    }

    @Test func aBoxStopsTheClipsBeingJoinedAsTheyAre() {
        let second = makeClip("Clip 2.mov", duration: 10)
        model.items = [.clip(clip), .clip(second)]
        let joinable = model.canCombineWithoutCompressing
        model.drawBox(CGRect(x: 0, y: 0, width: 0.5, height: 0.5), in: second)
        #expect(!model.canCombineWithoutCompressing)
        #expect(joinable == EncodeJob.canJoin(model.clips))
    }

    @Test func clearingTheSessionDropsTheBoxes() {
        model.drawBox(CGRect(x: 0, y: 0, width: 0.5, height: 0.5), in: clip)
        model.clearSession(.keepFiles)
        #expect(model.drawnBoxes.isEmpty)
    }
}

@MainActor
@Suite(.enabled(if: tools != nil, "needs FFmpeg"), .serialized)
struct DrawnBoxExportTests {
    private let folder: TemporaryFolder

    init() throws {
        folder = try TemporaryFolder()
    }

    private func clip(_ name: String, seconds: Double) throws -> Clip {
        try makeVideo(folder.file(name), width: 320, height: 240, seconds: seconds, color: "white")
        return try Prober.probe(folder.file(name), ffprobe: tools!.ffprobe)
    }

    // Burned in for its stretch only, with nothing on the Redact Text list.
    @Test func aDrawnBoxIsBurnedInForItsStretch() async throws {
        let model = StitchModel()
        model.useGlobalShortcuts = false
        let clip = try clip("take.mov", seconds: 3)
        model.items = [.clip(clip)]
        let id = try #require(model.drawBox(CGRect(x: 0, y: 0, width: 1, height: 1), in: clip))
        model.changeBox(id, in: clip, start: 1, end: 2)
        let output = folder.file("out.mp4")
        model.encode(to: output)
        for _ in 0..<400 where model.isExporting {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(model.exports.first?.status == .done(outputBytes: Int64((try? output.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)))
        #expect(try averageBrightness(of: output, at: dogSeconds + 0.5) > 200)
        #expect(try averageBrightness(of: output, at: dogSeconds + 1.5) < 40)
        #expect(try averageBrightness(of: output, at: dogSeconds + 2.5) > 200)
        // Listed for Check Redactions, on a frame where it covers.
        let record = try #require(model.hiddenRecord(for: output))
        #expect(record.places == [HiddenPlace(start: dogSeconds + 1, end: dogSeconds + 2, text: "Box 1", clip: 1, at: dogSeconds + 1,
                                              box: CGRect(x: 0, y: 0, width: 1, height: 1), drawn: true)])
        #expect(model.hiddenSummary(for: output) == "1 box drawn by hand. Check it before you share.")
        model.checkHiddenText(in: output)
        #expect(model.hiddenTextReview?.places.count == 1)
        model.closeHiddenTextReview()
    }

    @Test func boxesComeBackAfterARelaunch() async throws {
        let session = folder.file("session.json")
        let before = StitchModel()
        before.useGlobalShortcuts = false
        before.sessionFile = session
        let clip = try clip("take.mov", seconds: 1)
        before.items = [.clip(clip)]
        before.drawBox(CGRect(x: 0.1, y: 0.2, width: 0.3, height: 0.1), in: clip)
        before.saveSession()
        let after = StitchModel()
        after.useGlobalShortcuts = false
        after.sessionFile = session
        await after.restoreSession()?.value
        #expect(after.drawnBoxes == before.drawnBoxes)
    }
}
