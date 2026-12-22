import AppKit
@preconcurrency import AVFoundation
import Testing
import Vision

@Suite struct TextTrackTests {
    private func track(_ points: [(Double, Double)]) -> TextTrack {
        TextTrack(text: "4242", sightings: points.map { .init(time: $0.0, box: CGRect(x: 0.1, y: $0.1, width: 0.1, height: 0.05)) })
    }

    // From camp.mp4: the quick reading boxes "9611" at 25×9 pixels, the careful one every half second at 32×16 and a
    // couple of pixels over.
    @Test func stillTextGetsOneBoxThatStaysOnItsLine() {
        let quick = CGRect(x: 619 / 1728.0, y: 745 / 1080.0, width: 25 / 1728.0, height: 9 / 1080.0)
        let careful = CGRect(x: 618 / 1728.0, y: 743 / 1080.0, width: 32 / 1728.0, height: 16 / 1080.0)
        let readings = (0..<60).map { TextTrack.Sighting(time: Double($0) / 30, box: $0 % 15 == 0 ? careful : quick) }
        let steady = TextTrack(text: "9611", sightings: readings).steadied()
        let boxes = Set(stride(from: 0.0, through: 2, by: 0.01).compactMap { steady.box(at: $0) })
        #expect(boxes.count == 1)
        let box = boxes.first!.insetBy(dx: -1e-9, dy: -1e-9)
        #expect(box.contains(quick))
        #expect(box.minX <= careful.minX && box.maxX >= careful.maxX)
        // The careful reading's box takes in the gap between lines, so it doesn't set the height.
        #expect(boxes.first!.height < careful.height)
        #expect(box.minY <= careful.midY - quick.height / 2 && box.maxY >= careful.midY + quick.height / 2)
    }

    @Test func scrollingTextKeepsOneSize() {
        let readings = (0..<60).map { frame in
            let height = frame % 15 == 0 ? 0.015 : 0.009
            return TextTrack.Sighting(time: Double(frame) / 30, box: CGRect(x: 0.36, y: 0.7 - Double(frame) * 0.004, width: 0.015, height: height))
        }
        let steady = TextTrack(text: "9611", sightings: readings).steadied()
        let boxes = stride(from: 0.0, through: 1.9, by: 0.01).compactMap { steady.box(at: $0) }
        #expect(Set(boxes.map(\.height)).count == 1)
        #expect(boxes.first!.minY > boxes.last!.minY)
    }

    @Test func textThatJumpsIsntStretchedOver() {
        let steady = TextTrack(text: "9611", sightings: [
            .init(time: 0, box: CGRect(x: 0.3, y: 0.6, width: 0.02, height: 0.01)),
            .init(time: 0.5, box: CGRect(x: 0.3, y: 0.6, width: 0.02, height: 0.01)),
            .init(time: 0.6, box: CGRect(x: 0.3, y: 0.3, width: 0.02, height: 0.01)),
        ]).steadied()
        #expect(steady.box(at: 0.25)!.maxY < 0.62)
        #expect(steady.box(at: 0.6)!.minY < 0.31)
    }

    // From JC Penney at 353.93 s: a form jumped 62 pixels up between readings a tenth of a second apart, so a box
    // halfway between them would have left the text bare.
    @Test func textThatJumpsBetweenReadingsIsSpannedAcrossBothPlaces() {
        let before = CGRect(x: 0.247, y: 0.902, width: 0.026, height: 0.01), after = before.offsetBy(dx: 0, dy: -62 / 1080.0)
        let track = TextTrack(text: "55407", sightings: [.init(time: 353.80, box: before), .init(time: 353.88, box: before),
                                                         .init(time: 353.98, box: after)])
        #expect(track.span(at: 353.93) == before.union(after))
        #expect(track.span(at: 353.84) == nil)
        #expect(track.span(at: 354.0) == nil)
    }

    @Test func boxesFollowTheTextBetweenSightings() {
        let scrolling = track([(1, 0.8), (2, 0.6)])
        #expect(abs(scrolling.box(at: 1.5)!.minY - 0.7) < 0.0001)
    }

    // As when a window resizes: two readings a frame apart can't tell how the text is moving, so the box holds still.
    @Test func boxesDontFlyOffOnAMomentaryMove() {
        let track = TextTrack(text: "9611", sightings: [.init(time: 4.558, box: CGRect(x: 0.285, y: 0.601, width: 0.02, height: 0.02)),
                                                        .init(time: 4.575, box: CGRect(x: 0.258, y: 0.595, width: 0.02, height: 0.02))])
        #expect(track.box(at: 4.1)?.minX == 0.285)
        #expect(track.box(at: 5.0)?.minX == 0.258)
    }

    @Test func boxesStartEarlyAndEndLateMovingAsTheTextDid() {
        let scrolling = track([(1, 0.8), (2, 0.6)])
        #expect(abs(scrolling.box(at: 0.5)!.minY - 0.9) < 0.0001)
        #expect(abs(scrolling.box(at: 2.5)!.minY - 0.5) < 0.0001)
        #expect(scrolling.box(at: 0.4) == nil)
        #expect(scrolling.box(at: 2.6) == nil)
        let still = track([(3, 0.4)])
        #expect(still.box(at: 2.6)?.minY == 0.4)
    }
}

@Suite struct TextTrackerTests {
    // Each frame's time and the top of each box found in it.
    private func frames(_ readings: [(Double, [Double])]) -> [TextTracker.Frame] {
        readings.map { time, found in
            TextTracker.Frame(time: time, found: found.map { TextTracker.Found(text: "4242", box: CGRect(x: 0.1, y: $0, width: 0.1, height: 0.05)) })
        }
    }

    // Two rows showing the same card ending, the top one unread for a frame: the bottom row's reading stays with its
    // own track, and the top track holds its box through the gap.
    @Test func aRowMissedForAFrameDoesntTakeItsNeighboursReading() {
        let tracks = TextTracker.tracks(for: "4242", in: frames([(0, [0.50, 0.53]), (0.1, [0.53]), (0.2, [0.50, 0.53])]))
        #expect(tracks.count == 2)
        let top = tracks.first { $0.sightings[0].box.minY == 0.50 }!
        #expect(top.sightings.map(\.box.minY) == [0.50, 0.50])
        #expect(tracks.first { $0 != top }!.sightings.map(\.box.minY) == [0.53, 0.53, 0.53])
    }

    @Test func aShortGapKeepsOneTrack() {
        let tracks = TextTracker.tracks(for: "4242", in: frames([(0, [0.5]), (0.1, []), (0.2, [0.5])]))
        #expect(tracks.count == 1)
        #expect(tracks[0].sightings.map(\.time) == [0, 0.2])
    }

    @Test func aLongGapStartsANewTrack() {
        let tracks = TextTracker.tracks(for: "4242", in: frames([(0, [0.5]), (0.6, []), (1.2, []), (1.5, [0.5])]))
        #expect(tracks.count == 2)
    }

    // A screen recording adds no frames while nothing changes, so a pause between frames isn't the text going missing.
    @Test func aPauseWithoutFramesKeepsOneTrack() {
        let tracks = TextTracker.tracks(for: "4242", in: frames([(0, [0.5]), (3, [0.5])]))
        #expect(tracks.count == 1)
    }

    @Test func trackingFollowsAScroll() {
        let tracks = TextTracker.tracks(for: "4242", in: frames([(0, [0.8]), (0.1, [0.77]), (0.2, [0.74]), (0.4, [0.68])]))
        #expect(tracks.count == 1)
    }

    // When a new message pushes the chat up, the box follows the text to its new place instead of staying behind.
    @Test func aBoxDoesntLingerWhereTheTextJumpedFrom() {
        let tracks = TextTracker.covering(TextTracker.tracks(for: "4242", in: frames([
            (2.0, [0.574]), (2.2, [0.574]), (2.34, [0.574]), (2.37, [0.416]), (2.5, [0.416]),
        ])))
        #expect(tracks.count == 1)
        #expect(tracks[0].box(at: 2.37)?.minY == 0.416)
        #expect(tracks[0].box(at: 2.6)?.minY == 0.416)
    }

    // When the text turns up in another column, it's another place, and the old box stops at the jump.
    @Test func textInAnotherColumnIsAnotherPlace() {
        let found = [(2.0, 0.1, 0.574), (2.34, 0.1, 0.574), (2.37, 0.5, 0.416), (2.5, 0.5, 0.416)].map { time, x, y in
            TextTracker.Frame(time: time, found: [.init(text: "4242", box: CGRect(x: x, y: y, width: 0.1, height: 0.05))])
        }
        let tracks = TextTracker.covering(TextTracker.tracks(for: "4242", in: found))
        #expect(tracks.count == 2)
        #expect(abs(tracks[0].end - 2.37) < 0.0001)
        #expect(abs(tracks[1].start - (2.37 - TextTrack.jumpLead)) < 0.0001)
    }

    // From a terminal scrolled with a mouse wheel, three lines a notch: two places, each jumping 0.146 of the frame at a
    // time, and back. Each keeps one track, instead of leaving one behind at every line it stopped on.
    @Test func textScrolledANotchAtATimeKeepsItsTrack() {
        let steps = [0, 1, 2, 3, 2, 1, 0, 1, 2]
        let readings = steps.enumerated().map { frame, step in
            (Double(frame) / 30, [0.157 + 0.146 * Double(step), 0.01 + 0.146 * Double(step)])
        }
        let tracks = TextTracker.covering(TextTracker.tracks(for: "4242", in: frames(readings)))
        #expect(tracks.count == 2)
        #expect(tracks.allSatisfy { $0.sightings.count == steps.count })
    }

    // As when something sits over the text for a few seconds: the box stays through the gap.
    @Test func textThatPicksUpInTheSamePlaceIsCoveredThroughTheGap() {
        var readings: [(Double, [Double])] = [(0, [0.5]), (0.5, [0.5])]
        readings += (2...7).map { (Double($0) * 0.5, []) }
        readings.append((4, [0.5]))
        let tracks = TextTracker.covering(TextTracker.tracks(for: "4242", in: frames(readings)))
        #expect(tracks.count == 1)
        #expect(tracks[0].box(at: 2.5)?.minY == 0.5)
    }

    // A word cut short by the edge of one tile and read whole in the next is one place, boxed around both readings.
    @Test func aPlaceReadInTwoTilesGetsOneBoxAroundBoth() {
        let whole = TextTracker.Found(text: "4242", box: CGRect(x: 0.5, y: 0.5, width: 0.04, height: 0.02))
        let cut = TextTracker.Found(text: "4242", box: CGRect(x: 0.49, y: 0.5, width: 0.035, height: 0.02))
        let elsewhere = TextTracker.Found(text: "4242", box: CGRect(x: 0.1, y: 0.1, width: 0.04, height: 0.02))
        #expect(TextTracker.joined([whole], [cut, elsewhere]) == [.init(text: "4242", box: whole.box.union(cut.box)), elsewhere])
    }

    @Test func readingsAreMergedWithoutCountingAPlaceTwice() {
        let a = TextTracker.Found(text: "4242", box: CGRect(x: 0.1, y: 0.1, width: 0.1, height: 0.05))
        let nearlyA = TextTracker.Found(text: "4242", box: CGRect(x: 0.101, y: 0.1, width: 0.1, height: 0.05))
        let b = TextTracker.Found(text: "4242", box: CGRect(x: 0.5, y: 0.5, width: 0.1, height: 0.05))
        #expect(TextTracker.merge([a], [nearlyA, b]) == [a, b])
    }

    @Test func eachPlaceGetsItsOwnTrack() {
        let tracks = TextTracker.tracks(for: "4242", in: frames([(0, [0.5]), (0.1, [0.5, 0.1])]))
        #expect(tracks.map(\.sightings.count) == [2, 1])
    }

    @Test func framesInGapsAndAroundTracksAreReadAgain() {
        let all = frames([(0, []), (0.3, [0.5]), (0.4, []), (0.5, [0.5]), (1.5, []), (2.0, [])])
        let tracks = TextTracker.tracks(for: "4242", in: all)
        #expect(TextTracker.timesToRecheck(tracks, in: all) == [0, 0.4])
    }

    // The quick pass can lose text for a few seconds while something passes over it.
    @Test func shortGapsBetweenTracksAreReadAgain() {
        var readings: [(Double, [Double])] = [(0, [0.5])]
        readings += (1...8).map { (Double($0) * 0.5, []) }
        readings.append((4.5, [0.5]))
        readings += (10...20).map { (Double($0) * 0.5, []) }
        readings.append((10.5, [0.5]))
        let all = frames(readings)
        let tracks = TextTracker.tracks(for: "4242", in: all)
        #expect(tracks.count == 3)
        let recheck = TextTracker.timesToRecheck(tracks, in: all)
        #expect([1.0, 2.0, 3.5].allSatisfy { recheck.contains($0) })
        #expect(![6.5, 7.5, 8.5].contains { recheck.contains($0) })
    }

    // Re-reading looks around where the tracks near each time were seen, not at the whole frame.
    @Test func reReadingLooksAroundTheTracks() throws {
        let tracks = TextTracker.tracks(for: "4242", in: frames([(0, [0.5]), (0.1, []), (0.2, [0.5]), (9, [])]))
        let areas = TextTracker.areasToRecheck(tracks, at: [0.1])
        let area = try #require(areas[0.1])
        #expect(area.contains(CGRect(x: 0.1, y: 0.5, width: 0.1, height: 0.05)))
        #expect(abs(area.minX - 0) < 0.0001 && abs(area.maxX - 0.3) < 0.0001 && abs(area.minY - 0.4) < 0.0001)
    }

    @Test func matchesIgnoreCaseAndCatchReadingsOneCharacterOff() {
        let line = "card ending 9611 and 611, then 96111 and ABCD"
        let found = TextFinder.matches(of: "9611", in: line)
        #expect(found.map { String(line[$0.0]) } == ["9611", "9611", "611"])
        #expect(found.map(\.missing) == [0, 0, 1])
        #expect(TextFinder.matches(of: "abcd", in: line).map { String(line[$0.0]) } == ["ABCD"])
        // Look-alike characters count as the same.
        #expect(TextFinder.matches(of: "9611", in: "ending 96ll and 96I1").map { String("ending 96ll and 96I1"[$0.0]) } == ["96ll", "96I1"])
        // Short text could match too much by being one character off.
        #expect(TextFinder.matches(of: "and", in: "end and").count == 1)
    }

    // Short text matches only as a word of its own, but a letter next to a digit is still a word's edge.
    @Test func shortTextMatchesOnlyOnItsOwn() {
        func found(_ text: String, _ line: String) -> [String] {
            TextFinder.matches(of: text, in: line).map { String(line[$0.0]) }
        }
        #expect(found("MN", "Minneapolis, MN 55407") == ["MN"])
        #expect(found("MN", "Add a column") == [])
        #expect(found("MN", "MN55407") == ["MN"])
        #expect(found("534", "CVV534") == ["534"])
        #expect(found("534", "Order 15340") == [])
        #expect(found("9611", "x96112") == ["9611"])
    }

    // Card numbers, phone numbers, dates and words are written with different spaces and punctuation, or read with a
    // gap where there isn't one.
    @Test func matchesIgnoreSpacesAndPunctuation() {
        func found(_ text: String, _ line: String) -> [String] {
            TextFinder.matches(of: text, in: line).map { String(line[$0.0]) }
        }
        #expect(found("4242424242424242", "Card 4242 4242 4242 4242") == ["4242 4242 4242 4242"])
        #expect(found("4242 4242 4242 4242", "4242424242424242") == ["4242424242424242"])
        #expect(found("4242 4242 4242 4242", "4242-4242-4242-4242") == ["4242-4242-4242-4242"])
        #expect(found("4242 4242 4242 4242", "4242  4242 4242 4Z42") == ["4242  4242 4242 4Z42"])
        #expect(found("555-123-4567", "Call (555) 123-4567 now") == ["555) 123-4567"])
        #expect(found("555-123-4567", "555 123 4567") == ["555 123 4567"])
        #expect(found("55407", "MN 55 407") == ["55 407"])
        #expect(found("05/29", "Expires 05 / 29") == ["05 / 29"])
        #expect(found("Stephens", "Martha Ste phens") == ["Ste phens"])
        #expect(found("Martha", "rnartha") == ["rnartha"])
        // Each end is a word's edge, and a dot the text doesn't have isn't skipped, so prices don't match.
        #expect(found("05/29", "Total $105.29") == [])
        #expect(found("9611", "Total $96.11") == [])
    }

    // A phone number copied from an app or a web page can carry invisible direction marks and non-breaking hyphens.
    // They look the same in the list, but Vision never reads them.
    @Test func pastedInvisibleCharactersDontStopAMatch() {
        func found(_ text: String, _ line: String) -> [String] {
            TextFinder.matches(of: text, in: line).map { String(line[$0.0]) }
        }
        #expect(found("\u{202D}(512) 674\u{2011}5550\u{202C}", "(+1) (512) 674-5550") == ["512) 674-5550"])
        #expect(found("\u{202D}(512) 674\u{2011}5550\u{202C}", "5126745550") == ["5126745550"])
        #expect(found("\u{2068}5126745550\u{2069}", "(512) 674-5550") == ["512) 674-5550"])
        #expect(found("5126745550\u{200B}", "Phone 5126745550") == ["5126745550"])
        #expect(found("\u{FEFF}9611", "card ending 9611") == ["9611"])
        #expect(found("512\u{2010}674\u{2212}5550", "512-674-5550") == ["512-674-5550"])
    }

    // Text of eight characters or more with spaces or punctuation in it can be a character off for every eight.
    @Test func longerTextMatchesWithAFewMisreadings() {
        func found(_ text: String, _ line: String) -> [String] {
            TextFinder.matches(of: text, in: line).map { String(line[$0.0]) }
        }
        #expect(found("Martha Stephens", "To: Martha Stephans") == ["Martha Stephans"])
        #expect(found("martha@example.com", "martha@exarnple.com") == ["martha@exarnple.com"])
        #expect(found("martha@example.com", "marthaexample.com") == ["marthaexample.com"])
        #expect(found("4242 4242 4242 4242", "4242 4242 4242 4243") == ["4242 4242 4242 4243"])
        #expect(found("Martha Stephens", "Mary Stevenson") == [])
        // Four digits stay as strict as before: one off as a word of their own, not across a gap.
        #expect(found("9611", "96 12") == [])
    }
}

@Suite struct TextFinderTests {
    // A quickly read frame left on screen, and the last frame, are read again carefully.
    @Test func framesLeftOnScreenAreReadAgain() {
        let frames = [0, 0.1, 0.2, 0.7, 0.8, 5].enumerated().map { index, time in
            TextTracker.Frame(time: time, found: [], careful: index == 3)
        }
        #expect(TextFinder.stillFrames(frames) == [0.2, 0.8, 5])
    }

    @Test func reReadingIsSplitIntoSmallGroupsInOrder() {
        #expect(TextFinder.split([9.5, 1, 1.1, 1.2, 5, 9], size: 4) == [[1, 1.1, 1.2, 5], [9, 9.5]])
        #expect(TextFinder.split([], size: 12).isEmpty)
    }

    // "4242" 100 pixels wide, so 25 to a character, on a line 20 high.
    @Test func boxesArePaddedSoNoSliverOfALetterShows() {
        let rect = TextCover.rect(for: CGRect(x: 0.5, y: 0.5, width: 0.1, height: 0.02), characters: 4, width: 1000, height: 1000)
        #expect(rect.minX <= 492 && rect.maxX >= 608 && rect.minY <= 495 && rect.maxY >= 525)
        #expect(rect.minX > 487 && rect.maxX < 613 && rect.minY > 490 && rect.maxY < 530)
    }

    // Letters at x 40–100 and y 20–40, read with blank space around them as careful readings are.
    @Test func boxesAreTrimmedToTheirLetters() {
        let width = 200, height = 60
        var pixels = [UInt8](repeating: 30, count: width * height * 4)
        for y in 20..<40 {
            for x in 40..<100 where x % 15 < 11 {
                pixels.replaceSubrange((y * width + x) * 4..<(y * width + x) * 4 + 3, with: [230, 230, 230])
            }
        }
        let box = pixels.withUnsafeMutableBytes { bytes in
            let frame = TextLook.Frame(base: bytes.baseAddress!, bytesPerRow: width * 4, width: width, height: height)
            return TextFinder.inked(CGRect(x: 32 / 200.0, y: 15 / 60.0, width: 76 / 200.0, height: 35 / 60.0), in: frame,
                                    sideways: 15 / 200.0)
        }
        #expect(abs(box.minX * 200 - 40) < 0.5 && abs(box.maxX * 200 - 100) < 0.5)
        #expect(abs(box.minY * 60 - 20) < 0.5 && abs(box.maxY * 60 - 40) < 0.5)
    }

    // Trimming stops at the limit it's given, so a wrong reading can't uncover text.
    @Test func trimmingStopsAtACharacter() {
        let width = 200, height = 60
        var pixels = [UInt8](repeating: 30, count: width * height * 4)
        for y in 20..<40 {
            for x in 150..<160 {
                pixels.replaceSubrange((y * width + x) * 4..<(y * width + x) * 4 + 3, with: [230, 230, 230])
            }
        }
        let box = pixels.withUnsafeMutableBytes { bytes in
            let frame = TextLook.Frame(base: bytes.baseAddress!, bytesPerRow: width * 4, width: width, height: height)
            return TextFinder.inked(CGRect(x: 0.1, y: 15 / 60.0, width: 0.7, height: 35 / 60.0), in: frame, sideways: 0.05)
        }
        #expect(abs(box.minX * 200 - 30) < 0.5)
    }

    // A file with no video isn't counted as searched with nothing found, which would let it through unredacted.
    @Test func aFileWithoutVideoFailsInsteadOfFindingNothing() async throws {
        let folder = try TemporaryFolder()
        let sound = folder.file("sound.m4a")
        try run(tools!.ffmpeg, ["-v", "error", "-y", "-f", "lavfi", "-i", "sine=frequency=440:duration=1", sound.path])
        await #expect(throws: TextFinderError.self) { try await TextFinder.find(["9611"], in: sound) }
    }
}

@MainActor
@Suite struct HidingTextTests {
    @Test func hiddenTextIsCoveredEverywhereItScrollsAndTheRestStaysReadable() async throws {
        let folder = try TemporaryFolder()
        let video = folder.file("chat.mov")
        try await makeScrollingChat(video)

        let found = try await TextFinder.find(["4242"], in: video)
        let tracks = try #require(found["4242"])
        #expect(!tracks.isEmpty)

        let covered = folder.file("covered.mov")
        try await TextCover.write(video, covering: tracks, to: covered)
        let original = try readText(video)
        let after = try readText(covered)
        #expect(original.contains { $0.contains("4242") })
        #expect(!after.contains { $0.contains("4242") || $0.contains("424") })
        #expect(after.contains { $0.contains("Order total") })
    }

    // A box drawn while the text goes unread stays only where the text is. Both top lines are read at the start and end
    // of the clip, and the right one is gone in between, as when it scrolls away and back. The bottom line is read from
    // frame 20, and before that it's there unread for five frames, after other words.
    @Test func boxesAreOnlyDrawnWhereTheTextIs() async throws {
        let folder = try TemporaryFolder()
        let video = folder.file("held.mov")
        try await makeTextVideo(video, frames: 40) { frame in
            [("Card 4242", NSPoint(x: 100, y: 300)), (frame < 15 ? "Other words" : "Card 4242", NSPoint(x: 400, y: 100))]
                + (frame < 10 || frame >= 35 ? [("Card 4242", NSPoint(x: 700, y: 300))] : [])
        }
        func track(_ x: Double, _ y: Double, _ frames: [Int]) -> TextTrack {
            let box = CGRect(x: x / 1280, y: y / 720, width: 140 / 1280.0, height: 34 / 720.0)
            return TextTrack(text: "4242", sightings: frames.map { .init(time: Double($0) / 20, box: box) })
        }
        let both = [0, 1, 2, 3, 4, 35, 36, 37, 38, 39]
        let covered = folder.file("covered.mov")
        try await TextCover.write(video, covering: [track(100, 386, both), track(700, 386, both), track(400, 586, Array(20..<40))],
                                  to: covered)
        let left = CGRect(x: 100, y: 386, width: 140, height: 34), right = left.offsetBy(dx: 600, dy: 0)
        let bottom = CGRect(x: 400, y: 586, width: 140, height: 34)
        // Unread but there: covered.
        #expect(try brightness(of: covered, frame: 7, in: right) < 20)
        #expect(try brightness(of: covered, frame: 20, in: left) < 20)
        #expect(try brightness(of: covered, frame: 17, in: bottom) < 20)
        // Not there: no box.
        #expect(try brightness(of: covered, frame: 20, in: right) > 200)
        #expect(try brightness(of: covered, frame: 12, in: bottom) > 200)
        #expect(try brightness(of: covered, frame: 37, in: right) < 20)
    }

    // Text that jumps between two readings, as a page does when scrolled a notch, is covered wherever it is in between.
    @Test func textThatJumpsBetweenReadingsIsCoveredAtBothPlaces() async throws {
        let folder = try TemporaryFolder()
        let video = folder.file("jump.mov")
        try await makeTextVideo(video, frames: 20) { frame in [("Card 4242", NSPoint(x: 100, y: frame < 10 ? 300 : 200))] }
        let before = CGRect(x: 100, y: 386, width: 140, height: 34), after = before.offsetBy(dx: 0, dy: 100)
        func sightings(_ rect: CGRect, _ frames: [Int]) -> [TextTrack.Sighting] {
            frames.map { .init(time: Double($0) / 20, box: CGRect(x: rect.minX / 1280, y: rect.minY / 720, width: rect.width / 1280,
                                                                  height: rect.height / 720)) }
        }
        let track = TextTrack(text: "4242", sightings: sightings(before, [0, 4, 8]) + sightings(after, [12, 16]))
        let covered = folder.file("covered.mov")
        try await TextCover.write(video, covering: [track], to: covered)
        #expect(try brightness(of: covered, frame: 9, in: before) < 20)
        #expect(try brightness(of: covered, frame: 11, in: after) < 20)
    }

    // Between readings close together, a frame where the text looks different, as when it fades or is highlighted,
    // keeps its box.
    @Test func textUnreadBetweenCloseReadingsKeepsItsBox() async throws {
        let folder = try TemporaryFolder()
        let video = folder.file("fade.mov")
        try await makeTextVideo(video, frames: 20) { frame in [(frame >= 8 && frame < 12 ? "Other words" : "Card 4242", NSPoint(x: 100, y: 300))] }
        let place = CGRect(x: 100, y: 386, width: 140, height: 34)
        let box = CGRect(x: place.minX / 1280, y: place.minY / 720, width: place.width / 1280, height: place.height / 720)
        let track = TextTrack(text: "4242", sightings: [0, 4, 7, 12, 16].map { .init(time: Double($0) / 20, box: box) })
        let covered = folder.file("covered.mov")
        try await TextCover.write(video, covering: [track], to: covered)
        #expect(try brightness(of: covered, frame: 10, in: place) < 20)
    }

    // Other encodes can keep the hardware encoder too busy to start. The copy is made again with the software encoder,
    // and only for that failure.
    @Test func aBusyHardwareEncoderHandsTheCopyToTheSoftwareOne() async throws {
        let folder = try TemporaryFolder()
        let video = folder.file("card.mov")
        try await makeTextVideo(video, frames: 10) { _ in [("Card 4242", NSPoint(x: 100, y: 300))] }
        let place = CGRect(x: 100, y: 386, width: 140, height: 34)
        let box = CGRect(x: place.minX / 1280, y: place.minY / 720, width: place.width / 1280, height: place.height / 720)
        let track = TextTrack(text: "4242", sightings: (0..<10).map { .init(time: Double($0) / 20, box: box) })
        let covered = folder.file("covered.mov")
        let busy = Writers(failing: [busyEncoder])
        try await TextCover.write(video, covering: [track], to: covered, newWriter: busy.make)
        #expect(busy.made.count == 2 && !busy.made[0].usesSoftwareEncoder && busy.made[1].usesSoftwareEncoder)
        #expect(try brightness(of: covered, frame: 5, in: place) < 20)

        let other = Writers(failing: [NSError(domain: AVFoundationErrorDomain, code: AVError.unknown.rawValue)])
        await #expect(throws: (any Error).self) { try await TextCover.write(video, covering: [track], to: covered, newWriter: other.make) }
        #expect(other.made.count == 1)
    }

    // Text first read late, after sitting unread, is covered from when it appeared, but not before.
    @Test func textReadLateIsCoveredFromWhenItAppeared() async throws {
        let folder = try TemporaryFolder()
        let video = folder.file("late.mov")
        try await makeTextVideo(video, frames: 60) { frame in [(frame < 10 ? "Other words" : "Card 4242", NSPoint(x: 100, y: 300))] }
        let place = CGRect(x: 100, y: 386, width: 140, height: 34)
        let box = CGRect(x: place.minX / 1280, y: place.minY / 720, width: place.width / 1280, height: place.height / 720)
        let track = TextTrack(text: "4242", sightings: (50..<60).map { .init(time: Double($0) / 20, box: box) })
        let covered = folder.file("covered.mov")
        try await TextCover.write(video, covering: [track], to: covered)
        #expect(try brightness(of: covered, frame: 15, in: place) < 20)
        #expect(try brightness(of: covered, frame: 5, in: place) > 200)
    }

    // A number that shows for a quarter of a second, while the pointer wanders and nothing else on screen changes, is
    // found in every frame it shows in. Most of each frame reads as it did, so the search reuses those readings.
    @Test func textShownBrieflyOnAStillPageIsFound() async throws {
        let folder = try TemporaryFolder()
        let video = folder.file("brief.mov")
        try await makeTextVideo(video, frames: 80) { frame in
            var lines = [("Order total $36.00", NSPoint(x: 100, y: 600)), ("Shipping to Minneapolis", NSPoint(x: 100, y: 540)),
                         ("·", NSPoint(x: 600 + frame * 6, y: 200))]
            if (40..<45).contains(frame) { lines.append(("Card 4242", NSPoint(x: 900, y: 620))) }
            return lines
        }
        let tracks = try #require(try await TextFinder.find(["4242"], in: video)["4242"])
        for frame in 40..<45 {
            #expect(tracks.contains { $0.isSighted(at: Double(frame) / 20) })
        }
    }

    // Waits for the background search to look through every clip, for up to 3 minutes, since the scrolling chat can
    // take more than one while the whole suite runs.
    private func searched(_ model: StitchModel) async throws {
        for _ in 0..<1800 where model.clips.contains(where: { model.needsSearch($0) }) || model.searchingClip != nil {
            try await Task.sleep(for: .milliseconds(100))
        }
    }

    @Test func combiningWithoutCompressingWaitsUntilTheTextIsKnownNotToBeThere() async throws {
        let folder = try TemporaryFolder()
        let model = StitchModel()
        for name in ["1.mp4", "2.mp4"] {
            try makeVideo(folder.file(name), width: 320, height: 240)
            model.items.append(.clip(try Prober.probe(folder.file(name), ffprobe: tools!.ffprobe)))
        }
        #expect(model.canCombineWithoutCompressing)
        model.addHiddenText("9611")
        #expect(!model.canCombineWithoutCompressing)
        try await searched(model)
        #expect(model.canCombineWithoutCompressing)
        #expect(model.hidingLine == "Redacting 9611 · Not found in these clips")
        #expect(model.hiddenTextStatus(model.hiddenText[0]) == "Not found in these clips")
    }

    @Test func combiningCoversHiddenTextAndRecordsWhereInTheVideo() async throws {
        let folder = try TemporaryFolder()
        let video = folder.file("chat.mov")
        try await makeScrollingChat(video)
        let model = StitchModel()
        model.addTitleCard()
        model.items.append(.clip(try Prober.probe(video, ffprobe: tools!.ffprobe)))
        model.addHiddenText("4242")
        try await searched(model)
        #expect(model.hiddenTextStatus(model.hiddenText[0])?.hasPrefix("Found in") == true)
        #expect(!model.hiddenPlaces(in: model.clips[0]).isEmpty)

        let output = folder.file("out.mp4")
        model.encode(to: output)
        // This export's own covered copies, since other tests' exports put theirs in the same temporary folder.
        var copies: Set<URL> = []
        while model.isExporting {
            if let export = model.exports.last {
                copies.formUnion(export.coverCopies + (export.job?.temporaryFiles ?? []).filter { $0.lastPathComponent.hasPrefix("screen-stitch-covered-") })
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        if case let .failed(message) = model.state { Issue.record("\(message)") }
        let text = try readText(output)
        #expect(!text.contains { $0.contains("4242") })
        #expect(text.contains { $0.contains("Order total") })
        // The places are in the saved video's time, after the title card.
        let record = try #require(model.hiddenRecord(for: output))
        #expect(record.texts == ["4242"])
        #expect(record.places.map(\.clip) == [1])
        #expect(record.places[0].start >= model.titleCards[0].duration)
        let at = try #require(record.places[0].at), box = try #require(record.places[0].box)
        #expect(at >= record.places[0].start && at <= record.places[0].end)
        #expect(CGRect(x: 0, y: 0, width: 1, height: 1).contains(box))
        #expect(model.hiddenSummary(for: output) == "4242 redacted in 1 place. Check it before you share.")
        #expect(model.staleNote(for: output) == nil)
        model.addHiddenText("Order total")
        #expect(model.staleNote(for: output)?.full == "“Order total” isn't redacted in the saved video. Combine again to redact it.")
        #expect(model.newsVideo?.standardizedFileURL == output.standardizedFileURL)
        // The covered copy is gone once the video is made.
        #expect(!copies.isEmpty && copies.allSatisfy { !FileManager.default.fileExists(atPath: $0.path) })
    }

    @Test func theSummaryOnlyCallsFoundTextHidden() {
        let model = StitchModel()
        let video = URL(fileURLWithPath: "/tmp/out.mp4")
        let place = HiddenPlace(start: 1, end: 2, text: "9611", clip: 1)
        model.hiddenRecords[video] = HiddenRecord(texts: ["9611", "9820"], places: [place, place])
        #expect(model.hiddenSummary(for: video) == "9611 redacted in 2 places. 9820 wasn't found. Check them before you share.")
        model.hiddenRecords[video] = HiddenRecord(texts: ["9611", "9820"], places: [])
        #expect(model.hiddenSummary(for: video) == "Nothing was redacted. 9611 and 9820 weren't found.")
        // Boxes drawn by hand are counted apart from found text, and a box named like the text doesn't count as finding it.
        let box = HiddenPlace(start: 1, end: 2, text: "9820", clip: 1, drawn: true)
        model.hiddenRecords[video] = HiddenRecord(texts: ["9611", "9820"], places: [place, place, box])
        #expect(model.hiddenSummary(for: video) == "9611 redacted in 2 places. 1 box drawn by hand. 9820 wasn't found. Check them before you share.")
        model.hiddenRecords[video] = HiddenRecord(texts: [], places: [box, box])
        #expect(model.hiddenSummary(for: video) == "2 boxes drawn by hand. Check them before you share.")
    }

    @Test func eachLineIsItsOwnEntryAndShortOnesAreRefused() {
        let model = StitchModel()
        #expect(model.addHiddenText("a") == "Type at least 2 characters.")
        #expect(model.addHiddenText("9611\n 9820 \na\n") == nil)
        #expect(model.hiddenText.map(\.text) == ["9611", "9820"])
        model.setHiddenText("9611", isOn: false)
        #expect(model.activeHiddenText == ["9820"])
        // Adding text that's already there checks it again instead of adding it twice.
        model.addHiddenText("9611")
        #expect(model.hiddenText.map(\.isOn) == [true, true])
        #expect(model.hidingLine == "Redacting 9611 and 9820")
        model.removeHiddenText("9820")
        #expect(model.activeHiddenText == ["9611"])
    }

    @Test func recordsAreSavedWithTheSession() async throws {
        let folder = try TemporaryFolder()
        let video = folder.file("clip.mov")
        try makeVideo(video, width: 320, height: 240)
        let output = folder.file("out.mp4")
        try Data().write(to: output)
        let file = folder.file("session.json")
        let record = HiddenRecord(texts: ["9611"], places: [HiddenPlace(start: 1, end: 2, text: "9611", clip: 1)])
        try SavedSession(items: [.clip(video)], isManuallyOrdered: false, recordings: [], outputs: [output],
                         hiddenRecords: [output.path: record]).save(to: file)

        let model = StitchModel()
        model.sessionFile = file
        await model.restoreSession()?.value
        #expect(model.hiddenRecord(for: output) == record)
        model.saveSession()
        #expect(SavedSession.load(from: file)?.hiddenRecords == [output.path: record])
    }

    // What a search found is kept for the file as it is. A file changed since, even at the same path, is searched again.
    @Test func foundPlacesAreKeptUntilTheFileChanges() async throws {
        let folder = try TemporaryFolder()
        let cache = folder.file("cache")
        let video = folder.file("clip.mov")
        try makeVideo(video, width: 320, height: 240)
        let search = TextSearch(url: video, cacheFolder: cache)
        search.look(for: ["9611"])
        await search.finished()
        #expect(search.found["9611"] == [])
        #expect(TextSearch(url: video, cacheFolder: cache).found["9611"] == [])

        try makeVideo(video, width: 320, height: 240, seconds: 2)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(60)], ofItemAtPath: video.path)
        #expect(TextSearch(url: video, cacheFolder: cache).found["9611"] == nil)
        search.checkFile()
        #expect(search.found["9611"] == nil)
    }

    // Search Again throws away what was found, on disk too, so a relaunch doesn't bring a miss back.
    @Test func forgettingASearchReadsTheClipAfresh() async throws {
        let folder = try TemporaryFolder()
        let cache = folder.file("cache")
        let video = folder.file("clip.mov")
        try makeVideo(video, width: 320, height: 240)
        let search = TextSearch(url: video, cacheFolder: cache)
        search.look(for: ["9611"])
        await search.finished()
        #expect(search.found["9611"] == [])
        search.forget()
        #expect(search.found.isEmpty)
        #expect(TextSearch(url: video, cacheFolder: cache).found.isEmpty)
        search.look(for: ["9611"])
        #expect(search.isBusy)
        await search.finished()
        #expect(search.found["9611"] == [])
        #expect(TextSearch(url: video, cacheFolder: cache).found["9611"] == [])
    }

    // Only the chosen clips are searched again, and one already being searched starts over.
    @Test func searchAgainSearchesTheChosenClipsWithTheList() async throws {
        let folder = try TemporaryFolder()
        let model = StitchModel()
        for name in ["1.mp4", "2.mp4"] {
            try makeVideo(folder.file(name), width: 320, height: 240)
            model.items.append(.clip(try Prober.probe(folder.file(name), ffprobe: tools!.ffprobe)))
        }
        model.addHiddenText("9611")
        model.updateSearches()
        #expect(model.searchingClip == model.clips[0])
        model.searchAgain([model.clips[0].id])
        try await searched(model)
        #expect(!model.clips.contains { model.needsSearch($0) })
        model.searchAgain([model.clips[1].id])
        #expect(!model.needsSearch(model.clips[0]))
        #expect(model.needsSearch(model.clips[1]))
        try await searched(model)
        #expect(model.failedSearchClip == nil)
        #expect(model.hiddenTextStatus(model.hiddenText[0]) == "Not found in these clips")
    }

    // The row's spinner is drawn from `isBusy`, so it has to be told when the search ends.
    @Test func viewsAreToldWhenASearchEnds() async throws {
        let folder = try TemporaryFolder()
        let video = folder.file("clip.mov")
        try makeVideo(video, width: 320, height: 240)
        let search = TextSearch(url: video, cacheFolder: nil)
        search.look(for: ["9611"])
        #expect(search.isBusy)
        final class Flag: @unchecked Sendable { var isSet = false }
        let told = Flag()
        withObservationTracking { _ = search.isBusy } onChange: { told.isSet = true }
        await search.finished()
        #expect(!search.isBusy)
        #expect(told.isSet)
    }

    @Test func aClipThatCouldntBeSearchedSaysSo() async throws {
        let folder = try TemporaryFolder()
        let sound = folder.file("sound.m4a")
        try run(tools!.ffmpeg, ["-v", "error", "-y", "-f", "lavfi", "-i", "sine=frequency=440:duration=1", sound.path])
        let model = StitchModel()
        model.items = [.clip(Clip(url: sound, date: Date(), duration: 1, width: 320, height: 240, videoStream: 0, audioStreams: 1,
                                  fileSize: 0))]
        model.addHiddenText("9611")
        try await searched(model)
        #expect(model.hiddenTextStatus(model.hiddenText[0]) == "Couldn't search “sound.m4a”")
        #expect(model.hidingLine == "Redacting 9611 · Couldn't search “sound.m4a”")
        #expect(!model.canCombineWithoutCompressing)
    }

    @Test func eachSpotIsAPlaceWithinTheClip() {
        let box = CGRect(x: 0.1, y: 0.1, width: 0.1, height: 0.05)
        let tracks = [
            TextTrack(text: "a", sightings: [.init(time: 6, box: box), .init(time: 9.9, box: box)]),
            TextTrack(text: "a", sightings: [.init(time: 0.2, box: box), .init(time: 2, box: box)]),
            TextTrack(text: "a", sightings: [.init(time: 1, box: box.offsetBy(dx: 0, dy: 0.5))]),
        ]
        #expect(StitchModel.places(of: tracks, duration: 10) == [0...2.5, 0.5...1.5, 5.5...10])
    }

    // A smaller clip is centered in the saved video, so its boxes move in by the bars around it.
    @Test func placesKeepWhereTheBoxIsInTheSavedVideo() {
        let model = StitchModel()
        func clip(_ width: Int, _ height: Int) -> Clip {
            Clip(url: URL(fileURLWithPath: "/tmp/\(width).mov"), date: Date(), duration: 4, width: width, height: height, videoStream: 0,
                 audioStreams: 0, fileSize: 1)
        }
        let big = clip(1000, 500), small = clip(500, 250)
        let box = CGRect(x: 0.2, y: 0.4, width: 0.2, height: 0.1)
        let track = TextTrack(text: "a", sightings: [.init(time: 1, box: box), .init(time: 2, box: box)])
        let record = model.hiddenRecord(items: [.clip(big), .clip(small)], texts: ["a"], tracks: [big.id: [track], small.id: [track]],
                                        size: .original)
        #expect(record.places.map(\.at) == [1, 5])
        #expect(record.places[0].box == box)
        #expect(record.places[1].box == CGRect(x: 0.35, y: 0.45, width: 0.1, height: 0.05))

        // A drawn box is shown on the frame it was drawn on, where a following box was then, kept within its stretch.
        var drawn = DrawnBox(rect: box, start: 0.5, end: 3, drawnAt: 2)
        drawn.path = [.init(time: 0, x: 0.2, y: 0.4), .init(time: 1.5, x: 0.6, y: 0.2)]
        var early = DrawnBox(rect: box, start: 2.5, end: 9, drawnAt: 1)
        early.path = nil
        let boxed = model.hiddenRecord(items: [.clip(big), .clip(small)], texts: [], tracks: [:], boxes: [small.id: [drawn, early]], size: .original)
        #expect(boxed.places.map(\.text) == ["Box 1", "Box 2"] && boxed.places.allSatisfy { $0.drawn == true })
        #expect(boxed.places.map(\.at) == [6, 6.5] && boxed.places.map(\.end) == [7, 8])
        #expect(boxed.places[0].box == CGRect(x: 0.55, y: 0.35, width: 0.1, height: 0.05))
        #expect(boxed.places[1].box == CGRect(x: 0.35, y: 0.45, width: 0.1, height: 0.05))
    }
}

// A light chat window, 3 seconds long, where "card ending 4242" scrolls up from the bottom past the top edge while
// "Order total" stays put.
private func makeScrollingChat(_ url: URL) async throws {
    let width = 1280, height = 720, fps = 20, frames = 60
    let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 28), .foregroundColor: NSColor.black]
    try await writeFrames(url, width: width, height: height, times: (0..<frames).map { CMTime(value: CMTimeValue($0), timescale: CMTimeScale(fps)) }) { frame in
        NSColor(white: 0.97, alpha: 1).setFill()
        NSRect(x: 0, y: 0, width: width, height: height).fill()
        NSAttributedString(string: "Order total $36.00", attributes: attributes).draw(at: NSPoint(x: 80, y: 600))
        // From below the bottom edge to above the top one, counted from the bottom.
        let y = -40 + Double(frame) / Double(frames - 1) * Double(height + 60)
        NSAttributedString(string: "Booked on the card ending 4242 today", attributes: attributes).draw(at: NSPoint(x: 420, y: y))
    }
}

// Every line read in every frame, carefully.
// A 1280×720 white video at 20 frames a second, with each frame's lines of black text drawn at points from the bottom left.
private func makeTextVideo(_ url: URL, frames: Int, lines: (Int) -> [(String, NSPoint)]) async throws {
    let width = 1280, height = 720
    let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 28), .foregroundColor: NSColor.black]
    try await writeFrames(url, width: width, height: height, times: (0..<frames).map { CMTime(value: CMTimeValue($0), timescale: 20) }) { frame in
        NSColor.white.setFill()
        NSRect(x: 0, y: 0, width: width, height: height).fill()
        for (text, point) in lines(frame) {
            NSAttributedString(string: text, attributes: attributes).draw(at: point)
        }
    }
}

// The average brightness, 0 to 255, of a rectangle measured from the top left, in one frame of a video.
func brightness(of url: URL, frame index: Int, in rect: CGRect) throws -> Double {
    let asset = AVURLAsset(url: url)
    let reader = try AVAssetReader(asset: asset)
    let semaphore = DispatchSemaphore(value: 0)
    nonisolated(unsafe) var track: AVAssetTrack?
    asset.loadTracks(withMediaType: .video) { tracks, _ in
        track = tracks?.first
        semaphore.signal()
    }
    semaphore.wait()
    let output = AVAssetReaderTrackOutput(track: track!, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
    reader.add(output)
    reader.startReading()
    for _ in 0..<index {
        _ = output.copyNextSampleBuffer()
    }
    guard let sample = output.copyNextSampleBuffer(), let buffer = CMSampleBufferGetImageBuffer(sample) else { throw CocoaError(.fileReadCorruptFile) }
    CVPixelBufferLockBaseAddress(buffer, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
    let base = CVPixelBufferGetBaseAddress(buffer)!, bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
    var total = 0.0
    for y in Int(rect.minY)..<Int(rect.maxY) {
        for x in Int(rect.minX)..<Int(rect.maxX) {
            let pixel = base.advanced(by: y * bytesPerRow + x * 4).assumingMemoryBound(to: UInt8.self)
            total += (Double(pixel[0]) + Double(pixel[1]) + Double(pixel[2])) / 3
        }
    }
    return total / (rect.width * rect.height)
}

private func readText(_ url: URL) throws -> [String] {
    let asset = AVURLAsset(url: url)
    let reader = try AVAssetReader(asset: asset)
    let semaphore = DispatchSemaphore(value: 0)
    nonisolated(unsafe) var track: AVAssetTrack?
    asset.loadTracks(withMediaType: .video) { tracks, _ in
        track = tracks?.first
        semaphore.signal()
    }
    semaphore.wait()
    let output = AVAssetReaderTrackOutput(track: track!, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
    reader.add(output)
    reader.startReading()
    var lines: [String] = []
    while let sample = output.copyNextSampleBuffer(), let buffer = CMSampleBufferGetImageBuffer(sample) {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        try VNImageRequestHandler(cvPixelBuffer: buffer).perform([request])
        lines += (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
    }
    return lines
}

@Suite struct TileTests {
    // A white frame, 1600×1000 unless given, with 20-point black text at points from the bottom left, and grey
    // rectangles over it.
    private func frame(_ lines: [(String, NSPoint)], grey: [NSRect] = [], width: Int = 1600, height: Int = 1000) -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, nil, &buffer)
        let pixels = buffer!
        CVPixelBufferLockBaseAddress(pixels, [])
        let context = CGContext(data: CVPixelBufferGetBaseAddress(pixels), width: width, height: height, bitsPerComponent: 8,
                                bytesPerRow: CVPixelBufferGetBytesPerRow(pixels), space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        NSColor.white.setFill()
        NSRect(x: 0, y: 0, width: width, height: height).fill()
        let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 20), .foregroundColor: NSColor.black]
        for (text, point) in lines {
            NSAttributedString(string: text, attributes: attributes).draw(at: point)
        }
        NSColor.gray.setFill()
        grey.forEach { $0.fill() }
        NSGraphicsContext.restoreGraphicsState()
        CVPixelBufferUnlockBaseAddress(pixels, [])
        return pixels
    }

    @Test func bigFramesAreReadInOverlappingTiles() {
        let tiles = TextFinder.tiles(width: 1622, height: 1080)
        #expect(tiles.count == 6)
        #expect(tiles.allSatisfy { Int($0.minX) % 4 == 0 && $0.width <= 815 && $0.height <= 648 && $0.maxX <= 1622 && $0.maxY <= 1080 })
        // Anything a quarter of the frame across and a fifth of it high is whole in at least one tile.
        let spots = stride(from: 0, through: 1622 - 405, by: 9).flatMap { x in
            stride(from: 0, through: 1080 - 216, by: 9).map { y in CGRect(x: x, y: y, width: 405, height: 216) }
        }
        #expect(spots.allSatisfy { spot in tiles.contains { $0.contains(spot) } })
        #expect(TextFinder.tiles(width: 3456, height: 2234).allSatisfy { $0.width <= 1731 && $0.height <= 1728 })
        #expect(TextFinder.tiles(width: 756, height: 596) == [CGRect(x: 0, y: 0, width: 756, height: 596)])
        #expect(TextFinder.tiles(width: 1222, height: 708).map(\.width) == [734, 734])
    }

    // Text read in a tile is placed where it is in the whole frame, once, though two tiles hold it.
    @Test func readingsInTilesArePlacedInTheWholeFrame() throws {
        let tiles = TextFinder.tiles(width: 1600, height: 1000)
        for point in [NSPoint(x: 1200, y: 150), NSPoint(x: 700, y: 480)] {
            let buffer = frame([("Card 4242", point)])
            let whole = try TextFinder.recognize(["4242"], in: buffer, level: .accurate)
            let tiled = try TextFinder.recognize(["4242"], in: buffer, level: .accurate, tiles: tiles)
            #expect(whole.count == 1)
            #expect(tiled.count == 1)
            #expect(abs(tiled[0].box.midX - whole[0].box.midX) * 1600 < 3 && abs(tiled[0].box.midY - whole[0].box.midY) * 1000 < 3)
        }
    }

    // Readings carry on while their text looks the same, and only the part of the frame that changed is read again.
    @Test func onlyWhatChangedIsReadAgain() throws {
        let tiles = TextFinder.tiles(width: 1600, height: 1000)
        var reader = ChangeReader(level: .accurate, tiles: tiles)
        let card = ("Card 4242", NSPoint(x: 100, y: 850))
        let first = try reader.read(["4242"], in: frame([card]))
        #expect(first.count == 1)
        #expect(reader.lastRead == tiles)
        // A small change is read as a small crop around it.
        let corner = frame([card], grey: [NSRect(x: 1500, y: 40, width: 60, height: 60)])
        #expect(reader.still(in: corner) == first)
        #expect(try reader.read(["4242"], in: corner) == first)
        #expect(reader.lastRead.count == 1)
        #expect(reader.lastRead[0].contains(CGRect(x: 1500, y: 900, width: 60, height: 60)))
        #expect(reader.lastRead[0].width * reader.lastRead[0].height < 1600 * 1000 / 10)
        #expect(try reader.read(["4242"], in: corner) == first)
        #expect(reader.lastRead.isEmpty)
        let hidden = frame([card], grey: [NSRect(x: 90, y: 840, width: 300, height: 50)])
        #expect(reader.still(in: hidden).isEmpty)
        #expect(try reader.read(["4242"], in: hidden).isEmpty)
        // A change bigger than a tile is read in the tiles it touches, and a small one beside it as a crop.
        let big = frame([card], grey: [NSRect(x: 0, y: 0, width: 1600, height: 300)])
        #expect(try reader.read(["4242"], in: big) == first)
        #expect(reader.lastRead.count == 4)
        #expect(Set(reader.lastRead.prefix(3)) == Set(tiles.filter { $0.maxY > 700 }))
    }

    // Reading the whole frame again reads only the tiles that changed, and reuses what the rest read last time. A
    // digit changing is enough for its tile to be read again.
    @Test func aWholeReadReadsAgainOnlyTilesThatChanged() throws {
        var reader = ChangeReader(level: .accurate, tiles: TextFinder.tiles(width: 1600, height: 1000))
        let memory = try #require(reader.memory)
        let total = ("Order total $36.00", NSPoint(x: 1100, y: 100))
        #expect(try reader.read(["4242"], in: frame([total, ("Card 4200", NSPoint(x: 100, y: 850))]), everything: true).isEmpty)
        let reads = memory.reads
        let found = try reader.read(["4242"], in: frame([total, ("Card 4242", NSPoint(x: 100, y: 850))]), everything: true)
        #expect(found.count == 1)
        // Only the tile with the changed digit is read again.
        #expect(memory.reads - reads < reader.lastRead.count)
        #expect(memory.reads > reads)
        let reused = memory.reads
        let again = try reader.read(["4242"], in: frame([total, ("Card 4242", NSPoint(x: 100, y: 850))]), everything: true)
        #expect(memory.reads == reused)
        #expect(again.count == 1 && again[0].box.insetBy(dx: -0.0001, dy: -0.0001).contains(found[0].box))
    }

    @Test func readingWithinAnAreaReadsOnlyThere() throws {
        var reader = ChangeReader(level: .accurate, tiles: TextFinder.tiles(width: 1600, height: 1000))
        let found = try reader.read(["4242"], in: frame([("Card 4242", NSPoint(x: 100, y: 850)), ("Card 4242", NSPoint(x: 1200, y: 100))]),
                                    within: CGRect(x: 0, y: 0, width: 0.25, height: 0.25))
        #expect(found.count == 1)
        #expect(reader.lastRead.allSatisfy { CGRect(x: 0, y: 0, width: 401, height: 251).contains($0) })
    }

    // Text that turns up next to a change is read whole, though only part of the frame is read.
    @Test func newTextIsReadInTheCropAroundIt() throws {
        var reader = ChangeReader(level: .accurate, tiles: TextFinder.tiles(width: 1600, height: 1000))
        #expect(try reader.read(["4242"], in: frame([("Order total", NSPoint(x: 100, y: 850))])).isEmpty)
        let found = try reader.read(["4242"], in: frame([("Order total", NSPoint(x: 100, y: 850)), ("Card 4242", NSPoint(x: 900, y: 500))]))
        #expect(found.count == 1)
        #expect(reader.lastRead.count == 1)
    }

    // A line typed a key at a time changes only around the last key, and the crop there cuts the line short. The line
    // is read again whole.
    @Test func aLineCutByTheCropIsReadWhole() throws {
        let text = "marthastephens@examplecorp"
        var reader = ChangeReader(level: .accurate, tiles: TextFinder.tiles(width: 1600, height: 1000))
        let field = ("Email", NSPoint(x: 600, y: 540))
        #expect(try reader.read([text], in: frame([field, ("marthastephens@exampleXXXX", NSPoint(x: 600, y: 500))])).isEmpty)
        let found = try reader.read([text], in: frame([field, (text, NSPoint(x: 600, y: 500))]))
        #expect(found.count == 1)
        #expect(reader.lastRead.allSatisfy { $0.minX > 600 })
    }

    // A line longer than the tiles overlap is cut by every tile, and is read again across them.
    @Test func aLineLongerThanTheOverlapIsReadWhole() throws {
        let text = "1234 West Elm Street Apartment 12, Minneapolis, MN 55407"
        var reader = ChangeReader(level: .accurate, tiles: TextFinder.tiles(width: 1600, height: 1000))
        #expect(try reader.read([text], in: frame([(text, NSPoint(x: 300, y: 500))])).count == 1)
    }

    // Re-reading clips each change to the area around the text, so a change that reaches 2 pixels into that area is a
    // crop 2 pixels tall. Vision refuses a picture that thin, so it's read 3 pixels tall and the search carries on.
    @Test func aChangeJustInsideTheAreaReadsAgainWithoutFailing() throws {
        var reader = ChangeReader(level: .accurate, tiles: TextFinder.tiles(width: 1600, height: 1000))
        let card = ("Card 4242", NSPoint(x: 100, y: 300))
        #expect(try reader.read(["4242"], in: frame([card])).count == 1)
        // The grey's squares and those around them reach down to 576 pixels from the top, and the area starts at 574.
        let found = try reader.read(["4242"], in: frame([card], grey: [NSRect(x: 700, y: 480, width: 60, height: 20)]),
                                    within: CGRect(x: 0, y: 0.575, width: 1, height: 0.4))
        #expect(found.count == 1)
        #expect(reader.lastRead == [CGRect(x: 544, y: 574, width: 352, height: 2)])
    }

    // A part too thin for Vision grows to 3 pixels within the frame, and a frame that thin has nothing to read.
    @Test func partsTooThinForVisionGrowWithinTheFrame() throws {
        let buffer = frame([("Card 4242", NSPoint(x: 100, y: 900))], width: 1920, height: 1080)
        let slivers = [CGRect(x: 108, y: 499, width: 1704, height: 2), CGRect(x: 100, y: 1079, width: 1500, height: 1),
                       CGRect(x: 1919, y: 0, width: 1, height: 1080)]
        let found = try TextFinder.recognize(["4242"], in: buffer, level: .accurate,
                                             tiles: slivers + [CGRect(x: 0, y: 0, width: 960, height: 648)])
        #expect(found.count == 1)
        #expect(TextFinder.readable(slivers[0], width: 1920, height: 1080) == CGRect(x: 108, y: 499, width: 1704, height: 3))
        #expect(TextFinder.readable(slivers[1], width: 1920, height: 1080) == CGRect(x: 100, y: 1077, width: 1500, height: 3))
        #expect(TextFinder.readable(slivers[2], width: 1920, height: 1080) == CGRect(x: 1916, y: 0, width: 4, height: 1080))
        #expect(TextFinder.readable(CGRect(x: 0, y: 0, width: 1920, height: 2), width: 1920, height: 2) == nil)
    }

    // Red on grey can be as bright as the grey, so a change is judged by each colour.
    @Test func aChangeOfColourAloneIsAChange() {
        var pixels = [UInt8](repeating: 0, count: 40 * 20 * 4)
        for index in stride(from: 0, to: pixels.count, by: 4) {
            pixels[index] = 56; pixels[index + 1] = 56; pixels[index + 2] = 56; pixels[index + 3] = 255
        }
        pixels.withUnsafeMutableBytes { bytes in
            let frame = TextLook.Frame(base: bytes.baseAddress!, bytesPerRow: 40 * 4, width: 40, height: 20)
            let patch = Patch(frame, CGRect(x: 10, y: 5, width: 20, height: 10))
            let red = (8 * 40 + 15) * 4
            bytes[red] = 0; bytes[red + 1] = 0; bytes[red + 2] = 224
            #expect(patch.changed(in: frame))
        }
    }

    @Test func compressionNoiseIsntAChange() {
        var pixels = [UInt8](repeating: 200, count: 40 * 20 * 4)
        pixels.withUnsafeMutableBytes { bytes in
            let frame = TextLook.Frame(base: bytes.baseAddress!, bytesPerRow: 40 * 4, width: 40, height: 20)
            let patch = Patch(frame, CGRect(x: 10, y: 5, width: 20, height: 10))
            bytes[(8 * 40 + 15) * 4 + 1] = 220
            #expect(!patch.changed(in: frame))
            bytes[(8 * 40 + 15) * 4 + 1] = 255
            #expect(patch.changed(in: frame))
        }
    }
}

@Suite struct FrameLookTests {
    // A grey frame, 64×36 unless given, with the green of any pixels changed by `change`.
    private func frame(grey: UInt8 = 200, width: Int = 64, height: Int = 36, change: [(Int, Int, Int)] = []) -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, nil, &buffer)
        let pixels = buffer!
        CVPixelBufferLockBaseAddress(pixels, [])
        let row = CVPixelBufferGetBytesPerRow(pixels)
        let base = CVPixelBufferGetBaseAddress(pixels)!.assumingMemoryBound(to: UInt8.self)
        memset(base, Int32(grey), row * height)
        for (x, y, delta) in change {
            base[y * row + x * 4 + 1] = UInt8(Int(grey) + delta)
        }
        CVPixelBufferUnlockBaseAddress(pixels, [])
        return pixels
    }

    @Test func compressionNoiseLooksTheSame() {
        let read = FrameLook(frame())
        #expect(FrameLook(frame(change: [(3, 4, 12), (40, 20, -16)])).looksLike(read))
    }

    @Test func oneVisibleChangeIsEnough() {
        let read = FrameLook(frame())
        #expect(!FrameLook(frame(change: [(63, 35, 17)])).looksLike(read))
    }

    // Pixels are compared 16 at a time, so a change in a row's last few pixels, past the last whole 16, counts too.
    @Test func aChangeAtTheEndOfAnOddRowIsSeen() {
        let read = FrameLook(frame(width: 61, height: 7))
        #expect(FrameLook(frame(width: 61, height: 7, change: [(60, 6, 10)])).looksLike(read))
        #expect(!FrameLook(frame(width: 61, height: 7, change: [(60, 6, 17)])).looksLike(read))
        #expect(!FrameLook(frame(width: 61, height: 7, change: [(47, 3, -17)])).looksLike(read))
    }

    // Each step of a fade is small, but frames are compared with the one that was read, so the change adds up.
    @Test func aSlowFadeIsntMissed() {
        let read = FrameLook(frame(grey: 200))
        #expect(FrameLook(frame(grey: 190)).looksLike(read))
        #expect(!FrameLook(frame(grey: 180)).looksLike(read))
    }
}

@Suite struct SearchControlTests {
    private func priority(of process: Process) throws -> Int {
        Int(try run(URL(fileURLWithPath: "/bin/ps"), ["-o", "pri=", "-p", "\(process.processIdentifier)"])
            .trimmingCharacters(in: .whitespacesAndNewlines)) ?? -1
    }

    // While recording, workers drop to the background band, and a worker started meanwhile joins them.
    @Test func workersMoveToTheBackgroundAndBack() throws {
        let control = SearchControl()
        // Idle, since the scheduler lowers a busy process's priority under load, in the background or not. An idle one
        // sits at 4 in the background band and 31 out of it.
        let idle = { () throws -> Process in
            let worker = Process()
            worker.executableURL = URL(fileURLWithPath: "/bin/sleep")
            worker.arguments = ["60"]
            try worker.run()
            return worker
        }
        let first = try idle()
        control.add(first)
        control.setBackground(true)
        let second = try idle()
        control.add(second)
        Thread.sleep(forTimeInterval: 0.3)
        #expect(try priority(of: first) < 10)
        #expect(try priority(of: second) < 10)
        control.setBackground(false)
        Thread.sleep(forTimeInterval: 0.3)
        #expect(try priority(of: first) > 20)
        control.stop()
        first.waitUntilExit()
        second.waitUntilExit()
        #expect(first.terminationReason == .uncaughtSignal)
    }
}

// Stand-in workers, as shell scripts that write frames the way a real worker does. One test at a time, since the chatty
// test's dozens of workers would hold up a stand-in that has only a moment to answer.
@Suite(.serialized) struct WorkerTests {
    private let frame = #"{"time":1,"found":[{"text":"9611","box":[[0.1,0.2],[0.3,0.04]]}],"careful":false}"#

    private func worker(_ script: String, in folder: TemporaryFolder) throws -> URL {
        let url = folder.file("worker.sh")
        try "#!/bin/sh\n\(script)\n".write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url
    }

    private func read(with worker: URL, stallLimit: Double = TextFinder.stallLimit) async throws -> [TextTracker.Frame] {
        try await TextFinder.read(URL(fileURLWithPath: "/dev/null"), from: 0, to: 20, pass: .sampled, texts: ["9611"],
                                  control: SearchControl(), worker: worker, stallLimit: stallLimit) { _ in }
    }

    // The first run hangs, as when Vision gets stuck, and the second reads normally. Left alone, the stuck run would end
    // after a minute having read nothing, so reading the frame shows it was stopped and run again.
    @Test func aStalledWorkerIsStoppedAndItsStretchReadAgain() async throws {
        let folder = try TemporaryFolder()
        let tried = folder.file("tried")
        let worker = try worker("""
            if [ ! -e '\(tried.path)' ]; then touch '\(tried.path)'; exec sleep 60; fi
            echo '\(frame)'
            """, in: folder)
        // Long enough for the second run to start and answer on a machine busy with other test runs.
        let frames = try await read(with: worker, stallLimit: 10)
        #expect(frames.map(\.time) == [1])
    }

    @Test func aWorkerThatStallsTwiceFailsTheSearch() async throws {
        let folder = try TemporaryFolder()
        let worker = try worker("echo '\(frame)'\nexec sleep 60", in: folder)
        await #expect {
            _ = try await read(with: worker, stallLimit: 0.6)
        } throws: { error in
            guard case let TextFinderError.failed(message) = error else { return false }
            return message.contains("stopped responding twice")
        }
    }

    // Many more workers than Swift has shared threads, each with far more to say than a pipe holds, on both outputs.
    @Test func chattyWorkersDontStarveEachOther() async throws {
        let folder = try TemporaryFolder()
        let worker = try worker("""
            yes 'something went a little wrong' | head -n 20000 >&2
            yes '\(frame)' | head -n 2000
            """, in: folder)
        let count = 3 * ProcessInfo.processInfo.activeProcessorCount
        let read = try await withThrowingTaskGroup(of: Int.self) { group in
            for _ in 0..<count {
                group.addTask { try await self.read(with: worker, stallLimit: 20).count }
            }
            return try await group.reduce(into: []) { $0.append($1) }
        }
        #expect(read == Array(repeating: 2000, count: count))
    }

    // A failed warm-up is only logged, so a broken one would go unnoticed without this.
    @Test func theWarmUpWorkerReadsAndExits() throws {
        let process = Process()
        process.executableURL = Bundle.main.executableURL
        process.arguments = ["--find-text", "--warm-up"]
        try process.run()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
    }

    // What a failing worker says on its error output is what the search reports.
    @Test func aFailingWorkersMessageIsKept() async throws {
        let folder = try TemporaryFolder()
        let worker = try worker("yes 'noise' | head -n 20000 >&2\necho 'The file is damaged.' >&2\nexit 1", in: folder)
        await #expect {
            _ = try await read(with: worker)
        } throws: { error in
            guard case let TextFinderError.failed(message) = error else { return false }
            return message.hasSuffix("The file is damaged.")
        }
    }
}

@MainActor
@Suite struct RedactSwitchTests {
    @Test func turningRedactionOffKeepsTheListButRedactsNothing() {
        let model = StitchModel()
        model.addHiddenText("9611\nStephens")
        model.redactsText = false
        #expect(model.activeHiddenText.isEmpty)
        #expect(model.hiddenText.map(\.text) == ["9611", "Stephens"])
        model.redactsText = true
        #expect(model.activeHiddenText == ["9611", "Stephens"])
        model.clearHiddenText()
        #expect(model.hiddenText.isEmpty)
    }
}
