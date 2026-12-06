import AVFoundation
import AppKit

// A saved video or screenshot, in the tray or among Single Recording's earlier ones.
struct RecentVideo: Identifiable, Equatable {
    let url: URL
    let date: Date
    let bytes: Int64
    var duration: Double?
    // A screenshot's size in pixels.
    var pixels: CGSize?

    var id: URL { url }
    var isScreenshot: Bool { url.pathExtension.lowercased() == "png" }
}

// Single Recording: each recording is compressed on its own as soon as it stops, without the clip list or a save panel.
extension StitchModel {
    static let recentVideoLimit = 20

    // Called with each recording as it stops. The recording becomes an export of its own, saved beside it as an MP4.
    func compressRecording(_ url: URL) {
        guard let tools else { return }
        Task {
            guard let clip = await Prober.probeAll([url], ffprobe: tools.ffprobe).first?.1 else {
                warning = "Couldn't read the recording “\(url.lastPathComponent)”. It's in \(displayPath(url.deletingLastPathComponent()))."
                return
            }
            let texts = activeHiddenText
            let export = Export(output: singleOutput(for: url), items: [.clip(clip)], size: outputSize, quality: quality,
                                texts: texts, joins: false, session: sessionNumber, isSingle: true, keepsOriginal: keepsOriginals,
                                opensOnDog: opensOnDog)
            exports.append(export)
            singleExport = export
            warning = nil
            log("Queued “\(export.name)”: \(formatDuration(clip.duration))"
                + (texts.isEmpty ? "" : ", redacting \(texts.count == 1 ? "1 text" : "\(texts.count) texts")"))
            videoThumbnails[url] = await Self.thumbnail(of: url, duration: clip.duration)
            startNextExport()
        }
    }

    // The recording's name with .mp4, numbered if that's taken by a file or a video still being saved.
    func singleOutput(for recording: URL) -> URL {
        let folder = recording.deletingLastPathComponent()
        let name = recording.deletingPathExtension().lastPathComponent
        let taken = Set(exports.filter(\.isActive).map(\.output.standardizedFileURL))
        var number = 1
        while true {
            let output = folder.appendingPathComponent(number == 1 ? "\(name).mp4" : "\(name) \(number).mp4").standardizedFileURL
            if !taken.contains(output), !FileManager.default.fileExists(atPath: output.path) {
                return output
            }
            number += 1
        }
    }

    // Only a saved export deletes its recording. A failed or cancelled one leaves it, so the take isn't lost.
    func finishSingle(_ export: Export) {
        if !export.keepsOriginal, let recording = export.clips.first?.url {
            do {
                try FileManager.default.removeItem(at: recording)
                log("Deleted the recording “\(recording.lastPathComponent)”")
            } catch {
                log("Couldn't delete the recording “\(recording.lastPathComponent)”: \(error.localizedDescription)")
            }
        }
        if export.session == sessionNumber {
            addReady(export.output)
        }
        NSApp?.requestUserAttention(.informationalRequest)
        Task {
            videoThumbnails[export.output] = await Self.thumbnail(of: export.output, duration: export.duration)
            refreshRecentVideos()
        }
    }

    // Moves a recent video or screenshot, or the saved card's video, to the Trash, where it can be put back. Its row
    // or tile goes at once, and the card goes if it showed the file.
    func trashRecent(_ url: URL) {
        let url = url.standardizedFileURL
        do {
            _ = try moveToTrash(url)
            log("Moved “\(url.lastPathComponent)” to the Trash")
        } catch {
            warning = "Couldn't move “\(url.lastPathComponent)” to the Trash: \(error.localizedDescription)"
            return
        }
        recentVideos.removeAll { $0.url == url }
        removeReady([url])
        videoThumbnails[url] = nil
        if singleExport?.output.standardizedFileURL == url {
            singleExport = nil
        }
        refreshRecentVideos()
    }

    func checkHiddenText(in export: Export) {
        guard let record = export.record else { return }
        let review = HiddenTextReview(video: export.output, record: record)
        hiddenTextReview = review
        review.step(1)
    }

    // The newest MP4s in the recordings folder and PNGs in the screenshots folder, except any still being saved, the one
    // shown above the list, and the tray's.
    func refreshRecentVideos() {
        let folder = recordingsFolder, screenshots = screenshotsFolder
        let skipped = Set(exports.filter { $0.isActive || $0 === singleExport }.map(\.output.standardizedFileURL) + readyFiles)
        recentRefreshes += 1
        let refresh = recentRefreshes
        Task {
            let found = await Task.detached { Self.videos(in: folder, screenshots: screenshots) }.value
            guard refresh == recentRefreshes else { return }
            let videos = found.filter { !skipped.contains($0.url) }.prefix(Self.recentVideoLimit)
            let known = Dictionary(recentVideos.map { ($0.url, $0) }, uniquingKeysWith: { first, _ in first })
            recentVideos = videos.map { video in
                var video = video
                if let old = known[video.url], old.bytes == video.bytes {
                    video.duration = old.duration
                    video.pixels = old.pixels
                }
                return video
            }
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
            return RecentVideo(url: url.standardizedFileURL, date: date, bytes: Int64(values.fileSize ?? 0))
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
