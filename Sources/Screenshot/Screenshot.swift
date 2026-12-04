import AppKit
import UniformTypeIdentifiers
import Vision

// A still taken with the screenshot shortcut or opened from an image file, and the boxes covering parts of it, in the
// image's pixels from its top left. Copy and Save burn the boxes in, so what leaves the editor never shows what's under
// them.
@MainActor
@Observable
final class Screenshot {
    struct Box: Identifiable, Equatable {
        let id = UUID()
        var rect: CGRect
        // The text it was found for, or nil when drawn by hand.
        var text: String?
        // The words clicked to make it, left to right, so a click on the next word along joins it.
        var words: [Word] = []
    }

    // A word read in the image: its ink, and the padded box that covers it, as a video's boxes are padded.
    struct Word: Equatable, Sendable {
        var text: String
        var rect: CGRect
        var cover: CGRect
    }

    let image: CGImage
    // Pixels per point: 2 on a Retina display.
    let scale: CGFloat
    let date: Date
    // The image file it was opened from. It's never written to: saving makes a redacted copy.
    let original: URL?
    private(set) var boxes: [Box] = []
    // Copy and Save refuse while a search runs, so text being looked for is never let out uncovered.
    private(set) var searches = 0
    // What the last search found, or why it couldn't look.
    private(set) var note: String?
    private(set) var noteWarns = false
    private(set) var savedFile: URL?
    private var savedBoxes: [Box]?
    // Every word in the image, once read, for clicking.
    private(set) var words: [Word] = []

    var isSearching: Bool { searches > 0 }
    var isSaved: Bool { savedFile != nil && savedBoxes == boxes }
    var size: CGSize { CGSize(width: image.width, height: image.height) }

    init(image: CGImage, scale: CGFloat, date: Date = Date(), original: URL? = nil) {
        self.image = image
        self.scale = scale
        self.date = date
        self.original = original
    }

    // An image file upright, as it's meant to be seen, and its pixels per point from its DPI. Nil if it isn't an image.
    nonisolated static func load(_ url: URL) -> (image: CGImage, scale: CGFloat)? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetCount(source) > 0,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int
        else { return nil }
        let image: CGImage?
        if (properties[kCGImagePropertyOrientation] as? UInt32 ?? 1) == 1 {
            image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        } else {
            // A photo's camera often stores it sideways. Only a full-size thumbnail comes turned upright.
            image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: max(width, height),
            ] as CFDictionary)
        }
        guard let image else { return nil }
        let dpi = properties[kCGImagePropertyDPIWidth] as? Double ?? 72
        return (image, dpi > 0 ? dpi / 72 : 1)
    }

    // Finds the texts and covers every place they appear. `fromList` says they're the Redact Text list's, for the note.
    @discardableResult
    func cover(_ texts: [String], fromList: Bool) -> Task<Void, Never> {
        guard !texts.isEmpty else { return Task {} }
        searches += 1
        let image = image
        return Task {
            let result: Result<[(text: String, rect: CGRect)], Error>
            do {
                result = .success(try await Screenshot.reading { try Screenshot.find(texts, in: image) })
            } catch {
                result = .failure(error)
            }
            searches -= 1
            switch result {
            case let .success(found):
                for place in found where !boxes.contains(where: { $0.text == place.text && $0.rect == place.rect }) {
                    boxes.append(Box(rect: place.rect, text: place.text))
                }
                (note, noteWarns) = Self.note(for: texts, found: found.map(\.text), fromList: fromList)
            case let .failure(error):
                note = "Couldn't look for text: \(error.localizedDescription) Drag over it to cover it."
                noteWarns = true
            }
        }
    }

    @discardableResult
    func readWords() -> Task<Void, Never> {
        let image = image
        return Task {
            words = (try? await Screenshot.reading { try Screenshot.words(in: image) }) ?? []
        }
    }

    // The word under a point in the image's pixels.
    func word(at point: CGPoint) -> Word? {
        words.first { $0.cover.contains(point) }
    }

    // What clicking the word covers: the word, joined with a clicked phrase that ends or starts right beside it.
    func phrase(with word: Word) -> (words: [Word], rect: CGRect, joins: [Box]) {
        let left = boxes.first { $0.words.last.map { Self.follows(word, $0, among: words) } ?? false }
        let right = boxes.first { $0.id != left?.id && ($0.words.first.map { Self.follows($0, word, among: words) } ?? false) }
        let phrase = (left?.words ?? []) + [word] + (right?.words ?? [])
        return (phrase, phrase.map(\.cover).reduce(CGRect.null) { $0.union($1) }, [left, right].compactMap { $0 })
    }

    func cover(_ word: Word) {
        let (phrase, rect, joins) = phrase(with: word)
        boxes.removeAll { box in joins.contains { $0.id == box.id } }
        boxes.append(Box(rect: rect, text: phrase.map(\.text).joined(separator: " "), words: phrase))
    }

    func addBox(_ rect: CGRect) {
        let rect = rect.integral.intersection(CGRect(origin: .zero, size: size))
        guard !rect.isNull, rect.width >= 2, rect.height >= 2 else { return }
        boxes.append(Box(rect: rect))
    }

    func remove(_ box: Box) {
        boxes.removeAll { $0.id == box.id }
    }

    // False while a search is still running.
    @discardableResult
    func copy(to pasteboard: NSPasteboard = .general) -> Bool {
        guard !isSearching, let burned = Self.burn(boxes.map(\.rect), into: image), let png = Self.png(burned, scale: scale) else { return false }
        let tiff = NSBitmapImageRep(cgImage: burned)
        tiff.size = NSSize(width: CGFloat(burned.width) / scale, height: CGFloat(burned.height) / scale)
        pasteboard.declareTypes([.png, .tiff], owner: nil)
        pasteboard.setData(png, forType: .png)
        pasteboard.setData(tiff.tiffRepresentation, forType: .tiff)
        return true
    }

    // Copies it and saves it too, so the Recent list keeps it to open or drag out again. False while a search is still
    // running.
    @discardableResult
    func copy(savingIn folder: URL, to pasteboard: NSPasteboard = .general) throws -> Bool {
        guard copy(to: pasteboard) else { return false }
        if !isSaved {
            try save(in: folder)
        }
        return true
    }

    // Saves as a PNG named for when it was taken, or over the file it was saved to before. Nil while a search is still
    // running.
    @discardableResult
    func save(in folder: URL) throws -> URL? {
        guard !isSearching else { return nil }
        guard let burned = Self.burn(boxes.map(\.rect), into: image), let png = Self.png(burned, scale: scale) else {
            throw CocoaError(.fileWriteUnknown)
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = savedFile ?? Self.file(in: folder, named: name)
        try png.write(to: file, options: .atomic)
        savedFile = file
        savedBoxes = boxes
        return file
    }

    // Moves the saved file, if there is one, to the Trash. An opened image's original is never the saved file, so it stays.
    func delete(using moveToTrash: (URL) throws -> URL?) throws {
        if let savedFile, FileManager.default.fileExists(atPath: savedFile.path) {
            _ = try moveToTrash(savedFile)
        }
        savedFile = nil
        savedBoxes = nil
    }

    // Text recognition, one image at a time on a thread of its own. A dozen at once on Swift's shared threads locked up
    // inside Vision, and with those threads stuck, nothing else waiting on them ran either.
    private nonisolated static let readingQueue = DispatchQueue(label: "Screenshot.reading", qos: .userInitiated)

    nonisolated static func reading<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            readingQueue.async { continuation.resume(with: Result { try work() }) }
        }
    }

    // Each place the texts are found, padded as a video's boxes are, in the image's pixels.
    nonisolated static func find(_ texts: [String], in image: CGImage) throws -> [(text: String, rect: CGRect)] {
        let width = image.width, height = image.height
        let buffer = try buffer(of: image)
        let found = try TextFinder.recognize(texts, in: buffer, level: .accurate, tiles: TextFinder.tiles(width: width, height: height))
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let frame = TextLook.Frame(buffer) else { throw CocoaError(.fileReadUnknown) }
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        return found.map { place in
            let padded = TextCover.rect(for: place.box, characters: place.text.count, width: Double(width), height: Double(height))
            let pixels = CGRect(x: place.box.minX * Double(width), y: place.box.minY * Double(height),
                                width: place.box.width * Double(width), height: place.box.height * Double(height))
            return (place.text, TextCover.fitted(padded, around: pixels, in: frame).intersection(bounds))
        }
    }

    // The image as a BGRA buffer, as Vision and TextLook read it.
    private nonisolated static func buffer(of image: CGImage) throws -> CVPixelBuffer {
        let width = image.width, height = image.height
        var made: CVPixelBuffer?
        let attributes = [kCVPixelBufferCGImageCompatibilityKey: true, kCVPixelBufferCGBitmapContextCompatibilityKey: true] as CFDictionary
        guard CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, attributes, &made) == kCVReturnSuccess, let buffer = made
        else { throw CocoaError(.fileReadUnknown) }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let context = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { throw CocoaError(.fileReadUnknown) }
        // A window's clear corners read as white rather than black.
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return buffer
    }

    // Every word in the image, each once. It's read in overlapping tiles, as video frames are, so small print isn't missed,
    // and a word cut by a tile's side is left to a tile that has it whole.
    nonisolated static func words(in image: CGImage) throws -> [Word] {
        let buffer = try buffer(of: image)
        let width = Double(image.width), height = Double(image.height)
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let frame = TextLook.Frame(buffer) else { throw CocoaError(.fileReadUnknown) }
        var words: [Word] = []
        for tile in TextFinder.tiles(width: image.width, height: image.height) {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = false
            try VNImageRequestHandler(cvPixelBuffer: tile == bounds ? buffer : try frame.crop(tile)).perform([request])
            for observation in request.results ?? [] {
                guard let candidate = observation.topCandidates(1).first else { continue }
                for piece in candidate.string.split(whereSeparator: \.isWhitespace) {
                    guard let box = (try? candidate.boundingBox(for: piece.startIndex..<piece.endIndex))??.boundingBox else { continue }
                    let rect = CGRect(x: tile.minX + box.minX * tile.width, y: tile.minY + (1 - box.maxY) * tile.height,
                                      width: box.width * tile.width, height: box.height * tile.height)
                    let margin = max(4, rect.height)
                    let cut = (tile.minX > 0 && rect.minX - tile.minX < margin) || (tile.maxX < width && tile.maxX - rect.maxX < margin)
                        || (tile.minY > 0 && rect.minY - tile.minY < margin) || (tile.maxY < height && tile.maxY - rect.maxY < margin)
                    guard !cut, !words.contains(where: { overlap($0.rect, rect) > 0.5 }) else { continue }
                    let read = CGRect(x: rect.minX / width, y: rect.minY / height, width: rect.width / width, height: rect.height / height)
                    let inked = TextFinder.inked(read, in: frame, sideways: read.width / Double(piece.count))
                    let ink = CGRect(x: inked.minX * width, y: inked.minY * height, width: inked.width * width, height: inked.height * height)
                    let padded = TextCover.rect(for: inked, characters: piece.count, width: width, height: height)
                    words.append(Word(text: String(piece), rect: ink, cover: TextCover.fitted(padded, around: ink, in: frame).intersection(bounds)))
                }
            }
        }
        return words
    }

    // How much of the smaller rectangle the two share.
    private nonisolated static func overlap(_ a: CGRect, _ b: CGRect) -> Double {
        let shared = a.intersection(b)
        guard !shared.isNull else { return 0 }
        return shared.width * shared.height / max(min(a.width * a.height, b.width * b.height), 1)
    }

    // Whether `next` comes straight after `word` on the same line, with no other word between.
    nonisolated static func follows(_ next: Word, _ word: Word, among words: [Word]) -> Bool {
        func sameLine(_ a: Word, _ b: Word) -> Bool {
            min(a.rect.maxY, b.rect.maxY) - max(a.rect.minY, b.rect.minY) >= min(a.rect.height, b.rect.height) / 2
        }
        let gap = next.rect.minX - word.rect.maxX
        guard next != word, sameLine(next, word), next.rect.midX > word.rect.midX,
              gap <= 1.5 * max(next.rect.height, word.rect.height) else { return false }
        return !words.contains { other in
            other != next && other != word && sameLine(other, word) && other.rect.midX > word.rect.midX && other.rect.midX < next.rect.midX
        }
    }

    // The image with solid black over each rectangle.
    nonisolated static func burn(_ rects: [CGRect], into image: CGImage) -> CGImage? {
        guard !rects.isEmpty else { return image }
        let space = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!
        guard let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        for rect in rects {
            // CoreGraphics counts from the bottom.
            context.fill(CGRect(x: rect.minX, y: CGFloat(image.height) - rect.maxY, width: rect.width, height: rect.height))
        }
        return context.makeImage()
    }

    // Marked with its pixels per point, so a Retina screenshot opens at the size it was on screen.
    nonisolated static func png(_ image: CGImage, scale: CGFloat) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImagePropertyDPIWidth: 72 * scale, kCGImagePropertyDPIHeight: 72 * scale] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }

    // A rectangle dragged over the image shown at `shown` size, in the image's pixels.
    nonisolated static func pixels(of rect: CGRect, shownAt shown: CGSize, imageSize: CGSize) -> CGRect {
        let across = imageSize.width / shown.width, down = imageSize.height / shown.height
        return CGRect(x: rect.minX * across, y: rect.minY * down, width: rect.width * across, height: rect.height * down)
    }

    private nonisolated static let fileDate: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd 'at' h.mm.ss a"
        return formatter
    }()

    // "Screenshot 2026-12-03 at 3.04.05 PM" when taken, "Receipt redacted" when opened from Receipt.jpg.
    var name: String {
        guard let original else { return "Screenshot \(Self.fileDate.string(from: date))" }
        let stem = original.deletingPathExtension().lastPathComponent
        return stem.hasSuffix(" redacted") ? stem : "\(stem) redacted"
    }

    // The name as a PNG in the folder, numbered if that's taken.
    nonisolated static func file(in folder: URL, named name: String) -> URL {
        var number = 1
        while true {
            let file = folder.appendingPathComponent(number == 1 ? "\(name).png" : "\(name) \(number).png")
            if !FileManager.default.fileExists(atPath: file.path) {
                return file
            }
            number += 1
        }
    }

    // What a search covered, and whether that's worth a warning.
    nonisolated static func note(for texts: [String], found: [String], fromList: Bool) -> (String?, Bool) {
        let covered = texts.filter(found.contains)
        let places = found.count == 1 ? "1 place" : "\(found.count) places"
        if fromList {
            guard !covered.isEmpty else { return ("Nothing on your Redact Text list is in this screenshot.", false) }
            return ("Covered \(covered.map { "“\($0)”" }.joined(separator: ", ")) from your Redact Text list, in \(places).", false)
        }
        guard !covered.isEmpty else {
            return ("Couldn't find \(texts.map { "“\($0)”" }.joined(separator: ", ")). Type it as it's written, or drag over it.", true)
        }
        return ("Covered \(covered.map { "“\($0)”" }.joined(separator: ", ")) in \(places).", false)
    }
}
