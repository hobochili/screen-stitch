import AppKit
import UniformTypeIdentifiers

// The Ready to Attach tray: the videos and screenshots the session saved, newest first, to drag into a form or a message.
extension StitchModel {
    enum Pick {
        case only
        case toggle
        case range
    }

    static func isImage(_ file: URL) -> Bool {
        UTType(filenameExtension: file.pathExtension)?.conforms(to: .image) == true
    }

    // Saved over, a file counts as just made, and its thumbnail is made again.
    func addReady(_ file: URL) {
        let file = file.standardizedFileURL
        videoThumbnails[file] = nil
        ready.removeAll { $0.url == file }
        readyFiles.removeAll { $0 == file }
        readyFiles.append(file)
    }

    // Clicking a file's picture opens Quick Look on it, as clicking a clip's thumbnail does.
    func previewReady(_ file: URL) {
        quickLookFiles = [file]
        showQuickLook()
    }

    func removeReady(_ files: [URL]) {
        let files = Set(files.map(\.standardizedFileURL))
        readyFiles.removeAll { files.contains($0) }
        readyPicks.subtract(files)
        librarySelection.subtract(files)
    }

    // Reads the files again, leaving out any that have gone, and loads what's missing of their details. Attributes are
    // read fresh each time, since a URL keeps what it read before.
    func refreshReady() {
        let known = Dictionary(ready.map { ($0.url, $0) }, uniquingKeysWith: { first, _ in first })
        ready = readyFiles.reversed().compactMap { url in
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
                  let date = attributes[.modificationDate] as? Date else { return nil }
            var file = RecentVideo(url: url, date: date, bytes: (attributes[.size] as? NSNumber)?.int64Value ?? 0)
            if let old = known[url], old.bytes == file.bytes {
                file.duration = old.duration
                file.pixels = old.pixels
            }
            return file
        }
        readyPicks.formIntersection(ready.map(\.url))
        let files = ready
        Task { await loadDetails(of: files, into: \.ready) }
    }

    // As the Finder picks: a click picks just the one, ⌘-click adds or takes it away, and ⇧-click picks everything from
    // the last one clicked.
    func pick(_ file: URL, _ pick: Pick) {
        let order = ready.map(\.url)
        switch pick {
        case .only:
            readyPicks = [file]
        case .toggle:
            if readyPicks.contains(file) {
                readyPicks.remove(file)
            } else {
                readyPicks.insert(file)
            }
        case .range:
            if let anchor = readyAnchor, let start = order.firstIndex(of: anchor), let end = order.firstIndex(of: file) {
                readyPicks = Set(order[min(start, end)...max(start, end)])
                return
            }
            readyPicks = [file]
        }
        readyAnchor = file
    }

    // What dragging a file takes: every picked file, oldest first so they arrive in the order they were made, if it's one
    // of them, or else just it.
    func readyToDrag(_ file: URL) -> [URL] {
        readyPicks.contains(file) ? readyFiles.filter { readyPicks.contains($0) } : [file]
    }

    // As the Finder copies files, and a lone screenshot as a picture too, for a page that takes a paste.
    func copyReady(_ files: [URL], to pasteboard: NSPasteboard = .general) {
        pasteboard.clearContents()
        pasteboard.writeObjects(files.map { file in
            let item = NSPasteboardItem()
            item.setString(file.absoluteString, forType: .fileURL)
            if files.count == 1, Self.isImage(file), let data = try? Data(contentsOf: file) {
                item.setData(data, forType: .png)
            }
            return item
        })
    }

    // Each file goes from the tray, Single Recording's list and the bar at once. One that's also a clip stays, so the clip
    // list never loses its file.
    func trashSaved(_ files: [URL]) {
        let clipFiles = Set(clips.map(\.url.standardizedFileURL)).union(clipsInUse.map(\.standardizedFileURL))
        var trashed: [URL] = [], kept: [URL] = []
        var failure: Error?
        for file in files.map(\.standardizedFileURL) {
            if clipFiles.contains(file) {
                kept.append(file)
                continue
            }
            do {
                _ = try moveToTrash(file)
                log("Moved “\(file.lastPathComponent)” to the Trash")
                trashed.append(file)
            } catch {
                kept.append(file)
                failure = failure ?? error
            }
        }
        forgetTrashed(trashed)
        guard !kept.isEmpty else { return }
        let names = kept.map { "“\($0.lastPathComponent)”" }.formatted(.list(type: .and))
        let reason = switch (failure, kept.count) {
        case let (failure?, 1): ": \(failure.localizedDescription)"
        case (nil, 1): ", since it's also a clip."
        case (nil, _): ", since they're also clips."
        default: "."
        }
        warning = "Couldn't move \(names) to the Trash\(reason)"
    }

    private func forgetTrashed(_ files: [URL]) {
        guard !files.isEmpty else { return }
        let gone = Set(files)
        recentVideos.removeAll { gone.contains($0.url) }
        librarySelection.subtract(gone)
        sessionOutputs.removeAll { gone.contains($0) }
        files.forEach { videoThumbnails[$0] = nil }
        if let output = singleExport?.output.standardizedFileURL, gone.contains(output) {
            singleExport = nil
        }
        if case let .done(output, _, _) = state, gone.contains(output.standardizedFileURL) {
            state = .idle
        }
        removeReady(files)
        refreshRecentVideos()
    }

    // The editor's Save, Copy and Delete, which put the screenshot in the tray or take it out.
    func save(_ shot: Screenshot) throws {
        if let file = try shot.save(in: screenshotsFolder) {
            addReady(file)
        }
    }

    // False while a search is still running.
    func copy(_ shot: Screenshot, to pasteboard: NSPasteboard = .general) throws -> Bool {
        guard try shot.copy(savingIn: screenshotsFolder, to: pasteboard) else { return false }
        if let file = shot.savedFile {
            addReady(file)
        }
        return true
    }

    func delete(_ shot: Screenshot) throws {
        let file = shot.savedFile
        try shot.delete(using: moveToTrash)
        if let file {
            removeReady([file])
        }
    }
}
