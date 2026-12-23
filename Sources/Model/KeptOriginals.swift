import AppKit

// What a file was when it was written down, so another that has taken its name since is never taken for it.
struct FileStamp: Codable, Equatable {
    let number: UInt64
    let made: Int
    let modified: Int
    let bytes: Int64

    // Nil for anything but a plain file, such as a link, or when nothing is there.
    init?(of file: URL) {
        var info = stat()
        guard lstat(file.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        let nanoseconds = { (time: timespec) in time.tv_sec * 1_000_000_000 + time.tv_nsec }
        number = info.st_ino
        made = nanoseconds(info.st_birthtimespec)
        modified = nanoseconds(info.st_mtimespec)
        bytes = info.st_size
    }

    // Still true once it's renamed or moved on its drive.
    func isSameFile(as other: FileStamp) -> Bool {
        number == other.number && made == other.made
    }

    var madeDate: Date { Date(timeIntervalSince1970: Double(made) / 1_000_000_000) }
    // For a recording, when it stopped.
    var modifiedDate: Date { Date(timeIntervalSince1970: Double(modified) / 1_000_000_000) }
}

// The recording an MP4 was made from. Only a file written down here is ever deleted, and only while it's as it was.
struct KeptOriginal: Codable, Equatable {
    static let week: TimeInterval = 7 * 24 * 3600
    // How long one that isn't there is remembered. It may be in the Trash, or on a drive that isn't connected.
    static let memory: TimeInterval = 90 * 24 * 3600

    let file: URL
    let stamp: FileStamp
    let video: FileStamp
    // The text the MP4 covers, which the original shows.
    let texts: [String]
    let saved: Date
    // Nil keeps it for good.
    var deleteAfter: Date?
    // Set once a video saved from the stitch has used it, or its MP4. Optional, so older files still load.
    var isStitched: Bool? = nil

    var isThere: Bool { FileStamp(of: file) == stamp }

    // A video's size and its original's, as its row says them, then shorter ways for when there's no room. "Compressed"
    // goes first, since the sizes nearly say it, then how long the original is kept.
    func sizes(video: Int64, forGood: Bool, now: Date = Date()) -> [String] {
        let small = formatBytes(video), large = "Original \(formatBytes(stamp.bytes))", kept = kept(forGood: forGood, now: now)
        return ["Compressed \(small) · \(large), \(kept)", "\(small) · \(large), \(kept)", "\(small) · \(large)"]
    }

    // "kept until Dec 30", or "kept until 3:40 PM" on its last day.
    private func kept(forGood: Bool, now: Date) -> String {
        guard !forGood, let deleteAfter else { return "kept for good" }
        guard deleteAfter > now else { return "kept while in use" }
        let isToday = Calendar.current.isDate(deleteAfter, inSameDayAs: now)
        return "kept until " + (isToday ? deleteAfter.formatted(date: .omitted, time: .shortened)
            : deleteAfter.formatted(.dateTime.month(.abbreviated).day()))
    }
}

extension StitchModel {
    // Beside the session's file, so tests that keep no session write nothing here either.
    private var originalsFile: URL? {
        sessionFile?.deletingLastPathComponent().appendingPathComponent("originals.json")
    }

    func loadOriginals() {
        guard let originalsFile, let data = try? Data(contentsOf: originalsFile),
              let saved = try? JSONDecoder().decode([KeptOriginal].self, from: data) else { return }
        originals = saved
        refreshShownOriginals()
    }

    private func saveOriginals() {
        guard let originalsFile else { return }
        do {
            try FileManager.default.createDirectory(at: originalsFile.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(originals).write(to: originalsFile, options: .atomic)
        } catch {
            log("Couldn't write down which originals to delete: \(error.localizedDescription)")
        }
    }

    // Writes the recording down once its MP4 is saved. One changed since it was recorded isn't the app's to delete.
    func keepOriginal(of export: Export) {
        guard let recording = export.clips.first?.url.standardizedFileURL else { return }
        guard let stamp = export.original, FileStamp(of: recording) == stamp, let video = FileStamp(of: export.output) else {
            log("Left “\(recording.lastPathComponent)” alone, since it's changed or gone since it was recorded")
            return
        }
        let missing = Set(export.record?.missing ?? [])
        let old = originals.first { $0.file == recording }
        let forGood = export.keepsOriginal || (old != nil && old?.deleteAfter == nil)
        let now = Date()
        originals.removeAll { $0.file == recording }
        originals.append(KeptOriginal(file: recording, stamp: stamp, video: video, texts: export.texts.filter { !missing.contains($0) },
                                      saved: now, deleteAfter: forGood ? nil : now.addingTimeInterval(KeptOriginal.week),
                                      isStitched: old?.stamp == stamp ? old?.isStitched : nil))
        saveOriginals()
        refreshShownOriginals()
        log("Kept the original “\(recording.lastPathComponent)”\(forGood ? "" : " for a week")")
    }

    // Called once a video from the stitch is saved, so its recordings aren't offered again.
    func markStitched(_ export: Export) {
        let files = export.clips.map(\.url), stamps = files.compactMap(FileStamp.init(of:))
        let before = originals
        for index in originals.indices where files.contains(originals[index].file)
            || stamps.contains(where: originals[index].video.isSameFile) {
            originals[index].isStitched = true
        }
        if originals != before { saveOriginals() }
    }

    // An MP4 only says when it was compressed, which would put it after takes recorded later.
    func datedAsRecorded(_ clip: Clip) -> Clip {
        guard !originals.isEmpty, let stamp = FileStamp(of: clip.url),
              let original = originals.first(where: { $0.video.isSameFile(as: stamp) }) else { return clip }
        var clip = clip
        clip.date = original.stamp.madeDate
        return clip
    }

    private func original(of video: URL) -> KeptOriginal? {
        Self.original(of: video, in: originals)
    }

    private nonisolated static func original(of video: URL, in originals: [KeptOriginal]) -> KeptOriginal? {
        guard !originals.isEmpty, let stamp = FileStamp(of: video) else { return nil }
        return originals.first { $0.video.isSameFile(as: stamp) && $0.isThere }
    }

    // Finds the listed videos' originals, for the rows to say. It runs when the list is read again or an original is
    // kept or deleted, so drawing a row never reads the disk.
    func refreshShownOriginals() {
        shownOriginalRefreshes += 1
        let refresh = shownOriginalRefreshes, originals = originals
        let videos = library.filter { !$0.isScreenshot }.map(\.url)
        Task {
            let found = await Task.detached {
                Dictionary(videos.compactMap { video in Self.original(of: video, in: originals).map { (video, $0) } },
                           uniquingKeysWith: { first, _ in first })
            }.value
            guard refresh == shownOriginalRefreshes, found != shownOriginals else { return }
            shownOriginals = found
        }
    }

    // The recording a video in the list was made from, while it's still there.
    func keptOriginal(of video: URL) -> URL? {
        original(of: video)?.file
    }

    // At launch once the session is back, then as each week ends, and every hour for any that were in use.
    func startDeletingOldOriginals() {
        deleteOldOriginals()
        originalsTimer?.invalidate()
        originalsTimer = Timer.scheduledTimer(withTimeInterval: untilNextOriginalEnds(), repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.startDeletingOldOriginals() }
        }
    }

    func untilNextOriginalEnds(now: Date = Date()) -> TimeInterval {
        let next = originals.compactMap(\.deleteAfter).filter { $0 > now }.min()
        return min(max(next?.timeIntervalSince(now) ?? 3600, 1), 3600)
    }

    // An original still in use when its week ends goes the first time this finds it free.
    func deleteOldOriginals(now: Date = Date()) {
        guard !isRestoring, !originals.isEmpty else { return }
        let inUse = filesInUse.compactMap(FileStamp.init(of:))
        var left: [KeptOriginal] = []
        for var original in originals {
            let isOver = original.deleteAfter.map { $0 <= now } ?? false
            if !original.isThere {
                if now.timeIntervalSince(original.saved) < KeptOriginal.memory { left.append(original) }
            } else if !isOver || inUse.contains(where: original.stamp.isSameFile) {
                left.append(original)
            } else if keepsOriginals {
                original.deleteAfter = nil
                left.append(original)
            } else {
                do {
                    try FileManager.default.removeItem(at: original.file)
                    log("Deleted the original “\(original.file.lastPathComponent)” after a week")
                } catch {
                    log("Couldn't delete the original “\(original.file.lastPathComponent)”: \(error.localizedDescription)")
                    left.append(original)
                }
            }
        }
        guard left != originals else { return }
        originals = left
        saveOriginals()
        refreshShownOriginals()
    }

    // The saved session's clips count too, since without FFmpeg they aren't brought back.
    private var filesInUse: Set<URL> {
        let saved: [URL] = sessionFile.flatMap(SavedSession.load)?.items.compactMap { if case let .clip(url) = $0 { url } else { nil } } ?? []
        return stitchFiles.union(saved).union(clipsInUse).union(textSearches.filter(\.value.isBusy).keys).union(originalsBeingRead)
    }

    // MARK: Using them

    // The originals of the files a menu is for, read from the disk as it opens, and whether any goes with a video that
    // was to redact something. The original's own record says so too, since a cleared session forgets.
    func originalsToOffer(for files: [URL]) -> (originals: [KeptOriginal], isUnredacted: Bool) {
        let found = files.compactMap { file in original(of: file).map { (file: file, original: $0) } }
        return (found.map(\.original), found.contains { !$0.original.texts.isEmpty || hiddenRecord(for: $0.file)?.isEmpty == false })
    }

    // Counted when several files are picked, since not all of them may have one.
    static func showOriginalsTitle(_ count: Int, of files: Int) -> String {
        files == 1 ? "Show Original in Finder" : count == 1 ? "Show 1 Original in Finder" : "Show \(count) Originals in Finder"
    }

    static func copyOriginalsTitle(_ count: Int, of files: Int, isUnredacted: Bool) -> String {
        let name = (isUnredacted ? "Unredacted " : "") + (count == 1 ? "Original" : "Originals")
        return files == 1 ? "Copy \(name)" : "Copy \(count) \(name)"
    }

    func showOriginals(_ originals: [KeptOriginal]) {
        let files = stillThere(originals)
        if !files.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(files) }
    }

    func copyOriginals(_ originals: [KeptOriginal], to pasteboard: NSPasteboard = .general) {
        let files = stillThere(originals)
        if !files.isEmpty { copyReady(files, to: pasteboard) }
    }

    // One can go while the menu is open.
    private func stillThere(_ originals: [KeptOriginal]) -> [URL] {
        let files = originals.filter(\.isThere).map(\.file)
        if files.count < originals.count {
            warning = originals.count == 1 ? "Couldn't find the original. It may have been moved, changed or deleted."
                : "Couldn't find \(originals.count - files.count) of the \(originals.count) originals. "
                    + "They may have been moved, changed or deleted."
            refreshShownOriginals()
        }
        return files
    }

    // Stitches videos from the list from their originals. A video whose text Redact Text no longer covers goes in as it
    // is, with its boxes, since its original would show that text.
    func stitchFromList(_ videos: [URL]) {
        let covered = Set(activeHiddenText)
        let sources = videos.map { video in
            original(of: video).flatMap { covered.isSuperset(of: $0.texts) ? $0.file : nil } ?? video
        }
        sessionRecordings.formUnion(sources.filter { !videos.contains($0) })
        stitch(sources)
    }

    func canSearchAgain(_ video: URL) -> Bool {
        guard let original = original(of: video) else { return false }
        return !(activeHiddenText.isEmpty && original.texts.isEmpty) && !clips.contains { $0.url == video }
            && !clipsInUse.contains(original.file) && !originalsBeingRead.contains(original.file)
    }

    // Makes the MP4s again from their originals, searched afresh. Each new one also covers what the old one did, so text
    // since taken off the list doesn't come back into view.
    func searchAgain(in videos: [URL]) {
        for video in videos where canSearchAgain(video) {
            guard let original = original(of: video) else { continue }
            search(for: original.file).forget()
            compressRecording(original.file, replacing: video, covering: original.texts)
        }
    }

    // A recording and its original go to the Trash together, or both stay. An original the stitch or an export still
    // needs is left.
    func trashWithOriginal(_ file: URL) throws -> (inTrash: URL?, original: (file: URL, inTrash: URL?)?) {
        guard let original = keptOriginal(of: file), !clipsInUse.contains(original), !clips.contains(where: { $0.url == original }) else {
            return (try moveToTrash(file), nil)
        }
        let place = try moveToTrash(original)
        do {
            return (try moveToTrash(file), (original, place))
        } catch {
            if let place { try? SafeFile.move(place, to: original) }
            throw error
        }
    }
}
