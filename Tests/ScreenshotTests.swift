import AppKit
import Testing

// A white sRGB image with lines of black text drawn at points from the bottom left, at `scale` pixels per point.
private func textImage(width: Int, height: Int, scale: CGFloat = 1, lines: [(String, CGPoint)]) -> CGImage {
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
    NSColor.white.setFill()
    NSRect(x: 0, y: 0, width: width, height: height).fill()
    let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 14 * scale), .foregroundColor: NSColor.black]
    for (text, point) in lines {
        NSAttributedString(string: text, attributes: attributes).draw(at: point)
    }
    NSGraphicsContext.restoreGraphicsState()
    return context.makeImage()!
}

// The image's pixels as sRGB, row by row from the top left, four bytes each: blue, green, red, alpha.
private func pixels(of image: CGImage) -> (bytes: [UInt8], width: Int) {
    var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
    bytes.withUnsafeMutableBytes { buffer in
        let context = CGContext(data: buffer.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                                bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    }
    return (bytes, image.width)
}

private func brightness(_ image: (bytes: [UInt8], width: Int), _ x: Int, _ y: Int) -> Int {
    let index = (y * image.width + x) * 4
    return (Int(image.bytes[index]) + Int(image.bytes[index + 1]) + Int(image.bytes[index + 2])) / 3
}

private func decode(_ data: Data) -> CGImage? {
    CGImageSourceCreateWithData(data as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
}

// Every text Vision reads in the image, of those given, read the way the app reads screenshots.
private func readable(_ texts: [String], in image: CGImage) async throws -> Set<String> {
    Set(try await Screenshot.reading { try Screenshot.find(texts, in: image) }.map(\.text))
}

// A Retina screenshot of a receipt: the card number is on the Redact Text list, the order number isn't.
private let receipt = textImage(width: 1200, height: 300, scale: 2, lines: [
    ("Booked on the card ending 4242 today", CGPoint(x: 60, y: 180)),
    ("Order 55407 is on its way", CGPoint(x: 60, y: 80)),
])

@MainActor
@Suite struct ScreenshotTests {
    @Test func boxesAreBurnedInBlackAndTheRestIsUntouched() throws {
        let shot = Screenshot(image: textImage(width: 100, height: 60, lines: []), scale: 1)
        shot.addBox(CGRect(x: 10, y: 20, width: 30, height: 10))
        let burned = try #require(Screenshot.burn(shot.boxes.map(\.rect), into: shot.image))
        let image = pixels(of: burned)
        #expect(burned.width == 100 && burned.height == 60)
        // Counted from the top, as boxes are.
        #expect(brightness(image, 10, 20) == 0 && brightness(image, 39, 29) == 0)
        #expect(brightness(image, 9, 20) == 255 && brightness(image, 40, 25) == 255 && brightness(image, 20, 30) == 255)
    }

    @Test func aDragIsMeasuredInTheImagesPixelsAndKeptInsideIt() {
        let shown = Screenshot.pixels(of: CGRect(x: 10, y: 5, width: 20, height: 10), shownAt: CGSize(width: 500, height: 300),
                                      imageSize: CGSize(width: 1000, height: 600))
        #expect(shown == CGRect(x: 20, y: 10, width: 40, height: 20))
        let shot = Screenshot(image: textImage(width: 100, height: 60, lines: []), scale: 1)
        shot.addBox(CGRect(x: 90.4, y: -5, width: 30, height: 20))
        #expect(shot.boxes.map(\.rect) == [CGRect(x: 90, y: 0, width: 10, height: 15)])
        // A click, or a drag along the very edge, adds nothing.
        shot.addBox(CGRect(x: 50, y: 30, width: 1, height: 1))
        shot.addBox(CGRect(x: 100, y: 30, width: 20, height: 20))
        #expect(shot.boxes.count == 1)
        shot.remove(shot.boxes[0])
        #expect(shot.boxes.isEmpty)
    }

    @Test func textFromTheListIsCoveredAndTheRestStaysReadable() async throws {
        let shot = Screenshot(image: receipt, scale: 2)
        await shot.cover(["4242"], fromList: true).value
        #expect(shot.boxes.map(\.text) == ["4242"])
        #expect(shot.note == "Covered “4242” from your Redact Text list, in 1 place.")
        let burned = try #require(Screenshot.burn(shot.boxes.map(\.rect), into: shot.image))
        #expect(try await readable(["4242", "55407", "Booked"], in: burned) == ["55407", "Booked"])
    }

    @Test func typedTextIsCoveredOnlyWhereItIs() async throws {
        let shot = Screenshot(image: receipt, scale: 2)
        await shot.cover(["55407"], fromList: false).value
        #expect(shot.note == "Covered “55407” in 1 place.")
        await shot.cover(["zebra"], fromList: false).value
        #expect(shot.boxes.map(\.text) == ["55407"])
        #expect(shot.noteWarns)
        #expect(shot.note?.hasPrefix("Couldn't find “zebra”.") == true)
    }

    @Test func listTextThatIsntThereIsntAWarning() {
        let (note, warns) = Screenshot.note(for: ["4242"], found: [], fromList: true)
        #expect(note == "Nothing on your Redact Text list is in this screenshot.")
        #expect(!warns)
    }

    @Test func copyAndSaveWaitForTheSearch() async throws {
        let folder = try TemporaryFolder()
        let shot = Screenshot(image: receipt, scale: 2)
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let search = shot.cover(["4242"], fromList: true)
        #expect(shot.isSearching)
        #expect(!shot.copy(to: pasteboard))
        #expect(try shot.save(in: folder.url) == nil)
        #expect(pasteboard.data(forType: .png) == nil)
        await search.value
        #expect(shot.copy(to: pasteboard))
        let copied = try #require(pasteboard.data(forType: .png).flatMap(decode))
        #expect(copied.width == 1200 && copied.height == 300)
        #expect(try await readable(["4242", "55407"], in: copied) == ["55407"])
        #expect(pasteboard.data(forType: .tiff) != nil)
    }

    @Test func savingNamesTheFileForWhenItWasTakenAndSavesOverItAfterAChange() throws {
        let folder = try TemporaryFolder()
        let date = Calendar(identifier: .gregorian).date(from: DateComponents(year: 2026, month: 12, day: 3, hour: 15, minute: 4, second: 5))!
        try Data().write(to: folder.file("Screenshot 2026-12-03 at 3.04.05 PM.png"))
        let shot = Screenshot(image: receipt, scale: 2, date: date)
        let file = try #require(try shot.save(in: folder.url))
        #expect(file.lastPathComponent == "Screenshot 2026-12-03 at 3.04.05 PM 2.png")
        #expect(shot.isSaved)
        shot.addBox(CGRect(x: 0, y: 0, width: 50, height: 50))
        #expect(!shot.isSaved)
        #expect(try shot.save(in: folder.url) == file)
        let saved = try #require(decode(try Data(contentsOf: file)))
        #expect(brightness(pixels(of: saved), 25, 25) == 0)
        // Marked as Retina, so it opens at its size on screen.
        let source = try #require(CGImageSourceCreateWithURL(file as CFURL, nil))
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        #expect((properties?[kCGImagePropertyDPIWidth] as? Double) == 144)
    }

    @Test func copyingSavesItToo() throws {
        let folder = try TemporaryFolder()
        let shot = Screenshot(image: receipt, scale: 2)
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        shot.addBox(CGRect(x: 0, y: 0, width: 50, height: 50))
        #expect(try shot.copy(savingIn: folder.url, to: pasteboard))
        let file = try #require(shot.savedFile)
        #expect(file.deletingLastPathComponent().standardizedFileURL == folder.url.standardizedFileURL)
        let saved = try #require(decode(try Data(contentsOf: file)))
        #expect(brightness(pixels(of: saved), 25, 25) == 0)
        #expect(pasteboard.data(forType: .png) != nil)
        // Copied again, it's still the one file.
        #expect(try shot.copy(savingIn: folder.url, to: pasteboard))
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.url.path) == [file.lastPathComponent])
    }

    @Test func anImageFileOpensUprightAtItsScale() throws {
        let folder = try TemporaryFolder()
        // A Retina screenshot, marked 144 DPI.
        let png = folder.file("Receipt.png")
        try #require(Screenshot.png(receipt, scale: 2)).write(to: png)
        let opened = try #require(Screenshot.load(png))
        #expect(opened.scale == 2)
        #expect(opened.image.width == 1200 && opened.image.height == 300)
        // A photo stored sideways, as cameras do, with a note to turn it a quarter clockwise.
        let jpeg = folder.file("Photo.jpg")
        let destination = try #require(CGImageDestinationCreateWithURL(jpeg as CFURL, "public.jpeg" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, receipt, [kCGImagePropertyOrientation: 6] as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
        let photo = try #require(Screenshot.load(jpeg))
        #expect(photo.scale == 1)
        #expect(photo.image.width == 300 && photo.image.height == 1200)
        try Data("not an image".utf8).write(to: folder.file("notes.png"))
        #expect(Screenshot.load(folder.file("notes.png")) == nil)
    }

    @Test func anOpenedImageSavesAsARedactedCopy() throws {
        let originals = try TemporaryFolder(), folder = try TemporaryFolder()
        let original = originals.file("Receipt.jpg")
        try Data("original".utf8).write(to: original)
        let shot = Screenshot(image: receipt, scale: 2, original: original)
        shot.addBox(CGRect(x: 0, y: 0, width: 50, height: 50))
        #expect(try shot.save(in: folder.url)?.lastPathComponent == "Receipt redacted.png")
        #expect(try Data(contentsOf: original) == Data("original".utf8))
        // Opened again, its copy isn't "Receipt redacted redacted", and the first copy is left alone.
        let again = Screenshot(image: receipt, scale: 2, original: folder.file("Receipt redacted.png"))
        #expect(try again.save(in: folder.url)?.lastPathComponent == "Receipt redacted 2.png")
    }

    @Test func deletingMovesOnlyTheSavedCopyToTheTrash() throws {
        let originals = try TemporaryFolder(), folder = try TemporaryFolder()
        let original = originals.file("Receipt.png")
        try #require(Screenshot.png(receipt, scale: 2)).write(to: original)
        let shot = Screenshot(image: receipt, scale: 2, original: original)
        var trashed: [URL] = []
        // Nothing saved yet, so nothing goes.
        try shot.delete { trashed.append($0); return nil }
        #expect(trashed.isEmpty)
        let file = try #require(try shot.save(in: folder.url))
        try shot.delete { trashed.append($0); return nil }
        #expect(trashed == [file])
        #expect(shot.savedFile == nil && !shot.isSaved)
        #expect(FileManager.default.fileExists(atPath: original.path))
    }

    @Test func everyWordIsReadOnce() async throws {
        let shot = Screenshot(image: receipt, scale: 2)
        await shot.readWords().value
        #expect(shot.words.map(\.text).sorted() == ["4242", "55407", "Booked", "Order", "card", "ending", "is", "its", "on", "on",
                                                    "the", "today", "way"])
        #expect(shot.words.allSatisfy { $0.cover.contains($0.rect) })
    }

    @Test func clickingTheNextWordAlongCoversThePhrase() async throws {
        let shot = Screenshot(image: receipt, scale: 2)
        await shot.readWords().value
        func word(_ text: String) throws -> Screenshot.Word {
            try #require(shot.words.filter { $0.text == text }.min { $0.rect.minY < $1.rect.minY })
        }
        shot.cover(try word("ending"))
        // The word after it joins its box, and so does the one before.
        shot.cover(try word("4242"))
        shot.cover(try word("card"))
        #expect(shot.boxes.map(\.text) == ["card ending 4242"])
        // A word further along, or on another line, gets a box of its own.
        shot.cover(try word("Booked"))
        shot.cover(try word("55407"))
        #expect(shot.boxes.count == 3)
        // A word between two phrases joins them into one.
        shot.cover(try word("the"))
        #expect(shot.phrase(with: try word("on")).joins.count == 2)
        shot.cover(try word("on"))
        #expect(Set(shot.boxes.compactMap(\.text)) == ["Booked on the card ending 4242", "55407"])
        let burned = try #require(Screenshot.burn(shot.boxes.map(\.rect), into: shot.image))
        #expect(try await readable(["Booked", "card", "4242", "today", "55407", "Order"], in: burned) == ["today", "Order"])
    }

    @Test func theFrontmostWindowUnderThePointerIsTaken() {
        let back = AreaSelector.WindowSpot(id: 1, frame: CGRect(x: 0, y: 0, width: 800, height: 600))
        let front = AreaSelector.WindowSpot(id: 2, frame: CGRect(x: 100, y: 100, width: 200, height: 200))
        #expect(AreaSelector.window(at: CGPoint(x: 150, y: 150), in: [front, back]) == front)
        #expect(AreaSelector.window(at: CGPoint(x: 500, y: 500), in: [front, back]) == back)
        #expect(AreaSelector.window(at: CGPoint(x: 900, y: 500), in: [front, back]) == nil)
    }
}

@MainActor
final class FakeScreenshotSource: ScreenshotSource {
    var canCapture = true
    var askedForPermission = false
    var taken: [ScreenshotTarget] = []
    var image = receipt

    func askForPermission() { askedForPermission = true }

    func capture(_ target: ScreenshotTarget) async throws -> (image: CGImage, scale: CGFloat) {
        taken.append(target)
        return (image, 2)
    }
}

@MainActor
final class FakeScreenshotScreens: ScreenshotScreens {
    var choices: AreaSelector.Choices?
    var done: ((ScreenshotPick?) -> Void)?
    var opened: [Screenshot] = []
    var explained = false
    var reports: [String] = []

    func windows() -> [AreaSelector.WindowSpot] { [] }

    func select(_ choices: AreaSelector.Choices, done: @escaping (ScreenshotPick?) -> Void) {
        self.choices = choices
        self.done = done
    }

    func cancelSelection() {
        done?(nil)
    }

    func open(_ shot: Screenshot) { opened.append(shot) }
    func explainPermission() { explained = true }
    func report(_ message: String) { reports.append(message) }

    func pick(_ pick: ScreenshotPick?) {
        let done = done
        self.done = nil
        done?(pick)
    }
}

@MainActor
@Suite(.serialized) struct ScreenshotFlowTests {
    private let source = FakeScreenshotSource()
    private let screens = FakeScreenshotScreens()
    private let model: StitchModel
    private var flow: ScreenshotFlow { model.screenshots }

    init() {
        model = StitchModel(capture: FakeCaptureSource(), overlays: FakeOverlays(), screenshotSource: source, screenshotScreens: screens)
        model.useGlobalShortcuts = false
    }

    private func settle(until done: () -> Bool) async {
        for _ in 0..<400 where !done() {
            try? await Task.sleep(for: .milliseconds(25))
        }
    }

    @Test func anAreaIsTakenFromItsDisplayAndOfferedNextTime() async {
        flow.start()
        #expect(screens.choices?.lastArea == nil)
        // 300×150 points, 200 up from the bottom of a 1440×900 display that sits right of the main one.
        let screen = CGRect(x: 1440, y: 0, width: 1440, height: 900)
        screens.pick(.area(display: 7, screen: screen, rect: CGRect(x: 100, y: 200, width: 300, height: 150)))
        await settle { !screens.opened.isEmpty }
        let area = ScreenshotTarget.area(display: 7, rect: CGRect(x: 100, y: 550, width: 300, height: 150))
        #expect(source.taken == [area])
        flow.start()
        #expect(screens.choices?.lastArea == CGRect(x: 1540, y: 200, width: 300, height: 150))
        screens.pick(.lastArea)
        await settle { screens.opened.count == 2 }
        #expect(source.taken == [area, area])
    }

    @Test func windowsAndDisplaysAreTakenAsPicked() async {
        flow.start()
        screens.pick(.window(42))
        await settle { !screens.opened.isEmpty }
        flow.start()
        screens.pick(.display(3))
        await settle { screens.opened.count == 2 }
        #expect(source.taken == [.window(42), .display(3)])
    }

    @Test func cancellingTakesNothing() async {
        flow.start()
        #expect(flow.isSelecting)
        screens.cancelSelection()
        #expect(!flow.isSelecting)
        try? await Task.sleep(for: .milliseconds(50))
        #expect(source.taken.isEmpty && screens.opened.isEmpty)
    }

    @Test func withoutPermissionItAsksInsteadOfShowingTheOverlay() {
        source.canCapture = false
        flow.start()
        #expect(source.askedForPermission && screens.explained)
        #expect(screens.choices == nil && !flow.isSelecting)
    }

    @Test func theRedactTextListIsCoveredAsTheEditorOpens() async throws {
        model.hiddenText = [HiddenTextEntry(text: "4242"), HiddenTextEntry(text: "55407", isOn: false)]
        flow.start()
        screens.pick(.display(1))
        await settle { !screens.opened.isEmpty }
        let shot = try #require(screens.opened.first)
        #expect(shot.isSearching)
        await settle { !shot.isSearching }
        #expect(shot.boxes.map(\.text) == ["4242"])
        model.hiddenText = []
    }

    @Test func aDroppedImageOpensWithTheListCoveredAndAnythingElseIsReported() async throws {
        let folder = try TemporaryFolder()
        let file = folder.file("Receipt.png")
        try #require(Screenshot.png(receipt, scale: 2)).write(to: file)
        model.hiddenText = [HiddenTextEntry(text: "4242")]
        #expect(model.drop([file]))
        let shot = try #require(screens.opened.first)
        #expect(shot.original == file)
        await settle { !shot.isSearching }
        #expect(shot.boxes.map(\.text) == ["4242"])
        #expect(!model.drop([]))
        try Data("not an image".utf8).write(to: folder.file("notes.png"))
        flow.open(folder.file("notes.png"))
        #expect(screens.reports == ["Couldn't open “notes.png”. It isn't an image Screen Stitch can read."])
        #expect(screens.opened.count == 1)
        model.hiddenText = []
    }

    // Videos from the recordings folder, screenshots from the screenshots folder.
    @Test func savedScreenshotsAreListedWithTheVideos() async throws {
        let folder = try TemporaryFolder(), screenshots = try TemporaryFolder()
        model.recordingsFolder = folder.url
        model.screenshotsFolder = screenshots.url
        try Data().write(to: folder.file("take.mp4"))
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -60)], ofItemAtPath: folder.file("take.mp4").path)
        let file = try #require(try Screenshot(image: receipt, scale: 2).save(in: screenshots.url))
        try Data().write(to: folder.file("stray.png"))
        try Data().write(to: screenshots.file("clip.mp4"))
        try Data().write(to: screenshots.file("notes.txt"))
        model.refreshRecentVideos()
        await settle { model.recentVideos.first?.pixels != nil }
        #expect(model.recentVideos.map(\.url.lastPathComponent) == [file.lastPathComponent, "take.mp4"])
        #expect(model.recentVideos.map(\.isScreenshot) == [true, false])
        #expect(model.recentVideos.first?.pixels == CGSize(width: 1200, height: 300))
        #expect(model.videoThumbnails[file.standardizedFileURL] != nil)
    }
}
