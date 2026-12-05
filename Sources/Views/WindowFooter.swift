import SwiftUI

// A thin strip along the window's bottom edge, in both modes, for settings that apply to everything saved, and Restart
// to Update on the right.
struct WindowFooter: View {
    @Environment(StitchModel.self) private var model

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 18) {
                RedactTextToggle()
                RecordingsFolderItem()
                Spacer(minLength: 0)
                RestartToUpdate()
            }
            .font(.caption)
            .padding(.horizontal, 12)
            .frame(height: 28)
            .animation(.snappy, value: model.update != nil)
        }
    }
}

// The switch is on while any text is redacted. Switching it on opens the list, so there's text to redact, and the
// words open it too.
struct RedactTextToggle: View {
    @Environment(StitchModel.self) private var model

    var body: some View {
        let isOn = !model.activeHiddenText.isEmpty
        let status = model.hidingStatus
        // The search is of Stitch's clips, so Single Recording shows only what's redacted.
        let search = model.mode == .stitch ? status : nil
        HStack(spacing: 6) {
            Toggle("Redact Text", isOn: Binding(get: { isOn }, set: { on in
                model.redactsText = on
                if on {
                    model.showsHideTextList = true
                }
            }))
            .toggleStyle(.switch)
            .labelsHidden()
            .controlSize(.mini)
            Button { model.showsHideTextList = true } label: {
                HStack(spacing: 5) {
                    Text("Redact Text")
                        .fixedSize()
                    if model.hiddenText.isEmpty {
                        Text(verbatim: "·")
                            .foregroundStyle(.tertiary)
                        Text("Choose text to cover…")
                            .foregroundStyle(Color(nsColor: .linkColor))
                            .fixedSize()
                    }
                    if let status {
                        Text(verbatim: "· \(status.names)")
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .layoutPriority(3)
                    }
                    if let detail = search?.detail {
                        Text(verbatim: "·")
                            .foregroundStyle(.secondary)
                            .fixedSize()
                        if search?.warns == true {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                        }
                        // A warning keeps its room ahead of the list of words, which the person already knows.
                        Text(verbatim: detail)
                            .foregroundStyle(search?.warns == true ? .primary : .secondary)
                            .lineLimit(1)
                            .layoutPriority(search?.warns == true ? 4 : 2)
                    }
                    if let note = search?.note {
                        Text(verbatim: "· \(note)")
                            .foregroundStyle(.orange)
                            .lineLimit(1)
                            .layoutPriority(1)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(help(status, search))
        }
        .disabled(model.recording.isRecording)
    }

    private func help(_ status: HidingStatus?, _ search: HidingStatus?) -> String {
        guard let status else { return "Find text, such as card digits, and cover it with a black box in everything you save" }
        return (["Redacting \(status.names)", search?.detail].compactMap { $0 }.joined(separator: " · ")) + (search?.note.map { ". \($0)" } ?? "")
    }
}

// Where recordings save. The path opens a menu, as a path in the Finder does.
struct RecordingsFolderItem: View {
    @Environment(StitchModel.self) private var model

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "folder")
                .foregroundStyle(.secondary)
            Menu {
                Button("Show in Finder") { model.showRecordingsFolder() }
                Button("Change Folder…") { model.chooseRecordingsFolder() }
            } label: {
                Text(verbatim: displayPath(model.recordingsFolder))
                    .font(.caption)
                    .lineLimit(1)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .controlSize(.small)
            .fixedSize(horizontal: false, vertical: true)
        }
        .help("Where recordings save. Click to show the folder in the Finder or choose another.")
    }
}

// Appears once build.sh installs a newer build over this one, with how many changes it brings, which the tooltip lists.
// It keeps its full title while the Redact Text status and the folder shorten, then shortens itself, down to its icon.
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
        .fixedSize()
        .accessibilityLabel("Restart to Update")
    }
}
