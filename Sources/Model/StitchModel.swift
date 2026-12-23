import AVFoundation
import Carbon.HIToolbox
import os
import Quartz
import ScreenCaptureKit
import SwiftUI

enum EncodeState: Equatable {
    case idle
    case done(output: URL, outputBytes: Int64, inputBytes: Int64)
    case failed(String)
}

@MainActor
@Observable
final class StitchModel {
    // Where settings are kept. Tests point this at a throwaway domain.
    nonisolated(unsafe) static var defaults = UserDefaults.standard
    let tools = Tools.locate()
    // Picking what to record, and recording it.
    @ObservationIgnored private(set) var recording: RecordingFlow!
    // Taking a screenshot, and the editors it opens.
    @ObservationIgnored private(set) var screenshots: ScreenshotFlow!
    // A newer build installed over this one, which Restart to Update opens.
    var update: Update?
    // The hidden dog intro, read at launch. Tests turn it on for their own model.
    var opensOnDog = StitchModel.defaults.bool(forKey: DogIntro.key)
    @ObservationIgnored var updateTimer: Timer?
    // The latest Check for Updates, which the Software Update window shows.
    var updateCheck: UpdateCheck?
    // Quit & Reopen and Restart to Update set this. A cancelled quit clears it.
    @ObservationIgnored var reopensAfterQuit = false

    // Tests pass stand-ins for ScreenCaptureKit and the screen.
    init(capture: CaptureSource? = nil, overlays: RecordingOverlays? = nil, screenshotSource: ScreenshotSource? = nil,
         screenshotScreens: ScreenshotScreens? = nil) {
        recording = RecordingFlow(model: self, source: capture ?? LiveCaptureSource(),
                                  overlays: overlays ?? LiveRecordingOverlays(model: self))
        screenshots = ScreenshotFlow(model: self, source: screenshotSource ?? LiveScreenshotSource(),
                                     screens: screenshotScreens ?? LiveScreenshotScreens(model: self))
        TextFinder.onRetry = { [weak self] text in
            Task { @MainActor in self?.log(text) }
        }
    }
    // The session is the list of clips and title cards, and the video made from them. The last target only matters
    // while recording a series, so a session without clips forgets it.
    var items: [SessionItem] = [] {
        didSet {
            if clips.isEmpty {
                recording.lastTarget = nil
            }
            selection.formIntersection(items.map(\.id))
            if QLPreviewPanel.sharedPreviewPanelExists(), QLPreviewPanel.shared().isVisible {
                QLPreviewPanel.shared().reloadData()
            }
            scheduleSave()
            scheduleSearchUpdate()
        }
    }
    var clips: [Clip] { items.compactMap(\.clip) }
    var titleCards: [TitleCard] { items.compactMap(\.card) }
    // Recordings made or picked up during the session, as opposed to videos added from elsewhere, and every video
    // combined from it. Clear Session can move these to the Trash.
    @ObservationIgnored var sessionRecordings: Set<URL> = [] {
        didSet { scheduleSave() }
    }
    var sessionOutputs: [URL] = [] {
        didSet { scheduleSave() }
    }
    // The session's saved videos and screenshots, oldest first. The list shows them newest first.
    var readyFiles: [URL] = [] {
        didSet {
            scheduleSave()
            refreshReady()
            if page == .library { refreshRecentVideos() }
        }
    }
    // The tray's files that are still there, newest first, with their details, and the ones picked to drag together.
    var ready: [RecentVideo] = []
    // The files selected in the list.
    var librarySelection: Set<URL> = []
    // Set while files are dragged out of the window, so it doesn't offer to take them back.
    var isDraggingOut = false
    // Boxes drawn by hand over clips, by clip file, for what the text search doesn't find.
    var drawnBoxes: [URL: [DrawnBox]] = [:] {
        didSet {
            clearResult()
            scheduleSave()
        }
    }
    // The clip open in Draw Redactions.
    var redactingClip: ClipRedaction?
    // Boxes being followed through their clip, with how far along each is from 0 to 1, and why any couldn't be.
    var following: [UUID: Double] = [:]
    var followFailures: [UUID: String] = [:]
    @ObservationIgnored var followStops: [UUID: CancelFlag] = [:]
    // Where the session is kept between launches. Tests use a file of their own, or none.
    @ObservationIgnored var sessionFile = SavedSession.defaultFile
    // The start screen waits while the last session comes back, so it doesn't flash up first.
    private(set) var isRestoring = false
    // Set once a restore has run for half a second, so a quick one never blinks a spinner.
    private(set) var isRestoringSlowly = false
    @ObservationIgnored private var savePending = false
    // Returns where the file went, so it can be put back.
    @ObservationIgnored var moveToTrash: (URL) throws -> URL? = { url in
        var result: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &result)
        return result as URL?
    }
    var selection: Set<UUID> = [] {
        didSet {
            if selection != oldValue {
                quickLookFiles = nil
            }
            if QLPreviewPanel.sharedPreviewPanelExists(), QLPreviewPanel.shared().isVisible {
                QLPreviewPanel.shared().reloadData()
            }
        }
    }
    // The list's files, which Quick Look shows in place of the stitch's selected rows.
    @ObservationIgnored var quickLookFiles: [URL]?
    // Tests replace it, so no panel opens.
    @ObservationIgnored var showQuickLookPanel: () -> Void = {
        let panel = QLPreviewPanel.shared()!
        if panel.isVisible {
            panel.reloadData()
        } else {
            panel.makeKeyAndOrderFront(nil)
        }
    }
    var outputSize = (StitchModel.defaults.object(forKey: "outputSize") as? Int).flatMap { OutputSize(rawValue: $0) } ?? .p1080 {
        didSet { StitchModel.defaults.set(outputSize.rawValue, forKey: "outputSize") }
    }
    var quality = StitchModel.defaults.string(forKey: "quality").flatMap { Quality(rawValue: $0) } ?? .standard {
        didSet { StitchModel.defaults.set(quality.rawValue, forKey: "quality") }
    }
    var state: EncodeState = .idle {
        didSet { showsErrorDetails = false }
    }
    // Tells a notice from an earlier one that said the same.
    @ObservationIgnored private var noticeCount = 0
    var notice: String? {
        didSet {
            removal = nil
            justTrashed = nil
            noticeCount += 1
            guard notice != nil else { return }
            let count = noticeCount
            DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
                if self?.noticeCount == count { self?.notice = nil }
            }
        }
    }
    // The last rows removed, while the notice about them shows, so they can be brought back.
    struct Removal {
        let before: [SessionItem]
        let selection: Set<UUID>
        let removed: Set<UUID>
        let thumbnails: [UUID: NSImage]
        // Original location to where it is in the Trash.
        var trashed: [URL: URL] = [:]
    }

    // Undo in the Edit menu does what the notice's button does. Taking clips out drops what could be undone before it, so
    // Undo never reaches past the last thing done.
    private(set) var removal: Removal? {
        didSet {
            guard let undoManager, !undoManager.isUndoing else { return }
            guard let removal else {
                undoManager.removeAllActions(withTarget: removalUndo)
                return
            }
            undoManager.removeAllActions()
            undoManager.registerUndo(withTarget: removalUndo) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, let removal = self.removal else { return }
                    removal.trashed.isEmpty ? self.undoRemoval() : self.putBack()
                }
            }
            undoManager.setActionName(removal.trashed.isEmpty ? "Remove from List" : "Move to Trash")
        }
    }
    @ObservationIgnored private let removalUndo = NSObject()
    // The main window's.
    @ObservationIgnored weak var undoManager: UndoManager?
    // The files just trashed from the list, while the notice about them shows.
    var justTrashed: TrashedFiles?
    var warning: String? {
        didSet { showsErrorDetails = false }
    }
    var showsErrorDetails = false
    var isDropTargeted = false
    var watchFolder: URL?
    var thumbnails: [UUID: NSImage] = [:]
    // Whether Draw Redactions magnifies the paused frame under the pointer.
    var magnifiesRedactions = StitchModel.defaults.object(forKey: "magnifiesRedactions") as? Bool ?? true {
        didSet { StitchModel.defaults.set(magnifiesRedactions, forKey: "magnifiesRedactions") }
    }
    var showsSlate = StitchModel.defaults.object(forKey: "showsSlate") as? Bool ?? true {
        didSet { StitchModel.defaults.set(showsSlate, forKey: "showsSlate") }
    }
    var useGlobalShortcuts = StitchModel.defaults.object(forKey: "useGlobalShortcuts") as? Bool ?? true {
        didSet {
            StitchModel.defaults.set(useGlobalShortcuts, forKey: "useGlobalShortcuts")
            updateGlobalShortcuts()
        }
    }
    enum ShortcutAction: CaseIterable {
        case record
        case show
        case screenshot

        // What the keys already do, for refusing them for another shortcut.
        var phrase: String {
            switch self {
            case .record: "starts recording"
            case .show: "shows Screen Stitch"
            case .screenshot: "takes a screenshot"
            }
        }
    }

    var recordCombo = StitchModel.storedCombo("recordShortcut") ?? .recordDefault {
        didSet { storeCombo(recordCombo, as: "recordShortcut") }
    }
    var showCombo = StitchModel.storedCombo("showShortcut") ?? .showDefault {
        didSet { storeCombo(showCombo, as: "showShortcut") }
    }
    var screenshotCombo = StitchModel.storedCombo("screenshotShortcut") ?? .screenshotDefault {
        didSet { storeCombo(screenshotCombo, as: "screenshotShortcut") }
    }
    var editingShortcut: ShortcutAction?
    var shortcutHint: String?
    var shortcutProblem: String?
    var shortcutClashesWithMacOS = false
    @ObservationIgnored private var shortcutMonitor: Any?
    @ObservationIgnored private let hotKeys = GlobalHotKeys(signature: 0x5353_5448)
    // Once a clip has been dragged, the header stops saying that clips can be dragged.
    var hasDraggedClips = StitchModel.defaults.bool(forKey: "hasDraggedClips") {
        didSet { StitchModel.defaults.set(hasDraggedClips, forKey: "hasDraggedClips") }
    }
    var recordMicrophone = StitchModel.defaults.bool(forKey: "recordMicrophone") {
        didSet { StitchModel.defaults.set(recordMicrophone, forKey: "recordMicrophone") }
    }
    var recordingsFolder = StitchModel.defaults.string(forKey: "recordingsFolder")
        .map { URL(fileURLWithPath: $0, isDirectory: true) } ?? StitchModel.defaultRecordingsFolder {
        didSet {
            StitchModel.defaults.set(recordingsFolder.path, forKey: "recordingsFolder")
            if page == .library { refreshRecentVideos() }
        }
    }
    var screenshotsFolder = StitchModel.defaults.string(forKey: "screenshotsFolder")
        .map { URL(fileURLWithPath: $0, isDirectory: true) } ?? StitchModel.defaultScreenshotsFolder {
        didSet {
            StitchModel.defaults.set(screenshotsFolder.path, forKey: "screenshotsFolder")
            if page == .library { refreshRecentVideos() }
        }
    }
    // The list of everything made, or the stitch, which keeps its clips while the list shows.
    enum Page: String {
        case library
        case stitch
    }

    // Where the page is remembered. Tests keep theirs to themselves.
    nonisolated(unsafe) static var pageDefaults: UserDefaults? = .standard
    // Read before the window draws, so the list doesn't flash up before the stitch.
    var page = StitchModel.pageDefaults?.string(forKey: "page").flatMap { Page(rawValue: $0) } ?? .library {
        didSet { StitchModel.pageDefaults?.set(page.rawValue, forKey: "page") }
    }
    var keepsOriginals = StitchModel.defaults.bool(forKey: "keepsOriginals") {
        didSet { StitchModel.defaults.set(keepsOriginals, forKey: "keepsOriginals") }
    }
    // The recordings that saved MP4s were made from.
    var originals: [KeptOriginal] = []
    @ObservationIgnored var originalsTimer: Timer?
    // Recordings read before their export is in the queue.
    @ObservationIgnored var originalsBeingRead: Set<URL> = []
    // The originals the list's rows tell of, by video.
    var shownOriginals: [URL: KeptOriginal] = [:]
    @ObservationIgnored var shownOriginalRefreshes = 0
    // The newest export of a recording made from the list, shown at its top.
    var singleExport: Export?
    var recentVideos: [RecentVideo] = []
    // The day the empty stitch offers recordings from, moved on at midnight.
    var today = Date()
    // Counts refreshes of recentVideos, so one that finishes after a newer one leaves the list alone.
    @ObservationIgnored var recentRefreshes = 0
    // The list's thumbnails, by file, since its files aren't clips.
    var videoThumbnails: [URL: NSImage] = [:]

    // Where the Redact Text list is remembered. Tests keep theirs to themselves.
    nonisolated(unsafe) static var hiddenTextDefaults: UserDefaults? = .standard
    var hiddenText: [HiddenTextEntry] = StitchModel.hiddenTextDefaults?.data(forKey: "hiddenText")
        .flatMap { try? JSONDecoder().decode([HiddenTextEntry].self, from: $0) } ?? [] {
        didSet {
            if let data = try? JSONEncoder().encode(hiddenText) {
                StitchModel.hiddenTextDefaults?.set(data, forKey: "hiddenText")
            }
            clearResult()
            textSearches.values.forEach { $0.forgetFailure() }
            scheduleSearchUpdate()
        }
    }
    // Off keeps the list for another session but redacts nothing.
    var redactsText = StitchModel.hiddenTextDefaults?.object(forKey: "redactsText") as? Bool ?? true {
        didSet {
            StitchModel.hiddenTextDefaults?.set(redactsText, forKey: "redactsText")
            clearResult()
            textSearches.values.forEach { $0.forgetFailure() }
            scheduleSearchUpdate()
        }
    }
    var confirmsClearHiddenText = false
    // Searches for hidden text, by clip file.
    var textSearches: [URL: TextSearch] = [:]
    // What each saved video hid, so it can be checked, and the ones that have been.
    var hiddenRecords: [URL: HiddenRecord] = [:] {
        didSet { scheduleSave() }
    }
    var checkedVideos: Set<URL> = []
    var justSaved: JustSaved?
    // Set while the list highlights the video just saved, and new each time it should be scrolled to.
    var savedHighlight: UUID?
    // Over an open sheet, for a few seconds after a video is saved.
    var showsSavedNotice = false
    var renaming: Renaming?
    var showsHideTextList = false
    var hiddenTextDraft = ""
    var hiddenTextReview: HiddenTextReview?
    // Set by the review's Redact More Text…, which opens the list once the review has closed.
    var opensHideTextListAfterReview = false
    // Combines and compresses, oldest first: running, waiting and finished.
    var exports: [Export] = []
    // The videos made on the Stitch page, oldest first, which its toolbar drops down. They outlast the session.
    var stitchedVideos: [URL] = [] {
        didSet { scheduleSave() }
    }
    var showsStitched = false
    // A video finished while another app was in front, so the drop-down opens on coming back.
    @ObservationIgnored var opensStitchedWhenActive = false
    // What exports and searches have done, for the Export Log window.
    private(set) var logLines: [LogLine] = []
    // Goes up when the session is cleared, so an export finishing later only shows in the session it came from.
    private(set) var sessionNumber = 0

    private var probing: Set<URL> = []
    private var isManuallyOrdered = false {
        didSet { scheduleSave() }
    }
    @ObservationIgnored private var watchTimer: Timer?
    @ObservationIgnored private var seenFiles: Set<URL> = []
    @ObservationIgnored private var pendingSizes: [URL: Int] = [:]
    @ObservationIgnored private var searchUpdatePending = false
    var isProbing: Bool { !probing.isEmpty }
    var isWatching: Bool { watchFolder != nil }
    var hasBottomBar: Bool {
        !clips.isEmpty || barStatus != nil
    }

    enum BarStatus: Hashable {
        case recording, failed, warning, notice, saving, saved, redacting, watching, summary
    }

    // The bottom bar's one status line, most important first. Redact Text's search shows while it runs or when it
    // warns. Once everything is found, the rows say where.
    var barStatus: BarStatus? {
        if let status = barStatusAboveRedaction { return status }
        if let status = hidingStatus, status.searching || status.warns { return .redacting }
        if isWatching { return .watching }
        if clips.isEmpty { return nil }
        return .summary
    }

    // What outranks Redact Text's search, which asks this whether a save shows. A notice outranks saving because it
    // lasts only a few seconds and may offer Undo, which a long export would otherwise hide.
    var barStatusAboveRedaction: BarStatus? {
        if recording.isCapturing { return .recording }
        if case .failed = state { return .failed }
        if warning != nil { return .warning }
        if notice != nil { return .notice }
        if isExporting { return .saving }
        if newsVideo != nil { return .saved }
        return nil
    }

    // Every video saved this session that's still there, newest first. Unlike existingOutputs, this includes one added
    // back in as a clip.
    var savedVideos: [URL] {
        sessionOutputs.reversed().filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    // The saved video the bar tells of: one just saved, or the newest when it doesn't redact text checked since.
    var newsVideo: URL? {
        if case let .done(output, _, _) = state {
            return output
        }
        return savedVideos.first.flatMap { textAddedSince($0).isEmpty ? nil : $0 }
    }
    nonisolated static let defaultRecordingsFolder = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Movies/Screen Stitch", isDirectory: true)
    nonisolated static let defaultScreenshotsFolder = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Pictures/Screen Stitch", isDirectory: true)

    var isExporting: Bool { exports.contains(where: \.isActive) }
    var runningExport: Export? { exports.first { $0.status == .running } }
    // Files an unfinished export reads from, which can't go to the Trash until it's done.
    var clipsInUse: Set<URL> { Set(exports.filter(\.isActive).flatMap { $0.clips.map(\.url) }) }

    private func inUseWarning(_ clips: [Clip]) -> String {
        clips.count == 1 ? "“\(clips[0].name)” is part of a video that's still being saved. Move it to the Trash once that's done."
            : "\(clips.count) of these clips are part of videos that are still being saved. Move them to the Trash once that's done."
    }
    var totalDuration: Double { clips.reduce(0) { $0 + $1.duration } + titleCards.reduce(0) { $0 + $1.duration } }
    var totalBytes: Int64 { clips.reduce(0) { $0 + $1.fileSize } }

    var summary: String {
        guard !clips.isEmpty else { return "" }
        let (width, height, _) = EncodeJob.canvas(for: clips, size: outputSize)
        var count = clips.count == 1 ? "1 clip" : "\(clips.count) clips"
        if !titleCards.isEmpty {
            count += titleCards.count == 1 ? " · 1 title card" : " · \(titleCards.count) title cards"
        }
        return "\(count) · \(formatDuration(totalDuration)) · \(formatBytes(totalBytes)) · Output \(width)×\(height)"
    }

    func log(_ text: String) {
        logLines.append(LogLine(date: Date(), text: text))
        if logLines.count > 3000 {
            logLines.removeFirst(logLines.count - 3000)
        }
    }

    func clearLog() {
        logLines = []
    }

    func chooseFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.movie]
        panel.message = "Choose the videos to add"
        panel.prompt = "Add"
        present(panel) { [weak self] response in
            guard let self, response == .OK else { return }
            stitch(panel.urls)
        }
    }

    func chooseImagesToRedact() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.image]
        panel.message = "Choose images to redact. Each opens in its own window, and the originals aren't changed."
        panel.prompt = "Open"
        present(panel) { [weak self] response in
            guard response == .OK else { return }
            panel.urls.forEach { self?.screenshots.open($0) }
        }
    }

    // Images open to be redacted, and anything else is added to the stitch, which then shows.
    func drop(_ urls: [URL]) -> Bool {
        let images = urls.filter { (try? $0.resourceValues(forKeys: [.contentTypeKey]).contentType?.conforms(to: .image)) == true }
        let others = urls.filter { !images.contains($0) }
        images.forEach { screenshots.open($0) }
        if !others.isEmpty {
            stitch(others)
            return true
        }
        return !images.isEmpty
    }

    // The videos among some of the list's files that the stitch doesn't have yet, as they are or as their originals.
    func videosToStitch(from files: [URL]) -> [URL] {
        let known = Set(clips.map(\.url)).union(probing)
        return files.filter { !Self.isImage($0) && !known.contains($0) && keptOriginal(of: $0).map(known.contains) != true }
    }

    // The stitch's clips, those on their way in, and those Undo can still bring back.
    var stitchFiles: Set<URL> {
        Set((clips + (removal?.before.compactMap(\.clip) ?? [])).map(\.url)).union(probing)
    }

    // Says when they'd join clips already there, so takes from two videos don't get mixed.
    func stitchTitle(for videos: [URL]) -> String {
        if !clips.isEmpty || isProbing { return "Add \(videos.count) to Stitch" }
        return videos.count == 1 ? "Stitch 1 Video" : "Stitch \(videos.count) Videos"
    }

    func stitch(_ videos: [URL]) {
        page = .stitch
        add(videos)
    }

    func add(_ urls: [URL]) {
        guard let tools else { return }
        let known = Set(clips.map(\.url)).union(probing)
        var fresh: [URL] = []
        for url in urls.map(\.standardizedFileURL) where !known.contains(url) && !fresh.contains(url) {
            fresh.append(url)
        }
        guard !fresh.isEmpty else { return }

        probing.formUnion(fresh)
        clearResult()
        Task {
            let results = await Prober.probeAll(fresh, ffprobe: tools.ffprobe)
            probing.subtract(fresh)
            var added: [Clip] = []
            var skipped: [String] = []
            for (url, clip) in results {
                if let clip {
                    added.append(datedAsRecorded(clip))
                } else {
                    skipped.append(url.lastPathComponent)
                }
            }
            // Once the user has dragged rows around, keep their order and put new clips at the end.
            if isManuallyOrdered {
                items += added.sorted(by: Clip.chronological).map { .clip($0) }
            } else {
                items += added.map { .clip($0) }
                sortClipsKeepingCards()
            }
            warning = skipped.isEmpty ? nil : "Skipped (not a readable video): \(skipped.sorted().joined(separator: ", "))"
            for clip in added {
                Task { await loadThumbnail(for: clip) }
            }
        }
    }

    // Several changes in a row are saved once, after the current event.
    private func scheduleSave() {
        guard !savePending, !isRestoring, sessionFile != nil else { return }
        savePending = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.saveSession() }
        }
    }

    private func scheduleSearchUpdate() {
        guard !searchUpdatePending else { return }
        searchUpdatePending = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                self?.searchUpdatePending = false
                self?.updateSearches()
            }
        }
    }

    func saveSession() {
        savePending = false
        guard let sessionFile, !isRestoring else { return }
        let saved = SavedSession(
            items: items.map { item in
                switch item {
                case let .clip(clip): .clip(clip.url)
                case let .card(card): .card(text: card.text, duration: card.duration, isLight: card.isLight, role: card.role)
                }
            },
            isManuallyOrdered: isManuallyOrdered,
            recordings: sessionRecordings.sorted { $0.path < $1.path },
            outputs: sessionOutputs,
            ready: readyFiles,
            drawnBoxes: Dictionary(uniqueKeysWithValues: drawnBoxes.filter { url, boxes in !boxes.isEmpty && clips.contains { $0.url == url } }
                .map { ($0.key.path, $0.value) }),
            hiddenRecords: Dictionary(uniqueKeysWithValues: hiddenRecords.filter { (readyFiles + sessionOutputs + stitchedVideos).contains($0.key) }
                .map { ($0.key.path, $0.value) }),
            stitched: stitchedVideos.isEmpty ? nil : stitchedVideos
        )
        try? saved.save(to: sessionFile)
    }

    // Brings back the session from the last launch, after any videos opened meanwhile. Clips that are gone or can no
    // longer be read are left out. `isRestoring` is set before this returns, so the window's first frame already waits.
    @discardableResult
    func restoreSession() -> Task<Void, Never>? {
        guard let tools, let sessionFile, let saved = SavedSession.load(from: sessionFile) else { return nil }
        isRestoring = true
        Task {
            try? await Task.sleep(for: .milliseconds(500))
            isRestoringSlowly = isRestoring
        }
        return Task { await bringBack(saved, tools: tools) }
    }

    private func bringBack(_ saved: SavedSession, tools: Tools) async {
        let urls = saved.items.compactMap { if case let .clip(url) = $0 { url } else { nil } }
        let probed = Dictionary(await Prober.probeAll(urls, ffprobe: tools.ffprobe)) { first, _ in first }
        let known = Set(clips.map(\.url))
        var missing: [String] = []
        let restored: [SessionItem] = saved.items.compactMap { item in
            switch item {
            case let .clip(url):
                guard !known.contains(url) else { return nil }
                guard let clip = probed[url] ?? nil else {
                    missing.append(url.lastPathComponent)
                    return nil
                }
                return .clip(datedAsRecorded(clip))
            case let .card(text, duration, isLight, role):
                return .card(TitleCard(text: text, duration: duration, isLight: isLight, role: role))
            }
        }
        items = restored + items
        isManuallyOrdered = saved.isManuallyOrdered
        if !isManuallyOrdered {
            sortClipsKeepingCards()
        }
        sessionRecordings.formUnion(saved.recordings)
        sessionOutputs = saved.outputs + sessionOutputs.filter { !saved.outputs.contains($0) }
        // A session kept by an older version has only its videos.
        let ready = saved.ready ?? saved.outputs
        readyFiles = ready + readyFiles.filter { !ready.contains($0) }
        let stitched = saved.stitched ?? saved.outputs
        stitchedVideos = stitched + stitchedVideos.filter { !stitched.contains($0) }
        for (path, boxes) in saved.drawnBoxes ?? [:] where restored.contains(where: { $0.clip?.url.path == path }) {
            drawnBoxes[URL(fileURLWithPath: path)] = boxes
        }
        for (path, record) in saved.hiddenRecords ?? [:] {
            hiddenRecords[URL(fileURLWithPath: path)] = record
        }
        isRestoring = false
        isRestoringSlowly = false
        saveSession()
        if !missing.isEmpty {
            warning = "Left out (moved, deleted or can't be opened since last time): \(missing.joined(separator: ", "))"
        }
        for clip in restored.compactMap(\.clip) {
            Task { await loadThumbnail(for: clip) }
        }
    }

    // Also run when the app becomes active, since a shortcut may have been turned off in System Settings meanwhile.
    func updateGlobalShortcuts() {
        recording.updateEscapeKey()
        guard useGlobalShortcuts else {
            hotKeys.unregister()
            shortcutProblem = nil
            shortcutClashesWithMacOS = false
            return
        }
        guard editingShortcut == nil else { return }
        let system = KeyCombo.systemShortcuts()
        let clashing = [recordCombo, showCombo, screenshotCombo].filter { combo in system.contains { $0.matches(combo) } }
        let failed = hotKeys.register([
            .init(keyCode: recordCombo.keyCode, modifiers: recordCombo.modifiers, label: recordCombo.label) { [weak self] in
                self?.recording.recordShortcut()
            },
            .init(keyCode: showCombo.keyCode, modifiers: showCombo.modifiers, label: showCombo.label) { [weak self] in
                self?.showApp()
            },
            .init(keyCode: screenshotCombo.keyCode, modifiers: screenshotCombo.modifiers, label: screenshotCombo.label) { [weak self] in
                self?.screenshots.start()
            },
        ])
        shortcutClashesWithMacOS = !clashing.isEmpty
        shortcutProblem = if clashing.count == 1 {
            "\(clashing[0].label) won't work because macOS uses it for its own shortcut. Turn it off in Keyboard Shortcuts, or choose other keys."
        } else if clashing.count > 1 {
            "\(clashing.map(\.label).joined(separator: " and ")) won't work because macOS uses them for its own shortcuts. Turn them off in Keyboard Shortcuts, or choose other keys."
        } else if failed.count == 1 {
            "\(failed[0]) won't work because another app already uses it. Choose other keys."
        } else if failed.count > 1 {
            "\(failed.joined(separator: " and ")) won't work because other apps already use them. Choose other keys."
        } else {
            nil
        }
    }

    private static func storedCombo(_ key: String) -> KeyCombo? {
        StitchModel.defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(KeyCombo.self, from: $0) }
    }

    private func storeCombo(_ combo: KeyCombo, as key: String) {
        StitchModel.defaults.set(try? JSONEncoder().encode(combo), forKey: key)
        updateGlobalShortcuts()
    }

    func combo(for action: ShortcutAction) -> KeyCombo {
        switch action {
        case .record: recordCombo
        case .show: showCombo
        case .screenshot: screenshotCombo
        }
    }

    // While a field waits for keys, the global shortcuts are off, so pressing the current ones reaches it. Clicking the
    // field again, or Esc, cancels.
    func editShortcut(_ action: ShortcutAction) {
        let wasEditing = editingShortcut == action
        endEditingShortcut()
        guard !wasEditing else { return }
        editingShortcut = action
        hotKeys.unregister()
        shortcutMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            MainActor.assumeIsolated { self?.shortcutKeyPressed(event) }
            return nil
        }
    }

    func shortcutKeyPressed(_ event: NSEvent) {
        guard let action = editingShortcut else { return }
        let combo = KeyCombo(event: event)
        if combo.keyCode == kVK_Escape, combo.modifiers == 0 {
            endEditingShortcut()
            return
        }
        guard combo.isAllowed else {
            shortcutHint = "Hold at least two of ⌃ ⌥ ⇧ ⌘ while you press a key, like ⌃⌥R, or use a function key."
            return
        }
        if let other = ShortcutAction.allCases.first(where: { $0 != action && combo.matches(self.combo(for: $0)) }) {
            shortcutHint = "\(combo.label) already \(other.phrase)."
            return
        }
        editingShortcut = nil
        switch action {
        case .record: recordCombo = combo
        case .show: showCombo = combo
        case .screenshot: screenshotCombo = combo
        }
        endEditingShortcut()
    }

    func endEditingShortcut() {
        if let shortcutMonitor {
            NSEvent.removeMonitor(shortcutMonitor)
        }
        shortcutMonitor = nil
        editingShortcut = nil
        shortcutHint = nil
        updateGlobalShortcuts()
    }

    func useDefaultShortcuts() {
        recordCombo = .recordDefault
        showCombo = .showDefault
        screenshotCombo = .screenshotDefault
    }

    func openKeyboardShortcutSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    func showApp() {
        NSApp.unhide(nil)
        mainWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    private var mainWindow: NSWindow? {
        NSApp.windows.first { $0.identifier?.rawValue == "main" }
    }

    // Where a dialog opens as a sheet: the window in front, or its own sheet if it has one, since a window takes a
    // second sheet only once the first has closed. Panels such as Quick Look don't take sheets.
    private var sheetWindow: NSWindow? {
        let key = NSApp.keyWindow.flatMap { $0.isSheet || !($0 is NSPanel) ? $0 : nil }
        guard var window = key ?? mainWindow, window.isVisible else { return nil }
        while let sheet = window.attachedSheet {
            window = sheet
        }
        return window
    }

    // Opens the alert as a sheet, or on its own when no window can take one.
    private func present(_ alert: NSAlert, then handle: @escaping (NSApplication.ModalResponse) -> Void) {
        if let window = sheetWindow {
            alert.beginSheetModal(for: window, completionHandler: handle)
        } else {
            handle(alert.runModal())
        }
    }

    private func present(_ panel: NSSavePanel, then handle: @escaping (NSApplication.ModalResponse) -> Void) {
        if let window = sheetWindow {
            panel.beginSheetModal(for: window, completionHandler: handle)
        } else {
            handle(panel.runModal())
        }
    }

    func openScreenRecordingSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    func relaunch() {
        reopensAfterQuit = true
        NSApp.terminate(nil)
    }

    // A detached shell waits for this process to exit, then opens the app again from where it's installed, which is
    // the newest build there. The app starts it as it quits, so a cancelled quit doesn't leave one waiting.
    func reopenAfterQuit() {
        guard reopensAfterQuit else { return }
        let shell = Process()
        shell.executableURL = URL(fileURLWithPath: "/bin/sh")
        shell.arguments = [
            "-c", "while kill -0 \(ProcessInfo.processInfo.processIdentifier) 2>/dev/null; do sleep 0.2; done; open \"$0\"",
            Bundle.main.bundlePath,
        ]
        try? shell.run()
    }

    func chooseRecordingsFolder() {
        chooseFolder(from: recordingsFolder, message: "Choose where to save new recordings") { [weak self] in self?.recordingsFolder = $0 }
    }

    func chooseScreenshotsFolder() {
        chooseFolder(from: screenshotsFolder, message: "Choose where to save screenshots") { [weak self] in self?.screenshotsFolder = $0 }
    }

    private func chooseFolder(from folder: URL, message: String, chosen: @escaping (URL) -> Void) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.directoryURL = folder
        panel.prompt = "Choose"
        panel.message = message
        present(panel) { response in
            guard response == .OK, let folder = panel.url else { return }
            chosen(folder)
        }
    }

    func showRecordingsFolder() {
        show(recordingsFolder)
    }

    func showScreenshotsFolder() {
        show(screenshotsFolder)
    }

    private func show(_ folder: URL) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        NSWorkspace.shared.open(folder)
    }

    func startWatching(in folder: URL = StitchModel.screenshotFolder()) {
        stopWatching()
        seenFiles = Set(Self.movies(in: folder).map(\.url))
        pendingSizes = [:]
        watchFolder = folder
        watchTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkWatchFolder() }
        }
    }

    func stopWatching() {
        watchTimer?.invalidate()
        watchTimer = nil
        watchFolder = nil
    }

    func chooseWatchFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.directoryURL = watchFolder
        panel.message = "Choose a folder to watch for new screen recordings"
        panel.prompt = "Watch"
        present(panel) { [weak self] response in
            guard response == .OK, let folder = panel.url else { return }
            self?.startWatching(in: folder)
        }
    }

    // A file is added once its size stops changing, so recordings still being written are skipped until finished.
    private func checkWatchFolder() {
        guard let folder = watchFolder, !recording.isRecording else { return }
        var ready: [URL] = []
        for (url, size) in Self.movies(in: folder) where !seenFiles.contains(url) {
            if size > 0, pendingSizes[url] == size {
                seenFiles.insert(url)
                pendingSizes[url] = nil
                ready.append(url)
            } else {
                pendingSizes[url] = size
            }
        }
        if !ready.isEmpty {
            sessionRecordings.formUnion(ready)
            add(ready)
        }
    }

    nonisolated static func screenshotFolder() -> URL {
        if let path = UserDefaults(suiteName: "com.apple.screencapture")?.string(forKey: "location"), !path.isEmpty {
            let folder = URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true)
            if FileManager.default.fileExists(atPath: folder.path) {
                return folder
            }
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop", isDirectory: true)
    }

    private nonisolated static func movies(in folder: URL) -> [(url: URL, size: Int)] {
        let keys: Set<URLResourceKey> = [.contentTypeKey, .fileSizeKey]
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: Array(keys),
            options: [.skipsHiddenFiles]
        )) ?? []
        return urls.compactMap { url in
            guard let values = try? url.resourceValues(forKeys: keys), values.contentType?.conforms(to: .movie) == true else {
                return nil
            }
            return (url.standardizedFileURL, values.fileSize ?? 0)
        }
    }

    private func loadThumbnail(for clip: Clip) async {
        thumbnails[clip.id] = await Self.thumbnail(of: clip.url, duration: clip.duration)
    }

    static func thumbnail(of url: URL, duration: Double) async -> NSImage? {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 320, height: 320)
        let time = CMTime(seconds: min(1, duration / 2), preferredTimescale: 600)
        guard let frame = try? await generator.image(at: time) else { return nil }
        return NSImage(cgImage: frame.image, size: .zero)
    }

    // Quick Look on the row, or on every selected row when it's one of them, the same window Space opens.
    func preview(_ clip: Clip) {
        preview(row: clip.id)
    }

    func previewCard(_ card: TitleCard) {
        preview(row: card.id)
    }

    private func preview(row id: UUID) {
        if !selection.contains(id) {
            selection = [id]
        }
        quickLookFiles = nil
        showQuickLook()
    }

    // Quick Look shows the selected rows in list order, like the Finder: clips as they are, title cards as a picture of
    // the card. Space opens and closes it.
    var quickLookItems: [URL] {
        if let quickLookFiles {
            return quickLookFiles
        }
        return items.filter { selection.contains($0.id) }.compactMap { item in
            switch item {
            case let .clip(clip): clip.url
            case let .card(card): cardPicture(card)
            }
        }
    }

    // Drawn at the video's size, once per version of the card.
    private func cardPicture(_ card: TitleCard) -> URL? {
        let (width, height, _) = clips.isEmpty ? (1280, 720, 1.0) : EncodeJob.canvas(for: clips, size: outputSize)
        let version = "\(card.id.uuidString)\(card.text)\(card.isLight)\(width)x\(height)".hashValue
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("screen-stitch-card-\(UInt(bitPattern: version)).png")
        if !FileManager.default.fileExists(atPath: url.path) {
            guard let data = TitleCardImage.png(card, width: width, height: height), (try? data.write(to: url)) != nil else { return nil }
        }
        return url
    }

    // Returns false when there's nothing to show, so the key press can go elsewhere. With nothing selected, it starts
    // at the first row.
    @discardableResult
    func toggleQuickLook() -> Bool {
        if QLPreviewPanel.sharedPreviewPanelExists(), QLPreviewPanel.shared().isVisible {
            QLPreviewPanel.shared().orderOut(nil)
            return true
        }
        guard let first = items.first else { return false }
        if selection.isEmpty {
            selection = [first.id]
        }
        quickLookFiles = nil
        showQuickLook()
        return true
    }

    func showQuickLook() {
        showQuickLookPanel()
    }

    // ↑ and ↓ while Quick Look is open move the selection, as they do in the list.
    func moveSelection(by offset: Int) {
        let selected = items.indices.filter { selection.contains(items[$0].id) }
        guard let current = offset < 0 ? selected.first : selected.last else { return }
        let next = min(max(current + offset, 0), items.count - 1)
        selection = [items[next].id]
    }

    // A row's menu acts on the whole selection when that row is part of it, as in the Finder.
    func targets(for id: UUID) -> Set<UUID> {
        selection.contains(id) ? selection : [id]
    }

    var selectionHasClips: Bool {
        clips.contains { selection.contains($0.id) }
    }

    // What dragging a clip's thumbnail out takes: every selected clip in list order if it's one of them, or else just
    // it. Clips whose files have gone are left out.
    func clipsToDrag(_ clip: Clip) -> [Clip] {
        let picked = selection.contains(clip.id) ? clips.filter { selection.contains($0.id) } : [clip]
        return picked.filter { FileManager.default.fileExists(atPath: $0.url.path) }
    }

    // Whether a saved video covers anything in this clip that the clip's own file shows. A clip the text search hasn't
    // finished with counts.
    func coversSomething(in clip: Clip) -> Bool {
        guard boxes(in: clip).isEmpty else { return true }
        guard !activeHiddenText.isEmpty else { return false }
        return hiddenTextTracks(for: clip).map { !$0.isEmpty } ?? true
    }

    // Takes rows out of the list and leaves their files alone. The notice can undo it, or move recordings made in this
    // session to the Trash after all.
    func remove(_ ids: Set<UUID>) {
        guard let removal = takeOut(ids) else { return }
        notice = "Removed \(describe(removal.removed, in: removal.before)) from the list."
        self.removal = removal
    }

    // Recordings made in this session go straight to the Trash, as files do in the Finder. Videos added from elsewhere
    // weren't made here, so Screen Stitch asks first.
    func trashItems(_ ids: Set<UUID>) {
        let inUse = clipsInUse
        let busy = clips.filter { ids.contains($0.id) && inUse.contains($0.url) }
        guard busy.isEmpty else {
            warning = inUseWarning(busy)
            return
        }
        guard let prompt = trashPrompt(for: ids) else {
            trash(ids)
            return
        }
        let alert = NSAlert()
        alert.messageText = prompt.title
        alert.informativeText = prompt.message
        alert.addButton(withTitle: "Remove from List").keyEquivalent = "\r"
        alert.addButton(withTitle: "Move to Trash").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        present(alert) { [weak self] response in
            switch response {
            case .alertFirstButtonReturn: self?.remove(ids)
            case .alertSecondButtonReturn: self?.trash(ids)
            default: break
            }
        }
    }

    func trashPrompt(for ids: Set<UUID>) -> (title: String, message: String)? {
        let chosen = clips.filter { ids.contains($0.id) }
        let added = chosen.filter { !sessionRecordings.contains($0.url) }
        guard !added.isEmpty else { return nil }
        let title = chosen.count == 1 ? "Move “\(chosen[0].name)” to the Trash?" : "Move \(chosen.count) clips to the Trash?"
        let message = chosen.count == 1 ? "You added this video from elsewhere. Screen Stitch didn't record it."
            : added.count == chosen.count ? "You added these videos from elsewhere. Screen Stitch didn't record them."
            : added.count == 1 ? "1 of the \(chosen.count) clips was added from elsewhere. Screen Stitch didn't record it."
            : "\(added.count) of the \(chosen.count) clips were added from elsewhere. Screen Stitch didn't record them."
        return (title, message + " You can put back anything moved to the Trash.")
    }

    // Moves the clips' files to the Trash and takes their rows, and any title cards chosen with them, out of the list.
    // A clip whose file can't be moved stays.
    func trash(_ ids: Set<UUID>) {
        let inUse = clipsInUse
        let busy = clips.filter { ids.contains($0.id) && inUse.contains($0.url) }
        guard busy.isEmpty else {
            warning = inUseWarning(busy)
            return
        }
        let result = moveFilesToTrash(clips.filter { ids.contains($0.id) })
        let removal = takeOut(ids.subtracting(result.failed.map(\.id)))
        if let removal {
            reportTrashed(removal, result)
        } else if !result.failed.isEmpty {
            warning = "Couldn't move to the Trash: \(result.failed.map(\.name).joined(separator: ", "))"
        }
    }

    // The notice's Move to Trash, for clips just removed from the list.
    func trashRemoved() {
        guard let removal, canTrashRemoved else { return }
        let inUse = clipsInUse
        let busy = removal.before.compactMap(\.clip).filter { removal.removed.contains($0.id) && inUse.contains($0.url) }
        guard busy.isEmpty else {
            warning = inUseWarning(busy)
            return
        }
        let result = moveFilesToTrash(removal.before.compactMap(\.clip).filter { removal.removed.contains($0.id) })
        if result.moved.isEmpty {
            notice = nil
        }
        reportTrashed(removal, result)
    }

    // True when the last removal was only of recordings made in this session, which can go to the Trash without asking.
    var canTrashRemoved: Bool {
        guard let removal, removal.trashed.isEmpty else { return false }
        let removed = removal.before.compactMap(\.clip).filter { removal.removed.contains($0.id) }
        return !removed.isEmpty && removed.allSatisfy { sessionRecordings.contains($0.url) }
    }

    func undoRemoval() {
        guard let removal, removal.trashed.isEmpty else { return }
        restore(removal)
    }

    // Moves the files back out of the Trash and puts their rows back. Any that can't be moved back are left out.
    func putBack() {
        guard let removal, !removal.trashed.isEmpty else { return }
        var failed: Set<URL> = []
        for (original, inTrash) in removal.trashed {
            do {
                try FileManager.default.moveItem(at: inTrash, to: original)
            } catch {
                failed.insert(original)
            }
        }
        restore(removal, leavingOut: failed)
        let names = failed.map(\.lastPathComponent).sorted()
        if names.count == 1 {
            warning = "Couldn't put back \(names[0]). It's still in the Trash."
        } else if names.count > 1 {
            warning = "Couldn't put back \(names.count) clips: \(names.joined(separator: ", ")). They're still in the Trash."
        }
    }

    private func restore(_ removal: Removal, leavingOut missing: Set<URL> = []) {
        notice = nil
        items = removal.before.filter { item in item.clip.map { !missing.contains($0.url) } ?? true }
        thumbnails.merge(removal.thumbnails) { current, _ in current }
        selection = removal.selection
        clearResult()
    }

    private struct TrashResult {
        // Original location to where it is in the Trash, for each file whose new location is known.
        var trashed: [URL: URL] = [:]
        // The same for the originals that went with them.
        var originals: [URL: URL] = [:]
        var moved: [Clip] = []
        var failed: [Clip] = []
    }

    private func moveFilesToTrash(_ clips: [Clip]) -> TrashResult {
        var result = TrashResult()
        for clip in clips {
            do {
                let moved = try trashWithOriginal(clip.url)
                result.trashed[clip.url] = moved.inTrash
                if let original = moved.original {
                    result.originals[original.file] = original.inTrash
                }
                result.moved.append(clip)
            } catch {
                result.failed.append(clip)
            }
        }
        return result
    }

    private func reportTrashed(_ removal: Removal, _ result: TrashResult) {
        if !result.moved.isEmpty {
            notice = "Moved \(describe(Set(result.moved.map(\.id)), in: removal.before)) to the Trash."
            // Put Back needs to know where every file went. Without that, the Trash's own Put Back still works.
            if result.trashed.count == result.moved.count {
                var removal = removal
                removal.trashed = result.trashed.merging(result.originals) { clip, _ in clip }
                self.removal = removal
            }
        }
        if !result.failed.isEmpty {
            warning = "Couldn't move to the Trash: \(result.failed.map(\.name).joined(separator: ", "))"
        }
    }

    // Removes the rows and, if that empties the selection, selects the row that took the first one's place, or else the
    // one before it.
    private func takeOut(_ ids: Set<UUID>) -> Removal? {
        let before = items
        guard let first = before.firstIndex(where: { ids.contains($0.id) }) else { return nil }
        let removal = Removal(before: before, selection: selection, removed: ids.intersection(before.map(\.id)),
                              thumbnails: thumbnails.filter { ids.contains($0.key) })
        let wasSelected = !selection.isEmpty
        items.removeAll { ids.contains($0.id) }
        for id in ids {
            thumbnails[id] = nil
        }
        if wasSelected, selection.isEmpty, !items.isEmpty {
            selection = [items[min(first, items.count - 1)].id]
        }
        clearResult()
        return removal
    }

    // “Take 3.mov”, the “Before…” title card, 3 clips, or 2 clips and 1 title card.
    private func describe(_ ids: Set<UUID>, in list: [SessionItem]) -> String {
        let chosen = list.filter { ids.contains($0.id) }
        if chosen.count == 1, let item = chosen.first {
            let text = item.card?.text.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return item.clip.map { "“\($0.name)”" } ?? (text.isEmpty ? "the empty title card" : "the “\(text)” title card")
        }
        let clipCount = chosen.filter { $0.clip != nil }.count
        let cardCount = chosen.count - clipCount
        let clipsPart = clipCount == 1 ? "1 clip" : "\(clipCount) clips"
        let cardsPart = cardCount == 1 ? "1 title card" : "\(cardCount) title cards"
        return cardCount == 0 ? clipsPart : clipCount == 0 ? cardsPart : "\(clipsPart) and \(cardsPart)"
    }

    func move(from source: IndexSet, to destination: Int) {
        items.move(fromOffsets: source, toOffset: destination)
        isManuallyOrdered = true
        hasDraggedClips = true
        clearResult()
    }

    func sortByDate() {
        sortClipsKeepingCards()
        isManuallyOrdered = false
        clearResult()
    }

    // Puts the clips in recording order, leaving each title card where it is.
    private func sortClipsKeepingCards() {
        var sorted = clips.sorted(by: Clip.chronological).makeIterator()
        items = items.map { item in
            item.clip == nil ? item : sorted.next().map { .clip($0) } ?? item
        }
    }

    var hasBeforeAndAfter: Bool {
        titleCards.contains { $0.role != nil }
    }

    // Before & After is for two clips, one from before a change and one from after.
    var canAddBeforeAndAfter: Bool {
        clips.count == 2 && !hasBeforeAndAfter
    }

    // On: "Before…" above the first clip and "After…" between the two. Off: removes those two, and no other cards.
    func toggleBeforeAndAfter() {
        if hasBeforeAndAfter {
            items.removeAll { $0.card?.role != nil }
        } else {
            guard canAddBeforeAndAfter else { return }
            items.insert(.card(TitleCard(text: "Before…", role: .before)), at: 0)
            let after = items.firstIndex { $0.clip != nil }.map { $0 + 1 } ?? items.count
            items.insert(.card(TitleCard(text: "After…", role: .after)), at: after)
        }
        clearResult()
    }

    // After the selected row, or at the end.
    func addTitleCard() {
        let card = TitleCard(text: "Title")
        let index = items.lastIndex { selection.contains($0.id) }.map { $0 + 1 } ?? items.count
        items.insert(.card(card), at: index)
        clearResult()
    }

    func updateCard(_ id: UUID, _ change: (inout TitleCard) -> Void) {
        guard let index = items.firstIndex(where: { $0.id == id }), var card = items[index].card else { return }
        change(&card)
        items[index] = .card(card)
        clearResult()
    }

    // Searches that unfinished exports still need are kept.
    func clear() {
        let needed = clipsInUse
        textSearches.values.filter { !needed.contains($0.url) }.forEach { $0.cancel() }
        textSearches = textSearches.filter { needed.contains($0.key) }
        sessionNumber += 1
        items = []
        thumbnails = [:]
        isManuallyOrdered = false
        warning = nil
        sessionRecordings = []
        sessionOutputs = []
        readyFiles = []
        stopFollowing()
        drawnBoxes = [:]
        // The list still shows the videos that were saved, so what they redact can still be checked.
        hiddenRecords = hiddenRecords.filter { SafeFile.exists($0.key) }
    }

    enum ClearAction {
        case keepFiles
        case moveClips
        case moveEverything
    }

    // The combined videos that still exist, other than any that were added back in as clips.
    var existingOutputs: [URL] {
        let clipURLs = Set(clips.map(\.url))
        return sessionOutputs.filter { !clipURLs.contains($0) && FileManager.default.fileExists(atPath: $0.path) }
    }

    // Every file the session made that's still there, other than any added back in as a clip: its videos and screenshots.
    var madeFiles: [URL] {
        let clipURLs = Set(clips.map(\.url))
        var files: [URL] = []
        for file in sessionOutputs + readyFiles where !clipURLs.contains(file) && !files.contains(file)
            && FileManager.default.fileExists(atPath: file.path) {
            files.append(file)
        }
        return files
    }

    // "the saved video, “Demo.mp4”" or "the 2 videos and 3 screenshots saved in this session", and the word for a button.
    private static func describe(_ files: [URL]) -> (phrase: String, kind: String) {
        let shots = files.filter(isImage).count, videos = files.count - shots
        if files.count == 1 {
            return shots == 1 ? ("the screenshot, “\(files[0].lastPathComponent)”", "Screenshot")
                : ("the saved video, “\(files[0].lastPathComponent)”", "Video")
        }
        let counts = [(videos, "video"), (shots, "screenshot")].filter { $0.0 > 0 }.map { "\($0.0) \($0.1)\($0.0 == 1 ? "" : "s")" }
        return ("the \(counts.joined(separator: " and ")) saved in this session", videos == 0 ? "Screenshots" : shots == 0 ? "Videos" : "Files")
    }

    // Each choice says what it moves, so "everything" can't be taken to mean the whole folder. Keep Files comes first.
    var clearPrompt: (title: String, message: String, choices: [(label: String, action: ClearAction)]) {
        let count = clips.count
        let made = madeFiles
        let (phrase, kind) = Self.describe(made)
        let originals = made.contains { keptOriginal(of: $0) != nil } ? " Any originals kept for them go too." : ""
        guard count > 0 else {
            let message = made.count == 1 ? "Keep Files leaves \(phrase), where it is. Move \(kind) to Trash moves it."
                : "Keep Files leaves \(phrase) where they are. Move \(kind) to Trash moves them."
            return ("Clear this session?", message + originals + " You can put back anything moved to the Trash.",
                    [("Keep Files", .keepFiles), ("Move \(kind) to Trash", .moveEverything)])
        }
        let title = isCombined || !existingOutputs.isEmpty ? "Clear this session?"
            : count == 1 ? "Clear this session without compressing its clip?"
            : "Clear this session without combining its \(count) clips?"
        var message = "Keep Files leaves every file where it is. "
            + (count == 1 ? "Move Clips to Trash moves the clip in the list" : "Move Clips to Trash moves the \(count) clips in the list")
        let added = clips.filter { !sessionRecordings.contains($0.url) }.count
        if added == count {
            message += count == 1 ? ", which you added from elsewhere" : ", all added from elsewhere"
        } else if added > 0 {
            message += ", including \(added) you added from elsewhere"
        }
        message += "."
        if !made.isEmpty {
            message += " Move Everything to Trash moves \(count == 1 ? "the clip" : "the clips") and \(phrase).\(originals)"
        }
        message += (made.isEmpty ? "" : " Nothing else is touched.") + " You can put back anything moved to the Trash."
        if clips.contains(where: { clipsInUse.contains($0.url) }) {
            message += " Clips in videos that are still being saved stay where they are."
        }
        var choices: [(label: String, action: ClearAction)] = [("Keep Files", .keepFiles), ("Move Clips to Trash", .moveClips)]
        if !made.isEmpty {
            choices.append(("Move Everything to Trash", .moveEverything))
        }
        return (title, message, choices)
    }

    // Ends the session, asking what to do with its files.
    func clearSession() {
        guard !clips.isEmpty || !madeFiles.isEmpty else {
            clearSession(.keepFiles)
            return
        }
        let prompt = clearPrompt
        let alert = NSAlert()
        alert.messageText = prompt.title
        alert.informativeText = prompt.message
        for (index, choice) in prompt.choices.enumerated() {
            let button = alert.addButton(withTitle: choice.label)
            // Return keeps the files, set here rather than left to NSAlert's own default.
            if index == 0 {
                button.keyEquivalent = "\r"
            } else {
                button.hasDestructiveAction = true
            }
        }
        alert.addButton(withTitle: "Cancel")
        present(alert) { [weak self] response in
            let choice = response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
            guard prompt.choices.indices.contains(choice) else { return }
            self?.clearSession(prompt.choices[choice].action)
        }
    }

    // Only files the session knows about are moved: its clips, the videos combined from them, and its screenshots.
    func clearSession(_ action: ClearAction) {
        let all = switch action {
        case .keepFiles: [URL]()
        case .moveClips: clips.map(\.url)
        case .moveEverything: clips.map(\.url) + madeFiles
        }
        let inUse = clipsInUse
        let files = all.filter { !inUse.contains($0) && keptOriginal(of: $0).map(inUse.contains) != true }
        let kept = all.count - files.count
        var failed: [String] = []
        for file in files {
            do {
                _ = try trashWithOriginal(file)
            } catch {
                failed.append(file.lastPathComponent)
            }
        }
        clear()
        state = .idle
        let moved = files.count - failed.count
        notice = moved == 0 ? nil : moved == 1 ? "Moved 1 file to the Trash." : "Moved \(moved) files to the Trash."
        if kept > 0 {
            notice = (notice.map { $0 + " " } ?? "") + (kept == 1 ? "Kept 1 clip that's still being saved." : "Kept \(kept) clips that are still being saved.")
        }
        if !failed.isEmpty {
            warning = "Couldn't move to the Trash: \(failed.joined(separator: ", "))"
        }
    }

    private var isCombined: Bool {
        if case .done = state { true } else { false }
    }

    var isDateOrdered: Bool {
        !isManuallyOrdered
    }

    // Title cards, the dog and boxes over hidden text have to be drawn into the video, so a session with any of them
    // can't be joined as is. Until the search is done, hidden text counts as found.
    var canCombineWithoutCompressing: Bool {
        !opensOnDog && titleCards.isEmpty && EncodeJob.canJoin(clips)
            && clips.allSatisfy { hiddenTextTracks(for: $0)?.isEmpty == true && drawnBoxes[$0.url, default: []].isEmpty }
    }

    // Clips whose files were moved, renamed or deleted after they were added, named so they can be found.
    var missingClipsProblem: String? {
        let missing = clips.filter { !FileManager.default.fileExists(atPath: $0.url.path) }.map(\.name)
        if missing.count == 1 {
            return "\(missing[0]) can't be found. It may have been moved, renamed or deleted. Remove it from the list, or add it again from where it is now."
        } else if missing.count > 1 {
            return "\(missing.count) clips can't be found: \(missing.joined(separator: ", ")). They may have been moved, renamed or deleted. Remove them from the list, or add them again from where they are now."
        }
        return nil
    }

    // The Combine button's titles. While a video saves, the button stays clickable and adds another to the queue, so it
    // says so.
    var combineTitle: String {
        isExporting ? "Save Another" : clips.count == 1 ? "Compress" : "Combine & Compress"
    }

    var joinTitle: String {
        isExporting ? "Save Another Without Compressing" : "Combine Without Compressing"
    }

    // Adds an export of the session as it is now to the queue, unless it can't start. The session can change straight away.
    @discardableResult
    func encode(to output: URL, compressing: Bool = true) -> Bool {
        guard tools != nil, let first = clips.first else { return false }
        if let missingClipsProblem {
            state = .failed(missingClipsProblem)
            return false
        }
        guard !exports.contains(where: { $0.isActive && $0.output == output }) else {
            state = .failed("“\(output.lastPathComponent)” is already being saved. Choose a different name, or wait until it's done.")
            return false
        }
        // A clip replaced since it was searched is searched again, and one whose search failed gets another try.
        for clip in clips {
            textSearches[clip.url]?.checkFile()
            textSearches[clip.url]?.forgetFailure()
        }
        let texts = activeHiddenText
        // Joining as is can't cover text, so it's only for clips where none was found.
        let boxes = Dictionary(uniqueKeysWithValues: clips.compactMap { clip in
            drawnBoxes[clip.url].flatMap { $0.isEmpty ? nil : (clip.id, $0) }
        })
        let export = Export(output: output, items: items, size: outputSize, quality: quality, texts: texts,
                            joins: !compressing && canCombineWithoutCompressing, session: sessionNumber, boxes: boxes,
                            opensOnDog: opensOnDog)
        export.picture = thumbnails[first.id]
        exports.append(export)
        state = .idle
        let clipCount = export.clips.count == 1 ? "1 clip" : "\(export.clips.count) clips"
        log("Queued “\(export.name)”: \(clipCount), \(formatDuration(export.duration))"
            + (texts.isEmpty ? "" : ", redacting \(texts.count == 1 ? "1 text" : "\(texts.count) texts")"))
        startNextExport()
        return true
    }

    // One at a time, so each export has the whole Mac.
    func startNextExport() {
        guard runningExport == nil, let next = exports.first(where: { $0.status == .waiting }) else { return }
        next.status = .running
        next.startedAt = Date()
        next.activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Saving a video")
        log("Started “\(next.name)”")
        if !next.texts.isEmpty || !next.boxes.isEmpty, !next.joins {
            redact(next)
        } else {
            startFFmpeg(next)
        }
        updateSearches()
    }

    private func setStage(_ export: Export, _ stage: String) {
        guard stage != export.stage else { return }
        if let previous = export.stage {
            log("“\(export.name)”: \(previous) took \(formatDuration(Date().timeIntervalSince(export.stageStartedAt)))")
        }
        export.stage = stage
        export.stageStartedAt = Date()
        log("“\(export.name)”: \(stage)")
    }

    // Finishes looking for the text, writes a covered copy of each clip it was found in or has boxes drawn on, then
    // hands the copies to FFmpeg in place of those clips. Searching, covering and compressing share one progress bar.
    private func redact(_ export: Export) {
        let stop = CancelFlag()
        export.coverStop = stop
        let texts = export.texts
        let clips = export.clips
        let searchSeconds = clips.filter { needsSearch($0, for: texts) }.reduce(0) { $0 + $1.duration }
        let searchShare = Export.shares(searching: searchSeconds, redacting: export.clips.reduce(0) { $0 + $1.duration },
                                        total: export.duration).search
        Task {
            var covered: [UUID: Clip] = [:]
            var redacting: String?
            var failure: String?
            do {
                updateSearches()
                let total = max(clips.reduce(0) { $0 + $1.duration }, 0.001)
                while !export.cancelled, clips.contains(where: { needsSearch($0, for: texts) }) {
                    let left = clips.filter { needsSearch($0, for: texts) }.reduce(0) { $0 + $1.duration }
                    let searching = clips.first { textSearches[$0.url]?.isBusy == true }
                    let current = searching.map { (textSearches[$0.url]?.progress ?? 0) * $0.duration } ?? 0
                    export.progress = searchShare * min(max((total - left + current) / total, 0), 1)
                    if let searching, textSearches[searching.url]?.isPreparing == true {
                        setStage(export, "Getting text recognition ready, once, for about a minute")
                    } else if let searching, let index = clips.firstIndex(of: searching) {
                        setStage(export, clips.count == 1 ? "Looking through the clip" : "Looking through clip \(index + 1) of \(clips.count)")
                    } else {
                        setStage(export, "Waiting to look for text")
                    }
                    try? await Task.sleep(for: .milliseconds(200))
                }
                if export.cancelled { throw CancellationError() }
                if let failed = clips.first(where: { textSearches[$0.url]?.failure != nil }), let reason = textSearches[failed.url]?.failure {
                    throw ProbeError(Self.searchFailureMessage(clip: failed.name, reason: reason))
                }
                var tracks: [UUID: [TextTrack]] = [:]
                for clip in clips {
                    guard let found = hiddenTextTracks(for: clip, texts: texts) else {
                        throw ProbeError("Couldn't look for text in “\(clip.name)”. Combine again to look once more.")
                    }
                    if !found.isEmpty { tracks[clip.id] = found }
                }
                export.record = hiddenRecord(items: export.items, texts: texts, tracks: tracks, boxes: export.boxes, size: export.size)

                let covering = clips.filter { tracks[$0.id] != nil || export.boxes[$0.id] != nil }
                let coverTotal = max(covering.reduce(0) { $0 + $1.duration }, 0.001)
                // Split what's left of the bar now that it's known which clips need a covered copy.
                let rest = Export.shares(searching: 0, redacting: covering.isEmpty ? 0 : coverTotal, total: export.duration).cover
                let coverShare = (1 - searchShare) * rest
                var done = 0.0
                for clip in covering {
                    redacting = clip.name
                    let number = (clips.firstIndex(of: clip) ?? 0) + 1
                    setStage(export, clips.count == 1 ? "Redacting the clip" : "Redacting clip \(number) of \(clips.count)")
                    let copy = FileManager.default.temporaryDirectory.appendingPathComponent("screen-stitch-covered-\(UUID().uuidString).mov")
                    export.coverCopies.append(copy)
                    let before = done
                    try await TextCover.write(clip.url, covering: tracks[clip.id] ?? [], drawn: export.boxes[clip.id] ?? [], to: copy, progress: { value in
                        Task { @MainActor in export.progress = searchShare + coverShare * (before + value * clip.duration) / coverTotal }
                    }, stop: stop, pause: export.coverPause)
                    done += clip.duration
                    // Read back rather than assumed, since the copy only has the streams AVFoundation could carry over.
                    guard let tools, let copied = await Prober.probeAll([copy], ffprobe: tools.ffprobe).first?.1 else {
                        throw ProbeError("Couldn't read “\(clip.name)” after redacting its text.")
                    }
                    covered[clip.id] = copied
                }
                // Cancel can land while the last copy is finishing.
                if export.cancelled { throw CancellationError() }
                export.progressBase = searchShare + coverShare
            } catch {
                export.coverCopies.forEach { try? FileManager.default.removeItem(at: $0) }
                export.coverCopies = []
                export.record = nil
                if !(export.cancelled || error is CancellationError) {
                    let place = redacting.map { " in “\($0)”" } ?? ""
                    failure = (error as? ProbeError)?.errorDescription ?? "Couldn't redact the text\(place): \(error.localizedDescription)"
                }
            }
            export.coverStop = nil
            if let failure {
                end(export, .failed(failure))
            } else if export.cancelled {
                end(export, .cancelled)
            } else {
                let copies = export.coverCopies
                export.coverCopies = []
                startFFmpeg(export, replacing: covered, temporaryFiles: copies)
            }
        }
    }

    private func startFFmpeg(_ export: Export, replacing covered: [UUID: Clip] = [:], temporaryFiles copies: [URL] = []) {
        guard let tools else { return }
        let temporary = FileManager.default.temporaryDirectory
        let clips = export.clips
        let unfinished = Self.unfinishedFile(for: export.output)
        var job: EncodeJob
        do {
            if export.joins {
                job = EncodeJob(clips: clips, size: export.size, quality: export.quality, output: unfinished)
                let list = temporary.appendingPathComponent("screen-stitch-\(UUID().uuidString).txt")
                try job.concatList.write(to: list, atomically: true, encoding: .utf8)
                job.mode = .join(list: list)
                job.temporaryFiles = [list]
            } else {
                let (width, height, _) = EncodeJob.canvas(for: clips, size: export.size)
                var images: [URL] = []
                let segments: [EncodeJob.Segment] = try export.items.map { item in
                    switch item {
                    case let .clip(clip):
                        return .clip(covered[clip.id] ?? clip)
                    case let .card(card):
                        let image = temporary.appendingPathComponent("screen-stitch-card-\(UUID().uuidString).png")
                        let drawn = DogIntro.isDog(card) ? DogIntro.png(width: width, height: height)
                            : TitleCardImage.png(card, width: width, height: height)
                        guard let data = drawn else {
                            throw CocoaError(.fileWriteUnknown)
                        }
                        try data.write(to: image)
                        images.append(image)
                        return .card(card, image: image)
                    }
                }
                job = EncodeJob(segments: segments, size: export.size, quality: export.quality, output: unfinished)
                job.temporaryFiles = images + copies
            }
        } catch {
            copies.forEach { try? FileManager.default.removeItem(at: $0) }
            end(export, .failed("Couldn't \(clips.count == 1 ? "compress the clip" : "combine the clips"): \(error.localizedDescription)"))
            return
        }
        setStage(export, export.joins ? "Joining" : clips.count == 1 ? "Compressing" : "Combining and compressing")
        let run = FFmpegRun()
        let base = export.progressBase
        do {
            try run.start(
                ffmpeg: tools.ffmpeg,
                arguments: job.arguments,
                duration: job.duration,
                onProgress: { value in Task { @MainActor in export.progress = base + (1 - base) * value } },
                onExit: { status, errors in Task { @MainActor in self.finish(export, status: status, errors: errors) } }
            )
        } catch {
            job.temporaryFiles.forEach { try? FileManager.default.removeItem(at: $0) }
            end(export, .failed("Couldn't start FFmpeg: \(error.localizedDescription)"))
            return
        }
        if recording.isCapturing {
            run.setBackground(true)
        }
        export.run = run
        export.job = job
        export.progress = base
    }

    func cancel() {
        if let runningExport {
            cancel(runningExport)
        }
    }

    func cancel(_ export: Export) {
        switch export.status {
        case .waiting:
            end(export, .cancelled)
        case .running:
            export.cancelled = true
            export.coverStop?.set()
            export.run?.forceStop()
        default:
            break
        }
    }

    func abortForQuit() {
        textSearches.values.forEach { $0.cancel() }
        for export in exports where export.status == .running {
            export.cancelled = true
            export.coverStop?.set()
            export.coverCopies.forEach { try? FileManager.default.removeItem(at: $0) }
            if let run = export.run, let job = export.job {
                run.forceStopAndWait()
                removePartialOutput(of: job)
            }
        }
    }

    private func removePartialOutput(of job: EncodeJob) {
        (job.temporaryFiles + [job.output]).forEach { try? FileManager.default.removeItem(at: $0) }
    }

    // The whole video gets its name only now. If another file has taken it meanwhile, the video is numbered instead.
    private func putInPlace(_ unfinished: URL, for export: Export) throws {
        let folder = export.output.deletingLastPathComponent(), name = export.output.deletingPathExtension().lastPathComponent
        // The video it replaces goes to the Trash first. If it can't, both stay.
        let old = export.output
        var oldInTrash: URL?
        if let replaces = export.replaces, FileStamp(of: old)?.isSameFile(as: replaces) == true {
            oldInTrash = try? moveToTrash(old)
        }
        for _ in 0..<100 {
            ignoreWhileWatching(export.output)
            do {
                return try SafeFile.move(unfinished, to: export.output)
            } catch CocoaError.fileWriteFileExists {
                export.output = freeOutput(named: name, in: folder)
            } catch {
                if let oldInTrash { try? SafeFile.move(oldInTrash, to: old) }
                throw error
            }
        }
        throw CocoaError(.fileWriteFileExists)
    }

    // Standardizing only strips /private from paths that exist, so it's done on the folder.
    func ignoreWhileWatching(_ file: URL) {
        seenFiles.insert(file.deletingLastPathComponent().standardizedFileURL.appendingPathComponent(file.lastPathComponent))
    }

    private func finish(_ export: Export, status: Int32, errors: String) {
        guard let job = export.job else { return }
        export.run = nil
        export.job = nil
        job.temporaryFiles.forEach { try? FileManager.default.removeItem(at: $0) }
        if export.cancelled {
            removePartialOutput(of: job)
            end(export, .cancelled)
        } else if status == 0 {
            do {
                try putInPlace(job.output, for: export)
            } catch {
                removePartialOutput(of: job)
                end(export, .failed("Couldn't save “\(export.name)”: \(error.localizedDescription)"))
                return
            }
            let output = export.output.standardizedFileURL
            let bytes = (try? FileManager.default.attributesOfItem(atPath: output.path)[.size] as? NSNumber)?.int64Value ?? 0
            export.progress = 1
            hiddenRecords[output] = export.record
            checkedVideos.remove(output)
            if export.isSingle {
                finishSingle(export)
            } else {
                stitchedVideos.append(output)
                markStitched(export)
            }
            if !export.isSingle, export.session == sessionNumber {
                // An export from a session that has since been cleared isn't added to the new one.
                sessionOutputs.removeAll { $0 == output }
                sessionOutputs.append(output)
                addReady(output)
                state = .done(output: output, outputBytes: bytes, inputBytes: export.clips.reduce(0) { $0 + $1.fileSize })
            }
            NSApp?.requestUserAttention(.informationalRequest)
            end(export, .done(outputBytes: bytes))
            announce(export, bytes: bytes)
        } else {
            removePartialOutput(of: job)
            let action = job.clips.count == 1 ? "compress the clip" : "combine the clips"
            end(export, .failed(errors.isEmpty
                ? "Couldn't \(action) (FFmpeg exited with status \(status))."
                : "Couldn't \(action). FFmpeg reported:\n\(errors)"))
        }
    }

    private func end(_ export: Export, _ status: Export.Status) {
        let took = export.startedAt.map { " after \(formatDuration(Date().timeIntervalSince($0)))" } ?? ""
        export.status = status
        export.stage = nil
        if let activity = export.activity {
            ProcessInfo.processInfo.endActivity(activity)
            export.activity = nil
        }
        switch status {
        case .done: log("Saved “\(export.name)”\(took)")
        case let .failed(message):
            log("“\(export.name)” failed\(took): \(message)")
            if !export.isSingle, export.session == sessionNumber {
                state = .failed(message)
            }
        case .cancelled: log("Canceled “\(export.name)”\(took)")
        default: break
        }
        startNextExport()
        updateSearches()
    }

    // Any change to the list ends what the full card and a removal's Undo describe.
    private func clearResult() {
        state = .idle
        if removal != nil {
            notice = nil
        }
    }
}
