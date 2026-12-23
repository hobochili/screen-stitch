import AppKit

// The video saved last. The list marks it until another is saved or its file goes.
struct JustSaved: Equatable {
    var file: URL
    let bytes: Int64
    let clipCount: Int
    // Made on the Stitch page, whose toolbar drops it down.
    var isStitched = true
}

// A file in the list whose name is being typed.
struct Renaming: Equatable {
    let file: URL
    var name: String
}

enum SafeFile {
    // Unlike FileManager's fileExists, true for a link to nowhere too, since its name is taken.
    static func exists(_ file: URL) -> Bool {
        var info = stat()
        return lstat(file.path, &info) == 0
    }

    // Never replaces a file, even one made since the name was last checked.
    static func move(_ file: URL, to destination: URL) throws {
        guard renamex_np(file.path, destination.path, UInt32(RENAME_EXCL)) != 0 else { return }
        switch errno {
        case EEXIST: throw CocoaError(.fileWriteFileExists)
        // Some network and external drives can't rename that way.
        case ENOTSUP, EINVAL: try FileManager.default.moveItem(at: file, to: destination)
        case let code: throw NSError(domain: NSPOSIXErrorDomain, code: Int(code))
        }
    }
}

extension StitchModel {
    private nonisolated static let unfinishedPrefix = ".screen-stitch-saving-"

    // Where a video is written until it's whole: hidden, so neither the Finder nor the list shows it, and in the folder
    // it's going to, so moving it into place is one step.
    static func unfinishedFile(for output: URL) -> URL {
        output.deletingLastPathComponent().appendingPathComponent("\(unfinishedPrefix)\(UUID().uuidString).mp4")
    }

    // Left behind when Screen Stitch is force quit or crashes. A recent one may be another copy's, still being written.
    nonisolated static func removeUnfinishedVideos(in folder: URL, olderThan age: TimeInterval = 24 * 3600) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        for name in names where name.hasPrefix(unfinishedPrefix) {
            let file = folder.appendingPathComponent(name)
            let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantFuture
            if modified < Date().addingTimeInterval(-age) {
                try? FileManager.default.removeItem(at: file)
            }
        }
    }

    // The name as an MP4 in the folder, numbered if that's taken by a file or a video still being saved.
    func freeOutput(named name: String, in folder: URL) -> URL {
        let taken = Set(exports.filter(\.isActive).map { $0.output.standardizedFileURL.path.lowercased() })
        var number = 1
        while true {
            let output = folder.standardizedFileURL.appendingPathComponent(number == 1 ? "\(name).mp4" : "\(name) \(number).mp4")
            if !taken.contains(output.path.lowercased()), !SafeFile.exists(output) {
                return output
            }
            number += 1
        }
    }

    // Combine's button. The video goes beside the recordings, named for when it was made.
    func combine(compressing: Bool = true) {
        guard !clips.isEmpty else { return }
        do {
            try FileManager.default.createDirectory(at: recordingsFolder, withIntermediateDirectories: true)
        } catch {
            state = .failed("Couldn't save to \(displayPath(recordingsFolder)): \(error.localizedDescription)")
            return
        }
        let name = "\(clips.count == 1 ? "Compressed" : "Stitched") \(Recorder.fileDate.string(from: Date()))"
        encode(to: freeOutput(named: name, in: recordingsFolder), compressing: compressing)
    }

    // Marks the video in the list and drops it down on the Stitch page. An open sheet hides both, so a notice over it says
    // that it's saved.
    func announce(_ export: Export, bytes: Int64) {
        let file = export.output.standardizedFileURL
        justSaved = JustSaved(file: file, bytes: bytes, clipCount: export.clips.count,
                              isStitched: !export.isSingle)
        let highlight = UUID()
        savedHighlight = highlight
        showsSavedNotice = hasOpenSheet
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
            if self?.justSaved?.file == file { self?.showsSavedNotice = false }
        }
        if !library.contains(where: { $0.url == file }) {
            recentVideos.insert(RecentVideo(url: file, date: Date(), bytes: bytes, duration: export.duration, stamp: FileStamp(of: file)), at: 0)
        }
        // The saving row's picture, until the video's own, with its boxes, is read.
        videoThumbnails[file] = export.picture
        Task {
            if let picture = await Self.thumbnail(of: file, duration: export.duration), SafeFile.exists(file) {
                videoThumbnails[file] = picture
            }
        }
        refreshRecentVideos()
        if !export.isSingle, page == .stitch { offerStitched() }
    }

    // Videos being saved from the stitch, newest first, after any that failed.
    var stitchedExports: [Export] { libraryExports.filter { !$0.isSingle } }

    // The stitched videos that are still there, newest first.
    var stitchedFiles: [RecentVideo] {
        let known = Dictionary(library.map { ($0.url, $0) }, uniquingKeysWith: { first, _ in first })
        return stitchedVideos.reversed().lazy.compactMap { url in
            if let file = known[url] { return file }
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
                  let date = attributes[.modificationDate] as? Date else { return nil }
            return RecentVideo(url: url, date: date, bytes: (attributes[.size] as? NSNumber)?.int64Value ?? 0)
        }
    }

    // Whether the toolbar has the drop-down. The list shows the same videos, so only the stitch needs it.
    var offersStitched: Bool { page == .stitch && (!stitchedExports.isEmpty || !stitchedFiles.isEmpty) }

    // Drops the stitched videos down with the new one at the top, unless that would interrupt something.
    func offerStitched() {
        guard !hasOpenSheet, !recording.isRecording, !(NSApp?.keyWindow?.firstResponder is NSText) else { return }
        if NSApp?.isActive == false {
            opensStitchedWhenActive = true
        } else {
            showsStitched = true
        }
    }

    // After the click that brought the app forward, which would close it again.
    func openStitchedIfWaiting() {
        guard opensStitchedWhenActive else { return }
        opensStitchedWhenActive = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self, page == .stitch else { return }
            offerStitched()
        }
    }

    // Empties the drop-down. The files stay where they are, and in the list.
    func clearStitched() {
        stitchedExports.filter { !$0.isActive }.forEach(dismiss)
        stitchedVideos = []
    }

    var hasOpenSheet: Bool {
        redactingClip != nil || showsHideTextList || hiddenTextReview != nil || recording.state == .picking
    }

    // Following stops if Draw Redactions closes, which would leave a box where it was drawn, and where a recording goes
    // follows the page.
    var canShowSaved: Bool {
        following.isEmpty && (!recording.isRecording || recording.state == .picking)
    }

    func showSaved() {
        guard let justSaved, canShowSaved else { return }
        showsSavedNotice = false
        if redactingClip != nil { closeRedactions() }
        showsHideTextList = false
        opensHideTextListAfterReview = false
        if hiddenTextReview != nil { closeHiddenTextReview() }
        if recording.state == .picking { recording.cancelRecording() }
        page = justSaved.isStitched ? .stitch : .library
        savedHighlight = UUID()
        guard justSaved.isStitched else { return }
        // A popover can't open until the sheet has gone.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in self?.showsStitched = true }
    }

    // Takes a failed export's row out of the list, and the stitch's message about it.
    func dismiss(_ export: Export) {
        export.isDismissed = true
        if case let .failed(message) = export.status, state == .failed(message) {
            state = .idle
        }
    }

    // MARK: Renaming

    func startRenaming(_ file: URL) {
        renaming = Renaming(file: file, name: file.deletingPathExtension().lastPathComponent)
    }

    // A taken name keeps the field open, to type another.
    func finishRenaming() {
        guard let renaming else { return }
        warning = nil
        guard let name = Self.fileName(from: renaming.name, for: renaming.file), name != renaming.file.lastPathComponent else {
            self.renaming = nil
            return
        }
        let old = renaming.file.lastPathComponent
        do {
            if clips.contains(where: { $0.url.standardizedFileURL == renaming.file }) || clipsInUse.contains(renaming.file) {
                warning = "Couldn't rename “\(old)”, since it's also a clip."
            } else {
                try rename(renaming.file, to: name)
            }
            self.renaming = nil
        } catch CocoaError.fileWriteFileExists {
            warning = "There's already a file named “\(name)” in that folder. Choose a different name."
        } catch {
            warning = "Couldn't rename “\(old)”: \(error.localizedDescription)"
            self.renaming = nil
        }
    }

    // What was typed as a file name with the file's own extension. A name can't hold a slash or colon, and a dot in front
    // would hide the file.
    static func fileName(from typed: String, for file: URL) -> String? {
        let suffix = "." + file.pathExtension
        var name = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.lowercased().hasSuffix(suffix.lowercased()) {
            name.removeLast(suffix.count)
        }
        name = name.replacingOccurrences(of: "[/:\\n]", with: "-", options: .regularExpression)
        name = String(name.drop { $0 == "." || $0 == " " }).trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? nil : name + suffix
    }

    // Everything kept by the file's path moves to its new one.
    private func rename(_ file: URL, to name: String) throws {
        let new = file.deletingLastPathComponent().appendingPathComponent(name)
        ignoreWhileWatching(new)
        try SafeFile.move(file, to: new)
        log("Renamed “\(file.lastPathComponent)” to “\(name)”")
        let moved = { (url: URL) in url == file ? new : url }
        videoThumbnails[new] = videoThumbnails.removeValue(forKey: file)
        hiddenRecords[new] = hiddenRecords.removeValue(forKey: file)
        shownOriginals[new] = shownOriginals.removeValue(forKey: file)
        checkedVideos = Set(checkedVideos.map(moved))
        librarySelection = Set(librarySelection.map(moved))
        quickLookFiles = quickLookFiles?.map(moved)
        for export in exports + [singleExport].compactMap({ $0 }) where export.output.standardizedFileURL == file {
            export.output = new
        }
        if justSaved?.file == file {
            justSaved?.file = new
        }
        if case let .done(output, outputBytes, inputBytes) = state, output.standardizedFileURL == file {
            state = .done(output: new, outputBytes: outputBytes, inputBytes: inputBytes)
        }
        for list in [\StitchModel.ready, \.recentVideos] {
            if let index = self[keyPath: list].firstIndex(where: { $0.url == file }) {
                self[keyPath: list][index].url = new
            }
        }
        sessionOutputs = sessionOutputs.map(moved)
        readyFiles = readyFiles.map(moved)
        stitchedVideos = stitchedVideos.map(moved)
        refreshRecentVideos()
    }
}
