import Foundation

// Files moved to the Trash from the list, with what was known of them, so they can come back as they were.
final class TrashedFiles {
    let files: [(file: URL, inTrash: URL)]
    // The originals that went with recordings, by recording.
    fileprivate let originals: [URL: (file: URL, inTrash: URL)]
    fileprivate let ready: [URL]
    fileprivate let stitched: [URL]
    fileprivate let outputs: [URL]
    fileprivate let records: [URL: HiddenRecord]
    fileprivate let session: Int

    @MainActor init(_ files: [(file: URL, inTrash: URL)], originals: [URL: (file: URL, inTrash: URL)], from model: StitchModel) {
        self.files = files
        self.originals = originals
        ready = model.readyFiles
        stitched = model.stitchedVideos
        outputs = model.sessionOutputs
        records = model.hiddenRecords
        session = model.sessionNumber
    }
}

extension StitchModel {
    // For Undo in the Edit menu, which lasts while the app is open, and Put Back in the notice.
    func offerPutBack(_ trash: TrashedFiles) {
        // The closure keeps the target alive. The undo manager doesn't, and the notice is soon gone.
        undoManager?.registerUndo(withTarget: trash) { [weak self] _ in
            MainActor.assumeIsolated { self?.putBack(trash) }
        }
        undoManager?.setActionName("Move to Trash")
        notice = trash.files.count == 1 ? "Moved “\(ItemText.title(of: trash.files[0].file))” to the Trash."
            : "Moved \(trash.files.count) files to the Trash."
        justTrashed = trash
    }

    // Never replaces a file that has since taken the name. One that can't come back is left where it is.
    func putBack(_ trash: TrashedFiles) {
        if justTrashed === trash { notice = nil }
        if undoManager?.isUndoing != true { undoManager?.removeAllActions(withTarget: trash) }
        var back = Set<URL>()
        var problems: [String] = []
        for (file, inTrash) in trash.files {
            do {
                guard SafeFile.exists(inTrash) else {
                    problems.append("Couldn't put back “\(file.lastPathComponent)”. It's no longer in the Trash.")
                    continue
                }
                try SafeFile.move(inTrash, to: file)
                log("Put back “\(file.lastPathComponent)”")
                back.insert(file)
                if let original = trash.originals[file], SafeFile.exists(original.inTrash),
                   (try? SafeFile.move(original.inTrash, to: original.file)) == nil {
                    problems.append("Couldn't put back the original of “\(file.lastPathComponent)”. It's still in the Trash.")
                }
            } catch {
                let reason = SafeFile.exists(file) ? ", since another file has its name now" : ""
                problems.append("Couldn't put back “\(file.lastPathComponent)”\(reason). It's still in the Trash.")
            }
        }
        if !problems.isEmpty { warning = problems.joined(separator: "\n") }
        guard !back.isEmpty else { return }

        // Each goes back to its old place among the files still there.
        func restored(_ before: [URL], _ now: [URL], _ back: Set<URL>) -> [URL] {
            let there = back.union(now)
            return before.filter { there.contains($0) } + now.filter { !before.contains($0) }
        }
        hiddenRecords.merge(trash.records.filter { back.contains($0.key) }) { current, _ in current }
        stitchedVideos = restored(trash.stitched, stitchedVideos, back)
        let sameSession = trash.session == sessionNumber
        if sameSession {
            sessionOutputs = restored(trash.outputs, sessionOutputs, back)
        }
        // A later session doesn't own them, but one outside the two folders shows in the list only this way.
        readyFiles = restored(trash.ready, readyFiles, sameSession ? back : back.filter(isOutsideFolders))
        librarySelection = back
        refreshRecentVideos()
        if undoManager?.isUndoing == true {
            let files = trash.files.map(\.file).filter { back.contains($0) }
            undoManager?.registerUndo(withTarget: self) { model in
                MainActor.assumeIsolated { model.trashSaved(files) }
            }
        }
    }
}
