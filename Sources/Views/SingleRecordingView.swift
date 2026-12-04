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

// Each recording is compressed as soon as it stops: the newest one on a card, then earlier videos and screenshots, and
// the session's in the tray.
struct SingleRecordingView: View {
    @Environment(StitchModel.self) private var model

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 18) {
                let export = model.singleExport.flatMap { $0.status == .cancelled ? nil : $0 }
                if let export {
                    SingleVideoCard(export: export)
                }
                if export == nil, !model.recording.canReuseLastTarget {
                    SingleStartHero()
                } else {
                    SingleRecordRow()
                }
                if let warning = model.warning {
                    Label {
                        Text(verbatim: warning)
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    }
                    .font(.callout)
                }
                RecentVideosList()
            }
            .padding(.horizontal, 28)
            .padding(.top, 18)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            if !model.ready.isEmpty {
                Divider()
                ReadyTray(clears: true)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            Divider()
            SingleBottomBar()
        }
        .animation(.snappy, value: model.ready.isEmpty)
        .onAppear { model.refreshRecentVideos() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refreshRecentVideos()
        }
    }
}

struct SingleStartHero: View {
    @Environment(StitchModel.self) private var model

    var body: some View {
        VStack(spacing: 0) {
            Text("Record one video, ready to share")
                .font(.title2.weight(.semibold))
                .padding(.bottom, 6)
            Text("Click Stop and it's compressed to a small MP4 straight away. No save dialog.")
                .foregroundStyle(.secondary)
                .padding(.bottom, 22)
            Button { model.recording.startRecording() } label: {
                Label("Record Screen", systemImage: "record.circle")
                    .font(.title3.weight(.semibold))
                    .frame(minWidth: 260)
                    .padding(.vertical, 4)
            }
            .buttonStyle(.borderedProminent)
            .tint(.red)
            .controlSize(.extraLarge)
            .disabled(model.recording.isRecording)
            .padding(.bottom, 12)
            Text("Pick a window, display or area to record.")
                .foregroundStyle(.secondary)
            if model.useGlobalShortcuts {
                Text(verbatim: "Press \(model.recordCombo.label) in any app to choose what to record, then again to start and again to stop.")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .padding(.top, 4)
            }
            if let note = SingleRecordRow.cancelledNote(model) {
                Text(verbatim: note)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.top, 12)
            }
            OrDivider()
                .padding(.top, 24)
                .padding(.bottom, 12)
            HStack(spacing: 12) {
                TakeScreenshotButton()
                RedactImageButton()
            }
            .controlSize(.large)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(.top, 12)
    }
}

// Record Again, with what it reuses. A cancelled export leaves its recording in the folder, so it says so.
struct SingleRecordRow: View {
    @Environment(StitchModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let note = Self.cancelledNote(model) {
                Text(verbatim: note)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 14) {
                if model.recording.canReuseLastTarget {
                    RecordSplitButton(title: "Record Again")
                    LastTargetLine()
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
                Spacer(minLength: 0)
                TakeScreenshotButton()
                    .controlSize(.large)
                    .fixedSize()
                RedactImageButton()
                    .controlSize(.large)
                    .fixedSize()
            }
            .disabled(model.recording.isRecording)
        }
    }

    static func cancelledNote(_ model: StitchModel) -> String? {
        guard let export = model.singleExport, export.status == .cancelled, let recording = export.clips.first?.url,
              FileManager.default.fileExists(atPath: recording.path) else { return nil }
        return "Canceled. The recording is in \(displayPath(recording.deletingLastPathComponent()))."
    }
}

// The newest recording: compressing, then saved and ready to share, or why it couldn't be.
struct SingleVideoCard: View {
    @Environment(StitchModel.self) private var model
    let export: Export

    var body: some View {
        let recording = export.clips.first
        let saved = if case .done = export.status { true } else { false }
        HStack(alignment: .top, spacing: 18) {
            thumbnail(saved: saved, recording: recording?.url)
            VStack(alignment: .leading, spacing: 4) {
                status
                Text(verbatim: export.name)
                    .font(.headline)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(verbatim: details(saved: saved, recording: recording))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                switch export.status {
                case .waiting, .running:
                    ProgressView(value: export.progress)
                        .padding(.top, 6)
                    Button("Cancel") { model.cancel(export) }
                        .padding(.top, 6)
                    Text("You can record again while this finishes.")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .padding(.top, 2)
                case .done:
                    if let summary = export.record.flatMap(StitchModel.hiddenSummary) {
                        Text(verbatim: summary)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    HStack(spacing: 8) {
                        ShareLink(item: export.output) { Label("Share…", systemImage: "square.and.arrow.up") }
                            .buttonStyle(.borderedProminent)
                        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([export.output]) }
                        Button("Open") { NSWorkspace.shared.open(export.output) }
                        if export.record?.texts.isEmpty == false {
                            Button("Check Redactions…") { model.checkHiddenText(in: export) }
                        }
                        Button { model.trashRecent(export.output) } label: {
                            Image(systemName: "trash")
                        }
                        .help("Move to Trash")
                    }
                    .padding(.top, 8)
                    Text(verbatim: "Drag the picture into Slack, Mail or Messages. "
                        + (export.keepsOriginal ? "The original recording is beside it." : "The original recording was deleted."))
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .padding(.top, 4)
                case .failed:
                    if let recording, FileManager.default.fileExists(atPath: recording.url.path) {
                        Button("Show Recording in Finder") { NSWorkspace.shared.activateFileViewerSelecting([recording.url]) }
                            .padding(.top, 6)
                    }
                case .cancelled:
                    EmptyView()
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(16)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.separator))
    }

    @ViewBuilder private var status: some View {
        switch export.status {
        case .waiting:
            Text("Waiting for the video before it to finish")
                .font(.callout.weight(.semibold))
                .foregroundStyle(.secondary)
        case .running:
            Text(verbatim: export.statusText)
                .font(.callout.weight(.semibold))
                .foregroundStyle(.secondary)
                .monospacedDigit()
        case .done:
            Label("Saved", systemImage: "checkmark.circle.fill")
                .font(.callout.weight(.semibold))
                .foregroundStyle(.green)
        case let .failed(message):
            Label {
                Text(verbatim: message)
                    .lineLimit(6)
                    .textSelection(.enabled)
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
            }
            .font(.callout)
        case .cancelled:
            EmptyView()
        }
    }

    private func thumbnail(saved: Bool, recording: URL?) -> some View {
        let image = model.videoThumbnails[saved ? export.output : recording ?? export.output]
            ?? recording.flatMap { model.videoThumbnails[$0] }
        return Button {
            if saved { NSWorkspace.shared.open(export.output) }
        } label: {
            ZStack {
                Color.black
                if let image {
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: 208, height: 117)
                }
                if saved {
                    Image(systemName: "play.fill")
                        .font(.system(size: 15))
                        .foregroundStyle(.white)
                        .frame(width: 38, height: 38)
                        .background(Color.black.opacity(0.5), in: Circle())
                }
            }
            .frame(width: 208, height: 117)
            .clipShape(RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.plain)
        .help(saved ? "Play the video, or drag it into another app" : "")
        .onDrag { saved ? NSItemProvider(contentsOf: export.output) ?? NSItemProvider() : NSItemProvider() }
    }

    // "0:14 · 1920×1080 · 0.7 MB, down from 20.6 MB" once saved, "0:14 · recording 20.6 MB" before.
    private func details(saved: Bool, recording: Clip?) -> String {
        let length = formatDuration(export.duration)
        let original = formatBytes(recording?.fileSize ?? 0)
        guard saved, case let .done(bytes) = export.status else {
            return "\(length) · recording \(original)"
        }
        let (width, height, _) = EncodeJob.canvas(for: export.clips, size: export.size)
        return "\(length) · \(width)×\(height) · \(formatBytes(bytes)), down from \(original)"
    }
}

// Videos and screenshots from before this session, newest first, to share again.
struct RecentVideosList: View {
    @Environment(StitchModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text("Earlier Videos & Screenshots")
                    .font(.headline)
                Spacer()
                HStack(spacing: 0) {
                    Text("in")
                        .foregroundStyle(.secondary)
                    Menu {
                        Button("Show in Finder") { model.showRecordingsFolder() }
                        Button("Change Folder…") { model.chooseRecordingsFolder() }
                        Divider()
                        Button("Show Screenshots in Finder") { model.showScreenshotsFolder() }
                        Button("Change Screenshots Folder…") { model.chooseScreenshotsFolder() }
                    } label: {
                        Text(verbatim: displayPath(model.recordingsFolder))
                            .font(.caption)
                            .foregroundStyle(Color(nsColor: .linkColor))
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .controlSize(.small)
                    .fixedSize()
                    .help("Show the recordings or screenshots folder in the Finder, or choose a different one")
                }
                .font(.caption)
            }
            .padding(.bottom, 6)
            Divider()
            if model.recentVideos.isEmpty {
                Text(model.ready.isEmpty ? "Videos you record and screenshots you copy or save show up here."
                    : "Once you clear the session, its videos and screenshots move here.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 24)
                Spacer(minLength: 0)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(model.recentVideos) { video in
                            RecentVideoRow(video: video)
                            Divider()
                        }
                    }
                }
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }
}

struct RecentVideoRow: View {
    @Environment(StitchModel.self) private var model
    let video: RecentVideo

    var body: some View {
        HStack(spacing: 12) {
            Button { NSWorkspace.shared.open(video.url) } label: {
                ZStack {
                    Color.black
                    if let image = model.videoThumbnails[video.url] {
                        Image(nsImage: image)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .frame(width: 72, height: 41)
                    }
                }
                .frame(width: 72, height: 41)
                .clipShape(RoundedRectangle(cornerRadius: 4))
            }
            .buttonStyle(.plain)
            .help(video.isScreenshot ? "Open the screenshot, or drag it into another app" : "Play the video, or drag it into another app")
            .onDrag { NSItemProvider(contentsOf: video.url) ?? NSItemProvider() }
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: video.date.formatted(date: .abbreviated, time: .shortened))
                    .fontWeight(.medium)
                Text(verbatim: details)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            .help(video.url.lastPathComponent)
            Spacer()
            ShareLink(item: video.url) { Image(systemName: "square.and.arrow.up") }
                .buttonStyle(.borderless)
                .help("Share…")
            Button { NSWorkspace.shared.activateFileViewerSelecting([video.url]) } label: {
                Image(systemName: "folder")
            }
            .buttonStyle(.borderless)
            .help("Show in Finder")
            Button { model.trashRecent(video.url) } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(.borderless)
            .help("Move to Trash")
        }
        .padding(.vertical, 7)
        .padding(.horizontal, 4)
        .contentShape(Rectangle())
        .contextMenu {
            Button("Open") { NSWorkspace.shared.open(video.url) }
            ShareLink("Share…", item: video.url)
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([video.url]) }
            Divider()
            Button("Move to Trash") { model.trashRecent(video.url) }
        }
    }

    // "0:14 · 0.7 MB" for a video, "Screenshot · 2880×1800 · 0.3 MB" for a screenshot.
    private var details: String {
        guard video.isScreenshot else {
            return (video.duration.map { formatDuration($0) + " · " } ?? "") + formatBytes(video.bytes)
        }
        return "Screenshot · " + (video.pixels.map { "\(Int($0.width))×\(Int($0.height)) · " } ?? "") + formatBytes(video.bytes)
    }
}

struct SingleBottomBar: View {
    @Environment(StitchModel.self) private var model

    var body: some View {
        @Bindable var settings = model
        HStack(spacing: 16) {
            Toggle("Record Microphone", isOn: $settings.recordMicrophone)
                .fixedSize()
                .help("Adds your voice to new recordings. Sound your Mac plays isn't recorded.")
            Toggle("Keep Original", isOn: $settings.keepsOriginals)
                .fixedSize()
                .help("Off: each recording is deleted once its MP4 is saved. On: the recording stays beside the MP4.")
            Spacer(minLength: 8)
            RestartToUpdate()
            OutputMenu(help: "The video's maximum size and quality. 1080p suits most uses. Recordings smaller than that aren't enlarged. Higher quality makes a larger file.")
        }
        .toggleStyle(.checkbox)
        .disabled(model.recording.isRecording)
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
    }
}
