import AppKit
import UniformTypeIdentifiers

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
            let result = await Task.detached(priority: .userInitiated) { Result { try Screenshot.find(texts, in: image) } }.value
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

    // Each place the texts are found, padded as a video's boxes are, in the image's pixels.
    nonisolated static func find(_ texts: [String], in image: CGImage) throws -> [(text: String, rect: CGRect)] {
        let width = image.width, height = image.height
        var made: CVPixelBuffer?
        let attributes = [kCVPixelBufferCGImageCompatibilityKey: true, kCVPixelBufferCGBitmapContextCompatibilityKey: true] as CFDictionary
        guard CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, attributes, &made) == kCVReturnSuccess, let buffer = made
        else { throw CocoaError(.fileReadUnknown) }
        CVPixelBufferLockBaseAddress(buffer, [])
        let context = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height, bitsPerComponent: 8,
                                bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        // A window's clear corners read as white rather than black.
        context?.setFillColor(CGColor(gray: 1, alpha: 1))
        context?.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context?.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        CVPixelBufferUnlockBaseAddress(buffer, [])
        guard context != nil else { throw CocoaError(.fileReadUnknown) }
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
