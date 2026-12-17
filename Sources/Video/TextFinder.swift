@preconcurrency import AVFoundation
import CoreText
import Vision

// Where a piece of hidden text was seen as it moved through a clip. Boxes are fractions of the frame, measured from its
// top left.
struct TextTrack: Hashable, Sendable, Codable {
    struct Sighting: Hashable, Sendable, Codable {
        var time: Double
        var box: CGRect
    }

    var text: String
    var sightings: [Sighting]
    // Shorter than `lead` when the text jumped here from another place, or on from here, as when a new message pushes a
    // chat up, so the box doesn't sit over whatever is in the way.
    var leadIn: Double?
    var leadOut: Double?

    // The box is held this long before the first sighting and after the last, moving the way the text was, so text
    // sliding in past the edge of a window or fading in is covered before it can be read.
    static let lead = 0.5
    // Faster than this, a measured movement is noise, as when a window resizes, and the box holds still instead.
    static let maxSpeed = 1.0

    // The shortest lead into a place the text jumped to, enough to cover it fading in.
    static let jumpLead = 0.15
    // Text can sit unread for a few seconds before its first reading, when Vision misreads it, so a box reaches back
    // this far wherever the picture matches that reading.
    static let backfill = 10.0

    var start: Double { sightings[0].time - (leadIn ?? Self.lead) }
    var end: Double { sightings[sightings.count - 1].time + (leadOut ?? Self.lead) }

    func box(at time: Double) -> CGRect? {
        guard time >= start, time <= end else { return nil }
        let first = sightings[0], last = sightings[sightings.count - 1]
        if time <= first.time {
            return first.box.offsetBy(velocity: velocity(from: 0, forward: true), seconds: time - first.time)
        }
        if time >= last.time {
            return last.box.offsetBy(velocity: velocity(from: sightings.count - 1, forward: false), seconds: time - last.time)
        }
        let after = sightings.partitionIndex { $0.time > time }
        let a = sightings[after - 1], b = sightings[after]
        let f = (time - a.time) / (b.time - a.time)
        return CGRect(x: a.box.minX + (b.box.minX - a.box.minX) * f, y: a.box.minY + (b.box.minY - a.box.minY) * f,
                      width: a.box.width + (b.box.width - a.box.width) * f, height: a.box.height + (b.box.height - a.box.height) * f)
    }

    // The first reading's box, before the box starts and within `backfill`. Nil for text that jumped from elsewhere.
    func earlyBox(at time: Double) -> CGRect? {
        guard leadIn == nil, time < start, time >= sightings[0].time - Self.backfill else { return nil }
        return sightings[0].box
    }

    // A box around the readings either side of `time` when the text moved more than half its size between them, since
    // it may have jumped at any frame in between, as a page does when you scroll it a notch. Nil when it moved less.
    func span(at time: Double) -> CGRect? {
        guard time > sightings[0].time, time < sightings[sightings.count - 1].time else { return nil }
        let after = sightings.partitionIndex { $0.time > time }
        let a = sightings[after - 1].box, b = sightings[after].box
        guard abs(b.midX - a.midX) > min(a.width, b.width) / 2 || abs(b.midY - a.midY) > min(a.height, b.height) / 2 else { return nil }
        return a.union(b)
    }

    // Quick and careful readings box the same text at slightly different spots and sizes, so boxes would flicker. Each
    // still stretch gets one box covering its readings, at the typical reading's height so it stays on its line.
    func steadied() -> TextTrack {
        var runs: [(first: Int, last: Int, box: CGRect)] = []
        for (index, sighting) in sightings.enumerated() {
            let anchor = runs.last.map { sightings[$0.first].box }
            if let anchor, abs(sighting.box.midX - anchor.midX) <= min(sighting.box.width, anchor.width) / 2,
               abs(sighting.box.midY - anchor.midY) <= min(sighting.box.height, anchor.height) / 2 {
                runs[runs.count - 1].last = index
            } else {
                runs.append((index, index, sighting.box))
            }
        }
        func middle(_ values: [CGFloat]) -> CGFloat {
            values.sorted()[values.count / 2]
        }
        for index in runs.indices {
            let boxes = sightings[runs[index].first...runs[index].last].map(\.box)
            // Careful readings' taller boxes take in the line spacing, so height comes from the typical reading instead.
            let height = middle(boxes.map(\.height))
            let minY = (boxes.map(\.midY).min() ?? 0) - height / 2, maxY = (boxes.map(\.midY).max() ?? 0) + height / 2
            // The odd reading takes in a letter of the next word, so a long stretch leaves out its widest 1% on each side.
            let stray = boxes.count / 100
            let minX = boxes.map(\.minX).sorted()[stray], maxX = boxes.map(\.maxX).sorted(by: >)[stray]
            runs[index].box = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
        }
        var steady = self
        for run in runs {
            let from = sightings[run.first].time - Self.lead, to = sightings[run.last].time + Self.lead
            // Text that sits still for a while keeps its own box. Moving text takes the size of the stretches around it.
            let near = sightings[run.last].time - sightings[run.first].time > 2 * Self.lead ? [run]
                : runs.filter { sightings[$0.last].time >= from && sightings[$0.first].time <= to }
            let width = near.map(\.box.width).max() ?? run.box.width
            let height = near.map(\.box.height).max() ?? run.box.height
            let box = CGRect(x: run.box.midX - width / 2, y: run.box.midY - height / 2, width: width, height: height)
            for index in run.first...run.last {
                steady.sightings[index].box = box
            }
        }
        return steady
    }

    // Whether `time` falls between two readings close enough together to be the same showing of the text, so a frame
    // that a fade or highlight made unreadable between them still gets its box.
    func isBetweenCloseReadings(at time: Double) -> Bool {
        guard time > sightings[0].time, time < sightings[sightings.count - 1].time else { return false }
        let after = sightings.partitionIndex { $0.time > time }
        return sightings[after].time - sightings[after - 1].time <= TextTracker.maxGap
    }

    // Whether the text was read in the frame at this time, rather than its box being held or carried along.
    func isSighted(at time: Double) -> Bool {
        let index = sightings.partitionIndex { $0.time >= time - 0.0005 }
        return index < sightings.count && sightings[index].time <= time + 0.0005
    }

    // Measured over at least a fifth of a second, since boxes found a frame apart jitter by a pixel or two. Without
    // that much to go on, or when it's implausibly fast or the text jumped on the way, the box holds still.
    func velocity(from index: Int, forward: Bool) -> CGVector {
        let anchor = sightings[index]
        let others = forward ? Array(sightings[(index + 1)...]) : sightings[..<index].reversed()
        var previous = anchor
        var reached: Sighting?
        for other in others {
            let seconds = abs(other.time - previous.time)
            if seconds > 0, max(abs(other.box.minX - previous.box.minX), abs(other.box.minY - previous.box.minY)) / seconds > Self.maxSpeed {
                return .zero
            }
            if abs(other.time - anchor.time) >= 0.2 {
                reached = other
                break
            }
            previous = other
        }
        guard let other = reached else { return .zero }
        let seconds = other.time - anchor.time
        let velocity = CGVector(dx: (other.box.minX - anchor.box.minX) / seconds, dy: (other.box.minY - anchor.box.minY) / seconds)
        return abs(velocity.dx) > Self.maxSpeed || abs(velocity.dy) > Self.maxSpeed ? .zero : velocity
    }
}

extension CGRect {
    fileprivate func offsetBy(velocity: CGVector, seconds: Double) -> CGRect {
        offsetBy(dx: velocity.dx * seconds, dy: velocity.dy * seconds)
    }
}

extension Array {
    // The first index whose element matches, in a list where every match comes after every non-match.
    fileprivate func partitionIndex(where matches: (Element) -> Bool) -> Int {
        var low = 0, high = count
        while low < high {
            let middle = (low + high) / 2
            if matches(self[middle]) { high = middle } else { low = middle + 1 }
        }
        return low
    }
}

// Links what text recognition found in each frame into tracks, one per place the text appears.
enum TextTracker {
    struct Found: Hashable, Sendable, Codable {
        var text: String
        var box: CGRect
    }

    struct Frame: Sendable, Codable {
        var time: Double
        var found: [Found]
        var careful = false
    }

    // A track that loses its text for longer than this ends. Shorter gaps are covered by holding the box.
    static let maxGap = 1.0
    // Gaps shorter than this between one track and the next are read again carefully, since something passing over the
    // text can hide it for a few seconds. A track that picks up again in the same place is joined across the gap.
    static let recheckGap = 5.0

    // Readings go to tracks closest pair first, so when one of several rows showing the same text goes unread for a
    // frame, its track holds its box instead of taking a neighbouring row's reading.
    static func tracks(for text: String, in frames: [Frame]) -> [TextTrack] {
        var done: [TextTrack] = []
        var active: [TextTrack] = []
        for frame in frames {
            let found = frame.found.filter { $0.text == text }
            var pairs: [(track: Int, reading: Int, distance: Double)] = []
            for (trackIndex, track) in active.enumerated() {
                let expected = predictedBox(of: track, at: frame.time)
                for (readingIndex, reading) in found.enumerated() where isNear(reading.box, expected) {
                    pairs.append((trackIndex, readingIndex, distance(reading.box, expected)))
                }
            }
            var matchedTracks: Set<Int> = [], matchedReadings: Set<Int> = []
            for pair in pairs.sorted(by: { $0.distance < $1.distance })
            where !matchedTracks.contains(pair.track) && !matchedReadings.contains(pair.reading) {
                active[pair.track].sightings.append(.init(time: frame.time, box: found[pair.reading].box))
                matchedTracks.insert(pair.track)
                matchedReadings.insert(pair.reading)
            }
            for (track, reading) in jumps(of: active, to: found, in: frame, matchedTracks: matchedTracks, matchedReadings: matchedReadings) {
                active[track].sightings.append(.init(time: frame.time, box: found[reading].box))
                matchedTracks.insert(track)
                matchedReadings.insert(reading)
            }
            var still: [TextTrack] = []
            for (index, track) in active.enumerated() {
                if matchedTracks.contains(index) || frame.time - track.sightings[track.sightings.count - 1].time <= maxGap {
                    still.append(track)
                } else {
                    done.append(track)
                }
            }
            for (index, reading) in found.enumerated() where !matchedReadings.contains(index) {
                still.append(TextTrack(text: text, sightings: [.init(time: frame.time, box: reading.box)]))
            }
            active = still
        }
        return (done + active).sorted { $0.sightings[0].time < $1.sightings[0].time }
    }

    // Text that jumps several lines at once, as a mouse wheel scrolls, is followed to an unclaimed reading in its column.
    // When several tracks jump, the shift most of them share wins, since a scroll moves everything the same amount.
    private static func jumps(of active: [TextTrack], to found: [Found], in frame: Frame, matchedTracks: Set<Int>,
                              matchedReadings: Set<Int>) -> [(track: Int, reading: Int)] {
        var candidates: [(track: Int, reading: Int, shift: Double)] = []
        for (trackIndex, track) in active.enumerated() where !matchedTracks.contains(trackIndex) {
            let last = track.sightings[track.sightings.count - 1]
            guard frame.time - last.time <= TextTrack.lead else { continue }
            for (readingIndex, reading) in found.enumerated()
            where !matchedReadings.contains(readingIndex) && abs(reading.box.midX - last.box.midX) < 0.03 {
                candidates.append((trackIndex, readingIndex, reading.box.midY - last.box.midY))
            }
        }
        func support(_ shift: Double) -> Int {
            candidates.filter { abs($0.shift - shift) < 0.01 }.count
        }
        guard let shift = candidates.map(\.shift).max(by: { (support($0), -abs($0)) < (support($1), -abs($1)) }) else { return [] }
        var tracks: Set<Int> = [], readings: Set<Int> = []
        var result: [(track: Int, reading: Int)] = []
        for candidate in candidates.sorted(by: { abs($0.shift - shift) < abs($1.shift - shift) })
        where abs(candidate.shift - shift) < 0.01 && !tracks.contains(candidate.track) && !readings.contains(candidate.reading) {
            result.append((candidate.track, candidate.reading))
            tracks.insert(candidate.track)
            readings.insert(candidate.reading)
        }
        return result
    }

    // The tracks to cover once re-reading is done. One that picks up in the same place within `recheckGap` is joined
    // across the gap. When text turns up elsewhere within the lead, the old box stops and the new one starts at the jump.
    static func covering(_ tracks: [TextTrack]) -> [TextTrack] {
        var joined: [TextTrack] = []
        for track in tracks.sorted(by: { $0.sightings[0].time < $1.sightings[0].time }) {
            let first = track.sightings[0]
            if let index = joined.lastIndex(where: { other in
                let last = other.sightings[other.sightings.count - 1]
                return first.time > last.time && first.time - last.time < recheckGap && isNear(first.box, last.box)
            }) {
                joined[index].sightings += track.sightings
            } else {
                joined.append(track)
            }
        }
        for a in joined.indices {
            let ended = joined[a].sightings[joined[a].sightings.count - 1].time
            let next = joined.indices.filter { b in
                let started = joined[b].sightings[0].time
                return started > ended && started - ended < TextTrack.lead
            }.min { joined[$0].sightings[0].time < joined[$1].sightings[0].time }
            guard let b = next else { continue }
            let gap = joined[b].sightings[0].time - ended
            joined[a].leadOut = gap
            joined[b].leadIn = min(joined[b].leadIn ?? TextTrack.lead, max(gap, TextTrack.jumpLead))
        }
        return joined
    }

    // Frames where a track lost its text for a moment, the lead-in and lead-out around each track, and short gaps between
    // tracks: the ones worth reading again carefully.
    static func timesToRecheck(_ tracks: [TextTrack], in frames: [Frame]) -> Set<Double> {
        var times: Set<Double> = []
        for track in tracks {
            let seen = Set(track.sightings.map(\.time))
            for frame in frames where frame.time >= track.start && frame.time <= track.end && !seen.contains(frame.time) {
                times.insert(frame.time)
            }
        }
        var covered: [ClosedRange<Double>] = []
        for track in tracks.sorted(by: { $0.start < $1.start }) {
            if let last = covered.last, track.start <= last.upperBound {
                covered[covered.count - 1] = last.lowerBound...max(last.upperBound, track.end)
            } else {
                covered.append(track.start...track.end)
            }
        }
        for (before, after) in zip(covered, covered.dropFirst()) where after.lowerBound - before.upperBound < recheckGap {
            for frame in frames where frame.time > before.upperBound && frame.time < after.lowerBound {
                times.insert(frame.time)
            }
        }
        return times
    }

    // Where to read again at each time: around where the tracks near it were seen within a second, padded by a tenth of
    // the frame, since the re-reading is for their text.
    static func areasToRecheck(_ tracks: [TextTrack], at times: Set<Double>) -> [Double: CGRect] {
        var areas: [Double: CGRect] = [:]
        for time in times {
            var area = CGRect.null
            for track in tracks where time >= track.start - recheckGap && time <= track.end + recheckGap {
                let near = track.sightings.filter { abs($0.time - time) <= 1 }.map(\.box)
                let nearest = track.sightings.min { abs($0.time - time) < abs($1.time - time) }!.box
                area = (near.isEmpty ? [nearest] : near).reduce(area) { $0.union($1) }
            }
            if !area.isNull {
                areas[time] = area.insetBy(dx: -0.1, dy: -0.1).intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
            }
        }
        return areas
    }

    // Everything in both readings, without counting a place twice.
    static func merge(_ a: [Found], _ b: [Found]) -> [Found] {
        a + b.filter { found in !a.contains { $0.text == found.text && overlaps($0.box, found.box) } }
    }

    // Everything in both readings. A place both read gets one box around the two, as when a tile's edge cut off part
    // of a word.
    static func joined(_ a: [Found], _ b: [Found]) -> [Found] {
        var result = a
        for found in b {
            if let index = result.firstIndex(where: { $0.text == found.text && overlaps($0.box, found.box) }) {
                result[index].box = result[index].box.union(found.box)
            } else {
                result.append(found)
            }
        }
        return result
    }

    // Carries the box along at the speed the text was moving, held still when that isn't known.
    private static func predictedBox(of track: TextTrack, at time: Double) -> CGRect {
        let last = track.sightings[track.sightings.count - 1]
        return last.box.offsetBy(velocity: track.velocity(from: track.sightings.count - 1, forward: false), seconds: time - last.time)
    }

    private static func isNear(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.midX - b.midX) < 0.03 && abs(a.midY - b.midY) < 0.08
    }

    private static func overlaps(_ a: CGRect, _ b: CGRect) -> Bool {
        let shared = a.intersection(b)
        return !shared.isNull && shared.width * shared.height > 0.5 * min(a.width * a.height, b.width * b.height)
    }

    private static func distance(_ a: CGRect, _ b: CGRect) -> Double {
        (a.midX - b.midX) * (a.midX - b.midX) + (a.midY - b.midY) * (a.midY - b.midY)
    }
}

final class CancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    var isSet: Bool { lock.withLock { cancelled } }

    func set() {
        lock.withLock { cancelled = true }
    }
}

// Stops a search, or moves its worker processes into the background band while a recording needs the processors.
final class SearchControl: @unchecked Sendable {
    private let lock = NSLock()
    private var stopped = false
    private var background = false
    private var workers: [ObjectIdentifier: Process] = [:]

    var isStopped: Bool { lock.withLock { stopped } }
    var isBackground: Bool { lock.withLock { background } }

    func stop() {
        let running: [Process] = lock.withLock {
            stopped = true
            return Array(workers.values)
        }
        running.forEach { $0.terminate() }
    }

    func setBackground(_ on: Bool) {
        lock.withLock {
            guard background != on else { return }
            background = on
            workers.values.forEach { Self.setBackground(on, $0) }
        }
    }

    func add(_ process: Process) {
        lock.withLock {
            workers[ObjectIdentifier(process)] = process
            if background { Self.setBackground(true, process) }
        }
    }

    func remove(_ process: Process) {
        lock.withLock {
            workers[ObjectIdentifier(process)] = nil
        }
    }

    // The background band runs a process at low priority, mostly on the efficiency cores, with its disk use throttled.
    static func setBackground(_ on: Bool, _ process: Process) {
        guard process.isRunning else { return }
        _ = setpriority(PRIO_DARWIN_PROCESS, id_t(process.processIdentifier), on ? PRIO_DARWIN_BG : 0)
    }
}

enum TextFinderError: LocalizedError {
    case noVideo
    case rotated
    case failed(String)
    case stalled

    var errorDescription: String? {
        switch self {
        case .noVideo: "It has no video to read."
        case .rotated: "It's rotated, and Screen Stitch can't find text in rotated video yet."
        case let .failed(message): message
        case .stalled: "Text recognition stopped responding."
        }
    }
}

// Finds text in every frame with Vision. Quick readings can miss a line for as long as it's on screen, so careful ones
// run every half second and when the picture changes a lot, then wherever a track lost its text, until they find no more.
enum TextFinder {
    enum Pass: String {
        case careful
        // Quick, with careful readings as `carefulInterval` and `changeInterval` allow.
        case sampled
    }

    static let carefulInterval = 0.5
    static let changeInterval = 0.15
    static let wholeInterval = 5.0
    // A quickly read frame showing longer than this is read again carefully.
    static let stillGap = 0.25
    static let rounds = 6
    static let rereadGroup = 12

    // The program that reads frames, run as several workers with --find-text, since Vision reads one frame at a time in
    // each process.
    nonisolated(unsafe) static var worker = Bundle.main.executableURL!
    // Workers check they're the app's own build. One installed over the running app may read frames differently, and
    // a box the app misplaces leaves text showing.
    static let buildVariable = "SCREEN_STITCH_BUILD"
    static var workerEnvironment: [String: String] {
        var environment = ProcessInfo.processInfo.environment
        environment[buildVariable] = Update.running
        return environment
    }
    // Told when a worker fails or stalls, for the Export Log.
    nonisolated(unsafe) static var onRetry: (@Sendable (String) -> Void)?

    static var workerCount: Int {
        max(1, min(8, ProcessInfo.processInfo.activeProcessorCount - 2))
    }

    static func find(_ texts: [String], in url: URL, progress: @escaping @Sendable (Double) -> Void = { _ in },
                     control: SearchControl = SearchControl()) async throws -> [String: [TextTrack]] {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw TextFinderError.noVideo }
        let transform = try await track.load(.preferredTransform)
        guard transform.a == 1, transform.d == 1, transform.b == 0, transform.c == 0 else { throw TextFinderError.rotated }
        let duration = try await asset.load(.duration).seconds
        try await warmUp(control: control)
        let whole = CGRect(x: 0, y: 0, width: 1, height: 1)
        // Shares of the bar follow measured time: on a 9½-minute recording the re-reading takes about 45% of the search.
        let reporter = ProgressReporter { progress(0.64 * $0) }
        let rereadReporter = ProgressReporter { progress(0.64 + 0.36 * $0) }

        // Chunks are handed out as workers free up, so a busy stretch doesn't hold up the rest.
        let chunkLength = min(20, max(2, duration / Double(workerCount)))
        let chunks = stride(from: 0.0, to: max(duration, 0.001), by: chunkLength).map { start in
            (start, start + chunkLength >= duration ? duration + 1 : start + chunkLength)
        }
        let next = Counter()
        var frames = try await withThrowingTaskGroup(of: [TextTracker.Frame].self) { group in
            for _ in 0..<min(workerCount, chunks.count) {
                group.addTask {
                    var read: [TextTracker.Frame] = []
                    while case let index = next.increment() - 1, index < chunks.count {
                        let (start, end) = chunks[index]
                        read += try await self.read(url, from: start, to: end, pass: .sampled, texts: texts, control: control) { time in
                            reporter.report(part: index, of: chunks.count, fraction: (time - start) / (end - start))
                        }
                    }
                    return read
                }
            }
            return try await group.reduce(into: []) { $0 += $1 }.sorted { $0.time < $1.time }
        }

        let still = stillFrames(frames)

        // Each round of careful re-reading can find text that opens new windows to read, so it goes on until a round adds
        // nothing, or `rounds` rounds.
        var readCarefully = Set(frames.filter(\.careful).map(\.time))
        for round in 0..<rounds {
            let tracks = texts.flatMap { TextTracker.tracks(for: $0, in: frames) }
            var recheck = TextTracker.timesToRecheck(tracks, in: frames).subtracting(readCarefully)
            var areas = TextTracker.areasToRecheck(tracks, at: recheck)
            if round == 0 {
                recheck.formUnion(still)
                for time in still { areas[time] = whole }
            }
            guard !recheck.isEmpty else { break }
            let count = recheck.count, toRead = areas
            let done = Counter()
            // Small groups handed out as workers free up, so one busy stretch doesn't hold up the round.
            let groups = split(recheck, size: rereadGroup)
            let next = Counter()
            let reread = try await withThrowingTaskGroup(of: [TextTracker.Frame].self) { group in
                for _ in 0..<min(workerCount, groups.count) {
                    group.addTask {
                        var read: [TextTracker.Frame] = []
                        while case let index = next.increment() - 1, index < groups.count {
                            let times = groups[index]
                            read += try await self.read(url, from: times[0], to: times[times.count - 1] + 0.001, pass: .careful, texts: texts,
                                                        only: Dictionary(uniqueKeysWithValues: times.map { ($0, toRead[$0] ?? whole) }),
                                                        control: control) { _ in
                                // Most rounds stop after the first, so it gets most of the bar, and the bar never stands still.
                                let share = round == 0 ? 0.8 : 0.2 / Double(rounds - 1)
                                let before = round == 0 ? 0 : 0.8 + share * Double(round - 1)
                                rereadReporter.report(part: 0, of: 1, fraction: before + share * Double(done.increment()) / Double(count))
                            }
                        }
                        return read
                    }
                }
                return try await group.reduce(into: [Double: [TextTracker.Found]]()) { result, frames in
                    for frame in frames { result[frame.time] = frame.found }
                }
            }
            frames = frames.map { frame in
                guard let found = reread[frame.time] else { return frame }
                return TextTracker.Frame(time: frame.time, found: TextTracker.merge(found, frame.found), careful: true)
            }
            readCarefully.formUnion(recheck)
        }
        progress(1)
        return Dictionary(uniqueKeysWithValues: texts.map { ($0, TextTracker.covering(TextTracker.tracks(for: $0, in: frames))) })
    }

    // A frame that got only a quick reading can stay on screen for any length of time, since recordings skip frames
    // where nothing moves. Such frames, and the last frame, are read again whole.
    static func stillFrames(_ frames: [TextTracker.Frame]) -> Set<Double> {
        var still: Set<Double> = []
        for (index, frame) in frames.enumerated() {
            if index == frames.count - 1 || (!frame.careful && frames[index + 1].time - frame.time > stillGap) {
                still.insert(frame.time)
            }
        }
        return still
    }

    // Groups of at most `size` times in order, so the work spreads evenly over the workers.
    static func split(_ times: Set<Double>, size: Int) -> [[Double]] {
        let sorted = times.sorted()
        return stride(from: 0, to: sorted.count, by: size).map { Array(sorted[$0..<min($0 + size, sorted.count)]) }
    }

    // Vision compiles its models for the Neural Engine the first time the app runs from a new place, for one process at
    // a time. One worker does it first, so the rest don't queue for minutes in silence.
    private static func warmUp(control: SearchControl) async throws {
        guard !warm.isSet else { return }
        let process = Process()
        process.executableURL = worker
        process.arguments = ["--find-text", "--warm-up"]
        process.environment = workerEnvironment
        let errors = Pipe()
        process.standardOutput = FileHandle.nullDevice
        process.standardError = errors
        process.standardInput = FileHandle.nullDevice
        let exit = ExitStatus()
        process.terminationHandler = { exit.finish($0) }
        guard !control.isStopped else { throw CancellationError() }
        try process.run()
        control.add(process)
        defer {
            control.remove(process)
            if process.isRunning {
                process.terminate()
            }
        }
        let errorText = Drain(errors.fileHandleForReading)
        let pid = process.processIdentifier
        let limit = Task.detached {
            try? await Task.sleep(for: .seconds(warmUpLimit))
            if !Task.isCancelled { kill(pid, SIGKILL) }
        }
        let ending = await exit.wait()
        limit.cancel()
        if control.isStopped { throw CancellationError() }
        guard ending == "exit 0" else {
            // The search can still go ahead, with each worker compiling for itself.
            let message = String(decoding: await errorText.wait(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            onRetry?("Couldn't get text recognition ready (\(message.isEmpty ? ending : message)). Searching anyway.")
            return
        }
        warm.set()
    }

    private static let warm = CancelFlag()
    static let warmUpLimit = 600.0
    static var isWarm: Bool { warm.isSet }

    // A worker that fails or stalls is run once more, since something outside the app can end one, and its stretch
    // reads the same either way. A second stall fails the search rather than waiting on it forever.
    static func read(_ url: URL, from start: Double, to end: Double, pass: Pass, texts: [String],
                     only: [Double: CGRect]? = nil, control: SearchControl, worker: URL = worker, stallLimit: Double = stallLimit,
                     onFrame: @escaping @Sendable (Double) -> Void) async throws -> [TextTracker.Frame] {
        let once = {
            try await readOnce(url, from: start, to: end, pass: pass, texts: texts, only: only, control: control, worker: worker,
                               stallLimit: stallLimit, onFrame: onFrame)
        }
        let stretch = String(format: "%.0f–%.0f s", start, min(end, 1e6))
        let message: String
        do {
            return try await once()
        } catch TextFinderError.stalled {
            message = "Text recognition stopped responding."
        } catch let TextFinderError.failed(failure) {
            message = failure
        }
        onRetry?("\(message) Reading \(stretch) of “\(url.lastPathComponent)” again.")
        do {
            return try await once()
        } catch TextFinderError.stalled {
            throw TextFinderError.failed("Text recognition stopped responding twice while reading \(stretch).")
        }
    }

    // How long a worker can go without writing a line before it counts as stuck. Each line is a frame, and a frame
    // takes a second or two at most.
    static let stallLimit = 60.0

    private static func readOnce(_ url: URL, from start: Double, to end: Double, pass: Pass, texts: [String],
                                 only: [Double: CGRect]?, control: SearchControl, worker: URL, stallLimit: Double,
                                 onFrame: @escaping @Sendable (Double) -> Void) async throws -> [TextTracker.Frame] {
        var arguments = ["--find-text", url.path, pass.rawValue, "\(start)", "\(end)"]
        var timesFile: URL?
        if let only {
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("screen-stitch-times-\(UUID().uuidString).txt")
            try only.map { time, area in "\(time) \(area.minX) \(area.minY) \(area.width) \(area.height)" }.joined(separator: "\n")
                .write(to: file, atomically: true, encoding: .utf8)
            timesFile = file
            arguments += ["--times", file.path]
        }
        defer { timesFile.map { try? FileManager.default.removeItem(at: $0) } }

        let process = Process()
        process.executableURL = worker
        process.arguments = arguments + ["--"] + texts
        process.environment = workerEnvironment
        let output = Pipe()
        let errors = Pipe()
        process.standardOutput = output
        process.standardError = errors
        process.standardInput = FileHandle.nullDevice
        let exit = ExitStatus()
        process.terminationHandler = { exit.finish($0) }
        guard !control.isStopped else { throw CancellationError() }
        try process.run()
        control.add(process)
        defer {
            control.remove(process)
            if process.isRunning {
                process.terminate()
            }
        }
        // Read while it runs, so a worker with a lot to say can't fill the pipe and stall.
        let errorText = Drain(errors.fileHandleForReading)
        let lines = Counter()
        let stalled = CancelFlag()
        let pid = process.processIdentifier
        let watchdog = Task.detached {
            let tick = stallLimit / 12
            var seen = 0, quiet = 0.0
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(tick))
                let count = lines.count
                // Workers in the background band run several times slower, so they get five times as long.
                quiet = count == seen ? quiet + (control.isBackground ? tick / 5 : tick) : 0
                seen = count
                if quiet >= stallLimit, !Task.isCancelled {
                    stalled.set()
                    kill(pid, SIGKILL)
                    return
                }
            }
        }
        defer { watchdog.cancel() }

        var frames: [TextTracker.Frame] = []
        let decoder = JSONDecoder()
        for try await line in output.fileHandleForReading.bytes.lines {
            if control.isStopped { throw CancellationError() }
            _ = lines.increment()
            let frame = try decoder.decode(TextTracker.Frame.self, from: Data(line.utf8))
            frames.append(frame)
            onFrame(frame.time)
        }
        let ending = await exit.wait()
        watchdog.cancel()
        if control.isStopped { throw CancellationError() }
        if stalled.isSet { throw TextFinderError.stalled }
        guard ending == "exit 0" else {
            let message = String(decoding: await errorText.wait(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw TextFinderError.failed(message.isEmpty ? "Text recognition stopped unexpectedly. (Details for support: \(ending).)" : message)
        }
        return frames
    }

    // Black text on white, IOSurface-backed like a decoded frame.
    private static func warmUpImage() throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any]()] as CFDictionary
        guard CVPixelBufferCreate(nil, 320, 64, kCVPixelFormatType_32BGRA, attributes, &buffer) == kCVReturnSuccess, let buffer,
              CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess else { throw CocoaError(.fileWriteUnknown) }
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let context = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: 320, height: 64, bitsPerComponent: 8,
                                      bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { throw CocoaError(.fileWriteUnknown) }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 320, height: 64))
        let font = CTFontCreateWithName("Helvetica" as CFString, 28, nil)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: "Order 4242 0123", attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0, alpha: 1),
        ]))
        context.textPosition = CGPoint(x: 12, y: 20)
        CTLineDraw(line, context)
        return buffer
    }

    // A worker: reads its stretch of the video and prints each frame's findings as a line of JSON. Each line of the
    // times file is a frame's time and the part to read, as fractions of the frame: x, y, width and height.
    // --find-text <video> <careful|sampled> <start> <end> [--times <file>] -- <text>...
    // --find-text --warm-up reads a line of text both ways and exits, so Vision compiles its models for this copy of
    // the app.
    static func runAsWorker(_ arguments: [String]) -> Never {
        // Starts the clock the stats measure from.
        _ = SearchStats.started
        if let build = ProcessInfo.processInfo.environment[buildVariable], build != Update.running {
            FileHandle.standardError.write(Data("Screen Stitch was updated while it was open. Click Restart to Update, then try again.\n".utf8))
            exit(1)
        }
        if arguments == ["--warm-up"] {
            do {
                let buffer = try warmUpImage()
                for level in [VNRequestTextRecognitionLevel.accurate, .fast] {
                    _ = try recognize(["0"], in: buffer, level: level)
                }
                exit(0)
            } catch {
                FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
                exit(1)
            }
        }
        guard arguments.count >= 5, let pass = Pass(rawValue: arguments[1]), let start = Double(arguments[2]),
              let end = Double(arguments[3]), let separator = arguments.firstIndex(of: "--") else {
            FileHandle.standardError.write(Data("usage: --find-text <video> <careful|sampled> <start> <end> [--times <file>] -- <text>...\n".utf8))
            exit(2)
        }
        var only: [Double: CGRect]?
        if let flag = arguments[..<separator].firstIndex(of: "--times"), flag + 1 < separator,
           let list = try? String(contentsOfFile: arguments[flag + 1], encoding: .utf8) {
            only = [:]
            for line in list.split(separator: "\n") {
                let numbers = line.split(separator: " ").compactMap { Double($0) }
                guard numbers.count == 5 else { continue }
                only?[numbers[0]] = CGRect(x: numbers[1], y: numbers[2], width: numbers[3], height: numbers[4])
            }
        }
        let texts = Array(arguments[(separator + 1)...])
        let encoder = JSONEncoder()
        SearchStats.notes = ["pass": pass.rawValue, "start": "\(start)", "end": "\(end)", "times": "\(only?.count ?? -1)"]
        do {
            try readFrames(URL(fileURLWithPath: arguments[0]), from: start, to: end, pass: pass, texts: texts, only: only) { frame in
                if let data = try? encoder.encode(frame) {
                    FileHandle.standardOutput.write(data + Data("\n".utf8))
                }
            }
            SearchStats.write()
            exit(0)
        } catch {
            FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }

    // Reads the frames from `start` up to `end`, or with `only`, just the stretches around those frames and the part of
    // each it gives, so a worker re-reading a few frames scattered through the video doesn't decode everything between.
    private static func readFrames(_ url: URL, from start: Double, to end: Double, pass: Pass, texts: [String],
                                   only: [Double: CGRect]?, onFrame: (TextTracker.Frame) -> Void) throws {
        let asset = AVURLAsset(url: url)
        guard let track = try loadVideoTrack(asset) else { throw TextFinderError.noVideo }
        var stretches = [(start, end)]
        if let only {
            stretches = []
            for time in only.keys.sorted() where time >= start && time < end {
                if let last = stretches.last, time - last.1 < 1 {
                    stretches[stretches.count - 1].1 = time + 0.001
                } else {
                    stretches.append((time, time + 0.001))
                }
            }
        }
        // The stretches share these, since how the frame looked at a reading tells which parts need reading again.
        var readers: (careful: ChangeReader, quick: ChangeReader)?
        for (start, end) in stretches {
            try readStretch(asset, track: track, from: start, to: end, pass: pass, texts: texts, only: only, readers: &readers,
                            onFrame: onFrame)
        }
    }

    private static func readStretch(_ asset: AVURLAsset, track: AVAssetTrack, from start: Double, to end: Double, pass: Pass,
                                    texts: [String], only: [Double: CGRect]?, readers: inout (careful: ChangeReader, quick: ChangeReader)?,
                                    onFrame: (TextTracker.Frame) -> Void) throws {
        let whole = CGRect(x: 0, y: 0, width: 1, height: 1)
        let reader = try AVAssetReader(asset: asset)
        // A little wider than the stretch, since times are rounded to the timescale. The checks below keep to it exactly.
        reader.timeRange = CMTimeRange(start: CMTime(seconds: max(start - 0.01, 0), preferredTimescale: 600),
                                       end: CMTime(seconds: end + 0.01, preferredTimescale: 600))
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        ])
        output.alwaysCopiesSampleData = false
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? CocoaError(.fileReadUnknown) }
        var lastCareful = -Double.infinity
        var lastWhole = -Double.infinity
        var lastCarefulLook = FrameLook()
        var lastCarefulArea = CGRect.null
        var lastCarefulFound: [TextTracker.Found] = []
        var lastQuickLook = FrameLook()
        // A worker has no run loop to empty the autorelease pool, so each frame gets its own, or Vision's and the
        // decoder's leftovers pile up until the stretch ends.
        while let sample = SearchStats.time("decode", { output.copyNextSampleBuffer() }) {
            SearchStats.first("decode")
            SearchStats.count("decoded")
            try autoreleasepool {
                let time = CMSampleBufferGetPresentationTimeStamp(sample).seconds
                // A frame showing when a stretch starts belongs to the stretch before.
                guard time >= start, time < end, let buffer = CMSampleBufferGetImageBuffer(sample) else { return }
                if let only, only[time] == nil { return }
                SearchStats.count("frames")
                // A picture that hasn't visibly changed since a reading reads the same, so that reading is reused. Each frame
                // is compared with the frame that was read, not the one before, so a slow fade can't creep past.
                let look = SearchStats.time("look", { FrameLook(buffer) })
                if readers == nil {
                    let tiles = Self.tiles(width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer))
                    readers = (ChangeReader(level: .accurate, tiles: tiles), ChangeReader(level: .fast, tiles: tiles))
                }
                guard pass == .sampled else {
                    let area = only?[time] ?? whole
                    // The last reading counts only if it read at least this frame's area.
                    if !SearchStats.time("compare", { look.looksLike(lastCarefulLook) }) || !lastCarefulArea.contains(area) {
                        SearchStats.count("careful reads")
                        lastCarefulLook = look
                        lastCarefulArea = area
                        lastCarefulFound = try readers!.careful.read(texts, in: buffer, within: area, everything: area == whole)
                    }
                    onFrame(TextTracker.Frame(time: time, found: lastCarefulFound, careful: true))
                    return
                }
                if SearchStats.time("compare", { look.looksLike(lastCarefulLook) }) {
                    SearchStats.count("reused careful")
                    onFrame(TextTracker.Frame(time: time, found: lastCarefulFound, careful: true))
                } else if time - lastCareful >= carefulInterval || (time - lastCareful >= changeInterval && look.differsMuch(from: lastCarefulLook)) {
                    lastCareful = time
                    lastCarefulLook = look
                    SearchStats.count("careful reads")
                    // Reading only what changed can miss text whose change it can't see, so the whole frame is read now
                    // and then.
                    let everything = time - lastWhole >= wholeInterval
                    if everything { lastWhole = time }
                    lastCarefulFound = try readers!.careful.read(texts, in: buffer, everything: everything)
                    onFrame(TextTracker.Frame(time: time, found: lastCarefulFound, careful: true))
                } else {
                    var quick: [TextTracker.Found]
                    if SearchStats.time("compare", { look.looksLike(lastQuickLook) }) {
                        SearchStats.count("reused quick")
                        quick = SearchStats.time("still", { readers!.quick.still(in: buffer) })
                    } else {
                        SearchStats.count("quick reads")
                        lastQuickLook = look
                        quick = try readers!.quick.read(texts, in: buffer)
                    }
                    // Quick readings miss small text, so careful ones count for as long as their text looks the same.
                    let still = SearchStats.time("still", { readers!.careful.still(in: buffer) })
                    onFrame(TextTracker.Frame(time: time, found: TextTracker.merge(still, quick)))
                }
            }
        }
        if reader.status == .failed { throw reader.error ?? CocoaError(.fileReadUnknown) }
    }

    private static func loadVideoTrack(_ asset: AVURLAsset) throws -> AVAssetTrack? {
        let loaded = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var result: Result<AVAssetTrack?, Error> = .success(nil)
        asset.loadTracks(withMediaType: .video) { tracks, error in
            result = error.map { .failure($0) } ?? .success(tracks?.first)
            loaded.signal()
        }
        loaded.wait()
        return try result.get()
    }

    // Each match in the top few readings of each line, so a misreading in the first one doesn't lose the text. With
    // `tiles`, in pixels from the top left, Vision reads each of those parts of the frame on its own. `widening` says
    // which lines cut short by a part's side to read again, all of them without it. With `memory`, a part that looks as
    // it did when last read reuses that reading.
    static func recognize(_ texts: [String], in buffer: CVPixelBuffer, level: VNRequestTextRecognitionLevel,
                          tiles: [CGRect]? = nil, memory: PartMemory? = nil,
                          widening: ((CGRect) -> Bool)? = nil) throws -> [TextTracker.Found] {
        guard CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { throw CocoaError(.fileReadUnknown) }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let width = Double(CVPixelBufferGetWidth(buffer)), height = Double(CVPixelBufferGetHeight(buffer))
        let frame = TextLook.Frame(buffer)
        var found: [TextTracker.Found] = []
        // Tiles need a BGRA frame.
        let whole = CGRect(x: 0, y: 0, width: width, height: height)
        var parts = frame == nil ? [whole] : tiles ?? [whole]
        var wholeLines: [CGRect] = []
        let targets = texts.map(Target.init)
        // A line that runs off the side of a part may be cut short, so the band it's on is read again, wider, until no
        // line is cut or the band spans the frame.
        for _ in 0..<4 where !parts.isEmpty {
            var cut: [(line: CGRect, part: CGRect, left: Bool, right: Bool)] = []
            for part in parts.compactMap({ readable($0, width: width, height: height) }) {
                let kind = (level == .fast ? "fast " : "accurate ") + (part == whole ? "whole" : "part")
                if let frame, let memory, let reading = memory.reading(of: part, in: frame) {
                    SearchStats.count("reused " + kind)
                    for (line, left, right) in reading.lines {
                        if !left && !right {
                            wholeLines.append(line)
                        } else if widening?(line) ?? true {
                            cut.append((line, part, left, right))
                        }
                    }
                    found = TextTracker.joined(found, reading.found)
                    continue
                }
                let request = VNRecognizeTextRequest()
                request.recognitionLevel = level
                request.usesLanguageCorrection = false
                SearchStats.count("vision " + kind)
                SearchStats.count("vision kilopixels " + kind, Int(part.width * part.height) / 1000)
                try SearchStats.time("vision " + kind) {
                    if let frame, part != whole {
                        try VNImageRequestHandler(cvPixelBuffer: try frame.crop(part)).perform([request])
                    } else {
                        try VNImageRequestHandler(cvPixelBuffer: buffer).perform([request])
                    }
                }
                SearchStats.first("vision")
                var read: [TextTracker.Found] = []
                var lines: [(CGRect, left: Bool, right: Bool)] = []
                for observation in request.results ?? [] {
                    let box = observation.boundingBox
                    let line = CGRect(x: part.minX + box.minX * part.width, y: part.minY + (1 - box.maxY) * part.height,
                                      width: box.width * part.width, height: box.height * part.height)
                    // A letter the side cuts through may go unread, so a line starting within a letter of the side
                    // counts as cut.
                    let margin = max(4, line.height)
                    let left = part.minX > 0 && line.minX - part.minX < margin
                    let right = part.maxX < width && part.maxX - line.maxX < margin
                    lines.append((line, left, right))
                    if !left && !right {
                        wholeLines.append(line)
                    } else if widening?(line) ?? true {
                        cut.append((line, part, left, right))
                    }
                    for candidate in observation.topCandidates(3) {
                        let prepared = Line(candidate.string)
                        for target in targets {
                            let text = target.text
                            for (range, missing) in matches(of: target, in: prepared) {
                                // Text read without a box of its own gets its whole line's.
                                let within = (try? candidate.boundingBox(for: range))??.boundingBox ?? box
                                var box = CGRect(x: (part.minX + within.minX * part.width) / width,
                                                 y: (part.minY + (1 - within.maxY) * part.height) / height,
                                                 width: within.width * part.width / width, height: within.height * part.height / height)
                                let character = box.width / Double(max(target.normal.count - missing, 1))
                                // A reading a character short may have dropped one that's still visible, on either side.
                                if missing > 0 {
                                    box = box.insetBy(dx: -character * Double(missing), dy: 0)
                                }
                                if let frame {
                                    box = inked(box, in: frame, sideways: character * Double(missing + 1))
                                }
                                read = TextTracker.merge(read, [.init(text: text, box: box)])
                            }
                        }
                    }
                }
                found = TextTracker.joined(found, read)
                if let frame, let memory {
                    memory.remember(part, in: frame, lines: lines, found: read)
                }
            }
            parts = widened(cut.filter { cut in
                // A line read whole in another part needs no more.
                !wholeLines.contains { line in
                    line.minX <= cut.line.minX + 2 && line.maxX >= cut.line.maxX - 2
                        && min(line.maxY, cut.line.maxY) - max(line.minY, cut.line.minY) > min(line.height, cut.line.height) / 2
                }
            }, width: width, height: height)
        }
        return found
    }

    // Vision refuses a picture 2 pixels or less across, such as a change clipped to the edge of the area being re-read.
    // A part that thin grows to 3 pixels within the frame, and a frame that thin has nothing to read.
    static func readable(_ part: CGRect, width: Double, height: Double) -> CGRect? {
        let least = 3.0
        var part = part.intersection(CGRect(x: 0, y: 0, width: width, height: height))
        guard width >= least, height >= least, !part.isNull else { return nil }
        if part.width < least {
            let x = Double(Int(min(part.minX, width - least)) / 4 * 4)
            part = CGRect(x: x, y: part.minY, width: max(part.maxX, x + least) - x, height: part.height)
        }
        if part.height < least {
            let y = min(part.minY, height - least).rounded(.down)
            part = CGRect(x: part.minX, y: y, width: part.width, height: max(part.maxY, y + least) - y)
        }
        return part
    }

    // The bands to read again around lines cut by the side of a part: the part's width and `largestRead` further on
    // each side a line was cut, and a line's height above and below. Bands that overlap are read as one.
    private static func widened(_ cut: [(line: CGRect, part: CGRect, left: Bool, right: Bool)], width: Double,
                                height: Double) -> [CGRect] {
        var bands: [CGRect] = []
        for (line, part, left, right) in cut {
            let minX = max(0, left ? part.minX - Double(largestRead) : part.minX)
            let maxX = min(width, right ? part.maxX + Double(largestRead) : part.maxX)
            let minY = max(0, line.minY - line.height), maxY = min(height, line.maxY + line.height)
            // Each starts on a multiple of 4 pixels, as tiles do.
            let x = Double(Int(minX) / 4 * 4)
            var band = CGRect(x: x, y: minY.rounded(.down), width: maxX - x, height: (maxY - minY).rounded(.up)).intersection(
                CGRect(x: 0, y: 0, width: width, height: height))
            while let index = bands.firstIndex(where: { $0.intersects(band) }) {
                band = band.union(bands.remove(at: index))
            }
            bands.append(band)
        }
        return bands
    }

    // Vision misses text under about 1% of the picture's longer side, so a frame is read in tiles no longer than
    // `largestRead` or half its longer side. Each overlaps the next by a third or more, so every word is whole in one.
    static func tiles(width: Int, height: Int) -> [CGRect] {
        let most = max((max(width, height) + 1) / 2, largestRead)
        func spans(_ length: Int) -> [(start: Int, size: Int)] {
            guard length > most else { return [(0, length)] }
            // Two tiles, each three fifths of the way, where that's small enough, or three halves.
            let pair = (length * 3 + 4) / 5
            let size = pair <= most ? pair : most
            let starts = pair <= most ? [0, length - size] : [0, (length - size) / 2, length - size]
            // Each starts on a multiple of 4 pixels, so the buffer Vision reads starts 16-byte aligned.
            return starts.map { start in (start / 4 * 4, size + start % 4) }
        }
        return spans(height).flatMap { y in
            spans(width).map { x in CGRect(x: x.start, y: y.start, width: x.size, height: y.size) }
        }
    }

    // Tiles this long read 6-pixel print.
    static let largestRead = 800

    // Careful readings box a word with half a space either side and room above and below, reaching toward the next word
    // or line. This trims blank edges, by at most `sideways` across and a third of the box up or down.
    static func inked(_ box: CGRect, in frame: TextLook.Frame, sideways: Double) -> CGRect {
        let width = Double(frame.width), height = Double(frame.height)
        let x0 = max(Int((box.minX * width).rounded(.down)), 0), x1 = min(Int((box.maxX * width).rounded(.up)), frame.width)
        let y0 = max(Int((box.minY * height).rounded(.down)), 0), y1 = min(Int((box.maxY * height).rounded(.up)), frame.height)
        guard x1 - x0 >= 4, y1 - y0 >= 4 else { return box }
        var edge: [Double] = []
        for x in x0..<x1 { edge += [frame.brightness(x, y0)!, frame.brightness(x, y1 - 1)!] }
        for y in y0..<y1 { edge += [frame.brightness(x0, y)!, frame.brightness(x1 - 1, y)!] }
        let background = edge.sorted()[edge.count / 2]
        var columns = [Double](repeating: 0, count: x1 - x0), rows = [Double](repeating: 0, count: y1 - y0)
        for y in y0..<y1 {
            for x in x0..<x1 {
                let contrast = abs(frame.brightness(x, y)! - background)
                columns[x - x0] = max(columns[x - x0], contrast)
                rows[y - y0] = max(rows[y - y0], contrast)
            }
        }
        // Text too faint to tell from the background keeps its box as read.
        let strongest = columns.max() ?? 0
        guard strongest >= 24 else { return box }
        let ink = strongest / 4
        let across = Int(sideways * width), down = (y1 - y0) / 3
        let left = min(columns.firstIndex { $0 >= ink } ?? 0, across)
        let right = min(columns.count - 1 - (columns.lastIndex { $0 >= ink } ?? columns.count - 1), across)
        // A line's letters leave no blank row from top to bottom, so ink past a blank row is the next line's.
        var first = rows.firstIndex { $0 >= ink } ?? 0, last = rows.lastIndex { $0 >= ink } ?? rows.count - 1
        if rows[rows.count / 2] >= ink {
            first = rows[..<(rows.count / 2)].lastIndex { $0 < ink }.map { $0 + 1 } ?? 0
            last = rows[(rows.count / 2)...].firstIndex { $0 < ink }.map { $0 - 1 } ?? rows.count - 1
        }
        let top = min(first, down), bottom = min(rows.count - 1 - last, down)
        return CGRect(x: Double(x0 + left) / width, y: Double(y0 + top) / height, width: Double(x1 - x0 - left - right) / width,
                      height: Double(y1 - y0 - top - bottom) / height)
    }

    // Every place `text` appears, ignoring case, look-alikes such as l and 1, and spaces and punctuation in text of four or
    // more characters. A word of four or more also matches a character off, as when the pointer covers a digit, and longer
    // text with spaces or punctuation a character off for every eight. Each match says how many characters short it is.
    static func matches(of text: String, in line: String) -> [(Range<String.Index>, missing: Int)] {
        matches(of: Target(text), in: Line(line))
    }

    // A line as read, prepared once for matching against every text.
    struct Line {
        let characters: [Character]
        let indices: [String.Index]
        let normal: [Character]
        // 1 for a letter, 2 for a digit, 0 for anything else.
        let kinds: [UInt8]
        let compact: [(character: Character, range: Range<Int>)]
        let compactCharacters: [Character]

        init(_ line: String) {
            characters = Array(line)
            indices = Array(line.indices) + [line.endIndex]
            normal = characters.map(TextFinder.normalized)
            kinds = characters.map { $0.isLetter ? 1 : $0.isNumber ? 2 : 0 }
            compact = TextFinder.compacted(characters)
            compactCharacters = compact.map(\.character)
        }
    }

    // Text to find, prepared once for matching against every line.
    struct Target {
        let text: String
        let normal: [Character]
        let compact: [Character]
        let punctuated: Bool
        let marks: Set<Character>

        init(_ text: String) {
            self.text = text
            // Text pasted from an app or a web page can carry invisible direction marks, which Vision never reads.
            let scalars = text.unicodeScalars.filter { $0.properties.generalCategory != .format }
            let visible = String(String.UnicodeScalarView(scalars))
            normal = visible.map(TextFinder.normalized)
            compact = TextFinder.compacted(Array(visible)).map(\.character)
            punctuated = visible.contains(where: TextFinder.isSeparator)
            marks = Set(visible.filter { TextFinder.marks.contains($0) })
        }
    }

    static func matches(of target: Target, in line: Line) -> [(Range<String.Index>, missing: Int)] {
        let indices = line.indices, normal = line.normal, kinds = line.kinds, wanted = target.normal
        var result: [(Range<String.Index>, missing: Int)] = []
        var covered: [Range<Int>] = []
        // Whether characters from `start` up to `end` begin and end at a word's edge. A letter next to a digit counts.
        func isEdge(_ start: Int, _ end: Int) -> Bool {
            (start == 0 || kinds[start - 1] == 0 || kinds[start - 1] != kinds[start])
                && (end == kinds.count || kinds[end] == 0 || kinds[end] != kinds[end - 1])
        }
        // Text under four characters, such as "MN", matches only where it isn't part of a longer word, or it would cover
        // pieces of words all over the screen.
        if !wanted.isEmpty, normal.count >= wanted.count {
            var i = 0
            while i <= normal.count - wanted.count {
                if normal[i] == wanted[0], normal[i..<(i + wanted.count)].elementsEqual(wanted),
                   wanted.count >= 4 || isEdge(i, i + wanted.count) {
                    result.append((indices[i]..<indices[i + wanted.count], 0))
                    covered.append(i..<(i + wanted.count))
                    i += wanted.count
                } else {
                    i += 1
                }
            }
        }
        let compactTarget = target.compact
        guard compactTarget.count >= 4 else { return result }
        // The same text with spaces and punctuation between its characters, or run together, as card numbers, phone
        // numbers and dates are written different ways. Each end has to be a word's edge.
        let compactLine = line.compact, compactCharacters = line.compactCharacters
        // A dot, comma or slash the text doesn't have can't be skipped, so 9611 doesn't match $96.11.
        func fits(_ from: Int, _ to: Int) -> Bool {
            let start = compactLine[from].range.lowerBound, end = compactLine[to - 1].range.upperBound
            return isEdge(start, end) && !covered.contains { $0.overlaps(start..<end) }
                && !line.characters[start..<end].contains { Self.marks.contains($0) && !target.marks.contains($0) }
        }
        func add(_ from: Int, _ to: Int, missing: Int) -> Bool {
            guard fits(from, to) else { return false }
            let start = compactLine[from].range.lowerBound, end = compactLine[to - 1].range.upperBound
            result.append((indices[start]..<indices[end], missing))
            covered.append(start..<end)
            return true
        }
        if compactLine.count >= compactTarget.count {
            var i = 0
            while i <= compactLine.count - compactTarget.count {
                if compactCharacters[i] == compactTarget[0], compactCharacters[i..<(i + compactTarget.count)].elementsEqual(compactTarget),
                   add(i, i + compactTarget.count, missing: 0) {
                    i += compactTarget.count
                } else {
                    i += 1
                }
            }
        }
        // Text with spaces or punctuation in it, eight characters or more, can be a character off for every eight.
        if target.punctuated {
            let most = compactTarget.count / 8
            guard most > 0 else { return result }
            var i = 0
            while i < compactLine.count {
                var best: (end: Int, distance: Int)?
                for length in max(1, compactTarget.count - most)...(compactTarget.count + most) where i + length <= compactLine.count {
                    guard fits(i, i + length) else { continue }
                    let distance = editDistance(compactCharacters[i..<(i + length)], compactTarget[...])
                    if distance <= most, distance < best?.distance ?? .max {
                        best = (i + length, distance)
                    }
                }
                if let best, add(i, best.end, missing: max(compactTarget.count - (best.end - i), 0)) {
                    i = best.end
                } else {
                    i += 1
                }
            }
            return result
        }
        // A word one character off.
        var i = 0
        while i < kinds.count {
            guard kinds[i] != 0 else {
                i += 1
                continue
            }
            var end = i
            while end < kinds.count, kinds[end] != 0 {
                end += 1
            }
            if abs(end - i - wanted.count) <= 1, !covered.contains(where: { $0.overlaps(i..<end) }),
               editDistance(normal[i..<end], wanted[...]) == 1 {
                result.append((indices[i]..<indices[end], max(wanted.count - (end - i), 0)))
            }
            i = end
        }
        return result
    }

    private static func normalized(_ character: Character) -> Character {
        switch character.lowercased().first ?? character {
        case "l", "i", "|": "1"
        case "o": "0"
        case "s": "5"
        case "b": "8"
        case let other: other
        }
    }

    private static let marks: Set<Character> = [".", ",", "/"]

    private static func isSeparator(_ character: Character) -> Bool {
        // Any hyphen or dash, since a copied phone number often has non-breaking ones.
        character.isWhitespace || "-\u{2010}\u{2011}\u{2012}–—\u{2212}./()," .contains(character)
    }

    // The characters that aren't separators, normalized, each with the characters it came from. "rn" reads as "m".
    private static func compacted(_ characters: [Character]) -> [(character: Character, range: Range<Int>)] {
        var result: [(character: Character, range: Range<Int>)] = []
        var i = 0
        while i < characters.count {
            if isSeparator(characters[i]) {
                i += 1
            } else if i + 1 < characters.count, characters[i].lowercased() == "r", characters[i + 1].lowercased() == "n" {
                result.append(("m", i..<(i + 2)))
                i += 2
            } else {
                result.append((normalized(characters[i]), i..<(i + 1)))
                i += 1
            }
        }
        return result
    }

    private static func editDistance(_ a: ArraySlice<Character>, _ b: ArraySlice<Character>) -> Int {
        let a = Array(a), b = Array(b)
        var row = Array(0...b.count)
        for i in 1...max(a.count, 1) where !a.isEmpty {
            var previous = row[0]
            row[0] = i
            for j in 1...max(b.count, 1) where !b.isEmpty {
                let above = row[j]
                row[j] = Swift.min(row[j] + 1, row[j - 1] + 1, previous + (a[i - 1] == b[j - 1] ? 0 : 1))
                previous = above
            }
        }
        return row[b.count]
    }
}

// A frame, kept to tell whether a later frame looks the same, and a coarse grid of brightness, to tell whether it
// changed a lot, as when a chat scrolls or a new message arrives.
struct FrameLook {
    // Held, not copied: copying a Retina frame costs as much as comparing it.
    private var buffer: CVPixelBuffer?
    private var grid: [UInt8] = []

    init() {}

    init(_ buffer: CVPixelBuffer) {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return }
        self.buffer = buffer
        let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
        let rowBytes = CVPixelBufferGetBytesPerRow(buffer)
        let bytes = base.assumingMemoryBound(to: UInt8.self)
        for row in 0..<36 {
            for column in 0..<64 {
                let pixel = bytes + (row * height / 36) * rowBytes + (column * width / 64) * 4
                grid.append(UInt8((Int(pixel[0]) + 2 * Int(pixel[1]) + Int(pixel[2])) / 4))
            }
        }
    }

    // No color in any pixel moved by more than `tolerance`, which is about what compression noise reaches. On camp.mp4,
    // about 40% of frames match the last one read, and reusing its reading finds exactly what reading them does.
    func looksLike(_ other: FrameLook, tolerance: Int = 16) -> Bool {
        guard let a = buffer, let b = other.buffer, grid.count == other.grid.count else { return false }
        // A grid cell is a pixel's brightness, which moves by at most one more than the most any of its colours did,
        // so a cell that moved further settles it without reading the frames.
        if zip(grid, other.grid).contains(where: { abs(Int($0) - Int($1)) > tolerance + 1 }) { return false }
        let width = CVPixelBufferGetWidth(a), height = CVPixelBufferGetHeight(a)
        guard width == CVPixelBufferGetWidth(b), height == CVPixelBufferGetHeight(b),
              CVPixelBufferGetPixelFormatType(a) == kCVPixelFormatType_32BGRA, CVPixelBufferGetPixelFormatType(b) == kCVPixelFormatType_32BGRA,
              CVPixelBufferLockBaseAddress(a, .readOnly) == kCVReturnSuccess else { return false }
        defer { CVPixelBufferUnlockBaseAddress(a, .readOnly) }
        guard CVPixelBufferLockBaseAddress(b, .readOnly) == kCVReturnSuccess else { return false }
        defer { CVPixelBufferUnlockBaseAddress(b, .readOnly) }
        guard let baseA = CVPixelBufferGetBaseAddress(a), let baseB = CVPixelBufferGetBaseAddress(b) else { return false }
        let rowA = CVPixelBufferGetBytesPerRow(a), rowB = CVPixelBufferGetBytesPerRow(b)
        for row in 0..<height where Patch.differs(baseA + row * rowA, baseB + row * rowB, count: width, tolerance: tolerance) {
            return false
        }
        return true
    }

    // More than one cell in fifty changed clearly. A blinking cursor or a small animation changes a few.
    func differsMuch(from other: FrameLook) -> Bool {
        guard grid.count == other.grid.count else { return true }
        let changed = zip(grid, other.grid).filter { abs(Int($0) - Int($1)) > 24 }.count
        return changed * 50 > grid.count
    }
}

// Readings of a frame, each kept for as long as the pixels under its text stay the same. It reads again only what
// changed since it last read it, so a pointer moving over a page costs a small crop, not the page.
struct ChangeReader {
    let level: VNRequestTextRecognitionLevel
    let tiles: [CGRect]
    // Careful readings only. Quick ones cost little, and the pixels kept cost memory.
    let memory: PartMemory?
    // The rectangles the last reading read, in pixels from the top left.
    private(set) var lastRead: [CGRect] = []
    private var kept: [(found: TextTracker.Found, look: Patch)] = []
    // Each pixel as it was when last read, in BGRA.
    private var reference: [UInt8] = []

    static let block = 32
    // With more separate changes than this, it reads tiles instead, or the whole frame for a quick reading.
    static let mostCrops = 4

    init(level: VNRequestTextRecognitionLevel, tiles: [CGRect]) {
        self.level = level
        self.tiles = tiles
        memory = level == .accurate ? PartMemory(mostBytes: tiles.reduce(0) { $0 + Int($1.width * $1.height) * 4 } * 5 / 4) : nil
    }

    // Reads what changed since it last read it, and returns all that's showing: what this reading found, and what
    // earlier ones found where nothing has changed.
    // With `within`, as fractions of the frame, it reads only that part. With `everything`, it reads all of it.
    mutating func read(_ texts: [String], in buffer: CVPixelBuffer, within: CGRect? = nil, everything: Bool = false) throws -> [TextTracker.Found] {
        guard CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { throw CocoaError(.fileReadUnknown) }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let frame = TextLook.Frame(buffer) else {
            lastRead = []
            return try TextFinder.recognize(texts, in: buffer, level: level)
        }
        SearchStats.time("kept") { kept.removeAll { $0.look.changed(in: frame) } }
        if everything {
            reference = []
        }
        let changed = SearchStats.time("squares") { reference.count == frame.width * frame.height * 4 ? changedSquares(in: frame) : nil }
        lastRead = SearchStats.time("regions") { rectsToRead(in: frame, within: within.map { frame.pixels(of: $0) }, changed: changed) }
        guard !lastRead.isEmpty else { return kept.map(\.found) }
        // A line that didn't change was read before, so only one that did is read again when a crop cuts it short.
        let columns = (frame.width + Self.block - 1) / Self.block
        let found = try TextFinder.recognize(texts, in: buffer, level: level, tiles: lastRead, memory: memory, widening: changed.map { changed in
            { line in
                let left = max(Int(line.minX) / Self.block, 0), right = min(Int(line.maxX) / Self.block, columns - 1)
                let top = max(Int(line.minY) / Self.block, 0), bottom = min(Int(line.maxY) / Self.block, changed.count / columns - 1)
                guard left <= right, top <= bottom else { return false }
                return (top...bottom).contains { row in (left...right).contains { changed[row * columns + $0] } }
            }
        })
        let before = kept
        kept = TextTracker.joined(before.map(\.found), found).map { found in
            before.first { $0.found == found } ?? (found, Patch(frame, frame.pixels(of: found.box)))
        }
        SearchStats.time("remember") { remember(lastRead, in: frame) }
        return kept.map(\.found)
    }

    // The readings whose text still looks as it did when read.
    func still(in buffer: CVPixelBuffer) -> [TextTracker.Found] {
        guard !kept.isEmpty, CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return [] }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let frame = TextLook.Frame(buffer) else { return [] }
        return kept.filter { !$0.look.changed(in: frame) }.map(\.found)
    }

    // A crop around each separate change, wide enough to take in a word beside it. A change bigger than a tile needs
    // the tiles it touches, as Vision misses small text in a bigger crop, but a quick reading reads the whole frame.
    private func rectsToRead(in frame: TextLook.Frame, within: CGRect?, changed: [Bool]?) -> [CGRect] {
        let whole = CGRect(x: 0, y: 0, width: frame.width, height: frame.height)
        // The part of a rectangle to read, starting on a multiple of 4 pixels, as tiles do.
        func part(_ rect: CGRect) -> CGRect? {
            let part = rect.intersection(within ?? whole).integral.intersection(whole)
            guard !part.isEmpty else { return nil }
            let x = Double(Int(part.minX) / 4 * 4)
            return CGRect(x: x, y: part.minY, width: part.maxX - x, height: part.height)
        }
        let areas = (changed.map { regions(around: $0, in: frame) } ?? [whole]).compactMap(part)
        let widest = tiles.map(\.width).max() ?? whole.width, tallest = tiles.map(\.height).max() ?? whole.height
        var crops = areas.filter { $0.width <= widest && $0.height <= tallest }
        var big = areas.filter { $0.width > widest || $0.height > tallest }
        if crops.count > Self.mostCrops {
            big += crops
            crops = []
        }
        if level == .fast, !big.isEmpty { return [whole] }
        let touched = tiles.filter { tile in big.contains { $0.intersects(tile) } }.compactMap(part)
        return touched + crops.filter { crop in !touched.contains { $0.contains(crop) } }
    }

    // Whether each square of the frame changed since it was last read, row by row.
    private func changedSquares(in frame: TextLook.Frame) -> [Bool] {
        let size = Self.block
        let columns = (frame.width + size - 1) / size, rows = (frame.height + size - 1) / size
        var changed = [Bool](repeating: false, count: columns * rows)
        reference.withUnsafeBufferPointer { old in
            for row in 0..<rows {
                for column in 0..<columns {
                    changed[row * columns + column] = Self.differs(frame, old, x: column * size, y: row * size, size: size)
                }
            }
        }
        return changed
    }

    // Each group of changed squares, and the squares around it: 8% of the frame's width either side, and 3% of its
    // height above and below.
    private func regions(around changed: [Bool], in frame: TextLook.Frame) -> [CGRect] {
        let size = Self.block
        let columns = (frame.width + size - 1) / size, rows = (frame.height + size - 1) / size
        let across = max(1, Int(Double(frame.width) * 0.08) / size), down = max(1, Int(Double(frame.height) * 0.03) / size)
        var near = [Bool](repeating: false, count: columns * rows)
        for row in 0..<rows {
            for column in 0..<columns where changed[row * columns + column] {
                for r in max(0, row - down)...min(rows - 1, row + down) {
                    for c in max(0, column - across)...min(columns - 1, column + across) {
                        near[r * columns + c] = true
                    }
                }
            }
        }
        // Groups of touching squares, each as the rectangle around it.
        var regions: [CGRect] = []
        var seen = [Bool](repeating: false, count: columns * rows)
        for start in near.indices where near[start] && !seen[start] {
            var left = columns, right = 0, top = rows, bottom = 0
            var stack = [start]
            seen[start] = true
            while let index = stack.popLast() {
                let row = index / columns, column = index % columns
                left = min(left, column)
                right = max(right, column)
                top = min(top, row)
                bottom = max(bottom, row)
                for (r, c) in [(row - 1, column), (row + 1, column), (row, column - 1), (row, column + 1)]
                where r >= 0 && r < rows && c >= 0 && c < columns && near[r * columns + c] && !seen[r * columns + c] {
                    seen[r * columns + c] = true
                    stack.append(r * columns + c)
                }
            }
            let x = left * size, y = top * size
            regions.append(CGRect(x: x, y: y, width: min((right + 1) * size, frame.width) - x, height: min((bottom + 1) * size, frame.height) - y))
        }
        return regions
    }

    // Whether any colour of any pixel in the square moved by more than 24, which compression noise stays under.
    private static func differs(_ frame: TextLook.Frame, _ old: UnsafeBufferPointer<UInt8>, x: Int, y: Int, size: Int) -> Bool {
        let right = min(x + size, frame.width)
        for row in y..<min(y + size, frame.height) {
            let pixels = frame.base.advanced(by: row * frame.bytesPerRow).assumingMemoryBound(to: UInt8.self)
            if Patch.differs(pixels + x * 4, old.baseAddress! + (row * frame.width + x) * 4, count: right - x, tolerance: 24) {
                return true
            }
        }
        return false
    }

    private mutating func remember(_ rects: [CGRect], in frame: TextLook.Frame) {
        if reference.count != frame.width * frame.height * 4 {
            reference = [UInt8](repeating: 0, count: frame.width * frame.height * 4)
        }
        reference.withUnsafeMutableBufferPointer { reference in
            for rect in rects {
                let left = max(Int(rect.minX), 0), right = min(Int(rect.maxX), frame.width)
                guard right > left else { continue }
                for row in max(Int(rect.minY), 0)..<min(Int(rect.maxY), frame.height) {
                    (reference.baseAddress! + (row * frame.width + left) * 4)
                        .update(from: frame.base.advanced(by: row * frame.bytesPerRow + left * 4).assumingMemoryBound(to: UInt8.self),
                                count: (right - left) * 4)
                }
            }
        }
    }
}

// What Vision read in each part of a frame lately, with the part's pixels then. A part that looks the same, by the
// tolerance a whole frame is reused at, reads the same. A frame changing beside a part, as a pointer does, then costs
// no new reading of the part. It's for one video and one list of texts.
final class PartMemory {
    struct Reading {
        let look: Patch
        let lines: [(CGRect, left: Bool, right: Bool)]
        let found: [TextTracker.Found]
    }

    private var readings: [(part: CGRect, reading: Reading)] = []
    // How many parts Vision read, rather than reusing.
    private(set) var reads = 0
    // The most the kept pixels add up to, with the latest parts kept first. A Retina frame's pixels take 29 MB.
    let mostBytes: Int

    init(mostBytes: Int) {
        self.mostBytes = mostBytes
    }

    func reading(of part: CGRect, in frame: TextLook.Frame) -> Reading? {
        guard let index = readings.firstIndex(where: { $0.part == part }) else { return nil }
        let reading = readings[index].reading
        return reading.look.changed(in: frame, tolerance: 16) ? nil : reading
    }

    func remember(_ part: CGRect, in frame: TextLook.Frame, lines: [(CGRect, left: Bool, right: Bool)], found: [TextTracker.Found]) {
        reads += 1
        readings.removeAll { $0.part == part }
        readings.append((part, Reading(look: Patch(frame, part), lines: lines, found: found)))
        var bytes = 0
        for index in readings.indices.reversed() {
            bytes += readings[index].reading.look.width * readings[index].reading.look.height * 4
            if bytes > mostBytes {
                readings.removeFirst(index + 1)
                break
            }
        }
    }
}

// The pixels of part of a frame, to tell when that part changes.
struct Patch {
    let x: Int, y: Int, width: Int, height: Int
    private let pixels: [UInt8]

    // `rect` is in pixels from the top left.
    init(_ frame: TextLook.Frame, _ rect: CGRect) {
        let clipped = rect.integral.intersection(CGRect(x: 0, y: 0, width: frame.width, height: frame.height))
        x = clipped.isNull ? 0 : Int(clipped.minX)
        y = clipped.isNull ? 0 : Int(clipped.minY)
        width = clipped.isNull ? 0 : Int(clipped.width)
        height = clipped.isNull ? 0 : Int(clipped.height)
        let (left, top, columns, rows) = (x, y, width, height)
        var pixels = [UInt8](repeating: 0, count: columns * rows * 4)
        pixels.withUnsafeMutableBufferPointer { pixels in
            for row in 0..<rows {
                (pixels.baseAddress! + row * columns * 4)
                    .update(from: frame.base.advanced(by: (top + row) * frame.bytesPerRow + left * 4).assumingMemoryBound(to: UInt8.self),
                            count: columns * 4)
            }
        }
        self.pixels = pixels
    }

    // Whether any colour of any pixel moved by more than `tolerance`, which compression noise stays under. Colours,
    // not brightness, since red text on grey can be as bright as the grey.
    func changed(in frame: TextLook.Frame, tolerance: Int = 24) -> Bool {
        guard x + width <= frame.width, y + height <= frame.height else { return true }
        return pixels.withUnsafeBufferPointer { old in
            for row in 0..<height {
                let pixels = frame.base.advanced(by: (y + row) * frame.bytesPerRow + x * 4).assumingMemoryBound(to: UInt8.self)
                if Self.differs(pixels, old.baseAddress! + row * width * 4, count: width, tolerance: tolerance) { return true }
            }
            return false
        }
    }

    // Whether any colour of `count` BGRA pixels moved by more than `tolerance`. Alpha is skipped. It compares 64 bytes
    // at a time, since every frame is compared whole and a Retina frame has 7 million pixels.
    static func differs(_ a: UnsafeRawPointer, _ b: UnsafeRawPointer, count: Int, tolerance: Int) -> Bool {
        let bytes = count * 4
        let limit = SIMD16<UInt8>(repeating: UInt8(clamping: tolerance))
        let colour = SIMD16<UInt8>(255, 255, 255, 0, 255, 255, 255, 0, 255, 255, 255, 0, 255, 255, 255, 0)
        var index = 0
        while index + 64 <= bytes {
            var most = SIMD16<UInt8>()
            for offset in stride(from: 0, to: 64, by: 16) {
                let x = a.loadUnaligned(fromByteOffset: index + offset, as: SIMD16<UInt8>.self)
                let y = b.loadUnaligned(fromByteOffset: index + offset, as: SIMD16<UInt8>.self)
                most = pointwiseMax(most, (pointwiseMax(x, y) &- pointwiseMin(x, y)) & colour)
            }
            if any(most .> limit) { return true }
            index += 64
        }
        let x = a.assumingMemoryBound(to: UInt8.self), y = b.assumingMemoryBound(to: UInt8.self)
        while index < bytes {
            if abs(Int(x[index]) - Int(y[index])) > tolerance || abs(Int(x[index + 1]) - Int(y[index + 1])) > tolerance
                || abs(Int(x[index + 2]) - Int(y[index + 2])) > tolerance {
                return true
            }
            index += 4
        }
        return false
    }
}

extension TextLook.Frame {
    // A buffer that's locked for reading, if it's BGRA.
    init?(_ buffer: CVPixelBuffer) {
        guard CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_32BGRA, let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        self.init(base: base, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), width: CVPixelBufferGetWidth(buffer),
                  height: CVPixelBufferGetHeight(buffer))
    }

    // A box's pixels, a pixel wider each way, from the top left.
    func pixels(of box: CGRect) -> CGRect {
        CGRect(x: box.minX * Double(width), y: box.minY * Double(height), width: box.width * Double(width), height: box.height * Double(height))
            .insetBy(dx: -1, dy: -1)
    }

    // Part of the frame as a buffer of its own. It shares the frame's memory, so the frame stays locked while Vision
    // reads it.
    func crop(_ rect: CGRect) throws -> CVPixelBuffer {
        let x = max(Int(rect.minX), 0), y = max(Int(rect.minY), 0)
        let width = min(Int(rect.maxX), self.width) - x, height = min(Int(rect.maxY), self.height) - y
        var crop: CVPixelBuffer?
        let status = CVPixelBufferCreateWithBytes(nil, width, height, kCVPixelFormatType_32BGRA, base + y * bytesPerRow + x * 4, bytesPerRow,
                                                  nil, nil, nil, &crop)
        guard status == kCVReturnSuccess, let crop else { throw CocoaError(.fileReadUnknown) }
        return crop
    }
}

// Adds up progress from the threads reading in parallel, and passes it on only when it has moved, so the main thread
// isn't sent thousands of updates.
private final class ProgressReporter: @unchecked Sendable {
    private let lock = NSLock()
    private var parts: [Int: Double] = [:]
    private var last = -1.0
    private let send: @Sendable (Double) -> Void

    init(_ send: @escaping @Sendable (Double) -> Void) {
        self.send = send
    }

    func report(part: Int, of count: Int, fraction: Double) {
        let total: Double? = lock.withLock {
            parts[part] = min(max(fraction, 0), 1)
            let value = parts.values.reduce(0, +) / Double(count)
            guard value - last >= 0.005 else { return nil }
            last = value
            return value
        }
        if let total { send(total) }
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0

    var count: Int { lock.withLock { value } }

    func increment() -> Int {
        lock.withLock {
            value += 1
            return value
        }
    }
}

// Collects all a pipe carries until it closes, on a GCD thread, since blocking one of Swift's few shared threads per
// worker can leave none to read the workers' findings.
private final class Drain: @unchecked Sendable {
    private let lock = NSLock()
    private var data: Data?
    private var waiting: CheckedContinuation<Data, Never>?

    init(_ handle: FileHandle) {
        DispatchQueue.global(qos: .utility).async {
            let data = handle.readDataToEndOfFile()
            let waiting: CheckedContinuation<Data, Never>? = self.lock.withLock {
                self.data = data
                defer { self.waiting = nil }
                return self.waiting
            }
            waiting?.resume(returning: data)
        }
    }

    func wait() async -> Data {
        await withCheckedContinuation { continuation in
            let data: Data? = lock.withLock {
                if self.data == nil { self.waiting = continuation }
                return self.data
            }
            if let data { continuation.resume(returning: data) }
        }
    }
}

// Waits for a worker to exit, whether it exits before or after anyone asks. Says how it ended: "exit 1" or "signal 15".
private final class ExitStatus: @unchecked Sendable {
    private let lock = NSLock()
    private var ending: String?
    private var waiting: CheckedContinuation<String, Never>?

    func finish(_ process: Process) {
        let ending = process.terminationReason == .uncaughtSignal ? "signal \(process.terminationStatus)" : "exit \(process.terminationStatus)"
        let waiting: CheckedContinuation<String, Never>? = lock.withLock {
            self.ending = ending
            defer { self.waiting = nil }
            return self.waiting
        }
        waiting?.resume(returning: ending)
    }

    func wait() async -> String {
        await withCheckedContinuation { continuation in
            let ended: String? = lock.withLock {
                if self.ending == nil { self.waiting = continuation }
                return self.ending
            }
            if let ended { continuation.resume(returning: ended) }
        }
    }
}
