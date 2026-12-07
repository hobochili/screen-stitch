import AppKit
@preconcurrency import AVFoundation
import Foundation
import Testing

// Times the text search, for bench.sh. SCREEN_STITCH_BENCH names a JSON list of {"name", "video", "texts"}. A video
// named typing, scrolling or idle that isn't there yet is made. Each search runs twice, so Vision is warm for the one
// that's timed. What it found goes to SCREEN_STITCH_BENCH_OUT, and it's checked against what an earlier build found, in
// SCREEN_STITCH_BENCH_BEFORE.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["SCREEN_STITCH_BENCH"] != nil), .serialized)
struct SearchBenchmark {
    struct Case: Decodable {
        let name: String
        let video: String
        let texts: [String]
    }

    @Test func timeTheSearch() async throws {
        let environment = ProcessInfo.processInfo.environment
        let cases = try JSONDecoder().decode([Case].self, from: Data(contentsOf: URL(fileURLWithPath: environment["SCREEN_STITCH_BENCH"]!)))
        let out = URL(fileURLWithPath: environment["SCREEN_STITCH_BENCH_OUT"] ?? "build/bench/out")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let stats = environment["SCREEN_STITCH_STATS"].map { URL(fileURLWithPath: $0) }
        for item in cases {
            let video = URL(fileURLWithPath: item.video)
            if !FileManager.default.fileExists(atPath: video.path) {
                try FileManager.default.createDirectory(at: video.deletingLastPathComponent(), withIntermediateDirectories: true)
                switch item.name {
                case "typing": try await makeTypingVideo(video)
                case "scrolling": try await makeScrollingVideo(video)
                case "idle": try await makeIdleVideo(video)
                default: throw CocoaError(.fileNoSuchFile)
                }
            }
            _ = try await TextFinder.find(item.texts, in: video)
            if let stats { try? FileManager.default.removeItem(at: stats) }
            let start = Date()
            let found = try await TextFinder.find(item.texts, in: video)
            let seconds = Date().timeIntervalSince(start)
            let workers = (stats.flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? "").split(separator: "\n").map(String.init)
            let result: [String: Any] = ["name": item.name, "seconds": seconds, "started": start.timeIntervalSince1970, "workers": workers]
            try JSONSerialization.data(withJSONObject: result).write(to: out.appendingPathComponent("\(item.name).json"))
            try JSONEncoder().encode(found).write(to: out.appendingPathComponent("\(item.name).tracks.json"))
            print(Self.report(item.name, seconds: seconds, workers: workers))
            if let before = environment["SCREEN_STITCH_BENCH_BEFORE"],
               let data = try? Data(contentsOf: URL(fileURLWithPath: before).appendingPathComponent("\(item.name).tracks.json")) {
                let earlier = try JSONDecoder().decode([String: [TextTrack]].self, from: data)
                print("  " + Self.lost(from: earlier, in: found))
            }
        }
    }

    // How many of the places an earlier build saw text are still covered, at each time it saw it, by a box over at least
    // 60% of its box.
    static func lost(from earlier: [String: [TextTrack]], in found: [String: [TextTrack]]) -> String {
        var total = 0
        var missing: [String] = []
        for (text, tracks) in earlier {
            for sighting in tracks.flatMap(\.sightings) {
                total += 1
                let covered = (found[text] ?? []).contains { track in
                    guard let box = track.box(at: sighting.time) else { return false }
                    let shared = box.intersection(sighting.box)
                    return !shared.isNull && shared.width * shared.height >= 0.6 * sighting.box.width * sighting.box.height
                }
                if !covered { missing.append(String(format: "%@ at %.3f s", text, sighting.time)) }
            }
        }
        return "Against the earlier build: \(missing.count) of \(total) sightings not covered" + (missing.isEmpty ? "" : ": "
            + missing.prefix(10).joined(separator: ", "))
    }

    // Wall time, then for each pass the frames read and each kind of Vision request with its total seconds, and
    // where the workers' time went.
    static func report(_ name: String, seconds: Double, workers: [String]) -> String {
        var lines = [String(format: "%@: %.1f s", name, seconds)]
        let parsed = workers.compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
        for pass in ["sampled", "careful"] {
            let these = parsed.filter { ($0["notes"] as? [String: String])?["pass"] == pass }
            guard !these.isEmpty else { continue }
            var counts: [String: Int] = [:], times: [String: Double] = [:]
            var busy = 0.0
            for worker in these {
                (worker["counts"] as? [String: Int] ?? [:]).forEach { counts[$0, default: 0] += $1 }
                (worker["seconds"] as? [String: Double] ?? [:]).filter { !$0.key.hasPrefix("first") }.forEach { times[$0, default: 0] += $1 }
                busy += (worker["ended"] as? Double ?? 0) - (worker["started"] as? Double ?? 0)
            }
            let requests = counts.keys.filter { $0.hasPrefix("vision ") && !$0.contains("kilopixels") }.sorted().map { key in
                String(format: "%@ %d (%.1f s)", String(key.dropFirst(7)), counts[key]!, times[key] ?? 0)
            }
            lines.append(String(format: "  %@: %d workers, %.1f worker-s, %d frames, %d decoded. Vision: %@", pass, these.count, busy,
                                counts["frames"] ?? 0, counts["decoded"] ?? 0, requests.joined(separator: ", ")))
            let rest = times.filter { !$0.key.hasPrefix("vision") }.sorted { $0.value > $1.value }
            lines.append("    other: " + rest.map { String(format: "%@ %.1f s", $0.key, $0.value) }.joined(separator: ", "))
        }
        return lines.joined(separator: "\n")
    }
}

// Writes a 2560×1600 video with a frame at each of `frames`, in 60ths of a second, as a screen recording has only where
// something moved. `draw` paints the frame at a time in seconds, from the bottom left.
private func writeVideo(_ url: URL, frames: [Int], draw: (Double) -> Void) async throws {
    let width = 2560, height = 1600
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
    for frame in Set(frames).sorted() {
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
        draw(Double(frame) / 60)
        NSGraphicsContext.restoreGraphicsState()
        CVPixelBufferUnlockBaseAddress(pixels, [])
        adaptor.append(pixels, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 60))
    }
    input.markAsFinished()
    await writer.finishWriting()
    if writer.status != .completed { throw writer.error ?? CocoaError(.fileWriteUnknown) }
}

private func pointer(at time: Double) {
    let point = NSPoint(x: 1300 + 500 * sin(time / 3), y: 800 + 300 * cos(time / 2))
    NSColor.black.setFill()
    NSBezierPath(ovalIn: NSRect(x: point.x, y: point.y, width: 18, height: 18)).fill()
}

// A form where an address and card number are typed a key at a time, with a blinking caret and the pointer gliding
// now and then.
func makeTypingVideo(_ url: URL) async throws {
    let fields = [("Name", "Martha Stephens"), ("Street", "3421 Lyndale Ave S"), ("City", "Bloomington MN 55407"),
                  ("Card", "4242 4242 4242 9820"), ("Expires", "05/29"), ("Note", "Leave it by the side door please")]
    let label: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 26), .foregroundColor: NSColor.darkGray]
    let value: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 30), .foregroundColor: NSColor.black]
    let small: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 18), .foregroundColor: NSColor.gray]
    // A key every 0.12 s, and a pause after each field.
    var keys: [Double] = []
    var time = 0.5
    let ends = fields.reduce(into: [0]) { $0.append($0.last! + $1.1.count) }
    while keys.count < ends.last! {
        keys.append(time)
        time += ends.contains(keys.count) ? 1.62 : 0.12
    }
    let end = time + 4
    var frames = keys.map { Int($0 * 60) } + stride(from: 0.0, to: end, by: 0.5).map { Int($0 * 60) }
    for start in stride(from: 1.0, to: end, by: 7.0) { frames += (0..<45).map { Int(start * 60) + $0 } }
    try await writeVideo(url, frames: frames) { t in
        NSColor(white: 0.95, alpha: 1).setFill()
        NSRect(x: 0, y: 0, width: 2560, height: 1600).fill()
        NSColor.white.setFill()
        NSRect(x: 600, y: 200, width: 1360, height: 1200).fill()
        NSAttributedString(string: "Checkout · Shipping and payment", attributes: value).draw(at: NSPoint(x: 640, y: 1330))
        for line in 0..<14 {
            NSAttributedString(string: "Order item \(line + 1) · Wide-leg cotton trouser, size \(28 + line) · $\(40 + line).00",
                               attributes: small).draw(at: NSPoint(x: 80, y: 1500 - line * 30))
        }
        var left = keys.filter { $0 <= t }.count
        for (index, (name, text)) in fields.enumerated() {
            let y = 1220 - index * 170
            NSAttributedString(string: name, attributes: label).draw(at: NSPoint(x: 660, y: y + 70))
            NSColor(white: 0.8, alpha: 1).setStroke()
            NSBezierPath(rect: NSRect(x: 660, y: y, width: 1200, height: 60)).stroke()
            let shown = String(text.prefix(max(0, min(left, text.count))))
            NSAttributedString(string: shown, attributes: value).draw(at: NSPoint(x: 676, y: y + 12))
            if left >= 0, left < text.count || index == fields.count - 1, Int(t / 0.5) % 2 == 0 {
                let caret = (shown as NSString).size(withAttributes: value).width
                NSColor.black.setFill()
                NSRect(x: 678 + caret, y: Double(y) + 10, width: 2, height: 40).fill()
            }
            left -= text.count
        }
        pointer(at: t)
    }
}

// A long page of orders and addresses, scrolled a wheel notch at a time and smoothly by trackpad, with pauses to read.
func makeScrollingVideo(_ url: URL) async throws {
    let text: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 24), .foregroundColor: NSColor.black]
    let small: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 17), .foregroundColor: NSColor.darkGray]
    let names = ["Martha Stephens", "Keegan Field", "Joshua McClusky", "Kelly Ellison", "Mark Brown", "Andrew Carter"]
    let cities = ["Bloomington MN 55407", "Minneapolis MN 55401", "Austin TX 78701", "Denver CO 80202"]
    // Scroll offset in points at each time: notches of 120 points, then a smooth glide, each followed by a pause.
    var moves: [(start: Double, from: Double, to: Double, length: Double)] = []
    var time = 1.0, offset = 0.0
    for step in 0..<12 {
        let distance = step % 3 == 2 ? 900.0 : 120.0 * Double(1 + step % 2)
        let length = step % 3 == 2 ? 1.0 : 0.02
        moves.append((time, offset, offset + distance, length))
        offset += distance
        time += length + 1.4
    }
    let end = time + 1
    func scroll(at t: Double) -> Double {
        guard let move = moves.last(where: { $0.start <= t }) else { return 0 }
        let f = min((t - move.start) / move.length, 1)
        return move.from + (move.to - move.from) * (f < 1 ? 1 - pow(1 - f, 3) : 1)
    }
    var frames = stride(from: 0.0, to: end, by: 0.5).map { Int($0 * 60) }
    for move in moves { frames += (0...Int((move.length + 0.3) * 60)).map { Int(move.start * 60) + $0 } }
    for start in stride(from: 0.5, to: end, by: 4.0) { frames += (0..<40).map { Int(start * 60) + $0 } }
    try await writeVideo(url, frames: frames) { t in
        NSColor.white.setFill()
        NSRect(x: 0, y: 0, width: 2560, height: 1600).fill()
        let top = scroll(at: t)
        for row in 0..<160 {
            let y = 1500 - Double(row) * 90 + top
            guard y > -80, y < 1520 else { continue }
            NSAttributedString(string: "Order #\(70_000 + row * 37) · \(names[row % names.count]) · \(cities[row % cities.count])",
                               attributes: text).draw(at: NSPoint(x: 200, y: y))
            NSAttributedString(string: "Card ending \(row % 5 == 0 ? "9820" : String(1000 + row * 7)) · shipped \(1 + row % 28) Nov · $\(20 + row).00",
                               attributes: small).draw(at: NSPoint(x: 200, y: y - 32))
        }
        // A toolbar that stays put.
        NSColor(white: 0.93, alpha: 1).setFill()
        NSRect(x: 0, y: 1520, width: 2560, height: 80).fill()
        NSAttributedString(string: "Orders · Search · Export", attributes: text).draw(at: NSPoint(x: 40, y: 1545))
        pointer(at: t)
    }
}

// A dashboard left on screen, where only the pointer wanders now and then and a clock ticks.
func makeIdleVideo(_ url: URL) async throws {
    let text: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 22), .foregroundColor: NSColor.black]
    let end = 40.0
    var frames = stride(from: 0.0, to: end, by: 1.0).map { Int($0 * 60) }
    for start in stride(from: 3.0, to: end, by: 9.0) { frames += (0..<90).map { Int(start * 60) + $0 } }
    try await writeVideo(url, frames: frames) { t in
        NSColor(white: 0.97, alpha: 1).setFill()
        NSRect(x: 0, y: 0, width: 2560, height: 1600).fill()
        for row in 0..<30 {
            for column in 0..<3 {
                let line = ["Martha Stephens · 3421 Lyndale Ave S", "Subscriber since 2021 · Plan Pro", "Bloomington MN 55407"][column]
                NSAttributedString(string: row == 12 ? line : "Row \(row + 1) · \(line.count * (row + 3)) events · ok", attributes: text)
                    .draw(at: NSPoint(x: 120 + column * 800, y: 1440 - row * 46))
            }
        }
        NSAttributedString(string: String(format: "9:%02d:%02d AM", 41 + Int(t) / 60, Int(t) % 60), attributes: text)
            .draw(at: NSPoint(x: 2340, y: 1560))
        if Int(t * 60) % 540 < 90 { pointer(at: t) }
    }
}
