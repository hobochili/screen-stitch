import SwiftUI

// The export in progress and how many wait behind it, on one line. Details opens the stitched videos, and goes when the
// line is short of room.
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
                    Button("Details") { model.showsStitched = true }
                }
                Button("Cancel") { model.cancel(export) }
            }
            .fixedSize()
        }
    }
}

// The Stitch page's finished videos, as a browser has its downloads: a ring fills as one saves, and the button drops them
// down to drag out.
struct StitchedVideosButton: View {
    @Environment(StitchModel.self) private var model

    var body: some View {
        Button { model.showsStitched.toggle() } label: {
            Label {
                Text("Stitched Videos")
            } icon: {
                if let export = model.runningExport, !export.isSingle {
                    ZStack {
                        Circle()
                            .stroke(.tertiary, lineWidth: 1.5)
                        Circle()
                            .trim(from: 0, to: max(export.progress, 0.02))
                            .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                        Image(systemName: "arrow.down")
                            .font(.system(size: 8, weight: .bold))
                    }
                    .frame(width: 16, height: 16)
                } else {
                    Image(systemName: "arrow.down.circle")
                }
            }
        }
        .help("Your stitched videos, to drag out")
        .popover(isPresented: Binding(get: { model.showsStitched }, set: { model.showsStitched = $0 }), arrowEdge: .bottom) {
            StitchedVideosList()
                .environment(model)
        }
    }
}

struct StitchedVideosList: View {
    @Environment(StitchModel.self) private var model

    var body: some View {
        let exports = model.stitchedExports, files = model.stitchedFiles
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Stitched Videos")
                    .font(.headline)
                Spacer()
                Button("Clear") { model.clearStitched() }
                    .controlSize(.small)
                    .help("Empty this list. The videos stay where they are.")
                    .disabled(files.isEmpty && exports.allSatisfy(\.isActive))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            Divider()
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(exports) { export in
                        ExportItemRow(export: export, isNarrow: true)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 4)
                        Divider()
                    }
                    ForEach(files) { file in
                        StitchedVideoRow(file: file)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 4)
                        if file.id != files.last?.id { Divider() }
                    }
                }
            }
            .frame(maxHeight: 340)
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(width: 400)
        .onAppear {
            Task { await model.loadDetails(of: files, into: \.recentVideos) }
        }
        .onDisappear { model.renaming = nil }
    }
}

struct StitchedVideoRow: View {
    @Environment(StitchModel.self) private var model
    let file: RecentVideo

    var body: some View {
        let url = file.url
        let isSaved = model.justSaved?.file == url
        ItemRow(actions: isSaved && model.hiddenRecord(for: url)?.isEmpty == false ? AnyView(CheckRedactionsButton(video: url).controlSize(.small)) : nil,
                keepsButtons: true, buttons: [
            RowButton(symbol: "doc.on.doc", label: "Copy") { model.copyReady([url]) },
            RowButton(symbol: "folder", label: "Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) },
        ]) {
            ItemPicture(image: model.videoThumbnails[url], duration: file.duration)
        } details: {
            VStack(alignment: .leading, spacing: 3) {
                if model.renaming?.file == url {
                    RenameField()
                }
                ItemText(title: model.renaming?.file == url ? nil : ItemText.title(of: url),
                         detail: "\(ItemText.when(file.date)) · \(formatBytes(file.bytes))", badge: model.redactionBadge(for: url), isSaved: isSaved)
            }
        } input: {
            if model.renaming?.file != url {
                LibraryFileInput(file: url, model: model, isAlone: true)
            }
        }
        .contextMenu { LibraryMenu(files: [url]) }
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
