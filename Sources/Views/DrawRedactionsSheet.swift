@preconcurrency import AVFoundation
import SwiftUI

// A clip in a player, paused to draw boxes over anything the text search doesn't find. Times are seconds into the clip.
@MainActor
@Observable
final class ClipRedaction: Identifiable {
    let id = UUID()
    let clip: Clip
    let player: AVPlayer
    private(set) var time = 0.0
    private(set) var isPlaying = false
    var selected: UUID?
    // A frame's length, for stepping one at a time, once the clip's frame rate is known.
    private(set) var frame = 1.0 / 30
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var statusObservation: NSKeyValueObservation?

    init(clip: Clip) {
        self.clip = clip
        player = AVPlayer(url: clip.url)
        player.actionAtItemEnd = .pause
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) { [weak self] time in
            MainActor.assumeIsolated {
                if time.seconds.isFinite { self?.time = time.seconds }
            }
        }
        statusObservation = player.observe(\.timeControlStatus) { [weak self] player, _ in
            let playing = player.timeControlStatus != .paused
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.isPlaying = playing } }
        }
        Task { [weak self] in
            guard let track = try? await AVURLAsset(url: clip.url).loadTracks(withMediaType: .video).first,
                  let rate = try? await track.load(.nominalFrameRate), rate > 0 else { return }
            self?.frame = 1 / Double(rate)
        }
    }

    func togglePlaying() {
        if isPlaying {
            player.pause()
        } else {
            if time >= clip.duration - frame {
                seek(to: 0)
            }
            player.play()
        }
    }

    func pause() {
        player.pause()
    }

    // To the exact frame, so a box's start or end set here is the frame on screen.
    func seek(to seconds: Double) {
        let seconds = min(max(seconds, 0), clip.duration)
        time = seconds
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func step(_ frames: Int) {
        pause()
        seek(to: time + Double(frames) * frame)
    }

    func close() {
        player.pause()
        if let timeObserver {
            player.removeTimeObserver(timeObserver)
        }
        timeObserver = nil
        statusObservation = nil
    }
}

// Draw Redactions: drag over the paused video to cover anything, read or not. A new box covers the whole clip until its
// start or end is moved.
struct DrawRedactionsSheet: View {
    @Environment(StitchModel.self) private var model
    let redaction: ClipRedaction

    var body: some View {
        let clip = redaction.clip
        let boxes = model.boxes(in: clip)
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                RedactionCanvas(redaction: redaction)
                    .frame(minWidth: 560, minHeight: 340)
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
                Text("Pause, then drag over anything to cover it, such as a number the text search misses. A new box covers the whole clip. Move its start and end to where the number shows, and if it moves, have the box follow it.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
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

// The paused frame and its boxes. A box shows black while it covers the frame on screen and as an outline otherwise.
// Dragging draws a new one, and clicking one picks it.
struct RedactionCanvas: View {
    @Environment(StitchModel.self) private var model
    let redaction: ClipRedaction
    @State private var drag: CGRect?

    var body: some View {
        let clip = redaction.clip
        GeometryReader { geometry in
            let fit = min(geometry.size.width / CGFloat(max(clip.width, 1)), geometry.size.height / CGFloat(max(clip.height, 1)))
            let size = CGSize(width: (CGFloat(clip.width) * fit).rounded(), height: (CGFloat(clip.height) * fit).rounded())
            ZStack(alignment: .topLeading) {
                PlayerLayer(player: redaction.player)
                    .frame(width: size.width, height: size.height)
                ForEach(model.boxes(in: clip)) { box in
                    boxView(box, in: size)
                }
                if let drag {
                    Rectangle()
                        .fill(.black.opacity(0.6))
                        .overlay(Rectangle().strokeBorder(.white, style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
                        .frame(width: drag.width, height: drag.height)
                        .offset(x: drag.minX, y: drag.minY)
                        .allowsHitTesting(false)
                }
            }
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            // A box that follows something off the edge goes partway past it.
            .clipped()
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 3).onChanged { value in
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
