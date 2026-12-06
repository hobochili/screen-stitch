import SwiftUI

// The export in progress and how many wait behind it, on one line. Details lists every export, as Safari lists its
// downloads, and drops out when the line is short of room.
struct ExportsLine: View {
    @Environment(StitchModel.self) private var model

    var body: some View {
        if let export = model.runningExport ?? model.exports.first(where: { $0.status == .waiting }) {
            let waiting = model.exports.filter { $0.status == .waiting && $0 !== export }.count
            let text = "Saving · \(export.statusText)" + (waiting == 0 ? "" : " · \(waiting) more waiting")
            ViewThatFits(in: .horizontal) {
                line(export, text, details: true)
                line(export, text, details: false)
            }
        }
    }

    private func line(_ export: Export, _ text: String, details: Bool) -> some View {
        HStack(spacing: 10) {
            ProgressView(value: export.progress)
                .frame(width: 100)
            Text(verbatim: text)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .frame(minWidth: details ? 160 : 0, idealWidth: details ? 160 : nil, maxWidth: .infinity, alignment: .leading)
                .help("Saving “\(export.name)”")
            Group {
                if details {
                    Button("Details") { model.showsExports.toggle() }
                }
                Button("Cancel") { model.cancel(export) }
            }
            .fixedSize()
        }
    }
}

// Every export since the app opened, newest first, with what each is doing, below any text search under way.
struct ExportsList: View {
    @Environment(StitchModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Exports")
                .font(.headline)
                .padding([.horizontal, .top], 14)
                .padding(.bottom, 8)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    let searches = model.searchesToShow
                    if let next = searches.first {
                        SearchRow(clip: next, waiting: searches.count - 1)
                        Divider()
                    }
                    ForEach(model.exports.reversed()) { export in
                        ExportRow(export: export)
                        Divider()
                    }
                }
            }
            .frame(maxHeight: 320)
            HStack {
                Button("Show Log") {
                    model.showsExports = false
                    openWindow(id: "export-log")
                }
                Spacer()
                if model.exports.contains(where: { !$0.isActive }) {
                    Button("Clear Finished") { model.clearFinishedExports() }
                }
            }
            .controlSize(.small)
            .padding(10)
        }
        .frame(width: 400)
    }
}

struct ExportRow: View {
    @Environment(StitchModel.self) private var model
    let export: Export

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: export.name)
                    .fontWeight(.medium)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if export.status == .running {
                    ProgressView(value: export.progress)
                        .controlSize(.small)
                }
                Text(verbatim: export.statusText)
                    .font(.caption)
                    .foregroundStyle(failed ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                    .monospacedDigit()
                    .lineLimit(4)
                    .textSelection(.enabled)
            }
            Spacer(minLength: 8)
            if export.isActive {
                Button {
                    model.cancel(export)
                } label: {
                    Image(systemName: "xmark.circle.fill")
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .help(export.status == .waiting ? "Cancel" : "Stop Saving")
                .accessibilityLabel(export.status == .waiting ? "Cancel" : "Stop Saving")
            } else if case .done = export.status {
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([export.output])
                } label: {
                    Image(systemName: "magnifyingglass.circle.fill")
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .help("Show in Finder")
                .accessibilityLabel("Show in Finder")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var failed: Bool {
        if case .failed = export.status { true } else { false }
    }
}

// The clip being searched for text, or next to be, and how many wait behind it. It has no Cancel, since a search
// starts again by itself while its text is still in the list.
struct SearchRow: View {
    @Environment(StitchModel.self) private var model
    let clip: Clip
    let waiting: Int

    var body: some View {
        let search = model.textSearches[clip.url]
        let busy = search?.isBusy == true
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: clip.name)
                .fontWeight(.medium)
                .lineLimit(1)
                .truncationMode(.middle)
            if busy, let search {
                ProgressView(value: search.isPreparing ? nil : search.progress)
                    .controlSize(.small)
            }
            Text(verbatim: status(search, busy: busy))
                .font(.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .lineLimit(2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private func status(_ search: TextSearch?, busy: Bool) -> String {
        var parts: [String]
        if let search, busy {
            parts = search.isPreparing ? ["Getting text recognition ready, once, for about a minute"]
                : ["Looking for text", "\(Int(search.progress * 100))%"]
            if model.recording.isCapturing { parts.append("Slower while recording") }
        } else {
            // Only the save's own clips are searched ahead of this one.
            let saveSearching = model.textSearches.values.contains(where: \.isBusy)
            parts = [saveSearching ? "Waiting while the save looks for text" : "Waiting to look for text"]
        }
        if waiting > 0 { parts.append(waiting == 1 ? "1 more clip waiting" : "\(waiting) more clips waiting") }
        return parts.joined(separator: " · ")
    }
}

// What exports and searches have done, with the time of each step, for working out why something is slow or failed.
struct ExportLogView: View {
    @Environment(StitchModel.self) private var model

    var body: some View {
        VStack(spacing: 0) {
            if model.logLines.isEmpty {
                ContentUnavailableView("Nothing Yet", systemImage: "list.bullet.rectangle",
                                       description: Text("Searches and exports appear here as they happen."))
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            ForEach(model.logLines) { line in
                                Text(verbatim: line.formatted)
                                    .font(.system(.callout, design: .monospaced))
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .id(line.id)
                            }
                        }
                        .padding(12)
                    }
                    .onChange(of: model.logLines.last?.id) { _, last in
                        if let last { proxy.scrollTo(last, anchor: .bottom) }
                    }
                }
            }
            Divider()
            HStack {
                Button("Copy All") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(model.logLines.map(\.formatted).joined(separator: "\n"), forType: .string)
                }
                .disabled(model.logLines.isEmpty)
                Spacer()
                Button("Clear") { model.clearLog() }
                    .disabled(model.logLines.isEmpty)
            }
            .padding(10)
        }
        .frame(minWidth: 480, minHeight: 280)
    }
}
