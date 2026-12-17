import SwiftUI

// The session's saved videos and screenshots, newest first, to drag into a form or a message. A click picks one, ⌘- or
// ⇧-click picks more, and dragging a picked file takes every picked one along.
struct ReadyTray: View {
    @Environment(StitchModel.self) private var model
    // Offered where nothing else on screen clears the session.
    var clears = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("Ready to Attach")
                    .font(.headline)
                    .fixedSize()
                Text(model.ready.count == 1 ? "Drag it into a form or a message." : "Drag into a form or a message. ⌘-click to pick several.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Group {
                    Button("Show in Finder") {
                        let picked = model.ready.map(\.url).filter { model.readyPicks.contains($0) }
                        NSWorkspace.shared.activateFileViewerSelecting(picked.isEmpty ? model.ready.map(\.url) : picked)
                    }
                    .help("Show these files in the Finder, or just the picked ones")
                    if clears {
                        Button("Clear Session") { model.clearSession() }
                            .help("Start a new session. You can choose to move its files to the Trash.")
                    }
                }
                .controlSize(.small)
                .fixedSize()
            }
            ScrollViewReader { scroller in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(model.ready) { file in
                            ReadyTile(file: file)
                                .id(file.url)
                        }
                    }
                    .padding(1)
                }
                .onChange(of: model.ready.first?.url) { _, newest in
                    if let newest {
                        withAnimation(.snappy) { scroller.scrollTo(newest, anchor: .leading) }
                    }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 12)
        .contentShape(Rectangle())
        .onTapGesture { model.readyPicks = [] }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refreshReady()
        }
    }
}

struct ReadyTile: View {
    @Environment(StitchModel.self) private var model
    let file: RecentVideo
    @State private var hovering = false
    private static let padding: CGFloat = 6, pictureWidth: CGFloat = 72, spacing: CGFloat = 10

    var body: some View {
        let picked = model.readyPicks.contains(file.url)
        HStack(spacing: Self.spacing) {
            ZStack {
                Color.black
                if let image = model.videoThumbnails[file.url] {
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: Self.pictureWidth, height: 45)
                }
                if !file.isScreenshot {
                    Image(systemName: "play.fill")
                        .font(.system(size: 9))
                        .foregroundStyle(.white)
                        .frame(width: 20, height: 20)
                        .background(Color.black.opacity(0.5), in: Circle())
                }
            }
            .frame(width: Self.pictureWidth, height: 45)
            .clipShape(RoundedRectangle(cornerRadius: 4))
            // Two lines, since the names the app gives differ only at the end.
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: file.url.deletingPathExtension().lastPathComponent)
                    .font(.callout.weight(.medium))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                Text(verbatim: details)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(Self.padding)
        .frame(width: 250)
        .background(picked ? Color.accentColor.opacity(0.16) : Color.secondary.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(picked ? Color.accentColor : Color(nsColor: .separatorColor), lineWidth: picked ? 1.5 : 1)
        }
        .overlay(ReadyFileInput(file: file.url, model: model, pictureEdge: Self.padding + Self.pictureWidth + Self.spacing / 2))
        // Over the click and drag input, so pressing one never picks or drags the tile.
        .overlay(alignment: .bottomTrailing) {
            if hovering {
                let files = model.readyToDrag(file.url)
                let them = files.count == 1 ? "" : " the \(files.count) picked files"
                HStack(spacing: 0) {
                    button("xmark", "Remove from List", help: "Remove\(them) from the list, and keep the file\(them.isEmpty ? "" : "s")") {
                        model.removeReady(files)
                    }
                    button("trash", "Move to Trash", help: files.count == 1 ? "Move to Trash" : "Move\(them) to the Trash") {
                        model.trashSaved(files)
                    }
                }
                .padding(3)
            }
        }
        .onHover { hovering = $0 }
    }

    private func button(_ symbol: String, _ label: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .help(help)
        .accessibilityLabel(label)
    }

    // "Video · 1:52 · 4.2 MB" or "Screenshot · 0.3 MB".
    private var details: String {
        file.isScreenshot ? "Screenshot · \(formatBytes(file.bytes))"
            : "Video · " + (file.duration.map { formatDuration($0) + " · " } ?? "") + formatBytes(file.bytes)
    }
}

// Clicks, drags and the menu for a tile, in AppKit, since SwiftUI drags only one file at a time. A tile takes the first
// click, so a file can be dragged out while another app is in front.
struct ReadyFileInput: NSViewRepresentable {
    let file: URL
    let model: StitchModel
    // How far from the tile's left edge a click counts as on its picture.
    let pictureEdge: CGFloat

    func makeNSView(context: Context) -> InputView {
        InputView()
    }

    func updateNSView(_ view: InputView, context: Context) {
        view.file = file
        view.model = model
        view.pictureEdge = pictureEdge
        view.toolTip = "\(file.lastPathComponent)\nClick the picture to preview it, or double-click to open it. "
            + "Drag it into a form or a message."
    }

    final class InputView: NSView, NSDraggingSource {
        var file: URL?
        weak var model: StitchModel?
        var pictureEdge: CGFloat = 0
        private var down: NSEvent?
        private var wasPicked = false
        private var dragged = false
        private var previews = false

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        // Dragging a file out leaves the window behind the page it's going to. A click without a drag brings it forward.
        override func shouldDelayWindowOrdering(for event: NSEvent) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            guard let model, let file else { return }
            down = event
            dragged = false
            wasPicked = model.readyPicks.contains(file)
            if event.modifierFlags.contains(.command) {
                model.pick(file, .toggle)
            } else if event.modifierFlags.contains(.shift) {
                model.pick(file, .range)
            } else if !wasPicked {
                model.pick(file, .only)
            }
            previews = event.clickCount == 1 && event.modifierFlags.isDisjoint(with: [.command, .shift, .control])
                && convert(event.locationInWindow, from: nil).x < pictureEdge
            if event.clickCount == 2 {
                NSWorkspace.shared.open(file)
            }
        }

        // A picked file clicked without dragging becomes the only one picked, as in the Finder. A plain click on the
        // picture also previews it.
        override func mouseUp(with event: NSEvent) {
            guard let model, let file, !dragged else { return }
            if wasPicked, event.modifierFlags.isDisjoint(with: [.command, .shift]) {
                model.pick(file, .only)
            }
            if previews {
                model.previewReady(file)
            }
        }

        override func mouseDragged(with event: NSEvent) {
            guard let model, let file, let down, !dragged,
                  hypot(event.locationInWindow.x - down.locationInWindow.x, event.locationInWindow.y - down.locationInWindow.y) >= 3
            else { return }
            dragged = true
            NSApp.preventWindowOrdering()
            let items = NSDraggingItem.files(model.readyToDrag(file), from: convert(down.locationInWindow, from: nil)) { url in
                model.videoThumbnails[url] ?? NSWorkspace.shared.icon(forFile: url.path)
            }
            model.isDraggingOut = true
            beginDraggingSession(with: items, event: down, source: self).animatesToStartingPositionsOnCancelOrFail = true
        }

        // Copied out to other apps, never moved, and not dropped back on this window as a clip or an image to redact.
        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
            context == .outsideApplication ? .copy : []
        }

        func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
            model?.isDraggingOut = false
        }

        override func menu(for event: NSEvent) -> NSMenu? {
            guard let model, let file else { return nil }
            if !model.readyPicks.contains(file) {
                model.pick(file, .only)
            }
            let files = model.readyToDrag(file)
            let menu = NSMenu()
            menu.addItem(MenuAction(files.count == 1 ? "Open" : "Open \(files.count) Files") { files.forEach { NSWorkspace.shared.open($0) } })
            menu.addItem(MenuAction("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting(files) })
            menu.addItem(MenuAction("Copy") { model.copyReady(files) })
            menu.addItem(NSSharingServicePicker(items: files).standardShareMenuItem)
            if files.count == 1, model.hiddenRecord(for: file)?.isEmpty == false {
                menu.addItem(MenuAction("Check Redactions…") { model.checkHiddenText(in: file) })
            }
            menu.addItem(.separator())
            menu.addItem(MenuAction("Remove from List") { model.removeReady(files) })
            menu.addItem(MenuAction("Move to Trash") { model.trashSaved(files) })
            return menu
        }
    }
}

extension NSDraggingItem {
    // Files dragged together, each as its picture shrunk to fit 96×60 and fanned out a little from where the drag began.
    // A caption shows along the bottom of a file's picture.
    static func files(_ urls: [URL], from start: CGPoint, image: (URL) -> NSImage, caption: (URL) -> String? = { _ in nil })
        -> [NSDraggingItem] {
        urls.enumerated().map { index, url in
            let item = NSDraggingItem(pasteboardWriter: url as NSURL)
            var picture = image(url)
            let fit = min(96 / max(picture.size.width, 1), 60 / max(picture.size.height, 1))
            let size = CGSize(width: (picture.size.width * fit).rounded(), height: (picture.size.height * fit).rounded())
            if let caption = caption(url) {
                picture = captioned(picture, caption, size: size)
            }
            let offset = CGFloat(min(index, 4)) * 5
            item.setDraggingFrame(CGRect(x: start.x - size.width / 2 + offset, y: start.y - size.height / 2 - offset,
                                         width: size.width, height: size.height), contents: picture)
            return item
        }
    }

    private static func captioned(_ picture: NSImage, _ caption: String, size: CGSize) -> NSImage {
        NSImage(size: size, flipped: false) { rect in
            picture.draw(in: rect)
            let text = NSAttributedString(string: caption, attributes: [
                .font: NSFont.systemFont(ofSize: 9, weight: .semibold),
                .foregroundColor: NSColor.white,
            ])
            let band = CGRect(x: 0, y: 0, width: rect.width, height: min(14, rect.height))
            NSColor.black.withAlphaComponent(0.7).setFill()
            band.fill()
            let textSize = text.size()
            text.draw(at: CGPoint(x: (band.width - textSize.width) / 2, y: (band.height - textSize.height) / 2))
            return true
        }
    }
}

// A menu item that runs a closure.
final class MenuAction: NSMenuItem {
    private let handler: () -> Void

    init(_ title: String, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
    }

    @available(*, unavailable)
    required init(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @objc private func run() {
        handler()
    }
}
