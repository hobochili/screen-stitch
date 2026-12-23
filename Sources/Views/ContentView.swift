import SwiftUI

// Command Line Tools lack the SwiftUIMacros plugin, so view state lives on the model instead of @State.
struct ContentView: View {
    @Environment(StitchModel.self) private var model
    @Environment(\.undoManager) private var undoManager
    @State private var windowSize = CGSize(width: 1100, height: 760)

    var body: some View {
        VStack(spacing: 0) {
            if model.tools == nil {
                ContentUnavailableView {
                    Label("FFmpeg isn't installed", systemImage: "exclamationmark.triangle")
                } description: {
                    Text("Screen Stitch uses FFmpeg to combine and compress clips. Install it with Homebrew (`brew install ffmpeg`), then click Quit & Reopen.")
                } actions: {
                    Button("Quit & Reopen") { model.relaunch() }
                }
            } else if model.page == .library {
                SingleRecordingView()
            } else if model.clips.isEmpty {
                if model.isRestoringSlowly {
                    ProgressView()
                        .controlSize(.small)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if !model.isRestoring {
                    EmptyStateView()
                }
            } else {
                ClipList()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            let shows = model.page == .stitch && model.hasBottomBar
            VStack(spacing: 0) {
                if shows {
                    Divider()
                    BottomBar()
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .background(.background)
            .animation(.snappy, value: shows)
        }
        .navigationTitle(model.page == .stitch ? "Stitch" : "Screen Stitch")
        .frame(minWidth: 720, minHeight: 560)
        .onGeometryChange(for: CGSize.self, of: { $0.size }) { windowSize = $0 }
        .overlay {
            if model.page == .stitch, model.isProbing {
                ProgressView("Reading clips…")
                    .padding(20)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
            }
        }
        // The permission card isn't a sheet: macOS won't quit an app with a sheet open, which breaks the
        // Quit & Reopen that granting Screen Recording asks for.
        .overlay {
            if model.recording.state == .systemPicker || model.recording.state == .needsPermission {
                ZStack {
                    Color.black.opacity(0.15)
                    if model.recording.state == .systemPicker {
                        ChoosingCard()
                    } else {
                        PermissionNeeded()
                    }
                }
            }
        }
        .sheet(isPresented: Binding(
            get: { model.recording.state == .picking },
            set: { presented in
                if !presented, model.recording.state == .picking {
                    model.recording.cancelRecording()
                }
            }
        )) {
            TargetPicker()
                .savedNotice(model)
        }
        .sheet(item: Binding(get: { model.redactingClip }, set: { if $0 == nil { model.closeRedactions() } })) { redaction in
            // Nearly as big as the window, since small print needs room to click and box.
            DrawRedactionsSheet(redaction: redaction)
                .frame(width: max(windowSize.width - 60, 700), height: max(windowSize.height - 60, 500))
                .savedNotice(model)
        }
        .sheet(isPresented: Binding(get: { model.showsHideTextList }, set: { model.showsHideTextList = $0 })) {
            HideTextListSheet()
                .savedNotice(model)
        }
        .sheet(item: Binding(get: { model.hiddenTextReview }, set: { if $0 == nil { model.closeHiddenTextReview() } }), onDismiss: {
            if model.opensHideTextListAfterReview {
                model.opensHideTextListAfterReview = false
                model.showsHideTextList = true
            }
        }) { review in
            HiddenTextReviewSheet(review: review)
                .frame(width: max(windowSize.width - 60, 920), height: max(windowSize.height - 60, 600))
                .savedNotice(model)
        }
        .overlay {
            if model.isDropTargeted {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(Color.accentColor, lineWidth: 3)
                    .padding(6)
                    .allowsHitTesting(false)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            model.drop(urls)
        } isTargeted: { targeted in
            model.isDropTargeted = targeted && !model.isDraggingOut
        }
        .onChange(of: undoManager, initial: true) { model.undoManager = undoManager }
        // The drop-down goes with its button. Otherwise it would open by itself when the button came back.
        .onChange(of: model.offersStitched) { _, offers in
            if !offers { model.showsStitched = false }
        }
        // On the stitch, the clip buttons wait until there's a clip. Before then, the start screen and the File menu offer
        // the same things.
        .toolbar {
            let locked = model.tools == nil
            if !locked, model.page == .stitch {
                ToolbarItem(placement: .navigation) {
                    Button("Back", systemImage: "chevron.left") { model.page = .library }
                        .help("Back to everything you've made")
                        .disabled(model.recording.isRecording)
                }
            }
            if model.update != nil {
                ToolbarItem {
                    RestartToUpdateButton()
                }
            }
            if model.offersStitched {
                ToolbarItem {
                    StitchedVideosButton()
                }
            }
            if !locked, model.page == .library {
                ToolbarItem {
                    StitchButton()
                }
            }
            if model.page == .stitch, !model.clips.isEmpty {
                ToolbarItemGroup {
                    Toggle(isOn: Binding(get: { model.recordMicrophone }, set: { model.recordMicrophone = $0 })) {
                        Label("Record Microphone", systemImage: model.recordMicrophone ? "mic.fill" : "mic.slash")
                    }
                    .help(model.recordMicrophone ? "Turn off the microphone for new recordings" : "Turn on the microphone for new recordings")
                    .disabled(model.recording.isRecording)
                    Toggle(isOn: Binding(get: { model.isWatching }, set: { $0 ? model.startWatching() : model.stopWatching() })) {
                        Label("Watch for Recordings", systemImage: "eye")
                    }
                    .help(model.isWatching
                        ? "Stop watching \(model.watchFolder?.lastPathComponent ?? "")"
                        : "Watch \(StitchModel.screenshotFolder().lastPathComponent) for new screen recordings")
                    Button("Add Videos…", systemImage: "plus") { model.chooseFiles() }
                        .help("Add video files to the list")
                        .disabled(locked)
                }
            }
            if !locked {
                ToolbarItem {
                    RedactTextButton()
                }
            }
        }
    }
}

// Opens the stitch, with the videos selected in the list once there are several. A single one selected is often only
// what was clicked last.
struct StitchButton: View {
    @Environment(StitchModel.self) private var model

    var body: some View {
        let videos = model.librarySelection.count < 2 ? [] : model.videosToStitch(from: model.selectedFiles)
        Button { model.stitchFromList(videos) } label: {
            Label(videos.isEmpty ? "Stitch" : model.stitchTitle(for: videos), systemImage: "film.stack")
                .labelStyle(.titleAndIcon)
        }
        .help(!videos.isEmpty ? "Open the stitch with the selected videos added"
            : model.clips.isEmpty ? "Record takes or add videos, and stitch them into one"
            : model.clips.count == 1 ? "Back to the stitch, with 1 clip" : "Back to the stitch, with \(model.clips.count) clips")
        .disabled(model.recording.isRecording)
    }
}

// Recording takes is the main way to start, so it gets the one big button, and videos you already have go under "or".
// Watch for Recordings is in the File menu.
struct EmptyStateView: View {
    @Environment(StitchModel.self) private var model

    var body: some View {
        VStack(spacing: 0) {
            Spacer()
            VStack(spacing: 8) {
                Text("Record Takes, Then Stitch Them into One Video")
                    .font(.title2.weight(.semibold))
                Text("They play top to bottom, and the finished video is a small MP4 that's easy to share.")
                    .foregroundStyle(.secondary)
            }
            .multilineTextAlignment(.center)
            .padding(.bottom, 32)

            Button { model.recording.startRecording() } label: {
                Label("Record Screen", systemImage: "record.circle")
                    .font(.title3.weight(.semibold))
                    .frame(minWidth: 260)
                    .padding(.vertical, 4)
            }
            .buttonStyle(.borderedProminent)
            .tint(.red)
            .controlSize(.extraLarge)
            .padding(.bottom, 12)

            Text("Pick a window, display or area to record.")
                .foregroundStyle(.secondary)
            if model.useGlobalShortcuts {
                Text(verbatim: "Press \(model.recordCombo.label) in any app to choose what to record, then again to start and again to stop.")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .padding(.top, 4)
            }

            OrDivider()
                .padding(.top, 40)
                .padding(.bottom, 16)

            HStack(spacing: 12) {
                let recordings = model.todaysRecordings.count
                if recordings > 0 {
                    Button { model.addTodaysRecordings() } label: {
                        Label {
                            Text(verbatim: StitchModel.todaysRecordingsTitle(recordings))
                        } icon: {
                            // Full size, it makes this button taller than the one beside it.
                            Image(systemName: "film.stack").imageScale(.small)
                        }
                    }
                    .help("Add what you recorded from the list today and haven't stitched yet")
                }
                Button { model.chooseFiles() } label: {
                    Label("Add Videos…", systemImage: "plus")
                }
                .help("Add existing video files")
            }
            .controlSize(.large)
            Text("You can also drop videos anywhere in this window.")
                .font(.caption)
                .foregroundStyle(.tertiary)
                .padding(.top, 8)

            Spacer()
        }
        .padding(.horizontal, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            model.today = Date()
            model.refreshRecentVideos()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refreshReady()
            model.refreshRecentVideos()
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged).receive(on: DispatchQueue.main)) { _ in
            model.today = Date()
        }
    }
}

struct OrDivider: View {
    var body: some View {
        HStack(spacing: 12) {
            VStack { Divider() }
            Text("or")
                .foregroundStyle(.secondary)
            VStack { Divider() }
        }
        .frame(width: 320)
    }
}

// A still rather than a video, to cover what's private and then copy or save.
struct TakeScreenshotButton: View {
    @Environment(StitchModel.self) private var model

    var body: some View {
        Button { model.screenshots.start() } label: {
            Label("Take Screenshot", systemImage: "camera.viewfinder")
        }
        .help("Take a picture of an area, window or display, cover anything private, then copy or save it"
            + (model.useGlobalShortcuts ? ". Press \(model.screenshotCombo.label) in any app." : ""))
    }
}

struct RecordingsFolderLine: View {
    @Environment(StitchModel.self) private var model

    // The path opens a menu, as a path in the Finder does. The menu brings its own padding, which stands in for a space.
    var body: some View {
        HStack(spacing: 0) {
            Text("Recordings save to")
                .foregroundStyle(.secondary)
            Menu {
                Button("Show in Finder") { model.showRecordingsFolder() }
                Button("Change Folder…") { model.chooseRecordingsFolder() }
            } label: {
                Text(verbatim: displayPath(model.recordingsFolder))
                    .font(.caption)
                    .foregroundStyle(Color(nsColor: .linkColor))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .controlSize(.small)
            .fixedSize()
            .help("Show the recordings folder in the Finder, or choose a different one")
        }
        .font(.caption)
    }
}

struct ChoosingCard: View {
    @Environment(StitchModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label("Choose in the macOS picker", systemImage: "record.circle")
                .font(.title3.weight(.semibold))
            VStack(alignment: .leading, spacing: 10) {
                step(1, "In the macOS picker, click the window, app or display you want to record.")
                step(2, "Recording starts right away, and this window hides.")
                step(3, "When you're done, click Stop in the floating bar at the top of the screen. Stop is also in the menu bar. "
                    + (model.page == .stitch ? "The recording is added to the stitch." : "The recording is compressed and shows in the list."))
            }
            VStack(alignment: .leading, spacing: 4) {
                Toggle("Record Microphone", isOn: Binding(get: { model.recordMicrophone }, set: { model.recordMicrophone = $0 }))
                    .font(.caption)
                RecordingsFolderLine()
            }
            HStack {
                Spacer()
                Button("Cancel") { model.recording.cancelRecording() }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(24)
        .frame(width: 470)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
        .shadow(radius: 20)
    }

    private func step(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(verbatim: "\(number)")
                .font(.callout.weight(.bold))
                .frame(width: 22, height: 22)
                .background(Circle().fill(Color.accentColor.opacity(0.2)))
            Text(verbatim: text)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
