import SwiftUI

// Stitch Clips or Single Recording, in the middle of the toolbar.
struct ModePicker: View {
    @Environment(StitchModel.self) private var model

    var body: some View {
        Picker("Mode", selection: Binding(get: { model.mode }, set: { model.mode = $0 })) {
            Label("Stitch Clips", systemImage: "film.stack").tag(StitchModel.Mode.stitch)
            Label("Single Recording", systemImage: "record.circle").tag(StitchModel.Mode.single)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
        .disabled(model.recording.isRecording)
        .help("Stitch Clips combines several recordings into one video. Single Recording compresses each recording as soon as you stop.")
    }
}

// Everything made, newest first, in Today and Earlier: recordings being compressed, then videos and screenshots, a row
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
        .onAppear { model.refreshRecentVideos() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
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
        List(selection: $model.librarySelection) {
            if !exports.isEmpty || !today.isEmpty {
                Section("Today") {
                    ForEach(exports) { export in
                        ExportItemRow(export: export)
                            .selectionDisabled()
                    }
                    ForEach(today) { LibraryFileRow(file: $0, isToday: true) }
                }
            }
            if !earlier.isEmpty {
                Section("Earlier") {
                    ForEach(earlier) { LibraryFileRow(file: $0, isToday: false) }
                }
            }
        }
        .listStyle(.inset)
        .contextMenu(forSelectionType: URL.self) { picked in
            LibraryMenu(files: files.map(\.url).filter { picked.contains($0) })
        } primaryAction: { picked in
            files.map(\.url).filter { picked.contains($0) }.forEach { NSWorkspace.shared.open($0) }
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
            Divider()
            if files.allSatisfy(model.canRemoveFromLibrary) {
                Button("Remove from List") { model.removeReady(files) }
            }
            Button("Move to Trash") { model.trashSaved(files) }
        }
    }
}

struct LibraryFileRow: View {
    @Environment(StitchModel.self) private var model
    let file: RecentVideo
    let isToday: Bool

    var body: some View {
        let url = file.url
        ItemRow(title: Self.title(of: url), detail: detail, badge: badge, buttons: [
            RowButton(symbol: "eye", label: "Quick Look") { model.previewLibrary(url) },
            RowButton(symbol: "doc.on.doc", label: "Copy") { model.copyReady(model.libraryTargets(url)) },
            RowButton(symbol: "trash", label: "Move to Trash") { model.trashSaved(model.libraryTargets(url)) },
        ]) {
            ItemPicture(image: model.videoThumbnails[url], duration: file.isScreenshot ? nil : file.duration)
        } input: {
            LibraryFileInput(file: url, model: model)
        }
    }

    // The names Screen Stitch gives say only when, which the details say better, so they read as what the file is.
    static func title(of file: URL) -> String {
        let name = file.deletingPathExtension().lastPathComponent
        guard (try? givenName.wholeMatch(in: name)) != nil else { return name }
        return name.hasPrefix("Screenshot") ? "Screenshot" : "Recording"
    }

    private static let givenName = try! Regex(#"(Screen Stitch|Screenshot) \d{4}-\d{2}-\d{2} at \d{1,2}\.\d{2}\.\d{2} [AP]M( \d+)?"#)

    private static let relativeDate: DateFormatter = {
        let formatter = DateFormatter()
        formatter.doesRelativeDateFormatting = true
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }()

    // "9:30 AM · 2880×1800 · 388 KB" for a screenshot today, "Yesterday at 4:52 PM · 1:11 · 2.9 MB" for an earlier video.
    private var detail: String {
        let when = isToday ? file.date.formatted(date: .omitted, time: .shortened) : Self.relativeDate.string(from: file.date)
        let size = file.isScreenshot ? file.pixels.map { "\(Int($0.width))×\(Int($0.height))" } : file.duration.map(formatDuration)
        return ([when, size, formatBytes(file.bytes)] as [String?]).compactMap { $0 }.joined(separator: " · ")
    }

    private var badge: ItemBadge? {
        guard let record = model.hiddenRecord(for: file.url), !record.isEmpty else { return nil }
        let missing = record.missing
        if !missing.isEmpty {
            let names = missing.map { "“\($0)”" }.formatted(.list(type: .and))
            return ItemBadge(text: "\(names) \(missing.count == 1 ? "wasn't" : "weren't") found", warns: true)
        }
        var parts = record.texts.map { "“\($0)”" }
        let boxes = record.drawnPlaces.count
        if boxes > 0 {
            parts.append(boxes == 1 ? "1 box" : "\(boxes) boxes")
        }
        return ItemBadge(text: "Redacts " + parts.formatted(.list(type: .and)), warns: false)
    }
}

// A recording waiting or being compressed, or why it couldn't be.
struct ExportItemRow: View {
    @Environment(StitchModel.self) private var model
    let export: Export

    var body: some View {
        let recording = export.clips.first?.url
        let failed = if case .failed = export.status { true } else { false }
        ItemRow(title: "Recording", detail: failed ? nil : export.statusText,
                badge: failed ? ItemBadge(text: export.statusText, warns: true) : nil,
                progress: export.status == .running ? export.progress : nil, buttons: buttons(failed: failed, recording: recording)) {
            ItemPicture(image: recording.flatMap { model.videoThumbnails[$0] }, duration: export.duration, dims: !failed)
        } input: {
            EmptyView()
        }
    }

    private func buttons(failed: Bool, recording: URL?) -> [RowButton] {
        guard failed else {
            return [RowButton(symbol: "xmark.circle", label: "Cancel") { model.cancel(export) }]
        }
        var buttons: [RowButton] = []
        if let recording, FileManager.default.fileExists(atPath: recording.path) {
            buttons.append(RowButton(symbol: "folder", label: "Show Recording in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([recording])
            })
        }
        buttons.append(RowButton(symbol: "xmark.circle", label: "Dismiss") { model.singleExport = nil })
        return buttons
    }
}

struct RowButton: Identifiable {
    let symbol: String
    let label: String
    let action: () -> Void
    var id: String { symbol + label }
}

struct ItemBadge {
    let text: String
    let warns: Bool
}

// The row every list of files uses: the picture, what it is, and its buttons stacked in a column on the right, the same
// ones in the same order on every row.
struct ItemRow<Picture: View, Input: View>: View {
    let title: String
    var detail: String?
    var badge: ItemBadge?
    var progress: Double?
    let buttons: [RowButton]
    @ViewBuilder let picture: Picture
    @ViewBuilder let input: Input

    var body: some View {
        HStack(spacing: 12) {
            HStack(spacing: 12) {
                picture
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: title)
                        .fontWeight(.medium)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if progress != nil || detail != nil {
                        HStack(spacing: 8) {
                            if let progress {
                                ProgressView(value: progress)
                                    .controlSize(.small)
                                    .frame(width: 140)
                            }
                            if let detail {
                                Text(verbatim: detail)
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                                    .lineLimit(1)
                            }
                        }
                    }
                    if let badge {
                        Label {
                            Text(verbatim: badge.text)
                                .lineLimit(2)
                        } icon: {
                            Image(systemName: badge.warns ? "exclamationmark.triangle.fill" : "text.redaction")
                                .foregroundStyle(badge.warns ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
            .overlay(input)
            VStack(spacing: 1) {
                ForEach(buttons) { button in
                    Button(action: button.action) {
                        Image(systemName: button.symbol)
                            .frame(width: 26, height: 18)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .help(button.label)
                    .accessibilityLabel(button.label)
                }
            }
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
    }
}

// A picture cropped to fill its box, with a video's length in the corner, as Photos shows it.
struct ItemPicture: View {
    let image: NSImage?
    var duration: Double?
    var dims = false

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            ZStack {
                Color.black
                if let image {
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: 100, height: 56)
                }
                if dims {
                    Color.black.opacity(0.35)
                }
            }
            .frame(width: 100, height: 56)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.separator))
            if let duration, duration > 0 {
                Text(verbatim: formatDuration(duration))
                    .font(.system(size: 10, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1.5)
                    .background(.black.opacity(0.6), in: Capsule())
                    .padding(4)
            }
        }
        .frame(width: 100, height: 56)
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
                    RecordSplitButton(title: "Record Again")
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

    func makeNSView(context: Context) -> InputView {
        InputView()
    }

    func updateNSView(_ view: InputView, context: Context) {
        view.file = file
        view.model = model
        view.toolTip = file.lastPathComponent
    }

    final class InputView: NSView, NSDraggingSource {
        var file: URL?
        weak var model: StitchModel?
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
            guard let model, let file, !dragged, wasSelected else { return }
            model.librarySelection = [file]
        }

        override func mouseDragged(with event: NSEvent) {
            guard let model, let file, let down, !dragged,
                  hypot(event.locationInWindow.x - down.locationInWindow.x, event.locationInWindow.y - down.locationInWindow.y) >= 3
            else { return }
            dragged = true
            NSApp.preventWindowOrdering()
            let items = NSDraggingItem.files(model.libraryToDrag(file), from: convert(down.locationInWindow, from: nil)) { url in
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
