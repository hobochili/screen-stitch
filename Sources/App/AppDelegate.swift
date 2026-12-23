import AppKit
import Carbon.HIToolbox
import Quartz

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = StitchModel()
    private var terminationSignal: DispatchSourceSignal?
    private var keyMonitor: Any?

    func application(_ application: NSApplication, open urls: [URL]) {
        _ = model.drop(urls)
    }

    // Quit when the main window closes. AppKit's "terminate after last window closed" (SwiftUI turns it on for
    // single-Window apps) also fires when the recording controls go away while the window is hidden, which quit
    // the app on Stop.
    func applicationDidFinishLaunching(_ notification: Notification) {
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { notification in
            guard (notification.object as? NSWindow)?.identifier?.rawValue == "main" else { return }
            RunLoop.main.perform { NSApp.terminate(nil) }
        }

        // Space opens Quick Look from anywhere in the main window, not only when the list has focus, unless text is
        // being typed. ⌘Delete in a title card's text deletes to the start of the line, as in any text field, instead
        // of moving the selected clips to the Trash.
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [model] event in
            let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
            guard let window = event.window, window.identifier?.rawValue == "main" else { return event }
            if Int(event.keyCode) == kVK_Delete, modifiers == .command, let text = window.firstResponder as? NSTextView {
                MainActor.assumeIsolated { text.deleteToBeginningOfLine(nil) }
                return nil
            }
            guard Int(event.keyCode) == kVK_Space, modifiers.isEmpty, !(window.firstResponder is NSText) else { return event }
            return MainActor.assumeIsolated { model.page == .library ? model.toggleLibraryQuickLook() : model.toggleQuickLook() } ? nil : event
        }

        // Quit the normal way on SIGTERM, so an export in progress cleans up.
        signal(SIGTERM, SIG_IGN)
        terminationSignal = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        // Quitting can wait for a recording to finish, which needs the main queue, so it can't run inside one of its blocks.
        terminationSignal?.setEventHandler { RunLoop.main.perform { NSApp.terminate(nil) } }
        terminationSignal?.resume()

        model.updateGlobalShortcuts()
        model.startLookingForUpdates()
        model.loadOriginals()
        // The list reads the saved videos when it shows. On the stitch, Stitched Videos needs their lengths too.
        if model.page == .stitch { model.refreshRecentVideos() }
        let restoring = model.restoreSession()
        Task { [model] in
            await restoring?.value
            model.startDeletingOldOriginals()
        }
        let folder = model.recordingsFolder
        DispatchQueue.global(qos: .utility).async {
            StitchModel.removeLeftoverRedactionFiles()
            StitchModel.removeUnfinishedVideos(in: folder)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        model.updateGlobalShortcuts()
        model.lookForUpdate()
        model.openStitchedIfWaiting()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let unfinished = model.exports.filter(\.isActive)
        if !unfinished.isEmpty {
            let alert = NSAlert()
            alert.messageText = unfinished.count == 1 ? "Quit and stop saving “\(unfinished[0].name)”?" : "Quit and stop saving \(unfinished.count) videos?"
            alert.informativeText = unfinished.count == 1
                ? "The video isn't finished. If you quit, it's deleted and you'll need to combine again."
                : "The videos aren't finished. If you quit, they're deleted and you'll need to combine again."
            alert.addButton(withTitle: "Quit").hasDestructiveAction = true
            alert.addButton(withTitle: "Cancel").keyEquivalent = "\r"
            guard alert.runModal() == .alertFirstButtonReturn else {
                model.reopensAfterQuit = false
                return .terminateCancel
            }
        }
        return model.recording.finishRecordingBeforeQuit { NSApp.reply(toApplicationShouldTerminate: true) } ? .terminateLater : .terminateNow
    }

    func applicationWillTerminate(_ notification: Notification) {
        model.abortForQuit()
        model.saveSession()
        model.reopenAfterQuit()
    }

    // Quick Look asks the responder chain for a controller, and the chain ends at the app delegate.
    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool {
        true
    }

    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = self
        panel.delegate = self
    }

    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = nil
        panel.delegate = nil
    }
}

extension AppDelegate: @preconcurrency QLPreviewPanelDataSource, @preconcurrency QLPreviewPanelDelegate {
    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        model.quickLookItems.count
    }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        let items = model.quickLookItems
        return items.indices.contains(index) ? items[index] as NSURL : nil
    }

    // ↑ and ↓ move the selection, as in the Finder. Several selected files are stepped through in Quick Look itself, so
    // those are left to it.
    func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        let single = model.page == .library
        guard event.type == .keyDown, single ? model.librarySelection.count <= 1 : model.quickLookFiles == nil else { return false }
        let offset: Int
        switch Int(event.keyCode) {
        case kVK_UpArrow: offset = -1
        case kVK_DownArrow: offset = 1
        default: return false
        }
        single ? model.moveLibrarySelection(by: offset) : model.moveSelection(by: offset)
        return true
    }
}
