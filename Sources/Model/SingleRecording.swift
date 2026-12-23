import AVFoundation
import AppKit
import Quartz

// A saved video or screenshot in the list.
struct RecentVideo: Identifiable, Equatable {
    var url: URL
    let date: Date
    let bytes: Int64
    var duration: Double?
    // A screenshot's size in pixels.
    var pixels: CGSize?
    // Says which recording it was made from, without reading the disk again.
    var stamp: FileStamp? = nil

    var id: URL { url }
    var isScreenshot: Bool { url.pathExtension.lowercased() == "png" }
}

// The list of everything made, newest first. A recording made from it is compressed on its own as soon as it stops,
// without a save panel.
extension StitchModel {
    static let recentVideoLimit = 60

    // The session's saved files, wherever they are, and the newest MP4s and PNGs in the recordings and screenshots
    // folders, each once, newest first.
    var library: [RecentVideo] {
        var seen = Set<URL>()
        return (ready + recentVideos).filter { seen.insert($0.url).inserted }.sorted { $0.date > $1.date }
    }

    // Videos waiting or being saved, newest first, after any that failed and haven't been dismissed.
    var libraryExports: [Export] {
        let failed = exports.filter { if case .failed = $0.status { !$0.isDismissed } else { false } }
        return failed.reversed() + exports.filter(\.isActive).reversed()
    }

    // In list order.
    var selectedFiles: [URL] { library.map(\.url).filter { librarySelection.contains($0) } }

    // What a button or the menu on a file acts on: every selected file in list order if it's one of them, or else just it.
    func libraryTargets(_ file: URL) -> [URL] {
        librarySelection.contains(file) ? selectedFiles : [file]
    }

    // Dragged files arrive oldest first, in the order they were made.
    func libraryToDrag(_ file: URL) -> [URL] {
        libraryTargets(file).reversed()
    }

    func previewLibrary(_ file: URL) {
        quickLookFiles = libraryTargets(file)
        showQuickLook()
    }

    // Space closes Quick Look, or opens it on the selected files. With nothing selected, it starts at the newest file.
    @discardableResult
    func toggleLibraryQuickLook() -> Bool {
        if QLPreviewPanel.sharedPreviewPanelExists(), QLPreviewPanel.shared().isVisible {
            QLPreviewPanel.shared().orderOut(nil)
            return true
        }
        return previewLibrarySelection()
    }

    func previewLibrarySelection() -> Bool {
        let files = library.map(\.url)
        guard let first = files.first else { return false }
        if librarySelection.isDisjoint(with: files) {
            librarySelection = [first]
        }
        quickLookFiles = files.filter { librarySelection.contains($0) }
        showQuickLook()
        return true
    }

    // ↑ and ↓ while Quick Look shows one file.
    func moveLibrarySelection(by offset: Int) {
        let files = library.map(\.url)
        guard let current = files.firstIndex(where: { librarySelection.contains($0) }) else { return }
        let next = files[min(max(current + offset, 0), files.count - 1)]
        librarySelection = [next]
        quickLookFiles = [next]
        if QLPreviewPanel.sharedPreviewPanelExists(), QLPreviewPanel.shared().isVisible {
            QLPreviewPanel.shared().reloadData()
        }
    }

    // Remove from List only takes a file out of the session, so it's offered for files outside the two folders, which
    // would otherwise stay listed.
    func canRemoveFromLibrary(_ file: URL) -> Bool {
        readyFiles.contains(file.standardizedFileURL) && isOutsideFolders(file)
    }

    func isOutsideFolders(_ file: URL) -> Bool {
        let folder = file.deletingLastPathComponent().standardizedFileURL
        return folder != recordingsFolder.standardizedFileURL && folder != screenshotsFolder.standardizedFileURL
    }

    // Called with each recording as it stops. The recording becomes an export of its own, saved beside it as an MP4.
    // Searching one again passes the MP4 to replace and the text that covers.
    func compressRecording(_ url: URL, replacing video: URL? = nil, covering covered: [String] = []) {
        guard let tools else { return }
        let original = FileStamp(of: url)
        originalsBeingRead.insert(url)
        Task {
            defer { originalsBeingRead.remove(url) }
            guard let clip = await Prober.probeAll([url], ffprobe: tools.ffprobe).first?.1 else {
                warning = "Couldn't read the recording “\(url.lastPathComponent)”. It's in \(displayPath(url.deletingLastPathComponent()))."
                return
            }
            let active = activeHiddenText
            let texts = active + covered.filter { !active.contains($0) }
            let export = Export(output: video ?? singleOutput(for: url), items: [.clip(clip)], size: outputSize, quality: quality,
                                texts: texts, joins: false, session: sessionNumber, isSingle: true, keepsOriginal: keepsOriginals,
                                original: original, replaces: video.flatMap(FileStamp.init(of:)), opensOnDog: opensOnDog)
            exports.append(export)
            // Canceling one searched again loses nothing, so the list has nothing to say of it.
            if video == nil { singleExport = export }
            warning = nil
            log("Queued “\(export.name)”: \(formatDuration(clip.duration))"
                + (texts.isEmpty ? "" : ", redacting \(texts.count == 1 ? "1 text" : "\(texts.count) texts")"))
            export.picture = await Self.thumbnail(of: url, duration: clip.duration)
            startNextExport()
        }
    }

    func singleOutput(for recording: URL) -> URL {
        freeOutput(named: recording.deletingPathExtension().lastPathComponent, in: recording.deletingLastPathComponent())
    }

    // Only a saved export starts its recording's week. A failed or cancelled one leaves it for good, so the take isn't lost.
    func finishSingle(_ export: Export) {
        keepOriginal(of: export)
        if export.session == sessionNumber {
            addReady(export.output)
        }
    }

    // The newest MP4s in the recordings folder and PNGs in the screenshots folder, except any still being saved for the
    // first time.
    func refreshRecentVideos() {
        let folder = recordingsFolder, screenshots = screenshotsFolder
        let skipped = Set(exports.filter { $0.isActive && $0.replaces == nil }.map(\.output.standardizedFileURL))
        recentRefreshes += 1
        let refresh = recentRefreshes
        Task {
            let found = await Task.detached { Self.videos(in: folder, screenshots: screenshots) }.value
            guard refresh == recentRefreshes else { return }
            let videos = found.filter { !skipped.contains($0.url) }.prefix(Self.recentVideoLimit)
            let known = Dictionary((recentVideos + ready).map { ($0.url, $0) }, uniquingKeysWith: { first, _ in first })
            recentVideos = videos.map { video in
                var video = video
                if let old = known[video.url], old.bytes == video.bytes {
                    video.duration = old.duration
                    video.pixels = old.pixels
                }
                return video
            }
            refreshShownOriginals()
            await loadDetails(of: recentVideos, into: \.recentVideos)
        }
    }

    // Fills in each file's thumbnail, and its size in pixels or its length, where they're missing.
    func loadDetails(of files: [RecentVideo], into list: ReferenceWritableKeyPath<StitchModel, [RecentVideo]>) async {
        for file in files where file.isScreenshot && (file.pixels == nil || videoThumbnails[file.url] == nil) {
            let (thumbnail, pixels) = await Task.detached { Self.screenshotThumbnail(of: file.url) }.value
            if let index = self[keyPath: list].firstIndex(where: { $0.url == file.url }) {
                self[keyPath: list][index].pixels = pixels
            }
            videoThumbnails[file.url] = thumbnail
        }
        for file in files where !file.isScreenshot && (file.duration == nil || videoThumbnails[file.url] == nil) {
            let duration = try? await AVURLAsset(url: file.url).load(.duration).seconds
            if let index = self[keyPath: list].firstIndex(where: { $0.url == file.url }) {
                self[keyPath: list][index].duration = duration
            }
            if videoThumbnails[file.url] == nil {
                videoThumbnails[file.url] = await Self.thumbnail(of: file.url, duration: duration ?? 0)
            }
        }
    }

    nonisolated static func videos(in folder: URL, screenshots: URL) -> [RecentVideo] {
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        let files = { (folder: URL, type: String) in
            ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys, options: .skipsHiddenFiles)) ?? [])
                .filter { $0.pathExtension.lowercased() == type }
        }
        return (files(folder, "mp4") + files(screenshots, "png")).compactMap { url in
            guard let values = try? url.resourceValues(forKeys: Set(keys)), let date = values.contentModificationDate else { return nil }
            return RecentVideo(url: url.standardizedFileURL, date: date, bytes: Int64(values.fileSize ?? 0), stamp: FileStamp(of: url))
        }
        .sorted { $0.date > $1.date }
    }

    nonisolated static func screenshotThumbnail(of url: URL) -> (NSImage?, CGSize?) {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return (nil, nil) }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let pixels = (properties?[kCGImagePropertyPixelWidth] as? Int).flatMap { width in
            (properties?[kCGImagePropertyPixelHeight] as? Int).map { CGSize(width: width, height: $0) }
        }
        let options = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 320] as CFDictionary
        let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options).map { NSImage(cgImage: $0, size: .zero) }
        return (thumbnail, pixels)
    }
}
