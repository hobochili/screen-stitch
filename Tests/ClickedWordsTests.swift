import AppKit
import Foundation
import Testing

@MainActor @Suite(.serialized) struct ClickedWordsTests {
    private let folder: TemporaryFolder
    private let model: StitchModel

    init() throws {
        folder = try TemporaryFolder()
        model = StitchModel()
        model.useGlobalShortcuts = false
    }

    // A still page with a phone number on it.
    private func page() async throws -> Clip {
        let url = folder.file("page.mov")
        try await makeLinesVideo(url, frames: 40) { _ in
            [("Order total $36.00", NSPoint(x: 60, y: 260)), ("Call (512) 555-0142", NSPoint(x: 60, y: 120))]
        }
        return Clip(url: url, date: Date(), duration: 2, width: 640, height: 360, videoStream: 0, audioStreams: 0, fileSize: 0)
    }

    private func paused(on clip: Clip, at time: Double = 1) async -> ClipRedaction {
        let redaction = ClipRedaction(clip: clip)
        redaction.seek(to: time)
        await redaction.readWords()
        return redaction
    }

    private func word(_ text: String, in redaction: ClipRedaction) throws -> Screenshot.Word {
        try #require(redaction.words.first { $0.text == text }, "\(redaction.words.map(\.text))")
    }

    @Test func theWordsOfThePausedFrameAreRead() async throws {
        let redaction = await paused(on: try await page())
        defer { redaction.close() }
        #expect(Set(redaction.words.map(\.text)).isSuperset(of: ["Call", "(512)", "555-0142", "$36.00"]))
        let call = redaction.fraction(try word("Call", in: redaction).cover)
        #expect(redaction.word(at: CGPoint(x: call.midX, y: call.midY))?.text == "Call")
        // They're only for the frame they were read in.
        redaction.seek(to: 1.5)
        #expect(redaction.word(at: CGPoint(x: call.midX, y: call.midY)) == nil)
    }

    // A click while it plays pauses it, and clicks the word there once the paused frame is read.
    @Test func aClickThatPausesClicksTheWordOnceItsRead() async throws {
        let redaction = ClipRedaction(clip: try await page())
        defer {
            redaction.close()
            model.stopFollowing()
        }
        redaction.seek(to: 1)
        let point = CGPoint(x: 0.15, y: 0.62)
        redaction.pause(clickingAt: point)
        redaction.clickPending(in: model)
        #expect(redaction.clicked.isEmpty)
        await redaction.readWords()
        let word = try #require(redaction.word(at: point), "\(redaction.words.map(\.text))")
        redaction.clickPending(in: model)
        #expect(redaction.clicked.map(\.text) == [word.text])
        #expect(redaction.pendingClick == nil)

        // Moving to another frame first drops it.
        redaction.pause(clickingAt: point)
        redaction.seek(to: 1.5)
        await redaction.readWords()
        redaction.clickPending(in: model)
        #expect(redaction.clicked.count == 1)
    }

    @Test func clickingTheNextWordAlongMakesAPhrase() async throws {
        model.hiddenText = [HiddenTextEntry(text: "call")]
        let clip = try await page()
        let redaction = await paused(on: clip)
        defer {
            redaction.close()
            model.stopFollowing()
        }
        redaction.click(try word("(512)", in: redaction), in: model)
        redaction.list(in: model)
        #expect(model.hiddenText.map(\.text) == ["call", "(512)"])

        // The shorter entry comes off, since clicking put it on, and the phrase gets one box in place of the word's.
        redaction.click(try word("555-0142", in: redaction), in: model)
        #expect(redaction.clicked.map(\.text) == ["(512) 555-0142"])
        #expect(model.hiddenText.map(\.text) == ["call"])
        #expect(model.boxes(in: clip).map(\.text) == ["(512) 555-0142"])
        #expect(model.boxes(in: clip).map(\.id) == [redaction.clicked[0].box])
        redaction.list(in: model)
        #expect(model.hiddenText.map(\.text) == ["call", "(512) 555-0142"])

        // A word that was on the list already stays on it.
        redaction.click(try word("Call", in: redaction), in: model)
        redaction.list(in: model)
        #expect(model.hiddenText.map(\.text) == ["call", "Call (512) 555-0142"])

        // A word on another line starts a phrase of its own.
        redaction.click(try word("$36.00", in: redaction), in: model)
        redaction.list(in: model)
        #expect(redaction.clicked.map(\.text) == ["Call (512) 555-0142", "$36.00"])

        #expect(model.boxes(in: clip).map(\.text) == ["Call (512) 555-0142", "$36.00"])

        redaction.remove(redaction.clicked[0], in: model)
        #expect(model.hiddenText.map(\.text) == ["call", "$36.00"])
        #expect(model.boxes(in: clip).map(\.text) == ["$36.00"])
    }

    @Test func clickedTextIsFoundAndCoveredWhereItShows() async throws {
        let clip = try await page()
        model.items = [.clip(clip)]
        model.drawRedactions(in: clip)
        let redaction = try #require(model.redactingClip)
        redaction.seek(to: 1)
        await redaction.readWords()
        redaction.click(try word("(512)", in: redaction), in: model)
        redaction.click(try word("555-0142", in: redaction), in: model)
        redaction.list(in: model)
        let item = try #require(redaction.clicked.first)
        let clicked = try #require(redaction.box(of: item, in: model))
        #expect(model.following[clicked.id] != nil)
        // Boxes the search doesn't cover where they were drawn stay: one named for the text but drawn over another line,
        // and one drawn by hand over the number.
        let elsewhere = try #require(model.drawBox(redaction.fraction(try word("$36.00", in: redaction).cover), in: clip, at: 1,
                                                   over: item.text))
        let byHand = try #require(model.drawBox(redaction.fraction(item.cover), in: clip, at: 1))
        for _ in 0..<2400 where model.boxes(in: clip).count > 2 {
            try await Task.sleep(for: .milliseconds(25))
        }
        let found = try #require(model.search(for: item, in: redaction))
        #expect(found.places == 1 && found.whereClicked)
        // Once the search covers it where it was clicked, its box comes off, so the two don't both show.
        #expect(model.boxes(in: clip).map(\.id) == [elsewhere, byHand])
        #expect(redaction.box(of: item, in: model) == nil && model.following[clicked.id] == nil)
        // Covered in the player from the first frame to the last, not only where it was clicked.
        let ink = redaction.fraction(item.words.map(\.rect).reduce(CGRect.null) { $0.union($1) })
        for time in [0, 1, 1.95] {
            #expect(model.textCovers(in: clip, at: time).contains { $0.contains(ink) }, "at \(time)")
        }
        model.closeRedactions()
    }

    // A box that follows it covers clicked text straight away, so text the search misses is covered too.
    @Test func aClickedWordIsBoxedStraightAway() async throws {
        let clip = try await page()
        let redaction = await paused(on: clip)
        defer {
            redaction.close()
            model.stopFollowing()
        }
        redaction.click(try word("555-0142", in: redaction), in: model)
        let item = try #require(redaction.clicked.first)
        let box = try #require(model.boxes(in: clip).first)
        #expect(item.box == box.id && box.text == "555-0142" && box.drawnAt == 1)
        #expect(box.rect == redaction.fraction(item.cover).intersection(CGRect(x: 0, y: 0, width: 1, height: 1)))
        #expect(model.following[box.id] != nil && redaction.selected == nil)

        // Once deleted, it can be drawn again, and it goes when the text does.
        model.removeBox(box.id, from: clip)
        #expect(redaction.box(of: item, in: model) == nil)
        redaction.drawBox(over: item, in: model)
        let again = try #require(redaction.box(of: redaction.clicked[0], in: model))
        #expect(redaction.selected == again.id && model.following[again.id] != nil)
        redaction.remove(redaction.clicked[0], in: model)
        #expect(model.boxes(in: clip).isEmpty && model.following.isEmpty)
    }

    // A video saved before the search finished still leaves out a box the search covers where it was clicked.
    @Test func aSaveLeavesOutABoxTheSearchCovers() async throws {
        let clip = try Prober.probe(try await page().url, ffprobe: tools!.ffprobe)
        model.items = [.clip(clip)]
        let redaction = await paused(on: clip)
        defer { redaction.close() }
        redaction.click(try word("555-0142", in: redaction), in: model)
        redaction.list(in: model)
        model.drawBox(CGRect(x: 0.6, y: 0.1, width: 0.2, height: 0.1), in: clip)
        model.stopFollowing()
        #expect(model.boxes(in: clip).count == 2)
        let output = folder.file("out.mp4")
        model.encode(to: output)
        while model.isExporting {
            try await Task.sleep(for: .milliseconds(100))
        }
        if case let .failed(message) = model.state { Issue.record("\(message)") }
        let record = try #require(model.hiddenRecord(for: output))
        #expect(record.textPlaces.map(\.text) == ["555-0142"])
        #expect(record.drawnPlaces.count == 1)
        #expect(model.boxes(in: clip).map(\.text) == [nil])
    }
}
