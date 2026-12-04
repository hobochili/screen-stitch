import SwiftUI

// A screenshot and its boxes. Click a word to cover it, and the next word along to cover the phrase. Drag over anything,
// or type text, to cover it, and click a box to take it off. Copy saves it and puts it on the clipboard, then closes.
struct ScreenshotEditor: View {
    static let margin: CGFloat = 16
    // The controls' height with one line of status, for sizing the window.
    static let controlsHeight: CGFloat = 80

    @Environment(StitchModel.self) private var model
    let shot: Screenshot
    let close: () -> Void
    @State private var draft = ""
    @FocusState private var typing: Bool
    // A box being dragged out, in the shown picture's points.
    @State private var drag: CGRect?
    @State private var hovered: UUID?
    // Where the pointer is over the picture, in the shown picture's points.
    @State private var pointer: CGPoint?
    @State private var saveFailure: String?

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { geometry in
                let shown = shownSize(in: geometry.size)
                picture(shown)
                    .frame(width: shown.width, height: shown.height)
                    .position(x: geometry.size.width / 2, y: geometry.size.height / 2)
            }
            .padding(Self.margin)
            .background(Color(nsColor: .underPageBackgroundColor))
            Divider()
            controls
        }
    }

    // At its size on screen if that fits, never larger.
    private func shownSize(in space: CGSize) -> CGSize {
        let points = CGSize(width: shot.size.width / shot.scale, height: shot.size.height / shot.scale)
        let fit = min(1, space.width / points.width, space.height / points.height)
        return CGSize(width: (points.width * fit).rounded(.down), height: (points.height * fit).rounded(.down))
    }

    private func picture(_ shown: CGSize) -> some View {
        let toShown = shown.width / shot.size.width
        return ZStack(alignment: .topLeading) {
            Image(decorative: shot.image, scale: 1)
                .resizable()
                .interpolation(.high)
            ForEach(shot.boxes) { box in
                boxView(box, rect: CGRect(x: box.rect.minX * toShown, y: box.rect.minY * toShown,
                                          width: box.rect.width * toShown, height: box.rect.height * toShown))
            }
            // What a click would cover, while the pointer is on a word that isn't covered yet.
            if let area = clickable(toShown: toShown) {
                RoundedRectangle(cornerRadius: 3)
                    .fill(Color.accentColor.opacity(0.18))
                    .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(Color.accentColor, lineWidth: 1.5))
                    .frame(width: area.width, height: area.height)
                    .offset(x: area.minX, y: area.minY)
                    .allowsHitTesting(false)
            }
            if let drag {
                Rectangle()
                    .fill(.black.opacity(0.55))
                    .overlay(Rectangle().strokeBorder(.white, style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
                    .frame(width: drag.width, height: drag.height)
                    .offset(x: drag.minX, y: drag.minY)
                    .allowsHitTesting(false)
            }
        }
        .contentShape(Rectangle())
        .onContinuousHover { phase in
            if case let .active(point) = phase { pointer = point } else { pointer = nil }
        }
        .pointerStyle(clickable(toShown: toShown) == nil ? nil : .link)
        .onTapGesture { point in
            if let word = shot.word(at: CGPoint(x: point.x / toShown, y: point.y / toShown)) {
                shot.cover(word)
            }
        }
        // One shadow around the whole picture, not one blurring each box's edges.
        .compositingGroup()
        .shadow(color: .black.opacity(0.25), radius: 6, y: 2)
        .simultaneousGesture(DragGesture(minimumDistance: 3).onChanged { value in
            let start = value.startLocation, end = value.location
            drag = CGRect(x: min(start.x, end.x), y: min(start.y, end.y), width: abs(end.x - start.x), height: abs(end.y - start.y))
                .intersection(CGRect(origin: .zero, size: shown))
        }.onEnded { _ in
            if let drag, !drag.isNull {
                shot.addBox(Screenshot.pixels(of: drag, shownAt: shown, imageSize: shot.size))
            }
            drag = nil
        })
    }

    // The area a click would cover, in the shown picture's points. Nil unless the pointer is on a word, not a box.
    private func clickable(toShown: CGFloat) -> CGRect? {
        guard drag == nil, hovered == nil, let pointer,
              let word = shot.word(at: CGPoint(x: pointer.x / toShown, y: pointer.y / toShown)) else { return nil }
        let rect = shot.phrase(with: word).rect
        return CGRect(x: rect.minX * toShown, y: rect.minY * toShown, width: rect.width * toShown, height: rect.height * toShown)
    }

    // Black, as it will be burned in. Pointing at it shows it can be taken off.
    private func boxView(_ box: Screenshot.Box, rect: CGRect) -> some View {
        let isHovered = hovered == box.id
        return Rectangle()
            .fill(isHovered ? Color.red.opacity(0.55) : .black)
            .overlay {
                if isHovered, rect.width >= 16, rect.height >= 16 {
                    Image(systemName: "xmark")
                        .font(.system(size: min(14, rect.height * 0.6), weight: .bold))
                        .foregroundStyle(.white)
                }
            }
            .frame(width: max(rect.width, 1), height: max(rect.height, 1))
            .contentShape(Rectangle())
            .onHover { inside in
                if inside {
                    hovered = box.id
                } else if hovered == box.id {
                    hovered = nil
                }
            }
            .onTapGesture {
                hovered = nil
                shot.remove(box)
            }
            .help(box.text.map { "Covers “\($0)”. Click to take it off." } ?? "Click to take this box off")
            .offset(x: rect.minX, y: rect.minY)
    }

    private var controls: some View {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let canRedact = text.count >= 2 && !shot.isSearching
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                TextField("Text to redact", text: $draft)
                    .textFieldStyle(.roundedBorder)
                    .focused($typing)
                    .frame(width: 220)
                    .onSubmit { if canRedact { redact(text) } }
                Button("Redact") { redact(text) }
                    .disabled(!canRedact)
                    .help("Find this text in the screenshot and cover it")
                Spacer(minLength: 12)
                if let file = shot.savedFile, shot.isSaved {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([file]) }
                }
                Button("Delete", role: .destructive) { delete() }
                    .disabled(shot.isSearching)
                    .help(shot.savedFile == nil ? "Close without keeping it" : "Move the saved file to the Trash and close")
                Button(shot.isSaved ? "Saved" : "Save") { save() }
                    .keyboardShortcut("s")
                    .disabled(shot.isSearching || shot.isSaved)
                    .help(shot.original == nil ? "Save it as a PNG in \(displayPath(model.screenshotsFolder))"
                        : "Save a redacted copy as a PNG in \(displayPath(model.screenshotsFolder)). The original isn't changed.")
                Button("Copy") { copy() }
                    // While there's text in the field, ⌘C copies that text instead.
                    .keyboardShortcut(typing && !draft.isEmpty ? nil : KeyboardShortcut("c"))
                    .buttonStyle(.borderedProminent)
                    .disabled(shot.isSearching)
                    .help("Copy it to the clipboard, save it in \(displayPath(model.screenshotsFolder)) and close")
            }
            status
                .font(.callout)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, Self.margin)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var status: some View {
        if shot.isSearching {
            HStack(spacing: 6) {
                ProgressView()
                    .controlSize(.small)
                Text("Looking for text to redact…")
                    .foregroundStyle(.secondary)
            }
        } else if let saveFailure {
            Text(verbatim: saveFailure)
                .foregroundStyle(.orange)
        } else if let file = shot.savedFile, shot.isSaved {
            Text(verbatim: "Saved as “\(file.lastPathComponent)” in \(displayPath(file.deletingLastPathComponent())).")
                .foregroundStyle(.secondary)
        } else {
            let hint = Text("Click a word to cover it, or drag over anything. Click a box to take it off.")
                .foregroundStyle(.tertiary)
            if let note = shot.note {
                Text(verbatim: note).foregroundStyle(shot.noteWarns ? .orange : .secondary) + Text(verbatim: " ") + hint
            } else {
                hint
            }
        }
    }

    private func redact(_ text: String) {
        shot.cover([text], fromList: false)
        draft = ""
    }

    private func save() {
        do {
            try shot.save(in: model.screenshotsFolder)
            filesChanged()
        } catch {
            saveFailure = "Couldn't save it in \(displayPath(model.screenshotsFolder)): \(error.localizedDescription)"
        }
    }

    private func copy() {
        do {
            if try shot.copy(savingIn: model.screenshotsFolder) {
                filesChanged()
                close()
            }
        } catch {
            saveFailure = "Copied, but couldn't save it in \(displayPath(model.screenshotsFolder)): \(error.localizedDescription)"
        }
    }

    private func delete() {
        let name = shot.savedFile?.lastPathComponent ?? ""
        do {
            try shot.delete(using: model.moveToTrash)
            filesChanged()
            close()
        } catch {
            saveFailure = "Couldn't move “\(name)” to the Trash: \(error.localizedDescription)"
        }
    }

    private func filesChanged() {
        saveFailure = nil
        if model.mode == .single {
            model.refreshRecentVideos()
        }
    }
}
