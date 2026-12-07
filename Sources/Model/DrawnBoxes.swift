import Foundation

// A box drawn by hand over part of a clip, for what the text search doesn't find. Its rect is a fraction of the clip's
// frame from the top left, and it covers from `start` to `end` seconds into the clip.
struct DrawnBox: Identifiable, Hashable, Codable, Sendable {
    // Where a box that follows what it covers moves to, from `time` until the next place. `x` and `y` are its top left.
    struct Place: Hashable, Codable, Sendable {
        var time: Double
        var x: Double
        var y: Double
        // It lost what it covers there, so this is where it last saw it, or a guess at where that went.
        var lost = false
    }

    var id = UUID()
    var rect: CGRect
    var start: Double
    var end: Double
    // The time of the frame it was drawn on, where following starts.
    var drawnAt: Double?
    // Nil while it stays where it was drawn.
    var path: [Place]?
    // The text clicked to draw it, so it comes off once the search covers that text where it was clicked.
    var text: String?

    func covers(_ time: Double) -> Bool {
        time >= start && time <= end
    }

    // Where it is in the frame on screen at `time`.
    func rect(at time: Double) -> CGRect {
        guard let path, !path.isEmpty else { return rect }
        // The last place at or before the time. Frames are times read from the same file, so a little leeway is enough.
        var low = 0, high = path.count
        while low < high {
            let middle = (low + high) / 2
            if path[middle].time <= time + 0.0005 { low = middle + 1 } else { high = middle }
        }
        let place = path[max(low - 1, 0)]
        return CGRect(x: place.x, y: place.y, width: rect.width, height: rect.height)
    }

    // While it covers, the stretches where following lost what it covers.
    func lostStretches(clipDuration: Double) -> [ClosedRange<Double>] {
        guard let path else { return [] }
        var stretches: [ClosedRange<Double>] = []
        for (index, place) in path.enumerated() where place.lost {
            let from = max(place.time, start), to = min(index + 1 < path.count ? path[index + 1].time : clipDuration, end)
            guard to > from else { continue }
            if let last = stretches.last, last.upperBound >= from {
                stretches[stretches.count - 1] = last.lowerBound...to
            } else {
                stretches.append(from...to)
            }
        }
        return stretches
    }
}

extension StitchModel {
    func boxes(in clip: Clip) -> [DrawnBox] {
        drawnBoxes[clip.url] ?? []
    }

    // A new box covers the whole clip, since covering for too long is safer than too short. `time` is the frame it's
    // drawn on.
    @discardableResult
    func drawBox(_ rect: CGRect, in clip: Clip, at time: Double = 0, over text: String? = nil) -> UUID? {
        let rect = rect.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        guard !rect.isNull, rect.width > 0.002, rect.height > 0.002 else { return nil }
        let box = DrawnBox(rect: rect, start: 0, end: clip.duration, drawnAt: time, text: text)
        drawnBoxes[clip.url, default: []].append(box)
        return box.id
    }

    // Kept within the clip, and never ending before it starts.
    func changeBox(_ id: UUID, in clip: Clip, start: Double? = nil, end: Double? = nil) {
        guard var boxes = drawnBoxes[clip.url], let index = boxes.firstIndex(where: { $0.id == id }) else { return }
        var box = boxes[index]
        if let start {
            box.start = min(max(start, 0), box.end)
        }
        if let end {
            box.end = min(max(end, box.start), clip.duration)
        }
        boxes[index] = box
        drawnBoxes[clip.url] = boxes
    }

    func removeBox(_ id: UUID, from clip: Clip) {
        stopFollowing(id, in: clip)
        drawnBoxes[clip.url]?.removeAll { $0.id == id }
        if drawnBoxes[clip.url]?.isEmpty == true {
            drawnBoxes[clip.url] = nil
        }
    }

    // Whether the search covers clicked text where it was clicked, over `rect` on the frame at `time`. The list may
    // spell the text in another case.
    func searchCovers(_ text: String, at time: Double, in rect: CGRect, clip: Clip, among texts: [String]) -> Bool {
        guard let listed = texts.first(where: { $0.caseInsensitiveCompare(text) == .orderedSame }),
              let tracks = textSearches[clip.url]?.found[listed] else { return false }
        return tracks.contains { $0.overlaps(rect, at: time) }
    }

    func searchCovers(_ box: DrawnBox, in clip: Clip, among texts: [String]) -> Bool {
        guard let text = box.text else { return false }
        return searchCovers(text, at: box.drawnAt ?? box.start, in: box.rect, clip: clip, among: texts)
    }

    // Takes off each box over clicked text once the search covers that text where it was clicked, so the two covers
    // don't both show. The search's cover follows the text from there.
    func removeCoveredBoxes() {
        let texts = activeHiddenText
        guard !texts.isEmpty else { return }
        for clip in clips {
            for box in boxes(in: clip) where searchCovers(box, in: clip, among: texts) {
                removeBox(box.id, from: clip)
            }
        }
    }

    // Finds what the box covers in every frame of the clip, starting from the one it was drawn on, so the box moves
    // with it. The box stays put until that's done.
    @discardableResult
    func follow(_ id: UUID, in clip: Clip) -> Task<Void, Never>? {
        guard following[id] == nil, let box = boxes(in: clip).first(where: { $0.id == id }) else { return nil }
        let stop = CancelFlag()
        followStops[id] = stop
        following[id] = 0
        followFailures[id] = nil
        let url = clip.url, rect = box.rect, anchor = box.drawnAt ?? box.start
        return Task {
            var outcome: Result<[DrawnBox.Place], Error>
            do {
                outcome = .success(try await BoxFollower.follow(rect, at: anchor, in: url, progress: { fraction in
                    Task { @MainActor in
                        if self.followStops[id] === stop {
                            self.following[id] = fraction
                        }
                    }
                }, stop: stop))
            } catch {
                outcome = .failure(error)
            }
            guard followStops[id] === stop else { return }
            followStops[id] = nil
            following[id] = nil
            switch outcome {
            case .success(let path):
                guard var boxes = drawnBoxes[url], let index = boxes.firstIndex(where: { $0.id == id }) else { return }
                boxes[index].path = path
                drawnBoxes[url] = boxes
            case .failure(let error):
                if !(error is CancellationError) {
                    followFailures[id] = error.localizedDescription
                }
            }
        }
    }

    // Back to staying where it was drawn.
    func stopFollowing(_ id: UUID, in clip: Clip) {
        followStops.removeValue(forKey: id)?.set()
        following[id] = nil
        followFailures[id] = nil
        guard var boxes = drawnBoxes[clip.url], let index = boxes.firstIndex(where: { $0.id == id }), boxes[index].path != nil else { return }
        boxes[index].path = nil
        drawnBoxes[clip.url] = boxes
    }

    // Stops every box still being followed, leaving it where it was drawn.
    func stopFollowing() {
        followStops.values.forEach { $0.set() }
        followStops = [:]
        following = [:]
        followFailures = [:]
    }

    func drawRedactions(in clip: Clip) {
        redactingClip = ClipRedaction(clip: clip)
    }

    func closeRedactions() {
        stopFollowing()
        redactingClip?.list(in: self)
        redactingClip?.close()
        redactingClip = nil
    }
}
