import SwiftUI

// Everything made, newest first, in Today and Earlier: videos being saved, then videos and screenshots, a row
// each.
struct SingleRecordingView: View {
    @Environment(StitchModel.self) private var model

    var body: some View {
        let files = model.library
        let exports = model.libraryExports
        VStack(spacing: 0) {
            LibraryNotice()
            if files.isEmpty, exports.isEmpty {
                LibraryStart()
            } else {
                LibraryList(files: files, exports: exports)
                CaptureBar()
            }
        }
        .overlay(alignment: .bottom) { TrashedNotice() }
        .animation(.snappy, value: model.justTrashed == nil)
        .onAppear {
            model.deleteOldOriginals()
            model.refreshRecentVideos()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.deleteOldOriginals()
            model.refreshReady()
            model.refreshRecentVideos()
        }
    }
}

// A warning, or where a canceled recording was left, above the list.
struct LibraryNotice: View {
    @Environment(StitchModel.self) private var model

    var body: some View {
        if let warning = model.warning {
            bar { ErrorLine(message: warning) { model.warning = nil } }
        } else if let recording = canceledRecording {
            bar {
                HStack(spacing: 8) {
                    Text(verbatim: "Canceled. The recording is in \(displayPath(recording.deletingLastPathComponent())).")
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([recording]) }
                        .fixedSize()
                    Spacer(minLength: 0)
                    Button { model.singleExport = nil } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.borderless)
                        .foregroundStyle(.tertiary)
                        .help("Dismiss")
                        .accessibilityLabel("Dismiss")
                }
            }
        }
    }

    private var canceledRecording: URL? {
        guard let export = model.singleExport, export.status == .cancelled, let recording = export.clips.first?.url,
              FileManager.default.fileExists(atPath: recording.path) else { return nil }
        return recording
    }

    private func bar(@ViewBuilder _ content: () -> some View) -> some View {
        VStack(spacing: 0) {
            content()
                .font(.callout)
                .controlSize(.small)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
            Divider()
        }
    }
}

struct LibraryStart: View {
    @Environment(StitchModel.self) private var model

    var body: some View {
        VStack(spacing: 0) {
            Spacer()
            Image(systemName: "rectangle.dashed.badge.record")
                .font(.system(size: 46, weight: .light))
                .foregroundStyle(.secondary)
                .padding(.bottom, 16)
            Text("Record Your Screen or Take a Screenshot")
                .font(.title2.weight(.semibold))
                .padding(.bottom, 6)
            Text("Everything you make shows here, ready to drag into a message or a form.")
                .foregroundStyle(.secondary)
                .padding(.bottom, 24)
            HStack(spacing: 12) {
                Button { model.recording.startRecording() } label: {
                    Label("Record Screen", systemImage: "record.circle")
                        .padding(.horizontal, 6)
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                TakeScreenshotButton()
            }
            .controlSize(.extraLarge)
            .disabled(model.recording.isRecording)
            .padding(.bottom, 18)
            if model.useGlobalShortcuts {
                Text(verbatim: "\(model.recordCombo.label) records and \(model.screenshotCombo.label) takes a screenshot, from any app.")
                    .font(.callout)
                    .foregroundStyle(.tertiary)
            }
            Spacer()
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct LibraryList: View {
    @Environment(StitchModel.self) private var model
    let files: [RecentVideo]
    let exports: [Export]

    var body: some View {
        @Bindable var model = model
        let today = files.filter { Calendar.current.isDateInToday($0.date) }
        let earlier = files.filter { !Calendar.current.isDateInToday($0.date) }
        ScrollViewReader { proxy in
            List(selection: $model.librarySelection) {
                if !exports.isEmpty || !today.isEmpty {
                    Section("Today") {
                        ForEach(exports) { export in
                            ExportItemRow(export: export)
                                .selectionDisabled()
                        }
                        ForEach(today) { LibraryFileRow(file: $0) }
                    }
                }
                if !earlier.isEmpty {
                    Section("Earlier") {
                        ForEach(earlier) { LibraryFileRow(file: $0) }
                    }
                }
            }
            .listStyle(.inset)
            .contextMenu(forSelectionType: URL.self) { picked in
                LibraryMenu(files: files.map(\.url).filter { picked.contains($0) })
            } primaryAction: { picked in
                files.map(\.url).filter { picked.contains($0) }.forEach { NSWorkspace.shared.open($0) }
            }
            // On the next turn, once the list has the new row.
            .onChange(of: exports.first?.id) { _, id in
                if let id { DispatchQueue.main.async { proxy.scrollTo(id) } }
            }
            .onChange(of: model.savedHighlight, initial: true) { _, highlight in
                if highlight != nil, let file = model.justSaved?.file { DispatchQueue.main.async { proxy.scrollTo(file) } }
            }
        }
    }
}

// The same menu for one file or several selected, as in the Finder.
struct LibraryMenu: View {
    @Environment(StitchModel.self) private var model
    let files: [URL]

    var body: some View {
        if !files.isEmpty {
            Button(files.count == 1 ? "Open" : "Open \(files.count) Files") { files.forEach { NSWorkspace.shared.open($0) } }
            Button("Quick Look") {
                model.quickLookFiles = files
                model.showQuickLook()
            }
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting(files) }
            Button("Copy") { model.copyReady(files) }
            ShareLink("Share…", items: files)
            if files.count == 1, let file = files.first, model.hiddenRecord(for: file)?.isEmpty == false {
                Button("Check Redactions…") { model.checkHiddenText(in: file) }
            }
            let (originals, isUnredacted) = model.originalsToOffer(for: files)
            if !originals.isEmpty {
                let recordings = files.filter(model.canSearchAgain)
                Button("Search Again") { model.searchAgain(in: recordings) }
                    .disabled(recordings.isEmpty)
            }
            let videos = model.videosToStitch(from: files)
            if model.page == .library, model.tools != nil, !videos.isEmpty {
                Button(model.stitchTitle(for: videos)) { model.stitchFromList(videos) }
                    .disabled(model.recording.isRecording)
            }
            if !originals.isEmpty {
                Divider()
                Button(StitchModel.showOriginalsTitle(originals.count, of: files.count)) { model.showOriginals(originals) }
                Button(StitchModel.copyOriginalsTitle(originals.count, of: files.count, isUnredacted: isUnredacted)) {
                    model.copyOriginals(originals)
                }
            }
            Divider()
            if files.count == 1, let file = files.first {
                Button("Rename…") { model.startRenaming(file) }
            }
            if files.allSatisfy(model.canRemoveFromLibrary) {
                Button("Remove from List") { model.removeReady(files) }
            }
            Button("Move to Trash") { model.trashSaved(files) }
        }
    }
}

struct LibraryFileRow: View {
    @Environment(StitchModel.self) private var model
    @Environment(\.controlActiveState) private var activity
    @Environment(\.colorScheme) private var colorScheme
    let file: RecentVideo

    var body: some View {
        let url = file.url
        let isSaved = model.justSaved?.file == url
        let highlight = isSaved ? model.savedHighlight : nil
        row(isSaved: isSaved)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color.accentColor.opacity(highlight == nil ? 0 : colorScheme == .dark ? 0.25 : 0.13))
                    .padding(.horizontal, -8)
            )
            .task(id: activity == .inactive || model.hasOpenSheet ? nil : highlight) {
                await fade(highlight)
            }
    }

    // The highlight fades once it's been in view for a few seconds, not while a sheet or another app is in front.
    private func fade(_ highlight: UUID?) async {
        guard let highlight, activity != .inactive, !model.hasOpenSheet else { return }
        try? await Task.sleep(for: .seconds(4))
        guard !Task.isCancelled, model.savedHighlight == highlight else { return }
        withAnimation(.easeOut(duration: 1)) { model.savedHighlight = nil }
    }

    @ViewBuilder private func row(isSaved: Bool) -> some View {
        let url = file.url, details = details
        let buttons = [
            RowButton(symbol: "eye", label: "Quick Look") { model.previewLibrary(url) },
            RowButton(symbol: "doc.on.doc", label: "Copy") { model.copyReady(model.libraryTargets(url)) },
            RowButton(symbol: "trash", label: "Move to Trash") { model.trashSaved(model.libraryTargets(url)) },
        ]
        if model.renaming?.file == url {
            ItemRow(buttons: buttons) {
                picture
            } details: {
                VStack(alignment: .leading, spacing: 3) {
                    RenameField()
                        .frame(maxWidth: 320)
                    ItemText(title: nil, detail: details[0], shorterDetails: Array(details.dropFirst()),
                             badge: model.redactionBadge(for: url), isSaved: isSaved)
                }
            } input: {
                EmptyView()
            }
        } else {
            ItemRow(title: ItemText.title(of: url), detail: details[0], shorterDetails: Array(details.dropFirst()),
                    badge: model.redactionBadge(for: url), isSaved: isSaved,
                    actions: isSaved ? AnyView(SavedActions(file: url)) : nil, buttons: buttons) {
                picture
            } input: {
                LibraryFileInput(file: url, model: model)
            }
        }
    }

    private var picture: some View {
        ItemPicture(image: model.videoThumbnails[file.url], duration: file.isScreenshot ? nil : file.duration)
    }

    // "9:30 AM · 2880×1800 · 388 KB" for a screenshot today, "Yesterday at 4:52 PM · 2.9 MB" for an earlier video, whose
    // length is on its picture. A recording that has its original gives both sizes, and shorter ways to say so.
    private var details: [String] {
        let size = file.isScreenshot ? file.pixels.map { "\(Int($0.width))×\(Int($0.height))" } : nil
        let count = model.justSaved.flatMap { $0.file == file.url && $0.clipCount > 1 ? "\($0.clipCount) clips" : nil }
        let sizes = model.shownOriginals[file.url]?.sizes(video: file.bytes, forGood: model.keepsOriginals) ?? [formatBytes(file.bytes)]
        return sizes.map { ([ItemText.when(file.date), size, count, $0] as [String?]).compactMap { $0 }.joined(separator: " · ") }
    }
}

extension StitchModel {
    func redactionBadge(for file: URL) -> ItemBadge? {
        guard let record = hiddenRecord(for: file), !record.isEmpty else { return nil }
        let missing = record.missing
        if !missing.isEmpty {
            return ItemBadge(text: Self.notFoundLine(missing.map { "“\($0)”" }), kind: .warns)
        }
        return ItemBadge(text: Self.redactsLine(record))
    }
}

// The next steps for the video just saved. Checking what's covered is prominent until it's been done.
struct SavedActions: View {
    @Environment(StitchModel.self) private var model
    let file: URL

    var body: some View {
        HStack(spacing: 8) {
            if model.hiddenRecord(for: file)?.isEmpty == false {
                CheckRedactionsButton(video: file)
            }
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([file]) }
        }
        .controlSize(.small)
        .fixedSize()
    }
}

struct CheckRedactionsButton: View {
    @Environment(StitchModel.self) private var model
    let video: URL

    var body: some View {
        let button = Button("Check Redactions…") { model.checkHiddenText(in: video) }
        if model.checkedVideos.contains(video.standardizedFileURL) {
            button
        } else {
            button.buttonStyle(.borderedProminent)
        }
    }
}

// Return or a click elsewhere renames the file, and Esc leaves it as it was. It's AppKit's, since SwiftUI can't put the
// keyboard in a field inside a list.
struct RenameField: NSViewRepresentable {
    @Environment(StitchModel.self) private var model

    func makeNSView(context: Context) -> Field {
        let field = Field(string: model.renaming?.name ?? "")
        field.bezelStyle = .roundedBezel
        field.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .medium)
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.delegate = context.coordinator
        field.setAccessibilityLabel("Name")
        return field
    }

    func updateNSView(_ field: Field, context: Context) {}

    func makeCoordinator() -> Coordinator {
        Coordinator(model: model)
    }

    final class Field: NSTextField {
        // On the next turn, once the menu that opened it has given the keyboard back to the list.
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            DispatchQueue.main.async { [weak self] in self?.selectText(nil) }
        }
    }

    @MainActor final class Coordinator: NSObject, NSTextFieldDelegate {
        private let model: StitchModel

        init(model: StitchModel) {
            self.model = model
        }

        func controlTextDidChange(_ notification: Notification) {
            model.renaming?.name = (notification.object as? NSTextField)?.stringValue ?? ""
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.insertNewline): model.finishRenaming()
            case #selector(NSResponder.cancelOperation): model.renaming = nil
            default: return false
            }
            // A taken name keeps the field open. Otherwise the list gets the keyboard back.
            if model.renaming == nil,
               let list = sequence(first: control as NSView, next: \.superview).first(where: { $0 is NSTableView }) {
                control.window?.makeFirstResponder(list)
            }
            return true
        }

        func controlTextDidEndEditing(_ notification: Notification) {
            model.finishRenaming()
        }
    }
}

// A video waiting or being saved, or why it couldn't be.
struct ExportItemRow: View {
    @Environment(StitchModel.self) private var model
    let export: Export
    // Puts what it's doing under the bar, where there's no room beside it.
    var isNarrow = false

    var body: some View {
        let failed = if case .failed = export.status { true } else { false }
        ItemRow(title: ItemText.title(of: export.output), detail: failed ? nil : export.statusText,
                badge: failed ? ItemBadge(text: export.statusText, kind: .warns) : nil,
                progress: export.status == .running ? export.progress : nil, isNarrow: isNarrow, keepsButtons: true, buttons: buttons(failed: failed)) {
            ItemPicture(image: export.picture, duration: export.duration, dims: !failed)
        } input: {
            EmptyView()
        }
    }

    private func buttons(failed: Bool) -> [RowButton] {
        guard failed else {
            return [RowButton(symbol: "xmark.circle", label: "Cancel") { model.cancel(export) }]
        }
        var buttons: [RowButton] = []
        if export.isSingle, let recording = export.clips.first?.url, FileManager.default.fileExists(atPath: recording.path) {
            buttons.append(RowButton(symbol: "folder", label: "Show Recording in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([recording])
            })
        }
        buttons.append(RowButton(symbol: "xmark.circle", label: "Dismiss") { model.dismiss(export) })
        return buttons
    }
}

// Record Again with what it reuses and the microphone, and Take Screenshot, along the bottom of the window.
struct CaptureBar: View {
    @Environment(StitchModel.self) private var model

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 12) {
                if model.recording.canReuseLastTarget {
                    RecordSplitButton()
                } else {
                    Button { model.recording.startRecording() } label: {
                        Label("Record Screen", systemImage: "record.circle")
                            .padding(.horizontal, 4)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                    .controlSize(.large)
                    .fixedSize()
                }
                MicrophoneButton()
                if model.recording.canReuseLastTarget {
                    LastTargetLine()
                        .font(.callout)
                }
                Spacer(minLength: 8)
                TakeScreenshotButton()
                    .controlSize(.large)
                    .fixedSize()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 11)
            .disabled(model.recording.isRecording)
        }
    }
}

struct MicrophoneButton: View {
    @Environment(StitchModel.self) private var model

    var body: some View {
        let isOn = model.recordMicrophone
        Button { model.recordMicrophone.toggle() } label: {
            Image(systemName: isOn ? "mic.fill" : "mic.slash")
                .frame(width: 20, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .foregroundStyle(isOn ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
        .help(isOn ? "The microphone is on for new recordings. Click to turn it off."
            : "The microphone is off for new recordings. Click to turn it on.")
        .accessibilityLabel("Record Microphone")
        .accessibilityValue(isOn ? "On" : "Off")
    }
}

// Clicks and drags on a file's picture and name, in AppKit, since SwiftUI drags only one file at a time. ⌘-, ⇧- and
// Control-clicks and right-clicks go through to the list, so it selects and shows its menu as it does elsewhere.
struct LibraryFileInput: NSViewRepresentable {
    let file: URL
    let model: StitchModel
    // Outside the list, a drag takes only this file and a click selects nothing.
    var isAlone = false

    func makeNSView(context: Context) -> InputView {
        InputView()
    }

    func updateNSView(_ view: InputView, context: Context) {
        view.file = file
        view.model = model
        view.isAlone = isAlone
        view.toolTip = file.lastPathComponent
    }

    final class InputView: NSView, NSDraggingSource {
        var file: URL?
        weak var model: StitchModel?
        var isAlone = false
        private var down: NSEvent?
        private var wasSelected = false
        private var dragged = false

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        // Dragging a file out leaves the window behind the app it's going to. A click without a drag brings it forward.
        override func shouldDelayWindowOrdering(for event: NSEvent) -> Bool { true }

        override func hitTest(_ point: NSPoint) -> NSView? {
            if let event = NSApp.currentEvent {
                switch event.type {
                case .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp:
                    return nil
                case .leftMouseDown where !event.modifierFlags.isDisjoint(with: [.command, .shift, .control]):
                    return nil
                default:
                    break
                }
            }
            return super.hitTest(point)
        }

        override func mouseDown(with event: NSEvent) {
            guard let model, let file else { return }
            down = event
            dragged = false
            if isAlone {
                if event.clickCount == 2 { NSWorkspace.shared.open(file) }
                return
            }
            wasSelected = model.librarySelection.contains(file)
            if !wasSelected {
                model.librarySelection = [file]
            }
            // The list keeps the keyboard, so ↑ and ↓ move from the file clicked.
            if let list = sequence(first: superview, next: { $0?.superview }).first(where: { $0 is NSTableView }) {
                window?.makeFirstResponder(list)
            }
            if event.clickCount == 2 {
                NSWorkspace.shared.open(file)
            }
        }

        // A selected file clicked without dragging becomes the only one selected, as in the Finder.
        override func mouseUp(with event: NSEvent) {
            guard let model, let file, !isAlone, !dragged, wasSelected else { return }
            model.librarySelection = [file]
        }

        override func mouseDragged(with event: NSEvent) {
            guard let model, let file, let down, !dragged,
                  hypot(event.locationInWindow.x - down.locationInWindow.x, event.locationInWindow.y - down.locationInWindow.y) >= 3
            else { return }
            dragged = true
            NSApp.preventWindowOrdering()
            let items = NSDraggingItem.files(isAlone ? [file] : model.libraryToDrag(file), from: convert(down.locationInWindow, from: nil)) { url in
                model.videoThumbnails[url] ?? NSWorkspace.shared.icon(forFile: url.path)
            }
            model.isDraggingOut = true
            beginDraggingSession(with: items, event: down, source: self).animatesToStartingPositionsOnCancelOrFail = true
        }

        // Copied out to other apps, never moved, and not dropped back on this window.
        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
            context == .outsideApplication ? .copy : []
        }

        func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
            model?.isDraggingOut = false
        }
    }
}
