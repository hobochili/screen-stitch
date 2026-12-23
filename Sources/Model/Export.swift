import AppKit

// One combine or compress, made from a snapshot of the session, so the session can be cleared and recorded into while it
// waits or runs. Exports run one at a time, in the order they were started.
@MainActor
@Observable
final class Export: Identifiable {
    enum Status: Equatable {
        case waiting
        case running
        case done(outputBytes: Int64)
        case failed(String)
        case cancelled
    }

    let id = UUID()
    // Where it goes once it's whole. It changes if the name is taken meanwhile, or the video is renamed.
    var output: URL
    let items: [SessionItem]
    let size: OutputSize
    let quality: Quality
    // The checked Redact Text list when it was started. Empty when nothing is redacted.
    let texts: [String]
    // Joins the clips as they are, which only works when nothing in them needs covering.
    let joins: Bool
    // Boxes drawn over clips when it was started, by clip.
    let boxes: [UUID: [DrawnBox]]
    // Which session it came from, so a finished export only shows in that session.
    let session: Int
    // A recording made from the list, compressed on its own outside the stitch. Once it's saved, the recording is kept
    // for a week, or for good when keepsOriginal is set.
    let isSingle: Bool
    let keepsOriginal: Bool
    // The recording as it was before it was compressed.
    let original: FileStamp?
    // The video this one takes the place of, when a recording is searched again.
    let replaces: FileStamp?
    var status = Status.waiting
    // What it's doing now, such as "Redacting clip 2 of 3".
    var stage: String?
    var progress = 0.0 {
        didSet {
            // The estimate times the bar from when it first moves, so a search already part done when the save started
            // doesn't make it look quick. It starts again if the bar goes back, as when a search reads the clip again.
            if let start = estimateStart, progress > start.progress, progress > oldValue - 0.02 { return }
            estimateStart = (Date(), progress)
        }
    }
    var startedAt: Date?
    // The first clip's picture, for its row in the list.
    var picture: NSImage?
    // Whether a failure's row was put away.
    var isDismissed = false
    @ObservationIgnored private(set) var estimateStart: (date: Date, progress: Double)?

    // Running state, kept off the views.
    @ObservationIgnored var run: FFmpegRun?
    @ObservationIgnored var job: EncodeJob?
    @ObservationIgnored var coverStop: CancelFlag?
    @ObservationIgnored let coverPause = PauseGate()
    @ObservationIgnored var coverCopies: [URL] = []
    @ObservationIgnored var cancelled = false
    @ObservationIgnored var activity: NSObjectProtocol?
    @ObservationIgnored var record: HiddenRecord?
    @ObservationIgnored var progressBase = 0.0
    @ObservationIgnored var stageStartedAt = Date()

    init(output: URL, items: [SessionItem], size: OutputSize, quality: Quality, texts: [String], joins: Bool, session: Int,
         boxes: [UUID: [DrawnBox]] = [:], isSingle: Bool = false, keepsOriginal: Bool = true, original: FileStamp? = nil,
         replaces: FileStamp? = nil, opensOnDog: Bool = false) {
        self.output = output
        self.items = DogIntro.leading(items, joins: joins, on: opensOnDog)
        self.size = size
        self.quality = quality
        self.texts = texts
        self.joins = joins
        self.boxes = boxes
        self.session = session
        self.isSingle = isSingle
        self.keepsOriginal = keepsOriginal
        self.original = original
        self.replaces = replaces
    }

    // Each stage's share of the progress bar, from the seconds of work per second of video measured on a 9½-minute
    // recording: 0.24 to search, 0.14 to write a covered copy and 0.053 for FFmpeg.
    static func shares(searching: Double, redacting: Double, total: Double) -> (search: Double, cover: Double) {
        let search = 0.24 * searching, cover = 0.14 * redacting, compress = 0.053 * max(total, 0.001)
        let sum = search + cover + compress
        return (search / sum, cover / sum)
    }

    var name: String { output.lastPathComponent }
    var clips: [Clip] { items.compactMap(\.clip) }
    var duration: Double { items.reduce(0) { $0 + ($1.clip?.duration ?? $1.card?.duration ?? 0) } }
    var isActive: Bool { status == .waiting || status == .running }

    var statusText: String {
        switch status {
        case .waiting: return "Waiting"
        case .running:
            let percent = "\(Int(progress * 100))%"
            return (stage.map { "\($0) · " } ?? "") + percent + (timeLeft().map { " · \($0)" } ?? "")
        case let .done(bytes): return "Saved · \(formatBytes(bytes))"
        case let .failed(message): return message
        case .cancelled: return "Canceled"
        }
    }

    // What's left at the rate the bar has moved since the estimate's clock started. Nothing for the first half minute
    // of that, while there's too little to go on.
    func timeLeft(now: Date = Date()) -> String? {
        guard let start = estimateStart else { return nil }
        let elapsed = now.timeIntervalSince(start.date), made = progress - start.progress
        guard elapsed >= 30, made >= 0.01 else { return nil }
        let remaining = elapsed / made * (1 - progress)
        let minutes = Int((remaining / 60).rounded())
        return remaining < 60 ? "under a minute left" : minutes == 1 ? "about 1 minute left" : "about \(minutes) minutes left"
    }
}

// A line in the export log: what happened and when.
struct LogLine: Identifiable {
    let id = UUID()
    let date: Date
    let text: String

    var formatted: String {
        date.formatted(.dateTime.hour().minute().second()) + "  " + text
    }
}
