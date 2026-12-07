@preconcurrency import AVFoundation
import Foundation

// Words clicked together in the Draw Redactions player, which go on the Redact Text list as one entry.
struct ClickedText: Identifiable {
    let id = UUID()
    // Left to right, in pixels of the frame they were read in.
    var words: [Screenshot.Word]
    // When that frame shows.
    var time: Double
    // Whether it's on the list yet. It goes on a moment after the last click, so a phrase clicked a word at a time is
    // looked for once.
    var isListed = false
    // Whether clicking put it on the list, rather than finding it there, so it comes off again when it joins a phrase.
    var isNew = false
    // The box drawn over it as it was clicked, which comes off once the search covers it there.
    var box: UUID?

    var text: String { words.map(\.text).joined(separator: " ") }
    var cover: CGRect { words.map(\.cover).reduce(CGRect.null) { $0.union($1) } }
}

// A clip in a player, paused to click words or draw boxes over anything to redact. Times are seconds into the clip.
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
    // The words in the paused frame, in its pixels, and the time of the frame they were read in.
    private(set) var words: [Screenshot.Word] = []
    private(set) var wordsTime: Double?
    private(set) var frameSize = CGSize.zero
    // The time of the frame whose words are being read.
    private(set) var reading: Double?
    private(set) var clicked: [ClickedText] = []
    // Where a click paused the video, as a fraction of the frame, so the word there is clicked once its frame is read.
    private(set) var pendingClick: CGPoint?
    @ObservationIgnored private var listing: Task<Void, Never>?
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
        pendingClick = nil
        if isPlaying {
            player.pause()
        } else {
            if time >= clip.duration - frame {
                seek(to: 0)
            }
            player.play()
        }
    }

    func pause(clickingAt point: CGPoint? = nil) {
        pendingClick = point
        player.pause()
    }

    // To the exact frame, so a box's start or end set here is the frame on screen.
    func seek(to seconds: Double) {
        let seconds = min(max(seconds, 0), clip.duration)
        pendingClick = nil
        time = seconds
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func step(_ frames: Int) {
        pause()
        seek(to: time + Double(frames) * frame)
    }

    // Clicks the word where the video was clicked to pause it, once the frame it paused on has been read.
    func clickPending(in model: StitchModel) {
        guard let point = pendingClick, !isPlaying, wordsTime == time else { return }
        pendingClick = nil
        if let word = word(at: point) {
            click(word, in: model)
        }
    }

    func close() {
        listing?.cancel()
        player.pause()
        if let timeObserver {
            player.removeTimeObserver(timeObserver)
        }
        timeObserver = nil
        statusObservation = nil
    }

    // Reads the words in the frame on screen, unless they're read already. A newer frame's reading takes over.
    func readWords() async {
        let time = time
        guard !isPlaying, wordsTime != time else {
            reading = nil
            return
        }
        reading = time
        let read = try? await Self.words(in: clip.url, at: time)
        guard !Task.isCancelled, self.time == time else { return }
        reading = nil
        words = read?.words ?? []
        frameSize = read?.size ?? .zero
        wordsTime = time
    }

    nonisolated static func words(in url: URL, at time: Double) async throws -> (words: [Screenshot.Word], size: CGSize) {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let image = try await generator.image(at: CMTime(seconds: time, preferredTimescale: 600)).image
        try Task.checkCancellation()
        return (try await Screenshot.reading { try Screenshot.words(in: image) }, CGSize(width: image.width, height: image.height))
    }

    // The word under a point given as a fraction of the frame, while the frame on screen is the one its words were
    // read in.
    func word(at point: CGPoint) -> Screenshot.Word? {
        guard !isPlaying, wordsTime == time else { return nil }
        let pixel = CGPoint(x: point.x * frameSize.width, y: point.y * frameSize.height)
        return words.first { $0.cover.contains(pixel) }
    }

    // A rectangle in the frame's pixels as a fraction of the frame.
    func fraction(_ rect: CGRect) -> CGRect {
        guard frameSize.width > 0, frameSize.height > 0 else { return .null }
        return CGRect(x: rect.minX / frameSize.width, y: rect.minY / frameSize.height, width: rect.width / frameSize.width,
                      height: rect.height / frameSize.height)
    }

    func isClicked(_ word: Screenshot.Word) -> Bool {
        clicked.contains { $0.time == wordsTime && $0.words.contains(word) }
    }

    // What clicking the word makes: it and any phrase clicked on this frame that ends or starts right beside it.
    func phrase(with word: Screenshot.Word) -> (words: [Screenshot.Word], joins: [ClickedText]) {
        let here = clicked.filter { $0.time == wordsTime }
        let left = here.first { $0.words.last.map { Screenshot.follows(word, $0, among: words) } ?? false }
        let right = here.first { $0.id != left?.id && ($0.words.first.map { Screenshot.follows($0, word, among: words) } ?? false) }
        return ((left?.words ?? []) + [word] + (right?.words ?? []), [left, right].compactMap { $0 })
    }

    // Covers it straight away with a box that follows it, unless the search covers it there already.
    func click(_ word: Screenshot.Word, in model: StitchModel) {
        guard let time = wordsTime, !isClicked(word) else { return }
        let (phrase, joins) = phrase(with: word)
        for join in joins {
            if join.isListed && join.isNew {
                model.removeHiddenText(join.text)
            }
            if let box = join.box {
                model.removeBox(box, from: clip)
            }
        }
        clicked.removeAll { item in joins.contains { $0.id == item.id } }
        var item = ClickedText(words: phrase, time: time)
        if !model.searchCovers(item.text, at: time, in: fraction(item.cover), clip: clip, among: model.activeHiddenText) {
            item.box = box(over: item, in: model)
        }
        clicked.append(item)
        listing?.cancel()
        listing = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.2))
            guard !Task.isCancelled else { return }
            self?.list(in: model)
        }
    }

    // Puts what's been clicked on the Redact Text list. A single letter waits for the next word, being too short to
    // look for.
    func list(in model: StitchModel) {
        listing?.cancel()
        listing = nil
        for index in clicked.indices where !clicked[index].isListed && clicked[index].text.count >= 2 {
            let text = clicked[index].text
            clicked[index].isNew = !model.hiddenText.contains { $0.text.caseInsensitiveCompare(text) == .orderedSame }
            model.addHiddenText(text)
            clicked[index].isListed = true
        }
    }

    // Takes it off the Redact Text list, however it got there, and its box off the clip.
    func remove(_ item: ClickedText, in model: StitchModel) {
        if item.isListed {
            model.removeHiddenText(item.text)
        }
        if let box = item.box {
            model.removeBox(box, from: clip)
        }
        clicked.removeAll { $0.id == item.id }
    }

    // Its box, unless that has come off.
    func box(of item: ClickedText, in model: StitchModel) -> DrawnBox? {
        item.box.flatMap { id in model.boxes(in: clip).first { $0.id == id } }
    }

    // Covers it with a box again, after its own was deleted.
    func drawBox(over item: ClickedText, in model: StitchModel) {
        guard let index = clicked.firstIndex(where: { $0.id == item.id }), let id = box(over: item, in: model) else { return }
        clicked[index].box = id
        selected = id
    }

    private func box(over item: ClickedText, in model: StitchModel) -> UUID? {
        guard let id = model.drawBox(fraction(item.cover), in: clip, at: item.time, over: item.text) else { return nil }
        model.follow(id, in: clip)
        return id
    }
}

extension StitchModel {
    // Where the search covers the checked text in the clip at `time`, roughly as the saved video will, as fractions of
    // the frame. The saved video also takes off a held box once its text has gone.
    func textCovers(in clip: Clip, at time: Double) -> [CGRect] {
        guard let search = textSearches[clip.url], clip.width > 0, clip.height > 0 else { return [] }
        let width = Double(clip.width), height = Double(clip.height)
        return activeHiddenText.flatMap { text in
            (search.found[text] ?? []).compactMap { track -> CGRect? in
                guard let box = track.span(at: time) ?? track.box(at: time) else { return nil }
                let rect = TextCover.rect(for: box, characters: text.count, width: width, height: height)
                return CGRect(x: rect.minX / width, y: rect.minY / height, width: rect.width / width, height: rect.height / height)
            }
        }
    }

    // What the search made of clicked text in its clip: nil while it's still to be looked for, and otherwise how many
    // places it was found in, and whether one of them is where it was clicked. The list may spell it in another case.
    func search(for item: ClickedText, in redaction: ClipRedaction) -> (places: Int, whereClicked: Bool)? {
        let text = hiddenText.first { $0.text.caseInsensitiveCompare(item.text) == .orderedSame }?.text ?? item.text
        guard item.isListed, let tracks = textSearches[redaction.clip.url]?.found[text] else { return nil }
        let clicked = redaction.fraction(item.cover)
        return (Self.places(of: tracks, duration: redaction.clip.duration).count, tracks.contains { $0.overlaps(clicked, at: item.time) })
    }
}

extension TextTrack {
    // Whether its box is over `rect` at `time`, both as fractions of the frame.
    func overlaps(_ rect: CGRect, at time: Double) -> Bool {
        (span(at: time) ?? box(at: time))?.intersects(rect) ?? false
    }
}
