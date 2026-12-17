import AppKit
import Testing

// A small white picture with a black square, to save as a screenshot.
private let picture: CGImage = {
    let context = CGContext(data: nil, width: 200, height: 100, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
    context.setFillColor(CGColor(gray: 1, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: 200, height: 100))
    context.setFillColor(CGColor(gray: 0, alpha: 1))
    context.fill(CGRect(x: 20, y: 20, width: 40, height: 40))
    return context.makeImage()!
}()

@MainActor
@Suite struct ReadyTests {
    private let folder: TemporaryFolder
    private let model: StitchModel

    init() throws {
        folder = try TemporaryFolder()
        model = StitchModel()
        model.useGlobalShortcuts = false
        model.screenshotsFolder = folder.url
    }

    private func file(_ name: String) throws -> URL {
        let url = folder.file(name)
        try Data(name.utf8).write(to: url)
        return url
    }

    private func settle(until done: () -> Bool) async {
        for _ in 0..<400 where !done() {
            try? await Task.sleep(for: .milliseconds(25))
        }
    }

    @Test func savedFilesShowNewestFirstAndGoneOnesDropOut() throws {
        let video = try file("Demo combined.mp4"), first = try file("one.png"), second = try file("two.png")
        model.addReady(video)
        model.addReady(first)
        model.addReady(second)
        #expect(model.ready.map(\.url.lastPathComponent) == ["two.png", "one.png", "Demo combined.mp4"])
        // Saved over, it's the newest again.
        model.addReady(first)
        #expect(model.ready.map(\.url.lastPathComponent) == ["one.png", "two.png", "Demo combined.mp4"])
        try FileManager.default.removeItem(at: second)
        model.refreshReady()
        #expect(model.ready.map(\.url.lastPathComponent) == ["one.png", "Demo combined.mp4"])
        #expect(model.ready.map(\.isScreenshot) == [true, false])
    }

    @Test func savingCopyingAndDeletingAScreenshotFillTheTray() throws {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let saved = Screenshot(image: picture, scale: 1)
        try model.save(saved)
        let copied = Screenshot(image: picture, scale: 1, date: Date(timeIntervalSinceNow: -60))
        #expect(try model.copy(copied, to: pasteboard))
        let files = try [#require(saved.savedFile), #require(copied.savedFile)]
        #expect(model.readyFiles == files)
        var trashed: [URL] = []
        model.moveToTrash = { trashed.append($0); return nil }
        try model.delete(saved)
        #expect(trashed == [files[0]])
        #expect(model.readyFiles == [files[1]])
    }

    @Test func picksWorkAsInTheFinderAndADragTakesThemAll() throws {
        let files = try ["1.png", "2.png", "3.png", "4.png"].map(file)
        files.forEach(model.addReady)
        model.pick(files[1], .only)
        #expect(model.readyToDrag(files[1]) == [files[1]])
        model.pick(files[3], .toggle)
        #expect(model.readyToDrag(files[1]) == [files[1], files[3]])
        // A file that isn't picked is dragged on its own.
        #expect(model.readyToDrag(files[0]) == [files[0]])
        model.pick(files[3], .toggle)
        #expect(model.readyPicks == [files[1]])
        // ⇧-click picks everything on screen from the last file clicked, and a drag takes them oldest first.
        model.pick(files[1], .only)
        model.pick(files[3], .range)
        #expect(model.readyToDrag(files[2]) == [files[1], files[2], files[3]])
        model.pick(files[0], .range)
        #expect(model.readyPicks == [files[0], files[1]])
        // Saved over, the first file is newest, so it's first on screen and last in a drag.
        model.addReady(files[0])
        #expect(model.ready.map(\.url) == [files[0], files[3], files[2], files[1]])
        model.pick(files[0], .only)
        model.pick(files[2], .range)
        #expect(model.readyPicks == [files[0], files[3], files[2]])
        #expect(model.readyToDrag(files[0]) == [files[2], files[3], files[0]])
        // A file that's gone is no longer picked.
        model.trashSaved([files[3]])
        #expect(model.readyPicks == [files[0], files[2]])
    }

    @Test func clickingAFilesPicturePreviewsItAndPicksIt() throws {
        let files = try ["1.png", "2.png"].map(file)
        files.forEach(model.addReady)
        var opened = 0
        model.showQuickLookPanel = { opened += 1 }
        let input = ReadyFileInput.InputView(frame: CGRect(x: 0, y: 0, width: 250, height: 57))
        input.model = model
        input.pictureEdge = 83
        func click(_ file: URL, x: CGFloat, _ flags: NSEvent.ModifierFlags = []) {
            input.file = file
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = NSEvent.mouseEvent(with: type, location: CGPoint(x: x, y: 28), modifierFlags: flags, timestamp: 0,
                                               windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
                type == .leftMouseDown ? input.mouseDown(with: event) : input.mouseUp(with: event)
            }
        }
        // Beside the picture, or with ⌘ or ⇧ held, a click only picks.
        click(files[0], x: 150)
        click(files[1], x: 30, .command)
        click(files[0], x: 30, .shift)
        #expect(model.readyPicks == Set(files))
        #expect(opened == 0)
        click(files[1], x: 30)
        #expect(model.readyPicks == [files[1]])
        #expect(opened == 1)
        #expect(model.quickLookItems == [files[1]])
        // Space, or picking a clip, has Quick Look show the clips again.
        let clip = Clip(url: try file("clip.mov"), date: Date(timeIntervalSince1970: 0), duration: 5, width: 1920, height: 1080,
                        videoStream: 0, audioStreams: 0, fileSize: 0)
        model.items = [.clip(clip)]
        #expect(model.toggleQuickLook())
        #expect(model.quickLookItems == [clip.url])
        click(files[0], x: 30)
        #expect(model.quickLookItems == [files[0]])
        model.selection = []
        #expect(model.quickLookItems.isEmpty)
        model.preview(clip)
        #expect(model.quickLookItems == [clip.url])
        // Clicking the thumbnail of a clip that's already selected shows it again.
        click(files[1], x: 30)
        model.preview(clip)
        #expect(model.quickLookItems == [clip.url])
        #expect(opened == 6)
    }

    @Test func copyingPutsTheFilesOnTheClipboardAndALoneScreenshotAsAPicture() throws {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let shot = folder.file("shot.png")
        try #require(Screenshot.png(picture, scale: 1)).write(to: shot)
        let video = try file("take.mp4")
        model.copyReady([shot], to: pasteboard)
        #expect(pasteboard.readObjects(forClasses: [NSURL.self]) as? [URL] == [shot])
        #expect(pasteboard.data(forType: .png) == (try Data(contentsOf: shot)))
        model.copyReady([video, shot], to: pasteboard)
        #expect(pasteboard.readObjects(forClasses: [NSURL.self]) as? [URL] == [video, shot])
        #expect(pasteboard.data(forType: .png) == nil)
    }

    @Test func movingToTheTrashTakesFilesOffAndSaysWhichCouldntGo() throws {
        let files = try ["keep.png", "stuck.png", "gone.png"].map(file)
        files.forEach(model.addReady)
        model.moveToTrash = { url in
            if url.lastPathComponent == "stuck.png" { throw CocoaError(.fileWriteNoPermission) }
            return nil
        }
        model.trashSaved(Array(files.dropFirst()))
        #expect(model.readyFiles == [files[0], files[1]])
        #expect(model.warning?.hasPrefix("Couldn't move “stuck.png” to the Trash: ") == true)
        model.moveToTrash = { _ in throw CocoaError(.fileWriteNoPermission) }
        model.trashSaved(files.dropLast())
        #expect(model.warning == "Couldn't move “keep.png” and “stuck.png” to the Trash.")
    }

    // The bar's Saved line and the session's own record of the video go with it, so neither offers a file that's gone.
    @Test func trashingTheSavedVideoClearsTheBar() throws {
        let video = try file("Demo.mp4")
        model.sessionOutputs = [video]
        model.addReady(video)
        model.state = .done(output: video, outputBytes: 1, inputBytes: 2)
        model.moveToTrash = { try FileManager.default.removeItem(at: $0); return nil }
        model.trashSaved([video])
        #expect(model.ready.isEmpty)
        #expect(model.sessionOutputs.isEmpty)
        #expect(model.state == .idle)
        #expect(model.newsVideo == nil)
        #expect(model.warning == nil)
    }

    // Only the session's saved files go. One that's been added back in as a clip stays, so the list doesn't lose it.
    @Test func aFileThatsAClipStays() throws {
        let video = try file("Demo.mp4"), shot = try file("shot.png")
        model.addReady(video)
        model.addReady(shot)
        model.items = [.clip(Clip(url: video, date: Date(), duration: 5, width: 640, height: 360, videoStream: 0,
                                  audioStreams: 0, fileSize: 0))]
        var trashed: [URL] = []
        model.moveToTrash = { trashed.append($0); return nil }
        model.trashSaved([video, shot])
        #expect(trashed == [shot])
        #expect(model.readyFiles == [video])
        #expect(model.warning == "Couldn't move “Demo.mp4” to the Trash, since it's also a clip.")
    }

    @Test func clearingNamesTheScreenshotsAndCanTrashThem() throws {
        let video = try file("Demo combined.mp4"), first = try file("one.png"), second = try file("two.png")
        model.sessionOutputs = [video]
        [video, first, second].forEach(model.addReady)
        var prompt = model.clearPrompt
        #expect(prompt.choices.map(\.label) == ["Keep Files", "Move Files to Trash"])
        #expect(prompt.message.hasPrefix("Keep Files leaves the 1 video and 2 screenshots saved in this session where they are."))
        model.items = [.clip(makeClip("Clip 1.mov"))]
        prompt = model.clearPrompt
        #expect(prompt.message.contains("Move Everything to Trash moves the clip and the 1 video and 2 screenshots saved in this session."))
        model.items = []
        try FileManager.default.removeItem(at: video)
        try FileManager.default.removeItem(at: second)
        prompt = model.clearPrompt
        #expect(prompt.choices.map(\.label) == ["Keep Files", "Move Screenshot to Trash"])
        #expect(prompt.message.hasPrefix("Keep Files leaves the screenshot, “one.png”, where it is."))
        var trashed: [URL] = []
        model.moveToTrash = { trashed.append($0); return nil }
        model.clearSession(.moveEverything)
        #expect(trashed == [first])
        #expect(model.readyFiles.isEmpty && model.ready.isEmpty)
    }

    @Test func earlierFilesLeaveOutTheTrays() async throws {
        let recordings = try TemporaryFolder()
        model.recordingsFolder = recordings.url
        let old = try file("old.png"), new = try file("new.png")
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -60)], ofItemAtPath: old.path)
        model.mode = .single
        defer {
            model.mode = .stitch
            StitchModel.defaults.removeObject(forKey: "mode")
        }
        model.refreshRecentVideos()
        await settle { model.recentVideos.count == 2 }
        #expect(model.recentVideos.map(\.url.lastPathComponent) == ["new.png", "old.png"])
        model.addReady(new)
        await settle { model.recentVideos.count == 1 }
        #expect(model.recentVideos.map(\.url.lastPathComponent) == ["old.png"])
        model.clearSession(.keepFiles)
        await settle { model.recentVideos.count == 2 }
        #expect(model.recentVideos.count == 2)
    }

    @Test(.enabled(if: tools != nil, "needs FFmpeg"))
    func theTrayComesBackAfterARelaunch() async throws {
        let session = folder.file("session.json")
        let shot = try file("shot.png"), video = try file("Demo combined.mp4")
        model.sessionFile = session
        model.sessionOutputs = [video]
        model.addReady(video)
        model.addReady(shot)
        model.saveSession()
        let after = StitchModel()
        after.useGlobalShortcuts = false
        after.sessionFile = session
        await after.restoreSession()?.value
        #expect(after.readyFiles == [video, shot])
        // A session kept before there was a tray brings back its videos.
        var saved = try #require(SavedSession.load(from: session))
        saved.ready = nil
        try saved.save(to: session)
        let older = StitchModel()
        older.useGlobalShortcuts = false
        older.sessionFile = session
        await older.restoreSession()?.value
        #expect(older.readyFiles == [video])
    }
}
