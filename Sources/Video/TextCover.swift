@preconcurrency import AVFoundation

// Writes a copy of a clip with hidden text and hand-drawn areas covered by solid boxes, for FFmpeg to use in place of
// the original. Sound is copied as it is.
enum TextCover {
    // A track's box with padding, in pixels from the top left. The padding covers slivers of letters at the edges, and
    // looks are compared over this area.
    static func rect(for box: CGRect, characters: Int, width: Double, height: Double) -> CGRect {
        let rect = CGRect(x: box.minX * width, y: box.minY * height, width: box.width * width, height: box.height * height)
        let across = max(3, rect.width / Double(max(characters, 1)) * 0.4), down = max(3, rect.height * 0.3)
        return rect.insetBy(dx: -across, dy: -down).integral
    }

    // The drawn part of `rect`, the padded box around `box`, both in pixels from the top left. Sideways padding stops
    // halfway across the gap to the next word on the line, a pixel past the text's own ink at least.
    static func fitted(_ rect: CGRect, around box: CGRect, in frame: TextLook.Frame) -> CGRect {
        let x0 = max(Int(rect.minX), 0), x1 = min(Int(rect.maxX), frame.width)
        let y0 = max(Int(box.minY.rounded(.down)), 0), y1 = min(Int(box.maxY.rounded(.up)), frame.height)
        let b0 = max(Int(box.minX.rounded(.down)), x0) - x0, b1 = min(Int(box.maxX.rounded(.up)), x1) - x0
        guard x1 - x0 >= 4, y1 > y0, b1 > b0 else { return rect }
        let count = x1 - x0
        var band: [Double] = []
        band.reserveCapacity(count * (y1 - y0))
        for y in y0..<y1 {
            for x in x0..<x1 { band.append(frame.brightness(x, y)!) }
        }
        // The padding's top and bottom rows show the background, since glyphs can fill most of the text's own rows.
        let top = max(Int(rect.minY), 0), bottom = min(Int(rect.maxY), frame.height) - 1
        guard bottom > top else { return rect }
        let edges = (x0..<x1).flatMap { [frame.brightness($0, top)!, frame.brightness($0, bottom)!] }
        let background = edges.sorted()[edges.count / 2]
        var columns = [Double](repeating: 0, count: count)
        for (index, value) in band.enumerated() {
            columns[index % count] = max(columns[index % count], abs(value - background))
        }
        // Text too faint to tell from the background keeps the full padding.
        let strongest = columns[b0..<b1].max() ?? 0
        guard strongest >= 24 else { return rect }
        let ink = columns.map { $0 >= strongest / 4 }
        guard let first = ink[b0..<b1].firstIndex(of: true), let last = ink[b0..<b1].lastIndex(of: true) else { return rect }
        // Letters within a word sit closer than this, so a narrower gap may still be the text's own.
        let gap = max(2, Int((box.height * 0.15).rounded()))
        var minX = rect.minX, maxX = rect.maxX
        if let right = neighbour(ink, from: last, step: 1, gap: gap) {
            maxX = min(maxX, Double(x0 + max(right.own + 2, (right.own + right.next) / 2 + 1)))
        }
        if let left = neighbour(ink, from: first, step: -1, gap: gap) {
            minX = max(minX, Double(x0 + min(left.own - 1, (left.own + left.next + 1) / 2)))
        }
        return CGRect(x: minX, y: rect.minY, width: maxX - minX, height: rect.height)
    }

    // From an inked column, the last column of that run of ink and the first inked column past a blank gap at least
    // `gap` wide. Nil when the ink runs on to the end, or nothing follows the gap.
    private static func neighbour(_ ink: [Bool], from start: Int, step: Int, gap: Int) -> (own: Int, next: Int)? {
        var own = start
        while ink.indices.contains(own + step), ink[own + step] { own += step }
        var next = own + step
        while ink.indices.contains(next), !ink[next] { next += step }
        guard ink.indices.contains(next), abs(next - own) - 1 >= gap else { return nil }
        return (own, next)
    }

    // Tries the hardware encoder first, and the software one once if the hardware one is too busy to start.
    static func write(_ source: URL, covering tracks: [TextTrack], drawn: [DrawnBox] = [], to output: URL,
                      progress: @escaping @Sendable (Double) -> Void = { _ in }, stop: CancelFlag = CancelFlag(),
                      pause: PauseGate = PauseGate(),
                      newWriter: @escaping @Sendable (URL) throws -> AVAssetWriter = { try AVAssetWriter(outputURL: $0, fileType: .mov) }) async throws {
        let asset = AVURLAsset(url: source)
        guard let video = try await asset.loadTracks(withMediaType: .video).first else { throw CocoaError(.fileReadCorruptFile) }
        let audio = try await asset.loadTracks(withMediaType: .audio)
        let duration = try await asset.load(.duration).seconds
        let size = try await video.load(.naturalSize)
        let transform = try await video.load(.preferredTransform)
        let color = (try await video.load(.formatDescriptions).first).flatMap(colorProperties)
        var audioFormats: [CMFormatDescription?] = []
        for track in audio {
            audioFormats.append(try await track.load(.formatDescriptions).first)
        }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(with: Result {
                    let steadied = tracks.map { $0.steadied() }
                    let attempt = { (software: Bool) in
                        try write(asset: asset, video: video, audio: Array(zip(audio, audioFormats)), size: size, transform: transform,
                                  color: color, duration: duration, tracks: steadied, drawn: drawn, to: output, software: software,
                                  newWriter: newWriter, progress: progress, stop: stop, pause: pause)
                    }
                    do {
                        try attempt(false)
                    } catch where HardwareEncoder.wasBusy(error) {
                        try attempt(true)
                    }
                })
            }
        }
    }

    private static func write(asset: AVURLAsset, video: AVAssetTrack, audio: [(AVAssetTrack, CMFormatDescription?)], size: CGSize,
                              transform: CGAffineTransform, color: [String: String]?, duration: Double, tracks: [TextTrack], drawn: [DrawnBox],
                              to output: URL, software: Bool, newWriter: (URL) throws -> AVAssetWriter,
                              progress: @escaping @Sendable (Double) -> Void, stop: CancelFlag, pause: PauseGate) throws {
        try? FileManager.default.removeItem(at: output)
        let reader = try AVAssetReader(asset: asset)
        let writer = try newWriter(output)
        let width = Int(size.width.rounded()), height = Int(size.height.rounded())

        nonisolated(unsafe) let videoOutput = AVAssetReaderTrackOutput(track: video, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        ])
        reader.add(videoOutput)
        // A high bit rate, since FFmpeg compresses this copy again. H.264 stops at 4096 pixels across, so larger video
        // uses HEVC.
        var settings: [String: Any] = [
            AVVideoCodecKey: max(width, height) > 4096 ? AVVideoCodecType.hevc : AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: max(width * height * 8, 4_000_000)],
        ]
        if let color {
            settings[AVVideoColorPropertiesKey] = color
        }
        if software {
            settings[AVVideoEncoderSpecificationKey] = HardwareEncoder.avoided
        }
        nonisolated(unsafe) let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        videoInput.transform = transform
        videoInput.expectsMediaDataInRealTime = false
        guard writer.canAdd(videoInput) else { throw TextFinderError.failed("its video format can't be redacted.") }
        writer.add(videoInput)
        nonisolated(unsafe) let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: videoInput, sourcePixelBufferAttributes: nil)

        var pairs: [(AVAssetReaderTrackOutput, AVAssetWriterInput)] = []
        for (track, format) in audio {
            let readerOutput = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
            reader.add(readerOutput)
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: format)
            input.expectsMediaDataInRealTime = false
            guard writer.canAdd(input) else { throw TextFinderError.failed("its sound format can't be kept in the redacted copy.") }
            writer.add(input)
            pairs.append((readerOutput, input))
        }

        guard reader.startReading() else { throw reader.error ?? CocoaError(.fileReadUnknown) }
        guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        writer.startSession(atSourceTime: .zero)

        // Every input is fed on this one queue, so the readers and writers it captures aren't shared between threads.
        let group = DispatchGroup()
        let queue = DispatchQueue(label: "Screen Stitch cover")
        nonisolated(unsafe) var reported = 0.0
        // A frame that can't be covered fails the copy, rather than going into it as it is.
        nonisolated(unsafe) var failure: Error?
        nonisolated(unsafe) var looks: [Int: TextLook] = [:]
        nonisolated(unsafe) let ahead = try LookAhead(asset: asset, video: video, tracks: tracks)
        group.enter()
        videoInput.requestMediaDataWhenReady(on: queue) {
            while videoInput.isReadyForMoreMediaData {
                while pause.isPaused, !stop.isSet {
                    Thread.sleep(forTimeInterval: 0.1)
                }
                guard !stop.isSet, let sample = videoOutput.copyNextSampleBuffer() else {
                    videoInput.markAsFinished()
                    group.leave()
                    return
                }
                let time = CMSampleBufferGetPresentationTimeStamp(sample)
                do {
                    guard let buffer = CMSampleBufferGetImageBuffer(sample) else { throw CocoaError(.fileReadCorruptFile) }
                    try ahead.read(through: time.seconds + TextTrack.backfill)
                    try cover(buffer, at: time.seconds, tracks: tracks, drawn: drawn, looks: &looks, firstLooks: ahead.looks)
                    if adaptor.append(buffer, withPresentationTime: time) {
                        let done = duration > 0 ? min(time.seconds / duration, 1) : 0
                        if done - reported >= 0.005 {
                            reported = done
                            progress(done)
                        }
                        continue
                    }
                } catch {
                    failure = error
                }
                videoInput.markAsFinished()
                group.leave()
                return
            }
        }
        for pair in pairs {
            nonisolated(unsafe) let (readerOutput, input) = pair
            group.enter()
            input.requestMediaDataWhenReady(on: queue) {
                while input.isReadyForMoreMediaData {
                    guard !stop.isSet, let sample = readerOutput.copyNextSampleBuffer(), input.append(sample) else {
                        input.markAsFinished()
                        group.leave()
                        return
                    }
                }
            }
        }
        group.wait()

        if stop.isSet || failure != nil {
            reader.cancelReading()
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: output)
            throw failure ?? CancellationError()
        }
        if reader.status == .failed {
            writer.cancelWriting()
            throw reader.error ?? CocoaError(.fileReadUnknown)
        }
        let finished = DispatchSemaphore(value: 0)
        writer.finishWriting { finished.signal() }
        finished.wait()
        if writer.status != .completed {
            throw writer.error ?? CocoaError(.fileWriteUnknown)
        }
    }

    // The clip's colour settings, so the copy matches clips that aren't redacted. Nil when any are missing.
    private static func colorProperties(_ format: CMFormatDescription) -> [String: String]? {
        let keys = [(kCMFormatDescriptionExtension_ColorPrimaries, AVVideoColorPrimariesKey),
                    (kCMFormatDescriptionExtension_TransferFunction, AVVideoTransferFunctionKey),
                    (kCMFormatDescriptionExtension_YCbCrMatrix, AVVideoYCbCrMatrixKey)]
        var properties: [String: String] = [:]
        for (from, to) in keys {
            guard let value = CMFormatDescriptionGetExtension(format, extensionKey: from) as? String else { return nil }
            properties[to] = value
        }
        return properties
    }

    // Outside close readings, a box drawn while its text goes unread stays only where the text looks as it did when read
    // (the last reading, or the first for a box drawn early), so boxes don't linger after text scrolls away or show up
    // before it arrives. A box drawn by hand covers exactly where it was drawn, or where following it found, whatever
    // the picture.
    private static func cover(_ buffer: CVPixelBuffer, at time: Double, tracks: [TextTrack], drawn hand: [DrawnBox],
                              looks: inout [Int: TextLook], firstLooks: [Int: TextLook]) throws {
        let boxes = tracks.indices.compactMap { index in
            tracks[index].box(at: time).map { (index, $0, false) } ?? tracks[index].earlyBox(at: time).map { (index, $0, true) }
        }
        let shown = hand.filter { $0.covers(time) }
        guard !boxes.isEmpty || !shown.isEmpty else { return }
        guard CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess else { throw CocoaError(.fileWriteUnknown) }
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
        guard let base = CVPixelBufferGetBaseAddress(buffer),
              let context = CGContext(data: base, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { throw CocoaError(.fileWriteUnknown) }
        let frame = TextLook.Frame(base: base, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), width: width, height: height)
        // Every box is checked against the picture before any is drawn, since boxes can overlap.
        var drawn: [CGRect] = []
        for (index, box, early) in boxes {
            let track = tracks[index]
            let padded = Self.rect(for: box, characters: track.text.count, width: Double(width), height: Double(height))
            if early {
                guard let look = firstLooks[index], look.matches(frame, padded) else { continue }
            } else if track.isSighted(at: time) {
                looks[index] = TextLook(frame, padded)
            } else if let span = track.span(at: time) {
                // Text that jumped between two readings gets one box over both places.
                drawn.append(Self.rect(for: span, characters: track.text.count, width: Double(width), height: Double(height)))
                continue
            } else if track.isBetweenCloseReadings(at: time) {
                // Drawn whatever the picture, since text fading or highlighted between readings may not look as it did.
            } else if let look = time > track.sightings[0].time ? looks[index] : firstLooks[index], !look.matches(frame, padded) {
                continue
            }
            let pixels = CGRect(x: box.minX * Double(width), y: box.minY * Double(height), width: box.width * Double(width),
                                height: box.height * Double(height))
            drawn.append(Self.fitted(padded, around: pixels, in: frame))
        }
        for box in shown {
            let rect = box.rect(at: time)
            drawn.append(CGRect(x: rect.minX * Double(width), y: rect.minY * Double(height), width: rect.width * Double(width),
                                height: rect.height * Double(height)).integral)
        }
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        for rect in drawn {
            // CoreGraphics counts from the bottom.
            context.fill(CGRect(x: rect.minX, y: Double(height) - rect.maxY, width: rect.width, height: rect.height))
        }
    }
}

// Reads the video a lead ahead of the copy, for how each track's text looks when it's first read, so a box drawn
// early can be checked against it. It reads frames as the decoder gives them and converts only the pixels it keeps.
final class LookAhead {
    private let reader: AVAssetReader
    private let output: AVAssetReaderTrackOutput
    private var firsts: [(time: Double, track: Int, box: CGRect, characters: Int)]
    private var readTo = -Double.infinity
    private(set) var looks: [Int: TextLook] = [:]

    init(asset: AVAsset, video: AVAssetTrack, tracks: [TextTrack]) throws {
        reader = try AVAssetReader(asset: asset)
        output = AVAssetReaderTrackOutput(track: video, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
        ])
        output.alwaysCopiesSampleData = false
        reader.add(output)
        firsts = tracks.indices.map { (tracks[$0].sightings[0].time, $0, tracks[$0].sightings[0].box, tracks[$0].text.count) }
            .sorted { $0.time < $1.time }
        guard firsts.isEmpty || reader.startReading() else { throw reader.error ?? CocoaError(.fileReadUnknown) }
    }

    func read(through time: Double) throws {
        while readTo < time, let first = firsts.first, first.time <= time {
            guard let sample = output.copyNextSampleBuffer() else {
                firsts.removeAll()
                return
            }
            readTo = CMSampleBufferGetPresentationTimeStamp(sample).seconds
            let due = firsts.prefix { $0.time <= readTo + 0.0005 }
            guard !due.isEmpty else { continue }
            firsts.removeFirst(due.count)
            guard let buffer = CMSampleBufferGetImageBuffer(sample),
                  CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { continue }
            defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
            guard CVPixelBufferGetPlaneCount(buffer) == 2, let luma = CVPixelBufferGetBaseAddressOfPlane(buffer, 0),
                  let chroma = CVPixelBufferGetBaseAddressOfPlane(buffer, 1) else { continue }
            let width = CVPixelBufferGetWidthOfPlane(buffer, 0), height = CVPixelBufferGetHeightOfPlane(buffer, 0)
            let lumaRow = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0), chromaRow = CVPixelBufferGetBytesPerRowOfPlane(buffer, 1)
            let matrix = CVBufferCopyAttachment(buffer, kCVImageBufferYCbCrMatrixKey, nil) as? String
            // The video's colour matrix, so each pixel converts to the colour the copy's BGRA frames show, which early
            // boxes are checked against.
            let (kr, kb) = matrix == (kCVImageBufferYCbCrMatrix_ITU_R_601_4 as String) ? (0.299, 0.114) : (0.2126, 0.0722)
            for first in due where abs(first.time - readTo) < 0.0005 {
                let rect = TextCover.rect(for: first.box, characters: first.characters, width: Double(width), height: Double(height))
                looks[first.track] = TextLook(rect) { x, y in
                    guard x >= 0, y >= 0, x < width, y < height else { return nil }
                    let pair = (y / 2) * chromaRow + (x / 2) * 2
                    let l = (Double(luma.load(fromByteOffset: y * lumaRow + x, as: UInt8.self)) - 16) * 255 / 219
                    let cb = (Double(chroma.load(fromByteOffset: pair, as: UInt8.self)) - 128) * 255 / 224
                    let cr = (Double(chroma.load(fromByteOffset: pair + 1, as: UInt8.self)) - 128) * 255 / 224
                    let red = l + 2 * (1 - kr) * cr, blue = l + 2 * (1 - kb) * cb
                    let green = (l - kr * red - kb * blue) / (1 - kr - kb)
                    func clamped(_ value: Double) -> Double { min(max(value, 0), 255) }
                    return 0.114 * clamped(blue) + 0.587 * clamped(green) + 0.299 * clamped(red)
                }
            }
        }
    }

    deinit {
        reader.cancelReading()
    }
}

// The brightness of the pixels under a box when its text was read.
struct TextLook {
    struct Frame {
        let base: UnsafeMutableRawPointer
        let bytesPerRow: Int
        let width: Int
        let height: Int

        // From BGRA. Nil outside the frame.
        func brightness(_ x: Int, _ y: Int) -> Double? {
            guard x >= 0, y >= 0, x < width, y < height else { return nil }
            let pixel = base.advanced(by: y * bytesPerRow + x * 4).assumingMemoryBound(to: UInt8.self)
            return 0.114 * Double(pixel[0]) + 0.587 * Double(pixel[1]) + 0.299 * Double(pixel[2])
        }
    }

    // How alike the two halves must be, as a correlation. The same text measures about 1, a different line about 0.5 at
    // most.
    static let alike = 0.7
    // How far the text can drift from its box, in pixels.
    static let drift = 2

    let x: Int, y: Int, width: Int, height: Int
    let pixels: [Double]

    init(_ frame: Frame, _ rect: CGRect) {
        self.init(rect) { frame.brightness($0, $1) }
    }

    // `brightness` gives a pixel's brightness, or nil outside the frame.
    init(_ rect: CGRect, brightness: (Int, Int) -> Double?) {
        x = Int(rect.minX)
        y = Int(rect.minY)
        width = max(1, Int(rect.width))
        height = max(1, Int(rect.height))
        var pixels: [Double] = []
        pixels.reserveCapacity(width * height)
        for row in 0..<height {
            for column in 0..<width {
                pixels.append(brightness(x + column, y + row) ?? -1)
            }
        }
        self.pixels = pixels
    }

    // Whether either half still looks the same, at the box's place now, give or take `drift`. Half is enough, so text
    // that something partly hides keeps its box.
    func matches(_ frame: Frame, _ rect: CGRect) -> Bool {
        let originX = Int(rect.minX), originY = Int(rect.minY)
        let halves = [0..<width / 2, width / 2..<width]
        for dy in -Self.drift...Self.drift {
            for dx in -Self.drift...Self.drift {
                for columns in halves where !columns.isEmpty {
                    if correlation(frame, columns, originX + dx, originY + dy) >= Self.alike { return true }
                }
            }
        }
        return false
    }

    private func correlation(_ frame: Frame, _ columns: Range<Int>, _ originX: Int, _ originY: Int) -> Double {
        var n = 0.0, sumA = 0.0, sumB = 0.0, sumAA = 0.0, sumBB = 0.0, sumAB = 0.0
        for row in 0..<height {
            for column in columns {
                let a = pixels[row * width + column]
                guard a >= 0, let b = frame.brightness(originX + column, originY + row) else { continue }
                n += 1
                sumA += a
                sumB += b
                sumAA += a * a
                sumBB += b * b
                sumAB += a * b
            }
        }
        let varianceA = sumAA - sumA * sumA / max(n, 1), varianceB = sumBB - sumB * sumB / max(n, 1)
        // A blank stretch has nothing left to hide.
        guard n > 0, varianceA > n, varianceB > n else { return 0 }
        return (sumAB - sumA * sumB / n) / (varianceA * varianceB).squareRoot()
    }
}

// Holds a copy between frames while a recording needs the Mac's video encoder.
final class PauseGate: @unchecked Sendable {
    private let lock = NSLock()
    private var paused = false

    var isPaused: Bool { lock.withLock { paused } }

    func set(_ on: Bool) {
        lock.withLock { paused = on }
    }
}
