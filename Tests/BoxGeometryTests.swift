import CoreGraphics
import Foundation
import Testing

// Where a redaction box's sideways padding ends, next to other words on the line.
@Suite struct BoxGeometryTests {
    // A white BGRA strip with black glyphs, each a column range, on rows 10..<19 (9-pixel text).
    private final class Strip {
        let width = 200, height = 30
        var pixels: [UInt8]

        init(glyphs: [Range<Int>], shade: UInt8 = 0) {
            pixels = [UInt8](repeating: 255, count: 200 * 30 * 4)
            for glyph in glyphs {
                for y in 10..<19 {
                    for x in glyph {
                        for channel in 0..<3 { pixels[(y * width + x) * 4 + channel] = shade }
                    }
                }
            }
        }

        func fitted(_ box: CGRect, characters: Int) -> (rect: CGRect, fitted: CGRect) {
            let padded = TextCover.rect(for: CGRect(x: box.minX / Double(width), y: box.minY / Double(height),
                                                  width: box.width / Double(width), height: box.height / Double(height)),
                                      characters: characters, width: Double(width), height: Double(height))
            return pixels.withUnsafeMutableBytes { bytes in
                let frame = TextLook.Frame(base: bytes.baseAddress!, bytesPerRow: width * 4, width: width, height: height)
                return (padded, TextCover.fitted(padded, around: box, in: frame))
            }
        }
    }

    // "55407" as five 5-pixel glyphs a pixel apart, from x = 50 to 79.
    private let word = (0..<5).map { 50 + $0 * 6 ..< 55 + $0 * 6 }

    @Test func paddingStopsHalfwayToTheNextWord() {
        // Words 2 pixels away on either side, closer than the padding reaches.
        let strip = Strip(glyphs: [45..<48] + word + [81..<86])
        let (rect, drawn) = strip.fitted(CGRect(x: 50, y: 10, width: 29, height: 9), characters: 5)
        #expect(rect.maxX > 81 && rect.minX < 48)
        #expect(drawn.maxX <= 81 && drawn.maxX >= 80)
        #expect(drawn.minX >= 48 && drawn.minX <= 49)
        #expect(drawn.minY == rect.minY && drawn.height == rect.height)
    }

    @Test func aWideGapKeepsTheFullPadding() {
        let strip = Strip(glyphs: [20..<25] + word + [100..<105])
        let (rect, drawn) = strip.fitted(CGRect(x: 50, y: 10, width: 29, height: 9), characters: 5)
        #expect(drawn == rect)
    }

    @Test func theTextsOwnInkStaysCoveredWhenTheBoxIsOff() {
        // The box sits 2 pixels left of the text, as between readings of moving text.
        let strip = Strip(glyphs: word + [83..<88])
        let (_, drawn) = strip.fitted(CGRect(x: 48, y: 10, width: 29, height: 9), characters: 5)
        #expect(drawn.minX <= 50 && drawn.maxX >= 79 && drawn.maxX <= 83)
    }

    @Test func aGapNarrowerThanASpaceKeepsThePadding() {
        // A glyph a pixel past the box may be the text's own last letter.
        let strip = Strip(glyphs: word + [80..<85])
        let (rect, drawn) = strip.fitted(CGRect(x: 50, y: 10, width: 29, height: 9), characters: 5)
        #expect(drawn == rect)
    }

    @Test func faintTextKeepsThePadding() {
        let strip = Strip(glyphs: word + [82..<87], shade: 240)
        let (rect, drawn) = strip.fitted(CGRect(x: 50, y: 10, width: 29, height: 9), characters: 5)
        #expect(drawn == rect)
    }

    // From JC Penney: 4,311 readings of "55407" in a chat bubble box it at x 401-443, and three take in part of the "a"
    // of the next word or a blank to the left.
    @Test func aStrayWideReadingDoesntWidenAStillBox() {
        func reading(_ minX: Double, _ maxX: Double) -> CGRect {
            CGRect(x: minX / 1622, y: 974 / 1080.0, width: (maxX - minX) / 1622, height: 11 / 1080.0)
        }
        var readings = (0..<400).map { TextTrack.Sighting(time: Double($0) / 30, box: reading(401, 443)) }
        readings[100].box = reading(400, 451)
        readings[200].box = reading(400, 451)
        readings[300].box = reading(395, 442)
        let steady = TextTrack(text: "55407", sightings: readings).steadied()
        let drawn = steady.box(at: 5)!
        #expect(abs(drawn.minX * 1622 - 401) < 0.01 && abs(drawn.maxX * 1622 - 443) < 0.01)
        // A short stretch keeps every reading inside its box.
        let short = TextTrack(text: "55407", sightings: Array(readings[95..<105])).steadied().box(at: readings[100].time)!
        #expect(abs(short.maxX * 1622 - 451) < 0.01)
    }
}
