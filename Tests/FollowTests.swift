import AppKit
import AVFoundation
import Foundation
import Testing

private let font = NSFont.systemFont(ofSize: 24)
private let phone = "Call (512) 555-0142"
private let total = "Order total $36.00"

// The area around `text` drawn at `point` from the bottom left of a 640×360 frame, as a fraction of the frame from the
// top left, with a little room around it as a box drawn by hand would have.
private func area(around text: String, at point: NSPoint) -> CGRect {
    let size = NSAttributedString(string: text, attributes: [.font: font]).size()
    return CGRect(x: (point.x - 3) / 640, y: (360 - point.y - size.height - 3) / 360, width: (size.width + 6) / 640,
                  height: (size.height + 6) / 360)
}

// A 640×360 white video at 20 frames a second, with each frame's lines of black text drawn at points from the bottom left,
// and with `header`, a dark bar 40 pixels tall over the top, as a page's header that stays put while the page scrolls.
private func makeLinesVideo(_ url: URL, frames: Int, header: Bool = false, lines: (Int) -> [(String, NSPoint)]) async throws {
    let width = 640, height = 360
    let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
    ])
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
    ])
    writer.add(input)
    writer.startWriting()
    writer.startSession(atSourceTime: .zero)
    let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.black]
    for frame in 0..<frames {
        while !input.isReadyForMoreMediaData {
            try await Task.sleep(for: .milliseconds(5))
        }
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &buffer)
        let pixels = buffer!
        CVPixelBufferLockBaseAddress(pixels, [])
        let context = CGContext(data: CVPixelBufferGetBaseAddress(pixels), width: width, height: height, bitsPerComponent: 8,
                                bytesPerRow: CVPixelBufferGetBytesPerRow(pixels), space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        NSColor.white.setFill()
        NSRect(x: 0, y: 0, width: width, height: height).fill()
        for (text, point) in lines(frame) {
            NSAttributedString(string: text, attributes: attributes).draw(at: point)
        }
        if header {
            NSColor(white: 0.15, alpha: 1).setFill()
            NSRect(x: 0, y: height - 40, width: width, height: 40).fill()
            NSAttributedString(string: "Checkout", attributes: [.font: font, .foregroundColor: NSColor.white]).draw(at: NSPoint(x: 20, y: height - 34))
        }
        NSGraphicsContext.restoreGraphicsState()
        CVPixelBufferUnlockBaseAddress(pixels, [])
        adaptor.append(pixels, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 20))
    }
    input.markAsFinished()
    await writer.finishWriting()
    if writer.status != .completed { throw writer.error ?? CocoaError(.fileWriteUnknown) }
}

@Suite struct DrawnBoxPathTests {
    @Test func aBoxStaysAtEachPlaceUntilTheNext() {
        var box = DrawnBox(rect: CGRect(x: 0.1, y: 0.5, width: 0.2, height: 0.1), start: 0, end: 10)
        #expect(box.rect(at: 3) == box.rect)
        box.path = [.init(time: 0, x: 0.1, y: 0.5), .init(time: 1, x: 0.1, y: 0.4), .init(time: 2, x: 0.1, y: 0.3, lost: true),
                    .init(time: 4, x: 0.1, y: 0.2)]
        #expect(box.rect(at: 0.99).minY == 0.5)
        #expect(box.rect(at: 1).minY == 0.4)
        #expect(box.rect(at: 3.5) == CGRect(x: 0.1, y: 0.3, width: 0.2, height: 0.1))
        #expect(box.rect(at: 9).minY == 0.2)
        #expect(box.lostStretches(clipDuration: 10) == [2...4])
        // Only while it covers.
        box.start = 3
        #expect(box.lostStretches(clipDuration: 10) == [3...4])
        box.start = 0
        box.end = 1.5
        #expect(box.lostStretches(clipDuration: 10).isEmpty)
    }
}

@Suite(.serialized) struct FollowTests {
    private let folder: TemporaryFolder

    init() throws {
        folder = try TemporaryFolder()
    }

    // From frame 10 to 40 the number scrolls 180 pixels up the frame, while the total stays put.
    private func scrolling() async throws -> URL {
        let url = folder.file("scroll.mov")
        try await makeLinesVideo(url, frames: 60) { frame in
            [(total, NSPoint(x: 360, y: 300)), (phone, NSPoint(x: 60, y: 60 + Double(min(max(frame - 10, 0), 30) * 6)))]
        }
        return url
    }

    @Test func aBoxFollowsTextAsItScrolls() async throws {
        let video = try await scrolling()
        // Drawn on frame 20, partway through the scroll.
        let drawn = area(around: phone, at: NSPoint(x: 60, y: 120))
        let path = try await BoxFollower.follow(drawn, at: 1, in: video)
        let box = DrawnBox(rect: drawn, start: 0, end: 3, path: path)
        #expect(box.rect(at: 1) == drawn)
        for frame in 0..<60 {
            let expected = area(around: phone, at: NSPoint(x: 60, y: 60 + Double(min(max(frame - 10, 0), 30) * 6)))
            let found = box.rect(at: Double(frame) / 20)
            #expect(abs(found.minY - expected.minY) * 360 <= 2, "frame \(frame)")
            #expect(abs(found.minX - expected.minX) * 640 <= 2, "frame \(frame)")
        }
        #expect(box.lostStretches(clipDuration: 3).isEmpty)
    }

    @Test func aBoxOverSomethingStillStaysPut() async throws {
        let video = try await scrolling()
        let drawn = area(around: total, at: NSPoint(x: 360, y: 300))
        let path = try await BoxFollower.follow(drawn, at: 2, in: video)
        #expect(path == [DrawnBox.Place(time: 0, x: drawn.minX, y: drawn.minY)])
    }

    @Test func aBoxGoesOffTheEdgeWithWhatItCovers() async throws {
        let video = folder.file("away.mov")
        // From frame 10 the number scrolls up 12 pixels a frame, and is past the top from frame 37.
        try await makeLinesVideo(video, frames: 50) { frame in
            [(total, NSPoint(x: 360, y: 60)), (phone, NSPoint(x: 60, y: 60 + Double(max(frame - 10, 0) * 12)))]
        }
        let drawn = area(around: phone, at: NSPoint(x: 60, y: 60))
        let path = try await BoxFollower.follow(drawn, at: 0.25, in: video)
        let box = DrawnBox(rect: drawn, start: 0, end: 2.5, path: path)
        // Followed partway off the top, then gone with it.
        let partway = area(around: phone, at: NSPoint(x: 60, y: 60 + 23 * 12))
        #expect(partway.minY < 0 && abs(box.rect(at: 33.0 / 20).minY - partway.minY) * 360 <= 2)
        #expect(box.rect(at: 2.45).maxY <= 0)
        #expect(box.lostStretches(clipDuration: 2.5).isEmpty)
    }

    // The number scrolls up under a header and back out, with a number one digit off just below it.
    @Test func aBoxIsntTakenInByALookAlike() async throws {
        let video = folder.file("lookalike.mov")
        let height = NSAttributedString(string: phone, attributes: [.font: font]).size().height
        // The number's top, from the top of the frame.
        func top(_ frame: Int) -> Double {
            switch frame {
            case ..<10: 200
            case ..<30: 200 - Double(frame - 10) * 12
            case ..<45: -40 + Double(frame - 30) * 12
            default: 140
            }
        }
        func point(_ frame: Int, below: Double = 0) -> NSPoint { NSPoint(x: 60, y: 360 - top(frame) - below - height) }
        try await makeLinesVideo(video, frames: 60, header: true) { frame in
            [(phone, point(frame)), ("Call (512) 555-0145", point(frame, below: 60)), ("Call (512) 555-0148", point(frame, below: 120))]
        }
        let drawn = area(around: phone, at: point(5))
        let path = try await BoxFollower.follow(drawn, at: 0.25, in: video)
        let box = DrawnBox(rect: drawn, start: 0, end: 3, path: path)
        let lost = box.lostStretches(clipDuration: 3)
        for frame in 0..<60 {
            let time = Double(frame) / 20
            // What shows of the number below the header must be covered, unless the box says it lost it there.
            let number = area(around: phone, at: point(frame)).insetBy(dx: 3 / 640, dy: 3 / 360)
            let shown = number.intersection(CGRect(x: 0, y: 40.0 / 360, width: 1, height: 320.0 / 360))
            guard !shown.isNull, shown.height > 0, !lost.contains(where: { $0.contains(time) }) else { continue }
            #expect(box.rect(at: time).insetBy(dx: -1 / 640, dy: -1 / 360).contains(shown), "frame \(frame)")
        }
        // Found again when it's back, rather than the look-alike.
        #expect(abs(box.rect(at: 2.9).minY - drawn.minY + 60.0 / 360) * 360 <= 2)
    }

    @Test func aBoxOverNothingCantBeFollowed() async throws {
        let video = try await scrolling()
        await #expect(throws: BoxFollower.Failure.self) {
            try await BoxFollower.follow(CGRect(x: 0.6, y: 0.6, width: 0.3, height: 0.15), at: 0, in: video)
        }
    }

    @MainActor @Test func aFollowedBoxIsBurnedInWhereItMoves() async throws {
        let video = try await scrolling()
        let model = StitchModel()
        model.useGlobalShortcuts = false
        let clip = Clip(url: video, date: Date(), duration: 3, width: 640, height: 360, videoStream: 0, audioStreams: 0, fileSize: 0)
        model.items = [.clip(clip)]
        let id = try #require(model.drawBox(area(around: phone, at: NSPoint(x: 60, y: 120)), in: clip, at: 1))
        await model.follow(id, in: clip)?.value
        let box = try #require(model.boxes(in: clip).first)
        #expect(box.path != nil && model.following.isEmpty && model.followFailures.isEmpty)

        let covered = folder.file("covered.mov")
        try await TextCover.write(video, covering: [], drawn: [box], to: covered)
        func pixels(_ rect: CGRect) -> CGRect {
            CGRect(x: rect.minX * 640, y: rect.minY * 360, width: rect.width * 640, height: rect.height * 360).insetBy(dx: 4, dy: 4)
        }
        let first = pixels(area(around: phone, at: NSPoint(x: 60, y: 60))), last = pixels(area(around: phone, at: NSPoint(x: 60, y: 240)))
        #expect(try brightness(of: covered, frame: 0, in: first) < 20)
        #expect(try brightness(of: covered, frame: 50, in: last) < 20)
        // The number has moved on from where it started, and the box with it.
        #expect(try brightness(of: covered, frame: 50, in: first) > 200)

        model.stopFollowing(id, in: clip)
        #expect(model.boxes(in: clip).first?.path == nil)
    }
}
