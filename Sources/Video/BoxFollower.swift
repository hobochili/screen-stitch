import Accelerate
@preconcurrency import AVFoundation

// Follows what a drawn box covers through its clip, as when a page scrolls, by finding the picture under the box in
// each frame. It goes both ways from the frame the box was drawn on. Where it loses the picture, the box stays where it
// last saw it, or if it was moving, carries on that way for a second, or off the edge it was heading for.
enum BoxFollower {
    enum Failure: LocalizedError {
        case blank

        var errorDescription: String? {
            "There's nothing under the box to follow. Draw it over the thing itself, on a frame where it shows."
        }
    }

    // Frames are shrunk to this many pixels across at most, which keeps text a few pixels tall.
    static let workingSize = 1280.0
    // How alike the picture must be to count as found, over the whole of it near the last place or anywhere in the
    // frame, and in each letter-wide strip, so a line that differs only in its last digits doesn't pass for it.
    static let nearby = 0.6
    static let anywhere = 0.9
    static let strip = 0.8
    // Frames before the drawn one are read in stretches this long, kept in memory and followed backwards.
    private static let stretch = 1.5

    static func follow(_ rect: CGRect, at anchor: Double, in url: URL, progress: @escaping @Sendable (Double) -> Void = { _ in },
                       stop: CancelFlag = CancelFlag()) async throws -> [DrawnBox.Place] {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw CocoaError(.fileReadCorruptFile) }
        let duration = try await asset.load(.duration).seconds
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(with: Result {
                    try follow(rect, at: anchor, asset: asset, track: track, duration: duration, progress: progress, stop: stop)
                })
            }
        }
    }

    private static func follow(_ rect: CGRect, at anchor: Double, asset: AVURLAsset, track: AVAssetTrack, duration: Double,
                               progress: @escaping @Sendable (Double) -> Void, stop: CancelFlag) throws -> [DrawnBox.Place] {
        var reported = 0.0
        func report(_ done: Double) {
            let fraction = duration > 0 ? min(max(done / duration, 0), 1) : 0
            if fraction - reported >= 0.01 {
                reported = fraction
                progress(fraction)
            }
        }

        // The frame on screen at the anchor is the last one that starts by then.
        var ahead: Tracker?
        var shown: (time: Double, frame: Frame)?
        var forward: [DrawnBox.Place] = []
        var size: (width: Int, height: Int)?
        try read(asset, track, from: max(anchor - 1, 0), to: duration, size: &size, stop: stop) { time, frame in
            if let ahead {
                forward.append(ahead.step(frame, at: time))
                report(time - ahead.time)
                return
            }
            if let shown, time > anchor + 0.0005 {
                let tracker = try Tracker(rect, in: shown.frame, at: shown.time)
                forward.append(tracker.place(at: shown.time))
                forward.append(tracker.step(frame, at: time))
                ahead = tracker
            } else {
                shown = (time, frame)
            }
        }
        if ahead == nil, let shown {
            ahead = try Tracker(rect, in: shown.frame, at: shown.time)
            forward.append(ahead!.place(at: shown.time))
        }
        guard let ahead, let shown else { throw CocoaError(.fileReadCorruptFile) }
        let followed = duration - ahead.time

        let behind = try Tracker(rect, in: shown.frame, at: shown.time)
        var backward: [DrawnBox.Place] = []
        var end = shown.time
        while end > 0.0005 {
            let start = max(end - stretch, 0)
            var frames: [(time: Double, frame: Frame)] = []
            try read(asset, track, from: start, to: end, size: &size, stop: stop) { time, frame in
                if time >= start - 0.000001, time < end - 0.000001 {
                    frames.append((time, frame))
                }
            }
            for (time, frame) in frames.reversed() {
                if stop.isSet { throw CancellationError() }
                backward.append(behind.step(frame, at: time))
                report(followed + shown.time - time)
            }
            end = start
        }
        return simplified(backward.reversed() + forward)
    }

    // Only the places where the box moves or is lost or found again, since it stays put between them.
    static func simplified(_ places: [DrawnBox.Place]) -> [DrawnBox.Place] {
        var kept: [DrawnBox.Place] = []
        for place in places {
            if let last = kept.last, last.x == place.x, last.y == place.y, last.lost == place.lost { continue }
            kept.append(place)
        }
        return kept
    }

    // Each frame from `start` to `end` in order, shrunk to the working size the first one sets.
    private static func read(_ asset: AVURLAsset, _ track: AVAssetTrack, from start: Double, to end: Double,
                             size: inout (width: Int, height: Int)?, stop: CancelFlag,
                             each: (Double, Frame) throws -> Void) throws {
        let reader = try AVAssetReader(asset: asset)
        // A little wider than asked, since times are rounded to the timescale.
        reader.timeRange = CMTimeRange(start: CMTime(seconds: max(start - 0.01, 0), preferredTimescale: 600),
                                       end: CMTime(seconds: end + 0.01, preferredTimescale: 600))
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
        ])
        output.alwaysCopiesSampleData = false
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? CocoaError(.fileReadUnknown) }
        defer { reader.cancelReading() }
        while let sample = output.copyNextSampleBuffer() {
            if stop.isSet { throw CancellationError() }
            try autoreleasepool {
                guard let buffer = CMSampleBufferGetImageBuffer(sample) else { return }
                let time = CMSampleBufferGetPresentationTimeStamp(sample).seconds
                if size == nil {
                    let width = Double(CVPixelBufferGetWidth(buffer)), height = Double(CVPixelBufferGetHeight(buffer))
                    let scale = min(1, workingSize / max(width, height))
                    size = (max(Int((width * scale).rounded()), 1), max(Int((height * scale).rounded()), 1))
                }
                try each(time, Frame(Gray(luma: buffer, width: size!.width, height: size!.height)))
            }
        }
        if stop.isSet { throw CancellationError() }
        if reader.status == .failed { throw reader.error ?? CocoaError(.fileReadUnknown) }
    }
}

extension BoxFollower {
    // Follows the picture under a box from frame to frame, in whichever order it's given them. Positions are the top
    // left of that picture, in pixels of the working size.
    final class Tracker {
        // Around the box, so a box over a field that's still empty has its edges to go by.
        private static func margin(_ height: Double) -> Double { min(max(height / 2, 4), 16) }
        // How much of the picture must be in the frame to be found, so it's followed partway off an edge.
        private static let visible = 0.3
        // Pixels a second, below which a picture that's lost is taken to have changed where it was rather than moved
        // on.
        private static let moving = 60.0
        // How far from where it was a lost picture is looked for, as a fraction of the frame.
        private static let wider = 0.35

        let time: Double
        private let rect: CGRect
        private let width: Int, height: Int
        private let origin: (x: Int, y: Int)
        private var patches: [Patch]
        private var position: (x: Int, y: Int)
        // In pixels a second, once it's been measured between two frames, and when the picture was last found after the
        // frame changed.
        private var velocity: (x: Double, y: Double) = (0, 0)
        private var knowsVelocity = false
        private var moved: Double
        private var found = true
        // Lost while moving, so it carries on that way from where and when it was last found, as a page scrolling under
        // a header does. Only heading off an edge is it sure to be right.
        private var leaving: (time: Double, x: Int, y: Int)?
        private var offEdge = false
        private var previous: Frame?
        // For each strip, how often it was checked where the picture was found nearby, and how often it didn't match.
        // One that keeps missing, as under the pointer when the box was drawn, stops counting.
        private var stripChecks: [Int] = []
        private var stripMisses: [Int] = []
        // Where the picture was last found nearby, and in which frame, to tell a strip that's settled from one the
        // pointer is passing over.
        private var lastSeen: (image: Gray, x: Int, y: Int)?

        init(_ rect: CGRect, in frame: Frame, at time: Double) throws {
            self.rect = rect
            self.time = time
            moved = time
            let image = frame.level(0)
            width = image.width
            height = image.height
            let box = CGRect(x: rect.minX * Double(width), y: rect.minY * Double(height), width: rect.width * Double(width),
                             height: rect.height * Double(height))
            let area = box.insetBy(dx: -Self.margin(box.height), dy: -Self.margin(box.height)).integral
                .intersection(CGRect(x: 0, y: 0, width: width, height: height))
            guard !area.isNull, area.width >= 4, area.height >= 4 else { throw BoxFollower.Failure.blank }
            origin = (Int(area.minX), Int(area.minY))
            position = origin
            var patches: [Patch] = []
            for level in 0...3 {
                let scale = Double(1 << level)
                let patch = Patch(frame.level(level), x: Int((area.minX / scale).rounded()), y: Int((area.minY / scale).rounded()),
                                  width: Int((area.width / scale).rounded()), height: Int((area.height / scale).rounded()))
                guard let patch, patch.width >= 6 || level == 0, patch.height >= 4 || level == 0 else { break }
                patches.append(patch)
            }
            guard let whole = patches.first, whole.isTextured else { throw BoxFollower.Failure.blank }
            self.patches = patches
            previous = frame
        }

        func place(at time: Double) -> DrawnBox.Place {
            let x = rect.minX + Double(position.x - origin.x) / Double(width)
            let y = rect.minY + Double(position.y - origin.y) / Double(height)
            // Heading off an edge it goes with what it covers, so that doesn't count as lost.
            return DrawnBox.Place(time: time, x: x, y: y, lost: !found && !offEdge)
        }

        func step(_ frame: Frame, at time: Double) -> DrawnBox.Place {
            defer { previous = frame }
            let changed = previous.map { !$0.level(2).matches(frame.level(2)) } ?? true
            if leaving != nil {
                carry(to: time)
                if changed, let match = searchWider(frame) {
                    found(match, at: time, jumped: true)
                }
                return place(at: time)
            }
            // A frame that looks as the one before did leaves the box where it was. While the picture is lost, any
            // change in the frame may bring it back.
            if let previous {
                let patch = patches[0]
                let same = found ? previous.level(0).matches(frame.level(0), x: position.x, y: position.y, width: patch.width, height: patch.height)
                    : !changed
                if same { return place(at: time) }
            }
            if found {
                // A picture that hasn't moved for a while has stopped.
                let since = time - moved
                if abs(since) > 0.25 {
                    velocity = (0, 0)
                    knowsVelocity = false
                }
                let shift = (x: Int((velocity.x * since).rounded()), y: Int((velocity.y * since).rounded()))
                let guess = (x: position.x + shift.x, y: position.y + shift.y)
                // As far as a scroll can speed up or slow down between frames, or start from still.
                let reach = knowsVelocity ? (x: 16 + abs(shift.x) / 2, y: 24 + abs(shift.y) / 2) : (x: 24, y: 48)
                if let match = search(frame, near: guess, xs: guess.x - reach.x...guess.x + reach.x, ys: guess.y - reach.y...guess.y + reach.y) {
                    found(match, at: time, jumped: false)
                    return place(at: time)
                }
            }
            if let match = searchWider(frame) {
                found(match, at: time, jumped: true)
                return place(at: time)
            }
            if found {
                found = false
                if (velocity.x * velocity.x + velocity.y * velocity.y).squareRoot() >= Self.moving {
                    // Which way it was going, in the order frames come.
                    let heading: (x: Double, y: Double) = time >= self.time ? velocity : (-velocity.x, -velocity.y)
                    let patch = patches[0]
                    offEdge = (heading.y < 0 && position.y < patch.height / 2) || (heading.y > 0 && position.y + patch.height > height - patch.height / 2)
                        || (heading.x < 0 && position.x < patch.width / 2) || (heading.x > 0 && position.x + patch.width > width - patch.width / 2)
                    leaving = (moved, position.x, position.y)
                    carry(to: time)
                }
            }
            return place(at: time)
        }

        // Where it would be by `time` going on as it was, for a second at most unless it's going off an edge. It stops
        // just past whichever edge it goes off, so it doesn't run on for the rest of the clip.
        private func carry(to time: Double) {
            guard let leaving else { return }
            let elapsed = offEdge ? time - leaving.time : min(max(time - leaving.time, -1), 1)
            let patch = patches[0]
            position = (min(max(leaving.x + Int((velocity.x * elapsed).rounded()), -patch.width), width),
                        min(max(leaving.y + Int((velocity.y * elapsed).rounded()), -patch.height), height))
        }

        private func found(_ match: (x: Int, y: Int, score: Double), at time: Double, jumped: Bool) {
            let since = time - moved
            velocity = jumped || since == 0 ? (0, 0) : (Double(match.x - position.x) / since, Double(match.y - position.y) / since)
            knowsVelocity = !jumped && since != 0
            position = (match.x, match.y)
            moved = time
            found = true
            leaving = nil
            offEdge = false
        }

        // The best place in `xs` × `ys`, positions at full working size, searched at the coarsest level that keeps the
        // work small, then refined at each finer one.
        private func search(_ frame: Frame, near guess: (x: Int, y: Int), xs: ClosedRange<Int>,
                            ys: ClosedRange<Int>) -> (x: Int, y: Int, score: Double)? {
            var level = 0
            while level < patches.count - 1 {
                let scale = 1 << level
                let places = (xs.count / scale + 1) * (ys.count / scale + 1)
                if places * patches[level].width * patches[level].height <= 4_000_000 { break }
                level += 1
            }
            let scale = 1 << level
            let image = frame.level(0)
            // Nearby, the pointer may hide a quarter of the strips. The fewest differing strips wins, then the nearest
            // to the guess, so a look-alike doesn't beat the picture partly hidden.
            let candidates = refine(frame, level: level, xs: Self.divided(xs, by: scale), ys: Self.divided(ys, by: scale), picks: 3)
                .compactMap { place -> (place: (x: Int, y: Int, score: Double), strips: [Double?], differing: Int, distance: Int)? in
                    guard place.score >= BoxFollower.nearby else { return nil }
                    let strips = patches[0].stripLikenesses(in: image, x: place.x, y: place.y)
                    let counted = counted(strips)
                    let differing = counted.filter { $0 < BoxFollower.strip }.count
                    guard !counted.isEmpty, differing <= counted.count / 4 else { return nil }
                    return (place, strips, differing, abs(place.x - guess.x) + abs(place.y - guess.y))
                }
            guard let best = candidates.min(by: { ($0.differing, $0.distance) < ($1.differing, $1.distance) }) else { return nil }
            let place = best.place, strips = best.strips
            if stripChecks.isEmpty {
                stripChecks = Array(repeating: 0, count: strips.count)
                stripMisses = stripChecks
            }
            for (index, strip) in strips.enumerated() {
                guard let strip else { continue }
                stripChecks[index] += 1
                if strip < BoxFollower.strip { stripMisses[index] += 1 }
            }
            // A strip that never matched, as under the pointer when the box was drawn, is taken afresh once the rest
            // all match and it holds still. One that matched, then stopped, is more likely a look-alike.
            if best.differing == 0, let lastSeen {
                for index in strips.indices where !isTrusted(index) && stripChecks[index] - stripMisses[index] <= 3
                    && patches[0].strip(index, in: image, x: place.x, y: place.y, matches: lastSeen.image, x: lastSeen.x, y: lastSeen.y) {
                    patches[0] = patches[0].replacing(strip: index, from: image, x: place.x, y: place.y)
                    stripChecks[index] = 0
                    stripMisses[index] = 0
                }
            }
            lastSeen = (image, place.x, place.y)
            return place
        }

        // The likenesses of the strips still counted, when enough are left to tell the picture from a look-alike.
        private func counted(_ strips: [Double?]) -> [Double] {
            let known = strips.compactMap { $0 }
            let trusted = strips.indices.compactMap { index in isTrusted(index) ? strips[index] : nil }
            return trusted.count * 2 >= known.count ? trusted : []
        }

        private func isTrusted(_ strip: Int) -> Bool {
            stripChecks.isEmpty || stripChecks[strip] < 4 || stripMisses[strip] * 2 < stripChecks[strip]
        }

        // Anywhere in the frame, it must match in every strip, be the only place that does, and be within a third of
        // the frame of where it was, so a look-alike isn't taken for it.
        private func searchWider(_ frame: Frame) -> (x: Int, y: Int, score: Double)? {
            let level = patches.count - 1
            let patch = patches[level], image = frame.level(level)
            let hangX = Int(Double(patch.width) * (1 - Self.visible)), hangY = Int(Double(patch.height) * (1 - Self.visible))
            let places = refine(frame, level: level, xs: -hangX...(image.width - patch.width + hangX),
                                ys: -hangY...(image.height - patch.height + hangY), picks: 8)
            var passing: [(x: Int, y: Int, score: Double)] = []
            for place in places where place.score >= BoxFollower.anywhere
                && !passing.contains(where: { abs($0.x - place.x) <= 3 && abs($0.y - place.y) <= 3 }) {
                let strips = counted(patches[0].stripLikenesses(in: frame.level(0), x: place.x, y: place.y))
                if let least = strips.min(), least >= BoxFollower.strip {
                    passing.append(place)
                }
            }
            guard passing.count == 1, let place = passing.first,
                  abs(place.x - position.x) <= Int(Double(width) * Self.wider), abs(place.y - position.y) <= Int(Double(height) * Self.wider)
            else { return nil }
            return place
        }

        private static func divided(_ range: ClosedRange<Int>, by scale: Int) -> ClosedRange<Int> {
            let lower = Int((Double(range.lowerBound) / Double(scale)).rounded(.down))
            let upper = Int((Double(range.upperBound) / Double(scale)).rounded(.up))
            return lower...upper
        }

        // The best few places at `level`, each followed down to full size, most alike first.
        private func refine(_ frame: Frame, level: Int, xs: ClosedRange<Int>, ys: ClosedRange<Int>, picks: Int) -> [(x: Int, y: Int, score: Double)] {
            let grid = Likeness(patches[level], in: frame.level(level), xs: xs, ys: ys, visible: Self.visible)
            var places: [(x: Int, y: Int, score: Double)] = []
            for pick in grid.best(picks) {
                var spot = pick
                for finer in stride(from: level - 1, through: 0, by: -1) {
                    let near = Likeness(patches[finer], in: frame.level(finer), xs: spot.x * 2 - 2...spot.x * 2 + 2,
                                        ys: spot.y * 2 - 2...spot.y * 2 + 2, visible: Self.visible)
                    guard let top = near.best(1).first else { break }
                    spot = top
                }
                places.append(spot)
            }
            return places.sorted { $0.score > $1.score }
        }
    }

    // A frame in shades of grey, row by row from the top left.
    struct Gray {
        let width: Int
        let height: Int
        let pixels: [UInt8]

        init(width: Int, height: Int, pixels: [UInt8]) {
            self.width = width
            self.height = height
            self.pixels = pixels
        }

        // The brightness plane of a decoded frame, scaled to `width` × `height`.
        init(luma buffer: CVPixelBuffer, width: Int, height: Int) throws {
            guard CVPixelBufferGetPlaneCount(buffer) >= 2, CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else {
                throw CocoaError(.fileReadCorruptFile)
            }
            defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
            guard let base = CVPixelBufferGetBaseAddressOfPlane(buffer, 0) else { throw CocoaError(.fileReadCorruptFile) }
            var source = vImage_Buffer(data: base, height: vImagePixelCount(CVPixelBufferGetHeightOfPlane(buffer, 0)),
                                       width: vImagePixelCount(CVPixelBufferGetWidthOfPlane(buffer, 0)),
                                       rowBytes: CVPixelBufferGetBytesPerRowOfPlane(buffer, 0))
            self.init(scaling: &source, width: width, height: height)
        }

        private init(scaling source: inout vImage_Buffer, width: Int, height: Int) {
            var pixels = [UInt8](repeating: 0, count: width * height)
            pixels.withUnsafeMutableBytes { bytes in
                var target = vImage_Buffer(data: bytes.baseAddress, height: vImagePixelCount(height), width: vImagePixelCount(width),
                                           rowBytes: width)
                if source.width == target.width, source.height == target.height {
                    vImageCopyBuffer(&source, &target, 1, vImage_Flags(kvImageNoFlags))
                } else {
                    vImageScale_Planar8(&source, &target, nil, vImage_Flags(kvImageNoFlags))
                }
            }
            self.init(width: width, height: height, pixels: pixels)
        }

        func halved() -> Gray {
            pixels.withUnsafeBytes { bytes in
                var source = vImage_Buffer(data: UnsafeMutableRawPointer(mutating: bytes.baseAddress), height: vImagePixelCount(height),
                                           width: vImagePixelCount(width), rowBytes: width)
                return Gray(scaling: &source, width: max(width / 2, 1), height: max(height / 2, 1))
            }
        }

        // Whether the two look the same, as two frames of a still picture do, over the area given or the whole frame. A
        // few pixels may differ, since video is compressed, but not enough to make a letter.
        func matches(_ other: Gray, x: Int = 0, y: Int = 0, width: Int? = nil, height: Int? = nil) -> Bool {
            let x0 = max(x, 0), y0 = max(y, 0)
            let x1 = min(x + (width ?? self.width), self.width), y1 = min(y + (height ?? self.height), self.height)
            guard other.width == self.width, other.height == self.height else { return false }
            guard x1 > x0, y1 > y0 else { return true }
            let allowed = (x1 - x0) * (y1 - y0) / 1000
            var differing = 0
            return pixels.withUnsafeBufferPointer { a in
                other.pixels.withUnsafeBufferPointer { b in
                    for row in y0..<y1 {
                        let start = row * self.width
                        for column in x0..<x1 where abs(Int(a[start + column]) - Int(b[start + column])) > 16 {
                            differing += 1
                            if differing > allowed { return false }
                        }
                    }
                    return true
                }
            }
        }
    }

    // A frame and the smaller copies of it the search uses, each half the size of the one before, made when first
    // needed.
    final class Frame {
        private var levels: [Gray]

        init(_ image: Gray) {
            levels = [image]
        }

        func level(_ index: Int) -> Gray {
            while levels.count <= index {
                levels.append(levels[levels.count - 1].halved())
            }
            return levels[index]
        }
    }

    // The picture to look for, at one size, with running totals for the sums over any part of it.
    struct Patch {
        let width: Int
        let height: Int
        let values: [Float]
        private let sums: [Double]
        private let squares: [Double]

        // The part of `image` at `x`, `y`, cut to the image. Nil if none of it is in the image.
        init?(_ image: Gray, x: Int, y: Int, width: Int, height: Int) {
            let x0 = max(x, 0), y0 = max(y, 0), x1 = min(x + width, image.width), y1 = min(y + height, image.height)
            guard x1 > x0, y1 > y0 else { return nil }
            self.width = x1 - x0
            self.height = y1 - y0
            var values: [Float] = []
            values.reserveCapacity(self.width * self.height)
            for row in y0..<y1 {
                for column in x0..<x1 {
                    values.append(Float(image.pixels[row * image.width + column]))
                }
            }
            self.values = values
            (sums, squares) = Self.totals(values, width: self.width, height: self.height)
        }

        // How alike each of the patch's upright strips, about a letter wide, is to the image under it at `x`, `y`, left
        // to right. Nil for a strip with nothing in it in either, since a digit not typed yet hides nothing.
        func stripLikenesses(in image: Gray, x: Int, y: Int) -> [Double?] {
            stride(from: 0, to: width, by: stripWidth).map { start in
                stripLikeness(start..<min(start + stripWidth, width), in: image, x: x, y: y)
            }
        }

        // Whether strip `index` shows the same in two frames, with the patch's top left at each place given.
        func strip(_ index: Int, in image: Gray, x: Int, y: Int, matches other: Gray, x otherX: Int, y otherY: Int) -> Bool {
            let columns = index * stripWidth..<min((index + 1) * stripWidth, width)
            let score = Self.likeness(columns, rows: height, { column, row in
                let imageX = otherX + column, imageY = otherY + row
                guard imageX >= 0, imageX < other.width, imageY >= 0, imageY < other.height else { return nil }
                return Double(other.pixels[imageY * other.width + imageX])
            }, in: image, x: x, y: y)
            return (score ?? 0) >= 0.9
        }

        private func stripLikeness(_ columns: Range<Int>, in image: Gray, x: Int, y: Int) -> Double? {
            Self.likeness(columns, rows: height, { column, row in Double(values[row * width + column]) }, in: image, x: x, y: y)
        }

        // The correlation of `columns` of a picture given pixel by pixel with the image under it at `x`, `y`. Nil when
        // either has nothing in it.
        private static func likeness(_ columns: Range<Int>, rows: Int, _ value: (Int, Int) -> Double?, in image: Gray, x: Int,
                                     y: Int) -> Double? {
            var n = 0.0, sumA = 0.0, sumB = 0.0, sumAA = 0.0, sumBB = 0.0, sumAB = 0.0
            for row in 0..<rows {
                let imageY = y + row
                guard imageY >= 0, imageY < image.height else { continue }
                for column in columns {
                    let imageX = x + column
                    guard imageX >= 0, imageX < image.width, let a = value(column, row) else { continue }
                    let b = Double(image.pixels[imageY * image.width + imageX])
                    n += 1
                    sumA += a
                    sumB += b
                    sumAA += a * a
                    sumBB += b * b
                    sumAB += a * b
                }
            }
            guard n > 0 else { return nil }
            let varianceA = sumAA - sumA * sumA / n, varianceB = sumBB - sumB * sumB / n
            guard varianceA > 64 * n, varianceB > 64 * n else { return nil }
            return (sumAB - sumA * sumB / n) / (varianceA * varianceB).squareRoot()
        }

        var stripWidth: Int { max(6, height / 3) }

        // A copy with strip `index` taken from `image`, where the patch's top left is at `x`, `y`.
        func replacing(strip index: Int, from image: Gray, x: Int, y: Int) -> Patch {
            var values = values
            for row in 0..<height where y + row >= 0 && y + row < image.height {
                for column in index * stripWidth..<min((index + 1) * stripWidth, width) where x + column >= 0 && x + column < image.width {
                    values[row * width + column] = Float(image.pixels[(y + row) * image.width + x + column])
                }
            }
            return Patch(width: width, height: height, values: values)
        }

        private init(width: Int, height: Int, values: [Float]) {
            self.width = width
            self.height = height
            self.values = values
            (sums, squares) = Self.totals(values, width: width, height: height)
        }

        // Enough contrast to be found again, rather than a plain stretch of background.
        var isTextured: Bool {
            let count = Double(width * height)
            let (sum, square) = total(0, 0, width, height)
            return square / count - (sum / count) * (sum / count) > 16
        }

        func total(_ x0: Int, _ y0: Int, _ x1: Int, _ y1: Int) -> (sum: Double, squares: Double) {
            Self.total(sums, squares, stride: width + 1, x0, y0, x1, y1)
        }

        static func totals(_ values: [Float], width: Int, height: Int) -> (sums: [Double], squares: [Double]) {
            let stride = width + 1
            var sums = [Double](repeating: 0, count: stride * (height + 1))
            var squares = sums
            for y in 0..<height {
                var row = 0.0, rowSquares = 0.0
                for x in 0..<width {
                    let value = Double(values[y * width + x])
                    row += value
                    rowSquares += value * value
                    sums[(y + 1) * stride + x + 1] = sums[y * stride + x + 1] + row
                    squares[(y + 1) * stride + x + 1] = squares[y * stride + x + 1] + rowSquares
                }
            }
            return (sums, squares)
        }

        static func total(_ sums: [Double], _ squares: [Double], stride: Int, _ x0: Int, _ y0: Int, _ x1: Int, _ y1: Int) -> (sum: Double, squares: Double) {
            let a = y0 * stride + x0, b = y0 * stride + x1, c = y1 * stride + x0, d = y1 * stride + x1
            return (sums[d] - sums[b] - sums[c] + sums[a], squares[d] - squares[b] - squares[c] + squares[a])
        }
    }

    // How alike a patch is to an image with its top left at each place in a range, as a correlation from -1 to 1. Only
    // the part of the patch over the image counts, so a picture partway off an edge can still be found.
    struct Likeness {
        let xs: ClosedRange<Int>
        let ys: ClosedRange<Int>
        let scores: [Double]

        init(_ patch: Patch, in image: Gray, xs: ClosedRange<Int>, ys: ClosedRange<Int>, visible: Double) {
            self.xs = xs
            self.ys = ys
            let columns = xs.count, rows = ys.count
            // The image under every place, with zeros past its edges, which add nothing to the sums.
            let regionWidth = columns + patch.width - 1, regionHeight = rows + patch.height - 1
            var region = [Float](repeating: 0, count: regionWidth * regionHeight)
            let x0 = max(xs.lowerBound, 0), x1 = min(xs.lowerBound + regionWidth, image.width)
            if x1 > x0 {
                image.pixels.withUnsafeBufferPointer { pixels in
                    region.withUnsafeMutableBufferPointer { region in
                        for row in 0..<regionHeight {
                            let y = ys.lowerBound + row
                            guard y >= 0, y < image.height else { continue }
                            vDSP_vfltu8(pixels.baseAddress! + y * image.width + x0, 1,
                                        region.baseAddress! + row * regionWidth + (x0 - xs.lowerBound), 1, vDSP_Length(x1 - x0))
                        }
                    }
                }
            }
            let (sums, squares) = Patch.totals(region, width: regionWidth, height: regionHeight)

            var cross = [Float](repeating: 0, count: columns * rows)
            var line = [Float](repeating: 0, count: columns)
            region.withUnsafeBufferPointer { region in
                patch.values.withUnsafeBufferPointer { values in
                    cross.withUnsafeMutableBufferPointer { cross in
                        for row in 0..<rows {
                            let out = cross.baseAddress! + row * columns
                            for patchRow in 0..<patch.height {
                                vDSP_conv(region.baseAddress! + (row + patchRow) * regionWidth, 1, values.baseAddress! + patchRow * patch.width, 1,
                                          &line, 1, vDSP_Length(columns), vDSP_Length(patch.width))
                                vDSP_vadd(out, 1, line, 1, out, 1, vDSP_Length(columns))
                            }
                        }
                    }
                }
            }

            let needed = visible * Double(patch.width * patch.height)
            var scores = [Double](repeating: -2, count: columns * rows)
            for row in 0..<rows {
                let y = ys.lowerBound + row
                let top = max(0, -y), bottom = min(patch.height, image.height - y)
                guard bottom > top else { continue }
                for column in 0..<columns {
                    let x = xs.lowerBound + column
                    let left = max(0, -x), right = min(patch.width, image.width - x)
                    guard right > left else { continue }
                    let count = Double((right - left) * (bottom - top))
                    guard count >= needed else { continue }
                    let (patchSum, patchSquares) = patch.total(left, top, right, bottom)
                    let (imageSum, imageSquares) = Patch.total(sums, squares, stride: regionWidth + 1, column, row, column + patch.width,
                                                               row + patch.height)
                    let patchVariance = patchSquares - patchSum * patchSum / count
                    let imageVariance = imageSquares - imageSum * imageSum / count
                    // A plain stretch looks like nothing in particular.
                    guard patchVariance > 4 * count, imageVariance > 4 * count else {
                        scores[row * columns + column] = 0
                        continue
                    }
                    let covariance = Double(cross[row * columns + column]) - patchSum * imageSum / count
                    scores[row * columns + column] = covariance / (patchVariance * imageVariance).squareRoot()
                }
            }
            self.scores = scores
        }

        // The `count` highest places, each at least 3 places from the others.
        func best(_ count: Int) -> [(x: Int, y: Int, score: Double)] {
            let columns = xs.count
            var picked: [(x: Int, y: Int, score: Double)] = []
            while picked.count < count {
                var top = -1
                for index in scores.indices where scores[index] > -2 && (top < 0 || scores[index] > scores[top]) {
                    let x = xs.lowerBound + index % columns, y = ys.lowerBound + index / columns
                    if !picked.contains(where: { abs($0.x - x) < 3 && abs($0.y - y) < 3 }) {
                        top = index
                    }
                }
                guard top >= 0 else { break }
                picked.append((xs.lowerBound + top % columns, ys.lowerBound + top / columns, scores[top]))
            }
            return picked
        }
    }
}
