import Foundation

// A box drawn by hand over part of a clip, for what the text search doesn't find. Its rect is a fraction of the clip's
// frame from the top left, and it covers from `start` to `end` seconds into the clip.
struct DrawnBox: Identifiable, Hashable, Codable, Sendable {
    var id = UUID()
    var rect: CGRect
    var start: Double
    var end: Double

    func covers(_ time: Double) -> Bool {
        time >= start && time <= end
    }
}

extension StitchModel {
    func boxes(in clip: Clip) -> [DrawnBox] {
        drawnBoxes[clip.url] ?? []
    }

    // A new box covers the whole clip, since covering for too long is safer than too short.
    @discardableResult
    func drawBox(_ rect: CGRect, in clip: Clip) -> UUID? {
        let rect = rect.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        guard !rect.isNull, rect.width > 0.002, rect.height > 0.002 else { return nil }
        let box = DrawnBox(rect: rect, start: 0, end: clip.duration)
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
        drawnBoxes[clip.url]?.removeAll { $0.id == id }
        if drawnBoxes[clip.url]?.isEmpty == true {
            drawnBoxes[clip.url] = nil
        }
    }

    func drawRedactions(in clip: Clip) {
        redactingClip = ClipRedaction(clip: clip)
    }

    func closeRedactions() {
        redactingClip?.close()
        redactingClip = nil
    }
}
