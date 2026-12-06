@preconcurrency import AVFoundation
import SwiftUI

// Draw Redactions: click a word in the video to redact it wherever it shows, or drag over anything to cover it.
// A new box covers the whole clip until its start or end is moved.
struct DrawRedactionsSheet: View {
    @Environment(StitchModel.self) private var model
    let redaction: ClipRedaction

    var body: some View {
        let clip = redaction.clip
        let boxes = model.boxes(in: clip)
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                RedactionCanvas(redaction: redaction)
                    .frame(minWidth: 400, minHeight: 300)
                Divider()
                HStack(spacing: 10) {
                    Button { redaction.step(-1) } label: { Image(systemName: "backward.frame.fill") }
                        .keyboardShortcut(.leftArrow, modifiers: [])
                        .help("Back one frame (←)")
                    Button { redaction.togglePlaying() } label: {
                        Image(systemName: redaction.isPlaying ? "pause.fill" : "play.fill")
                            .frame(width: 16)
                    }
                    .keyboardShortcut(.space, modifiers: [])
                    .help(redaction.isPlaying ? "Pause (Space)" : "Play (Space)")
                    Button { redaction.step(1) } label: { Image(systemName: "forward.frame.fill") }
                        .keyboardShortcut(.rightArrow, modifiers: [])
                        .help("Forward one frame (→)")
                    Text(verbatim: "\(Self.clock(redaction.time)) / \(formatDuration(clip.duration))")
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .fixedSize()
                    RedactionTimeline(redaction: redaction, boxes: boxes)
                    Toggle(isOn: Binding(get: { model.magnifiesRedactions }, set: { model.magnifiesRedactions = $0 })) {
                        Image(systemName: "plus.magnifyingglass")
                    }
                    .toggleStyle(.button)
                    .keyboardShortcut("m", modifiers: [])
                    .help(model.magnifiesRedactions ? "Stop magnifying under the pointer (M)" : "Magnify the frame under the pointer (M)")
                }
                .buttonStyle(.borderless)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }
            Divider()
            VStack(alignment: .leading, spacing: 10) {
                Text("Draw Redactions")
                    .font(.headline)
                Text(verbatim: clip.name)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text("\(model.magnifiesRedactions ? "Click" : "Pause, then click") a word to redact it wherever it shows, and the next word along for a phrase. Drag over anything else to cover it with a box.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if !redaction.clicked.isEmpty {
                    clickedText(clip: clip)
                }
                if !boxes.isEmpty {
                    List(selection: Binding(get: { redaction.selected }, set: { redaction.selected = $0 })) {
                        ForEach(Array(boxes.enumerated()), id: \.element.id) { index, box in
                            HStack {
                                Text(verbatim: "Box \(index + 1)")
                                if box.path != nil {
                                    Image(systemName: "scope")
                                        .foregroundStyle(.secondary)
                                        .help("Follows what it covers")
                                }
                                Spacer()
                                Text(verbatim: "\(Self.clock(box.start))–\(Self.clock(box.end))")
                                    .font(.callout.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            .tag(box.id)
                        }
                    }
                    .frame(height: min(CGFloat(boxes.count) * 28 + 10, 170))
                    if let id = redaction.selected, let box = boxes.first(where: { $0.id == id }) {
                        selectedControls(box, clip: clip)
                    }
                }
                Spacer(minLength: 0)
                HStack {
                    Spacer()
                    Button("Done") { model.closeRedactions() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(!model.following.isEmpty)
                        .help(model.following.isEmpty ? "" : "Wait for the box to be followed through the clip, or turn following off")
                }
            }
            .padding(16)
            .frame(width: 270)
        }
    }

    // Each clicked word or phrase, and what the search made of it.
    private func clickedText(clip: Clip) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if !model.redactsText {
                HStack(alignment: .firstTextBaseline) {
                    Text("Redact Text is off, so clicked text isn't covered.")
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Turn On") { model.redactsText = true }
                }
            }
            ForEach(redaction.clicked) { item in
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(verbatim: "“\(item.text)”")
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        Button { redaction.remove(item, in: model) } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.borderless)
                            .foregroundStyle(.secondary)
                            .help("Take it off the Redact Text list")
                    }
                    clickedStatus(item, clip: clip)
                        .font(.caption)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .font(.callout)
        .controlSize(.small)
    }

    @ViewBuilder private func clickedStatus(_ item: ClickedText, clip: Clip) -> some View {
        if let box = item.box, model.boxes(in: clip).contains(where: { $0.id == box }) {
            Text("Covered by a box that follows it instead.")
                .foregroundStyle(.secondary)
        } else if !item.isListed {
            Text(item.text.count < 2 ? "Too short to look for. Click the next word too." : "Adding it to the Redact Text list…")
                .foregroundStyle(.secondary)
        } else if !model.redactsText {
            // The warning above says why it isn't covered.
            EmptyView()
        } else if let found = model.search(for: item, in: redaction) {
            if found.whereClicked {
                Text(found.places == 1 ? "Found in 1 place in this clip" : "Found in \(found.places) places in this clip")
                    .foregroundStyle(.secondary)
            } else {
                HStack(alignment: .firstTextBaseline) {
                    Text("Not found where you clicked, so it may show.")
                        .foregroundStyle(.orange)
                    Button("Draw a Box") { redaction.drawBox(over: item, in: model) }
                        .help("Cover it with a box that follows it")
                }
            }
        } else if let failure = model.textSearches[clip.url]?.failure {
            Text(verbatim: "Couldn't look for it. \(failure)")
                .foregroundStyle(.orange)
        } else {
            let progress = model.textSearches[clip.url].map { $0.isBusy ? $0.progress : 0 } ?? 0
            Text(verbatim: progress > 0 ? "Looking for it… \(Int(progress * 100))%" : "Looking for it…")
                .foregroundStyle(.secondary)
        }
    }

    private func selectedControls(_ box: DrawnBox, clip: Clip) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Button("Start Here") { model.changeBox(box.id, in: clip, start: redaction.time) }
                    .help("Start covering at the frame on screen")
                Button("End Here") { model.changeBox(box.id, in: clip, end: redaction.time) }
                    .help("Stop covering after the frame on screen")
            }
            HStack(spacing: 8) {
                Button("Whole Clip") { model.changeBox(box.id, in: clip, start: 0, end: clip.duration) }
                    .disabled(box.start == 0 && box.end == clip.duration)
                Button("Delete", role: .destructive) {
                    redaction.selected = nil
                    model.removeBox(box.id, from: clip)
                }
                .keyboardShortcut(.delete, modifiers: [])
                .help("Delete this box (⌫)")
            }
            Toggle("Follow it as it moves", isOn: Binding(get: { box.path != nil || model.following[box.id] != nil }, set: { on in
                if on {
                    model.follow(box.id, in: clip)
                } else {
                    model.stopFollowing(box.id, in: clip)
                }
            }))
            .help("Move the box with what it covers, as when a page scrolls. Screen Stitch finds it in every frame, starting from the one you drew the box on.")
            followStatus(box, clip: clip)
                .font(.caption)
                .fixedSize(horizontal: false, vertical: true)
        }
        .controlSize(.small)
    }

    @ViewBuilder private func followStatus(_ box: DrawnBox, clip: Clip) -> some View {
        if let progress = model.following[box.id] {
            HStack(spacing: 6) {
                ProgressView(value: progress)
                    .frame(width: 70)
                Text(verbatim: "Following it… \(Int(progress * 100))%")
                    .foregroundStyle(.secondary)
            }
        } else if let failure = model.followFailures[box.id] {
            Text(verbatim: "Couldn't follow it. \(failure)")
                .foregroundStyle(.orange)
        } else if box.path != nil {
            let lost = box.lostStretches(clipDuration: clip.duration)
            if let first = lost.first {
                let when = lost.count == 1 ? "from \(Self.clock(first.lowerBound)) to \(Self.clock(first.upperBound))" : "\(lost.count) times"
                Text(verbatim: "Lost it \(when), in orange under the timeline. There the box only guesses where it is, so check those frames.")
                    .foregroundStyle(.orange)
            } else {
                Text("Found it in every frame it covers.")
                    .foregroundStyle(.secondary)
            }
        }
    }

    // "1:05.4", to a tenth of a second, since a box can start partway through a second.
    static func clock(_ seconds: Double) -> String {
        let tenths = Int((max(seconds, 0) * 10).rounded())
        return String(format: "%d:%02d.%d", tenths / 600, tenths / 10 % 60, tenths % 10)
    }
}

// The frame on screen, its boxes, and the text the search covers in it. A box shows black while it covers the frame on
// screen and as an outline otherwise. Click a word to redact it, drag to draw a box, and click a box to pick it.
struct RedactionCanvas: View {
    @Environment(StitchModel.self) private var model
    let redaction: ClipRedaction
    @State private var drag: CGRect?
    // Where the pointer is over the frame, in the shown frame's points.
    @State private var pointer: CGPoint?

    var body: some View {
        let clip = redaction.clip
        GeometryReader { geometry in
            let fit = min(geometry.size.width / CGFloat(max(clip.width, 1)), geometry.size.height / CGFloat(max(clip.height, 1)))
            let size = CGSize(width: (CGFloat(clip.width) * fit).rounded(), height: (CGFloat(clip.height) * fit).rounded())
            let clickable = clickable(in: size)
            let magnified = model.magnifiesRedactions ? pointer : nil
            ZStack(alignment: .topLeading) {
                PlayerLayer(player: redaction.player)
                    .frame(width: size.width, height: size.height)
                layers(in: size, scale: 1, clickable: clickable)
            }
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            .overlay(alignment: .bottomLeading) {
                if redaction.reading != nil, !redaction.isPlaying {
                    HStack(spacing: 6) {
                        ProgressView()
                            .controlSize(.mini)
                        Text("Reading the words…")
                    }
                    .font(.caption)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(.regularMaterial, in: Capsule())
                    .padding(8)
                    .allowsHitTesting(false)
                }
            }
            // A box that follows something off the edge goes partway past it.
            .clipped()
            .overlay(alignment: .topLeading) {
                if let magnified {
                    magnifier(at: magnified, size: size, clickable: clickable)
                }
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                if case let .active(point) = phase { pointer = point } else { pointer = nil }
            }
            // The magnifier's cross marks where a click lands, and the pointer would hide what's under it.
            .pointerVisibility(magnified == nil ? .automatic : .hidden)
            .pointerStyle(clickable == nil ? nil : .link)
            // While it plays, a click under the magnifier's cross also clicks the word there once it has paused.
            .onTapGesture { point in
                guard size.width > 0, size.height > 0 else { return }
                let point = CGPoint(x: point.x / size.width, y: point.y / size.height)
                if redaction.isPlaying {
                    redaction.pause(clickingAt: magnified == nil ? nil : point)
                } else if let word = redaction.word(at: point) {
                    redaction.click(word, in: model)
                }
            }
            .simultaneousGesture(DragGesture(minimumDistance: 3).onChanged { value in
                redaction.pause()
                let start = value.startLocation, end = value.location
                drag = CGRect(x: min(start.x, end.x), y: min(start.y, end.y), width: abs(end.x - start.x), height: abs(end.y - start.y))
                    .intersection(CGRect(origin: .zero, size: size))
            }.onEnded { _ in
                if let drag, !drag.isNull, size.width > 0, size.height > 0 {
                    redaction.selected = model.drawBox(CGRect(x: drag.minX / size.width, y: drag.minY / size.height,
                                                              width: drag.width / size.width, height: drag.height / size.height),
                                                       in: clip, at: redaction.time)
                }
                drag = nil
            })
            .position(x: geometry.size.width / 2, y: geometry.size.height / 2)
        }
        .background(Color.black)
        // Words are read once the frame has stayed on screen a moment, so scrubbing doesn't read every frame it passes, or
        // straight away for a click that paused it.
        .task(id: redaction.isPlaying ? -1 : redaction.time) {
            if !redaction.isPlaying, redaction.pendingClick == nil {
                try? await Task.sleep(for: .milliseconds(300))
                guard !Task.isCancelled else { return }
            }
            await redaction.readWords()
            guard !Task.isCancelled else { return }
            redaction.clickPending(in: model)
        }
    }

    // The text covers, clicked text, boxes, what a click would redact and the box being dragged, over the frame shown at
    // `size`. The drag is in the canvas's points, so it's scaled to fit.
    private func layers(in size: CGSize, scale: CGFloat, clickable: CGRect?) -> some View {
        ZStack(alignment: .topLeading) {
            ForEach(Array(model.textCovers(in: redaction.clip, at: redaction.time).enumerated()), id: \.offset) { _, cover in
                area(cover, in: size)
                    .fill(Color.black)
                    .overlay(area(cover, in: size).stroke(.white.opacity(0.35), lineWidth: 1))
                    .allowsHitTesting(false)
            }
            ForEach(redaction.clicked.filter { abs($0.time - redaction.time) < redaction.frame / 2 }) { item in
                clickedView(item, in: size)
            }
            ForEach(model.boxes(in: redaction.clip)) { box in
                boxView(box, in: size)
            }
            if let clickable {
                area(clickable, in: size)
                    .fill(Color.accentColor.opacity(0.18))
                    .overlay(area(clickable, in: size).stroke(Color.accentColor, lineWidth: 1.5))
                    .allowsHitTesting(false)
            }
            if let drag {
                Rectangle()
                    .fill(.black.opacity(0.6))
                    .overlay(Rectangle().strokeBorder(.white, style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
                    .frame(width: drag.width * scale, height: drag.height * scale)
                    .offset(x: drag.minX * scale, y: drag.minY * scale)
                    .allowsHitTesting(false)
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
    }

    private static let lens: CGFloat = 220
    private static let zoom: CGFloat = 3

    // A round glass over the pointer showing the frame under it bigger, with everything drawn over it. It takes no
    // clicks, so a click goes to the word at its middle.
    private func magnifier(at pointer: CGPoint, size: CGSize, clickable: CGRect?) -> some View {
        let zoomed = CGSize(width: size.width * Self.zoom, height: size.height * Self.zoom)
        let origin = CGPoint(x: Self.lens / 2 - pointer.x * Self.zoom, y: Self.lens / 2 - pointer.y * Self.zoom)
        return ZStack(alignment: .topLeading) {
            MagnifiedPlayer(player: redaction.player, frame: CGRect(origin: origin, size: zoomed))
                .frame(width: Self.lens, height: Self.lens)
            layers(in: zoomed, scale: Self.zoom, clickable: clickable)
                .offset(x: origin.x, y: origin.y)
            Crosshair()
                .stroke(.white, lineWidth: 3)
                .overlay(Crosshair().stroke(.black.opacity(0.8), lineWidth: 1))
                .frame(width: 18, height: 18)
                .offset(x: Self.lens / 2 - 9, y: Self.lens / 2 - 9)
        }
        .frame(width: Self.lens, height: Self.lens, alignment: .topLeading)
        .background(Color.black)
        .clipShape(Circle())
        .overlay(Circle().strokeBorder(.white.opacity(0.9), lineWidth: 3))
        .overlay(Circle().strokeBorder(.black.opacity(0.3), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.35), radius: 10, y: 4)
        .allowsHitTesting(false)
        .offset(x: pointer.x - Self.lens / 2, y: pointer.y - Self.lens / 2)
    }

    // A fraction of the frame as a rectangle in the shown frame.
    private func area(_ rect: CGRect, in size: CGSize) -> Path {
        Path(CGRect(x: rect.minX * size.width, y: rect.minY * size.height, width: rect.width * size.width, height: rect.height * size.height))
    }

    // What a click would redact, as a fraction of the frame. Nil unless the pointer is on a word not clicked yet, and
    // not on a box.
    private func clickable(in size: CGSize) -> CGRect? {
        guard drag == nil, let pointer, size.width > 0, size.height > 0 else { return nil }
        let point = CGPoint(x: pointer.x / size.width, y: pointer.y / size.height)
        guard let word = redaction.word(at: point), !redaction.isClicked(word),
              !model.boxes(in: redaction.clip).contains(where: { $0.rect(at: redaction.time).contains(point) }) else { return nil }
        return redaction.fraction(redaction.phrase(with: word).words.map(\.cover).reduce(CGRect.null) { $0.union($1) })
    }

    // Clicked text on the frame it was clicked on: black while it's being looked for, and outlined in orange if the
    // search didn't find it there. Once found, the search's own box covers it.
    @ViewBuilder private func clickedView(_ item: ClickedText, in size: CGSize) -> some View {
        let cover = redaction.fraction(item.cover)
        let found = model.search(for: item, in: redaction)
        if found == nil, model.redactsText || !item.isListed {
            area(cover, in: size)
                .fill(Color.black)
                .overlay(area(cover, in: size).stroke(Color.accentColor, lineWidth: 1.5))
                .allowsHitTesting(false)
        } else if found?.whereClicked == false, item.box == nil {
            area(cover, in: size)
                .stroke(Color.orange, style: StrokeStyle(lineWidth: 2, dash: [4, 3]))
                .allowsHitTesting(false)
        }
    }

    private func boxView(_ box: DrawnBox, in size: CGSize) -> some View {
        let picked = redaction.selected == box.id
        let showing = box.covers(redaction.time)
        let place = box.rect(at: redaction.time)
        let rect = CGRect(x: place.minX * size.width, y: place.minY * size.height, width: place.width * size.width,
                          height: place.height * size.height)
        return Rectangle()
            .fill(showing ? Color.black : Color.white.opacity(0.08))
            .overlay {
                Rectangle()
                    .strokeBorder(picked ? Color.accentColor : .white.opacity(showing ? 0.35 : 0.8),
                                  style: StrokeStyle(lineWidth: picked ? 2 : 1, dash: showing ? [] : [4, 3]))
            }
            .frame(width: max(rect.width, 2), height: max(rect.height, 2))
            .contentShape(Rectangle())
            .onTapGesture { redaction.selected = box.id }
            .help(showing ? "Covered here. Click to pick it." : "Not covered at this point in the clip. Click to pick it.")
            .offset(x: rect.minX, y: rect.minY)
    }
}

// The playhead over the clip, and under it each box's stretch. Click or drag to move through the clip, and drag the
// picked box's ends to change when it covers.
struct RedactionTimeline: View {
    @Environment(StitchModel.self) private var model
    let redaction: ClipRedaction
    let boxes: [DrawnBox]

    private static let lane: CGFloat = 8

    var body: some View {
        let duration = max(redaction.clip.duration, 0.001)
        GeometryReader { geometry in
            let width = geometry.size.width
            let x = { (time: Double) in CGFloat(min(max(time / duration, 0), 1)) * width }
            ZStack(alignment: .topLeading) {
                Capsule()
                    .fill(.quaternary)
                    .frame(width: width, height: 4)
                    .offset(y: 7)
                Capsule()
                    .fill(Color.accentColor)
                    .frame(width: x(redaction.time), height: 4)
                    .offset(y: 7)
                ForEach(Array(boxes.enumerated()), id: \.element.id) { index, box in
                    let picked = redaction.selected == box.id
                    Capsule()
                        .fill(picked ? Color.accentColor : Color.secondary.opacity(0.55))
                        .frame(width: max(x(box.end) - x(box.start), 3), height: 5)
                        .offset(x: x(box.start), y: 18 + CGFloat(index) * Self.lane)
                    // Where following lost what the box covers.
                    ForEach(box.lostStretches(clipDuration: duration), id: \.lowerBound) { lost in
                        Rectangle()
                            .fill(.orange)
                            .frame(width: max(x(lost.upperBound) - x(lost.lowerBound), 2), height: 5)
                            .offset(x: x(lost.lowerBound), y: 18 + CGFloat(index) * Self.lane)
                    }
                }
                Circle()
                    .fill(.white)
                    .shadow(color: .black.opacity(0.35), radius: 1.5)
                    .frame(width: 12, height: 12)
                    .offset(x: x(redaction.time) - 6, y: 3)
                    .allowsHitTesting(false)
                if let index = boxes.firstIndex(where: { $0.id == redaction.selected }) {
                    let box = boxes[index]
                    handle(at: x(box.start), lane: index) { model.changeBox(box.id, in: redaction.clip, start: $0) } time: { $0 / width * duration }
                    handle(at: x(box.end), lane: index) { model.changeBox(box.id, in: redaction.clip, end: $0) } time: { $0 / width * duration }
                }
            }
            .frame(width: width, height: geometry.size.height, alignment: .topLeading)
            .coordinateSpace(name: "timeline")
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                redaction.pause()
                redaction.seek(to: value.location.x / width * duration)
            })
        }
        .frame(height: 22 + CGFloat(max(boxes.count, 1)) * Self.lane)
    }

    // Dragging an end moves the playhead with it, so the frame on screen is where the box starts or stops covering.
    private func handle(at position: CGFloat, lane: Int, change: @escaping (Double) -> Void, time: @escaping (CGFloat) -> Double) -> some View {
        RoundedRectangle(cornerRadius: 2)
            .fill(Color.accentColor)
            .overlay(RoundedRectangle(cornerRadius: 2).strokeBorder(.white, lineWidth: 1))
            .frame(width: 8, height: 13)
            .contentShape(Rectangle().inset(by: -4))
            .offset(x: position - 4, y: 14 + CGFloat(lane) * Self.lane)
            .highPriorityGesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("timeline")).onChanged { value in
                let seconds = time(value.location.x)
                redaction.pause()
                change(seconds)
                redaction.seek(to: seconds)
            })
    }
}

// Where a click lands, as a cross with a gap in the middle for what's under it.
struct Crosshair: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let gap = rect.width / 4
        path.move(to: CGPoint(x: rect.midX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.midX, y: rect.midY - gap))
        path.move(to: CGPoint(x: rect.midX, y: rect.midY + gap))
        path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
        path.move(to: CGPoint(x: rect.minX, y: rect.midY))
        path.addLine(to: CGPoint(x: rect.midX - gap, y: rect.midY))
        path.move(to: CGPoint(x: rect.midX + gap, y: rect.midY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        return path
    }
}

// The player's picture again, at `frame` within a view that shows only its own bounds, for the magnifier. A player
// can show in several layers at once.
struct MagnifiedPlayer: NSViewRepresentable {
    let player: AVPlayer
    let frame: CGRect

    final class View: NSView {
        let playerLayer = AVPlayerLayer()
        var shown = CGRect.zero {
            didSet { needsLayout = true }
        }

        override var isFlipped: Bool { true }

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            layer?.masksToBounds = true
            playerLayer.videoGravity = .resize
            layer?.addSublayer(playerLayer)
        }

        required init?(coder: NSCoder) { nil }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            // A flipped view's layer counts from the top, as `shown` does.
            playerLayer.frame = shown
            CATransaction.commit()
        }
    }

    func makeNSView(context: Context) -> View {
        let view = View()
        view.playerLayer.player = player
        return view
    }

    func updateNSView(_ view: View, context: Context) {
        view.playerLayer.player = player
        view.shown = frame
    }
}

// The player's picture alone, without the system controls, so drags on it draw boxes.
struct PlayerLayer: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        let layer = AVPlayerLayer(player: player)
        layer.videoGravity = .resize
        view.layer = layer
        view.wantsLayer = true
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        (view.layer as? AVPlayerLayer)?.player = player
    }
}
