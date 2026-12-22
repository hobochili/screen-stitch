import SwiftUI

@main
enum Launcher {
    static func main() {
        let arguments = Array(CommandLine.arguments.dropFirst())
        if arguments.first == "--cli" {
            CLI.run(Array(arguments.dropFirst()))
        } else if arguments.first == "--find-text" {
            TextFinder.runAsWorker(Array(arguments.dropFirst()))
        } else {
            ScreenStitchApp.main()
        }
    }
}

struct ScreenStitchApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        Window("Screen Stitch", id: "main") {
            ContentView()
                .environment(appDelegate.model)
        }
        .defaultSize(width: 900, height: 600)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(replacing: .appInfo) {
                AppCommands(model: appDelegate.model)
            }
            CommandGroup(after: .newItem) {
                FileCommands(model: appDelegate.model)
            }
            CommandGroup(after: .pasteboard) {
                EditCommands(model: appDelegate.model)
            }
            CommandMenu("Record") {
                RecordCommands(model: appDelegate.model)
            }
            CommandGroup(before: .toolbar) {
                PageCommands(model: appDelegate.model)
            }
        }

        Window("Export Log", id: "export-log") {
            ExportLogView()
                .environment(appDelegate.model)
        }
        .defaultSize(width: 640, height: 420)

        Window("Software Update", id: "updates") {
            UpdateCheckView()
                .environment(appDelegate.model)
        }
        .windowResizability(.contentSize)
        .defaultPosition(.center)

        Settings {
            SettingsView()
                .environment(appDelegate.model)
        }
    }
}

// About, Check for Updates…, and Restart to Update while a newer build waits.
struct AppCommands: View {
    let model: StitchModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("About Screen Stitch") { model.showAbout() }
        Button("Check for Updates…") {
            model.checkForUpdates()
            openWindow(id: "updates")
        }
        if model.update != nil {
            Button("Restart to Update") { model.restartToUpdate() }
                .disabled(model.restartBlocker != nil)
        }
    }
}

struct FileCommands: View {
    let model: StitchModel

    var body: some View {
        let busy = model.recording.isRecording || model.tools == nil || model.page == .library
        Button("Add Videos…") { model.chooseFiles() }
            .keyboardShortcut("o")
            .disabled(model.recording.isRecording || model.tools == nil)
        Button("Redact Image…") { model.chooseImagesToRedact() }
            .keyboardShortcut("o", modifiers: [.command, .shift])
        Toggle("Watch for Recordings", isOn: Binding(get: { model.isWatching }, set: { $0 ? model.startWatching() : model.stopWatching() }))
            .disabled(model.tools == nil || model.page == .library)
        Button("Show Recordings Folder") { model.showRecordingsFolder() }
        Divider()
        Button("Sort by Date") { model.sortByDate() }
            .disabled(busy || model.clips.count < 2)
        Button("Clear Session") { model.clearSession() }
            .keyboardShortcut("n")
            .disabled(busy || (model.clips.isEmpty && model.state == .idle && model.savedVideos.isEmpty))
    }
}

struct EditCommands: View {
    let model: StitchModel

    var body: some View {
        Divider()
        Button("Move to Trash") {
            if model.page == .library {
                model.trashSaved(model.library.map(\.url).filter { model.librarySelection.contains($0) })
            } else {
                model.trashItems(model.selection)
            }
        }
        .keyboardShortcut(.delete, modifiers: .command)
        .disabled(model.recording.isRecording || (model.page == .library ? model.librarySelection.isEmpty : !model.selectionHasClips))
        Button("Redact Text…") { model.showsHideTextList = true }
        let check = model.newestRedactionCheck
        Button("Check Redactions…") { check?() }
            .disabled(check == nil)
    }
}

// Where a recording goes on Stop follows the page, so neither changes while recording.
struct PageCommands: View {
    let model: StitchModel

    var body: some View {
        Button("Show Stitch") { model.page = .stitch }
            .keyboardShortcut("]")
            .disabled(model.recording.isRecording || model.page == .stitch)
        Button("Back") { model.page = .library }
            .keyboardShortcut("[")
            .disabled(model.recording.isRecording || model.page == .library)
        Divider()
    }
}

struct RecordCommands: View {
    let model: StitchModel

    var body: some View {
        let busy = model.tools == nil
        Button(model.recording.isCapturing ? "Stop Recording" : "Record Screen") { model.recording.toggleRecording() }
            .keyboardShortcut("r")
            .disabled(busy || (model.recording.isRecording && !model.recording.isCapturing))
        Button("Record Something Else…") { model.recording.pickTarget() }
            .keyboardShortcut("r", modifiers: [.command, .shift])
            .disabled(busy || model.recording.isRecording)
        Divider()
        Button("Take Screenshot") { model.screenshots.start() }
    }
}
