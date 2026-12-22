import Foundation
import Testing

// What the user reads about redaction: the stitch's status line, the list's statuses and the saved video's notes.
@MainActor
@Suite struct RedactionStatusTests {
    private func searched(_ model: StitchModel) async throws {
        for _ in 0..<600 where model.clips.contains(where: { model.needsSearch($0) }) || model.searchingClip != nil {
            try await Task.sleep(for: .milliseconds(100))
        }
    }

    @Test func textThatIsntFoundWarnsThatItWontBeCovered() async throws {
        let folder = try TemporaryFolder()
        try makeVideo(folder.file("1.mp4"), width: 320, height: 240)
        let model = StitchModel()
        model.items = [.clip(try Prober.probe(folder.file("1.mp4"), ffprobe: tools!.ffprobe))]
        model.addHiddenText("9611\n9820")
        try await searched(model)
        let status = try #require(model.hidingStatus)
        #expect(status.names == "9611 and 9820")
        #expect(status.detail == "Not found in this clip")
        #expect(status.note == "If they're in the video, they won't be covered.")
        #expect(status.warns)
        #expect(model.hiddenTextState(model.hiddenText[0])?.warns == true)
        #expect(model.barStatus == .redacting)
        #expect(model.hidingLine == "Redacting 9611 and 9820 · Not found in this clip")
    }

    // Led by the count, so the bottom bar can cut a long list short and still say how many weren't found.
    @Test func textNotFoundIsCountedFirst() {
        #expect(StitchModel.notFoundLine(["9820"]) == "9820 not found")
        #expect(StitchModel.notFoundLine(["9820", "Smith", "Jones"]) == "3 not found: 9820, Smith, and Jones")
    }

    @Test func boxesAreCountedApartFromTheText() {
        #expect(StitchModel.redactsLine(texts: ["“9611” in 3 places"], boxes: 0) == "Redacts “9611” in 3 places")
        #expect(StitchModel.redactsLine(texts: ["“9611”", "“9820”"], boxes: 1) == "Redacts “9611” and “9820” · 1 box drawn")
        #expect(StitchModel.redactsLine(texts: [], boxes: 2) == "2 boxes drawn")
        let place = HiddenPlace(start: 0, end: 1, text: "9611", clip: 1, at: 0, box: .zero)
        #expect(StitchModel.redactsLine(HiddenRecord(texts: ["9611"], places: [place, place])) == "Redacts “9611” in 2 places")
    }

    @Test func turningRedactionOffClearsTheStatus() {
        let model = StitchModel()
        #expect(model.hidingStatus == nil)
        model.addHiddenText("9611\nStephens")
        model.redactsText = false
        #expect(model.hidingStatus == nil)
        #expect(model.hidingLine == nil)
        model.redactsText = true
        #expect(model.hidingStatus == HidingStatus(names: "9611 and Stephens"))
        #expect(model.hidingLine == "Redacting 9611 and Stephens")
    }

    @Test func aSavedVideoWithTextNotFoundSaysItIsntCovered() {
        let model = StitchModel()
        let video = URL(fileURLWithPath: "/tmp/out.mp4")
        let place = HiddenPlace(start: 1, end: 2, text: "9611", clip: 1)
        model.hiddenRecords[video] = HiddenRecord(texts: ["9611"], places: [place])
        #expect(model.missingNote(for: video) == nil)
        model.hiddenRecords[video] = HiddenRecord(texts: ["9611", "9820"], places: [place])
        #expect(model.missingNote(for: video) == "If it's in the video, it isn't covered. Play the video to check before you share.")
        model.hiddenRecords[video] = HiddenRecord(texts: ["9611", "9820"], places: [])
        #expect(model.missingNote(for: video) == "If they're in the video, they aren't covered. Play the video to check before you share.")
    }

    @Test func aFailedSearchSuggestsTryingAgainUnlessTheClipCantBeRead() {
        let stalled = StitchModel.searchFailureMessage(clip: "a.mov", reason: TextFinderError.stalled.errorDescription!)
        #expect(stalled == "Couldn't look for text in “a.mov”. Text recognition stopped responding. Combine again to try once more.")
        let rotated = StitchModel.searchFailureMessage(clip: "b.mov", reason: TextFinderError.rotated.errorDescription!)
        #expect(rotated.hasSuffix("Remove the clip from the list, then combine again."))
        #expect(!stalled.contains("uncheck") && !rotated.contains("uncheck"))
    }

    @Test func stageSharesFollowHowLongEachStageTakes() {
        // A 9½-minute recording that needs searching: about half the bar searching, under a sixth compressing.
        let fresh = Export.shares(searching: 566, redacting: 566, total: 566)
        #expect(abs(fresh.search - 0.55) < 0.01)
        #expect(abs(fresh.cover - 0.32) < 0.01)
        // Already searched: covering is most of the rest, and nothing to cover leaves it all to FFmpeg.
        let searched = Export.shares(searching: 0, redacting: 566, total: 566)
        #expect(searched.search == 0)
        #expect(abs(searched.cover - 0.73) < 0.01)
        let nothing = Export.shares(searching: 0, redacting: 0, total: 566)
        #expect(nothing.search == 0 && nothing.cover == 0)
    }

    @Test func timeLeftIsMeasuredFromWhenTheBarMovesAndStartsOverIfItGoesBack() {
        let export = Export(output: URL(fileURLWithPath: "/tmp/out.mp4"), items: [], size: .p1080, quality: .standard, texts: [],
                            joins: false, session: 0)
        // A search already part done when the save started doesn't count as this save's speed.
        export.progress = 0.3
        export.progress = 0.4
        #expect(export.timeLeft(now: Date().addingTimeInterval(20)) == nil)
        #expect(export.timeLeft(now: Date().addingTimeInterval(60)) == "about 6 minutes left")
        // A bar that hasn't moved yet doesn't start the clock.
        let waiting = Export(output: URL(fileURLWithPath: "/tmp/out.mp4"), items: [], size: .p1080, quality: .standard, texts: [],
                             joins: false, session: 0)
        waiting.progress = 0
        #expect(waiting.timeLeft(now: Date().addingTimeInterval(600)) == nil)
        // Going back, as when the clip is read again for text added since, starts the clock again.
        export.progress = 0.05
        export.progress = 0.1
        #expect(export.timeLeft(now: Date().addingTimeInterval(20)) == nil)
        #expect(export.timeLeft(now: Date().addingTimeInterval(60)) == "about 18 minutes left")
    }
}
