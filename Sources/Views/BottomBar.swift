import SwiftUI

// One status line beside the output settings and Combine, in a single row at every width, so the bar keeps its height
// and the list above doesn't move.
struct BottomBar: View {
    @Environment(StitchModel.self) private var model

    var body: some View {
        HStack(spacing: 16) {
            StatusLine()
            RestartToUpdate()
            if !model.clips.isEmpty {
                HStack(spacing: 12) {
                    OutputMenu(help: "The video's maximum size and quality. 1080p suits most uses. Clips smaller than the video aren't enlarged. They're centered with black bars around them. Higher quality makes a larger file.")
                    CombineButton()
                }
                .fixedSize()
                .disabled(model.recording.isRecording || model.tools == nil)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }
}

// The most important of what's going on, as the model ranks it, one line high.
struct StatusLine: View {
    @Environment(StitchModel.self) private var model

    var body: some View {
        let status = model.barStatus
        ZStack(alignment: .leading) {
            if let status {
                content(status)
                    .id(status)
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 22, maxHeight: 22, alignment: .leading)
        .font(.callout)
        .controlSize(.small)
        .animation(.snappy, value: status)
    }

    @ViewBuilder private func content(_ status: StitchModel.BarStatus) -> some View {
        switch status {
        case .recording:
            if case let .recording(since) = model.recording.state {
                HStack(spacing: 8) {
                    Image(systemName: "record.circle.fill")
                        .foregroundStyle(.red)
                    TimelineView(.periodic(from: since, by: 1)) { context in
                        Text(verbatim: "Recording \(formatDuration(context.date.timeIntervalSince(since)))")
                            .monospacedDigit()
                    }
                    Button("Stop") { model.recording.stopRecording() }
                }
            }
        case .failed:
            if case let .failed(message) = model.state {
                ErrorLine(message: message) { model.state = .idle }
            }
        case .warning:
            if let warning = model.warning {
                ErrorLine(message: warning) { model.warning = nil }
            }
        case .notice:
            if let notice = model.notice {
                HStack(spacing: 8) {
                    Text(verbatim: notice)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .help(notice)
                    if let removal = model.removal {
                        Group {
                            if !removal.trashed.isEmpty {
                                Button("Put Back") { model.putBack() }
                            } else {
                                if model.canTrashRemoved {
                                    Button("Move to Trash") { model.trashRemoved() }
                                }
                                Button("Undo") { model.undoRemoval() }
                            }
                        }
                        .fixedSize()
                    }
                }
            }
        case .saving:
            ExportsLine()
        case .watching:
            if let folder = model.watchFolder {
                HStack(spacing: 6) {
                    Image(systemName: "eye")
                    Text(verbatim: "Watching \(folder.lastPathComponent)")
                        .lineLimit(1)
                        .help("Watching \(displayPath(folder)) for new screen recordings")
                    Group {
                        Button("Change…") { model.chooseWatchFolder() }
                        Button("Stop Watching") { model.stopWatching() }
                    }
                    .fixedSize()
                }
                .foregroundStyle(.secondary)
            }
        case .redaction:
            HidingTextLine(showsNote: false, font: .callout)
        case .summary:
            Text(verbatim: model.summary)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .help(model.summary)
        }
    }
}

// Appears once build.sh installs a newer build over this one, with how many changes it brings, which the tooltip lists.
// It takes the bar's spare room first and shortens to fit, down to its icon.
struct RestartToUpdate: View {
    @Environment(StitchModel.self) private var model

    var body: some View {
        if let update = model.update {
            let blocker = model.restartBlocker
            ViewThatFits(in: .horizontal) {
                button("Restart to Update", count: update.changes?.count ?? 0)
                button("Restart", count: 0)
                button(nil, count: 0)
            }
            .layoutPriority(1)
            .disabled(blocker != nil)
            .help(blocker ?? update.tip)
            .transition(.opacity)
        }
    }

    private func button(_ title: String?, count: Int) -> some View {
        Button { model.restartToUpdate() } label: {
            HStack(spacing: 6) {
                Image(systemName: "arrow.clockwise.circle.fill")
                    .foregroundStyle(.green)
                if let title {
                    Text(verbatim: title)
                }
                if count > 1 {
                    Text(verbatim: "\(count)")
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .font(.callout)
        .fixedSize()
        .accessibilityLabel("Restart to Update")
    }
}

// An error on one line. A long one opens in full from Details, and the ✕ puts it away.
struct ErrorLine: View {
    @Environment(StitchModel.self) private var model
    let message: String
    let dismiss: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            let firstLine = message.split(separator: "\n", maxSplits: 1).first.map(String.init) ?? message
            if firstLine == message {
                ViewThatFits(in: .horizontal) {
                    Text(verbatim: message)
                        .fixedSize()
                    shortened(firstLine)
                }
            } else {
                shortened(firstLine)
            }
            Spacer(minLength: 0)
            Button(action: dismiss) {
                Image(systemName: "xmark.circle.fill")
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.tertiary)
            .help("Dismiss")
            .accessibilityLabel("Dismiss")
        }
    }

    private func shortened(_ line: String) -> some View {
        HStack(spacing: 8) {
            Text(verbatim: line)
                .lineLimit(1)
                .truncationMode(.tail)
            Button("Details…") { model.showsErrorDetails = true }
                .fixedSize()
                .popover(isPresented: Binding(get: { model.showsErrorDetails }, set: { model.showsErrorDetails = $0 }), arrowEdge: .top) {
                    ScrollView {
                        Text(verbatim: message)
                            .font(.callout)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(14)
                    }
                    .frame(width: 440)
                    .frame(maxHeight: 320)
                }
        }
        .help(message)
    }
}

// Resolution and quality in one menu, named by what's chosen.
struct OutputMenu: View {
    @Environment(StitchModel.self) private var model
    let help: String

    var body: some View {
        @Bindable var settings = model
        Menu {
            Picker("Resolution", selection: $settings.outputSize) {
                ForEach(OutputSize.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.inline)
            Picker("Quality", selection: $settings.quality) {
                ForEach(Quality.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.inline)
        } label: {
            Text(verbatim: "\(model.outputSize.label) · \(model.quality.rawValue)")
        }
        .fixedSize()
        .help(help)
    }
}

// Return combines, whether or not the arrow offers Combine Without Compressing.
struct CombineButton: View {
    @Environment(StitchModel.self) private var model

    var body: some View {
        if model.canCombineWithoutCompressing {
            Menu {
                Button("Combine Without Compressing…") { model.chooseOutputAndEncode(compressing: false) }
            } label: {
                Text("Combine & Compress…")
            } primaryAction: {
                model.chooseOutputAndEncode()
            }
            .menuStyle(.button)
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
            .fixedSize()
            .disabled(model.isProbing)
        } else {
            Button(model.clips.count == 1 ? "Compress…" : "Combine & Compress…") { model.chooseOutputAndEncode() }
                .keyboardShortcut(.defaultAction)
                .fixedSize()
                .disabled(model.clips.isEmpty || model.isProbing)
        }
    }
}

// What the Redact Text list is redacting, and how the search is going. The icon is in the accent color, so a list
// remembered from an earlier session is hard to miss. The search's state keeps its room when the names are cut short.
struct HidingTextLine: View {
    @Environment(StitchModel.self) private var model
    var showsNote = true
    var font = Font.caption

    var body: some View {
        if let status = model.hidingStatus {
            Button { model.showsHideTextList = true } label: {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Image(systemName: status.warns ? "exclamationmark.triangle.fill" : "text.redaction")
                            .foregroundStyle(status.warns ? Color.orange : Color.accentColor)
                        Text(verbatim: status.names)
                            .foregroundStyle(status.detail == nil && status.warns ? .primary : .secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        if let detail = status.detail {
                            Text(verbatim: "· \(detail)")
                                .foregroundStyle(status.warns ? .primary : .secondary)
                                .lineLimit(1)
                                .layoutPriority(1)
                        }
                    }
                    if showsNote, let note = status.note {
                        Text(verbatim: note)
                            .foregroundStyle(.orange)
                            .padding(.leading, 22)
                    }
                }
            }
            .buttonStyle(.plain)
            .font(font)
            .help("Change what's redacted")
        }
    }
}

// Every video saved this session, once the full card has gone: the newest, or the one picked from the menu when there
// are several. The name can be dragged out, like the card's thumbnail.
struct SavedVideosLine: View {
    @Environment(StitchModel.self) private var model

    var body: some View {
        if let video = model.shownSavedVideo {
            let videos = model.savedVideos
            HStack(spacing: 6) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                if videos.count > 1 {
                    Menu {
                        ForEach(videos, id: \.self) { url in
                            Toggle(Self.describe(url), isOn: Binding(get: { url == video }, set: { _ in model.shownVideo = url }))
                        }
                    } label: {
                        Text(verbatim: "\(videos.count) videos saved")
                            .font(.caption)
                            .foregroundStyle(Color(nsColor: .linkColor))
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .controlSize(.small)
                    .fixedSize()
                    .help("Choose which saved video to show")
                } else {
                    Text("Saved")
                }
                Text(verbatim: Self.describe(video))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .onDrag { NSItemProvider(contentsOf: video) ?? NSItemProvider() }
                    .help(abbreviatedPath(video))
                Spacer(minLength: 8)
                Group {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([video]) }
                    Button("Open") { NSWorkspace.shared.open(video) }
                    ShareLink(item: video) { Text("Share…") }
                    if model.hiddenRecord(for: video)?.texts.isEmpty == false {
                        Button("Check Redactions…") { model.checkHiddenText(in: video) }
                    }
                }
                .fixedSize()
            }
            .font(.caption)
            .controlSize(.small)
            if let note = model.staleNote(for: video) {
                Text(verbatim: note)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // "Demo combined.mp4 · 4.2 MB · 2:14 PM", with the date too if it wasn't saved today.
    static func describe(_ url: URL) -> String {
        let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        var parts = [url.lastPathComponent]
        if let size = values?.fileSize {
            parts.append(formatBytes(Int64(size)))
        }
        if let date = values?.contentModificationDate {
            parts.append(date.formatted(date: Calendar.current.isDateInToday(date) ? .omitted : .abbreviated, time: .shortened))
        }
        return parts.joined(separator: " · ")
    }
}

// The video this session saved, pinned at the top: the full card just after Combine, then the Saved line once the list
// changes.
struct SavedVideoBanner: View {
    @Environment(StitchModel.self) private var model
    let insets: EdgeInsets

    private enum Shown: Hashable {
        case none, card, line
    }

    var body: some View {
        let shown: Shown = if case .done = model.state { .card } else if model.showsSavedLine { .line } else { .none }
        VStack(spacing: 0) {
            switch shown {
            case .none:
                EmptyView()
            case .card:
                SavedVideoCard()
                    .padding(insets)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            case .line:
                VStack(alignment: .leading, spacing: 4) {
                    SavedVideosLine()
                }
                .padding(insets)
                .transition(.opacity)
            }
        }
        .animation(.snappy, value: shown)
    }
}

struct SavedVideoCard: View {
    @Environment(StitchModel.self) private var model

    var body: some View {
        if case let .done(output, outputBytes, inputBytes) = model.state {
            HStack(spacing: 14) {
                Button {
                    model.previewOutput()
                } label: {
                    PreviewThumbnail(image: model.outputThumbnail)
                }
                .buttonStyle(.plain)
                .help("Preview the saved video")
                .onDrag { NSItemProvider(contentsOf: output) ?? NSItemProvider() }
                VStack(alignment: .leading, spacing: 8) {
                    Label {
                        HStack(spacing: 6) {
                            Text(verbatim: output.lastPathComponent)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Text(verbatim: "\(formatBytes(outputBytes))\(savings(outputBytes, inputBytes))")
                                .foregroundStyle(.secondary)
                                .fixedSize()
                        }
                    } icon: {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                    }
                    if let summary = model.hiddenSummary(for: output) {
                        Text(verbatim: summary)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    if let note = model.missingNote(for: output) {
                        Label(note, systemImage: "exclamationmark.triangle.fill")
                            .font(.callout)
                            .foregroundStyle(.orange)
                    }
                    // Checking hidden text is the next step until it's been done. Sharing isn't held back.
                    let redacts = model.hiddenRecord(for: output)?.texts.isEmpty == false
                    let needsCheck = redacts && !model.checkedVideos.contains(output.standardizedFileURL)
                    HStack(spacing: 8) {
                        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([output]) }
                        Button("Open") { NSWorkspace.shared.open(output) }
                        ShareLink(item: output) { Text("Share…") }
                        Spacer(minLength: 16)
                        if redacts {
                            if needsCheck {
                                Button("Check Redactions…") { model.checkHiddenText(in: output) }
                                    .buttonStyle(.borderedProminent)
                            } else {
                                Button("Check Redactions…") { model.checkHiddenText(in: output) }
                            }
                        }
                    }
                }
            }
            .padding(12)
            .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 10))
        }
    }

    private func savings(_ outputBytes: Int64, _ inputBytes: Int64) -> String {
        guard inputBytes > 0 else { return "" }
        let ratio = Double(outputBytes) / Double(inputBytes)
        let percent = Int((abs(1 - ratio) * 100).rounded())
        return ratio <= 1 ? " (\(percent)% smaller)" : " (\(percent)% larger)"
    }
}

extension View {
    // A link-style button in the link color. SwiftUI's link style alone comes out grey.
    func linkButton() -> some View {
        buttonStyle(.link).foregroundStyle(Color(nsColor: .linkColor))
    }
}
