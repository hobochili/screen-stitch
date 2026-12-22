import SwiftUI

// One status line beside the output settings and Combine, in a single row at every width, so the bar keeps its height
// and the list above doesn't move.
struct BottomBar: View {
    @Environment(StitchModel.self) private var model

    var body: some View {
        HStack(spacing: 16) {
            StatusLine()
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
                    } else if let trash = model.justTrashed {
                        Button("Put Back") { model.putBack(trash) }
                            .fixedSize()
                    }
                }
            }
        case .saving:
            ExportsLine()
        case .saved:
            SavedVideoLine()
        case .redacting:
            if let status = model.hidingStatus, let line = model.hidingLine {
                HStack(spacing: 6) {
                    if status.warns {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    }
                    // Short of room, the note goes, then the names the toolbar shows, then the rest is cut short, so the
                    // buttons stay whole.
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 6) {
                            Text(verbatim: line)
                                .fixedSize()
                            if let note = status.note {
                                Text(verbatim: "· \(note)")
                                    .foregroundStyle(.orange)
                                    .fixedSize()
                            }
                        }
                        Text(verbatim: line)
                            .fixedSize()
                        Text(verbatim: status.detail ?? line)
                            .lineLimit(1)
                    }
                    .foregroundStyle(status.warns ? .primary : .secondary)
                    if status.warns {
                        Button("Redact Text…") { model.showsHideTextList = true }
                            .fixedSize()
                    }
                }
                .help([line, status.note].compactMap { $0 }.joined(separator: ". "))
            }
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
        case .summary:
            Text(verbatim: model.summary)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .help(model.summary)
        }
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
        let help = model.isExporting ? "Save the list as it is now as another video. It starts once the videos ahead of it are saved." : ""
        if model.canCombineWithoutCompressing {
            Menu {
                Button(model.joinTitle) { model.combine(compressing: false) }
            } label: {
                Text(verbatim: model.combineTitle)
            } primaryAction: {
                model.combine()
            }
            .menuStyle(.button)
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
            .fixedSize()
            .disabled(model.isProbing)
            .help(help)
        } else {
            Button(model.combineTitle) { model.combine() }
                .keyboardShortcut(.defaultAction)
                .fixedSize()
                .disabled(model.clips.isEmpty || model.isProbing)
                .help(help)
        }
    }
}

// The saved video the bar tells of: one just saved, or one that doesn't redact text checked since. It drops down
// from the toolbar, and dragging its line here takes the file too.
struct SavedVideoLine: View {
    @Environment(StitchModel.self) private var model

    var body: some View {
        if let video = model.newsVideo {
            let redacts = model.hiddenRecord(for: video)?.isEmpty == false
            HStack(spacing: 8) {
                if let stale = model.staleNote(for: video) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    ViewThatFits(in: .horizontal) {
                        Text(verbatim: stale.full)
                            .fixedSize()
                        Text(verbatim: stale.short)
                            .lineLimit(1)
                    }
                    .help(stale.full)
                } else if case let .done(_, outputBytes, inputBytes) = model.state {
                    let missing = model.missingTexts(for: video)
                    Image(systemName: missing.isEmpty ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(missing.isEmpty ? .green : .orange)
                    let size = formatBytes(outputBytes)
                    let detail = missing.isEmpty ? size + Self.savings(outputBytes, inputBytes) : StitchModel.notFoundLine(missing)
                    // Short of room, the name goes, then what was saved, then the rest is cut short, so it never pushes
                    // Combine out of the window.
                    ViewThatFits(in: .horizontal) {
                        Text(verbatim: "Saved \(ItemText.title(of: video)) · \(detail)")
                            .fixedSize()
                        Text(verbatim: "Saved · \(detail)")
                            .fixedSize()
                        Text(verbatim: "Saved · \(missing.isEmpty ? size : detail)")
                            .lineLimit(1)
                    }
                    .onDrag { NSItemProvider(contentsOf: video) ?? NSItemProvider() }
                    .foregroundStyle(.secondary)
                    .help([abbreviatedPath(video), model.hiddenSummary(for: video), model.missingNote(for: video)]
                        .compactMap { $0 }.joined(separator: "\n"))
                }
                if redacts {
                    CheckRedactionsButton(video: video)
                        .fixedSize()
                }
            }
        }
    }

    static func savings(_ outputBytes: Int64, _ inputBytes: Int64) -> String {
        guard inputBytes > 0 else { return "" }
        let ratio = Double(outputBytes) / Double(inputBytes)
        let percent = Int((abs(1 - ratio) * 100).rounded())
        return ratio <= 1 ? " (\(percent)% smaller)" : " (\(percent)% larger)"
    }
}

// Over an open sheet, which hides the video, when a video finishes saving.
struct SavedNotice: View {
    @Environment(StitchModel.self) private var model

    var body: some View {
        if model.showsSavedNotice, let saved = model.justSaved {
            HStack(spacing: 10) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                Text(verbatim: "Saved \(ItemText.title(of: saved.file)) · \(formatBytes(saved.bytes))")
                    .lineLimit(1)
                    .truncationMode(.middle)
                Group {
                    Button("Show") { model.showSaved() }
                        .help(model.following.isEmpty ? "Close this and show the video" : "Wait for the box to be followed through the clip")
                        .disabled(!model.canShowSaved)
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([saved.file]) }
                }
                .fixedSize()
            }
            .floatingNotice()
        }
    }
}

// Over the list, once files go to the Trash from it.
struct TrashedNotice: View {
    @Environment(StitchModel.self) private var model

    var body: some View {
        if let notice = model.notice, let trash = model.justTrashed {
            HStack(spacing: 10) {
                Text(verbatim: notice)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Button("Put Back") { model.putBack(trash) }
                    .fixedSize()
            }
            .floatingNotice()
        }
    }
}

extension View {
    // Clear of the buttons along the bottom.
    fileprivate func floatingNotice() -> some View {
        font(.callout)
            .controlSize(.small)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(.regularMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(.separator))
            .shadow(color: .black.opacity(0.15), radius: 8, y: 2)
            .padding(.horizontal, 16)
            .padding(.bottom, 64)
            .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    func savedNotice(_ model: StitchModel) -> some View {
        overlay(alignment: .bottom) { SavedNotice() }
            .animation(.snappy, value: model.showsSavedNotice)
            .environment(model)
    }

    // A link-style button in the link color. SwiftUI's link style alone comes out grey.
    func linkButton() -> some View {
        buttonStyle(.link).foregroundStyle(Color(nsColor: .linkColor))
    }
}
